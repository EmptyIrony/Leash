//! Hashes and AES-CBC from the RustCrypto crates, plus encodings and randomness.

// ---------- hashes ----------

use sha1::Digest;

/// SHA-1, for the WebSocket handshake.
pub fn sha1(data: &[u8]) -> [u8; 20] { sha1::Sha1::digest(data).into() }

/// SHA-256, for picture references.
pub fn sha256(data: &[u8]) -> [u8; 32] { sha2::Sha256::digest(data).into() }

// ---------- base64 / hex ----------

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const B64URL: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

fn b64_enc(data: &[u8], alpha: &[u8; 64], pad: bool) -> String {
    let mut out = String::with_capacity(data.len().div_ceil(3) * 4);
    for c in data.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        out.push(alpha[(n >> 18) as usize & 63] as char);
        out.push(alpha[(n >> 12) as usize & 63] as char);
        if c.len() > 1 { out.push(alpha[(n >> 6) as usize & 63] as char); } else if pad { out.push('='); }
        if c.len() > 2 { out.push(alpha[n as usize & 63] as char); } else if pad { out.push('='); }
    }
    out
}

pub fn base64(data: &[u8]) -> String { b64_enc(data, B64, true) }
pub fn base64url(data: &[u8]) -> String { b64_enc(data, B64URL, false) }

/// Lenient decoding like Node's `Buffer.from(s, 'base64')`: both alphabets, padding and whitespace ignored, stops at
/// the first character that is neither.
pub fn base64_decode(s: &str) -> Vec<u8> {
    let mut out = Vec::with_capacity(s.len() * 3 / 4);
    let mut acc: u32 = 0;
    let mut n = 0;
    for &c in s.as_bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            b'=' => break,
            b' ' | b'\n' | b'\r' | b'\t' => continue,
            _ => break,
        } as u32;
        acc = acc << 6 | v;
        n += 1;
        if n == 4 { out.extend_from_slice(&[(acc >> 16) as u8, (acc >> 8) as u8, acc as u8]); acc = 0; n = 0; }
    }
    match n {
        2 => out.push((acc >> 4) as u8),
        3 => out.extend_from_slice(&[(acc >> 10) as u8, (acc >> 2) as u8]),
        _ => {}
    }
    out
}

/// Byte length that `Buffer.from(s, 'base64')` would decode to, without decoding.
pub fn base64_decoded_len(s: &str) -> usize {
    let mut n = 0usize;
    for &c in s.as_bytes() {
        match c { b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'+' | b'-' | b'/' | b'_' => n += 1, b' ' | b'\n' | b'\r' | b'\t' => {}, _ => break }
    }
    n / 4 * 3 + match n % 4 { 2 => 1, 3 => 2, _ => 0 }
}

pub fn hex(data: &[u8]) -> String {
    const H: &[u8; 16] = b"0123456789abcdef";
    let mut s = String::with_capacity(data.len() * 2);
    for b in data { s.push(H[(b >> 4) as usize] as char); s.push(H[(b & 15) as usize] as char); }
    s
}

// ---------- randomness ----------

#[cfg(unix)]
pub fn random_bytes(n: usize) -> Vec<u8> {
    use std::io::Read;
    let mut buf = vec![0u8; n];
    std::fs::File::open("/dev/urandom").and_then(|mut f| f.read_exact(&mut buf)).expect("/dev/urandom");
    buf
}

#[cfg(windows)]
pub fn random_bytes(n: usize) -> Vec<u8> {
    #[link(name = "advapi32")]
    unsafe extern "system" { fn SystemFunction036(buf: *mut u8, len: u32) -> u8; }
    let mut buf = vec![0u8; n];
    let ok = unsafe { SystemFunction036(buf.as_mut_ptr(), n as u32) };
    assert!(ok != 0, "RtlGenRandom failed");
    buf
}

pub fn random_hex(n: usize) -> String { hex(&random_bytes(n)) }
pub fn random_b64url(n: usize) -> String { base64url(&random_bytes(n)) }

/// `crypto.randomUUID()`
pub fn uuid() -> String {
    let mut b = random_bytes(16);
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    let h = hex(&b);
    format!("{}-{}-{}-{}-{}", &h[..8], &h[8..12], &h[12..16], &h[16..20], &h[20..])
}

pub fn timing_safe_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() { return false; }
    let mut d = 0u8;
    for (x, y) in a.iter().zip(b) { d |= x ^ y; }
    d == 0
}

// ---------- AES-CBC (Bark's encrypted pushes) ----------

fn cbc_pkcs7<C>(key: &[u8], iv: &[u8], data: &[u8]) -> Vec<u8>
where
    C: aes::cipher::BlockCipherEncrypt + aes::cipher::KeyInit,
    cbc::Encryptor<C>: aes::cipher::KeyIvInit + aes::cipher::BlockModeEncrypt,
{
    use aes::cipher::{BlockModeEncrypt, KeyIvInit, block_padding::Pkcs7};
    cbc::Encryptor::<C>::new_from_slices(key, iv).expect("lengths checked").encrypt_padded_vec::<Pkcs7>(data)
}

/// AES-{128,192,256}-CBC with PKCS#7 padding, like Node's `createCipheriv('aes-N-cbc', key, iv)`.
pub fn aes_cbc_encrypt(key: &[u8], iv: &[u8], data: &[u8]) -> Result<Vec<u8>, String> {
    if iv.len() != 16 { return Err("Invalid initialization vector".into()); }
    Ok(match key.len() {
        16 => cbc_pkcs7::<aes::Aes128>(key, iv, data),
        24 => cbc_pkcs7::<aes::Aes192>(key, iv, data),
        32 => cbc_pkcs7::<aes::Aes256>(key, iv, data),
        n => return Err(format!("Invalid key length {n}")),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn known_vectors() {
        assert_eq!(hex(&sha1(b"abc")), "a9993e364706816aba3e25717850c26c9cd0d89d");
        assert_eq!(hex(&sha256(b"abc")), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        assert_eq!(hex(&sha256(&[b'a'; 1000])), "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3");
        assert_eq!(base64(b"hello!?"), "aGVsbG8hPw==");
        assert_eq!(base64url(&[0xfb, 0xff]), "-_8");
        assert_eq!(base64_decode("aGVsbG8hPw=="), b"hello!?");
        assert_eq!(base64_decoded_len("aGVsbG8hPw=="), 7);
        // FIPS-197 C.3 and C.1: one block with a zero IV is the plain block cipher, then a padding block
        let key: Vec<u8> = (0u8..32).collect();
        let block = [0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff];
        let ct = aes_cbc_encrypt(&key, &[0; 16], &block).unwrap();
        assert_eq!((hex(&ct[..16]), ct.len()), ("8ea2b7ca516745bfeafc49904b496089".into(), 32));
        assert_eq!(hex(&aes_cbc_encrypt(&key[..16], &[0; 16], &block).unwrap()[..16]), "69c4e0d86a7b0430d8cdb78070b4c55a");
        assert!(aes_cbc_encrypt(&key[..20], &[0; 16], &block).is_err());
        let u = uuid();
        assert_eq!(u.len(), 36);
        assert_eq!(&u[14..15], "4");
    }
}
