//! js_api: Swipt answers ~100 KB of declarations, over half of it standard Web types (AbortController, Event and the
//! like) the model knows already. What the agent gets first is what operating the phone needs: the globals, the core
//! types, accessibility, input, device and screen, with an index of the rest, which it asks for by name (modules).

use crate::json::Value;
use std::sync::LazyLock;

const API_FIRST: [&str; 5] = ["@swipt/api", "@swipt/api/ios/accessibility", "@swipt/api/ios/input", "@swipt/api/ios/device", "@swipt/api/ios/screen"];
const API_NOTES: &str = "// Notes (Leash):
// - Coordinates (input.tap, frames, points) are in points: device.info().screen gives width x height in points and
//   the scale. A screenshot shown to you may be scaled to another size: convert by its width, or better, tap the
//   point or frame of an accessibility element.
// - show(image) returns the image with the js result.
// - Standard Web APIs (fetch, setTimeout, AbortController, TextEncoder, URL, structuredClone...) exist as usual;
//   their declarations are the module \"web\".";

/// js_api as the agent sees it takes `modules`.
pub static API_INPUT: LazyLock<Value> = LazyLock::new(|| obj! { "type" => "object", "additionalProperties" => false, "properties" => obj! {
    "modules" => obj! { "type" => "array", "items" => obj! { "type" => "string" },
        "description" => "Modules to declare in full, e.g. [\"image\"], [\"ios/app-intents\"], [\"web\"] or [\"all\"]. Without it: the globals, accessibility, input, device and screen, and an index of the rest." },
} });

/// Swipt's js_api as the agent sees it: with modules.
pub fn own_api(t: &Value) -> Value {
    if t.get("name").as_str() != Some("js_api") { return t.clone(); }
    let mut t = t.clone();
    t.set("description", "TypeScript declarations of the js globals and modules: what operating the phone needs first, the rest by module");
    t.set("inputSchema", API_INPUT.clone());
    t
}

/// Where each top-level `declare module "x"` / `declare namespace Web` starts, with its name ("web" for Web).
fn starts(full: &str) -> Vec<(usize, String)> {
    let mut out = Vec::new();
    let mut at = 0;
    loop {
        let line = &full[at..];
        if let Some(rest) = line.strip_prefix("declare module \"") {
            if let Some(q) = rest.find('"').filter(|&q| q > 0 && !rest[..q].contains('\n')) { out.push((at, rest[..q].to_string())); }
        } else if let Some(rest) = line.strip_prefix("declare namespace Web") {
            if !rest.chars().next().is_some_and(|c| c.is_alphanumeric() || c == '_' || c == '$') { out.push((at, "web".into())); }
        }
        match full[at..].find('\n') { Some(n) => at += n + 1, None => break }
    }
    out
}

/// The declarations split into the part before any module and one entry per module, in order.
pub fn api_modules(full: &str) -> (String, Vec<(String, String)>) {
    let s = starts(full);
    let mut modules: Vec<(String, String)> = Vec::new();
    for (i, (at, name)) in s.iter().enumerate() {
        let end = s.get(i + 1).map(|x| x.0).unwrap_or(full.len());
        let text = full[*at..end].trim_end().to_string();
        match modules.iter_mut().find(|(n, _)| n == name) { Some(m) => m.1 = text, None => modules.push((name.clone(), text)) }
    }
    (full[..s.first().map(|x| x.0).unwrap_or(full.len())].trim_end().to_string(), modules)
}

/// What js_api answers: by default the first part and an index; with modules, those (a name may leave out @swipt/api/).
pub fn api_digest(full: &str, wanted: &Value) -> String {
    let (preamble, modules) = api_modules(full);
    if modules.is_empty() { return full.to_string(); }   // not the layout this knows: all of it, as Swipt said it
    let get = |n: &str| modules.iter().find(|(k, _)| k == n).map(|(_, v)| v.as_str());
    let find = |name: &str| [name.to_string(), format!("@swipt/api/{}", name), format!("@swipt/api/ios/{}", name)].into_iter().find(|n| get(n).is_some());
    if let Some(w) = wanted.as_array().filter(|w| !w.is_empty()) {
        let names: Vec<String> = w.iter().map(Value::to_js_string).collect();
        if names.iter().any(|n| n == "all") { return full.to_string(); }
        let (mut found, mut missing) = (Vec::new(), Vec::new());
        for n in &names { match find(n) { Some(k) => found.push(get(&k).unwrap().to_string()), None => missing.push(n.clone()) } }
        if !missing.is_empty() {
            found.push(format!("// Not a module: {}. Modules: {}", missing.join(", "), modules.iter().map(|(k, _)| k.as_str()).collect::<Vec<_>>().join(", ")));
        }
        return found.join("\n\n");
    }
    let first: Vec<&str> = API_FIRST.iter().copied().filter(|n| get(n).is_some()).collect();
    let rest: Vec<String> = modules.iter().filter(|(k, _)| !first.contains(&k.as_str()))
        .map(|(k, v)| format!("//   {} ({} KB)", k, (v.encode_utf16().count() as f64 / 1000.0).round())).collect();
    let mut parts = vec![preamble];
    parts.extend(first.iter().map(|n| get(n).unwrap().to_string()));
    parts.push(API_NOTES.to_string());
    parts.push(format!("// More modules, for js_api with modules: [\"name\", ...] (or [\"all\"]):\n{}", rest.join("\n")));
    parts.join("\n\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn js_api_answers_what_operating_the_phone_needs_first_the_rest_by_module() {
        let full = [
            "declare const input: typeof import(\"@swipt/api/ios/input\");\ndeclare function show(i: unknown): void;\n",
            "declare module \"@swipt/api\" {\n  export type Point = [x: number, y: number];\n}\n",
            "declare module \"@swipt/api/image\" {\n  export interface RasterImage {}\n}\n",
            "declare module \"@swipt/api/ios/accessibility\" {\n  export function find(): void;\n}\n",
            "declare module \"@swipt/api/ios/input\" {\n  export function tap(): void;\n}\n",
            "declare module \"@swipt/api/ios/app-intents\" {\n  export function run(): void;\n}\n",
            "declare namespace Web {\n  interface AbortController {}\n}\ndeclare function setTimeout(h: () => void): number;\n",
        ].join("\n");
        let first = api_digest(&full, &Value::Null);
        for s in ["declare function show", "type Point", "function find", "function tap", "in points"] { assert!(first.contains(s), "{}", s); }
        for s in ["interface AbortController", "function run", "interface RasterImage"] { assert!(!first.contains(s), "{}", s); }
        assert!(first.contains("@swipt/api/image (0 KB)") && first.contains("\n//   web "));
        let some = api_digest(&full, &obj! { "x" => vec!["image", "ios/app-intents", "web", "nope"] }.get("x").clone());
        for s in ["interface RasterImage", "function run", "interface AbortController", "declare function setTimeout", "Not a module: nope"] { assert!(some.contains(s), "{}", s); }
        assert!(!some.contains("function tap"));
        assert_eq!(api_digest(&full, &obj! { "x" => vec!["all"] }.get("x").clone()), full);
        assert_eq!(api_digest("declare const x: number;", &Value::Null), "declare const x: number;");
    }
}
