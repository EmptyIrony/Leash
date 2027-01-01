//! The instructions each conversation of a workspace was opened with. They hold the state of the project at that moment, so
//! reading them anew gives another system prompt, and the provider's prompt cache is lost with it. While the cache is
//! alive, a conversation that is loaded again gets the text it had. The shell of the computer is kept beside it: it is told
//! together with the project, and the bridge needs it to read commands (risk/mod.rs).

use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

use crate::json;
use crate::protocol::{self, WorkspaceShellKind};

const KEEP: Duration = Duration::from_secs(30 * 24 * 3600);

/// The folder of the texts; None keeps nothing (tests).
#[derive(Default)]
pub(super) struct KeptTexts(pub Option<PathBuf>);

impl KeptTexts {
    /// Session ids are the agent's: only their hash becomes a file name.
    fn file(&self, hub_id: &str, session_id: &str, kind: &str) -> Option<PathBuf> {
        let name = crate::crypto::hex(&crate::crypto::sha256(format!("{}:{}", hub_id, session_id).as_bytes()));
        self.0.as_ref().map(|d| d.join(format!("{}.{}", name, kind)))
    }

    pub fn get(&self, hub_id: &str, session_id: &str) -> Option<String> { self.read(hub_id, session_id, "txt") }

    pub fn shell(&self, hub_id: &str, session_id: &str) -> Option<WorkspaceShellKind> {
        protocol::from_value(&json::parse(&self.read(hub_id, session_id, "shell")?).ok()?).ok()
    }

    fn read(&self, hub_id: &str, session_id: &str, kind: &str) -> Option<String> {
        let file = self.file(hub_id, session_id, kind)?;
        let text = std::fs::read_to_string(&file).ok().filter(|t| !t.is_empty())?;
        // a conversation that is still opened keeps its text, however old it is
        let _ = std::fs::File::options().append(true).open(&file).and_then(|f| f.set_modified(SystemTime::now()));
        Some(text)
    }

    pub fn put(&self, hub_id: &str, session_id: &str, text: &str, shell: Option<WorkspaceShellKind>) {
        let (Some(dir), Some(file)) = (&self.0, self.file(hub_id, session_id, "txt")) else { return };
        // without the file the next load reads the project again: slower and dearer, not wrong
        let _ = std::fs::create_dir_all(dir);
        let _ = crate::config::write_private(&file.to_string_lossy(), text);
        if let Some(s) = shell { let _ = crate::config::write_private(&file.with_extension("shell").to_string_lossy(), &protocol::to_value(&s).to_json()); }
        sweep(dir);
    }
}

fn sweep(dir: &Path) {
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let age = e.metadata().and_then(|m| m.modified()).ok().and_then(|t| SystemTime::now().duration_since(t).ok());
        if age.is_some_and(|a| a > KEEP) { let _ = std::fs::remove_file(e.path()); }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_text_in_use_is_not_swept() {
        let dir = std::env::temp_dir().join(format!("leash-kept-{}", crate::crypto::random_hex(6)));
        let kept = KeptTexts(Some(dir.clone()));
        kept.put("h", "used", "a", Some(WorkspaceShellKind::Cmd));
        kept.put("h", "left", "b", None);
        for id in ["used", "left"] {
            let f = std::fs::File::options().append(true).open(kept.file("h", id, "txt").unwrap()).unwrap();
            f.set_modified(SystemTime::now() - KEEP - Duration::from_secs(60)).unwrap();
        }
        assert_eq!(kept.get("h", "used").as_deref(), Some("a"));
        kept.put("h", "new", "c", None);
        assert_eq!((kept.shell("h", "used"), kept.shell("h", "new")), (Some(WorkspaceShellKind::Cmd), None));
        assert_eq!((kept.get("h", "used").as_deref(), kept.get("h", "left")), (Some("a"), None));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
