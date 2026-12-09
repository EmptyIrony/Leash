use super::*;
use crate::config::claude_agent_config;
use std::collections::{HashMap, HashSet};

const NODE: &str = "/n/bin/node";
const ADAPTER: &str = "/home/u/.leash/claude-acp/node_modules/@agentclientprotocol/claude-agent-acp/dist/index.js";
const CODEX: &str = "/home/u/.leash/codex-acp/node_modules/@agentclientprotocol/codex-acp/dist/index.js";

/// Deps for a pretend machine: `files` are the paths that exist, `cmds` the commands on PATH.
#[derive(Default)]
struct M { cmds: Vec<(&'static str, &'static str)>, files: Vec<&'static str>, env: Vec<(&'static str, &'static str)>, os: Option<&'static str>, home: Option<&'static str>, node_sqlite: bool, no_node: bool }

fn machine(m: M) -> Deps {
    let files: HashSet<String> = m.files.iter().map(|s| s.to_string()).collect();
    let cmds: HashMap<String, String> = m.cmds.iter().map(|(a, b)| (a.to_string(), b.to_string())).collect();
    let (f1, f2, f3) = (files.clone(), files.clone(), files);
    Deps { os: m.os.unwrap_or("linux").into(), env: m.env.iter().map(|(a, b)| (a.to_string(), b.to_string())).collect(), home: m.home.unwrap_or("/home/u").into(),
        find: Arc::new(move |c: &str| cmds.get(c).cloned().or_else(|| (c == NODE || (c.starts_with('/') && f1.contains(c))).then(|| c.to_string()))),
        exists: Arc::new(move |p: &str| f2.contains(p)),
        read_json: Arc::new(move |p: &str| f3.contains(p).then(|| obj! { "version" => "9.9.9" })),
        node: (!m.no_node).then(|| NODE.to_string()), node_sqlite: m.node_sqlite, bridge_dir: "/opt/leash/bridge".into(), config_path: "/home/u/.leash/config.json".into() }
}
fn ids(p: &Plan) -> Vec<String> { p.agents.iter().map(|a| format!("{}{}", a.id, if a.ok { "" } else { "!" })).collect() }
fn plan(cfg: &str, d: &Deps) -> Plan { plan_agents(&json::parse(cfg).unwrap(), d).unwrap() }

#[test]
fn detection_only_agy_then_agy_and_claude_then_nothing() {
    let p = plan("{}", &machine(M { cmds: vec![("agy", "/usr/bin/agy")], ..M::default() }));
    assert!(!p.explicit);
    assert_eq!(ids(&p), ["agy"]);
    assert_eq!(p.agents[0].command.as_deref(), Some("/usr/bin/agy"));
    assert_eq!(p.absent.iter().map(|a| a.id.as_str()).collect::<Vec<_>>(), ["claude", "codex"]);

    let both = plan("{}", &machine(M { cmds: vec![("agy", "/usr/bin/agy"), ("claude", "/usr/bin/claude")], files: vec![ADAPTER], ..M::default() }));
    assert_eq!(ids(&both), ["agy", "claude"]);
    let c = &both.agents[1].def;
    assert_eq!(c.get("command").str_or_empty(), NODE);
    assert_eq!(c.get("args").to_json(), format!("[\"{}\"]", ADAPTER));
    assert_eq!(c.get("helper").to_json(), format!("[\"{}\",\"/opt/leash/bridge/remote/helper.mjs\"]", NODE));
    assert_eq!(c.get("env").get("CLAUDE_CODE_EXECUTABLE").str_or_empty(), "/usr/bin/claude");
    assert_eq!(c.get("envUnset").to_json(), r#"["ANTHROPIC_API_KEY"]"#);
    assert_eq!(ids(&plan("{}", &machine(M { files: vec![ADAPTER], ..M::default() }))), ["claude"]);

    let none = plan("{}", &machine(M::default()));
    assert_eq!(ids(&none), ["agy!"]);
    let hint = none.agents[0].hint.clone().unwrap();
    assert!(hint.contains("agy not found: install the Antigravity CLI") && hint.contains("claude-agent-acp"), "{}", hint);
}

#[test]
fn agy_args_and_the_desktop_data_dir() {
    assert_eq!(default_agy_entry(&machine(M::default())).get("args").to_json(), r#"["acp"]"#);
    assert_eq!(default_agy_entry(&machine(M { files: vec!["/home/u/.gemini/antigravity"], ..M::default() })).get("args").to_json(), r#"["acp","--app-data-dir","antigravity"]"#);
    let win = machine(M { os: Some("win32"), home: Some("C:\\Users\\me"), files: vec!["C:\\Users\\me\\.gemini\\antigravity"], ..M::default() });
    assert_eq!(default_agy_entry(&win).get("args").to_json(), r#"["acp","--app-data-dir","antigravity"]"#);
}

#[test]
fn explicit_config_is_authoritative_and_env_override() {
    let d = machine(M { cmds: vec![("agy", "/usr/bin/agy"), ("claude", "/usr/bin/claude")], files: vec![ADAPTER], ..M::default() });
    let p = plan(r#"{"agents":[{"id":"agy","command":"agy","args":["acp"]},{"id":"other","label":"Other","command":"/nope/other","args":[]}]}"#, &d);
    assert!(p.explicit);
    assert_eq!(ids(&p), ["agy", "other!"]);
    let h = p.agents[1].hint.clone().unwrap();
    assert!(h.starts_with("command \"/nope/other\" not found") && h.ends_with("config.json"), "{}", h);
    assert_eq!(ids(&plan(r#"{"agents":[{"id":"agy","command":"agy","args":[]}]}"#, &machine(M::default()))), ["agy!"]);
    let local = plan_agents(&obj! { "agents" => arr![local_claude_entry()] }, &machine(M::default())).unwrap();
    assert!(!local.agents[0].ok);
    assert!(local.agents[0].hint.clone().unwrap().contains("npm install --prefix \"/home/u/.leash/claude-acp\" @agentclientprotocol/claude-agent-acp"));
    let o = plan("{}", &machine(M { env: vec![("LEASH_AGENT_CMD", "/x/mock"), ("LEASH_AGENT_ARGS", "[\"a\"]")], files: vec!["/x/mock"], ..M::default() }));
    assert_eq!(o.agents[0].command.as_deref(), Some("/x/mock"));
    assert_eq!(o.agents[0].def.get("args").to_json(), r#"["a"]"#);
}

#[test]
fn adapter_search_order_never_npx_and_node_missing() {
    let rel = "node_modules/@agentclientprotocol/claude-agent-acp/dist/index.js";
    let e = format!("/e/{}", rel);
    let b = format!("/opt/leash/bridge/{}", rel);
    let leak = |s: String| -> &'static str { Box::leak(s.into_boxed_str()) };
    assert_eq!(find_claude_adapter(&machine(M { env: vec![("LEASH_CLAUDE_ACP_DIR", "/e")], files: vec![leak(e.clone()), ADAPTER], ..M::default() })).unwrap().path, e);
    assert_eq!(find_claude_adapter(&machine(M { files: vec![ADAPTER, "/home/u/.leash/claude-acp/node_modules/@agentclientprotocol/claude-agent-acp/package.json", leak(b.clone())], ..M::default() })).unwrap().version.as_deref(), Some("9.9.9"));
    assert_eq!(find_claude_adapter(&machine(M { files: vec![leak(b.clone())], ..M::default() })).unwrap().path, b);
    assert_eq!(find_claude_adapter(&machine(M { cmds: vec![("claude-agent-acp", "/usr/local/bin/claude-agent-acp")], ..M::default() })), Some(Adapter { node: false, path: "/usr/local/bin/claude-agent-acp".into(), version: None }));
    assert_eq!(find_claude_adapter(&machine(M { cmds: vec![("npx", "/usr/bin/npx")], ..M::default() })), None);
    assert!(materialize(&local_claude_entry(), &machine(M::default())).get("command").is_null());
    // the adapter is there, Node is not: say so rather than "adapter not found"
    let p = plan("{}", &machine(M { cmds: vec![("agy", "/usr/bin/agy")], files: vec![ADAPTER], no_node: true, ..M::default() }));
    assert_eq!(ids(&p), ["agy"]);
    assert!(p.absent[0].hint.clone().unwrap().starts_with("Node.js not found"));
}

#[test]
fn local_codex_detected_with_its_env_and_search_order() {
    let p = plan("{}", &machine(M { cmds: vec![("agy", "/usr/bin/agy")], files: vec![CODEX], ..M::default() }));
    assert_eq!(ids(&p), ["agy", "codex"]);
    let c = &p.agents[1].def;
    assert_eq!(c.get("label").str_or_empty(), "Codex");
    assert_eq!(c.get("command").str_or_empty(), NODE);
    assert_eq!(c.get("args").to_json(), format!("[\"{}\"]", CODEX));
    assert_eq!(c.get("envUnset").to_json(), r#"["OPENAI_API_KEY","CODEX_API_KEY"]"#);
    assert_eq!(c.get("env").get("NO_BROWSER").str_or_empty(), "1");
    assert_eq!(c.get("turbo").as_bool(), Some(false));
    assert!(c.get("helper").is_null());
    assert_eq!(detected_entries(&p).last().unwrap(), &local_codex_entry());
    let mut e = local_codex_entry();
    e.set("env", obj! { "CODEX_PATH" => "/opt/codex" });
    assert_eq!(materialize(&e, &machine(M { files: vec![CODEX], ..M::default() })).get("env").get("CODEX_PATH").str_or_empty(), "/opt/codex");
    assert_eq!(find_codex_adapter(&machine(M { cmds: vec![("codex-acp", "/usr/local/bin/codex-acp")], ..M::default() })).unwrap().path, "/usr/local/bin/codex-acp");
    assert_eq!(find_codex_adapter(&machine(M { cmds: vec![("npx", "/usr/bin/npx"), ("codex", "/usr/bin/codex")], ..M::default() })), None);
    let missing = plan_agents(&obj! { "agents" => arr![local_codex_entry()] }, &machine(M::default())).unwrap();
    assert!(missing.agents[0].hint.clone().unwrap().contains("npm install --prefix \"/home/u/.leash/codex-acp\" @agentclientprotocol/codex-acp"));
}

#[test]
fn saved_remote_claude_passes_through_and_detected_entries() {
    let saved = claude_agent_config(None, Some("ubuntu".into()), Some("/config/workspace/Leash".into()), Some("/config".into()), true).unwrap();
    let p = plan_agents(&obj! { "agents" => arr![saved.clone()] }, &machine(M { cmds: vec![("zsh", "/bin/zsh")], ..M::default() })).unwrap();
    assert!(p.agents[0].ok);
    assert_eq!(p.agents[0].def, saved);
    let p = plan("{}", &machine(M { cmds: vec![("agy", "/usr/bin/agy")], files: vec![ADAPTER], ..M::default() }));
    assert_eq!(Value::Array(detected_entries(&p)).to_json(), Value::Array(vec![obj! { "id" => "agy", "label" => "Antigravity", "command" => "agy", "args" => arr!["acp"], "quota" => "statusline" }, local_claude_entry()]).to_json());
    assert!(detected_entries(&plan("{}", &machine(M::default()))).is_empty());
}

#[test]
fn quota_and_lock_support_say_why_not() {
    assert!(quota_support(&machine(M { cmds: vec![("script", "/usr/bin/script")], ..M::default() })).ok);
    assert!(quota_support(&machine(M::default())).reason.unwrap().contains("script"));
    assert!(quota_support(&machine(M { os: Some("win32"), ..M::default() })).ok);
    let all = vec![("lsof", "/usr/sbin/lsof"), ("ps", "/bin/ps"), ("sqlite3", "/usr/bin/sqlite3")];
    let data = "/home/u/.gemini/antigravity";
    let ls = |d: &Deps| lock_support(d, &agy_data_dir(d));
    assert!(ls(&machine(M { cmds: all.clone(), files: vec![data], ..M::default() })).ok);
    assert_eq!(ls(&machine(M { cmds: vec![("ps", "x")], files: vec![data], ..M::default() })).reason.unwrap(), "lsof, sqlite3 not found");
    assert!(ls(&machine(M { cmds: all, ..M::default() })).reason.unwrap().contains("does not exist"));
    let w = "C:\\Users\\me\\.gemini\\antigravity";
    let win = |files: Vec<&'static str>, node_sqlite: bool, cmds: Vec<(&'static str, &'static str)>| machine(M { os: Some("win32"), home: Some("C:\\Users\\me"), files, node_sqlite, cmds, ..M::default() });
    assert!(ls(&win(vec![], true, vec![])).reason.unwrap().contains("does not exist"));
    assert!(ls(&win(vec![w], false, vec![])).reason.unwrap().contains("node:sqlite"));
    assert!(ls(&win(vec![w], true, vec![])).ok);
    assert!(ls(&win(vec![w], false, vec![("sqlite3", "C:\\sqlite3.exe")])).ok);
}

#[test]
fn diagnose_and_format() {
    let d = machine(M { cmds: vec![("agy", "/usr/bin/agy")], ..M::default() });
    let probe: doctor::ProbeFn = Arc::new(|c: &str, _: &[String], _: &Deps| Some(if c == NODE { "v22.1.0".into() } else { format!("{} 1.2.3", c) }));
    let net = json::parse(r#"{"port":8787,"bind":"auto","hosts":["127.0.0.1","100.64.0.5"],"tailscale":["100.64.0.5"],"dns":"pc.tail.ts.net","lan":["192.168.1.5"],"portFree":true}"#).unwrap();
    let r = diagnose(&json::parse(r#"{"port":8787,"bind":"auto"}"#).unwrap(), &d, DiagnoseOpts { net: Some(net), bark: Some("off".into()), probe_version: Some(probe.clone()), ..Default::default() }).unwrap();
    assert!(r.get("ok").truthy());
    assert_eq!(r.get("agents").idx(0).get("version").str_or_empty(), "/usr/bin/agy 1.2.3");
    let text = format_diagnosis(&r);
    for s in ["[ok]      agy (Antigravity)  /usr/bin/agy  /usr/bin/agy 1.2.3", "Not detected (optional): claude", "100.64.0.5 (pc.tail.ts.net)", "leash-bridge pair", "  Node        v22.1.0 (ok)", "  Bark        off"] { assert!(text.contains(s), "{}\n{}", s, text); }

    // no agent at all, and a Claude adapter that needs a Node that is too old
    let old: doctor::ProbeFn = Arc::new(|_: &str, _: &[String], _: &Deps| Some("v18.2.0".into()));
    let bad = diagnose(&obj! {}, &machine(M::default()), DiagnoseOpts { probe_version: Some(old.clone()), ..Default::default() }).unwrap();
    assert!(!bad.get("ok").truthy());
    let t = format_diagnosis(&bad);
    assert!(t.contains("No agent can run on this machine. agy not found") && t.contains("Not ready yet"), "{}", t);
    let claude = diagnose(&obj! {}, &machine(M { files: vec![ADAPTER], ..M::default() }), DiagnoseOpts { probe_version: Some(old), ..Default::default() }).unwrap();
    assert!(!claude.get("ok").truthy());
    let t = format_diagnosis(&claude);
    assert!(t.contains("v18.2.0 (too old; needs 20 or newer)") && t.contains("Node 18.2.0 is too old") && t.contains("claude CLI not found"), "{}", t);

    let win = machine(M { os: Some("win32"), home: Some("C:\\Users\\me"), files: vec!["C:\\Users\\me\\.gemini\\antigravity"], node_sqlite: true,
        cmds: vec![("agy", "C:\\x\\agy.exe"), ("pwsh", "C:\\Program Files\\PowerShell\\7\\pwsh.exe")], ..M::default() });
    let net = json::parse(r#"{"port":1,"bind":"auto","hosts":[],"tailscale":[],"dns":null,"lan":[],"portFree":true}"#).unwrap();
    let w = format_diagnosis(&diagnose(&obj! { "port" => 1 }, &win, DiagnoseOpts { net: Some(net), probe_version: Some(probe), ..Default::default() }).unwrap());
    for s in ["Windows Firewall", "  Quota       on,", "  Busy lock   on (Antigravity desktop)", "  \"!\" shell   C:\\Program Files\\PowerShell\\7\\pwsh.exe", "not detected (the phone can only reach"] { assert!(w.contains(s), "{}\n{}", s, w); }
}
