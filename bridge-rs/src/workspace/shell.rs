//! How a command gets to the shell of `leash-bridge workspace` to the letter. On Unix it is one argument of `sh -c`. On
//! Windows it is a part of cmd's command line, which cmd reads by rules of its own: `/S /C "…"` takes what stands between
//! the outer quotes as it is, but only its first line, and only 8,191 characters of it. Several lines go into a batch file
//! of their own, which is removed when they are done.
//!
//! The desktop app does the same (DesktopLocalProcess.kt), and for Git Bash and PowerShell too.

use std::path::PathBuf;

/// A batch file that is there as long as its command runs.
#[cfg_attr(not(windows), allow(dead_code))]
pub(super) struct Script(PathBuf);

impl Drop for Script {
    fn drop(&mut self) { let _ = std::fs::remove_file(&self.0); }
}

#[cfg(any(windows, test))]
pub(super) use cmd::line as cmd_line;

#[cfg(any(windows, test))]
mod cmd {
    use super::Script;
    use crate::crypto;
    use crate::workspace::commands::create_private;
    use std::fs;
    use std::io::Write;
    use std::path::Path;
    use std::time::Duration;

    /// cmd and most programs it starts write in the code page of their console: with this one no character is lost.
    const UTF8: &str = "chcp 65001>nul 2>&1";
    /// cmd takes 8,191 characters in a line.
    const MAX_LINE: usize = 8_000;
    /// Files of a program that was ended by force are removed after this time.
    const KEEP_FILES: Duration = Duration::from_secs(24 * 3600);

    /// What follows `cmd /S /C`, unchanged, and the batch file it calls.
    pub(in crate::workspace) fn line(command: &str, scripts: &Path) -> Result<(String, Option<Script>), String> {
        let command = command.trim_end_matches(['\r', '\n']);
        for l in command.lines() {
            let length = l.encode_utf16().count();
            if length > MAX_LINE {
                return Err(format!("The command is too long: {} characters, and one line of cmd takes about {}. Write it to a script file and run that.", length, MAX_LINE));
            }
        }
        if !command.contains('\n') { return Ok((format!("\"{}&{}\"", UTF8, command), None)); }
        let script = write(command, scripts).map_err(|e| format!("cannot write the batch file for a command of several lines: {}", e))?;
        // `call` hands on the exit code
        Ok((format!("\"{}&call \"{}\"\"", UTF8, script.0.display()), Some(script)))
    }

    fn write(command: &str, dir: &Path) -> std::io::Result<Script> {
        let path = dir.join(format!("{}-{}.cmd", std::process::id(), crypto::random_hex(8)));
        let mut file = create_private(dir, &path)?;
        let script = Script(path);
        for f in fs::read_dir(dir)?.flatten() {
            if f.metadata().is_ok_and(|m| m.is_file() && m.modified().is_ok_and(|t| t.elapsed().is_ok_and(|age| age > KEEP_FILES))) { let _ = fs::remove_file(f.path()); }
        }
        write!(file, "@echo off\r\n{}\r\n", command.lines().collect::<Vec<_>>().join("\r\n"))?;
        Ok(script)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto;
    use std::fs;

    #[test]
    fn cmd_gets_one_line_as_it_is_and_several_from_a_file() {
        let dir = std::env::temp_dir().join(format!("leash-scripts-{}", crypto::random_hex(6)));
        let one = |c: &str| { let (l, script) = cmd_line(c, &dir).unwrap(); assert!(script.is_none()); l };
        assert_eq!(one("git commit -m \"a b\""), "\"chcp 65001>nul 2>&1&git commit -m \"a b\"\"");
        assert_eq!(one("\"C:\\a b\\x.exe\" \"%PATH% ^ | 中\"\r\n"), "\"chcp 65001>nul 2>&1&\"C:\\a b\\x.exe\" \"%PATH% ^ | 中\"\"");
        assert!(!dir.exists());

        let (line, script) = cmd_line("echo \"a b\"\necho 中\r\n\n", &dir).unwrap();
        let path = script.as_ref().unwrap().0.clone();
        assert_eq!(line, format!("\"chcp 65001>nul 2>&1&call \"{}\"\"", path.display()));
        assert_eq!(fs::read_to_string(&path).unwrap(), "@echo off\r\necho \"a b\"\r\necho 中\r\n");
        drop(script);
        assert!(!path.exists());

        for long in ["x".repeat(8_001), format!("echo\n{}", "x".repeat(8_001))] {
            assert!(cmd_line(&long, &dir).err().unwrap().contains("too long"));
        }
        let _ = fs::remove_dir_all(&dir);
    }
}
