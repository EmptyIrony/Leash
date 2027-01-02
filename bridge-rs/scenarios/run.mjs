// Runs end-to-end phone scenarios against the Rust bridge (leash-bridge serve) driving tests/fixtures/mock-agent.mjs.
//
//   node scenarios/run.mjs [--rust path/to/leash-bridge] [--only name] [--show]   (TRACE=1 prints arrivals with times)
//
// Exit code 0 when every scenario passes, 1 otherwise.
import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { scenarios } from './scenarios.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const repo = path.resolve(here, '../..');
const arg = n => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : null; };
const rustBin = arg('--rust') ?? path.join(here, '../target/debug/leash-bridge' + (process.platform === 'win32' ? '.exe' : ''));
const only = arg('--only');
const show = process.argv.includes('--show');
const MOCK = path.join(here, '../tests/fixtures/mock-agent.mjs');
const sleep = ms => new Promise(r => setTimeout(r, ms));

const freePort = () => new Promise(res => { const s = net.createServer().listen(0, '127.0.0.1', () => { const p = s.address().port; s.close(() => res(p)); }); });

async function startBridge(sc) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-sc-rust-'));
  fs.mkdirSync(path.join(home, '.leash'));
  sc.setup?.(home);
  const agents = (sc.agents ?? ['mock']).map(id => ({ id, label: id.toUpperCase(), command: process.execPath, args: [MOCK, ...(sc.mockArgs ?? [])], cwd: home, ...(sc.agentExtra ?? {}), ...(sc.each?.(id, repo) ?? {}) }));
  fs.writeFileSync(path.join(home, '.leash/config.json'), JSON.stringify({ token: 'sekrit', port: 8787, bind: '127.0.0.1', agents, ...(sc.config ?? {}) }));
  const port = await freePort();
  const env = { ...process.env, HOME: home, USERPROFILE: home, LEASH_PORT: String(port) };
  delete env.LEASH_LOG_FILE; delete env.LEASH_HOME; delete env.TYPESAFE_API_KEY;
  let child;
  const start = async () => {
    child = spawn(rustBin, ['serve'], { env, stdio: ['ignore', 'pipe', 'pipe'] });
    let log = '';
    child.stdout.on('data', d => { log += d; });
    child.stderr.on('data', d => { log += d; });
    for (let i = 0; i < 200 && !log.includes('listening on'); i++) await sleep(50);
    if (!log.includes('listening on')) { child.kill(); throw new Error('rust bridge did not start:\n' + log); }
  };
  await start();
  return { home, port, restart: async () => { await stop(child); await start(); }, stop: async () => {
    await stop(child);
    // on Windows the Bun the bridge unpacked into this home can stay locked for a while after it stops (cause not pinned
    // down: no process is left, and the folder deletes fine later): a temp folder left behind is no failure
    try { fs.rmSync(home, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 }); } catch (e) { console.warn('left behind ' + home + ': ' + e.code); }
  } };
}

// Windows has no SIGTERM: kill() ends the bridge alone and its agents keep the temp home open, so stop the tree
async function stop(child) {
  const exited = new Promise(r => child.exitCode !== null || child.signalCode !== null ? r() : child.once('exit', r));
  if (process.platform === 'win32') spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], { stdio: 'ignore' });
  else child.kill('SIGTERM');
  await exited;
}

function phone(port) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`ws://127.0.0.1:${port}/ws?token=sekrit`);
    const inbox = [];
    let waiter = null;
    const t0 = Date.now();
    ws.onmessage = e => { const m = JSON.parse(e.data); if (process.env.TRACE) console.log('   ', Date.now() - t0, m.op, m.op === 'update' ? m.update.sessionUpdate : m.op === 'team' ? JSON.stringify(m.board.members.map(x => x.working)) : m.op === 'turn' ? m.running + ' ' + m.subagents : ''); inbox.push(m); waiter?.(); };
    ws.onerror = () => reject(new Error('websocket error'));
    ws.onopen = () => resolve({
      inbox,
      send: m => ws.send(JSON.stringify(m)),
      async until(f, ms = 8000) {
        const end = Date.now() + ms;
        for (;;) {
          const i = inbox.findIndex(f);
          if (i >= 0) return inbox[i];
          if (Date.now() > end) throw new Error('timed out waiting');
          await new Promise(r => { waiter = r; setTimeout(r, 50); });
        }
      },
      close: () => ws.close(),
    });
  });
}

// ---------------------------------------------------------------- normalizing
function normalizer(home) {
  const ids = new Map();
  const id = v => { if (!ids.has(v)) ids.set(v, '<id' + (ids.size + 1) + '>'); return ids.get(v); };
  const TIME = /^(t|ts|at|time|updatedAt|createdAt|since|lastSeen|startedAt|endedAt|turnEndedAt|expires|expiresAt|modifiedAt|until|due|now)$/;
  const walk = (v, k) => {
    if (k === '_dbg') return '<dbg>';   // the hub's own timings
    // the MCP relay an extension is reached through: node mcp-relay.mjs in one, leash-bridge mcp-relay in the other
    if (k === 'servers' && Array.isArray(v)) v = v.map(x => x?.env ? { ...x, command: '<relay>', args: '<relay>', env: x.env.map(e => e.name) } : x);
    if (Array.isArray(v)) return v.map(x => walk(x, k));
    if (v && typeof v === 'object') { const o = {}; for (const key of Object.keys(v).sort()) o[key] = walk(v[key], key); return o; }
    if (typeof v === 'number' && ((TIME.test(k ?? '') && v > 1e11) || (v > 1e12 && v < 1e14))) return '<time>';
    if (typeof v === 'string') {
      if (/^(sessionId|id|toolCallId|key|requestId|threadId|parentSessionId|terminalId|clientId|serverId)$/.test(k ?? '') && /[0-9a-f-]{8,}|^sess|^s[0-9]/i.test(v)) return id(v);
      if (k === 'epoch') return '<epoch>';
      let s = v.split(home).join('<home>').split(fs.realpathSync(os.tmpdir())).join('<tmp>');
      s = s.replace(/\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z/g, '<iso>');
      if (/^(version|bridgeVersion|pid|host|hostname|name)$/.test(k ?? '') && k !== 'name') return '<' + k + '>';
      return s;
    }
    if (typeof v === 'number' && /^(pid|port|uptime|elapsedMs|ms|durationMs|ttftMs|tokensPerSecond)$/.test(k ?? '')) return '<' + k + '>';
    return v;
  };
  return m => walk(m);
}

async function runOne(sc) {
  const b = await startBridge(sc);
  const norm = normalizer(b.home);
  const steps = [];
  const errors = [];
  let seen = 0;
  let calls = 0;
  const ctx = {
    p: null, home: b.home, vars: {},
    async call(method, params = {}, ms) {
      const id = 1000 + calls++;
      ctx.p.send({ op: 'call', id, method, params });
      return (await ctx.p.until(m => m.op === 'result' && m.id === id, ms));
    },
    /** A new link, once the old one is gone (restart: and the bridge was started again meanwhile). */
    async connect({ restart = false } = {}) {
      ctx.p?.close();
      if (restart) await b.restart();
      ctx.p = await phone(b.port);
      await ctx.p.until(m => m.op === 'ready');
      await sleep(sc.settle ?? 600);   // the agents start in the background; when the first ready went out is a race
      seen = ctx.p.inbox.length;
    },
  };
  try {
    await ctx.connect();
    for (const [name, step] of sc.steps) {
      try { await step(ctx); } catch (e) { errors.push(`  step ${name}: ${e.message}`); }
      await sleep(sc.tail ?? 400);   // past the team board's 300 ms busy push, so it lands in the step that caused it
      const got = ctx.p.inbox.slice(seen).filter(m => !(sc.ignore ?? []).includes(m.op)).map(norm).map(m => JSON.stringify(m));
      seen = ctx.p.inbox.length;
      steps.push({ name, msgs: got.sort() });
    }
  } finally { ctx.p?.close(); await b.stop(); }
  return { steps, errors };
}

let failed = 0;
for (const sc of scenarios) {
  if (only && sc.name !== only) continue;
  if (sc.on && sc.on !== process.platform) { console.log('skip ' + sc.name + ' (only on ' + sc.on + ')'); continue; }
  const { steps, errors } = await runOne(sc);
  if (show) for (const s of steps) console.log(sc.name, s.name, '\n  ' + s.msgs.join('\n  '));
  console.log((errors.length ? 'FAIL ' : 'pass ') + sc.name + ' (' + steps.reduce((k, s) => k + s.msgs.length, 0) + ' messages)');
  if (errors.length) { failed++; console.log(errors.join('\n')); }
}
process.exit(failed ? 1 : 0);
