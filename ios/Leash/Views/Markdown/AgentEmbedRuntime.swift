import Foundation

enum EmbedHost {
    /// agy's semantic tokens (generative_ui SKILL.md), filled from our Orbit palette.
    static let themes: [String: [String: String]] = [
        "dark": [
            "background": "#12141C", "content": "#07080D", "card": "#181B26", "sidebar": "#0C0D14",
            "card-border": "rgba(255,255,255,0.10)", "border": "rgba(255,255,255,0.14)",
            "foreground": "#F2F3F8", "muted-foreground": "#9AA0B4", "placeholder": "#646A7E", "code-foreground": "#B9BDFF",
            "primary": "#8088FF", "primary-foreground": "#0A0B12", "secondary": "#232634", "secondary-foreground": "#F2F3F8",
            "accent": "#4FD8EE", "link": "#8088FF", "success": "#3DDC84", "warning": "#FFB340", "error": "#FF6B6B",
            "chart-1": "#8088FF", "chart-2": "#4FD8EE", "chart-3": "#3DDC84", "chart-4": "#FFB340", "chart-5": "#FF5CA8", "chart-6": "#B98CFF",
        ],
        "light": [
            "background": "#FFFFFF", "content": "#F4F5FA", "card": "#FFFFFF", "sidebar": "#ECEEF5",
            "card-border": "rgba(11,16,32,0.10)", "border": "rgba(11,16,32,0.14)",
            "foreground": "#0B0D14", "muted-foreground": "#5A6072", "placeholder": "#8F95A6", "code-foreground": "#3D41A8",
            "primary": "#4B50E6", "primary-foreground": "#FFFFFF", "secondary": "#ECEEF5", "secondary-foreground": "#0B0D14",
            "accent": "#0A9CB8", "link": "#4B50E6", "success": "#1E9E5A", "warning": "#C96A00", "error": "#D43A3A",
            "chart-1": "#4B50E6", "chart-2": "#0A9CB8", "chart-3": "#1E9E5A", "chart-4": "#C96A00", "chart-5": "#C0267E", "chart-6": "#7B4FD6",
        ],
    ]

    /// CSP + viewport + the host script go into the HTML text itself, right after <head> (or the doctype, where the
    /// parser opens an implicit head): a CSP <meta> outside <head> is ignored, and running the host script after <html>
    /// is parsed keeps the page's own <html class> and still beats every page script (theme class is set before they run).
    static let headTags = """
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' https://www.gstatic.com/antigravity/; \
style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src 'none'; form-action 'none'; base-uri 'none'">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, viewport-fit=cover">
"""

    static func prepare(_ html: String, dark: Bool) -> String {
        let inject = headTags + "\n<script>" + bootstrap(dark: dark) + "</script>\n"
        for pattern in [#"<head\b[^>]*>"#, #"<!doctype[^>]*>"#] {
            if let r = html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return html.replacingCharacters(in: r, with: String(html[r]) + "\n" + inject)
            }
        }
        return inject + html
    }

    static func bootstrap(dark: Bool) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: themes, options: [.sortedKeys])) ?? Data("{}".utf8)
        return script
            .replacingOccurrences(of: "__AG_THEMES__", with: String(decoding: data, as: UTF8.self))
            .replacingOccurrences(of: "__AG_MODE__", with: dark ? "\"dark\"" : "\"light\"")
    }

    // tools/embed-preview.mjs extracts headTags/themes/script from this file to test the wrapper in Chromium.
    static let script = #"""
(function () {
  var THEMES = __AG_THEMES__;
  var d = document.documentElement;
  function el(tag, attrs) { var e = document.createElement(tag); for (var k in attrs) e.setAttribute(k, attrs[k]); return e; }
  function put(e) { var h = document.head; if (h) h.insertBefore(e, h.firstChild); else d.insertBefore(e, d.firstChild); }
  var base = el('style', { id: 'ag-host-base' });
  base.textContent = 'html{-webkit-text-size-adjust:100%;background:transparent}' +
    'body{margin:0;padding:0;background:transparent;color:var(--foreground);font-size:14px;line-height:1.45;' +
    'font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text","PingFang SC",system-ui,sans-serif;-webkit-tap-highlight-color:transparent}';
  var theme = el('style', { id: 'ag-host-theme' });
  function apply(mode) {
    var v = THEMES[mode] || {}, css = ':root{color-scheme:' + mode + ';';
    for (var k in v) css += '--' + k + ':' + v[k] + ';';
    theme.textContent = css + '}';
    d.classList.remove(mode === 'dark' ? 'light' : 'dark');
    d.classList.add(mode);
  }
  apply(__AG_MODE__);
  put(base); put(theme);
  window.__agApplyTheme = function (mode) { apply(mode); window.dispatchEvent(new Event('themechange')); };

  // Height comes from the content (body), never the viewport, so the native frame can follow it.
  var last = -1, queued = false;
  function measure() {
    queued = false;
    var b = document.body; if (!b) return;
    var cs = getComputedStyle(b);
    var h = Math.ceil(Math.max(b.scrollHeight, b.getBoundingClientRect().height) + (parseFloat(cs.marginTop) || 0) + (parseFloat(cs.marginBottom) || 0));
    if (Math.abs(h - last) < 1) return;
    last = h;
    try { window.webkit.messageHandlers.agHost.postMessage({ height: h }); } catch (e) {}
  }
  // rAF batches layout bursts; the timeout covers hosts that throttle rAF (hidden/offscreen web views).
  function report() { if (!queued) { queued = true; requestAnimationFrame(measure); setTimeout(function () { if (queued) measure(); }, 120); } }
  function start() {
    if (document.head && base.parentNode !== document.head) { put(base); put(theme); }
    if (window.ResizeObserver && document.body) new ResizeObserver(report).observe(document.body);
    report();
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start); else start();
  window.addEventListener('load', report);
  window.__agReport = report;
})();
"""#
}
