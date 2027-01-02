//! The coordinator's tools (MCP server "project"). What goes wrong is said in words it can act on.

use super::state::{TaskRec, MAX_NOTES};
use super::tasks::{NewTask, Say};
use super::view::{counts, stats};
use super::{words, Projects, St, MAX_WORKING};
use crate::handoff::words::{clip_str, key};
use crate::json::Value;
use crate::platform::{self, Platform};
use crate::protocol::*;
use crate::rt;
use crate::text::js_len;

/// Their names (the hub answers the agent's permission questions about them itself).
pub const TOOLS: [&str; 10] = ["spawn_task", "list_tasks", "read_task", "send_to_task", "stop_task", "set_task_status", "read_context", "update_context", "record_output", "publish_report"];

const MAX_REPORT: usize = 60_000;

fn tool(name: &str, title: &str, description: &str, properties: Value, required: Value) -> Value {
    obj! { "name" => name, "title" => title, "description" => description, "inputSchema" => obj! { "type" => "object", "properties" => properties, "required" => required } }
}
fn text(description: &str) -> Value { obj! { "type" => "string", "description" => description } }

impl Projects {
    pub fn tool_defs(&self, pid: &str) -> Vec<Value> {
        let own = self.lock().project(pid).map(|p| p.agent.clone()).unwrap_or_default();
        let far = |id: &str| id != own && !crate::handoff::same_computer(&self.hubs, id, &own);
        let agents: Vec<String> = self.order.iter().map(|id| format!("{} ({}{}{})", id, self.label(id), if *id == own { ", yours" } else { "" }, if far(id) { ", on another computer" } else { "" })).collect();
        let id = || text("The task's id, as spawn_task and list_tasks give it");
        vec![
            tool("spawn_task", "Start Task", "Hand out one piece of work to a task: a new agent conversation that works in parallel. Returns at once with the task's id; you are told when it is through. The task sees only the project's notes and your prompt.", obj! {
                "title" => text("A few words that name the work, for the user's list, in the user's language"),
                "prompt" => text("The brief, in English: the goal, what to look at, the limits, and what to report back"),
                "agent" => obj! { "type" => "string", "enum" => self.order.clone(), "description" => format!("Leave this out: the task then goes to your own kind of agent. Name another one only when the user asked for that agent. {}", agents.join(", ")) },
                "isolation" => obj! { "type" => "string", "enum" => arr!["shared", "worktree"], "description" => "shared (default): in the project's folder. worktree: in a git worktree and on a branch of its own, for tasks that write to the same repository at the same time" },
                "folder" => text("Leave this out at first, also for an agent on another computer: the bridge often knows the way. Only when you are told that the project's folder there is not known: that folder, as the user names it"),
            }, arr!["title", "prompt"]),
            tool("list_tasks", "List Tasks", "Every task of the project with its status and latest line.", Value::object(), arr![]),
            tool("read_task", "Read Task", "One task in full: its brief, status, last answer, what it produced, and its recent record.", obj! { "task_id" => id() }, arr!["task_id"]),
            tool("send_to_task", "Send to Task", "Say something to a task: more work, a correction, an answer. It goes on in the same conversation; a busy one gets it when it can.", obj! { "task_id" => id(), "message" => text("What it should know or do, in English") }, arr!["task_id", "message"]),
            tool("stop_task", "Stop Task", "Stop what a task is doing. It can go on later with send_to_task.", obj! { "task_id" => id() }, arr!["task_id"]),
            tool("set_task_status", "Mark Task", "Put a task where it stands: done when its work is checked and nothing is left, ready_for_review to take that back, waiting_on_you when the user has to decide something. It holds until the task's next turn.", obj! {
                "task_id" => id(),
                "status" => obj! { "type" => "string", "enum" => arr!["ready_for_review", "done", "waiting_on_you"] },
                "summary" => text("What came of it, in a line or two. For waiting_on_you: the question to the user, in the user's language (required)"),
            }, arr!["task_id", "status"]),
            tool("read_context", "Read Notes", "The project's shared notes and their revision.", Value::object(), arr![]),
            tool("update_context", "Update Notes", "Replace the project's shared notes. Every new task gets them. Durable facts only: goals, decisions and why, conventions, where things are.", obj! {
                "markdown" => text("The whole notes in Markdown"),
                "revision" => obj! { "type" => "integer", "description" => "The revision read_context gave with the text you changed" },
            }, arr!["markdown", "revision"]),
            tool("record_output", "Record Output", "Keep something a task produced where the user finds it again: a check and how it went, a link, a document. Changed files and commits are recorded without this.", obj! {
                "task_id" => id(),
                "kind" => obj! { "type" => "string", "enum" => arr!["check", "link", "doc", "file", "commit", "branch"] },
                "label" => text("What the user reads"),
                "target" => text("check: the command; link: the address; doc, file: the path; commit: the hash; branch: its name"),
                "passed" => obj! { "type" => "boolean", "description" => "check: whether it passed (required for a check)" },
            }, arr!["task_id", "kind", "label", "target"]),
            tool("publish_report", "Publish Report", "Publish a report for the user, in the user's language: at a milestone, when a round of tasks is through, or when they ask for one. The bridge adds the counts, the timeline and the outputs.", obj! {
                "title" => text("What it is about, in a few words"),
                "headline" => text("What it comes to, in one sentence"),
                "body" => text("The report in Markdown, for someone who saw none of the work"),
                "metrics" => obj! { "type" => "array", "maxItems" => 6, "description" => "Up to six numbers that matter", "items" => obj! { "type" => "object", "properties" => obj! {
                    "label" => text("What it counts"), "value" => text("The number with its unit, short"),
                    "tone" => obj! { "type" => "string", "enum" => arr!["neutral", "good", "attention", "bad"] },
                }, "required" => arr!["label", "value"] } },
            }, arr!["title", "headline", "body"]),
        ]
    }

    /// A tool called in agent's conversation sessionId: its answer (text, or an error the agent reads).
    pub fn tool_call(&self, agent: &str, session_id: &str, tool: &str, args: &Value) -> Value {
        match self.run_tool(agent, session_id, tool, args) {
            Ok(t) => t.into(),
            Err(e) => obj! { "content" => arr![obj! { "type" => "text", "text" => e }], "isError" => true },
        }
    }

    fn run_tool(&self, agent: &str, session_id: &str, tool: &str, args: &Value) -> Result<String, String> {
        let pid = {
            let mut st = self.lock();
            let pid = match st.by_session.get(&key(agent, session_id)) { Some((p, None)) => p.clone(), _ => return Err("This conversation does not coordinate a project.".into()) };
            let p = self.open(&mut st, &pid).map_err(|_| "The project is archived.")?;
            if p.agent != agent || p.coordinator.session_id.as_deref() != Some(session_id) { return Err("This is an earlier conversation of the project's; its coordinator goes on in another one.".into()); }
            pid
        };
        let pid = pid.as_str();
        let s = |k: &str| args.get(k).as_str().map(str::trim).unwrap_or("").to_string();
        let need = |k: &str| { let v = s(k); if v.is_empty() { Err(format!("{} is required", k)) } else { Ok(v) } };
        // the task a call names
        let task = || -> Result<String, String> {
            let id = need("task_id")?.trim_matches(['[', ']', '#']).to_string();
            let st = self.lock();
            let p = st.project(pid).ok_or("The project is gone.")?;
            if p.task(&id).is_some() { Ok(id) } else { Err(format!("No task {}. The tasks:\n{}", id, words::overview(p))) }
        };
        match tool {
            "spawn_task" => self.spawn_task(pid, need("title")?, need("prompt")?, &s("agent"), &s("isolation"), &s("folder")),
            "list_tasks" => self.with(pid, |p| words::overview(p)),
            "read_task" => { let id = task()?; self.with(pid, |p| p.task(&id).map(words::dossier).unwrap_or_default()) }
            "send_to_task" => {
                let (id, message) = (task()?, need("message")?);
                {
                    let st = self.lock();
                    if st.project(pid).and_then(|p| p.task(&id)).is_some_and(|t| !t.under_way()) { room(&st, pid)?; }
                }
                self.say(pid, &id, Say { by: ProjectAuthor::Coordinator, text: message, extra: vec![] }).map_err(|e| e.message)?;
                Ok("Sent. You are told when it is through.".into())
            }
            "stop_task" => { let id = task()?; self.stop_task(pid, &id).map_err(|e| e.message)?; Ok("Stopped.".into()) }
            "set_task_status" => {
                let (id, summary) = (task()?, Some(clip_str(&s("summary"), 1000)).filter(|x| !x.is_empty()));
                let (status, decision, summary) = match s("status").as_str() {
                    "done" => (ProjectTaskStatus::Done, None, summary),
                    "ready_for_review" => (ProjectTaskStatus::ReadyForReview, None, summary),
                    "waiting_on_you" => (ProjectTaskStatus::WaitingOnYou, Some(summary.ok_or("Say in summary what the user has to decide.")?), None),
                    x => return Err(format!("No status \"{}\": use ready_for_review, done or waiting_on_you.", x)),
                };
                self.put(pid, &id, status, decision, summary).map_err(|e| e.message)?;
                Ok("Marked.".into())
            }
            "read_context" => {
                let mut st = self.lock();
                let p = st.project_mut(pid).ok_or_else(|| "The project is gone.".to_string())?;
                p.coordinator.seen_notes_revision = Some(p.context.revision);
                let out = notes(p);
                self.save_soon(&mut st);
                Ok(out)
            }
            "update_context" => {
                let markdown = args.get("markdown").as_str().ok_or("markdown is required")?;
                let revision = args.get("revision").as_u64().ok_or("revision is required: read_context gives it")?;
                if js_len(markdown) > MAX_NOTES { return Err(format!("The notes may have {} characters at most. Keep what lasts and leave out the rest.", MAX_NOTES)); }
                let mut st = self.lock();
                let p = self.open(&mut st, pid).map_err(|e| e.message)?;
                if revision < p.user_revision {
                    // The conflict reply carries the current notes in full, so the coordinator now has them.
                    p.coordinator.seen_notes_revision = Some(p.context.revision);
                    let msg = format!("The user changed the notes since revision {}. Work your change into this text and try again.\n{}", revision, notes(p));
                    self.save_soon(&mut st);
                    return Err(msg);
                }
                if markdown != p.notes { self.set_notes(p, markdown, ProjectAuthor::Coordinator); p.touch(); }
                p.coordinator.seen_notes_revision = Some(p.context.revision);
                let r = format!("Saved as revision {}.", p.context.revision);
                self.changed(&mut st);
                Ok(r)
            }
            "record_output" => {
                let (id, label, target) = (task()?, clip_str(&need("label")?, 200), need("target")?);
                let kind: ProjectOutputKind = from_value(args.get("kind")).map_err(|_| "kind is one of check, link, doc, file, commit, branch")?;
                let passed = args.get("passed").as_bool().filter(|_| kind == ProjectOutputKind::Check);
                if kind == ProjectOutputKind::Check && passed.is_none() { return Err("A check needs passed: true or false.".into()); }
                let mut st = self.lock();
                let p = self.open(&mut st, pid).map_err(|e| e.message)?;
                if let Some(t) = p.task_mut(&id) { t.record(kind, &label, &clip_str(&target, 2000), passed); }
                p.touch();
                self.changed(&mut st);
                Ok("Recorded.".into())
            }
            "publish_report" => self.publish(pid, need("title")?, need("headline")?, need("body")?, args.get("metrics")),
            _ => Err(format!("Unknown tool: {}", tool)),
        }
    }

    fn with(&self, pid: &str, f: impl FnOnce(&super::ProjRec) -> String) -> Result<String, String> { self.lock().project(pid).map(f).ok_or_else(|| "The project is gone.".into()) }

    fn spawn_task(&self, pid: &str, title: String, brief: String, agent: &str, isolation: &str, folder: &str) -> Result<String, String> {
        let (own, home, mut peer_id, tid) = {
            let st = self.lock();
            room(&st, pid)?;
            let p = st.project(pid).ok_or("The project is gone.")?;
            (p.agent.clone(), p.cwd.clone(), p.workspace.as_ref().map(|w| w.peer_id.clone()), Self::new_task_id(p))
        };
        let agent = if agent.is_empty() { own.clone() } else { self.order.iter().find(|id| id.eq_ignore_ascii_case(agent) || self.label(id).eq_ignore_ascii_case(agent)).cloned().ok_or_else(|| format!("No agent \"{}\". The agents: {}.", agent, self.order.join(", ")))? };
        let h = self.hub(&agent).map_err(|e| e.message)?;
        let mut workspace = None;
        let (cwd, learned) = if let Some(ref pid_peer) = peer_id {
            let peer = self.workspace_peers.as_ref().and_then(|wp| wp.peer(pid_peer));
            let plat = peer_platform(&home, peer.as_ref().map(|p| p.platform));
            let peer_home = peer.as_ref().map(|p| p.home.as_str());
            let dir = resolve_peer_task_folder(&home, folder, peer_home, plat)?;
            (dir, false)
        } else {
            match self.folder_for((&own, &home), (&own, &home), &h, Some(folder)) {
                Ok(found) => found,
                Err(_) => {
                    workspace = self.bind_here(&own, &h, &home).map_err(|e| e.message)?;
                    let Some(ws) = &workspace else { return Err(format!("{} works on another computer. Ask the user which folder there has this project, then pass it as folder.", h.label)) };
                    peer_id = Some(ws.peer_id.clone());
                    (home.clone(), false)
                }
            }
        };
        if learned { self.places.keep(); }
        let title = clip_str(&title, 120);
        let (mut tree, mut note) = (None, String::new());
        match isolation {
            "" | "shared" => {}
            "worktree" => match self.make_worktree(&h, peer_id.as_deref(), pid, &tid, &title, &cwd) {
                Ok((t, w, dirty)) => {
                    note = format!(" It works on the branch {} (from {}).", w.branch, w.base);
                    if dirty { note += " The project's folder has uncommitted changes, which are not in that branch."; }
                    tree = Some((t, w));
                }
                Err(e) => note = format!(" It works in the project's folder like the others: a worktree is not possible ({}). Do not let another task write there at the same time.", e),
            },
            x => return Err(format!("No isolation \"{}\": use shared or worktree.", x)),
        }
        let mut st = self.lock();
        // several calls at once, or archived while git was at it
        let still = self.open(&mut st, pid).map(|_| ()).map_err(|e| e.message).and_then(|_| room(&st, pid));
        if let Err(e) = still {
            drop(st);
            if let Some((t, w)) = &tree { self.drop_worktree(&h, t, w); }
            return Err(e);
        }
        let cwd = tree.as_ref().map(|(t, _)| t.cwd.clone()).unwrap_or(cwd);
        self.add_task(&mut st, pid, NewTask { title: title.clone(), brief, agent, cwd, id: tid.clone(), tree, workspace });
        Ok(format!("Started task [{}] \"{}\" with {}.{} You are told when it is through.", tid, title, h.label, note))
    }

    fn publish(&self, pid: &str, title: String, headline: String, body: String, metrics: &Value) -> Result<String, String> {
        let metrics: Vec<ProjectMetric> = metrics.items().iter().take(6).map(|m| ProjectMetric {
            label: clip_str(&m.get("label").to_js_string(), 60), value: clip_str(&m.get("value").to_js_string(), 40),
            tone: from_value(m.get("tone")).unwrap_or(ProjectTone::Neutral),
        }).filter(|m| !m.label.is_empty() && !m.value.is_empty()).collect();
        let mut st = self.lock();
        let p = self.open(&mut st, pid).map_err(|e| e.message)?;
        let head = ProjectReportHead { id: crate::crypto::random_hex(5), at: rt::now_ms(), title: clip_str(&title, 120), headline: clip_str(&headline, 400) };
        let mut outputs: Vec<ProjectOutput> = p.tasks.iter().flat_map(|t| t.task.outputs.iter().cloned()).collect();
        outputs.sort_by_key(|o| std::cmp::Reverse(o.at));
        outputs.truncate(40);
        let lanes = p.tasks.iter().filter(|t| !t.task.spans.is_empty()).map(|t| ProjectLane { task_id: t.task.id.clone(), title: t.task.title.clone(), agent: t.task.agent.clone(), status: t.task.status, spans: t.task.spans.clone() }).collect();
        let r = ProjectReport { head: head.clone(), body: clip_str(&body, MAX_REPORT), metrics, counts: counts(p), stats: stats(p), lanes, outputs };
        p.reports.insert(0, head);
        p.touch();
        self.keep_report(&mut st, pid, r);
        self.changed(&mut st);
        Ok("Published. The user sees it in the app: do not repeat it in full.".into())
    }
}

pub(super) fn peer_platform(project_root: &str, advertised: Option<WorkspacePeerPlatform>) -> Platform {
    match advertised {
        Some(WorkspacePeerPlatform::Windows) => Platform::Win32,
        Some(WorkspacePeerPlatform::Macos | WorkspacePeerPlatform::Linux) => Platform::Posix,
        None => {
            let b = project_root.as_bytes();
            let win_drive = b.len() >= 2 && b[0].is_ascii_alphabetic() && b[1] == b':';
            if win_drive || project_root.starts_with("\\\\") { Platform::Win32 } else { Platform::Posix }
        }
    }
}

fn is_win_drive_relative(s: &str) -> bool {
    let b = s.as_bytes();
    b.len() >= 2 && b[0].is_ascii_alphabetic() && b[1] == b':' && !matches!(b.get(2), Some(b'/') | Some(b'\\'))
}

/// Validates and resolves `folder` for a desktop-workspace project's `spawn_task`: blank defaults to `project_root`,
/// and any non-empty folder must stay inside `project_root` (no `~`, `..`, drive-relative, UNC or outside absolute escapes).
pub(super) fn resolve_peer_task_folder(
    project_root: &str,
    folder: &str,
    peer_home: Option<&str>,
    plat: Platform,
) -> Result<String, String> {
    let trimmed = folder.trim();
    if trimmed.is_empty() {
        return Ok(project_root.to_string());
    }
    if trimmed.contains('\0') {
        return Err("folder must not contain a NUL byte".into());
    }
    let root_norm = {
        let r = if let Some(h) = peer_home.filter(|h| !h.is_empty()) {
            platform::expand_home(project_root.trim(), h, plat)
        } else {
            project_root.trim().to_string()
        };
        platform::normalize(plat, &r)
    };
    let expanded = if trimmed == "~" || trimmed.starts_with("~/") || (plat.is_win() && trimmed.starts_with("~\\")) {
        let Some(h) = peer_home.filter(|h| !h.is_empty()) else {
            return Err(format!("folder '{}' uses '~', which cannot be verified inside project root '{}'", trimmed, project_root));
        };
        platform::expand_home(trimmed, h, plat)
    } else if trimmed.get(..7).is_some_and(|h| h.eq_ignore_ascii_case("file://")) {
        platform::path_from_file_uri(trimmed, plat)
    } else {
        trimmed.to_string()
    };
    if plat.is_win() && is_win_drive_relative(&expanded) {
        return Err(format!("folder '{}' must stay inside project root '{}'", trimmed, project_root));
    }
    let candidate = if platform::is_absolute(plat, &expanded) {
        platform::normalize(plat, &expanded)
    } else {
        platform::join(plat, &[&root_norm, &expanded])
    };
    let inside = if platform::is_absolute(plat, &root_norm) {
        let rel = platform::relative(plat, &root_norm, &candidate);
        let up = format!("..{}", plat.sep());
        !(rel == ".." || rel.starts_with(&up) || platform::is_absolute(plat, &rel))
    } else {
        candidate == root_norm || candidate.starts_with(&format!("{}{}", root_norm, plat.sep()))
    };
    if !inside {
        return Err(format!("folder '{}' escapes project root '{}'; tasks in a desktop workspace project must stay inside the project folder", trimmed, project_root));
    }
    Ok(candidate)
}

fn notes(p: &super::ProjRec) -> String { format!("Revision {}{}\n---\n{}\n---", p.context.revision, if p.notes.trim().is_empty() { " (the notes are empty)" } else { "" }, p.notes) }

/// Only so many tasks work at once.
fn room(st: &St, pid: &str) -> Result<(), String> {
    let n = st.project(pid).map_or(0, |p| p.tasks.iter().filter(|t: &&TaskRec| t.under_way()).count());
    if n < MAX_WORKING { Ok(()) } else { Err(format!("{} tasks are at work, the most at once. Wait until one is through (you are told), or stop one.", n)) }
}
