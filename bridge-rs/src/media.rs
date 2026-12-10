//! Pictures stay on the bridge until a phone asks. Every update sent to a phone carries a reference where the log has
//! image bytes ({type:'image', mimeType, ref, size, width?, height?}); bridge/media serves the bytes in slices, so no
//! frame is so large that the pings queued behind it time the connection out.

use crate::crypto;
use crate::json::{Map, Value};

/// Most characters of base64 one bridge/media result carries (see media.mjs for the sum behind it).
pub const MEDIA_CHUNK: usize = 128 * 1024;

#[derive(Clone, Debug, PartialEq)]
pub struct Found { pub r#ref: String, pub mime_type: String, pub data: String }

fn u16be(b: &[u8], i: usize) -> u32 { (b[i] as u32) << 8 | b[i + 1] as u32 }
fn u16le(b: &[u8], i: usize) -> u32 { (b[i + 1] as u32) << 8 | b[i] as u32 }
fn u32be(b: &[u8], i: usize) -> u32 { u16be(b, i) << 16 | u16be(b, i + 2) }
fn u32le(b: &[u8], i: usize) -> u32 { u16le(b, i + 2) << 16 | u16le(b, i) }
fn u24le(b: &[u8], i: usize) -> u32 { (b[i + 2] as u32) << 16 | u16le(b, i) }

/// JPEG: the size from the first frame header, swapped when EXIF orientation turns the picture on its side.
fn jpeg_size(b: &[u8]) -> Option<(u32, u32)> {
    let mut orientation = 1;
    let mut i = 2;
    while i + 4 <= b.len() {
        if b[i] != 0xff { return None; }
        let marker = b[i + 1];
        if marker == 0xff { i += 1; continue; }
        if marker == 0x01 || (0xd0..=0xd8).contains(&marker) { i += 2; continue; }
        if marker == 0xd9 || marker == 0xda { return None; }
        let len = u16be(b, i + 2) as usize;
        if len < 2 { return None; }
        if (0xc0..=0xcf).contains(&marker) && marker != 0xc4 && marker != 0xc8 && marker != 0xcc {
            if i + 9 > b.len() { return None; }
            let (h, w) = (u16be(b, i + 5), u16be(b, i + 7));
            return Some(if orientation >= 5 { (h, w) } else { (w, h) });
        }
        if marker == 0xe1 {
            let end = (i + 2 + len).min(b.len());
            let start = (i + 4).min(end);
            if let Some(o) = exif_orientation(&b[start..end]) { orientation = o; }
        }
        i += 2 + len;
    }
    None
}

fn exif_orientation(seg: &[u8]) -> Option<u32> {
    if seg.len() < 14 || &seg[..6] != b"Exif\0\0" { return None; }
    let t = &seg[6..];
    let le = match &t[..2] { b"II" => true, b"MM" => false, _ => return None };
    let u16_ = |o: usize| if le { u16le(t, o) } else { u16be(t, o) };
    let dir = (if le { u32le(t, 4) } else { u32be(t, 4) }) as usize;
    if dir + 2 > t.len() { return None; }
    let n = u16_(dir);
    let mut o = dir + 2;
    let mut k = 0;
    while k < n && o + 12 <= t.len() {
        if u16_(o) == 0x0112 {
            let v = u16_(o + 8);
            return if (1..=8).contains(&v) { Some(v) } else { None };
        }
        k += 1;
        o += 12;
    }
    None
}

fn webp_size(b: &[u8]) -> Option<(u32, u32)> {
    let chunk = b.get(12..16)?;
    if chunk == b"VP8 " && b.len() >= 30 && b[23] == 0x9d && b[24] == 0x01 && b[25] == 0x2a {
        return Some((u16le(b, 26) & 0x3fff, u16le(b, 28) & 0x3fff));
    }
    if chunk == b"VP8L" && b.len() >= 25 && b[20] == 0x2f {
        let bits = u32le(b, 21);
        return Some(((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1));
    }
    if chunk == b"VP8X" && b.len() >= 30 { return Some((u24le(b, 24) + 1, u24le(b, 27) + 1)); }
    None
}

/// (width, height) in pixels as displayed, from the header of a PNG, JPEG, GIF or WebP.
pub fn image_size(b: &[u8]) -> Option<(u32, u32)> {
    let r = if b.len() >= 24 && u32be(b, 0) == 0x89504e47 && &b[12..16] == b"IHDR" {
        Some((u32be(b, 16), u32be(b, 20)))
    } else if b.len() >= 10 && (&b[..6] == b"GIF87a" || &b[..6] == b"GIF89a") {
        Some((u16le(b, 6), u16le(b, 8)))
    } else if b.len() >= 16 && &b[..4] == b"RIFF" && &b[8..12] == b"WEBP" {
        webp_size(b)
    } else if b.len() >= 4 && b[0] == 0xff && b[1] == 0xd8 {
        jpeg_size(b)
    } else { None };
    r.filter(|&(w, h)| w > 0 && h > 0)
}

/// The ref a picture's base64 goes by.
pub fn media_ref(data: &str) -> String {
    let mut s = crypto::base64url(&crypto::sha256(data.as_bytes()));
    s.truncate(32);
    format!("m_{}", s)
}

fn reference(data: &str, mime: &Value, keep: Option<&Map>, found: &mut Vec<Found>) -> Value {
    let r = media_ref(data);
    let bytes = crypto::base64_decode(data);
    let dims = image_size(&bytes);
    let mime = mime.as_str().filter(|s| !s.is_empty()).unwrap_or("application/octet-stream").to_string();
    let mut out = Map::new();
    if let Some(k) = keep {
        for (key, v) in k.iter() { if key != "data" && key != "width" && key != "height" { out.insert(key.clone(), v.clone()); } }
    }
    out.insert("type", "image");
    out.insert("mimeType", mime.as_str());
    out.insert("ref", r.as_str());
    out.insert("size", bytes.len());
    if let Some((w, h)) = dims { out.insert("width", w); out.insert("height", h); }
    found.push(Found { r#ref: r, mime_type: mime, data: data.to_string() });
    Value::Object(out)
}

fn filled(v: &Value) -> Option<&str> { v.as_str().filter(|s| !s.is_empty()) }

/// The changed copy of `v` with every image's bytes replaced by a reference; None when it holds none.
fn strip(v: &Value, found: &mut Vec<Found>) -> Option<Value> {
    match v {
        Value::Object(m) => {
            if v.get("type").as_str() == Some("image") {
                if let Some(d) = filled(v.get("data")) { return Some(reference(d, v.get("mimeType"), Some(m), found)); }
                let src = v.get("source");
                if src.get("type").as_str() == Some("base64") {
                    if let Some(d) = filled(src.get("data")) { return Some(reference(d, src.get("media_type"), None, found)); }
                }
                if let Some(d) = filled(v.get("file").get("base64")) { return Some(reference(d, v.get("file").get("type"), None, found)); }
            }
            if v.get("type").as_str() == Some("resource") {
                let res = v.get("resource");
                if let Some(d) = filled(res.get("blob")) {
                    if res.get("mimeType").to_js_string().starts_with("image/") {
                        let mut keep = Map::new();
                        if res.get("uri").truthy() { keep.insert("uri", res.get("uri").clone()); }
                        return Some(reference(d, res.get("mimeType"), Some(&keep), found));
                    }
                }
            }
            let mut out: Option<Map> = None;
            for (k, x) in m.iter() {
                if let Some(n) = strip(x, found) { out.get_or_insert_with(|| m.clone()).insert(k.clone(), n); }
            }
            out.map(Value::Object)
        }
        Value::Array(a) => {
            let mut out: Option<Vec<Value>> = None;
            for (i, x) in a.iter().enumerate() {
                if let Some(n) = strip(x, found) { out.get_or_insert_with(|| a.clone())[i] = n; }
            }
            out.map(Value::Array)
        }
        _ => None,
    }
}

/// claude-agent-acp's PostToolUse report repeats the whole tool result in _meta.claudeCode.toolResponse. Phones read
/// none of it; only its small status markers stay.
fn without_tool_response(update: &Value) -> Option<Value> {
    let cc = update.get("_meta").get("claudeCode");
    if !cc.truthy() || !cc.has("toolResponse") { return None; }
    let r = cc.get("toolResponse");
    let mut rest = cc.clone();
    rest.remove("toolResponse");
    let mut markers = Map::new();
    if let Some(s) = r.get("status").as_str() { markers.insert("status", s); }
    if let Some(b) = r.get("isAsync").as_bool() { markers.insert("isAsync", b); }
    if !markers.is_empty() { rest.set("toolResponse", Value::Object(markers)); }
    let mut u = update.clone();
    let mut meta = update.get("_meta").clone();
    meta.set("claudeCode", rest);
    u.set("_meta", meta);
    Some(u)
}

/// What a phone gets in place of a logged update, and the pictures it refers to.
pub fn phone_update(update: &Value) -> (Value, Vec<Found>) {
    let mut images = Vec::new();
    let base = without_tool_response(update);
    let src = base.as_ref().unwrap_or(update);
    let out = strip(src, &mut images).or(base).unwrap_or_else(|| update.clone());
    (out, images)
}

/// As phone_update, but None when the update goes as it is (no copy made).
pub fn phone_update_changed(update: &Value) -> Option<(Value, Vec<Found>)> {
    let mut images = Vec::new();
    let base = without_tool_response(update);
    let src = base.as_ref().unwrap_or(update);
    match strip(src, &mut images) { Some(v) => Some((v, images)), None => base.map(|b| (b, images)) }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sizes() {
        let mut png = vec![0x89, b'P', b'N', b'G', 13, 10, 26, 10, 0, 0, 0, 13];
        png.extend_from_slice(b"IHDR");
        png.extend_from_slice(&[0, 0, 1, 0, 0, 0, 0, 200]);
        assert_eq!(image_size(&png), Some((256, 200)));
        let gif = b"GIF89a\x10\x00\x20\x00";
        assert_eq!(image_size(gif), Some((16, 32)));
        // JPEG with EXIF orientation 6 then SOF0 100x50 (h=50 w=100) -> shown 50x100
        let mut j = vec![0xff, 0xd8, 0xff, 0xe1];
        let mut exif = b"Exif\0\0II\x2a\x00\x08\x00\x00\x00\x01\x00".to_vec();
        exif.extend_from_slice(&[0x12, 0x01, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0]);
        let len = exif.len() + 2;
        j.extend_from_slice(&[(len >> 8) as u8, len as u8]);
        j.extend_from_slice(&exif);
        j.extend_from_slice(&[0xff, 0xc0, 0, 11, 8, 0, 50, 0, 100, 3]);
        assert_eq!(image_size(&j), Some((50, 100)));
    }

    #[test]
    fn golden_phone_update() {
        for (i, c) in crate::golden::fixture("media_phone_update").iter().enumerate() {
            let (u, imgs) = phone_update(c.get("in"));
            let found: Vec<Value> = imgs.iter().map(|f| obj! { "ref" => f.r#ref.as_str(), "mimeType" => f.mime_type.as_str(), "data" => f.data.as_str() }).collect();
            crate::golden::same(&obj! { "update" => u, "images" => found }, c.get("out"), &format!("case {}", i));
        }
        for (i, c) in crate::golden::fixture("media_image_size").iter().enumerate() {
            let b: Vec<u8> = c.get("in").items().iter().map(|x| x.as_u64().unwrap() as u8).collect();
            let got = match image_size(&b) { Some((w, h)) => obj! { "width" => w, "height" => h }, None => Value::Null };
            crate::golden::same(&got, c.get("out"), &format!("size {}", i));
        }
    }
}
