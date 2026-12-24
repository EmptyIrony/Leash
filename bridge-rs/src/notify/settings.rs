//! The config's `bark` block, Bark's encrypted push format, and the device key from a key or the Bark app's URL.

use crate::json::Value;

/// The words of a push.
pub struct Text {
    pub permission: fn(&str) -> String,
    pub question: fn(&str) -> String,
    pub done: fn(&str) -> String,
    pub error: fn(&str) -> String,
    pub stopped: fn(&str) -> String,
    /// a project's task waits for more than an answer to a request / its agent is not running / no task is at work any more
    pub decide: fn(&str) -> String,
    pub down: fn(&str) -> String,
    pub through: fn(&str) -> String,
    pub ready: fn(u64, u64) -> String,
    pub open: &'static str,
    pub took: fn(&str) -> String,
    pub min: fn(u64) -> String,
    pub sec: fn(u64) -> String,
    pub test: &'static str,
    pub test_body: &'static str,
}

pub static ZH: Text = Text {
    permission: |l| format!("{} 需要批准", l), question: |l| format!("{} 有问题要问你", l), done: |l| format!("{} 完成了", l),
    error: |l| format!("{} 出错了", l), stopped: |l| format!("{} 停下了", l),
    decide: |l| format!("{} 等你决定", l), down: |l| format!("{} 没在运行", l), through: |p| format!("{} 这一轮任务都跑完了", p), ready: |n, all| format!("{} / {} 个任务可以看了", n, all), open: "点开 Leash 查看",
    took: |d| format!("用时 {}", d), min: |m| format!("{} 分", m), sec: |s| format!("{} 秒", s), test: "Leash 测试通知", test_body: "Bark 已连上 bridge",
};
pub static EN: Text = Text {
    permission: |l| format!("{} needs approval", l), question: |l| format!("{} has a question", l), done: |l| format!("{} finished", l),
    error: |l| format!("{} hit an error", l), stopped: |l| format!("{} stopped", l),
    decide: |l| format!("{} needs your decision", l), down: |l| format!("{} is not running", l), through: |p| format!("{}: this round of tasks is through", p), ready: |n, all| format!("{} of {} tasks ready", n, all), open: "Open Leash to respond",
    took: |d| format!("Took {}", d), min: |m| format!("{} min", m), sec: |s| format!("{} s", s), test: "Leash test", test_body: "Bark is connected to the bridge",
};

pub struct BarkSettings {
    pub key: String,
    pub server: String,
    /// default "away": only while no Leash client is on screen
    pub always: bool,
    /// end-to-end: Bark's server and APNs only see ciphertext
    pub encrypt: Option<String>,
    /// include session / tool titles: on by default only when encrypted (otherwise they pass through the Bark server)
    pub detail: bool,
    pub attention: bool,
    pub turn_end: bool,
    pub sound: Option<String>,
    /// tap target: a fixed `url` from the config wins; otherwise the conversation when titles are allowed, else the app
    pub url: Option<String>,
    pub text: &'static Text,
}

pub fn valid_cipher_key(k: &Value) -> bool {
    k.as_str().is_some_and(|k| [16, 24, 32].contains(&k.chars().count()) && k.bytes().all(|b| (0x21..=0x7e).contains(&b)))
}

/// Normalised settings, or None when notifications are off. Err only for a bad `encrypt` key: fail closed rather
/// than fall back to plaintext.
pub fn bark_settings(raw: &Value) -> Result<Option<BarkSettings>, String> {
    let Some(key) = raw.get("key").as_str().filter(|k| raw.is_object() && !k.trim().is_empty()) else { return Ok(None) };
    let e = raw.get("encrypt");
    let encrypt = if e.is_null() || e.as_bool() == Some(false) { None } else {
        let k = if e.is_string() { e } else { e.get("key") };
        if !valid_cipher_key(k) { return Err("bark.encrypt must be a 16, 24 or 32 character ASCII key (AES-128/192/256)".into()); }
        Some(k.to_js_string())
    };
    let server = raw.get("server").as_str().map(str::trim).filter(|s| !s.is_empty()).unwrap_or("https://api.day.app").trim_end_matches('/').to_string();
    Ok(Some(BarkSettings {
        key: key.trim().to_string(),
        server,
        always: raw.get("when").as_str() == Some("always"),
        detail: raw.get("detail").as_bool().unwrap_or(encrypt.is_some()),
        encrypt,
        attention: raw.get("attention").as_bool() != Some(false),
        turn_end: raw.get("turnEnd").as_bool() != Some(false),
        sound: raw.get("sound").as_str().filter(|s| !s.is_empty()).map(String::from),
        url: raw.get("url").as_str().map(String::from),
        text: if raw.get("lang").as_str() == Some("en") { &EN } else { &ZH },
    }))
}

/// A random key for the Bark app's 推送加密 / Push Encryption setting (AES256, CBC, pkcs7).
pub fn new_cipher_key() -> String { crate::crypto::random_b64url(24) }

/// Bark's encrypted push format: the JSON payload, AES-CBC with PKCS#7 padding, key and IV as their ASCII bytes,
/// base64. The bits follow the key length.
pub fn bark_encrypt(json: &str, key: &str, iv: &str) -> Result<String, String> {
    Ok(crate::crypto::base64(&crate::crypto::aes_cbc_encrypt(key.as_bytes(), iv.as_bytes(), json.as_bytes())?))
}

/// A bare device key or the URL the Bark app shows (https://api.day.app/<key>/…): (key, server).
pub fn parse_bark_arg(arg: &str, server: Option<&str>) -> Result<(String, Option<String>), String> {
    let a = arg.trim();
    let lower = a.to_ascii_lowercase();
    if lower.starts_with("http://") || lower.starts_with("https://") {
        let (scheme, rest) = a.split_once("://").unwrap();
        let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
        let origin = format!("{}://{}", scheme.to_ascii_lowercase(), rest[..end].to_ascii_lowercase());
        let path = rest[end..].split(['?', '#']).next().unwrap_or("");
        let Some(key) = path.split('/').find(|p| !p.is_empty()) else { return Err("no device key in that URL".into()) };
        let key = crate::platform::decode_uri_component(key).ok_or("URI malformed")?;
        return Ok((key, Some(server.map(String::from).unwrap_or(origin))));
    }
    if a.is_empty() { return Err("missing device key".into()); }
    Ok((a.to_string(), server.map(String::from)))
}
