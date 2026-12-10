//! The HTTP side of a WebSocket upgrade: the request head and the 101 answer. Frames are tungstenite's.
//! No extensions (no permessage-deflate).

use crate::crypto;
use std::io::{self, BufRead};

pub const GUID: &str = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";

/// An HTTP request's head.
#[derive(Debug, Default)]
pub struct Request { pub method: String, pub target: String, pub headers: Vec<(String, String)> }

impl Request {
    /// A header, by case-insensitive name.
    pub fn header(&self, name: &str) -> Option<&str> { self.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str()) }
    pub fn path(&self) -> &str { self.target.split(['?', '#']).next().unwrap_or("") }
    /// A query parameter, decoded (URLSearchParams.get).
    pub fn query(&self, name: &str) -> Option<String> {
        let q = self.target.split('#').next()?.split_once('?')?.1;
        for pair in q.split('&') {
            let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
            let dec = |s: &str| crate::platform::decode_uri_component(&s.replace('+', " ")).unwrap_or_else(|| s.to_string());
            if dec(k) == name { return Some(dec(v)); }
        }
        None
    }
}

/// Read a request head (at most 64 KB of it). None: the connection closed first.
pub fn read_request(r: &mut impl BufRead) -> io::Result<Option<Request>> {
    let mut req = Request::default();
    let mut total = 0;
    let mut first = true;
    loop {
        let mut line = String::new();
        let n = r.read_line(&mut line)?;
        if n == 0 { return if first { Ok(None) } else { Err(io::Error::new(io::ErrorKind::UnexpectedEof, "head cut short")) }; }
        total += n;
        if total > 65536 { return Err(io::Error::new(io::ErrorKind::InvalidData, "head too large")); }
        let line = line.trim_end_matches(['\r', '\n']);
        if first {
            if line.is_empty() { continue; }
            let mut it = line.split(' ');
            req.method = it.next().unwrap_or("").to_string();
            req.target = it.next().unwrap_or("").to_string();
            first = false;
            continue;
        }
        if line.is_empty() { return Ok(Some(req)); }
        if let Some((k, v)) = line.split_once(':') { req.headers.push((k.trim().to_string(), v.trim().to_string())); }
    }
}

/// Sec-WebSocket-Accept for a key.
pub fn accept_key(key: &str) -> String { crypto::base64(&crypto::sha1(format!("{}{}", key, GUID).as_bytes())) }

/// The 101 answer to a valid upgrade request, or None when it is not one.
pub fn handshake(req: &Request) -> Option<String> {
    if !req.method.eq_ignore_ascii_case("GET") { return None; }
    if !req.header("upgrade").is_some_and(|u| u.eq_ignore_ascii_case("websocket")) { return None; }
    let key = req.header("sec-websocket-key")?;
    if crypto::base64_decode(key).len() != 16 { return None; }
    if !matches!(req.header("sec-websocket-version"), Some("13" | "8")) { return None; }
    Some(format!("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: {}\r\n\r\n", accept_key(key)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accept_key_rfc_example() {
        assert_eq!(accept_key("dGhlIHNhbXBsZSBub25jZQ=="), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=");
    }

    #[test]
    fn request_head_and_query() {
        let raw = b"GET /ws?token=a%2Bb&x=1 HTTP/1.1\r\nHost: h\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
        let req = read_request(&mut &raw[..]).unwrap().unwrap();
        assert_eq!(req.path(), "/ws");
        assert_eq!(req.query("token").as_deref(), Some("a+b"));
        assert_eq!(req.header("upgrade"), Some("websocket"));
        assert!(handshake(&req).unwrap().contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="));
    }
}
