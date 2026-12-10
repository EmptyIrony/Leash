//! Hashes and AES-CBC from the RustCrypto crates, base64 and hex from their crates, randomness from getrandom.

// ---------- hashes ----------

use sha1::Digest;

/// SHA-1, for the WebSocket handshake.
pub fn sha1(data: &[u8]) -> [u8; 20] { sha1::Sha1::digest(data).into() }

/// SHA-256, for picture references.
pub fn sha256(data: &[u8]) -> [u8; 32] { sha2::Sha256::digest(data).into() }

// ---------- base64 / hex ----------

use base64::Engine as _;
use base64::engine::general_purpose::{self as b64, GeneralPurpose};

/// Decodes what is left after Node's leniency is applied (see `base64_decode`): no padding, loose trailing bits.
const B64_LENIENT: GeneralPurpose = GeneralPurpose::new(&base64::alphabet::STANDARD, b64::NO_PAD.with_decode_allow_trailing_bits(true));

pub fn base64(data: &[u8]) -> String { b64::STANDARD.encode(data) }
pub fn base64url(data: &[u8]) -> String { b64::URL_SAFE_NO_PAD.encode(data) }

fn b64_char(c: &u8) -> bool { c.is_ascii_alphanumeric() || matches!(c, b'+' | b'/' | b'-' | b'_') }

/// Lenient decoding like Node's `Buffer.from(s, 'base64')`: both alphabets, stops at `=`, any other character is
/// skipped, and a lone sixth bit group at the end is dropped.
pub fn base64_decode(s: &str) -> Vec<u8> {
    let mut t: Vec<u8> = s.bytes()
        .take_while(|c| *c != b'=')
        .filter(b64_char)
        .map(|c| match c { b'-' => b'+', b'_' => b'/', c => c })
        .collect();
    if t.len() % 4 == 1 { t.pop(); }
    B64_LENIENT.decode(&t).unwrap_or_default()
}

/// Byte length that `Buffer.from(s, 'base64')` would decode to, without decoding.
pub fn base64_decoded_len(s: &str) -> usize {
    let n = s.bytes().take_while(|c| *c != b'=').filter(b64_char).count();
    n / 4 * 3 + match n % 4 { 2 => 1, 3 => 2, _ => 0 }
}

pub fn hex(data: &[u8]) -> String { hex::encode(data) }

// ---------- randomness ----------

/// Bytes from the OS's generator (getrandom).
pub fn random_bytes(n: usize) -> Vec<u8> {
    let mut buf = vec![0u8; n];
    getrandom::fill(&mut buf).expect("the OS random generator failed");
    buf
}

pub fn random_hex(n: usize) -> String { hex(&random_bytes(n)) }
pub fn random_b64url(n: usize) -> String { base64url(&random_bytes(n)) }

/// `crypto.randomUUID()`: a version 4 UUID, lowercase and hyphenated.
pub fn uuid() -> String {
    let mut b = [0u8; 16];
    getrandom::fill(&mut b).expect("the OS random generator failed");
    uuid::Builder::from_random_bytes(b).into_uuid().hyphenated().to_string()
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
        // the same bytes as Node 22's Buffer.from(s, 'base64')
        assert_eq!(base64_decode(" aGVs\nbG8h-_8x!ignored"), [104, 101, 108, 108, 111, 33, 251, 255, 49, 138, 9, 232, 173, 231]);
        assert_eq!(base64_decoded_len(" aGVs\nbG8h-_8x!ignored"), 14);
        assert_eq!(base64_decode("ab=cd"), [105]);
        assert_eq!(base64_decode("aGVsbG8hPwAAAAB").len(), 11);
        assert_eq!(base64_decode("aGVsbG8hPwA"), b"hello!?\0");
        assert_eq!(base64_decode("aGVsbG8hPwAAA"), b"hello!?\0\0");
        assert_eq!(hex(&[0, 0xab, 0xff]), "00abff");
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
        assert!(matches!(&u[19..20], "8" | "9" | "a" | "b") && u.chars().all(|c| c == '-' || c.is_ascii_hexdigit() && !c.is_ascii_uppercase()), "{u}");
        assert_ne!(random_bytes(16), random_bytes(16));
    }
}
