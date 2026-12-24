//! The little runtime the bridge needs on plain threads: a clock, timers, one-shot results several threads can
//! wait on, and a helper to start named threads.

use std::collections::{BinaryHeap, HashSet};
use std::cmp::Reverse;
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

/// Milliseconds since the Unix epoch (`Date.now()`).
pub fn now_ms() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0) }

pub fn spawn<F: FnOnce() + Send + 'static>(name: &str, f: F) {
    std::thread::Builder::new().name(name.to_string()).spawn(f).expect("spawn thread");
}

pub fn sleep_ms(ms: u64) { std::thread::sleep(Duration::from_millis(ms)); }

// ---------- one-shot results ----------

/// A value that is set once and can be waited for by any number of threads (a settled Promise).
pub struct Deferred<T> { inner: Arc<(Mutex<Option<T>>, Condvar)> }

impl<T> Clone for Deferred<T> { fn clone(&self) -> Self { Deferred { inner: self.inner.clone() } } }
impl<T: Clone> Default for Deferred<T> { fn default() -> Self { Self::new() } }

impl<T: Clone> Deferred<T> {
    pub fn new() -> Self { Deferred { inner: Arc::new((Mutex::new(None), Condvar::new())) } }
    /// First one wins; later calls are ignored. Returns whether this call set it.
    pub fn resolve(&self, v: T) -> bool {
        let mut g = self.inner.0.lock().unwrap();
        if g.is_some() { return false; }
        *g = Some(v);
        self.inner.1.notify_all();
        true
    }
    pub fn is_done(&self) -> bool { self.inner.0.lock().unwrap().is_some() }
    pub fn peek(&self) -> Option<T> { self.inner.0.lock().unwrap().clone() }
    pub fn wait(&self) -> T {
        let mut g = self.inner.0.lock().unwrap();
        while g.is_none() { g = self.inner.1.wait(g).unwrap(); }
        g.clone().unwrap()
    }
    pub fn wait_timeout(&self, ms: u64) -> Option<T> {
        let end = Instant::now() + Duration::from_millis(ms);
        let mut g = self.inner.0.lock().unwrap();
        while g.is_none() {
            let now = Instant::now();
            if now >= end { return None; }
            g = self.inner.1.wait_timeout(g, end - now).unwrap().0;
        }
        g.clone()
    }
    pub fn same(&self, other: &Deferred<T>) -> bool { Arc::ptr_eq(&self.inner, &other.inner) }
}

/// Run `f` on its own thread; its result can be waited for (a Promise started now).
pub fn background<T: Clone + Send + 'static, F: FnOnce() -> T + Send + 'static>(name: &str, f: F) -> Deferred<T> {
    let d = Deferred::new();
    let d2 = d.clone();
    spawn(name, move || { d2.resolve(f()); });
    d
}

/// `new Date(ms).toISOString()`
pub fn iso_time(ms: u64) -> String {
    let secs = (ms / 1000) as i64;
    let (days, rem) = (secs.div_euclid(86400), secs.rem_euclid(86400));
    // civil date from days since 1970-01-01 (Howard Hinnant's algorithm)
    let z = days + 719468;
    let era = z.div_euclid(146097);
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}.{:03}Z", y, m, d, rem / 3600, rem / 60 % 60, rem % 60, ms % 1000)
}

pub fn iso_now() -> String { iso_time(now_ms()) }

/// An AbortController: cancel once, and whoever holds a clone sees it (and runs what it registered).
#[derive(Clone, Default)]
pub struct Cancel { inner: Arc<Mutex<(bool, Vec<Box<dyn FnOnce() + Send>>)>> }
impl std::fmt::Debug for Cancel { fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.debug_struct("Cancel").field("cancelled", &self.is_cancelled()).finish() } }

impl Cancel {
    pub fn new() -> Self { Self::default() }
    pub fn cancel(&self) {
        let fs = { let mut g = self.inner.lock().unwrap(); if g.0 { return; } g.0 = true; std::mem::take(&mut g.1) };
        for f in fs { f(); }
    }
    pub fn is_cancelled(&self) -> bool { self.inner.lock().unwrap().0 }
    /// `f` runs on cancel (at once if already cancelled).
    pub fn on_cancel<F: FnOnce() + Send + 'static>(&self, f: F) {
        { let mut g = self.inner.lock().unwrap(); if !g.0 { g.1.push(Box::new(f)); return; } }
        f();
    }
    pub fn same(&self, o: &Cancel) -> bool { Arc::ptr_eq(&self.inner, &o.inner) }
}

// ---------- timers ----------

pub type TimerId = u64;
type Job = Box<dyn FnOnce() + Send>;

struct Timers {
    heap: BinaryHeap<Reverse<(Instant, TimerId)>>,
    jobs: std::collections::HashMap<TimerId, (Job, Option<(u64, Arc<dyn Fn() + Send + Sync>)>)>,
    cancelled: HashSet<TimerId>,
    next: TimerId,
}

struct TimerService { state: Mutex<Timers>, cv: Condvar }

fn service() -> &'static TimerService {
    static S: OnceLock<&'static TimerService> = OnceLock::new();
    S.get_or_init(|| {
        let s: &'static TimerService = Box::leak(Box::new(TimerService {
            state: Mutex::new(Timers { heap: BinaryHeap::new(), jobs: Default::default(), cancelled: HashSet::new(), next: 1 }),
            cv: Condvar::new(),
        }));
        spawn("timers", move || timer_loop(s));
        s
    })
}

fn timer_loop(s: &'static TimerService) {
    let mut g = s.state.lock().unwrap();
    loop {
        let now = Instant::now();
        match g.heap.peek().copied() {
            None => { g = s.cv.wait(g).unwrap(); }
            Some(Reverse((at, _))) if at > now => { g = s.cv.wait_timeout(g, at - now).unwrap().0; }
            Some(Reverse((_, id))) => {
                g.heap.pop();
                if g.cancelled.remove(&id) { g.jobs.remove(&id); continue; }
                let Some((job, every)) = g.jobs.remove(&id) else { continue };
                if let Some((ms, f)) = every.clone() {
                    let f2 = f.clone();
                    g.jobs.insert(id, (Box::new(move || f2()), Some((ms, f))));
                    g.heap.push(Reverse((Instant::now() + Duration::from_millis(ms), id)));
                }
                drop(g);
                // a job may block (it can wait on the agent), so it gets a thread of its own
                spawn("timer-job", job);
                g = s.state.lock().unwrap();
            }
        }
    }
}

/// `setTimeout(f, ms)`
pub fn set_timeout<F: FnOnce() + Send + 'static>(ms: u64, f: F) -> TimerId {
    let s = service();
    let mut g = s.state.lock().unwrap();
    let id = g.next; g.next += 1;
    g.jobs.insert(id, (Box::new(f), None));
    g.heap.push(Reverse((Instant::now() + Duration::from_millis(ms), id)));
    s.cv.notify_all();
    id
}

/// `setInterval(f, ms)`
pub fn set_interval<F: Fn() + Send + Sync + 'static>(ms: u64, f: F) -> TimerId {
    let s = service();
    let f: Arc<dyn Fn() + Send + Sync> = Arc::new(f);
    let mut g = s.state.lock().unwrap();
    let id = g.next; g.next += 1;
    let f2 = f.clone();
    g.jobs.insert(id, (Box::new(move || f2()), Some((ms, f))));
    g.heap.push(Reverse((Instant::now() + Duration::from_millis(ms), id)));
    s.cv.notify_all();
    id
}

/// `clearTimeout(id)` / `clearInterval(id)`
pub fn clear_timer(id: TimerId) {
    if id == 0 { return; }
    let s = service();
    let mut g = s.state.lock().unwrap();
    if g.jobs.remove(&id).is_some() { g.cancelled.insert(id); }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    #[test]
    fn iso() {
        assert_eq!(iso_time(0), "1970-01-01T00:00:00.000Z");
        assert_eq!(iso_time(1765280000123), "2025-12-09T11:33:20.123Z");
        assert_eq!(iso_time(951782400000), "2000-02-29T00:00:00.000Z");
    }

    #[test]
    fn timers_fire_and_cancel() {
        let n = Arc::new(AtomicUsize::new(0));
        let d = Deferred::new();
        let d2 = d.clone();
        set_timeout(20, move || { d2.resolve(1); });
        let n2 = n.clone();
        let t = set_timeout(10, move || { n2.fetch_add(100, Ordering::SeqCst); });
        clear_timer(t);
        let n3 = n.clone();
        let two_ticks = Deferred::new();
        let two_ticks2 = two_ticks.clone();
        let iv = set_interval(5, move || {
            if n3.fetch_add(1, Ordering::SeqCst) + 1 >= 2 {
                two_ticks2.resolve(());
            }
        });
        assert_eq!(d.wait_timeout(1000), Some(1));
        assert_eq!(two_ticks.wait_timeout(1000), Some(()));
        clear_timer(iv);
        sleep_ms(15);
        let v = n.load(Ordering::SeqCst);
        assert!(v >= 2 && v < 100, "{v}");
    }
}
