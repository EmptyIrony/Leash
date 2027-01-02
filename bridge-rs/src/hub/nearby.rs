//! Whether an agent reached through a helper runs in a container on the bridge's own computer. How it is reached does not
//! say: a container with an sshd in it looks like any other machine. So the bridge offers a random word on a port of its own
//! loopback for a moment, and the helper fetches it from the container's host (`host.docker.internal`, which Docker Desktop,
//! OrbStack and Podman lead there). A helper on another computer, in a container or not, finds nothing there. Anything but
//! the right word means another computer, as does a container whose host cannot be reached this way; `"container": true`
//! (or false) at the agent in config.json says it by hand.

use super::Hub;
use crate::acp::{RpcError, RpcResult};
use crate::rt;
use std::io::{ErrorKind, Write};
use std::net::TcpListener;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

const TIMEOUT_MS: u64 = 15_000;

/// Whether what `fetch` brings back is the word that waited on this computer's loopback, at the port it is given.
pub(super) fn fetched_here(fetch: impl FnOnce(u16) -> RpcResult) -> RpcResult<bool> {
    let io = |e: std::io::Error| RpcError::internal(e.to_string());
    let door = TcpListener::bind(("127.0.0.1", 0)).map_err(io)?;
    let port = door.local_addr().map_err(io)?.port();
    door.set_nonblocking(true).map_err(io)?;
    let word = crate::crypto::random_hex(32);
    let over = Arc::new(AtomicBool::new(false));
    let (w, o) = (word.clone(), over.clone());
    rt::spawn("nearby", move || {
        while !o.load(Ordering::Relaxed) {
            match door.accept() {
                Ok((mut s, _)) => {
                    let _ = s.set_nonblocking(false);
                    let _ = s.set_write_timeout(Some(Duration::from_secs(1)));
                    let _ = s.write_all(w.as_bytes());
                }
                Err(e) if e.kind() == ErrorKind::WouldBlock => rt::sleep_ms(20),
                Err(_) => rt::sleep_ms(100),
            }
        }
    });
    let r = fetch(port);
    over.store(true, Ordering::Relaxed);
    Ok(r?.get("word").as_str() == Some(word.as_str()))
}

impl Hub {
    /// The agent runs in a container on this computer: it does not see this computer's files as they are, but is no other
    /// machine. Asks once per start of the agent. Blocks.
    pub fn in_container_here(&self) -> bool {
        if !self.remote { return false; }
        if let Some(said) = self.container { return said; }
        let pid = self.agent_pid();
        if let Some((of, known)) = *self.container_seen.lock().unwrap() && of == pid { return known; }
        match fetched_here(|port| self.run_helper(&["host-word".to_string(), port.to_string()], TIMEOUT_MS, None, None)) {
            Ok(known) => { *self.container_seen.lock().unwrap() = Some((pid, known)); known }
            Err(e) => { self.log(format!("whether it runs in a container here cannot be told: {}", e.message)); false }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json::Value;
    use std::io::Read;
    use std::net::TcpStream;

    #[test]
    fn only_the_word_from_this_computers_loopback_counts() {
        let fetch = |port: u16| {
            let mut word = String::new();
            TcpStream::connect(("127.0.0.1", port)).unwrap().read_to_string(&mut word).unwrap();
            word
        };
        assert!(fetched_here(|port| Ok(obj! { "word" => fetch(port) })).unwrap());
        assert!(!fetched_here(|port| { fetch(port); Ok(obj! { "word" => "0".repeat(64) }) }).unwrap(), "a wrong word");
        assert!(!fetched_here(|_| Ok(obj! { "word" => Value::Null })).unwrap(), "nothing found at the host");
        assert!(fetched_here(|_| Err(RpcError::internal("no helper"))).is_err());
    }
}
