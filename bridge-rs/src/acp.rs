//! ACP (Agent Client Protocol) JSON-RPC over the stdio of a child process: newline-delimited JSON both ways.

use crate::json::{self, Value};
use crate::platform::{self, Env, Platform};
use crate::protocol::{CallFailure, CallProblem};
use crate::rt::{self, Cancel, Deferred};
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::process::{ChildStdin, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

#[derive(Clone, Debug, PartialEq)]
/// A JSON-RPC error. `problem`: one the bridge made itself, as a kind the apps word (protocol/errors.rs); `message` is
/// then English for logs. `data`: an agent's own, passed on as it came.
pub struct RpcError { pub code: i64, pub message: String, pub data: Option<Value>, pub problem: Option<CallProblem> }

impl RpcError {
    /// An error with no kind the apps know (bad params, the bridge's own bugs, an agent's error): they show `message`.
    pub fn new(code: i64, message: impl Into<String>) -> Self { RpcError { code, message: message.into(), data: None, problem: None } }
    /// A call the bridge failed itself, for the apps to word by `problem`; `message` is for logs.
    pub fn of(code: i64, problem: impl Into<CallProblem>, message: impl Into<String>) -> Self {
        RpcError { code, message: message.into(), data: None, problem: Some(problem.into()) }
    }
    pub fn internal(message: impl Into<String>) -> Self { Self::new(-32603, message) }
    pub fn to_json(&self) -> Value {
        let mut v = obj! { "code" => self.code, "message" => self.message.as_str() };
        if let Some(p) = &self.problem { v.set("problem", crate::protocol::to_value(p)); }
        if let Some(d) = &self.data { v.set("data", d.clone()); }
        v
    }
    /// An error object as the agent sent it.
    pub fn from_json(e: &Value) -> Self {
        RpcError {
            code: e.get("code").as_i64().unwrap_or(-32603),
            message: e.get("message").as_str().map(String::from).unwrap_or_else(|| e.get("message").to_js_string()),
            data: if e.has("data") { Some(e.get("data").clone()) } else { None },
            problem: None,
        }
    }
}

impl std::fmt::Display for RpcError { fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.message) } }
impl std::error::Error for RpcError {}

pub type RpcResult<T = Value> = Result<T, RpcError>;

/// What the agent sends that is not an answer to us.
pub enum AcpEvent {
    Notification { method: String, params: Value },
    /// agent -> client request; answer with respond()/respond_error()
    Request { id: Value, method: String, params: Value },
    Stderr(String),
    Exit { code: Option<i32>, signal: Option<i32>, error: Option<String> },
}

pub type EventSink = Arc<dyn Fn(AcpEvent) + Send + Sync>;

/// Grace period after `SIGTERM` before `AcpProcess::stop` escalates to `SIGKILL`.
const STOP_FORCE_KILL_MS: u64 = 2_000;

struct Inner {
    stdin: Mutex<Option<ChildStdin>>,
    pending: Mutex<HashMap<u64, Deferred<RpcResult>>>,
    next_id: AtomicU64,
    alive: AtomicBool,
    pid: Mutex<Option<u32>>,
    kill_timer: Mutex<Option<rt::TimerId>>,
    log: Arc<dyn Fn(String) + Send + Sync>,
}

/// A running agent process. Clones share it.
#[derive(Clone)]
pub struct AcpProcess { inner: Arc<Inner> }

pub struct AcpSpawn<'a> {
    pub command: &'a str,
    pub args: &'a [String],
    pub cwd: Option<&'a str>,
    pub env: &'a Env,
    pub log: Arc<dyn Fn(String) + Send + Sync>,
}

impl AcpProcess {
    pub fn same(&self, other: &AcpProcess) -> bool { Arc::ptr_eq(&self.inner, &other.inner) }
    pub fn is_alive(&self) -> bool { self.inner.alive.load(Ordering::SeqCst) }
    pub fn pid(&self) -> Option<u32> { *self.inner.pid.lock().unwrap() }

    /// Start the process; `sink` gets its events in order on the reading thread (it must not block).
    pub fn start(o: AcpSpawn, sink: EventSink) -> AcpProcess {
        let inner = Arc::new(Inner {
            stdin: Mutex::new(None),
            pending: Mutex::new(HashMap::new()),
            next_id: AtomicU64::new(1),
            alive: AtomicBool::new(true),
            pid: Mutex::new(None),
            kill_timer: Mutex::new(None),
            log: o.log.clone(),
        });
        let me = AcpProcess { inner };
        // Windows .cmd shims go through cmd.exe; an argument it cannot carry safely fails the start, not the bridge
        let spec = match platform::spawn_spec(o.command, o.args, Platform::current(), o.env) {
            Ok(s) => s,
            Err(e) => {
                (o.log)(format!("agent spawn error: {}", e));
                let me2 = me.clone();
                rt::spawn("acp-exit", move || me2.on_exit(None, None, Some(e), &sink));
                return me;
            }
        };
        let mut cmd = platform::command_for(&spec);
        cmd.env_clear().envs(o.env.iter()).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
        if let Some(c) = o.cwd { cmd.current_dir(c); }
        let mut child = match platform::spawn(cmd, true) {
            Ok(c) => c,
            Err(e) => {
                let msg = format!("spawn {} {}", o.command, io_code(&e));
                (o.log)(format!("agent spawn error: {}", msg));
                let me2 = me.clone();
                rt::spawn("acp-exit", move || me2.on_exit(None, None, Some(msg), &sink));
                return me;
            }
        };
        *me.inner.pid.lock().unwrap() = Some(child.id());
        *me.inner.stdin.lock().unwrap() = child.take_stdin();
        let stdout = child.take_stdout().unwrap();
        let stderr = child.take_stderr().unwrap();
        let read_done: Deferred<bool> = Deferred::new();
        {
            let me2 = me.clone();
            let sink2 = sink.clone();
            let done = read_done.clone();
            rt::spawn("acp-stdout", move || {
                let mut r = BufReader::new(stdout);
                let mut buf = Vec::new();
                loop {
                    buf.clear();
                    match r.read_until(b'\n', &mut buf) {
                        Ok(0) | Err(_) => break,
                        Ok(_) => {
                            let line = String::from_utf8_lossy(&buf);
                            let line = line.trim();
                            if line.is_empty() { continue; }
                            match json::parse(line) {
                                Ok(m) => me2.dispatch(m, &sink2),
                                Err(_) => sink2(AcpEvent::Stderr(format!("[non-json stdout] {}\n", line))),
                            }
                        }
                    }
                }
                done.resolve(true);
            });
        }
        {
            let sink2 = sink.clone();
            rt::spawn("acp-stderr", move || {
                let mut r = stderr;
                let mut buf = [0u8; 8192];
                loop {
                    match r.read(&mut buf) {
                        Ok(0) | Err(_) => break,
                        Ok(n) => sink2(AcpEvent::Stderr(String::from_utf8_lossy(&buf[..n]).into_owned())),
                    }
                }
            });
        }
        {
            let me2 = me.clone();
            rt::spawn("acp-wait", move || {
                let st = child.wait();
                // what it printed before it went is still handled first
                read_done.wait_timeout(1000);
                let (code, signal) = match st { Ok(s) => exit_parts(&s), Err(_) => (None, None) };
                me2.on_exit(code, signal, None, &sink);
            });
        }
        me
    }

    /// Called once. The sink hears of the exit before any call fails with it, so whoever such an error wakes finds the
    /// hub's state without this agent. Until then a call made now waits like the others. That cannot lock up: the sink
    /// never waits for a call, as it also runs on the thread that reads the answers.
    fn on_exit(&self, code: Option<i32>, signal: Option<i32>, err: Option<String>, sink: &EventSink) {
        *self.inner.pid.lock().unwrap() = None;   // gone: `stop` must not kill whoever gets the number next
        if let Some(t) = self.inner.kill_timer.lock().unwrap().take() { rt::clear_timer(t); }
        let msg = format!("agent process exited{}", err.as_ref().map(|e| format!(": {}", e)).unwrap_or_default());
        sink(AcpEvent::Exit { code, signal, error: err });
        self.inner.alive.store(false, Ordering::SeqCst);
        *self.inner.stdin.lock().unwrap() = None;
        let pending: Vec<_> = self.inner.pending.lock().unwrap().drain().map(|(_, d)| d).collect();
        for d in pending { d.resolve(Err(RpcError::of(-32099, CallFailure::AgentExited, msg.clone()))); }
    }

    /// How many calls wait for an answer.
    #[cfg(test)]
    pub fn waiting(&self) -> usize { self.inner.pending.lock().unwrap().len() }

    fn dispatch(&self, m: Value, sink: &EventSink) {
        let method = m.get("method").as_str().map(String::from);
        let id = m.get("id").clone();
        if let Some(method) = method {
            let params = m.get("params").clone();
            if !id.is_null() && m.has("id") { sink(AcpEvent::Request { id, method, params }); }
            else { sink(AcpEvent::Notification { method, params }); }
            return;
        }
        let Some(n) = id.as_u64() else { return };
        let d = self.inner.pending.lock().unwrap().remove(&n);
        let Some(d) = d else { return };
        if m.has_val("error") { d.resolve(Err(RpcError::from_json(m.get("error")))); }
        else { d.resolve(Ok(m.get("result").clone())); }
    }

    pub fn stop(&self) { self.stop_with_grace(STOP_FORCE_KILL_MS); }

    fn stop_with_grace(&self, grace_ms: u64) {
        if !self.is_alive() { return; }
        let Some(pid) = self.pid() else { return };
        platform::kill_pid_tree(pid, true);
        let mut timer = self.inner.kill_timer.lock().unwrap();
        if timer.is_none() && self.pid() == Some(pid) {
            let me = self.clone();
            *timer = Some(rt::set_timeout(grace_ms, move || {
                if me.pid() == Some(pid) {
                    platform::force_kill_pid_tree(pid, true);
                }
            }));
        }
    }

    fn write(&self, msg: &Value) -> RpcResult<()> {
        if !self.is_alive() { return Err(RpcError::of(-32099, CallFailure::AgentExited, "agent process not running")); }
        let mut g = self.inner.stdin.lock().unwrap();
        let Some(w) = g.as_mut() else { return Err(RpcError::of(-32099, CallFailure::AgentExited, "agent process not running")) };
        let mut line = msg.to_json();
        line.push('\n');
        if let Err(e) = w.write_all(line.as_bytes()).and_then(|_| w.flush()) {
            (self.inner.log)(format!("agent stdin error: {}", e));
        }
        Ok(())
    }

    /// A request; blocks until the answer (or `timeout_ms`, 0 for none).
    pub fn call(&self, method: &str, params: Value, timeout_ms: u64) -> RpcResult { self.call_cancellable(method, params, timeout_ms, None) }

    /// A request the other side can be told to stop: on `cancel`, a `$/cancel_request` notification names it.
    pub fn call_cancellable(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>) -> RpcResult {
        let me = self.clone();
        self.call_on_cancel(method, params, timeout_ms, cancel, move |id| {
            let _ = me.notify("$/cancel_request", obj! { "requestId" => id });
        })
    }

    /// Like `call`, running `on_cancel(request_id)` if `cancel` fires after the request was written and before the reply arrives.
    pub fn call_on_cancel(&self, method: &str, params: Value, timeout_ms: u64, cancel: Option<&Cancel>, on_cancel: impl FnOnce(u64) + Send + 'static) -> RpcResult {
        let id = self.inner.next_id.fetch_add(1, Ordering::SeqCst);
        let d: Deferred<RpcResult> = Deferred::new();
        self.inner.pending.lock().unwrap().insert(id, d.clone());
        if let Err(e) = self.write(&obj! { "jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params }) {
            self.inner.pending.lock().unwrap().remove(&id);
            return Err(e);
        }
        if let Some(c) = cancel {
            let d = d.clone();
            c.on_cancel(move || { if !d.is_done() { on_cancel(id); } });
        }
        if timeout_ms == 0 { return d.wait(); }
        match d.wait_timeout(timeout_ms) {
            Some(r) => r,
            None => {
                self.inner.pending.lock().unwrap().remove(&id);
                // it may have arrived in between
                d.peek().unwrap_or_else(|| Err(RpcError::of(-32098, CallFailure::TimedOut, format!("timeout calling {}", method))))
            }
        }
    }

    pub fn notify(&self, method: &str, params: Value) -> RpcResult<()> {
        self.write(&obj! { "jsonrpc" => "2.0", "method" => method, "params" => params })
    }
    pub fn respond(&self, id: &Value, result: Value) -> RpcResult<()> {
        self.write(&obj! { "jsonrpc" => "2.0", "id" => id.clone(), "result" => result })
    }
    pub fn respond_error(&self, id: &Value, error: Value) -> RpcResult<()> {
        self.write(&obj! { "jsonrpc" => "2.0", "id" => id.clone(), "error" => error })
    }
}

/// "ENOENT"-style text for a failed spawn, as Node words it.
pub fn io_code(e: &std::io::Error) -> String {
    match e.kind() {
        std::io::ErrorKind::NotFound => "ENOENT".into(),
        std::io::ErrorKind::PermissionDenied => "EACCES".into(),
        _ => e.to_string(),
    }
}

#[cfg(unix)]
pub fn exit_parts(s: &std::process::ExitStatus) -> (Option<i32>, Option<i32>) {
    use std::os::unix::process::ExitStatusExt;
    (s.code(), s.signal())
}
#[cfg(not(unix))]
pub fn exit_parts(s: &std::process::ExitStatus) -> (Option<i32>, Option<i32>) { (s.code(), None) }

/// Node's signal names for the log and error texts.
pub fn signal_name(sig: i32) -> String {
    match sig { 1 => "SIGHUP", 2 => "SIGINT", 3 => "SIGQUIT", 6 => "SIGABRT", 9 => "SIGKILL", 11 => "SIGSEGV", 13 => "SIGPIPE", 15 => "SIGTERM", _ => return format!("SIG{}", sig) }.into()
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::sync::mpsc;

    fn eventually(mut cond: impl FnMut() -> bool, what: &str) {
        for _ in 0..200 {
            if cond() { return; }
            rt::sleep_ms(10);
        }
        panic!("timed out waiting for {}", what);
    }

    #[test]
    fn call_notify_exit() {
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        let sink: EventSink = Arc::new(move |e| { let _ = tx.lock().unwrap().send(e); });
        let script = r#"read l; echo '{"jsonrpc":"2.0","method":"session/update","params":{"a":1}}'; echo 'hello'; echo '{"jsonrpc":"2.0","id":1,"result":{"ok":true}}'; read l; echo '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"nope"}}'; read l; exit 3"#;
        let args = vec!["-c".to_string(), script.to_string()];
        let env = platform::process_env();
        let p = AcpProcess::start(AcpSpawn { command: "sh", args: &args, cwd: None, env: &env, log: Arc::new(|_| {}) }, sink);
        assert_eq!(p.call("initialize", obj! {}, 5000).unwrap().to_json(), r#"{"ok":true}"#);
        let e = p.call("x", obj! {}, 5000).unwrap_err();
        assert_eq!((e.code, e.message.as_str()), (-32000, "nope"));
        let e = p.call("hang", obj! {}, 5000).unwrap_err();
        assert_eq!((e.code, e.message.as_str()), (-32099, "agent process exited"));
        let mut saw = Vec::new();
        while let Ok(ev) = rx.recv_timeout(std::time::Duration::from_secs(2)) {
            match ev {
                AcpEvent::Notification { method, .. } => saw.push(method),
                AcpEvent::Stderr(s) => saw.push(s),
                AcpEvent::Exit { code, .. } => { saw.push(format!("exit {:?}", code)); break; }
                AcpEvent::Request { .. } => {}
            }
        }
        assert_eq!(saw, vec!["session/update".to_string(), "[non-json stdout] hello\n".into(), "exit Some(3)".into()]);
        let e = p.call("after", obj! {}, 100).unwrap_err();
        assert_eq!(e.message, "agent process not running");
    }

    #[test]
    fn stop_force_kills_process_ignoring_sigterm() {
        let (tx, rx) = mpsc::channel();
        let tx = Mutex::new(tx);
        let sink: EventSink = Arc::new(move |e| { let _ = tx.lock().unwrap().send(e); });
        let script = r#"trap '' TERM; echo '{"jsonrpc":"2.0","method":"ready","params":{}}'; sleep 30"#;
        let args = vec!["-c".to_string(), script.to_string()];
        let env = platform::process_env();
        let p = AcpProcess::start(AcpSpawn { command: "sh", args: &args, cwd: None, env: &env, log: Arc::new(|_| {}) }, sink);
        // Wait until the trap is installed before stopping.
        loop {
            match rx.recv_timeout(std::time::Duration::from_secs(2)).expect("ready notification") {
                AcpEvent::Notification { method, .. } if method == "ready" => break,
                _ => {}
            }
        }
        p.stop_with_grace(150);
        let sig = loop {
            match rx.recv_timeout(std::time::Duration::from_secs(3)).expect("agent exit after SIGKILL") {
                AcpEvent::Exit { signal, .. } => break signal,
                _ => {}
            }
        };
        assert_eq!(sig, Some(platform::SIGKILL));
        // `on_exit` notifies the sink before storing `alive = false`, so the flag can lag the event briefly.
        eventually(|| !p.is_alive(), "process to clear alive after Exit");
    }
}
