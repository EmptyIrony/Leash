//! Message transport between the bridge and its phones: what an attach, a catch-up, a live update, bridge/media,
//! bridge/readFile, bridge/upload, bridge/browse and session/list carry, and how big each may get.
//!
//! The tests come in two groups, so the transport can be redone (paging, chunked frames, ...) with a net under it:
//!
//! - contract_*: what a phone relies on whatever the wire looks like. Seqs are gapless and in order, a catch-up is
//!   either exact or a reset, pictures come back byte for byte, big payloads cross the agent pipe whole. These must
//!   stay green through a redesign; if one has to change, the phones (ios/, android/) change with it.
//! - limit_*: today's caps, pinned so a change to them is a choice and not an accident. A redesign is expected to
//!   rewrite these (each says what it pins). The caps: the 2 MB attach budget (SNAPSHOT_BUDGET) and how it sheds
//!   (tool output cut to 16 K chars, then tool calls cut to 300 chars, then the oldest events dropped behind an
//!   "Earlier history not shown" notice), one message larger than the budget going out whole anyway, a catch-up that
//!   does not fit turning into a reset (and one that fits only once tool output is cut carrying the cut output), the
//!   10000-event log (max_events), bridge/media's offset API with 128 K-char slices, the 25 MB one-call upload,
//!   readFile's 512 KB default and 4 MB cap, browse's 500 files, max_listed, and session/list never paging.
//!
//! Not covered here: how subagent updates are shed (only the hub_fit_snapshot golden fixture in snapshot.rs), and the
//! caps in bridge/remote/helper.mjs, which runs for remote agents and for base64 reads and uploads: readFile base64
//! refused past 32 MB (MAX_DOWNLOAD), its own 512 KB / 4 MB text caps, bridge/shell output cut to 30000 chars per
//! stream (SHELL_MAX_CHARS), stored uploads pruned past 256 MB in total or by age.
//!
//! The WebSocket side (48 MB inbound frames, 1009 past that, big outbound frames) is in server.rs (big_frames_both_ways,
//! phone_over_websocket); the router's merged session list in router/tests.rs (limit_the_merged_session_list_is_one_page).
//!
//! Assertions go through the phone's view (render(): the transcript a phone would show), so a snapshot that is
//! compacted differently, or arrives in pages, still compares equal.

use super::snapshot::SNAPSHOT_BUDGET;
use super::*;
use crate::client::Client;
use crate::json::Map;
use crate::media::MEDIA_CHUNK;

fn node() -> String { std::env::var("LEASH_NODE").unwrap_or_else(|_| if platform::exists("/opt/node22/bin/node") { "/opt/node22/bin/node".into() } else { "node".into() }) }
fn mock() -> String { format!("{}/tests/fixtures/mock-agent.mjs", env!("CARGO_MANIFEST_DIR")) }

struct Phone { client: ClientRef, got: Arc<Mutex<Vec<Value>>> }

impl Phone {
    fn new(id: u64) -> Phone {
        let got = Arc::new(Mutex::new(Vec::new()));
        let g = got.clone();
        Phone { client: Client::new(id, Box::new(move |v| g.lock().unwrap().push(v)), Map::new()), got }
    }
    fn updates(&self, sid: &str) -> Vec<Value> {
        self.got.lock().unwrap().iter().filter(|m| m.get("op").as_str() == Some("update") && m.get("sessionId").as_str() == Some(sid)).cloned().collect()
    }
}

fn hub_with(max_events: usize, max_listed: usize, env: &[(&str, &str)]) -> Hub {
    let mut agent_env = platform::process_env();
    for (k, v) in env { agent_env.insert(k.to_string(), v.to_string()); }
    let h = Hub::new(HubOptions {
        id: "agy".into(), agent_command: node(), agent_args: vec![mock()], agent_env, log: Arc::new(|_| {}),
        home: std::env::temp_dir().to_string_lossy().into_owned(), locks: Locks::Off, idle_close_ms: 0,
        max_events, max_listed, ..Default::default()
    });
    h.start_agent();
    assert_eq!(h.agent_state(), "ready");
    h
}
fn hub() -> Hub { hub_with(10000, 0, &[]) }

/// A hub with no agent running: what the log, attach and media do needs none (and a test that starts no agent leaves
/// the CPU to the timing-sensitive tests next to it).
fn bare(max_events: usize) -> Hub {
    Hub::new(HubOptions { id: "agy".into(), log: Arc::new(|_| {}), home: std::env::temp_dir().to_string_lossy().into_owned(),
        locks: Locks::Off, idle_close_ms: 0, max_events, ..Default::default() })
}

/// A loaded session made by hand, with `p` subscribed to it (as session/new leaves it).
fn session(h: &Hub, p: &Phone) -> String {
    let sid = format!("t-{}", crate::crypto::random_hex(4));
    let mut st = h.lock();
    let cwd = std::env::temp_dir().to_string_lossy().into_owned();
    let s = h.session_mut(&mut st, &sid, Some(cwd.as_str()));
    s.loaded = true;
    s.subscribe(&p.client);
    sid
}

/// These tests move megabytes of JSON in a debug build: one at a time, so the timing-sensitive tests that run beside
/// them (notify, team) are not starved.
fn serial() -> std::sync::MutexGuard<'static, ()> {
    static SERIAL: Mutex<()> = Mutex::new(());
    SERIAL.lock().unwrap_or_else(|e| e.into_inner())
}

/// A new session with `p` subscribed to it.
fn new_session(h: &Hub, p: &Phone) -> String {
    let r = h.handle_call(Some(&p.client), "session/new", obj! { "cwd" => std::env::temp_dir().to_string_lossy().into_owned() }).unwrap();
    assert_eq!(r.get("lastSeq").as_f64(), Some(0.0));
    r.get("sessionId").to_js_string()
}

/// Log an update as if the agent had sent it (the same path: record() logs it and sends it to the subscribers).
fn rec(h: &Hub, sid: &str, u: Value) { let mut st = h.lock(); h.record(&mut st, sid, u); }

fn chunk(kind: &str, msg: &str, text: &str) -> Value {
    obj! { "sessionUpdate" => kind, "messageId" => msg, "content" => obj! { "type" => "text", "text" => text } }
}
fn say(msg: &str, text: &str) -> Value { chunk("agent_message_chunk", msg, text) }
fn tool(id: &str, output: &str) -> Value {
    obj! { "sessionUpdate" => "tool_call", "toolCallId" => id, "title" => format!("Run {}", id), "kind" => "execute", "status" => "in_progress",
        "content" => vec![obj! { "type" => "content", "content" => obj! { "type" => "text", "text" => output } }] }
}
fn tool_done(id: &str) -> Value { obj! { "sessionUpdate" => "tool_call_update", "toolCallId" => id, "status" => "completed" } }
fn image(data: &str) -> Value {
    obj! { "sessionUpdate" => "user_message_chunk", "content" => obj! { "type" => "image", "mimeType" => "image/png", "data" => data } }
}

fn attach(h: &Hub, p: Option<&Phone>, sid: &str, cursor: Option<(&Value, f64)>) -> Value {
    let mut params = obj! { "sessionId" => sid };
    if let Some((epoch, since)) = cursor { params.set("epoch", epoch.clone()); params.set("sinceSeq", since); }
    h.handle_call(p.map(|p| &p.client), "bridge/attach", params).unwrap()
}
fn seqs(events: &Value) -> Vec<u64> { events.items().iter().map(|e| e.get("seq").as_u64().unwrap()).collect() }
fn is_marker(e: &Value) -> bool { e.at(&["update", "_meta", "leash", "historyTruncated"]).truthy() }

/// What a phone shows for a list of {seq, update}: text runs joined (per kind and message, as the phone groups them),
/// each tool call once where it first appeared with its latest status and output. The same for the raw log and for a
/// compacted snapshot of it.
fn render(events: &[Value]) -> Vec<String> {
    let mut out: Vec<(String, String)> = Vec::new();
    let mut tools: HashMap<String, usize> = HashMap::new();
    let mut tool_state: HashMap<String, (String, String)> = HashMap::new();
    for e in events {
        let u = e.get("update");
        let kind = u.get("sessionUpdate").str_or_empty().to_string();
        if util::CHUNK_KINDS.contains(&kind.as_str()) && u.get("content").get("type").as_str() == Some("text") {
            let key = format!("{} {}", kind, u.get("messageId").to_json());
            let text = u.get("content").get("text").to_js_string();
            let same = out.last().is_some_and(|(k, _)| *k == key);
            if same { out.last_mut().unwrap().1.push_str(&text); } else { out.push((key, text)); }
            continue;
        }
        if util::is_tool(u) {
            let id = u.get("toolCallId").to_js_string();
            let st = tool_state.entry(id.clone()).or_default();
            if u.get("status").truthy() { st.0 = u.get("status").to_js_string(); }
            if let Some(b) = u.get("content").items().first() { st.1 = b.get("content").get("text").to_js_string(); }
            if !tools.contains_key(&id) { tools.insert(id.clone(), out.len()); out.push((format!("tool {}", id), String::new())); }
            continue;
        }
        out.push((kind, u.to_json()));
    }
    for (id, i) in &tools { let (s, o) = &tool_state[id]; out[*i].1 = format!("{} {}", s, o); }
    out.into_iter().map(|(k, t)| format!("{}: {}", k, t)).collect()
}

/// A phone's copy of a session: a snapshot, then deltas and live updates appended. Panics on a gap or a repeat.
struct PhoneCopy { epoch: String, last: u64, events: Vec<Value> }
impl PhoneCopy {
    fn from_attach(a: &Value) -> PhoneCopy {
        assert!(a.get("reset").truthy(), "a first attach is a snapshot");
        let events = a.get("events").items().to_vec();
        let s = seqs(a.get("events"));
        assert!(s.windows(2).all(|w| w[0] < w[1]), "snapshot seqs increase: {:?}", s);
        let last = a.get("lastSeq").as_u64().unwrap();
        if let Some(&l) = s.last() { assert!(l <= last); }
        PhoneCopy { epoch: a.get("epoch").to_js_string(), last, events }
    }
    /// A catch-up attach: a reset replaces the copy, a delta must start right after it and end at lastSeq.
    fn catch_up(&mut self, a: &Value) {
        if a.get("reset").truthy() { *self = PhoneCopy::from_attach(a); return; }
        assert_eq!(a.get("epoch").as_str(), Some(self.epoch.as_str()));
        let s = seqs(a.get("events"));
        assert!(s.windows(2).all(|w| w[0] < w[1]), "delta seqs increase: {:?}", s);
        if let Some(&f) = s.first() { assert!(f > self.last, "delta starts after {}: {:?}", self.last, s); }
        let last = a.get("lastSeq").as_u64().unwrap();
        assert_eq!(s.last().copied().unwrap_or(self.last), last, "a delta ends at lastSeq");
        self.events.extend(a.get("events").items().iter().cloned());
        self.last = last;
    }
    fn live(&mut self, m: &Value) {
        assert_eq!(m.get("epoch").as_str(), Some(self.epoch.as_str()));
        let seq = m.get("seq").as_u64().unwrap();
        assert_eq!(seq, self.last + 1, "live update right after the copy");
        self.last = seq;
        self.events.push(obj! { "seq" => seq, "update" => m.get("update").clone() });
    }
}

fn wait_for<T>(what: &str, secs: u64, mut f: impl FnMut() -> Option<T>) -> T {
    let end = rt::now_ms() + secs * 1000;
    loop {
        if let Some(v) = f() { return v; }
        if rt::now_ms() > end { panic!("timed out waiting for {}", what); }
        rt::sleep_ms(10);
    }
}

/// Every slice of a picture, fetched as a phone does: from offset 0 until it has `total` characters.
fn fetch_media(h: &Hub, sid: &str, r: &str) -> (String, Vec<usize>) {
    let mut data = String::new();
    let mut sizes = Vec::new();
    loop {
        let m = h.handle_call(None, "bridge/media", obj! { "sessionId" => sid, "ref" => r, "offset" => data.len() }).unwrap();
        assert_eq!(m.get("offset").as_u64(), Some(data.len() as u64));
        let part = m.get("data").to_js_string();
        assert!(!part.is_empty());
        sizes.push(part.len());
        data.push_str(&part);
        if data.len() as u64 >= m.get("total").as_u64().unwrap() { return (data, sizes); }
    }
}

/// Base64 of a PNG header (`w` x `h`) followed by `len` bytes of filler.
fn png_b64(w: u32, h: u32, len: usize) -> String {
    let mut b = vec![0x89, b'P', b'N', b'G', 13, 10, 26, 10, 0, 0, 0, 13];
    b.extend_from_slice(b"IHDR");
    b.extend_from_slice(&w.to_be_bytes());
    b.extend_from_slice(&h.to_be_bytes());
    b.extend((0..len).map(|i| (i * 31 % 251) as u8));
    crate::crypto::base64(&b)
}

// ------------------------------------------------------------------------------------------------- contracts

#[test]
fn contract_live_updates_are_gapless_and_an_attach_mid_stream_joins_without_a_seam() {
    let _serial = serial();
    let h = bare(10000);
    let a = Phone::new(1);
    let sid = session(&h, &a);
    let mut sent = String::new();
    for i in 0..20 { let w = format!("w{} ", i); sent.push_str(&w); rec(&h, &sid, say("m1", &w)); }
    rec(&h, &sid, tool("t1", "first output"));
    // a second phone opens the conversation half way through
    let b = Phone::new(2);
    let mut copy = PhoneCopy::from_attach(&attach(&h, Some(&b), &sid, None));
    assert_eq!(copy.last, 21);
    rec(&h, &sid, tool_done("t1"));
    for i in 20..50 { let w = format!("w{} ", i); sent.push_str(&w); rec(&h, &sid, say("m2", &w)); }
    for m in b.updates(&sid) { copy.live(&m); }
    assert_eq!(copy.last, 52);
    // the phone that was there all along got every update, in order, in one epoch
    let all = a.updates(&sid);
    assert_eq!(all.iter().map(|m| m.get("seq").as_u64().unwrap()).collect::<Vec<_>>(), (1..=52).collect::<Vec<u64>>());
    assert!(all.iter().all(|m| m.get("epoch") == all[0].get("epoch")));
    // both phones show the same conversation, and a fresh snapshot shows it too
    let from_live: Vec<Value> = all.iter().map(|m| obj! { "seq" => m.get("seq").clone(), "update" => m.get("update").clone() }).collect();
    let fresh = attach(&h, None, &sid, None);
    assert_eq!(render(&copy.events), render(&from_live));
    assert_eq!(render(fresh.get("events").items()), render(&from_live));
    let text: String = render(&from_live).iter().filter(|l| l.starts_with("agent_message_chunk")).map(|l| l.splitn(2, ": ").nth(1).unwrap().to_string()).collect();
    assert_eq!(text, sent, "chunks merged into runs still carry every character");
    assert!(render(&from_live).contains(&"tool t1: completed first output".to_string()));
    h.stop();
}

#[test]
fn contract_a_catch_up_is_exact_or_a_reset() {
    let _serial = serial();
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let first = attach(&h, None, &sid, None);
    let epoch = first.get("epoch").clone();
    for i in 0..10 {
        rec(&h, &sid, say(&format!("m{}", i), &format!("part {} a ", i)));
        rec(&h, &sid, say(&format!("m{}", i), &format!("part {} b", i)));
        rec(&h, &sid, tool(&format!("t{}", i), &format!("out {}", i)));
        if i % 2 == 0 { rec(&h, &sid, tool_done(&format!("t{}", i))); }
    }
    let last = h.lock().sessions.get(&sid).unwrap().seq;
    assert_eq!(last, 35);
    let full = render(attach(&h, None, &sid, None).get("events").items());
    let log: Vec<Value> = p.updates(&sid).iter().map(|m| obj! { "seq" => m.get("seq").clone(), "update" => m.get("update").clone() }).collect();
    for since in [0, 1, 2, 17, 34, 35] {
        // a phone that has everything up to `since`, catching up
        let mut copy = PhoneCopy { epoch: epoch.to_js_string(), last: since, events: log.iter().filter(|e| e.get("seq").as_u64().unwrap() <= since).cloned().collect() };
        let a = attach(&h, None, &sid, Some((&epoch, since as f64)));
        assert!(!a.get("reset").truthy(), "since {}: a small catch-up is a delta", since);
        copy.catch_up(&a);
        assert_eq!(copy.last, last);
        assert_eq!(render(&copy.events), full, "since {}", since);
    }
    // nothing missed: an empty delta
    let a = attach(&h, None, &sid, Some((&epoch, last as f64)));
    assert!(!a.get("reset").truthy() && a.get("events").items().is_empty());
    h.stop();
}

#[test]
fn contract_a_cursor_the_bridge_cannot_honour_gets_a_full_snapshot() {
    let _serial = serial();
    let h = bare(10);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    for i in 0..25 { rec(&h, &sid, say(&format!("m{}", i), &format!("line {}", i))); }
    let a = attach(&h, None, &sid, None);
    let epoch = a.get("epoch").clone();
    let snapshot = render(a.get("events").items());
    let cases: Vec<(&str, Value)> = vec![
        ("no epoch", obj! { "sessionId" => sid.as_str(), "sinceSeq" => 20 }),
        ("another epoch", obj! { "sessionId" => sid.as_str(), "epoch" => "not-this-one", "sinceSeq" => 20 }),
        ("past lastSeq", obj! { "sessionId" => sid.as_str(), "epoch" => epoch.clone(), "sinceSeq" => 26 }),
        ("before the log's start", obj! { "sessionId" => sid.as_str(), "epoch" => epoch.clone(), "sinceSeq" => 3 }),
        ("session/load", obj! { "sessionId" => sid.as_str(), "epoch" => epoch.clone(), "sinceSeq" => 24 }),
    ];
    for (what, params) in cases {
        let method = if what == "session/load" { "session/load" } else { "bridge/attach" };
        let r = h.handle_call(None, method, params).unwrap();
        assert!(r.get("reset").truthy(), "{}: reset", what);
        assert_eq!(r.get("lastSeq").as_u64(), Some(25), "{}", what);
        assert_eq!(render(r.get("events").items()), snapshot, "{}: the same snapshot", what);
    }
    // the edge that still fits: everything after the first event the log holds
    let r = attach(&h, None, &sid, Some((&epoch, 15.0)));
    assert!(!r.get("reset").truthy());
    assert_eq!(seqs(r.get("events")), (16..=25).collect::<Vec<u64>>());
    h.stop();
}

#[test]
fn contract_after_a_reload_an_old_cursor_gets_a_reset_in_a_new_epoch() {
    let _serial = serial();
    let h = hub();
    let p = Phone::new(1);
    let sid = new_session(&h, &p);
    assert_eq!(h.handle_call(None, "session/prompt", obj! { "id" => crate::crypto::uuid(), "sessionId" => sid.as_str(), "prompt" => vec![obj! { "type" => "text", "text" => "hi" }] }).unwrap().get("stopReason").as_str(), Some("end_turn"));
    let before = attach(&h, None, &sid, None);
    let (epoch, last) = (before.get("epoch").clone(), before.get("lastSeq").as_f64().unwrap());
    assert!(last > 3.0);
    // the conversation is closed here and opened again: the agent replays it, the bridge numbers it afresh
    h.release_session(&sid);
    let a = h.handle_call(Some(&p.client), "bridge/attach", obj! { "sessionId" => sid.as_str(), "epoch" => epoch.clone(), "sinceSeq" => last }).unwrap();
    assert!(a.get("reset").truthy());
    assert_ne!(a.get("epoch"), &epoch);
    let s = seqs(a.get("events"));
    assert_eq!(s.first().copied(), Some(1), "numbered from 1 again");
    assert_eq!(s.last().copied(), a.get("lastSeq").as_u64());
    assert!(render(a.get("events").items()).iter().any(|l| l.contains("Sure, editing the file.")), "the replay is in it");
    h.stop();
}

#[test]
fn contract_pictures_go_by_reference_and_come_back_byte_for_byte() {
    let _serial = serial();
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let data = png_b64(640, 480, 300 * 1024);
    rec(&h, &sid, image(&data));
    let live = p.updates(&sid);
    let block = live[0].get("update").get("content").clone();
    assert_eq!(block.get("type").as_str(), Some("image"));
    assert!(block.get("data").is_null(), "no bytes in the update");
    assert!(!live[0].to_json().contains(&data[..64]), "no bytes anywhere in it");
    assert_eq!(block.get("size").as_u64(), Some(24 + 300 * 1024));
    assert_eq!((block.get("width").as_u64(), block.get("height").as_u64()), (Some(640), Some(480)));
    let r = block.get("ref").to_js_string();
    // a snapshot names the same picture the same way
    let a = attach(&h, None, &sid, None);
    assert_eq!(a.get("events").idx(0).get("update").get("content"), &block);
    let (got, _) = fetch_media(&h, &sid, &r);
    assert!(got == data, "reassembled {} chars, sent {}", got.len(), data.len());
    h.stop();
}

#[test]
fn limit_media_is_fetched_by_character_offset_with_these_errors() {
    // pins: bridge/media's shape ({ref, mimeType, offset, total, data}) and its errors. A chunked transport may replace it.
    let _serial = serial();
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let data = png_b64(16, 16, 4096);
    rec(&h, &sid, image(&data));
    let r = p.updates(&sid)[0].get("update").get("content").get("ref").to_js_string();
    // a slice from the middle is that part of it
    let m = h.handle_call(None, "bridge/media", obj! { "sessionId" => sid.as_str(), "ref" => r.as_str(), "offset" => 1000 }).unwrap();
    assert!(data[1000..].starts_with(m.get("data").str_or_empty()));
    assert_eq!(m.get("total").as_u64(), Some(data.len() as u64));
    assert_eq!(m.get("mimeType").as_str(), Some("image/png"));
    // asking wrong
    let err = |params: Value| h.handle_call(None, "bridge/media", params).unwrap_err().code;
    assert_eq!(err(obj! { "sessionId" => sid.as_str(), "ref" => r.as_str(), "offset" => data.len() }), -32602, "offset at the end");
    assert_eq!(err(obj! { "sessionId" => sid.as_str(), "ref" => r.as_str(), "offset" => -1 }), -32602);
    assert_eq!(err(obj! { "sessionId" => sid.as_str(), "ref" => r.as_str(), "offset" => 1.5 }), -32602);
    assert_eq!(err(obj! { "sessionId" => sid.as_str(), "ref" => r.as_str(), "offset" => "10" }), -32602);
    assert_eq!(err(obj! { "sessionId" => sid.as_str(), "ref" => "m_nope" }), -32004);
    assert_eq!(err(obj! { "sessionId" => "no-such-session", "ref" => r.as_str() }), -32004);
    assert_eq!(err(obj! { "ref" => r.as_str() }), -32602);
    assert_eq!(err(obj! { "sessionId" => sid.as_str() }), -32602);
    h.stop();
}

#[test]
fn contract_a_picture_lives_as_long_as_an_event_that_shows_it() {
    let _serial = serial();
    let h = bare(4);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let (one, two) = (png_b64(2, 2, 10), png_b64(3, 3, 10));
    rec(&h, &sid, image(&one));
    rec(&h, &sid, image(&two));
    rec(&h, &sid, image(&one));   // the same picture again: one copy, two events
    let refs: Vec<String> = p.updates(&sid).iter().map(|m| m.get("update").get("content").get("ref").to_js_string()).collect();
    assert_eq!(refs[0], refs[2]);
    assert_ne!(refs[0], refs[1]);
    let media = |r: &str| h.handle_call(None, "bridge/media", obj! { "sessionId" => sid.as_str(), "ref" => r });
    rec(&h, &sid, say("x", "a"));
    rec(&h, &sid, say("y", "b"));   // the log holds 4: the first event is gone, its picture is still shown by the third
    assert_eq!(media(&refs[0]).unwrap().get("data").as_str(), Some(one.as_str()));
    rec(&h, &sid, say("z", "c"));   // the second event goes, and its picture with it
    assert_eq!(media(&refs[1]).unwrap_err().code, -32004);
    assert!(media(&refs[0]).is_ok());
    rec(&h, &sid, say("w", "d"));
    assert_eq!(media(&refs[0]).unwrap_err().code, -32004, "the last event that showed it is gone");
    h.stop();
}

#[test]
fn contract_a_load_replays_into_the_attach_with_its_pictures() {
    let _serial = serial();
    let h = hub();
    let p = Phone::new(1);
    let a = h.handle_call(Some(&p.client), "session/load", obj! { "sessionId" => "pics-1", "cwd" => "/tmp/proj" }).unwrap();
    assert!(a.get("reset").truthy());
    let block = a.get("events").idx(0).get("update").get("content").clone();
    assert!(block.get("data").is_null());
    let (got, _) = fetch_media(&h, "pics-1", block.get("ref").str_or_empty());
    assert_eq!(got, "cmVwbGF5ZWQtcGljdHVyZQ==");
    assert!(p.updates("pics-1").is_empty(), "the replay is in the attach result, not sent as live updates");
    let old = h.handle_call(Some(&p.client), "session/load", obj! { "sessionId" => "old-1", "cwd" => "/tmp/proj" }).unwrap();
    let shown = render(old.get("events").items());
    assert!(shown.iter().any(|l| l.ends_with(": Hi! How can I help?")), "{:?}", shown);
    h.stop();
}

#[test]
fn contract_multi_megabyte_payloads_cross_the_agent_pipe_whole() {
    let _serial = serial();
    let h = hub();
    let p = Phone::new(1);
    let sid = new_session(&h, &p);
    // one 3 MB prompt line to the agent, a 2 MB picture with it; one 3 MB message line and one 3 MB tool line back
    let n = 3 * 1024 * 1024;
    let filler: String = "xyz ".repeat(n / 4);
    let prompt = format!("bigreply {} {}", n, filler);
    let pic = png_b64(8, 8, 2 * 1024 * 1024);
    let params = obj! { "sessionId" => sid.as_str(), "id" => crate::crypto::uuid(), "prompt" => vec![
        obj! { "type" => "text", "text" => prompt.as_str() },
        obj! { "type" => "image", "mimeType" => "image/png", "data" => pic.as_str() },
    ] };
    let r = h.handle_call(Some(&p.client), "session/prompt", params).unwrap();
    assert_eq!(r.get("stopReason").as_str(), Some("end_turn"));
    let ups = wait_for("the turn's updates", 30, || {
        let u = p.updates(&sid);
        u.iter().any(|m| m.get("update").get("sessionUpdate").as_str() == Some("session_info_update")).then_some(u)
    });
    let kinds = |k: &str| ups.iter().filter(|m| m.get("update").get("sessionUpdate").as_str() == Some(k)).map(|m| m.get("update").clone()).collect::<Vec<_>>();
    // what reached the agent
    let info = kinds("session_info_update").pop().unwrap();
    let echoed = info.at(&["_meta", "mockPrompt"]).to_js_string();
    assert!(echoed == prompt, "the agent got {} chars of a {} char prompt", echoed.len(), prompt.len());
    assert_eq!(info.at(&["_meta", "mockImages"]).idx(0).as_str(), Some(crate::crypto::hex(&crate::crypto::sha256(pic.as_bytes())).as_str()));
    // the prompt's echo to the phones: the text whole, the picture by reference
    let echo = kinds("user_message_chunk");
    assert!(echo.iter().any(|u| u.get("content").get("text").as_str() == Some(prompt.as_str())));
    assert!(echo.iter().any(|u| u.get("content").get("type").as_str() == Some("image") && u.get("content").get("data").is_null()));
    // what came back: live updates carry it uncut
    let want: String = "0123456789abcdef".repeat(n / 16 + 1)[..n].to_string();
    let big = kinds("agent_message_chunk").into_iter().find(|u| u.get("messageId").as_str() == Some("big")).expect("the big message");
    assert!(big.get("content").get("text").as_str() == Some(want.as_str()), "message cut in the live update");
    let t = kinds("tool_call").into_iter().find(|u| u.get("toolCallId").as_str() == Some("big1")).expect("the big tool call");
    assert!(t.get("content").idx(0).get("content").get("text").as_str() == Some(want.as_str()), "tool output cut in the live update");
    let seq: Vec<u64> = ups.iter().map(|m| m.get("seq").as_u64().unwrap()).collect();
    assert_eq!(seq, (1..=seq.len() as u64).collect::<Vec<_>>());
    h.stop();
}

// ------------------------------------------------------------------------------------------------- current limits

#[test]
fn limit_an_attach_sheds_the_oldest_history_to_fit_2mb() {
    let _serial = serial();
    // pins: SNAPSHOT_BUDGET (2 MB) for the events of an attach; separate messages are dropped oldest first behind a
    // notice. A paged attach would replace this with "the first page is the newest, older pages on request".
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let body = "m".repeat(10 * 1024);
    for i in 0..300 { rec(&h, &sid, say(&format!("msg{}", i), &body)); }
    let a = attach(&h, None, &sid, None);
    let events = a.get("events").items();
    assert!(a.get("events").json_len() <= SNAPSHOT_BUDGET, "{} bytes", a.get("events").json_len());
    assert!(is_marker(&events[0]));
    assert_eq!(events[0].at(&["update", "notice"]).as_str(), Some("historyTruncated"));
    let s = seqs(a.get("events"));
    assert_eq!(s[0] + 1, s[1], "the notice takes the seq before the first event kept");
    assert_eq!(*s.last().unwrap(), 300, "the newest is kept");
    assert!(s[1] > 50 && s[1] < 150, "about 2 MB of 3 MB kept: from {}", s[1]);
    assert!(events[1..].iter().all(|e| e.at(&["update", "content", "text"]).as_str() == Some(body.as_str())), "kept messages are whole");
    h.stop();
}

#[test]
fn limit_one_message_bigger_than_the_budget_still_goes_out_whole() {
    let _serial = serial();
    // pins: fit_snapshot never cuts message text and always keeps the newest event, so one 3 MB message makes a
    // 3 MB attach. Chunking would bound this.
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let big = "q".repeat(3 * 1024 * 1024);
    rec(&h, &sid, say("old", "earlier"));
    rec(&h, &sid, say("big", &big));
    let a = attach(&h, None, &sid, None);
    assert!(a.get("events").json_len() > SNAPSHOT_BUDGET);
    let last = a.get("events").items().last().unwrap().clone();
    assert!(last.at(&["update", "content", "text"]).as_str() == Some(big.as_str()));
    assert!(is_marker(a.get("events").idx(0)), "the rest is dropped");
    h.stop();
}

#[test]
fn limit_an_attach_cuts_tool_output_to_16k_characters_but_live_updates_have_it_whole() {
    let _serial = serial();
    // pins: LONG_TEXT (16 K UTF-16 units) per tool output block once a snapshot is over budget, and the note that
    // replaces the rest. A cut inside a surrogate pair goes before the character.
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let out = format!("{}\u{1F600}{}", "a".repeat(16383), "b".repeat(100 * 1024));
    for i in 0..30 { rec(&h, &sid, tool(&format!("t{}", i), &out)); }
    let live = p.updates(&sid);
    assert!(live.iter().all(|m| m.get("update").get("content").idx(0).get("content").get("text").as_str() == Some(out.as_str())));
    let a = attach(&h, None, &sid, None);
    assert!(a.get("events").json_len() <= SNAPSHOT_BUDGET);
    assert_eq!(a.get("events").items().len(), 30, "cutting was enough: nothing dropped");
    // the oldest are cut first, only as many as it takes
    let texts: Vec<String> = a.get("events").items().iter().map(|e| e.at(&["update", "content"]).idx(0).get("content").get("text").to_js_string()).collect();
    let cut = texts.iter().take_while(|t| **t != out).count();
    assert!(cut > 0 && cut < 30, "{} cut", cut);
    assert!(texts[cut..].iter().all(|t| *t == out), "the cut ones come first");
    for t in &texts[..cut] {
        let (kept, note) = t.split_once('\n').unwrap();
        assert_eq!(kept, "a".repeat(16383), "the emoji at the cut is left out whole");
        assert_eq!(note, "… [100 KB more not sent to the phone]");
    }
    h.stop();
}

#[test]
fn limit_an_attach_then_cuts_tool_calls_to_300_characters_oldest_first() {
    // pins: SHORT_TEXT, the second step of shedding: a tool call's input and output cut to 300 chars, a big diff
    // replaced by a line naming its file (kept in locations), oldest first and only as far as needed.
    let _serial = serial();
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let out = "o".repeat(15 * 1024);
    rec(&h, &sid, obj! { "sessionUpdate" => "tool_call", "toolCallId" => "d", "title" => "Edit a.rs", "kind" => "edit", "status" => "completed",
        "content" => vec![obj! { "type" => "diff", "path" => "/w/a.rs", "oldText" => "x".repeat(2000), "newText" => "y".repeat(2000) }] });
    for i in 0..200 { rec(&h, &sid, tool(&format!("t{}", i), &out)); }
    let a = attach(&h, None, &sid, None);
    let events = a.get("events").items();
    assert!(a.get("events").json_len() <= SNAPSHOT_BUDGET);
    assert_eq!(events.len(), 201, "nothing dropped");
    assert!(!is_marker(&events[0]));
    let d = events[0].get("update");
    assert_eq!(d.get("content").idx(0).get("content").get("text").as_str(), Some("[changes to /w/a.rs not sent to the phone (4 KB)]"));
    assert_eq!(d.get("locations").idx(0).get("path").as_str(), Some("/w/a.rs"));
    let texts: Vec<String> = events[1..].iter().map(|e| e.at(&["update", "content"]).idx(0).get("content").get("text").to_js_string()).collect();
    let cut = texts.iter().take_while(|t| **t != out).count();
    assert!(cut > 0 && cut < 200, "{} cut", cut);
    assert!(texts[cut..].iter().all(|t| *t == out), "the cut ones come first");
    assert_eq!(texts[0], format!("{}\n… [15 KB more not sent to the phone]", "o".repeat(300)));
    h.stop();
}

#[test]
fn limit_a_catch_up_that_fits_once_tool_output_is_cut_carries_the_cut_output() {
    // pins: a catch-up sheds nothing but still cuts tool output to 16 K chars, so the phone gets less than a live
    // update had (without a reset or any sign beyond the note in the text).
    let _serial = serial();
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    rec(&h, &sid, say("a", "before"));
    let a = attach(&h, None, &sid, None);
    let out = "c".repeat(100 * 1024);
    for i in 0..30 { rec(&h, &sid, tool(&format!("t{}", i), &out)); }
    let r = attach(&h, None, &sid, Some((a.get("epoch"), 1.0)));
    assert!(!r.get("reset").truthy());
    assert_eq!(seqs(r.get("events")), (2..=31).collect::<Vec<u64>>());
    let first = r.get("events").idx(0).at(&["update", "content"]).idx(0).get("content").get("text").to_js_string();
    assert!(first.starts_with(&"c".repeat(16384)) && first.ends_with("more not sent to the phone]"));
    h.stop();
}

#[test]
fn limit_a_catch_up_that_does_not_fit_turns_into_a_reset() {
    let _serial = serial();
    // pins: a delta goes through the same 2 MB budget without shedding and is all or nothing. Paged catch-up would
    // send it in parts instead.
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    rec(&h, &sid, say("a", "before"));
    let a = attach(&h, None, &sid, None);
    let body = "k".repeat(10 * 1024);
    for i in 0..300 { rec(&h, &sid, say(&format!("msg{}", i), &body)); }
    let r = attach(&h, None, &sid, Some((a.get("epoch"), 1.0)));
    assert!(r.get("reset").truthy());
    assert!(is_marker(r.get("events").idx(0)));
    // a smaller one is still a delta
    let r = attach(&h, None, &sid, Some((a.get("epoch"), 200.0)));
    assert!(!r.get("reset").truthy());
    assert_eq!(seqs(r.get("events")), (201..=301).collect::<Vec<u64>>());
    h.stop();
}

#[test]
fn limit_the_log_keeps_max_events_and_a_snapshot_says_it_is_cut() {
    let _serial = serial();
    // pins: HubOptions.max_events (10000 by default) per session; older events are gone for good (a reload replays
    // them from the agent).
    assert_eq!(HubOptions::default().max_events, 10000);
    let h = bare(10);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    for i in 0..25 { rec(&h, &sid, say(&format!("m{}", i), "x")); }
    let a = attach(&h, None, &sid, None);
    assert_eq!(a.get("lastSeq").as_u64(), Some(25));
    assert_eq!(seqs(a.get("events")), (15..=25).collect::<Vec<u64>>());
    assert!(is_marker(a.get("events").idx(0)));
    assert!(a.get("events").items()[1..].iter().all(|e| !is_marker(e)));
    h.stop();
}

#[test]
fn limit_media_slices_are_128k_characters() {
    let _serial = serial();
    // pins: MEDIA_CHUNK, the most base64 one bridge/media result carries.
    assert_eq!(MEDIA_CHUNK, 128 * 1024);
    let h = bare(10000);
    let p = Phone::new(1);
    let sid = session(&h, &p);
    let data = png_b64(4, 4, 250 * 1024);
    rec(&h, &sid, image(&data));
    let r = p.updates(&sid)[0].get("update").get("content").get("ref").to_js_string();
    let (got, sizes) = fetch_media(&h, &sid, &r);
    assert_eq!(got.len(), data.len());
    assert_eq!(sizes, vec![MEDIA_CHUNK, MEDIA_CHUNK, data.len() - 2 * MEDIA_CHUNK]);
    h.stop();
}

#[test]
fn limit_an_upload_is_one_call_of_at_most_25mb() {
    let _serial = serial();
    // pins: MAX_UPLOAD; the whole file rides in one bridge/upload call as base64 (so in one WebSocket frame).
    assert_eq!(MAX_UPLOAD, 25 * 1024 * 1024);
    let h = bare(10000);
    let over = "A".repeat((MAX_UPLOAD + 3) / 3 * 4 + 4);
    let e = h.handle_call(None, "bridge/upload", obj! { "sessionId" => "s", "name" => "big.bin", "data" => over.as_str() }).unwrap_err();
    assert_eq!(e.code, -32007);
    assert!(e.message.contains("limit 25 MB"), "{}", e.message);
    let p = e.problem.expect("the apps word it");
    assert_eq!((p.kind, p.limit), (crate::protocol::CallFailure::FileTooLarge, Some(MAX_UPLOAD as u64)));
    assert!(p.size.unwrap() > MAX_UPLOAD as u64);
    assert_eq!(h.handle_call(None, "bridge/upload", obj! { "name" => "x" }).unwrap_err().code, -32602);
    h.stop();
}

fn scratch(name: &str) -> String {
    let d = std::env::temp_dir().join(format!("leash-transport-{}-{}", name, crate::crypto::random_hex(4)));
    std::fs::create_dir_all(&d).unwrap();
    d.to_string_lossy().into_owned()
}

#[test]
fn limit_read_file_text_is_512k_by_default_and_4mb_at_most() {
    let _serial = serial();
    // pins: bridge/readFile in text mode (no helper): 512 KB unless maxBytes says otherwise, never past 4 MB, with
    // truncated/size telling the phone what it missed. There is no offset to read on from.
    let h = bare(10000);
    let dir = scratch("read");
    let big = format!("{}/big.txt", dir);
    std::fs::write(&big, "r".repeat(5 * 1024 * 1024)).unwrap();
    let read = |params: Value| h.handle_call(None, "bridge/readFile", params).unwrap();
    let r = read(obj! { "path" => big.as_str() });
    assert_eq!(r.get("text").str_or_empty().len(), 512 * 1024);
    assert_eq!(r.get("size").as_u64(), Some(5 * 1024 * 1024));
    assert!(r.get("truncated").truthy());
    let r = read(obj! { "path" => big.as_str(), "maxBytes" => 64 * 1024 * 1024 });
    assert_eq!(r.get("text").str_or_empty().len(), 4 * 1024 * 1024);
    assert!(r.get("truncated").truthy());
    let r = read(obj! { "path" => big.as_str(), "maxBytes" => 10 });
    assert_eq!(r.get("text").as_str(), Some("rrrrrrrrrr"));
    let small = format!("{}/small.txt", dir);
    std::fs::write(&small, "hello").unwrap();
    let r = read(obj! { "path" => small.as_str() });
    assert_eq!((r.get("text").as_str(), r.get("truncated").truthy()), (Some("hello"), false));
    let bin = format!("{}/x.bin", dir);
    std::fs::write(&bin, [1u8, 0, 2, 3]).unwrap();
    let r = read(obj! { "path" => bin.as_str() });
    assert!(r.get("binary").truthy() && r.get("text").is_null());
    // what goes wrong is a kind with the path, for the apps to word
    let e = h.handle_call(None, "bridge/readFile", obj! { "path" => format!("{}/missing.txt", dir) }).unwrap_err();
    assert_eq!(e.problem.as_ref().map(|p| p.kind), Some(crate::protocol::CallFailure::FileNotFound), "{}", e.message);
    let e = h.handle_call(None, "bridge/readFile", obj! { "path" => dir.as_str(), "mode" => "base64" }).unwrap_err();
    assert_eq!((e.code, e.problem.as_ref().map(|p| p.kind)), (-32006, Some(crate::protocol::CallFailure::NotAFile)));
    let _ = std::fs::remove_dir_all(&dir);
    h.stop();
}

#[test]
fn limit_browse_lists_at_most_500_files_and_says_nothing_of_the_rest() {
    let _serial = serial();
    // pins: bridge/browse (no helper) cuts the file list to 500, sorted, with no count or cursor; folders are not cut.
    let h = bare(10000);
    let dir = scratch("browse");
    for i in 0..510 { std::fs::write(format!("{}/f{:04}.txt", dir, i), "").unwrap(); }
    for i in 0..3 { std::fs::create_dir(format!("{}/d{}", dir, i)).unwrap(); }
    let r = h.handle_call(None, "bridge/browse", obj! { "path" => dir.as_str() }).unwrap();
    let files = r.get("files").items();
    assert_eq!(files.len(), 500);
    assert_eq!(files[0].as_str(), Some("f0000.txt"));
    assert_eq!(files[499].as_str(), Some("f0499.txt"));
    assert_eq!(r.get("dirs").items().len(), 3);
    assert!(!r.has("truncated") && !r.has("nextCursor"));
    let _ = std::fs::remove_dir_all(&dir);
    h.stop();
}

#[test]
fn limit_session_list_keeps_the_newest_max_listed_and_does_not_page() {
    let _serial = serial();
    // pins: maxListed cuts the list (newest updatedAt first) with no cursor to the rest; the hub passes the agent's
    // answer through (the mock gives no nextCursor).
    // MOCK_LIST_PROMPTED: the agent lists the new conversation only once it has a message; until then the bridge
    // lists it with the time it was made, so it is the newest
    let h = hub_with(10000, 1, &[("MOCK_LIST_PROMPTED", "1")]);
    let p = Phone::new(1);
    let sid = new_session(&h, &p);
    let r = h.handle_call(None, "session/list", Value::object()).unwrap();
    let ids: Vec<String> = r.get("sessions").items().iter().map(|s| s.get("sessionId").to_js_string()).collect();
    assert_eq!(ids, vec![sid]);
    assert!(r.get("nextCursor").is_null());
    h.stop();
    let h = hub();
    let r = h.handle_call(None, "session/list", Value::object()).unwrap();
    assert!(r.get("sessions").items().iter().any(|s| s.get("sessionId").as_str() == Some("old-1")));
    h.stop();
}
