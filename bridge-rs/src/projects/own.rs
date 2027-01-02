//! A project in a folder of the bridge's own computer, and an agent in a container there, which does not see that folder: the
//! Leash app on this computer opens it, as it does in a project bound to it. Only the one task is bound. The app must have
//! shown that it is here (workspace/own.rs), and it opens only what the user allowed; its rules and the approval cards are
//! those of a bound project. Agents on really other machines go by the folders the user named (handoff/mod.rs), as before.

use super::Projects;
use crate::acp::{RpcError, RpcResult};
use crate::hub::Hub;
use crate::protocol::*;
use crate::workspace::NotHere;

impl Projects {
    /// The binding `to` gets to work in `dir`, a folder of this computer. None: this way is not for it, as the project or
    /// the agent is on another computer, or there is no telling. Err: it is, but the user has to do something first. Asks
    /// the agent's computer and the app: hold no lock.
    pub(super) fn bind_here(&self, home_agent: &str, to: &Hub, dir: &str) -> RpcResult<Option<SessionWorkspaceRef>> {
        let Some(peers) = self.workspace_peers.as_ref().filter(|p| p.can_prove()) else { return Ok(None) };
        if self.hubs.get(home_agent).is_none_or(|h| h.remote) || !to.in_container_here() { return Ok(None); }
        match peers.on_this_computer(dir) {
            // the folder alone: nobody chose MCP servers or Skills for it, as the user does in a bound project
            Ok(p) => Ok(Some(SessionWorkspaceRef { peer_id: p.peer_id, peer_name: Some(p.name), root: dir.to_string(), mcp_servers: Some(vec![]), skills: Some(vec![]) })),
            Err(why) => Err(not_here(to, dir, why)),
        }
    }
}

/// For the coordinator, which tells the user what to do; the apps word the kind.
fn not_here(to: &Hub, dir: &str, why: NotHere) -> RpcError {
    let offline = || (-32060, CallProblem::new(CallFailure::WorkspaceOffline).agent(&to.id));
    let ((code, problem), what) = match why {
        NotHere::Unseen => (offline(), "no connected Leash app has shown that it is on this computer. Either Leash is not open here, or its local workspace is off; the bridge cannot tell which. Ask the user to open Leash on this computer and turn on \"Enable Local Workspace\" in its Settings › Local, with this folder under \"Allowed Folders\"".to_string()),
        NotHere::Left { name } => (offline(), format!("that app (\"{}\") is not connected any more. Ask the user to open Leash on this computer", name)),
        NotHere::SwitchedOff { name } => (offline(), format!("the user switched the local workspace of that app (\"{}\") off. Ask them to turn on \"Enable Local Workspace\" in Leash on this computer, in Settings › Local", name)),
        NotHere::Silent { name } => ((-32098, CallProblem::new(CallFailure::TimedOut).agent(&to.id)), format!("that app (\"{}\") is connected but did not answer. Try again in a moment; if it stays so, ask the user to look at Leash on this computer", name)),
        NotHere::Refused { name, why } => (
            (-32061, CallProblem { path: Some(dir.to_string()), ..CallProblem::new(CallFailure::WorkspaceFolderNotAllowed).agent(&to.id) }),
            format!("that app (\"{}\") does not open the folder; it says: {}. If the folder is not allowed yet, ask the user to add it in Leash on this computer, in Settings › Local › Allowed Folders", name, why.trim_end_matches('.')),
        ),
    };
    RpcError::of(code, problem, format!("{} runs in a container on this computer and reaches {} only through the Leash app here, but {}. Then try again. The folder is known: do not ask for a path.", to.label, dir, what))
}
