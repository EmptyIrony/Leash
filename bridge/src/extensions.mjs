// Extensions: MCP servers of the user's own that the bridge serves to the conversations it creates, each with an
// optional skill text for the agent. Their code lives outside this repository, in ~/.leash/extensions/<name>/index.mjs,
// and an extension is on when config.json names it:  "extensions": { "<name>": { ...its options } }
//
//   agent on this computer (agy, Codex) ── stdio ─▶ mcp-relay.mjs ── HTTP on 127.0.0.1, a key per conversation ─▶ bridge ─▶ extension
//   agent on another computer (Claude Code over SSH) ── mcp/message (MCP over ACP) ─────────────────────▶ bridge ─▶ extension
//
// Either way the extension's code and secrets stay in the bridge process: the agent sees tools, never a token.
// Whether a conversation gets an extension is decided when it is created (the extension's attach()), and kept for its
// reloads; conversations created elsewhere (a terminal, the desktop app) never get one.
//
// An extension module's default export (or "create"), called once when the bridge starts:
//
//   export default async function create(options, { name, log, version, dir }) {
//     return {
//       title: 'Shown name',                                // optional
//       attach({ agentId, agentLabel, cwd, thread }) { ... }, // a binding (plain JSON, kept with the conversation) or null: not this one;
//                                                           // thread: the conversation is created for a thread of the Team board
//       instructions(binding) { return 'skill text'; },     // optional; goes into the agent's system prompt where it takes one
//       tools(binding) { return [ /* MCP tool definitions */ ]; },
//       async call(tool, args, { binding, agentId, sessionId, cwd, signal }) { return 'text' | { content, isError } },
//       close() {},                                         // optional, when the bridge stops
//     };
//   }
//
// Only a tool that tools(binding) lists can be called, so an extension can give each binding its own set of tools.
// The bridge has one of its own, "team" (team.mjs): the tools that let an agent pass a thread on. That name is taken.
import fs from 'node:fs';
import path from 'node:path';
import http from 'node:http';
import crypto from 'node:crypto';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { RpcError } from './acp.mjs';
import { MCP_VERSION } from './phone.mjs';

/** The stdio MCP server an agent without MCP over ACP runs: it carries each message to the bridge and back. */
export const RELAY_SCRIPT = fileURLToPath(new URL('./mcp-relay.mjs', import.meta.url));
/** Revisions of the session-ful protocol a stdio client may open with initialize; another one gets the newest. */
const STDIO_VERSIONS = ['2025-06-18', '2025-03-26', '2024-11-05'];
const META_SERVER_INFO = 'io.modelcontextprotocol/serverInfo';
const TOOL_KEYS = ['name', 'title', 'description', 'inputSchema', 'outputSchema', 'annotations', '_meta'];
const NAME = /^[a-z0-9][a-z0-9_-]{0,31}$/i;
const MAX_REMEMBERED = 500;
const MAX_BODY = 4 * 1024 * 1024;
/** Names of the bridge's own servers (team.mjs serves "team"). */
const RESERVED = new Set(['team']);

const text = (t, isError = false) => ({ resultType: 'complete', content: [{ type: 'text', text: t }], isError });

/** A tool's answer as an MCP result: a string is its text; anything without content is shown as JSON. */
function toResult(r) {
  if (typeof r === 'string') return text(r);
  if (r && typeof r === 'object' && Array.isArray(r.content)) {
    return { resultType: 'complete', content: r.content, ...(r.structuredContent !== undefined ? { structuredContent: r.structuredContent } : {}), isError: r.isError === true };
  }
  return text(JSON.stringify(r ?? null, null, 1));
}

/**
 * The extensions config.json turns on, loaded from dir/<name>/index.mjs (or the entry's "path", relative to dir).
 * One that fails to load is logged and left out; the bridge runs on without it.
 */
export async function loadExtensions(config, { dir, log = () => {}, version = '0' } = {}) {
  const out = [];
  for (const [name, options] of Object.entries(config && typeof config === 'object' ? config : {})) {
    if (options?.enabled === false) continue;
    if (!NAME.test(name)) { log('extension "' + name + '" not loaded: a name is letters, digits, - and _ (up to 32)'); continue; }
    if (RESERVED.has(name)) { log('extension "' + name + '" not loaded: the bridge uses that name itself'); continue; }
    const file = options?.path ? path.resolve(dir, String(options.path)) : path.join(dir, name, 'index.mjs');
    try {
      const mod = await import(pathToFileURL(file).href);
      const create = mod.default ?? mod.create;
      if (typeof create !== 'function') throw new Error(file + ' exports no function (default or create)');
      const ext = await create(options ?? {}, { name, log: (...a) => log('[' + name + ']', ...a), version, dir: path.dirname(file) });
      for (const k of ['attach', 'tools', 'call']) if (typeof ext?.[k] !== 'function') throw new Error('it has no ' + k + '()');
      out.push(Object.assign(ext, { name, title: ext.title ?? name }));
      log('extension ' + name + ' loaded from ' + file);
    } catch (e) { log('extension ' + name + ' not loaded: ' + e.message); }
  }
  return out;
}

/** One per bridge: the extensions, which conversation has which, and the answers to their MCP requests. */
export class ExtensionHost {
  constructor({ extensions = [], stateDir = null, version = '0', log = () => {} } = {}) {
    Object.assign(this, { version, log });
    this.extensions = new Map(extensions.map(e => [e.name, e]));
    this.stateFile = stateDir ? path.join(stateDir, 'extensions.json') : null;
    this.servers = new Map();   // serverId -> {hubId, agentId, ext, binding, sessionId, cwd, instructionsInMcp, key}
    this.byKey = new Map();     // relay key -> serverId
    this.calls = new Map();     // relay key + ' ' + request id -> AbortController
    this.state = {};            // hubId -> {sessionId -> {name -> binding}}, oldest first (persisted)
    this.http = null; this.listening = null;
    if (this.stateFile) {
      try { const j = JSON.parse(fs.readFileSync(this.stateFile, 'utf8')); if (j && typeof j.hubs === 'object') this.state = j.hubs; } catch {}
    }
  }

  get size() { return this.extensions.size; }

  #save() {
    if (!this.stateFile) return;
    for (const sessions of Object.values(this.state)) {
      const ids = Object.keys(sessions);
      for (const id of ids.slice(0, Math.max(0, ids.length - MAX_REMEMBERED))) delete sessions[id];
    }
    try {
      fs.mkdirSync(path.dirname(this.stateFile), { recursive: true, mode: 0o700 });
      fs.writeFileSync(this.stateFile, JSON.stringify({ hubs: this.state }, null, 2) + '\n', { mode: 0o600 });
    } catch (e) { this.log('extensions: could not save ' + this.stateFile + ': ' + e.message); }
  }

  /**
   * For a conversation about to be created: the extensions that attach to it. transport is how this agent takes MCP
   * servers ('acp', 'stdio' or null: not at all); instructionsInMcp: the skill text has no way into its system prompt,
   * so the server's MCP instructions carry it. Resolves {mcpServers, prompts, ids, names}; bind(ids) once the
   * conversation has its id, drop(ids) if it was not created.
   */
  async declare({ hubId, agentId = hubId, agentLabel = agentId, cwd, transport, instructionsInMcp = false, thread = false }) {
    const picked = [];
    for (const ext of this.extensions.values()) {
      let binding = null;
      try { binding = await ext.attach({ agentId, agentLabel, cwd, thread }); }
      catch (e) { this.log('extension ' + ext.name + ': attach failed: ' + e.message); }
      if (binding == null || binding === false) continue;
      if (!transport) { this.log('extension ' + ext.name + ': ' + agentId + ' takes no MCP server from the bridge (no MCP over ACP, and it runs on another computer)'); continue; }
      picked.push({ ext, binding: binding === true ? {} : binding });
    }
    return this.#open({ hubId, agentId, cwd, transport, instructionsInMcp }, picked);
  }

  /** For loading or resuming a conversation: the extensions it was created with, with the same bindings. */
  async declarations({ hubId, agentId = hubId, sessionId, cwd, transport, instructionsInMcp = false }) {
    const kept = this.state[hubId]?.[sessionId];
    if (!kept || !transport) return { mcpServers: [], prompts: [], ids: [], names: [] };
    const picked = Object.entries(kept).filter(([name]) => this.extensions.has(name)).map(([name, binding]) => ({ ext: this.extensions.get(name), binding }));
    const r = await this.#open({ hubId, agentId, cwd, transport, instructionsInMcp, sessionId }, picked);
    return r;
  }

  async #open({ hubId, agentId, cwd, transport, instructionsInMcp, sessionId = null }, picked) {
    const out = { mcpServers: [], prompts: [], ids: [], names: [] };
    for (const { ext, binding } of picked) {
      const serverId = 'leash-ext-' + ext.name + '-' + crypto.randomUUID();
      const e = { hubId, agentId, ext, binding, sessionId, cwd, instructionsInMcp, key: null };
      let instructions = null;
      try { instructions = ext.instructions ? (await ext.instructions(binding)) || null : null; }
      catch (err) { this.log('extension ' + ext.name + ': instructions failed: ' + err.message); }
      e.instructions = instructions;
      if (transport === 'stdio') {
        const url = await this.#listen();
        e.key = crypto.randomBytes(32).toString('base64url');
        this.byKey.set(e.key, serverId);
        out.mcpServers.push({ name: ext.name, command: process.execPath, args: [RELAY_SCRIPT], env: [{ name: 'LEASH_MCP_URL', value: url }, { name: 'LEASH_MCP_KEY', value: e.key }] });
      } else out.mcpServers.push({ type: 'acp', name: ext.name, serverId });
      this.servers.set(serverId, e);
      if (instructions && !instructionsInMcp) out.prompts.push(instructions);
      out.ids.push(serverId); out.names.push(ext.name);
    }
    return out;
  }

  bind(ids, sessionId) {
    if (!ids?.length) return;
    const kept = {};
    for (const id of ids) { const e = this.servers.get(id); if (e) { e.sessionId = sessionId; kept[e.ext.name] = e.binding; } }
    const sessions = (this.state[this.servers.get(ids[0])?.hubId] ??= {});
    delete sessions[sessionId];
    sessions[sessionId] = kept;
    this.#save();
  }

  drop(ids) {
    for (const id of ids ?? []) { const e = this.servers.get(id); if (e?.key) this.byKey.delete(e.key); this.servers.delete(id); }
  }

  /** The servers of a conversation that a reload replaces: their old ids and keys stop working. */
  retire(hubId, sessionId, keep = []) {
    for (const [id, e] of this.servers) if (e.hubId === hubId && e.sessionId === sessionId && !keep.includes(id)) this.drop([id]);
  }

  /**
   * Gives an existing conversation an extension it was not created with (a conversation that joins a thread): its next
   * load declares it. False when there is no such extension.
   */
  grant(hubId, sessionId, name, binding = {}) {
    if (!this.extensions.has(name)) return false;
    const sessions = (this.state[hubId] ??= {});
    const kept = sessions[sessionId] ?? {};
    if (kept[name]) return true;
    delete sessions[sessionId];
    sessions[sessionId] = { ...kept, [name]: binding };
    this.#save();
    return true;
  }

  /** Whether a conversation that is open now was given this extension's server (a granted one gets it on its next load). */
  serves(hubId, sessionId, name) {
    for (const e of this.servers.values()) if (e.hubId === hubId && e.sessionId === sessionId && e.ext.name === name) return true;
    return false;
  }

  names(hubId, sessionId) { return Object.keys(this.state[hubId]?.[sessionId] ?? {}).filter(n => this.extensions.has(n)); }

  owns(serverId) { return this.servers.has(serverId); }

  /** An mcp/message request of a hub's agent; rejects (an RpcError of the binding) for a server that is not this hub's. */
  async handle(hubId, { serverId, method, params } = {}, { signal = null } = {}) {
    const e = this.servers.get(serverId);
    if (!e || e.hubId !== hubId) throw new RpcError(-33001, 'no MCP server ' + serverId + ' on this connection');
    return this.#mcp(e, method, params ?? {}, signal);
  }

  async #mcp(e, method, params, signal) {
    switch (method) {
      case 'server/discover':
        return { result: { resultType: 'complete', supportedVersions: [MCP_VERSION], capabilities: { tools: {} }, ttlMs: 0, cacheScope: 'private', ...this.#instructions(e),
          _meta: { [META_SERVER_INFO]: this.#info(e) } } };
      case 'tools/list':
        return { result: { resultType: 'complete', tools: await this.#tools(e) } };
      case 'tools/call':
        return this.#call(e, params, signal);
      case 'ping':
        return { result: {} };
      default:
        return { error: { code: -32601, message: 'Method not found: ' + method } };
    }
  }

  #info(e) { return { name: 'leash-' + e.ext.name, title: e.ext.title, version: this.version }; }

  #instructions(e) {
    const own = e.instructionsInMcp && e.instructions ? e.instructions : null;
    return own ? { instructions: own } : {};
  }

  async #tools(e) {
    let list = [];
    try { list = await e.ext.tools(e.binding); }
    catch (err) { this.log('extension ' + e.ext.name + ': tools failed: ' + err.message); }
    return (Array.isArray(list) ? list : []).filter(t => t && typeof t.name === 'string')
      .map(t => Object.fromEntries(TOOL_KEYS.filter(k => t[k] !== undefined).map(k => [k, t[k]])))
      .map(t => ({ inputSchema: { type: 'object', properties: {} }, ...t }));
  }

  async #call(e, params, signal) {
    const name = params.name;
    const args = params.arguments && typeof params.arguments === 'object' ? params.arguments : {};
    if (!(await this.#tools(e)).some(t => t.name === name)) return { error: { code: -32602, message: 'Unknown tool: ' + name } };
    const started = Date.now();
    try {
      const r = await e.ext.call(name, args, { binding: e.binding, agentId: e.agentId, sessionId: e.sessionId, cwd: e.cwd, signal });
      const result = toResult(r);
      this.log('extension ' + e.ext.name + ': ' + name + ' for ' + e.agentId + (result.isError ? ' answered an error' : ' done') + ' in ' + (Date.now() - started) + ' ms');
      return { result };
    } catch (err) {
      this.log('extension ' + e.ext.name + ': ' + name + ' for ' + e.agentId + ' failed: ' + err.message);
      return { result: text(name + ' failed: ' + err.message, true) };
    }
  }

  // ---------------------------------------------------------------- the relay's way in (loopback HTTP)

  /** The URL mcp-relay.mjs posts to; the listener starts with the first conversation that needs it. */
  #listen() {
    this.listening ??= new Promise((resolve, reject) => {
      const srv = http.createServer((req, res) => this.#onHttp(req, res).catch(err => {
        this.log('extensions: relay request failed: ' + err.message);
        if (!res.headersSent) { res.writeHead(500); res.end(); }
      }));
      srv.once('error', err => { this.listening = null; reject(err); });
      srv.listen(0, '127.0.0.1', () => { this.http = srv; resolve('http://127.0.0.1:' + srv.address().port + '/mcp'); });
    });
    return this.listening;
  }

  async #onHttp(req, res) {
    const json = (status, body) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(body)); };
    if (req.method !== 'POST' || new URL(req.url, 'http://x').pathname !== '/mcp') { res.writeHead(404); res.end(); return; }
    const auth = String(req.headers.authorization ?? '');
    const key = auth.startsWith('Bearer ') ? auth.slice(7) : '';
    const serverId = key ? this.byKey.get(key) : null;
    const e = serverId ? this.servers.get(serverId) : null;
    if (!e) { req.resume(); res.writeHead(401); res.end(); return; }
    let body = '';
    for await (const c of req) { body += c; if (body.length > MAX_BODY) { res.writeHead(413); res.end(); return; } }
    let m; try { m = JSON.parse(body); } catch { return json(400, { jsonrpc: '2.0', id: null, error: { code: -32700, message: 'Parse error' } }); }
    if (!m || typeof m !== 'object' || typeof m.method !== 'string') { res.writeHead(202); res.end(); return; }   // an answer or junk: nothing to say
    if (m.id === undefined || m.id === null) {
      if (m.method === 'notifications/cancelled') this.calls.get(key + ' ' + JSON.stringify(m.params?.requestId))?.abort();
      res.writeHead(202); res.end(); return;
    }
    const answer = outcome => json(200, { jsonrpc: '2.0', id: m.id, ...outcome });
    if (m.method === 'initialize') {
      const asked = m.params?.protocolVersion;
      return answer({ result: { protocolVersion: STDIO_VERSIONS.includes(asked) ? asked : STDIO_VERSIONS[0], capabilities: { tools: {} }, serverInfo: this.#info(e), ...this.#instructions(e) } });
    }
    const callKey = key + ' ' + JSON.stringify(m.id);
    const abort = new AbortController();
    this.calls.set(callKey, abort);
    req.socket.once('close', () => { if (!res.writableEnded) abort.abort(); });   // the relay (or its agent) went away
    try { answer(await this.#mcp(e, m.method, m.params ?? {}, abort.signal)); }
    finally { if (this.calls.get(callKey) === abort) this.calls.delete(callKey); }
  }

  async close() {
    for (const a of this.calls.values()) a.abort();
    this.http?.closeAllConnections?.(); this.http?.close();
    for (const ext of this.extensions.values()) { try { await ext.close?.(); } catch {} }
  }
}
