//! A task's git worktree, on the computer of the agent it was made for: bridge/remote/helper.mjs does the git there, as it
//! does for undo. One git command at a time: two worktrees of one repository get in each other's way.

use super::outputs::Made;
use super::state::{TaskRec, Tree};
use super::{busy, moving, Projects};
use crate::acp::{RpcError, RpcResult};
use crate::hub::Hub;
use crate::json::Value;
use crate::protocol::*;
use crate::rt;
use std::sync::{Arc, Mutex};

const GIT_TIMEOUT_MS: u64 = 120_000;

/// The computer refused to touch a worktree while a command in the background still writes to it.
fn command_running(command: &str) -> RpcError {
    let problem = CallProblem { command: Some(command.to_string()), ..CallFailure::CommandRunning.into() };
    RpcError::of(-32057, problem, format!("a command the task started in the background still runs in the worktree: {}. Wait for its end, or have the task stop it with KillShell", command))
}

/// "leash/fix-the-login" (a title without letters git takes: the task's id).
pub fn branch_name(title: &str, id: &str) -> String {
    let mut s = String::new();
    for c in title.chars().map(|c| c.to_ascii_lowercase()) {
        if c.is_ascii_alphanumeric() { s.push(c); } else if !s.is_empty() && !s.ends_with('-') { s.push('-'); }
        if s.len() >= 40 { break; }
    }
    let s = s.trim_end_matches('-');
    format!("leash/{}", if s.len() < 3 { id } else { s })
}

impl Projects {
    pub(super) fn git_lock(&self, peer_id: Option<&str>) -> Arc<Mutex<()>> {
        // the app on this computer works in the same repositories as the bridge itself
        let peer_id = peer_id.filter(|p| !self.workspace_peers.as_ref().is_some_and(|w| w.is_own(p)));
        let mut locks = self.git_locks.lock().unwrap();
        locks.entry(peer_id.map(String::from)).or_insert_with(|| Arc::new(Mutex::new(()))).clone()
    }

    fn git(&self, h: &Hub, peer_id: Option<&str>, root: Option<&str>, args: &[&str]) -> RpcResult {
        let lock = self.git_lock(peer_id);
        let _one = lock.lock().unwrap();
        if let Some(pid) = peer_id {
            let peers = self.workspace_peers.as_ref()
                .ok_or_else(|| RpcError::internal("workspace peers not configured on this bridge"))?;
            let op = args.first().and_then(|s| s.strip_prefix("worktree-")).unwrap_or("");
            let rest: Vec<Value> = args.iter().skip(1).map(|a| Value::from(*a)).collect();
            return peers.call_peer_typed(pid, WorkspaceRequestKind::Worktree, root, obj! { "op" => op, "args" => rest }, GIT_TIMEOUT_MS, None)
                .map_err(crate::workspace::PeerCallError::into_rpc_error);
        }
        let args: Vec<String> = args.iter().map(|a| a.to_string()).collect();
        h.run_helper(&args, GIT_TIMEOUT_MS, Some(&h.helper_or_local()), None)
    }

    /// A worktree for a task that will work in `cwd`; Err: why there is none, for the coordinator. The last of the three:
    /// the folder has changes that are not in it.
    pub(super) fn make_worktree(&self, h: &Hub, peer_id: Option<&str>, pid: &str, tid: &str, title: &str, cwd: &str) -> Result<(Tree, ProjectWorktree, bool), String> {
        let r = self.git(h, peer_id, Some(cwd), &["worktree-create", cwd, pid, tid, &branch_name(title, tid)]).map_err(|e| e.message)?;
        if !r.get("supported").truthy() {
            return Err(match r.get("reason").as_str() {
                Some("not_git") => format!("{} is not a git repository", cwd),
                Some("no_commits") => "the repository has no commits yet".into(),
                _ => r.get("message").as_str().unwrap_or("git would not make one").to_string(),
            });
        }
        let s = |k: &str| r.get(k).to_js_string();
        let tree = Tree { agent: h.id.clone(), peer_id: peer_id.map(String::from), root: s("root"), cwd: s("cwd"), base_head: s("baseHead") };
        let w = ProjectWorktree { path: s("path"), branch: s("branch"), base: s("base"), state: ProjectWorktreeState::Active, ahead: 0, dirty: false };
        Ok((tree, w, r.get("dirty").truthy()))
    }

    /// Takes one back that no task got.
    pub(super) fn drop_worktree(&self, h: &Hub, tree: &Tree, w: &ProjectWorktree) {
        if let Err(e) = self.git(h, tree.peer_id.as_deref(), Some(&tree.root), &["worktree-remove", &tree.root, &w.path, &w.branch, &w.base, &tree.base_head]) {
            self.log(format!("projects: {} is left over: {}", w.path, e.message));
        }
    }

    /// After a turn, in the background: what its worktree has come to, or the commit it made without naming it.
    pub(super) fn look_at_git(&self, pid: &str, t: &TaskRec, commit_unseen: bool) {
        let tree = t.tree.clone().zip(t.task.worktree.clone()).filter(|_| t.tree_is_active());
        if tree.is_none() && !commit_unseen { return; }
        let (me, pid, tid, agent, cwd, own) = (self.clone(), pid.to_string(), t.task.id.clone(), t.task.agent.clone(), t.cwd.clone(), t.workspace.clone());
        rt::spawn("project-git", move || {
            match tree {
                Some((tree, w)) => me.refresh_worktree(&pid, &tid, &tree, &w),
                None => {
                    let Some(h) = me.hubs.get(&agent) else { return };
                    let peer_id = own.or_else(|| me.lock().project(&pid).and_then(|p| p.workspace.clone())).map(|w| w.peer_id);
                    let r = me.git(h, peer_id.as_deref(), Some(&cwd), &["worktree-status", &cwd]).unwrap_or_default();
                    let Some(hash) = r.get("head").as_str().filter(|x| !x.is_empty()) else { return };
                    let mut st = me.lock();
                    if let Some(t) = st.task_mut(&pid, &tid) { t.produced(Made::Commit { hash: hash.to_string(), subject: r.get("subject").str_or_empty().to_string() }); }
                    me.changed(&mut st);
                }
            }
        });
    }

    fn refresh_worktree(&self, pid: &str, tid: &str, tree: &Tree, w: &ProjectWorktree) {
        let Some(h) = self.hubs.get(&tree.agent) else { return };
        let r = match self.git(h, tree.peer_id.as_deref(), Some(&tree.root), &["worktree-status", &w.path, &w.base, &tree.base_head]) {
            Ok(r) => r, Err(e) => return self.log(format!("projects: {}: {}", w.path, e.message)),
        };
        let mut st = self.lock();
        let Some(t) = st.task_mut(pid, tid).filter(|t| t.tree_is_active()) else { return };
        for c in r.get("commits").items().iter().rev() { t.produced(Made::Commit { hash: c.get("hash").to_js_string(), subject: c.get("subject").str_or_empty().to_string() }); }
        let ahead = r.get("ahead").as_u64().unwrap_or(0);
        if ahead > 0 && !t.task.outputs.iter().any(|o| o.kind == ProjectOutputKind::Branch && o.target == w.branch) { t.record(ProjectOutputKind::Branch, &w.branch, &w.branch, None); }
        if let Some(now) = &mut t.task.worktree {
            // taken away by hand
            if r.get("exists") == &Value::Bool(false) { now.state = ProjectWorktreeState::Removed; }
            else { now.ahead = ahead; now.dirty = r.get("dirty").truthy(); }
        }
        self.changed(&mut st);
    }

    /// projects/taskWorktree: merges a task's branch into the project's checkout, or drops it.
    pub(super) fn end_worktree(&self, p: ProjectTaskWorktreeParams) -> RpcResult {
        let (pid, tid) = (p.project_id.as_str(), p.task_id.as_str());
        let (h, tree, w) = {
            let mut st = self.lock();
            let t = self.open_task(&mut st, pid, tid)?;
            let Some((tree, w)) = t.tree.clone().zip(t.task.worktree.clone()).filter(|_| t.tree_is_active()) else { return Err(RpcError::new(-32602, "the task has no worktree")) };
            if t.moving() { return Err(moving()); }
            // its agent may be in a turn without the task being at work (marked done meanwhile)
            if t.under_way() || self.is_busy(&t.task.agent, t.task.session_id.as_deref()) { return Err(busy("the task is at work; wait for its end or stop it")); }
            let h = self.hubs.get(&tree.agent).cloned().ok_or_else(|| RpcError::internal(format!("{} is no longer here", tree.agent)))?;
            t.tidying = true;
            (h, tree, w)
        };
        let r = match p.action {
            ProjectWorktreeAction::Merge => self.git(&h, tree.peer_id.as_deref(), Some(&tree.root), &["worktree-merge", &tree.root, &w.path, &w.branch]).and_then(|r| {
                let text = r.get("message").as_str().unwrap_or("").to_string();
                match r.get("reason").as_str() {
                    _ if r.get("merged").truthy() => Ok(r),
                    Some("busy") => Err(command_running(&text)),
                    Some("dirty") => Err(RpcError::of(-32058, CallFailure::WorktreeUnmerged, "the worktree has changes that are not committed")),
                    Some("conflict") => Err(RpcError::of(-32059, CallFailure::MergeConflict, format!("{} cannot be merged as it is: {}", w.branch, text))),
                    _ => Err(RpcError::internal(format!("git did not merge {}: {}", w.branch, text))),
                }
            }),
            ProjectWorktreeAction::Remove => {
                let mut args = vec!["worktree-remove", &tree.root, &w.path, &w.branch, &w.base, &tree.base_head];
                if p.force == Some(true) { args.push("force"); }
                self.git(&h, tree.peer_id.as_deref(), Some(&tree.root), &args).and_then(|r| {
                    if r.get("removed").truthy() { return Ok(r); }
                    Err(match r.get("reason").as_str() {
                        Some("busy") => command_running(r.get("message").as_str().unwrap_or("")),
                        Some("unmerged") => RpcError::of(-32058, CallFailure::WorktreeUnmerged, "the worktree has work that is not merged"),
                        _ => RpcError::internal(format!("git did not remove {}: {}", w.path, r.get("message").str_or_empty())),
                    })
                })
            }
        };
        let mut st = self.lock();
        let Some(t) = st.task_mut(pid, tid) else { return Err(super::no_task(tid)) };
        t.tidying = false;
        let r = r?;
        // merged, but something kept the folder (a program that runs in it): the work is safe, the rest is litter
        if p.action == ProjectWorktreeAction::Merge && !r.get("removed").truthy() { self.log(format!("projects: {} was merged but not removed: {}", w.path, r.get("message").str_or_empty())); }
        if let Some(now) = &mut t.task.worktree {
            now.state = if p.action == ProjectWorktreeAction::Merge { ProjectWorktreeState::Merged } else { ProjectWorktreeState::Removed };
            now.ahead = 0;
            now.dirty = false;
        }
        t.task.updated_at = rt::now_ms();
        if let Some(p) = st.project_mut(pid) { p.touch(); }
        self.changed(&mut st);
        self.task_result(&st, pid, tid)
    }
}
