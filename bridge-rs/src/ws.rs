//! WebSocket (RFC 6455), server side: the handshake and frames. No extensions (no permessage-deflate).

use crate::crypto;
use std::io::{self, BufRead, Read, Write};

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

pub const OP_CONT: u8 = 0;
pub const OP_TEXT: u8 = 1;
pub const OP_BINARY: u8 = 2;
pub const OP_CLOSE: u8 = 8;
pub const OP_PING: u8 = 9;
pub const OP_PONG: u8 = 10;

#[derive(Debug, PartialEq)]
pub enum Message { Text(String), Binary(Vec<u8>), Ping(Vec<u8>), Pong(Vec<u8>), Close(Option<u16>) }

/// Why a connection was dropped: the close code to send.
#[derive(Debug)]
pub enum WsError { Io(io::Error), Protocol(&'static str), TooBig }

impl From<io::Error> for WsError { fn from(e: io::Error) -> Self { WsError::Io(e) } }

impl WsError {
    pub fn close_code(&self) -> Option<u16> { match self { WsError::Io(_) => None, WsError::Protocol(_) => Some(1002), WsError::TooBig => Some(1009) } }
}

/// Reads a client's frames into messages (fragments joined, control frames passed through).
pub struct Reader<R> { r: R, max: usize, frag: Option<(u8, Vec<u8>)> }

impl<R: Read> Reader<R> {
    pub fn new(r: R, max_payload: usize) -> Self { Reader { r, max: max_payload, frag: None } }

    pub fn next(&mut self) -> Result<Option<Message>, WsError> {
        loop {
            let mut h = [0u8; 2];
            match self.r.read_exact(&mut h) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
                Err(e) => return Err(e.into()),
            }
            let fin = h[0] & 0x80 != 0;
            if h[0] & 0x70 != 0 { return Err(WsError::Protocol("reserved bits set")); }
            let op = h[0] & 0x0f;
            if h[1] & 0x80 == 0 { return Err(WsError::Protocol("client frame not masked")); }
            let mut len = (h[1] & 0x7f) as u64;
            if len == 126 { let mut b = [0u8; 2]; self.r.read_exact(&mut b)?; len = u16::from_be_bytes(b) as u64; }
            else if len == 127 { let mut b = [0u8; 8]; self.r.read_exact(&mut b)?; len = u64::from_be_bytes(b); }
            let control = op >= 8;
            if control && (len > 125 || !fin) { return Err(WsError::Protocol("bad control frame")); }
            let have = self.frag.as_ref().map(|f| f.1.len()).unwrap_or(0) as u64;
            if have + len > self.max as u64 { return Err(WsError::TooBig); }
            let mut mask = [0u8; 4];
            self.r.read_exact(&mut mask)?;
            let mut data = vec![0u8; len as usize];
            self.r.read_exact(&mut data)?;
            for (i, b) in data.iter_mut().enumerate() { *b ^= mask[i & 3]; }
            match op {
                OP_PING => return Ok(Some(Message::Ping(data))),
                OP_PONG => return Ok(Some(Message::Pong(data))),
                OP_CLOSE => return Ok(Some(Message::Close(if data.len() >= 2 { Some(u16::from_be_bytes([data[0], data[1]])) } else { None }))),
                OP_TEXT | OP_BINARY => {
                    if self.frag.is_some() { return Err(WsError::Protocol("new message inside a fragmented one")); }
                    if fin { return Ok(Some(finish(op, data))); }
                    self.frag = Some((op, data));
                }
                OP_CONT => {
                    let Some((fop, mut buf)) = self.frag.take() else { return Err(WsError::Protocol("continuation with nothing to continue")) };
                    buf.extend_from_slice(&data);
                    if fin { return Ok(Some(finish(fop, buf))); }
                    self.frag = Some((fop, buf));
                }
                _ => return Err(WsError::Protocol("unknown opcode")),
            }
        }
    }
}

fn finish(op: u8, data: Vec<u8>) -> Message {
    if op == OP_TEXT { Message::Text(String::from_utf8(data).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned())) } else { Message::Binary(data) }
}

/// One unmasked server frame.
pub fn write_frame(w: &mut impl Write, op: u8, data: &[u8]) -> io::Result<()> {
    let mut head = Vec::with_capacity(10);
    head.push(0x80 | op);
    let n = data.len();
    if n < 126 { head.push(n as u8); }
    else if n <= 0xffff { head.push(126); head.extend_from_slice(&(n as u16).to_be_bytes()); }
    else { head.push(127); head.extend_from_slice(&(n as u64).to_be_bytes()); }
    w.write_all(&head)?;
    w.write_all(data)?;
    w.flush()
}

pub fn close_payload(code: u16) -> Vec<u8> { code.to_be_bytes().to_vec() }

/// A client frame (masked), for tests and the relay's own client.
pub fn write_client_frame(w: &mut impl Write, op: u8, fin: bool, data: &[u8]) -> io::Result<()> {
    let mask = crypto::random_bytes(4);
    let mut head = vec![if fin { 0x80 } else { 0 } | op];
    let n = data.len();
    if n < 126 { head.push(0x80 | n as u8); }
    else if n <= 0xffff { head.push(0x80 | 126); head.extend_from_slice(&(n as u16).to_be_bytes()); }
    else { head.push(0x80 | 127); head.extend_from_slice(&(n as u64).to_be_bytes()); }
    head.extend_from_slice(&mask);
    w.write_all(&head)?;
    let masked: Vec<u8> = data.iter().enumerate().map(|(i, b)| b ^ mask[i & 3]).collect();
    w.write_all(&masked)?;
    w.flush()
}

/// Read one server frame (unmasked): (opcode, payload). For tests and clients.
pub fn read_server_frame(r: &mut impl Read) -> io::Result<(u8, Vec<u8>)> {
    let mut h = [0u8; 2];
    r.read_exact(&mut h)?;
    let mut len = (h[1] & 0x7f) as u64;
    if len == 126 { let mut b = [0u8; 2]; r.read_exact(&mut b)?; len = u16::from_be_bytes(b) as u64; }
    else if len == 127 { let mut b = [0u8; 8]; r.read_exact(&mut b)?; len = u64::from_be_bytes(b); }
    let mut data = vec![0u8; len as usize];
    r.read_exact(&mut data)?;
    Ok((h[0] & 0x0f, data))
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

    #[test]
    fn frames_round_trip() {
        let mut buf = Vec::new();
        write_client_frame(&mut buf, OP_TEXT, false, "héllo ".as_bytes()).unwrap();
        write_client_frame(&mut buf, OP_PING, true, b"p").unwrap();
        write_client_frame(&mut buf, OP_CONT, true, &vec![b'x'; 70000]).unwrap();
        write_client_frame(&mut buf, OP_CLOSE, true, &close_payload(1000)).unwrap();
        let mut r = Reader::new(&buf[..], 1 << 20);
        assert_eq!(r.next().unwrap(), Some(Message::Ping(b"p".to_vec())));
        match r.next().unwrap() { Some(Message::Text(t)) => { assert!(t.starts_with("héllo ")); assert_eq!(t.len(), 7 + 70000); } m => panic!("{:?}", m) }
        assert_eq!(r.next().unwrap(), Some(Message::Close(Some(1000))));
        assert_eq!(r.next().unwrap(), None);
        // too big, unmasked
        let mut buf = Vec::new();
        write_client_frame(&mut buf, OP_TEXT, true, &[0u8; 300]).unwrap();
        assert!(matches!(Reader::new(&buf[..], 100).next(), Err(WsError::TooBig)));
        let mut out = Vec::new();
        write_frame(&mut out, OP_TEXT, b"hi").unwrap();
        assert!(matches!(Reader::new(&out[..], 100).next(), Err(WsError::Protocol(_))));
        assert_eq!(read_server_frame(&mut &out[..]).unwrap(), (OP_TEXT, b"hi".to_vec()));
    }
}
