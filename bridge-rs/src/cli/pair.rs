//! Pairing: what the phone needs (host, port, token) as a leash://pair link, and its QR code.

use super::{out, Deps};
use crate::agents::plan_agents;
use crate::config::{lan_ips, tailscale_dns_name, tailscale_ips};
use crate::json::Value;

/// application/x-www-form-urlencoded, as URLSearchParams writes it.
fn form_encode(s: &str) -> String {
    s.bytes().map(|b| match b {
        b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'*' | b'-' | b'.' | b'_' => (b as char).to_string(),
        b' ' => "+".into(),
        _ => format!("%{:02X}", b),
    }).collect()
}

pub struct Pairing { pub host: String, pub dns: Option<String>, pub ips: Vec<String>, pub lan: Vec<String>, pub url: String }

pub fn pair_url(host: &str, port: &str, token: &str, name: &str) -> String {
    format!("leash://pair?host={}&port={}&token={}&name={}", form_encode(host), form_encode(port), form_encode(token), form_encode(name))
}

pub fn pairing_info(cfg: &Value) -> Pairing {
    let ips = tailscale_ips();
    let dns = if ips.is_empty() { None } else { tailscale_dns_name() };
    let lan = lan_ips();
    // pair over Tailscale when it is up, otherwise over the LAN
    let host = cfg.get("publicHost").as_str().filter(|s| !s.is_empty()).map(String::from)
        .or_else(|| dns.clone()).or_else(|| ips.first().cloned()).or_else(|| lan.first().cloned()).unwrap_or_else(|| "127.0.0.1".into());
    let host_name = crate::platform::hostname();
    let name = host_name.strip_suffix(".local").unwrap_or(&host_name);
    let url = pair_url(&host, &cfg.get("port").to_js_string(), &cfg.get("token").to_js_string(), name);
    Pairing { host, dns, ips, lan, url }
}

/// The QR code, drawn by qrcode-terminal next to the Node bridge when Node and that package are there.
fn qr(url: &str, d: &Deps) -> Option<String> {
    let node = d.node.as_ref()?;
    let pkg = crate::platform::join(d.platform(), &[&d.bridge_dir, "node_modules", "qrcode-terminal"]);
    if !(d.exists)(&pkg) { return None; }
    let script = format!("require({}).generate({}, {{ small: true }}, q => process.stdout.write(q))", Value::from(pkg.as_str()).to_json(), Value::from(url).to_json());
    let o = std::process::Command::new(node).args(["-e", &script]).stdin(std::process::Stdio::null()).output().ok()?;
    o.status.success().then(|| String::from_utf8_lossy(&o.stdout).into_owned())
}

pub fn print_pairing(cfg: &Value, d: &Deps) {
    let p = pairing_info(cfg);
    out("\nLeash pairing");
    out(format!("  host : {} {}", p.host, if p.ips.is_empty() { format!("(no tailscale; LAN {})", if p.lan.is_empty() { "none".into() } else { p.lan.join(", ") }) } else { format!("(tailscale {})", p.ips.join(", ")) }));
    out(format!("  port : {}", cfg.get("port").to_js_string()));
    out(format!("  token: {}", cfg.get("token").to_js_string()));
    out(format!("  url  : {}", p.url));
    if let Ok(plan) = plan_agents(cfg, d) {
        out(format!("  agents: {}", plan.agents.iter().map(|a| format!("{}{}", a.id, if a.ok { "" } else { " (unavailable)" })).collect::<Vec<_>>().join(", ")));
        for a in plan.agents.iter().filter(|a| !a.ok) { out(format!("    {}: {}", a.id, a.hint.clone().unwrap_or_default())); }
        if !plan.agents.iter().any(|a| a.ok) { out("  No agent is installed yet: run  leash-bridge doctor"); }
    }
    let _ = &p.dns;
    match qr(&p.url, d) {
        Some(q) => out(format!("\n{}", q)),
        None => out("(no QR code here: open the url above on the phone, or npm install in the bridge folder for one)"),
    }
    out("Scan this in the app: Settings > Pair with QR.\n");
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_pair_link_is_encoded_as_url_search_params_does() {
        assert_eq!(super::pair_url("pc.tail.ts.net", "8787", "a+b/c=_-", "Jerry's Mac"), "leash://pair?host=pc.tail.ts.net&port=8787&token=a%2Bb%2Fc%3D_-&name=Jerry%27s+Mac");
    }
}
