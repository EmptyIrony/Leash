//! Outbound HTTPS. The bridge has no TLS of its own (std only): the sidecar, on the bridge's Bun, makes the request (sidecar.rs), and
//! a test hands in its own FetchFn.

use crate::json::{Map, Value};
use std::sync::Arc;

#[derive(Clone, Debug, Default)]
pub struct HttpRequest {
    pub url: String,
    pub method: String,
    pub headers: Vec<(String, String)>,
    pub body: Option<String>,
    pub timeout_ms: u64,
}

impl HttpRequest {
    pub fn post(url: &str, body: String) -> Self {
        HttpRequest { url: url.into(), method: "POST".into(), body: Some(body), timeout_ms: 20000, ..Default::default() }
    }
    pub fn get(url: &str) -> Self { HttpRequest { url: url.into(), method: "GET".into(), timeout_ms: 20000, ..Default::default() } }
    pub fn header(mut self, k: &str, v: impl Into<String>) -> Self { self.headers.push((k.into(), v.into())); self }
    pub fn timeout(mut self, ms: u64) -> Self { self.timeout_ms = ms; self }

    pub fn to_json(&self) -> Value {
        let mut h = Map::new();
        for (k, v) in &self.headers { h.insert(k.clone(), v.as_str()); }
        let mut o = obj! { "url" => self.url.as_str(), "method" => self.method.as_str(), "headers" => h, "timeoutMs" => self.timeout_ms };
        if let Some(b) = &self.body { o.set("body", b.as_str()); }
        o
    }
}

#[derive(Clone, Debug, Default)]
pub struct HttpResponse {
    pub status: u16,
    /// lower-case names
    pub headers: Map,
    pub body: String,
}

impl HttpResponse {
    pub fn ok(&self) -> bool { (200..300).contains(&self.status) }
    pub fn from_json(v: &Value) -> HttpResponse {
        let mut headers = Map::new();
        if let Some(h) = v.get("headers").as_object() { for (k, x) in h.iter() { headers.insert(k.to_lowercase(), x.to_js_string()); } }
        HttpResponse { status: v.get("status").as_u64().unwrap_or(0) as u16, headers, body: v.get("body").str_or_empty().to_string() }
    }
}

/// One request: the response whatever its status, or why none came (could not connect, timed out, aborted).
pub type FetchFn = Arc<dyn Fn(HttpRequest) -> Result<HttpResponse, String> + Send + Sync>;

/// For a bridge started without its sidecar: every request fails with that reason.
pub fn no_fetch(why: &'static str) -> FetchFn { Arc::new(move |_| Err(why.to_string())) }
