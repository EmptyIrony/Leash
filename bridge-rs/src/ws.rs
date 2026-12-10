//! The HTTP side of a WebSocket upgrade: the request head (parsed by httparse) and the 101 answer. Frames are
//! tungstenite's.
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
        form_urlencoded::parse(q.as_bytes()).find(|(k, _)| k == name).map(|(_, v)| v.into_owned())
    }
}

const MAX_HEAD: usize = 65536;
const MAX_HEADERS: usize = 100;

/// The raw bytes of a message head, read line by line so nothing past it (a body, early frames) is taken out of `r`.
/// Leading empty lines are skipped. None: the connection closed before the first byte.
pub fn read_head(r: &mut impl BufRead) -> io::Result<Option<Vec<u8>>> {
    let mut head = Vec::new();
    loop {
        let start = head.len();
        let n = r.read_until(b'\n', &mut head)?;
        if n == 0 { return if head.is_empty() { Ok(None) } else { Err(io::Error::new(io::ErrorKind::UnexpectedEof, "head cut short")) }; }
        if head.len() > MAX_HEAD { return Err(io::Error::new(io::ErrorKind::InvalidData, "head too large")); }
        let line = &head[start..];
        if line == b"\r\n" || line == b"\n" {
            if start == 0 { head.clear(); continue; }
            return Ok(Some(head));
        }
    }
}

fn bad(e: impl std::fmt::Display) -> io::Error { io::Error::new(io::ErrorKind::InvalidData, e.to_string()) }

fn headers_of(hs: &[httparse::Header]) -> Vec<(String, String)> {
    hs.iter().map(|h| (h.name.to_string(), String::from_utf8_lossy(h.value).trim().to_string())).collect()
}

/// Read a request head (at most 64 KB of it), parsed by httparse. None: the connection closed first.
pub fn read_request(r: &mut impl BufRead) -> io::Result<Option<Request>> {
    let Some(head) = read_head(r)? else { return Ok(None) };
    let mut hs = [httparse::EMPTY_HEADER; MAX_HEADERS];
    let mut req = httparse::Request::new(&mut hs);
    match req.parse(&head).map_err(bad)? {
        httparse::Status::Complete(_) => {}
        httparse::Status::Partial => return Err(bad("incomplete request head")),
    }
    Ok(Some(Request { method: req.method.unwrap_or("").to_string(), target: req.path.unwrap_or("").to_string(), headers: headers_of(req.headers) }))
}

/// Read a response head: (status, headers).
pub fn read_response(r: &mut impl BufRead) -> io::Result<(u16, Vec<(String, String)>)> {
    let head = read_head(r)?.ok_or_else(|| io::Error::new(io::ErrorKind::UnexpectedEof, "no response"))?;
    let mut hs = [httparse::EMPTY_HEADER; MAX_HEADERS];
    let mut res = httparse::Response::new(&mut hs);
    match res.parse(&head).map_err(bad)? {
        httparse::Status::Complete(_) => Ok((res.code.unwrap_or(0), headers_of(res.headers))),
        httparse::Status::Partial => Err(bad("incomplete response head")),
    }
}

/// Sec-WebSocket-Accept for a key.
pub fn accept_key(key: &str) -> String { crypto::base64(&crypto::sha1(format!("{}{}", key, GUID).as_bytes())) }

/// The 101 answer to a valid upgrade request, or None when it is not one.
pub fn handshake(req: &Request) -> Option<String> {
    if !req.method.eq_ignore_ascii_case("GET") { return None; }
    if !req.header("upgrade").is_some_and(|u| u.eq_ignore_ascii_case("websocket")) { return None; }
    let key = req.header("sec-websocket-key")?;
    // like ws: 16 bytes in canonical base64
    if !(key.len() == 24 && key.ends_with("==") && key[..22].bytes().all(|c| c.is_ascii_alphanumeric() || c == b'+' || c == b'/')) { return None; }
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
        let q = |t: &str, k: &str| Request { target: t.into(), ..Default::default() }.query(k);
        // what URLSearchParams gives
        assert_eq!(q("/ws?token=a+b%zz%C3%A9&token=2#x=1", "token").as_deref(), Some("a b%zzé"));
        assert_eq!(q("/ws?token=%FF", "token").as_deref(), Some("\u{FFFD}"));
        assert_eq!(q("/ws?x#token=1", "token"), None);
        assert_eq!(req.header("upgrade"), Some("websocket"));
        assert!(handshake(&req).unwrap().contains("s3pPLMBiTxaQ9kYGzzhZRbK+xOo="));
        // leading empty lines, a body left in the reader, bare LF
        let raw = b"\r\nPOST /mcp HTTP/1.1\nContent-Length: 2\n\n{}";
        let mut r = &raw[..];
        let req = read_request(&mut r).unwrap().unwrap();
        assert_eq!((req.method.as_str(), req.header("content-length")), ("POST", Some("2")));
        assert_eq!(r, b"{}");
        assert!(read_request(&mut &b""[..]).unwrap().is_none());
        assert!(read_request(&mut &b"GET / HTTP/1.1\r\nBad Header\r\n\r\n"[..]).is_err());
        let (code, hs) = read_response(&mut &b"HTTP/1.1 201 Created\r\nX-Back:  yes \r\n\r\nbody"[..]).unwrap();
        assert_eq!((code, hs), (201, vec![("X-Back".to_string(), "yes".to_string())]));
    }
}
