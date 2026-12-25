// The Leash bridge's sidecar: what the Rust bridge leaves to JavaScript, run on the Bun the bridge carries (runtime.rs).
// The user's extensions (their code is ES modules in ~/.leash/extensions) and outbound HTTPS (fetch). JSON-RPC over
// stdio, a message per line, full-duplex: the bridge calls ext/* and http/fetch and pushes bridge/event notifications;
// extensions with a start(bridge) hook call bridge/call and bridge/reply back to the bridge. A "log" notification is a
// line for the bridge's log.
//
//   bridge -> sidecar:
//     ext/load {config, dir, version}                            -> {extensions: [{name, title, mcp, start}]}
//     ext/start {name}                                           -> {}
//     ext/attach {name, agentId, agentLabel, cwd, thread, clientId} -> {binding}
//     ext/instructions {name, binding}                           -> {text}
//     ext/tools {name, binding}                                  -> {tools}
//     ext/call {name, tool, args, binding, agentId, sessionId, cwd} -> {result}   ($/cancel_request aborts its signal)
//     ext/close                                                  -> {}
//     http/fetch {url, method, headers, body, timeoutMs}         -> {status, headers, body}
//     bridge/event {name, event}                                 (notification)
//   sidecar -> bridge:
//     bridge/call {name, method, params}                         -> result
//     bridge/reply {name, key, result?, error?}                  -> {ok: true}
//     log {text}                                                 (notification)
import { randomUUID } from 'node:crypto';
import path from 'node:path';
import readline from 'node:readline';
import { pathToFileURL } from 'node:url';

const NAME = /^[a-z0-9][a-z0-9_-]{0,31}$/i;
const RESERVED = new Set(['team']);
// calls the bridge runs once per id (session/prompt, bridge/shell): each of an extension's is a new one unless it says so
const ONCE = new Set(['session/prompt', 'bridge/shell']);
const extensions = new Map();
const bridges = new Map();   // name -> internal bridge wrapper
const running = new Map();   // inbound request id (JSON) -> AbortController
const outbound = new Map();  // outbound request id -> { resolve, reject }
let nextOutboundId = 1;

const send = m => process.stdout.write(JSON.stringify(m) + '\n');
const log = (...a) => send({ jsonrpc: '2.0', method: 'log', params: { text: a.map(String).join(' ') } });

function rpcCall(method, params) {
  const id = nextOutboundId++;
  return new Promise((resolve, reject) => {
    outbound.set(id, { resolve, reject });
    send({ jsonrpc: '2.0', id, method, params });
  });
}

function ensureBridge(name) {
  let b = bridges.get(name);
  if (b) return b;
  const anyListeners = new Set();
  const opListeners = new Map();
  let early = [];
  let started = false;
  let lastReady = null;
  const extLog = (...a) => log('[' + name + ']', ...a);

  const emit = ev => {
    if (ev && typeof ev === 'object' && ev.op === 'ready') lastReady = ev;
    const run = fn => {
      try {
        const r = fn(ev);
        if (r && typeof r.then === 'function') r.catch(e => extLog('event handler error:', e?.message ?? String(e)));
      } catch (e) {
        extLog('event handler error:', e?.message ?? String(e));
      }
    };
    for (const fn of Array.from(anyListeners)) run(fn);
    const op = ev?.op;
    if (op && opListeners.has(op)) {
      for (const fn of Array.from(opListeners.get(op))) run(fn);
    }
  };

  const on = (opOrFn, maybeFn) => {
    if (typeof opOrFn === 'function') {
      anyListeners.add(opOrFn);
      return () => anyListeners.delete(opOrFn);
    }
    if (typeof opOrFn === 'string' && typeof maybeFn === 'function') {
      let set = opListeners.get(opOrFn);
      if (!set) { set = new Set(); opListeners.set(opOrFn, set); }
      set.add(maybeFn);
      return () => {
        set.delete(maybeFn);
        if (set.size === 0) opListeners.delete(opOrFn);
      };
    }
    throw new TypeError('bridge.on expects (fn) or (op, fn)');
  };

  const off = (opOrFn, maybeFn) => {
    if (typeof opOrFn === 'function') { anyListeners.delete(opOrFn); return; }
    if (typeof opOrFn === 'string' && typeof maybeFn === 'function') {
      const set = opListeners.get(opOrFn);
      if (!set) return;
      set.delete(maybeFn);
      if (set.size === 0) opListeners.delete(opOrFn);
    }
  };

  const api = {
    clientId: 'ext:' + name,
    get ready() { return lastReady; },
    call(method, params = {}) {
      return rpcCall('bridge/call', { name, method, params: { ...(ONCE.has(method) ? { id: randomUUID() } : {}), ...params } });
    },
    reply(key, result, error) {
      const p = { name, key };
      if (error !== undefined && error !== null) p.error = error;
      else p.result = result === undefined ? null : result;
      return rpcCall('bridge/reply', p);
    },
    on,
    off,
  };

  b = {
    api,
    dispatch(ev) {
      if (ev && typeof ev === 'object' && ev.op === 'ready') lastReady = ev;
      if (!started) {
        early.push(ev);
        if (early.length > 256) early.shift();
        return;
      }
      emit(ev);
    },
    flush() {
      if (started) return;
      started = true;
      const queued = early;
      early = [];
      for (const ev of queued) emit(ev);
    },
    clear() {
      anyListeners.clear();
      opListeners.clear();
      early = [];
      started = false;
    },
  };
  bridges.set(name, b);
  return b;
}

async function load({ config, dir, version = '0' }) {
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
      const hasMcp = ['attach', 'tools', 'call'].some(k => typeof ext?.[k] === 'function');
      const hasStart = typeof ext?.start === 'function';
      if (hasMcp) {
        for (const k of ['attach', 'tools', 'call']) if (typeof ext?.[k] !== 'function') throw new Error('it has no ' + k + '()');
      } else if (!hasStart) {
        throw new Error('it has no attach()/tools()/call() or start()');
      }
      extensions.set(name, ext);
      out.push({ name, title: ext.title ?? name, mcp: hasMcp, start: hasStart });
      log('extension ' + name + ' loaded from ' + file);
    } catch (e) { log('extension ' + name + ' not loaded: ' + e.message); }
  }
  return { extensions: out };
}

function ext(name) {
  const e = extensions.get(name);
  if (!e) throw new Error('no extension ' + name);
  return e;
}

async function fetchIt({ url, method = 'GET', headers = {}, body, timeoutMs = 20000 }, signal) {
  const timeout = AbortSignal.timeout(timeoutMs || 20000);
  let res;
  try { res = await fetch(url, { method, headers, body, signal: AbortSignal.any([signal, timeout]) }); }
  catch (e) { throw new Error(timeout.aborted ? 'timed out' : signal.aborted ? 'aborted' : String(e.cause?.code ?? e.code ?? e.message)); }
  return { status: res.status, headers: Object.fromEntries(res.headers), body: await res.text() };
}

const methods = {
  'ext/load': p => load(p),
  'ext/start': async p => {
    const e = ext(p.name);
    if (typeof e.start !== 'function') return {};
    const b = ensureBridge(p.name);
    const ret = e.start(b.api);
    queueMicrotask(() => b.flush());
    await ret;
    b.flush();
    return {};
  },
  'ext/attach': async p => {
    const b = await ext(p.name).attach({ agentId: p.agentId, agentLabel: p.agentLabel, cwd: p.cwd, thread: p.thread === true, clientId: p.clientId ?? null });
    return { binding: b === undefined ? null : b };
  },
  'ext/instructions': async p => { const e = ext(p.name); return { text: e.instructions ? (await e.instructions(p.binding)) || null : null }; },
  'ext/tools': async p => { const t = await ext(p.name).tools(p.binding); return { tools: Array.isArray(t) ? t : [] }; },
  'ext/call': async (p, signal) => {
    const r = await ext(p.name).call(p.tool, p.args ?? {}, { binding: p.binding, agentId: p.agentId, sessionId: p.sessionId, cwd: p.cwd, signal });
    return { result: r === undefined ? null : r };
  },
  'ext/close': async () => {
    for (const e of extensions.values()) { try { await e.close?.(); } catch {} }
    for (const b of bridges.values()) b.clear();
    bridges.clear();
    return {};
  },
  'http/fetch': (p, signal) => fetchIt(p, signal),
};

async function onMessage(m) {
  if (m.method === undefined) {
    if (m.id === undefined || m.id === null) return;
    const wait = outbound.get(m.id);
    if (!wait) return;
    outbound.delete(m.id);
    if (m.error) {
      const err = new Error(m.error.message ?? 'bridge error');
      if (m.error.code !== undefined) err.code = m.error.code;
      if (m.error.problem !== undefined) err.problem = m.error.problem;
      if (m.error.data !== undefined) err.data = m.error.data;
      wait.reject(err);
    } else {
      wait.resolve(m.result);
    }
    return;
  }
  if (m.method === '$/cancel_request') { running.get(JSON.stringify(m.params?.requestId))?.abort(); return; }
  if (m.method === 'bridge/event') {
    const name = m.params?.name;
    if (typeof name === 'string') ensureBridge(name).dispatch(m.params?.event);
    return;
  }
  if (m.id === undefined || m.id === null) return;
  const f = methods[m.method];
  if (!f) return send({ jsonrpc: '2.0', id: m.id, error: { code: -32601, message: 'Method not found: ' + m.method } });
  const key = JSON.stringify(m.id);
  const abort = new AbortController();
  running.set(key, abort);
  try { send({ jsonrpc: '2.0', id: m.id, result: await f(m.params ?? {}, abort.signal) }); }
  catch (e) { send({ jsonrpc: '2.0', id: m.id, error: { code: -32000, message: e?.message ?? String(e) } }); }
  finally { running.delete(key); }
}

const rl = readline.createInterface({ input: process.stdin });
rl.on('line', line => {
  if (!line.trim()) return;
  let m; try { m = JSON.parse(line); } catch { return; }
  onMessage(m).catch(e => log('sidecar: ' + e.message));
});
// the bridge went away: close the extensions, then end
rl.on('close', async () => {
  for (const [, wait] of outbound) wait.reject(new Error('bridge disconnected'));
  outbound.clear();
  await methods['ext/close']().catch(() => {});
  process.exit(0);
});
