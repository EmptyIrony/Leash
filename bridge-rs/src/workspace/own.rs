//! Whether a desktop app runs on the bridge's own computer, as the same user. A name, a platform or a loopback address
//! proves nothing (names repeat, ssh forwards ports), so the bridge writes a random word into a file that only this user on
//! this computer can read, and the app says what is in it (`WorkspaceRequestKind::SameComputer`).
//!
//! - The file lies in the folder macOS makes for each user on the computer's own disk (DARWIN_USER_TEMP_DIR, mode 0700):
//!   no home folder that another computer may have mounted, and nothing that iCloud or a sync program copies.
//! - Both sides ask their own system for that folder. What goes over the wire is the file's random name and the word, never
//!   a path, so nobody can have an app read something else with it.
//! - The bridge compares; a connection keeps what it has shown, a new one has to show it again (peer.rs).

use crate::crypto::random_hex;
use std::fs;
use std::io::{Error, ErrorKind, Write};
use std::path::{Path, PathBuf};

/// The folder of the words in the user's private one. The Mac app looks for it under the same name (MacSameComputer.swift).
pub const FOLDER: &str = "dev.leash.same-computer";

/// This user's folder on this computer's own disk. None where there is no such thing to rely on: nothing is proven then.
pub fn private_folder() -> Option<String> {
    if !cfg!(target_os = "macos") { return None; }
    let out = std::process::Command::new("/usr/bin/getconf").arg("DARWIN_USER_TEMP_DIR").stdin(std::process::Stdio::null()).output().ok()?;
    let dir = String::from_utf8(out.stdout).ok()?.trim().to_string();
    (out.status.success() && dir.starts_with('/')).then_some(dir)
}

/// A word in its file, which goes when this does.
pub(super) struct Word { file: PathBuf, pub id: String, pub word: String }

impl Word {
    pub fn write(base: &str) -> std::io::Result<Word> {
        let dir = Path::new(base).join(FOLDER);
        #[cfg_attr(not(unix), allow(unused_mut))]
        let mut make = fs::DirBuilder::new();
        #[cfg(unix)]
        { use std::os::unix::fs::DirBuilderExt; make.mode(0o700); }
        if let Err(e) = make.create(&dir) && e.kind() != ErrorKind::AlreadyExists { return Err(e); }
        // not through a link, and nobody else's
        let at = fs::symlink_metadata(&dir)?;
        if !at.is_dir() { return Err(Error::new(ErrorKind::InvalidInput, "not a folder")); }
        let id = random_hex(16);
        let w = Word { file: dir.join(&id), id, word: random_hex(32) };
        let mut o = fs::OpenOptions::new();
        o.write(true).create_new(true);
        #[cfg(unix)]
        { use std::os::unix::fs::OpenOptionsExt; o.mode(0o600); }
        let mut f = o.open(&w.file)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if at.mode() & 0o077 != 0 || f.metadata()?.uid() != at.uid() { return Err(Error::new(ErrorKind::PermissionDenied, "others have a hand in the folder")); }
        }
        f.write_all(w.word.as_bytes())?;
        Ok(w)
    }
}

impl Drop for Word { fn drop(&mut self) { let _ = fs::remove_file(&self.file); } }
