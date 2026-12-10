// Runs the same phone scenarios against the Node bridge (bridge/src/index.mjs) and the Rust one (leash-bridge serve),
// both driving bridge/test/mock-agent.mjs, and compares what the phone sees. Ids, times and paths are normalized; the
// messages of one step are compared as a set (notifications can race a result by a few ms).
//
//   node scenarios/run.mjs [--rust path/to/leash-bridge] [--only name] [--show]   (TRACE=1 prints arrivals with times)
//
// Exit code 0 when every scenario matches, 1 otherwise; differences print as a diff of the two transcripts.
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
const MOCK = path.join(repo, 'bridge/test/mock-agent.mjs');
const sleep = ms => new Promise(r => setTimeout(r, ms));

const freePort = () => new Promise(res => { const s = net.createServer().listen(0, '127.0.0.1', () => { const p = s.address().port; s.close(() => res(p)); }); });

async function startBridge(kind, sc) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), `leash-sc-${kind}-`));
  fs.mkdirSync(path.join(home, '.leash'));
  sc.setup?.(home);
  const agents = (sc.agents ?? ['mock']).map(id => ({ id, label: id.toUpperCase(), command: process.execPath, args: [MOCK], cwd: home, ...(sc.agentExtra ?? {}) }));
  fs.writeFileSync(path.join(home, '.leash/config.json'), JSON.stringify({ token: 'sekrit', port: 8787, bind: '127.0.0.1', agents, ...(sc.config ?? {}) }));
  const port = await freePort();
  const env = { ...process.env, HOME: home, USERPROFILE: home, LEASH_PORT: String(port), LEASH_NODE: process.execPath };
  delete env.LEASH_LOG_FILE; delete env.LEASH_HOME; delete env.TYPESAFE_API_KEY;
  const [cmd, args] = kind === 'node' ? [process.execPath, [path.join(repo, 'bridge/src/index.mjs'), 'serve']] : [rustBin, ['serve']];
  const child = spawn(cmd, args, { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let log = '';
  child.stdout.on('data', d => { log += d; });
  child.stderr.on('data', d => { log += d; });
  for (let i = 0; i < 200 && !log.includes('listening on'); i++) await sleep(50);
  if (!log.includes('listening on')) { child.kill(); throw new Error(kind + ' bridge did not start:\n' + log); }
  return { home, port, child, log: () => log, stop: async () => { await stop(child); fs.rmSync(home, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 }); } };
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

async function runOne(kind, sc) {
  const b = await startBridge(kind, sc);
  const norm = normalizer(b.home);
  const steps = [];
  let p;
  try {
    p = await phone(b.port);
    await p.until(m => m.op === 'ready');
    await sleep(sc.settle ?? 600);   // the agents start in the background; when the first ready went out is a race
    let seen = p.inbox.length;
    const ctx = {
      p, home: b.home, vars: {},
      async call(method, params = {}, ms) {
        const id = steps.length + 1000;
        p.send({ op: 'call', id, method, params });
        return (await p.until(m => m.op === 'result' && m.id === id, ms));
      },
    };
    for (const [name, step] of sc.steps) {
      try { await step(ctx); } catch (e) { p.inbox.push({ harness: 'step failed: ' + e.message }); }
      await sleep(sc.tail ?? 400);   // past the team board's 300 ms busy push, so it lands in the step that caused it
      const got = p.inbox.slice(seen).filter(m => !(sc.ignore ?? []).includes(m.op)).map(norm).map(m => JSON.stringify(m));
      seen = p.inbox.length;
      steps.push({ name, msgs: got.sort() });
    }
  } finally { p?.close(); await b.stop(); }
  return steps;
}

function diff(a, b) {
  const out = [];
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    const [x, y] = [a[i], b[i]];
    const name = (x ?? y).name;
    const xs = new Set(x?.msgs ?? []), ys = new Set(y?.msgs ?? []);
    const onlyNode = [...xs].filter(m => !ys.has(m)), onlyRust = [...ys].filter(m => !xs.has(m));
    if (onlyNode.length || onlyRust.length) {
      out.push('  step ' + name + ':');
      for (const m of onlyNode) out.push('    - node: ' + m);
      for (const m of onlyRust) out.push('    + rust: ' + m);
    }
  }
  return out;
}

let failed = 0;
for (const sc of scenarios) {
  if (only && sc.name !== only) continue;
  const [n, r] = [await runOne('node', sc), await runOne('rust', sc)];
  const d = diff(n, r);
  if (show) for (const s of n) console.log(sc.name, s.name, '\n  ' + s.msgs.join('\n  '));
  console.log((d.length ? 'DIFF ' : 'same ') + sc.name + ' (' + n.reduce((k, s) => k + s.msgs.length, 0) + ' messages)');
  if (d.length) { failed++; console.log(d.join('\n')); }
}
process.exit(failed ? 1 : 0);
