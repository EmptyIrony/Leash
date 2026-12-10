// The Leash bridge's Node sidecar: what the Rust bridge leaves to Node. The user's extensions (their code is ES
// modules in ~/.leash/extensions) and outbound HTTPS (fetch). JSON-RPC over stdio, a message per line; the bridge
// starts it (ext/sidecar.rs) and asks, and it answers. A "log" notification is a line for the bridge's log.
//
//   ext/load {config, dir, version}           -> {extensions: [{name, title}]}   (one that fails to load is logged)
//   ext/attach {name, agentId, agentLabel, cwd, thread} -> {binding}
//   ext/instructions {name, binding}          -> {text}
//   ext/tools {name, binding}                 -> {tools}
//   ext/call {name, tool, args, binding, agentId, sessionId, cwd} -> {result}   ($/cancel_request aborts its signal)
//   ext/close                                 -> {}
//   http/fetch {url, method, headers, body, timeoutMs} -> {status, headers, body}
//   agy/summaries {db, sql}                   -> {rows: [[id, status, notFullyIdle, modified]]}   (node:sqlite, Node 22.5+)
//   agy/forget {db, id}                       -> {}   (deletes a /btw fork's conversation_summaries row; node:sqlite)
import fs from 'node:fs/promises';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { pathToFileURL } from 'node:url';

const NAME = /^[a-z0-9][a-z0-9_-]{0,31}$/i;
const RESERVED = new Set(['team']);
const extensions = new Map();
const running = new Map();   // request id -> AbortController

const send = m => process.stdout.write(JSON.stringify(m) + '\n');
const log = (...a) => send({ jsonrpc: '2.0', method: 'log', params: { text: a.map(String).join(' ') } });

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
      for (const k of ['attach', 'tools', 'call']) if (typeof ext?.[k] !== 'function') throw new Error('it has no ' + k + '()');
      extensions.set(name, ext);
      out.push({ name, title: ext.title ?? name });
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
  catch (e) { throw new Error(timeout.aborted ? 'timed out' : signal.aborted ? 'aborted' : String(e.cause?.code ?? e.message)); }
  return { status: res.status, headers: Object.fromEntries(res.headers), body: await res.text() };
}

// Antigravity's conversation_summaries.db through Node's own SQLite (Windows rarely has the sqlite3 command). A read-only
// open fails once the app has dropped -wal/-shm, so then a copy is read (the original is untouched).
async function summaries({ db, sql }) {
  const { DatabaseSync } = createRequire(import.meta.url)('node:sqlite');
  const query = (file, opts) => {
    const conn = new DatabaseSync(file, opts);
    try { return conn.prepare(sql).all().map(r => [r.conversation_id, r.status, r.not_fully_idle, r.last_modified_time].map(v => v == null ? '' : String(v))); }
    finally { conn.close(); }
  };
  try { return { rows: query(db, { readOnly: true }) }; }
  catch {
    const tmp = await fs.mkdtemp(path.join(os.tmpdir(), 'agr-agy-'));
    try {
      const copy = path.join(tmp, 's.db');
      await fs.copyFile(db, copy);
      for (const ext of ['-wal', '-shm']) { try { await fs.copyFile(db + ext, copy + ext); } catch {} }
      return { rows: query(copy) };
    } finally { await fs.rm(tmp, { recursive: true, force: true }); }
  }
}

// a closed /btw fork's row (agylock.rs removes its files)
function forget({ db, id }) {
  const { DatabaseSync } = createRequire(import.meta.url)('node:sqlite');
  const conn = new DatabaseSync(db);
  try {
    conn.exec('PRAGMA busy_timeout = 3000');
    conn.prepare('DELETE FROM conversation_summaries WHERE conversation_id = ?').run(id);
    return {};
  } finally { conn.close(); }
}

const methods = {
  'ext/load': p => load(p),
  'ext/attach': async p => { const b = await ext(p.name).attach({ agentId: p.agentId, agentLabel: p.agentLabel, cwd: p.cwd, thread: p.thread === true }); return { binding: b === undefined ? null : b }; },
  'ext/instructions': async p => { const e = ext(p.name); return { text: e.instructions ? (await e.instructions(p.binding)) || null : null }; },
  'ext/tools': async p => { const t = await ext(p.name).tools(p.binding); return { tools: Array.isArray(t) ? t : [] }; },
  'ext/call': async (p, signal) => {
    const r = await ext(p.name).call(p.tool, p.args ?? {}, { binding: p.binding, agentId: p.agentId, sessionId: p.sessionId, cwd: p.cwd, signal });
    return { result: r === undefined ? null : r };
  },
  'ext/close': async () => { for (const e of extensions.values()) { try { await e.close?.(); } catch {} } return {}; },
  'http/fetch': (p, signal) => fetchIt(p, signal),
  'agy/summaries': p => summaries(p),
  'agy/forget': async p => forget(p),
};

async function onMessage(m) {
  if (m.method === '$/cancel_request') { running.get(JSON.stringify(m.params?.requestId))?.abort(); return; }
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
rl.on('close', async () => { await methods['ext/close']().catch(() => {}); process.exit(0); });
