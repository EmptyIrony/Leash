//! This computer's clock in local time, as JavaScript's Date sees it (schedules run "at 08:30 here"). std has no time
//! zones, so this asks the C library: localtime_r / mktime on unix, _localtime64_s / _mktime64 on Windows.

/// A moment broken down in local time (month 0-11 and weekday 0 = Sunday, as in JS).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Local { pub year: i32, pub month: u32, pub day: u32, pub hour: u32, pub minute: u32, pub second: u32, pub weekday: u32 }

#[cfg(unix)]
mod sys {
    use std::os::raw::{c_int, c_long};
    #[repr(C)]
    #[derive(Default)]
    pub struct Tm {
        pub tm_sec: c_int, pub tm_min: c_int, pub tm_hour: c_int, pub tm_mday: c_int, pub tm_mon: c_int, pub tm_year: c_int,
        pub tm_wday: c_int, pub tm_yday: c_int, pub tm_isdst: c_int, pub tm_gmtoff: c_long, pub tm_zone: usize,
    }
    unsafe extern "C" {
        fn localtime_r(t: *const i64, out: *mut Tm) -> *mut Tm;
        fn mktime(tm: *mut Tm) -> i64;
        fn tzset();
    }
    pub fn local(secs: i64) -> Option<Tm> {
        let mut tm = Tm::default();
        // SAFETY: both pointers are valid for the call; localtime_r writes only into `tm`
        let r = unsafe { tzset(); localtime_r(&secs, &mut tm) };
        if r.is_null() { None } else { Some(tm) }
    }
    pub fn make(tm: &mut Tm) -> i64 { unsafe { mktime(tm) } }
}

#[cfg(windows)]
mod sys {
    use std::os::raw::c_int;
    #[repr(C)]
    #[derive(Default)]
    pub struct Tm { pub tm_sec: c_int, pub tm_min: c_int, pub tm_hour: c_int, pub tm_mday: c_int, pub tm_mon: c_int, pub tm_year: c_int, pub tm_wday: c_int, pub tm_yday: c_int, pub tm_isdst: c_int }
    unsafe extern "C" {
        fn _localtime64_s(out: *mut Tm, t: *const i64) -> c_int;
        fn _mktime64(tm: *mut Tm) -> i64;
    }
    pub fn local(secs: i64) -> Option<Tm> {
        let mut tm = Tm::default();
        let r = unsafe { _localtime64_s(&mut tm, &secs) };
        if r != 0 { None } else { Some(tm) }
    }
    pub fn make(tm: &mut Tm) -> i64 { unsafe { _mktime64(tm) } }
}

/// `new Date(ms)` read in local time.
pub fn local(ms: u64) -> Local {
    let secs = (ms / 1000) as i64;
    match sys::local(secs) {
        Some(t) => Local { year: t.tm_year + 1900, month: t.tm_mon as u32, day: t.tm_mday as u32, hour: t.tm_hour as u32, minute: t.tm_min as u32, second: t.tm_sec as u32, weekday: t.tm_wday as u32 },
        None => Local { year: 1970, month: 0, day: 1, hour: 0, minute: 0, second: 0, weekday: 4 },
    }
}

/// `d.setDate(d.getDate() + days); d.setHours(h, m, 0, 0)` for d = new Date(ms): the local time h:m, `days` days on.
pub fn at_local(ms: u64, days: i32, h: u32, m: u32) -> u64 {
    let Some(mut t) = sys::local((ms / 1000) as i64) else { return ms };
    t.tm_mday += days;
    t.tm_hour = h as _;
    t.tm_min = m as _;
    t.tm_sec = 0;
    t.tm_isdst = -1;
    let s = sys::make(&mut t);
    if s < 0 { 0 } else { s as u64 * 1000 }
}

/// Local midnight of the day of ms.
pub fn day_start(ms: u64) -> u64 { at_local(ms, 0, 0, 0) }

/// The IANA name of this computer's time zone (Intl's timeZone), when it can be told: $TZ, or where /etc/localtime
/// points. Empty when it cannot (Windows names its zones differently).
pub fn zone_name() -> String {
    if let Ok(tz) = std::env::var("TZ") {
        let tz = tz.trim_start_matches(':');
        if tz.contains('/') && !tz.starts_with('/') { return tz.to_string(); }
    }
    #[cfg(unix)]
    if let Ok(p) = std::fs::read_link("/etc/localtime") {
        let p = p.to_string_lossy().to_string();
        if let Some(i) = p.find("zoneinfo/") { return p[i + 9..].to_string(); }
    }
    #[cfg(unix)]
    if let Ok(s) = std::fs::read_to_string("/etc/timezone") { let s = s.trim(); if !s.is_empty() { return s.to_string(); } }
    String::new()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn round_trip() {
        let now = crate::rt::now_ms();
        let l = local(now);
        let slot = at_local(now, 0, l.hour, l.minute);
        assert!(now - slot < 60_000, "{} {}", now, slot);
        let tomorrow = local(at_local(now, 1, 8, 30));
        assert_eq!((tomorrow.hour, tomorrow.minute, tomorrow.weekday), (8, 30, (l.weekday + 1) % 7));
        assert_eq!(local(day_start(now)).hour, 0);
    }
}
