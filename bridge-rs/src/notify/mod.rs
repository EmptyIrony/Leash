//! Optional Bark notifications (https://github.com/Finb/Bark). Leash has no APNs of its own, so when an agent needs
//! you or finishes while the app is not on screen, the bridge asks the Bark app to alert the phone (iOS mirrors it to
//! a paired Apple Watch). A Leash still running in the background posts its own notification and says so
//! (bridge/noticed); Bark then stays quiet, so it only covers a suspended or closed app. Configure with
//! `"bark": {"key": "…"}` in ~/.leash/config.json or `leash-bridge bark <key>`. Nothing here panics into a hub.

pub mod settings;
#[cfg(test)]
mod tests;

pub use settings::{bark_encrypt, bark_settings, new_cipher_key, parse_bark_arg, valid_cipher_key, BarkSettings, Text};

use crate::client::ClientRef;
use crate::hub::{Hub, HubEvent, LogFn, SessionView};
use crate::json::Value;
use crate::net::{FetchFn, HttpRequest};
use crate::platform::{self, Platform};
use crate::projects::{Notice, Place, Projects};
use crate::protocol::ProjectWaitReason;
use crate::rt;
use std::sync::{Arc, Mutex};

/// The app sends a WebSocket ping every 15 s while it runs; a client silent for this long is suspended or gone.
pub const AWAY_MS: u64 = 25000;
/// A Leash connected from the background says bridge/noticed within this long when it alerted about an event itself.
pub const BACKGROUND_GRACE_MS: u64 = 4000;

/// What the notifier needs of a hub (a test hands in its own).
pub trait Watched: Send + Sync {
    fn id(&self) -> String;
    fn label(&self) -> String;
    fn session(&self, id: &str) -> Option<SessionView>;
    /// None: no longer waiting; Some(when the phone alerted about it itself)
    fn pending_noticed(&self, key: &str) -> Option<Option<u64>>;
}

impl Watched for Hub {
    fn id(&self) -> String { self.id.clone() }
    fn label(&self) -> String { self.label.clone() }
    fn session(&self, id: &str) -> Option<SessionView> { self.session_view(id) }
    fn pending_noticed(&self, key: &str) -> Option<Option<u64>> { Hub::pending_noticed(self, key) }
}

pub type ClientsFn = Arc<dyn Fn() -> Vec<ClientRef> + Send + Sync>;
/// (agent, sessionId): the project a conversation belongs to
pub type PlaceFn = Arc<dyn Fn(&str, &str) -> Option<Place> + Send + Sync>;

pub struct BarkNotifier {
    pub s: BarkSettings,
    clients: ClientsFn,
    fetch: FetchFn,
    log: LogFn,
    pub away_ms: u64,
    pub grace_ms: u64,
    pub timeout_ms: u64,
    place: Mutex<Option<PlaceFn>>,
}

fn duration(ms: u64, t: &Text) -> String {
    let s = (ms as f64 / 1000.0).round() as u64;
    if s >= 60 { format!("{}{}", (t.min)(s / 60), if s % 60 > 0 { format!(" {}", (t.sec)(s % 60)) } else { String::new() }) } else { (t.sec)(s) }
}

/// URLSearchParams' encoding of a value.
fn form_encode(s: &str) -> String {
    s.bytes().map(|b| match b {
        b' ' => "+".to_string(),
        b if b.is_ascii_alphanumeric() || b"*-._".contains(&b) => (b as char).to_string(),
        b => format!("%{:02X}", b),
    }).collect()
}

impl BarkNotifier {
    pub fn new(s: BarkSettings, clients: ClientsFn, fetch: FetchFn, log: LogFn) -> Arc<Self> {
        Self::with_timing(s, clients, fetch, log, AWAY_MS, BACKGROUND_GRACE_MS, 10000)
    }
    pub fn with_timing(s: BarkSettings, clients: ClientsFn, fetch: FetchFn, log: LogFn, away_ms: u64, grace_ms: u64, timeout_ms: u64) -> Arc<Self> {
        Arc::new(BarkNotifier { s, clients, fetch, log, away_ms, grace_ms, timeout_ms, place: Mutex::new(None) })
    }

    fn log(&self, m: String) { (self.log)(m) }

    /// Listen to a hub's attention / turn-end events.
    pub fn watch(self: &Arc<Self>, hub: &Hub) {
        let (me, h) = (self.clone(), Arc::new(hub.clone()) as Arc<dyn Watched>);
        hub.on(Arc::new(move |e: &HubEvent| me.on_event(&h, e)));
    }

    /// Listen to the projects: what their tasks come to, and which conversations are theirs (those do not alert on every
    /// turn's end).
    pub fn watch_projects(self: &Arc<Self>, projects: &Projects) {
        let (me, p) = (Arc::downgrade(self), projects.clone());
        *self.place.lock().unwrap() = Some(Arc::new(move |agent, sid| p.place(agent, sid)));
        let p = projects.downgrade();
        projects.on_notice(Arc::new(move |n| {
            let (Some(me), p) = (me.upgrade(), p.clone()) else { return };
            let n2 = n.clone();
            me.on_notice(n, move || p.upgrade().is_some_and(|p| p.still(&n2)));
        }));
    }
    #[cfg(test)]
    pub fn set_place(&self, f: PlaceFn) { *self.place.lock().unwrap() = Some(f); }
    fn place_of(&self, hub: &Arc<dyn Watched>, sid: &str) -> Option<Place> { let f = self.place.lock().unwrap().clone(); f.and_then(|f| f(&hub.id(), sid)) }

    /// still: what the notice says holds, and no device alerted about it itself.
    pub fn on_notice(self: &Arc<Self>, n: Notice, still: impl Fn() -> bool + Send + Sync + 'static) {
        let t = &self.s.text;
        let detail = |parts: Vec<String>| {
            let b = parts.into_iter().filter(|x| !x.is_empty()).collect::<Vec<_>>().join(" · ");
            if self.s.detail && !b.is_empty() { b } else { t.open.to_string() }
        };
        match n {
            Notice::Waiting { project_id, project, task_id, title, reason, detail: d, agent_label, .. } => {
                if !self.s.attention { return; }
                let head = match reason { ProjectWaitReason::Failed => (t.error)(&agent_label), ProjectWaitReason::AgentDown => (t.down)(&agent_label), ProjectWaitReason::Stopped => (t.stopped)(&agent_label), _ => (t.decide)("Leash") };
                let body = detail(vec![project.clone(), title, d.map(|d| crate::handoff::words::first_line(&d, 200)).unwrap_or_default()]);
                let send = self.send_later(head, body, "timeSensitive", self.group(&project), self.project_link(&project_id, Some(&task_id)));
                self.when_away(send, still, "project task waiting".into());
            }
            Notice::Through { project_id, project, ready, total, .. } => {
                if !self.s.turn_end { return; }
                let head = (t.through)(if self.s.detail { &project } else { "Leash" });
                let send = self.send_later(head, (t.ready)(ready, total), "active", self.group(&project), self.project_link(&project_id, None));
                self.when_away(send, still, "project round".into());
            }
        }
    }
    /// Bark's group: a project's pushes together, unless its name may not be pushed.
    fn group(&self, project: &str) -> String { if self.s.detail { project.to_string() } else { "Leash".into() } }

    pub fn on_event(self: &Arc<Self>, hub: &Arc<dyn Watched>, e: &HubEvent) {
        match e {
            HubEvent::Attention(p) if self.s.attention => self.attention(hub, p),
            HubEvent::TurnEnd(s) if self.s.turn_end => self.turn_end(hub, s),
            _ => {}
        }
    }

    fn clients(&self) -> Vec<ClientRef> { (self.clients)().into_iter().filter(|c| c.tag.is_none()).collect() }
    fn background(c: &ClientRef) -> bool { c.prop("background").truthy() }
    fn last_seen(c: &ClientRef) -> u64 { c.prop("lastSeen").as_f64().unwrap_or(0.0) as u64 }

    /// Latest time a connected client on screen was heard from (0 when none).
    fn latest_seen(&self) -> u64 { self.clients().iter().filter(|c| !Self::background(c)).map(Self::last_seen).max().unwrap_or(0) }
    /// A Mac with someone at it had Leash on screen at time t (it pinged within the away window).
    fn desk_on_screen(&self, t: u64) -> bool {
        self.clients().iter().any(|c| c.prop("desk").truthy() && !Self::background(c) && Self::last_seen(c) + self.away_ms >= t)
    }
    fn desk_attended(&self) -> bool { self.clients().iter().any(|c| c.prop("desk").truthy()) }
    fn in_background(&self) -> bool { self.clients().iter().any(Self::background) }
    /// Who is connected, for the log line of a push: "mac#3 background, ios#4 on screen".
    fn clients_text(&self) -> String {
        let all = self.clients();
        if all.is_empty() { return "none".into(); }
        all.iter().map(|c| {
            let name = c.prop("name").as_str().map(String::from).unwrap_or_else(|| "client".into());
            format!("{}#{} {}{}", name, c.id, if Self::background(c) { "background" } else { "on screen" }, if c.prop("desk").truthy() { " desk" } else { "" })
        }).collect::<Vec<_>>().join(", ")
    }

    /// Send now if nobody is watching; if a client looks live, wait one ping period and send only if it went quiet. A
    /// Leash running in the background gets a short grace instead: it may alert about the event itself. still() can
    /// veto a late send.
    fn when_away(self: &Arc<Self>, send: impl Fn() + Send + Sync + 'static, still: impl Fn() -> bool + Send + Sync + 'static, what: String) {
        let t = rt::now_ms();
        if self.s.always { send(); return self.log(format!("bark: {} pushed (when: always)", what)); }
        let on_screen = self.latest_seen() + self.away_ms >= t;
        let seen_at_desk = self.desk_on_screen(t);
        if !on_screen && !self.in_background() { send(); return self.log(format!("bark: {} pushed (no Leash connected on screen or in the background)", what)); }
        let me = self.clone();
        rt::set_timeout(if on_screen { self.away_ms } else { self.grace_ms }, move || {
            if seen_at_desk && me.desk_attended() { return; }
            if me.latest_seen() <= t && still() {
                send();
                let why = if on_screen { "the Leash on screen went quiet" } else { "no Leash in the background alerted about it (bridge/noticed)" };
                me.log(format!("bark: {} pushed ({}; clients: {})", what, why, me.clients_text()));
            }
        });
    }

    fn session_name(hub: &Arc<dyn Watched>, sid: &str) -> String {
        let Some(s) = hub.session(sid) else { return String::new() };
        if s.title.truthy() { return s.title.to_js_string(); }
        s.cwd.filter(|c| !c.is_empty()).map(|c| platform::basename(Platform::current(), &c)).unwrap_or_default()
    }

    /// leash://project?id=…&task=…
    fn project_link(&self, id: &str, task: Option<&str>) -> Option<String> {
        self.s.detail.then(|| format!("leash://project?id={}{}", form_encode(id), task.map(|t| format!("&task={}", form_encode(t))).unwrap_or_default()))
    }

    /// leash://session?id=…&agent=… for a push about one conversation, or its project's (only when titles may be pushed).
    fn link(&self, hub: &Arc<dyn Watched>, sid: &str) -> Option<String> {
        if !self.s.detail || sid.is_empty() { return None; }
        if let Some(p) = self.place_of(hub, sid) { return self.project_link(&p.project_id, p.task.as_ref().map(|t| t.0.as_str())); }
        Some(format!("leash://session?id={}&agent={}", form_encode(sid), form_encode(&hub.id())))
    }

    fn send_later(self: &Arc<Self>, title: String, body: String, level: &'static str, group: String, url: Option<String>) -> impl Fn() + Send + Sync + 'static {
        let me = self.clone();
        move || {
            let (me, title, body, group, url) = (me.clone(), title.clone(), body.clone(), group.clone(), url.clone());
            rt::spawn("bark", move || { me.push(&title, &body, level, &group, url.as_deref()); });
        }
    }

    fn attention(self: &Arc<Self>, hub: &Arc<dyn Watched>, p: &Value) {
        let t = &self.s.text;
        let label = hub.label();
        let title = if p.get("method").as_str() == Some("elicitation/create") { (t.question)(&label) } else { (t.permission)(&label) };
        let sid = p.get("sessionId").str_or_empty().to_string();
        let mut body = t.open.to_string();
        if self.s.detail {
            let what = p.at(&["params", "toolCall", "title"]);
            let what = if what.truthy() { what.to_js_string() } else if p.at(&["params", "message"]).truthy() { p.at(&["params", "message"]).to_js_string() } else { String::new() };
            let parts: Vec<String> = [Self::session_name(hub, &sid), what].into_iter().filter(|x| !x.is_empty()).collect();
            if !parts.is_empty() { body = parts.join(" · "); }
        }
        // still waiting, and the phone did not alert about it itself (bridge/noticed)
        let (h, key) = (hub.clone(), p.get("key").to_js_string());
        let still = move || matches!(h.pending_noticed(&key), Some(None));
        let send = self.send_later(title, body, "timeSensitive", label.clone(), self.link(hub, &sid));
        self.when_away(send, still, format!("{} request", label));
    }

    fn turn_end(self: &Arc<Self>, hub: &Arc<dyn Watched>, s: &SessionView) {
        let reason = s.last_stop_reason.clone().unwrap_or_default();
        if reason == "cancelled" { return; }   // you pressed Stop yourself
        // the turn end comes before a queued follow-up is flushed (and before projects reads the turn's last events);
        // decide once both have happened
        let (me, hub, s) = (self.clone(), hub.clone(), s.clone());
        rt::set_timeout(0, move || {
            // a project's task conversations only alert here when the user wrote into them directly;
            // the coordinator's own turns always speak for the project (including turns woken by task news)
            if me.place_of(&hub, &s.session_id).is_some_and(|p| p.task.is_some() && !p.by_user) { return; }
            let live = hub.session(&s.session_id).unwrap_or_else(|| s.clone());
            if live.running { return; }   // a queued message continued the turn
            let t = &me.s.text;
            let label = hub.label();
            let title = match reason.as_str() { "error" => (t.error)(&label), "end_turn" | "" => (t.done)(&label), _ => (t.stopped)(&label) };
            let took = match s.turn_ended_at { Some(end) if s.turn_start > 0 => (t.took)(&duration(end.saturating_sub(s.turn_start), t)), _ => String::new() };
            let name = if me.s.detail { Self::session_name(&hub, &s.session_id) } else { String::new() };
            let extra = if reason.is_empty() || reason == "end_turn" || reason == "error" { String::new() } else { reason.clone() };
            let body = [name, extra, took].into_iter().filter(|x| !x.is_empty()).collect::<Vec<_>>().join(" · ");
            let body = if body.is_empty() { t.open.to_string() } else { body };
            // not continued meanwhile, and the phone did not post this turn end itself
            let (h2, sid) = (hub.clone(), s.session_id.clone());
            let still = move || match h2.session(&sid) {
                Some(v) => !v.running && !v.end_noticed_at.is_some_and(|n| n >= v.turn_ended_at.unwrap_or(0)),
                None => true,
            };
            let send = me.send_later(title, body, "active", label.clone(), me.link(&hub, &s.session_id));
            me.when_away(send, still, format!("{} turn end", label));
        });
    }

    /// POST one notification: whether Bark took it. Never logs the key or server.
    pub fn push(&self, title: &str, body: &str, level: &str, group: &str, url: Option<&str>) -> bool {
        let mut fields = obj! { "title" => title, "body" => body, "level" => level, "group" => group };
        let url = self.s.url.as_deref().or(url).unwrap_or("leash://open");
        if !url.is_empty() { fields.set("url", url); }
        if let Some(s) = &self.s.sound { fields.set("sound", s.as_str()); }
        let payload = match &self.s.encrypt {
            Some(key) => {
                // a fresh IV per push, sent alongside (Bark uses a passed iv over the one saved in the app)
                let iv = crate::crypto::random_b64url(12);
                match bark_encrypt(&fields.to_json(), key, &iv) {
                    Ok(c) => obj! { "device_key" => self.s.key.as_str(), "ciphertext" => c, "iv" => iv },
                    Err(e) => { self.log(format!("bark push failed: {}", e)); return false; }
                }
            }
            None => { let mut p = obj! { "device_key" => self.s.key.as_str() }; p.obj_mut().extend(fields.as_object().unwrap()); p }
        };
        let req = HttpRequest::post(&format!("{}/push", self.s.server), payload.to_json()).header("content-type", "application/json; charset=utf-8").timeout(self.timeout_ms);
        match (self.fetch)(req) {
            Ok(r) if r.ok() => true,
            Ok(r) => { self.log(format!("bark push failed: HTTP {}", r.status)); false }
            Err(e) => { self.log(format!("bark push failed: {}", if e == "timed out" { "timeout".to_string() } else { e })); false }
        }
    }

    pub fn test(&self) -> bool { let t = &self.s.text; self.push(t.test, t.test_body, "active", "Leash", None) }
}
