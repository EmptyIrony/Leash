//! What the bridge tells the agents of a project. The machine's part goes into a wrapper that phones do not show
//! (hub/projectnotes.rs); what the user reads of these prompts are the words alone: a brief, a message, a list of tasks.

use super::state::{ProjRec, TaskRec};
use super::MAX_WORKING;
use crate::handoff::words::{clip_str, first_line};
use crate::protocol::*;
use crate::rt;
use crate::text::js_len;

/// The most of the notes a prompt carries (an agent can read them whole with read_context; a task cannot).
const NOTES_IN_PROMPT: usize = 12_000;

pub fn clip_notes(text: &str) -> String { clip_str(text, NOTES_IN_PROMPT) }

pub fn status_name(s: ProjectTaskStatus) -> &'static str {
    match s { ProjectTaskStatus::Working => "working", ProjectTaskStatus::WaitingOnYou => "waiting_on_you", ProjectTaskStatus::ReadyForReview => "ready_for_review", ProjectTaskStatus::Done => "done" }
}
pub fn reason_words(r: ProjectWaitReason) -> &'static str {
    match r {
        ProjectWaitReason::Permission => "a tool needs the user's permission", ProjectWaitReason::Question => "its agent asked the user a question",
        ProjectWaitReason::Decision => "the user has to decide", ProjectWaitReason::Failed => "its turn failed",
        ProjectWaitReason::AgentDown => "its agent is not running", ProjectWaitReason::Stopped => "its turn was stopped before it was through",
    }
}
/// "waiting_on_you (its turn failed: …)"
pub fn standing(t: &ProjectTask) -> String {
    let why = t.wait.as_ref().map(|w| format!(" ({}{})", reason_words(w.reason), w.detail.as_deref().map(|d| format!(": {}", clip_str(d, 300))).unwrap_or_default()));
    format!("{}{}", status_name(t.status), why.unwrap_or_default())
}

pub fn last_answer(t: &TaskRec) -> Option<&str> { t.entries.iter().rev().find(|e| e.kind == ProjectEntryKind::Agent).and_then(|e| e.text.as_deref()) }

fn notes(p: &ProjRec) -> String {
    if p.notes.trim().is_empty() { return "The project's notes are empty so far.".into(); }
    format!("The project's notes:\n---\n{}\n---", clip_str(&p.notes, NOTES_IN_PROMPT))
}

fn initial_notes(text: &str, revision: Option<Count>) -> String {
    let rev = revision.map(|r| format!(" (revision {})", r)).unwrap_or_default();
    if text.trim().is_empty() {
        return format!("The project's notes were empty when this conversation started{}. If a later version appears in the conversation (from the bridge, read_context, or update_context), that replaces these.", rev);
    }
    format!("The project's notes as of this conversation's start{} — if a later version appears in the conversation (from the bridge, read_context, or update_context), that replaces these:\n---\n{}\n---", rev, clip_str(text, NOTES_IN_PROMPT))
}

/// The current notes appended to a coordinator's prompt when it may not have them.
pub fn current_notes(p: &ProjRec) -> String {
    let rev = p.context.revision;
    if p.notes.trim().is_empty() {
        return format!("Current project notes (revision {}; replaces any earlier version): the notes are now empty.", rev);
    }
    if js_len(&p.notes) > NOTES_IN_PROMPT {
        format!("Current project notes (revision {}; replaces any earlier version; clipped, use read_context for the full text):\n---\n{}\n---", rev, clip_str(&p.notes, NOTES_IN_PROMPT))
    } else {
        format!("Current project notes (revision {}; replaces any earlier version):\n---\n{}\n---", rev, p.notes)
    }
}

/// The coordinator's instructions.
pub fn instructions(p: &ProjRec, label: &str, notes_text: &str, revision: Option<Count>) -> String {
    format!(r#"You are the coordinator of the project "{name}" in Leash, the app the user reads you in, often on a phone. Its folder is {cwd}. This conversation is long-running: the user comes back to it with new wishes, and tasks you hand out report back here.

Your part is to plan, hand out, keep track and decide with the user. You do not do heavy work yourself: reading many files, writing code, running builds and tests, long trial and error all go to tasks, which work in parallel in conversations of their own. A quick look at a file to brief a task well is fine. Keep your answers short: what is happening, what came of it, what you need from the user.

The user often dictates: wishes come loosely worded, out of order, some words misheard. Work out what is meant and write the brief the way a specialist of that field would want it. Use the established term where there is one, with its meaning in a few words: "if I jump just past the edge it should still count" is coyote time, "count the people who quit halfway too" is an intention-to-treat analysis. Put what is wanted as conditions one can check, with a starting value, marked as one, where a number is needed. Add no wishes of your own, mark what you assumed, and quote the user's own words where their meaning is open. Ask the user first only when two readings lead to clearly different results.

You are the one who talks to the user: always in the user's language, plainly, the way people of the field talk in it, also when you pass on what a task reported. Technical terms stay in the form those people really use, often the English word: do not force a translation. Task titles, summaries, questions and reports are for the user too. Between agents the language is English, for precision: write briefs and every message to a task in it, whatever the user speaks; the user's rules about how to talk to them do not apply there. Quotes of the user, names, UI terms, on-screen texts and file contents are passed on unchanged, never forced into English. When a task writes something people will read, say in the brief which language that has to be in.

The tools of the "{server}" server:
- spawn_task hands out one piece of work. The task sees nothing of this conversation, only the notes and your prompt: give the goal, what to look at, the limits, and what you want back. Tasks go to your own kind of agent ({label}). Name another agent only when the user asked for that agent. At most {max} tasks work at once.
- When two or more tasks would write to the same repository at the same time, start them with isolation "worktree". Each then commits on a branch of its own, which the user merges from the app. Reading, studies and a single writing task need none.
- You are told when tasks are through, fail or are cut off, in a prompt that starts with "News from the tasks". End your turn after handing work out; do not wait or poll with list_tasks.
- On news: read what matters with read_task, then check it, send the task on with send_to_task, or mark it done with set_task_status. Until you give a summary there, the user's board shows the start of the task's own answer: give one also when you leave the task ready_for_review. Tell the user in a line or two what changed.
- When the user has to decide something about a task, mark it waiting_on_you with the question as the summary.
- record_output keeps things worth finding again that the bridge does not see by itself: a check and whether it passed, a link, a document. Changed files and commits are recorded already.
- The notes (read_context, update_context) go to every new task and to your own later conversations. Keep them current and short: goals, decisions and why, conventions, where things are. Durable facts only, no progress log. The user edits them too.
- publish_report when a milestone or a round of tasks is through, or the user asks for one: a headline that says what it comes to, a body in Markdown for someone who saw none of the work, and up to six metrics. The bridge adds the numbers and the timeline.

{notes}"#, name = p.name, cwd = p.cwd, server = super::PROJECT_SERVER, label = label, max = MAX_WORKING, notes = initial_notes(notes_text, revision))
}

/// What goes before a task's brief.
pub fn preamble(p: &ProjRec, t: &TaskRec) -> String {
    let place = match t.task.worktree.as_ref().filter(|_| t.tree_is_active() && t.task.isolation == ProjectIsolation::Worktree) {
        Some(w) => format!("You work in a git worktree of your own, {}, on the branch {} (from {}). Commit your work on this branch as you go; do not merge or push it, and leave the project's own folder alone.", t.cwd, w.branch, w.base),
        None => format!("You work in the project's folder, {}. Other tasks may be working there too: change only what is yours to change.", t.cwd),
    };
    format!("You have been given a task of the project \"{}\" in Leash, by its coordinator (another agent). It sees your last answer when your turn ends.\n{}\n{}\nEnd with a short account of what you did, what is left, and any question for the user. Write it in English, with quotes and on-screen texts unchanged, also when the user has rules about the language or tone to use with them: it is for the coordinator, who passes it on. When the user writes to you here themselves, or you ask them something directly, use the user's language. The task, \"{}\", follows.", p.name, place, notes(p), t.task.title)
}

/// Before the brief, when a task goes on in a new conversation without a note from the one before.
pub fn carried_on(t: &TaskRec) -> String {
    let mut s = String::from("This task was worked on before, in a conversation that you do not see.");
    if t.task.worktree.is_some() && !t.tree_is_active() { s += " It had a git worktree, which has been merged or removed since."; }
    s += &format!("\nThe task was:\n{}", clip_str(&t.brief, 4000));
    if let Some(a) = last_answer(t) { s += &format!("\nThe last answer there:\n{}", clip_str(a, 4000)); }
    s + "\nWhat is wanted now follows."
}

fn task_line(t: &TaskRec) -> String {
    let said = last_answer(t).map(|a| format!("\n  Its last answer: {}", clip_str(a, 600).replace('\n', "\n  "))).unwrap_or_default();
    format!("- [{}] {} ({}): {}{}", t.task.id, t.task.title, t.task.agent, standing(&t.task), said)
}

/// A new coordinator's briefing: (for the agent, for the user to read too).
pub fn start(p: &ProjRec) -> (String, String) {
    let open: Vec<&TaskRec> = p.tasks.iter().filter(|t| t.task.status != ProjectTaskStatus::Done).collect();
    let done: Vec<&TaskRec> = p.tasks.iter().rev().filter(|t| t.task.status == ProjectTaskStatus::Done).take(8).collect();
    let list = |ts: &[&TaskRec]| if ts.is_empty() { "none".to_string() } else { ts.iter().map(|t| task_line(t)).collect::<Vec<_>>().join("\n") };
    let machine = format!("You take over as coordinator from an earlier conversation of yours, which had grown long. Everything that matters is here and in the tools.\n{}\n\nOpen tasks:\n{}\n\nFinished lately:\n{}\n\nAnswer with a recap of two or three lines for the user: where the project stands and what is next. Start nothing new.", notes(p), list(&open), list(&done));
    let words = std::iter::once(p.name.clone()).chain(open.iter().map(|t| format!("- {}", t.task.title))).collect::<Vec<_>>().join("\n");
    (machine, words)
}

/// News of tasks: the events, (for the agent, for the user to read too).
pub fn news(p: &ProjRec, tasks: &[&TaskRec]) -> (Vec<ProjectEvent>, String, String) {
    let events = tasks.iter().map(|t| ProjectEvent { task_id: t.task.id.clone(), title: t.task.title.clone(), status: t.task.status, reason: t.task.wait.as_ref().map(|w| w.reason) }).collect();
    let left: Vec<String> = p.tasks.iter().filter(|t| t.under_way()).map(|t| format!("[{}] {}", t.task.id, t.task.title)).collect();
    let round = if left.is_empty() { "Every task is through.".to_string() } else { format!("Still at work: {}.", left.join(", ")) };
    let machine = format!("News from the tasks:\n{}\n{}\nread_task has the whole of an answer.", tasks.iter().map(|t| task_line(t)).collect::<Vec<_>>().join("\n"), round);
    let words = tasks.iter().map(|t| {
        let said = t.task.wait.as_ref().and_then(|w| w.detail.as_deref()).or_else(|| last_answer(t).filter(|_| t.task.wait.is_none())).map(|a| first_line(a, 160)).filter(|l| !l.is_empty());
        match said { Some(l) => format!("- {}: {}", t.task.title, l), None => format!("- {}", t.task.title) }
    }).collect::<Vec<_>>().join("\n");
    (events, machine, words)
}

fn ago(at: u64) -> String {
    let s = rt::now_ms().saturating_sub(at) / 1000;
    match s { 0..60 => format!("{} s ago", s), 60..5400 => format!("{} min ago", s / 60), 5400..172_800 => format!("{} h ago", s / 3600), _ => format!("{} days ago", s / 86_400) }
}

/// list_tasks
pub fn overview(p: &ProjRec) -> String {
    if p.tasks.is_empty() { return "No tasks yet.".into(); }
    p.tasks.iter().map(|t| {
        let step = if t.under_way() && !t.task.step.is_empty() { format!("; now: {}", t.task.step) } else { String::new() };
        let sum = t.task.summary.as_deref().map(|s| format!("\n  {}", first_line(s, 200))).unwrap_or_default();
        format!("- [{}] {} ({}): {}, {}{}{}", t.task.id, t.task.title, t.task.agent, standing(&t.task), ago(t.task.status_at), step, sum)
    }).collect::<Vec<_>>().join("\n")
}

fn output_line(o: &ProjectOutput) -> String {
    let kind = to_value(&o.kind).to_js_string();
    let count = match (o.adds, o.dels, o.passed) { (Some(a), d, _) => format!(" (+{} -{})", a, d.unwrap_or(0)), (_, _, Some(ok)) => format!(" ({})", if ok { "passed" } else { "failed" }), _ => String::new() };
    if o.label == o.target { format!("- {}: {}{}", kind, o.target, count) } else { format!("- {}: {} [{}]{}", kind, o.label, o.target, count) }
}

/// read_task: what a task was asked, where it stands, what it said and produced; never its transcript.
pub fn dossier(t: &TaskRec) -> String {
    let mut s = format!("[{}] {}\nAgent: {}; {}, {}\nFolder: {}", t.task.id, t.task.title, t.task.agent, standing(&t.task), ago(t.task.status_at), t.cwd);
    if let Some(w) = &t.task.worktree { s += &format!("\nWorktree: branch {} from {}, {}, {} commit(s) ahead{}", w.branch, w.base, to_value(&w.state).to_js_string(), w.ahead, if w.dirty { ", with uncommitted changes" } else { "" }); }
    if t.under_way() && !t.task.step.is_empty() { s += &format!("\nNow: {}", t.task.step); }
    s += &format!("\n\nBrief:\n{}", clip_str(&t.brief, 2000));
    s += &match last_answer(t) { Some(a) => format!("\n\nLast answer:\n{}", clip_str(a, 6000)), None => "\n\nNo answer yet.".into() };
    if !t.task.outputs.is_empty() { s += &format!("\n\nOutputs (newest first):\n{}", t.task.outputs.iter().take(30).map(output_line).collect::<Vec<_>>().join("\n")); }
    let last = last_answer(t).map(str::len);
    let record: Vec<String> = t.entries.iter().rev().filter(|e| e.kind != ProjectEntryKind::Brief && !(e.kind == ProjectEntryKind::Agent && e.text.as_deref().map(str::len) == last)).take(10).map(|e| {
        let who = match e.kind {
            ProjectEntryKind::Coordinator => "you", ProjectEntryKind::You => "the user", ProjectEntryKind::Agent => "its agent", ProjectEntryKind::Handoff => "handed on, with this note",
            ProjectEntryKind::Status => return format!("- {}: {}{}", ago(e.at), e.status.map(status_name).unwrap_or(""), e.text.as_deref().map(|t| format!(": {}", first_line(t, 200))).unwrap_or_default()),
            ProjectEntryKind::Brief => "brief",
        };
        format!("- {}, {}: {}", ago(e.at), who, clip_str(e.text.as_deref().unwrap_or(""), 400).replace('\n', " "))
    }).collect();
    if !record.is_empty() { s += &format!("\n\nEarlier (newest first):\n{}", record.join("\n")); }
    s
}
