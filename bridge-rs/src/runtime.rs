//! The JavaScript runtime the bridge carries: Bun (https://bun.sh). A release build embeds the official Bun zip for its
//! target (build.rs) and unpacks it once under <config_dir>/runtime/, so nothing has to be installed: it runs the sidecar
//! (extensions, outbound HTTPS), helper.mjs and the npm ACP adapters. $LEASH_BUN names another bun; a build without
//! the zip (plain cargo build, no tools/fetch-bun.sh) uses bun on PATH.

use crate::platform::{self, Platform};

include!(concat!(env!("OUT_DIR"), "/bun_embed.rs"));

/// Before every script: no installing from npm behind the user's back, no .env from the working directory.
pub const RUN_FLAGS: [&str; 2] = ["--no-install", "--no-env-file"];

/// [bun, flags…, script]: how the bridge runs a JS file.
pub fn script_command(bun: &str, script: &str) -> Vec<String> {
    std::iter::once(bun).chain(RUN_FLAGS).chain(std::iter::once(script)).map(String::from).collect()
}

#[derive(Clone, Debug, PartialEq)]
pub struct Bun {
    pub path: String,
    /// It is the one built into this binary (its version is BUN_VERSION; the file may not be unpacked yet).
    pub builtin: bool,
}

/// The Bun to run: $LEASH_BUN, the built-in one (unpacked now when `unpack`; doctor only looks), or bun on PATH.
pub fn locate(config_dir: &str, unpack: bool, log: &dyn Fn(String)) -> Option<Bun> {
    if let Some(p) = std::env::var("LEASH_BUN").ok().filter(|s| !s.is_empty()) { return Some(Bun { path: p, builtin: false }); }
    if let Some(zip) = BUN_ZIP {
        match entry(zip) {
            Ok(e) => {
                let path = unpacked_path(config_dir, &e);
                if !unpack { return Some(Bun { path, builtin: true }); }
                match unpack_to(zip, &e, &path) {
                    Ok(()) => return Some(Bun { path, builtin: true }),
                    Err(err) => log(format!("cannot unpack the built-in Bun to {}: {}", path, err)),
                }
            }
            Err(err) => log(format!("the built-in Bun is unreadable: {}", err)),
        }
    }
    platform::find_command("bun").map(|path| Bun { path, builtin: false })
}

/// <config_dir>/runtime/bun-<version>-<crc>/bun[.exe]: a new build never overwrites a Bun that may be running.
fn unpacked_path(config_dir: &str, e: &Entry) -> String {
    let p = Platform::current();
    let dir = format!("bun-{}-{:08x}", if BUN_VERSION.is_empty() { "x" } else { BUN_VERSION }, e.crc);
    platform::join(p, &[config_dir, "runtime", &dir, if cfg!(windows) { "bun.exe" } else { "bun" }])
}

fn unpack_to(zip: &[u8], e: &Entry, path: &str) -> Result<(), String> {
    if std::fs::metadata(path).map(|m| m.len() == e.size as u64).unwrap_or(false) { return Ok(()); }
    let bytes = inflate(zip, e)?;
    let dir = std::path::Path::new(path).parent().ok_or("no parent folder")?;
    std::fs::create_dir_all(dir).map_err(|x| x.to_string())?;
    let tmp = format!("{}.{}.tmp", path, std::process::id());
    std::fs::write(&tmp, &bytes).map_err(|x| x.to_string())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o755)).map_err(|x| x.to_string())?;
    }
    if let Err(x) = std::fs::rename(&tmp, path) {
        let _ = std::fs::remove_file(&tmp);
        // another bridge unpacked it meanwhile
        if !std::fs::metadata(path).map(|m| m.len() == e.size as u64).unwrap_or(false) { return Err(x.to_string()); }
    }
    Ok(())
}

// ------------------------------------------------------------ the zip (one file: bun or bun.exe in a folder)

#[derive(Clone, Debug, PartialEq)]
pub struct Entry { method: u16, crc: u32, packed: usize, size: usize, header: usize }

fn u16_at(b: &[u8], i: usize) -> Result<u16, String> { b.get(i..i + 2).map(|s| u16::from_le_bytes([s[0], s[1]])).ok_or_else(|| "truncated zip".to_string()) }
fn u32_at(b: &[u8], i: usize) -> Result<u32, String> { b.get(i..i + 4).map(|s| u32::from_le_bytes([s[0], s[1], s[2], s[3]])).ok_or_else(|| "truncated zip".to_string()) }

/// The bun executable's entry in the central directory.
pub fn entry(zip: &[u8]) -> Result<Entry, String> {
    let lo = zip.len().saturating_sub(22 + 65535);
    let end = (lo..zip.len().saturating_sub(21)).rev().find(|&i| zip[i..].starts_with(&[0x50, 0x4b, 0x05, 0x06])).ok_or("not a zip")?;
    let (count, mut at) = (u16_at(zip, end + 10)? as usize, u32_at(zip, end + 16)? as usize);
    for _ in 0..count {
        if u32_at(zip, at)? != 0x0201_4b50 { return Err("bad central directory".into()); }
        let (n, x, c) = (u16_at(zip, at + 28)? as usize, u16_at(zip, at + 30)? as usize, u16_at(zip, at + 32)? as usize);
        let name = String::from_utf8_lossy(zip.get(at + 46..at + 46 + n).ok_or("truncated zip")?).into_owned();
        let base = name.rsplit('/').next().unwrap_or("");
        if base == "bun" || base == "bun.exe" {
            return Ok(Entry { method: u16_at(zip, at + 10)?, crc: u32_at(zip, at + 16)?, packed: u32_at(zip, at + 20)? as usize,
                size: u32_at(zip, at + 24)? as usize, header: u32_at(zip, at + 42)? as usize });
        }
        at += 46 + n + x + c;
    }
    Err("no bun executable in the zip".into())
}

pub fn inflate(zip: &[u8], e: &Entry) -> Result<Vec<u8>, String> {
    if u32_at(zip, e.header)? != 0x0403_4b50 { return Err("bad local header".into()); }
    let start = e.header + 30 + u16_at(zip, e.header + 26)? as usize + u16_at(zip, e.header + 28)? as usize;
    let data = zip.get(start..start + e.packed).ok_or("truncated zip")?;
    let out = match e.method {
        0 => data.to_vec(),
        8 => miniz_oxide::inflate::decompress_to_vec_with_limit(data, e.size).map_err(|x| format!("inflate: {:?}", x.status))?,
        m => return Err(format!("unsupported zip method {}", m)),
    };
    if out.len() != e.size || crc32(&out) != e.crc { return Err("checksum mismatch".into()); }
    Ok(out)
}

pub fn crc32(b: &[u8]) -> u32 {
    static TABLE: std::sync::OnceLock<[u32; 256]> = std::sync::OnceLock::new();
    let t = TABLE.get_or_init(|| {
        let mut t = [0u32; 256];
        for (i, v) in t.iter_mut().enumerate() { let mut c = i as u32; for _ in 0..8 { c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 }; } *v = c; }
        t
    });
    !b.iter().fold(!0u32, |c, &x| t[((c ^ x as u32) & 0xff) as usize] ^ (c >> 8))
}

/// The bun tests run JS on: $LEASH_BUN, else bun on PATH.
#[cfg(test)]
pub fn test_bun() -> String { std::env::var("LEASH_BUN").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| "bun".into()) }

#[cfg(test)]
mod tests {
    use super::*;

    /// A zip as Bun's releases are made: one deflated file in a folder (written by hand: the bytes of `zip -9`).
    fn zip_of(name: &str, body: &[u8]) -> Vec<u8> {
        let packed = miniz_oxide::deflate::compress_to_vec(body, 9);
        let (crc, n) = (crc32(body), name.len() as u16);
        let mut z = vec![];
        let local = |z: &mut Vec<u8>| {
            z.extend(0x0403_4b50u32.to_le_bytes()); z.extend([20, 0, 0, 0, 8, 0, 0, 0, 0, 0]);
            z.extend(crc.to_le_bytes()); z.extend((packed.len() as u32).to_le_bytes()); z.extend((body.len() as u32).to_le_bytes());
            z.extend(n.to_le_bytes()); z.extend(0u16.to_le_bytes()); z.extend(name.as_bytes());
        };
        // a folder entry first, as in the real zips
        let dir_off = z.len() as u32;
        z.extend(0x0403_4b50u32.to_le_bytes()); z.extend([10, 0, 0, 0, 0, 0, 0, 0, 0, 0]); z.extend([0u8; 12]); z.extend(4u16.to_le_bytes()); z.extend(0u16.to_le_bytes()); z.extend(b"dir/");
        let file_off = z.len() as u32;
        local(&mut z);
        z.extend(&packed);
        let cd = z.len() as u32;
        let central = |z: &mut Vec<u8>, method: u16, crc: u32, p: u32, s: u32, nm: &[u8], off: u32| {
            z.extend(0x0201_4b50u32.to_le_bytes()); z.extend([20, 3, 20, 0, 0, 0]); z.extend(method.to_le_bytes()); z.extend([0u8; 4]);
            z.extend(crc.to_le_bytes()); z.extend(p.to_le_bytes()); z.extend(s.to_le_bytes()); z.extend((nm.len() as u16).to_le_bytes());
            z.extend([0u8; 12]); z.extend(off.to_le_bytes()); z.extend(nm);
        };
        central(&mut z, 0, 0, 0, 0, b"dir/", dir_off);
        central(&mut z, 8, crc, packed.len() as u32, body.len() as u32, name.as_bytes(), file_off);
        let cd_len = z.len() as u32 - cd;
        z.extend(0x0605_4b50u32.to_le_bytes()); z.extend([0u8; 4]); z.extend(2u16.to_le_bytes()); z.extend(2u16.to_le_bytes());
        z.extend(cd_len.to_le_bytes()); z.extend(cd.to_le_bytes()); z.extend(0u16.to_le_bytes());
        z
    }

    #[test]
    fn crc32_is_the_zip_one() { assert_eq!(crc32(b"123456789"), 0xCBF4_3926); }

    #[test]
    fn the_bun_executable_comes_out_of_its_release_zip_and_is_unpacked_once() {
        let body: Vec<u8> = (0..200_000u32).map(|i| (i % 251) as u8 ^ (i / 997) as u8).collect();
        let zip = zip_of("bun-linux-x64-baseline/bun", &body);
        let e = entry(&zip).unwrap();
        assert_eq!(inflate(&zip, &e).unwrap(), body);
        let dir = std::env::temp_dir().join(format!("leash-bun-{}", crate::crypto::random_hex(6))).to_string_lossy().into_owned();
        let path = unpacked_path(&dir, &e);
        assert!(path.contains(&format!("{:08x}", crc32(&body))));
        unpack_to(&zip, &e, &path).unwrap();
        assert_eq!(std::fs::read(&path).unwrap(), body);
        #[cfg(unix)]
        { use std::os::unix::fs::PermissionsExt; assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o111, 0o111); }
        // already there: left alone (it may be running)
        unpack_to(&zip, &e, &path).unwrap();
        let _ = std::fs::remove_dir_all(&dir);
        // damaged: refused, nothing written
        let mut bad = zip.clone();
        let mid = e.header + 60;
        bad[mid] ^= 0xff;
        assert!(inflate(&bad, &e).is_err());
        assert!(entry(b"not a zip at all, not even close to one").is_err());
        assert_eq!(entry(&zip_of("bun-windows-x64-baseline/bun.exe", b"MZ")).unwrap().size, 2);
        assert!(entry(&zip_of("bun-linux-x64/README", b"x")).is_err());
    }
}
