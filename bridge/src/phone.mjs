// Phone use: an MCP server named "phone" that Leash serves to the agent, backed by Swipt (https://swipt.io) on the
// iPhone that shows the conversation.
//
//   agent's harness ── mcp/message (ACP) ──▶ bridge ── phone_request (WebSocket) ──▶ Leash ── HTTP POST ──▶ Swipt
//
// The bridge speaks MCP on both sides. To the harness it is a server of MCP 2026-07-28 carried over the ACP
// connection ("type": "acp" in mcpServers; no handshake, every request stands alone). To Swipt it is a client of
// the session-ful Streamable HTTP transport (initialize, Mcp-Session-Id). Leash on the phone only posts the bodies
// the bridge hands it to the Swipt URL in its Settings and adds the token, which never leaves the phone.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { RpcError } from './acp.mjs';
import { OPERATE_TOOL, operate } from './operate.mjs';
import { JevError } from './jev.mjs';

export const PHONE_SERVER = 'phone';
/** What the harness speaks over mcp/message (the only revision of that binding). */
export const MCP_VERSION = '2026-07-28';
/** Offered to Swipt in initialize; it answers with the revision it speaks, and that one is used. */
const SWIPT_MCP_VERSION = '2025-06-18';
const META_SERVER_INFO = 'io.modelcontextprotocol/serverInfo';
/** A script with no time limit of its own. */
const CALL_TIMEOUT_MS = 15 * 60 * 1000;
/** On top of a script's own timeoutMs: the way to the phone and back. */
const CALL_SLACK_MS = 30 * 1000;
/** The live tool list is asked for while the harness connects (session/new waits on it). */
const LIST_TIMEOUT_MS = 4000;
const MAX_REMEMBERED = 500;

const INSTRUCTIONS = [
  'Controls the iPhone this conversation is shown on, through Swipt. js runs JavaScript on the phone; read js_api once before the first js call (it gives what operating the phone needs; more by module).',
  'The conversation is shown by the Leash app on that same phone. Leash goes to the background while you operate other apps, and the user may be watching the screen.',
  'Never operate Leash itself: do not tap its Allow or Deny buttons, its notifications or its Live Activity, and do not type into it. Approvals are the user\'s to give.',
  'When a call says the phone is unavailable, tell the user what it said instead of calling again and again.',
  'If there is an operate tool, prefer it for getting through an app (navigating, finding a page or a control): it takes many taps per call. Name the way when you know it. Do the rest with js.',
].join(' ');

/** Swipt's tools as of its 2026-11 builds, for when the phone cannot be asked (the harness lists tools as it connects). */
export const FALLBACK_TOOLS = [
  { name: 'js', title: 'Control the device',
    description: 'Run JavaScript on the device; import declarations and import() load the modules that js_api describes',
    inputSchema: { type: 'object', properties: { code: { type: 'string', description: 'JavaScript with top-level await' }, timeoutMs: { type: 'number', description: 'Time limit in milliseconds' } }, required: ['code'], additionalProperties: false },
    _meta: { 'anthropic/alwaysLoad': true } },
  { name: 'js_api', title: 'Device JavaScript API', description: 'TypeScript declarations of the js globals and modules',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false },
    annotations: { readOnlyHint: true, idempotentHint: true }, _meta: { 'anthropic/alwaysLoad': true } },
  { name: 'js_reset', title: 'Reset the JavaScript session', description: 'Reset the js session',
    inputSchema: { type: 'object', properties: {}, additionalProperties: false } },
];
const TOOL_KEYS = ['name', 'title', 'description', 'inputSchema', 'outputSchema', 'annotations', '_meta'];

/**
 * js_api: Swipt answers ~100 KB of declarations, over half of it standard Web types (AbortController, Event and the
 * like) the model knows already. What the agent gets first is what operating the phone needs: the globals, the core
 * types, accessibility, input, device and screen, with an index of the rest, which it asks for by name (modules).
 */
const API_FIRST = ['@swipt/api', '@swipt/api/ios/accessibility', '@swipt/api/ios/input', '@swipt/api/ios/device', '@swipt/api/ios/screen'];
const API_NOTES = [
  '// Notes (Leash):',
  '// - Coordinates (input.tap, frames, points) are in points: device.info().screen gives width x height in points and',
  '//   the scale. A screenshot shown to you may be scaled to another size: convert by its width, or better, tap the',
  '//   point or frame of an accessibility element.',
  '// - show(image) returns the image with the js result.',
  '// - Standard Web APIs (fetch, setTimeout, AbortController, TextEncoder, URL, structuredClone...) exist as usual;',
  '//   their declarations are the module "web".',
].join('\n');

/** The declarations split into the part before any module and one entry per module ("web": the Web types and globals). */
export function apiModules(full) {
  const starts = [...full.matchAll(/^declare (?:module "([^"]+)"|namespace (Web)\b)/gm)];
  const modules = new Map();
  starts.forEach((m, i) => modules.set(m[1] ?? 'web', full.slice(m.index, starts[i + 1]?.index ?? full.length).trimEnd()));
  return { preamble: full.slice(0, starts[0]?.index ?? full.length).trimEnd(), modules };
}

/** What js_api answers: by default the first part and an index; with modules, those (a name may leave out @swipt/api/). */
export function apiDigest(full, wanted) {
  const { preamble, modules } = apiModules(full);
  if (!modules.size) return full;   // not the layout this knows: all of it, as Swipt said it
  const find = name => [name, '@swipt/api/' + name, '@swipt/api/ios/' + name].find(n => modules.has(n));
  if (Array.isArray(wanted) && wanted.length) {
    if (wanted.includes('all')) return full;
    const found = [], missing = [];
    for (const w of wanted) { const n = find(String(w)); n ? found.push(modules.get(n)) : missing.push(String(w)); }
    if (missing.length) found.push('// Not a module: ' + missing.join(', ') + '. Modules: ' + [...modules.keys()].join(', '));
    return found.join('\n\n');
  }
  const first = API_FIRST.filter(n => modules.has(n));
  const rest = [...modules.keys()].filter(n => !first.includes(n)).map(n => '//   ' + n + ' (' + Math.round(modules.get(n).length / 1000) + ' KB)');
  return [preamble, ...first.map(n => modules.get(n)), API_NOTES,
    '// More modules, for js_api with modules: ["name", ...] (or ["all"]):\n' + rest.join('\n')].join('\n\n');
}

const API_INPUT = { type: 'object', additionalProperties: false, properties: { modules: { type: 'array', items: { type: 'string' },
  description: 'Modules to declare in full, e.g. ["image"], ["ios/app-intents"], ["web"] or ["all"]. Without it: the globals, accessibility, input, device and screen, and an index of the rest.' } } };
/** Swipt's js_api as the agent sees it: with modules. */
const ownApi = t => t.name !== 'js_api' ? t : { ...t, description: 'TypeScript declarations of the js globals and modules: what operating the phone needs first, the rest by module', inputSchema: API_INPUT };

/** Why the phone could not be used; text() is what the agent reads as the tool's result. */
export class PhoneError extends Error {
  constructor(kind, detail = '') { super(kind + (detail ? ': ' + detail : '')); this.kind = kind; this.detail = detail; }
  text() {
    const d = this.detail ? ' (' + this.detail + ')' : '';
    switch (this.kind) {
      case 'no-phone': return 'The phone is unavailable: Leash is not connected on an iPhone with Phone Use set up (Leash Settings: Phone Use, the Swipt MCP URL).';
      case 'gone': return 'The phone is unavailable: Leash lost its connection to the bridge during the call' + d + '. iOS may have suspended Leash in the background; the call may or may not have run.';
      case 'timeout': return 'The phone did not answer in time' + d + '. iOS may have suspended Leash in the background, or the script is still running in Swipt.';
      case 'unreachable': return 'Leash could not reach Swipt on the phone' + d + '. Swipt has to be running with its API on (Swipt: Developer, API, Local Network) and its loopback VPN connected, at the URL set in Leash Settings.';
      case 'auth': return 'Swipt refused the token set in Leash Settings (Phone Use)' + d + '.';
      case 'refused': return 'Swipt refused the request' + d + '. It answers only to a Host it knows: the Swipt URL in Leash Settings has to use 127.0.0.1 as its host.';
      case 'cancelled': return 'The call was cancelled before it reached the phone.';
      default: return 'Swipt did not give a usable answer' + d + '.';
    }
  }
}

// ---------------------------------------------------------------- the phone as an HTTP relay

/** The Leash that reaches Swipt: the newest connected client that said it can ({op: 'phone', available: true}). */
export function relayClient(clients) {
  let pick = null;
  for (const c of clients) if (c.phoneRelay) pick = c;
  return pick;
}

/**
 * Has the Leash app behind a client POST a body to its Swipt endpoint. Resolves {status, headers, body} whatever the
 * status; rejects with a PhoneError when no answer comes (no phone, socket closed, time ran out, the POST failed).
 */
export function relayPost(client, { body, headers = {} }, timeoutMs = 30000) {
  if (!client) return Promise.reject(new PhoneError('no-phone'));
  return new Promise((resolve, reject) => {
    const id = crypto.randomUUID();
    client.phonePosts ??= new Map();
    const timer = setTimeout(() => { client.phonePosts.delete(id); reject(new PhoneError('timeout', Math.round(timeoutMs / 1000) + ' s')); }, timeoutMs);
    client.phonePosts.set(id, { resolve, reject, timer });
    client.send({ op: 'phone_request', id, body, headers, timeoutMs });
  });
}

/** A phone_response frame: {id, status, headers, body} or {id, error}. */
export function relayAnswer(client, m) {
  const w = client.phonePosts?.get(m?.id);
  if (!w) return;
  client.phonePosts.delete(m.id);
  clearTimeout(w.timer);
  if (m.error != null) w.reject(new PhoneError('unreachable', String(m.error).slice(0, 300)));
  else w.resolve({ status: Number(m.status) || 0, headers: lowerKeys(m.headers), body: typeof m.body === 'string' ? m.body : '' });
}

/** The socket closed: what the phone still owed will not come. */
export function relayClosed(client) {
  client.phoneRelay = false;
  for (const w of client.phonePosts?.values() ?? []) { clearTimeout(w.timer); w.reject(new PhoneError('gone')); }
  client.phonePosts?.clear();
}

function lowerKeys(o) {
  const out = {};
  for (const [k, v] of Object.entries(o && typeof o === 'object' ? o : {})) out[k.toLowerCase()] = String(v);
  return out;
}

// ---------------------------------------------------------------- MCP client of Swipt

/**
 * The JSON-RPC answer to request id in an HTTP response body: plain JSON, or a text/event-stream whose events are
 * JSON-RPC messages (notifications such as progress come before the answer and are skipped).
 */
export function mcpAnswer(contentType, body, id) {
  const pick = msg => (msg && typeof msg === 'object' && msg.id === id && ('result' in msg || 'error' in msg)) ? msg : null;
  if (/^text\/event-stream/i.test(contentType ?? '')) {
    for (const event of body.split(/\r?\n\r?\n/)) {
      const data = event.split(/\r?\n/).filter(l => l.startsWith('data:')).map(l => l.slice(5).replace(/^ /, '')).join('\n');
      if (!data) continue;
      let msg; try { msg = JSON.parse(data); } catch { continue; }
      const hit = pick(msg);
      if (hit) return hit;
    }
    return null;
  }
  let msg; try { msg = JSON.parse(body); } catch { return null; }
  return Array.isArray(msg) ? msg.map(pick).find(Boolean) ?? null : pick(msg);
}

/** One MCP session with Swipt (it keeps a JavaScript session per MCP session). post(request, timeoutMs) sends one HTTP POST. */
export class SwiptClient {
  constructor({ post, version = '0' }) {
    this.post = post; this.version = version;
    this.sessionId = null; this.protocol = null; this.starting = null; this.nextId = 1;
  }

  #headers() {
    const h = { 'content-type': 'application/json', accept: 'application/json, text/event-stream' };
    if (this.sessionId) h['mcp-session-id'] = this.sessionId;
    if (this.protocol) h['mcp-protocol-version'] = this.protocol;
    return h;
  }

  async #exchange(method, params, timeoutMs, signal) {
    const id = this.nextId++;
    if (signal?.aborted) throw new PhoneError('cancelled');
    // Stopped while Swipt works on it: say so (MCP's notifications/cancelled). Swipt then ends the script and answers
    // the request, so the POST below still returns, with what it has to say about the cancelled call.
    const cancel = () => { this.post({ body: JSON.stringify({ jsonrpc: '2.0', method: 'notifications/cancelled', params: { requestId: id, reason: 'stopped' } }), headers: this.#headers() }, 15000).catch(() => {}); };
    signal?.addEventListener('abort', cancel, { once: true });
    let res;
    try { res = await this.post({ body: JSON.stringify({ jsonrpc: '2.0', id, method, ...(params === undefined ? {} : { params }) }), headers: this.#headers() }, timeoutMs); }
    finally { signal?.removeEventListener('abort', cancel); }
    if (res.status === 401) throw new PhoneError('auth', 'HTTP 401');
    if (res.status === 403) throw new PhoneError('refused', 'HTTP 403' + (res.body ? ': ' + res.body.trim().slice(0, 200) : ''));
    if (res.status === 404 && this.sessionId) return { expired: true };
    const msg = mcpAnswer(res.headers['content-type'], res.body, id);
    if (!msg) throw new PhoneError('protocol', 'HTTP ' + res.status + (res.body ? ': ' + res.body.trim().slice(0, 200) : ''));
    return { res, msg };
  }

  /** initialize + notifications/initialized, once; a failed start is tried again by the next request. */
  #start(timeoutMs) {
    if (this.protocol) return Promise.resolve();
    this.starting ??= (async () => {
      const { res, msg } = await this.#exchange('initialize', { protocolVersion: SWIPT_MCP_VERSION, capabilities: {}, clientInfo: { name: 'leash-bridge', title: 'Leash', version: this.version } }, timeoutMs);
      if (msg.error) throw new PhoneError('protocol', 'initialize: ' + (msg.error.message ?? 'error'));
      this.sessionId = res.headers['mcp-session-id'] ?? null;
      this.protocol = msg.result?.protocolVersion ?? SWIPT_MCP_VERSION;
      const done = await this.post({ body: JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }), headers: this.#headers() }, timeoutMs);
      if (done.status >= 400) { this.forget(); throw new PhoneError('protocol', 'initialized: HTTP ' + done.status); }
    })().finally(() => { this.starting = null; });
    return this.starting;
  }

  forget() { this.sessionId = null; this.protocol = null; }

  /**
   * Resolves the result of an MCP request; aborting `signal` cancels it in Swipt. Swipt ends a session that sat idle
   * for an hour (and all of them when it restarts): the request then goes out once more in a new session, whose
   * JavaScript session starts empty.
   */
  async request(method, params, { timeoutMs = 30000, signal = null } = {}) {
    for (let attempt = 0; ; attempt++) {
      await this.#start(Math.min(timeoutMs, 30000));
      const r = await this.#exchange(method, params, timeoutMs, signal);
      if (r.expired) {
        this.forget();
        if (attempt === 0) continue;
        throw new PhoneError('protocol', 'Swipt keeps ending the MCP session');
      }
      if (r.msg.error) throw new PhoneError('protocol', r.msg.error.message ?? 'error ' + r.msg.error.code);
      return r.msg.result;
    }
  }
}

// ---------------------------------------------------------------- MCP server for the agent

const text = (t, isError = false) => ({ resultType: 'complete', content: [{ type: 'text', text: t }], isError });

/** One per hub: which conversations have the phone, and the answers to their mcp/message requests. */
export class PhoneUse {
  /** clients: the hub's connected clients (a live Set); stateFile: where the conversations with phone use are kept. */
  constructor({ clients, stateFile = null, version = '0', log = () => {}, jev = null, fetchImpl = undefined }) {
    Object.assign(this, { clients, stateFile, version, log, jev, fetchImpl });
    this.servers = new Map();     // serverId -> {sessionId, swipt}
    this.bySession = new Map();   // sessionId -> serverId, oldest first (persisted)
    this.tools = null;            // Swipt's own list, once a phone gave it
    if (stateFile) {
      try { for (const [sid, id] of Object.entries(JSON.parse(fs.readFileSync(stateFile, 'utf8')).sessions ?? {})) this.bySession.set(sid, String(id)); } catch {}
    }
  }

  #server(serverId, sessionId = null) {
    let e = this.servers.get(serverId);
    if (!e) {
      e = { sessionId, operate: {}, swipt: new SwiptClient({ version: this.version, post: (req, timeoutMs) => relayPost(relayClient(this.clients), req, timeoutMs) }) };
      this.servers.set(serverId, e);
    }
    return e;
  }

  #save() {
    if (!this.stateFile) return;
    while (this.bySession.size > MAX_REMEMBERED) this.bySession.delete(this.bySession.keys().next().value);
    try {
      fs.mkdirSync(path.dirname(this.stateFile), { recursive: true, mode: 0o700 });
      fs.writeFileSync(this.stateFile, JSON.stringify({ sessions: Object.fromEntries(this.bySession) }, null, 2) + '\n', { mode: 0o600 });
    } catch (e) { this.log('phone use: could not save ' + this.stateFile + ': ' + e.message); }
  }

  /** The mcpServers entry for a conversation about to be created; bind() once its id is known, drop() if it failed. */
  declare() {
    const serverId = 'leash-phone-' + crypto.randomUUID();
    this.#server(serverId);
    return { type: 'acp', name: PHONE_SERVER, serverId };
  }

  bind(serverId, sessionId) {
    const e = this.servers.get(serverId);
    if (!e) return;
    e.sessionId = sessionId;
    this.bySession.delete(sessionId);
    this.bySession.set(sessionId, serverId);
    this.#save();
  }

  drop(serverId) { this.servers.delete(serverId); }

  has(sessionId) { return this.bySession.has(sessionId); }

  /** mcpServers for loading or resuming a conversation: the same server as when it was created, so its tools stay. */
  declarations(sessionId) {
    const serverId = this.bySession.get(sessionId);
    if (!serverId) return [];
    this.#server(serverId, sessionId);
    return [{ type: 'acp', name: PHONE_SERVER, serverId }];
  }

  /**
   * An mcp/message request of the agent. Resolves its outcome ({result} or {error}: an inner MCP answer); rejects
   * with an RpcError of the binding when the server is not one of ours. A phone that cannot be used is a tool result
   * the model reads (isError), never a failure of the server: the harness would drop its tools for the conversation.
   * Aborting `signal` (the agent cancelled the request: Stop) ends a script that is running on the phone.
   */
  async handle({ serverId, method, params } = {}, { signal = null } = {}) {
    const e = this.servers.get(serverId);
    if (!e) throw new RpcError(-33001, 'no MCP server ' + serverId + ' on this connection');
    switch (method) {
      case 'server/discover':
        return { result: { resultType: 'complete', supportedVersions: [MCP_VERSION], capabilities: { tools: {} }, ttlMs: 0, cacheScope: 'private', instructions: INSTRUCTIONS,
          _meta: { [META_SERVER_INFO]: { name: 'leash-phone', title: 'Leash Phone Use', version: this.version } } } };
      case 'tools/list':
        return { result: { resultType: 'complete', tools: await this.#list(e) } };
      case 'tools/call':
        return this.#call(e, params ?? {}, signal);
      default:
        return { error: { code: -32601, message: 'Method not found: ' + method } };
    }
  }

  /** Swipt's own list when a phone answers quickly, else the last one it gave, else the built-in copy. */
  async #list(e) {
    if (relayClient(this.clients)) {
      try {
        const r = await e.swipt.request('tools/list', {}, { timeoutMs: LIST_TIMEOUT_MS });
        const tools = (r?.tools ?? []).filter(t => t && typeof t.name === 'string')
          .map(t => Object.fromEntries(TOOL_KEYS.filter(k => t[k] !== undefined).map(k => [k, t[k]])));
        if (tools.length) this.tools = tools;
      } catch (err) { this.log('phone use: tools/list from the phone failed (' + err.message + '); using ' + (this.tools ? 'the last list' : 'the built-in list')); }
    }
    // operate is the bridge's own (operate.mjs): only with a TypeSafe key in the bridge config
    return [...(this.tools ?? FALLBACK_TOOLS).map(ownApi), ...(this.jev ? [OPERATE_TOOL] : [])];
  }

  async #call(e, params, signal) {
    const name = params.name;
    const args = params.arguments && typeof params.arguments === 'object' ? params.arguments : {};
    if (name === 'operate' && this.jev) return this.#operate(e, args, signal);
    if (!(this.tools ?? FALLBACK_TOOLS).some(t => t.name === name)) return { error: { code: -32602, message: 'Unknown tool: ' + name } };
    const own = Number(args.timeoutMs);
    const timeoutMs = own > 0 ? own + CALL_SLACK_MS : CALL_TIMEOUT_MS;
    try {
      // js_api takes no arguments in Swipt: modules is ours
      const r = await e.swipt.request('tools/call', { name, arguments: name === 'js_api' ? {} : args }, { timeoutMs, signal });
      if (!Array.isArray(r?.content)) return { result: text('Swipt did not answer with a tool result (' + JSON.stringify(r ?? null).slice(0, 200) + ').', true) };
      if (name === 'js_api' && !r.isError && r.content.length === 1 && r.content[0].type === 'text') return { result: text(apiDigest(r.content[0].text, args.modules)) };
      return { result: { resultType: 'complete', content: r.content, ...(r.structuredContent !== undefined ? { structuredContent: r.structuredContent } : {}), isError: r.isError === true } };
    } catch (err) {
      this.log('phone use: ' + name + ' failed: ' + err.message);
      return { result: text(err instanceof PhoneError ? err.text() : 'The phone could not be used: ' + err.message, true) };
    }
  }

  /** operate: the loop runs here, each step one js call on the phone and one Jev request. */
  async #operate(e, args, signal) {
    const js = async (code, timeoutMs) => {
      const r = await e.swipt.request('tools/call', { name: 'js', arguments: { code, timeoutMs } }, { timeoutMs: timeoutMs + CALL_SLACK_MS, signal });
      const t = (r?.content ?? []).map(b => b.text ?? '').join('');
      if (r?.isError) throw new PhoneError('protocol', 'the step script failed on the phone: ' + t.slice(0, 300));
      return t;
    };
    const started = Date.now();
    try {
      const r = await operate(args, { js, jev: this.jev, memory: e.operate, signal, fetchImpl: this.fetchImpl, log: s => this.log('phone use: ' + s.slice(0, 300)) });
      this.log('phone use: operate ' + r.status + ' after ' + r.steps.length + ' steps, ' + (Date.now() - started) + ' ms (' + r.why + ')');
      return { result: text(JSON.stringify({ ...r, ms: Date.now() - started }, null, 1)) };
    } catch (err) {
      this.log('phone use: operate failed: ' + err.message);
      if (err instanceof PhoneError) return { result: text(err.text(), true) };
      if (err instanceof JevError) return { result: text(err.message + '. operate did not act on it; carry on with js.', true) };
      return { result: text('operate failed: ' + err.message, true) };
    }
  }
}

