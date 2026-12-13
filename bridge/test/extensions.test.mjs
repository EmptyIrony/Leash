// Extensions: the user's own MCP servers and skill texts, served to conversations the bridge creates (extensions.mjs),
// over ACP to an agent that takes MCP that way and through the stdio relay (mcp-relay.mjs) to one that does not.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import os from 'node:os';
import fs from 'node:fs';
import { spawn } from 'node:child_process';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';
import WebSocket from 'ws';
import { Hub } from '../src/hub.mjs';
import { createServer } from '../src/server.mjs';
import { ExtensionHost, loadExtensions, RELAY_SCRIPT } from '../src/extensions.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = 'test-token-ext';

/** An extension as a user would write one: a role per agent, tools by role, a skill text naming the role. */
const DEMO = `
export default async function create(options, { name, log }) {
  return {
    title: 'Demo',
    attach({ agentId, cwd }) { return cwd.endsWith('-skip') ? null : { role: options.roles?.[agentId] ?? 'guest' }; },
    instructions(b) { return 'You are the ' + b.role + '. Only do ' + b.role + ' work.'; },
    tools(b) {
      return [
        { name: 'whoami', description: 'who is calling', inputSchema: { type: 'object', properties: {} }, ignored: 'not an MCP key' },
        ...(b.role === 'reviewer' ? [{ name: 'merge', description: 'merge a PR' }] : []),
        { name: 'wait', description: 'until cancelled' },
        { name: 'boom', description: 'throws' },
      ];
    },
    async call(tool, args, ctx) {
      options.calls.push({ tool, args, agentId: ctx.agentId, sessionId: ctx.sessionId });
      if (tool === 'whoami') return JSON.stringify({ role: ctx.binding.role, agentId: ctx.agentId, sessionId: ctx.sessionId, cwd: ctx.cwd, args });
      if (tool === 'merge') return { content: [{ type: 'text', text: 'merged #' + args.number }] };
      if (tool === 'boom') throw new Error('kaboom');
      if (tool === 'wait') return new Promise(res => ctx.signal.addEventListener('abort', () => { options.aborted.push(ctx.sessionId); res('stopped'); }, { once: true }));
    },
    close() { options.closed = true; },
  };
}
`;

class Client {
  constructor(port) {
    this.msgs = []; this.waiters = []; this.id = 1;
    this.ws = new WebSocket('ws://127.0.0.1:' + port + '/ws', { headers: { authorization: 'Bearer ' + TOKEN, 'x-leash-client': 'test' } });
    this.ws.on('message', d => { this.msgs.push(JSON.parse(String(d))); this.#check(); });
    this.opened = new Promise((res, rej) => { this.ws.once('open', res); this.ws.once('error', rej); });
  }
  #check() { for (const w of [...this.waiters]) { const i = this.msgs.findIndex((m, j) => j >= w.from && w.pred(m)); if (i >= 0) { this.waiters.splice(this.waiters.indexOf(w), 1); w.res(this.msgs[i]); } } }
  /** The first message (from index from on: a reload replays earlier turns) that pred accepts. */
  wait(pred, ms = 5000, from = 0) { return new Promise((res, rej) => { const timer = setTimeout(() => rej(new Error('wait timeout')), ms); this.waiters.push({ pred, from, res: m => { clearTimeout(timer); res(m); } }); this.#check(); }); }
  async call(method, params) { const id = this.id++; this.ws.send(JSON.stringify({ op: 'call', id, method, params })); const m = await this.wait(x => x.op === 'result' && x.id === id, 8000); if (m.error) throw Object.assign(new Error(m.error.message), m.error); return m.result; }
  close() { this.ws.close(); }
}

async function setup({ env = {}, id = 'codex', promptVia = null, helper = null, remote = undefined, roles = { codex: 'reviewer', agy: 'designer' }, config = null } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-ext-'));
  const stateDir = path.join(home, '.leash');
  const dir = path.join(stateDir, 'extensions');
  fs.mkdirSync(path.join(dir, 'demo'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'demo', 'index.mjs'), DEMO);
  const options = { roles, calls: [], aborted: [] };
  const logs = [];
  const log = (...a) => { logs.push(a.join(' ')); if (process.env.EXT_DEBUG) console.error(a.join(' ')); };
  const extensions = new ExtensionHost({ extensions: await loadExtensions(config ?? { demo: options }, { dir, log }), stateDir, log });
  const hub = new Hub({ id, agentCommand: process.execPath, agentArgs: [path.join(here, 'mock-agent.mjs')], agentEnv: { ...process.env, MOCK_MCP_ACP: '', MOCK_SYSPROMPT: '', ...env },
    log, home, stateDir, extensions, promptVia, helper, remote, locks: false });
  const server = createServer({ hub, token: TOKEN, log: () => {} });
  const srv = await server.listen('127.0.0.1', 0);
  await hub.startAgent();
  const c = new Client(srv.address().port);
  await c.opened; await c.wait(m => m.op === 'ready');
  return { hub, c, home, options, logs, extensions, stateDir, done: async () => { if (process.env.EXT_DEBUG) console.error(hub.stderrTail.join('\n')); c.close(); hub.stop(); server.close(); await extensions.close(); } };
}

/** Have the mock call a tool of one of its MCP servers; resolves what it saw (setup, call, prompts it was given). */
async function extTurn(c, sessionId, line) {
  const got = c.wait(m => m.op === 'update' && m.sessionId === sessionId && m.update._meta?.mockPrompt === line, 8000, c.msgs.length);
  await c.call('session/prompt', { sessionId, prompt: [{ type: 'text', text: line }] });
  return (await got).update._meta.mockExt;
}
const textOf = call => call.result.content.map(b => b.text ?? '').join('');

test('over ACP (an agent on another computer): the extension attaches by its own rule, its skill text goes into the system prompt, its tools are the binding\'s', async () => {
  const t = await setup({ env: { MOCK_MCP_ACP: '1', MOCK_SYSPROMPT: '1' }, helper: [process.execPath, '-e', 'process.exit(1)'] });
  try {
    const ns = await t.c.call('session/new', { cwd: t.home });
    assert.deepEqual(ns.extensions, ['demo']);
    const r = await extTurn(t.c, ns.sessionId, 'ext: demo whoami {"x":1}');
    assert.equal(r.servers.length, 1);
    assert.equal(r.servers[0].type, 'acp'); assert.equal(r.servers[0].name, 'demo');
    assert.deepEqual(r.systemPrompt, { mode: 'append', content: [{ type: 'text', text: 'You are the reviewer. Only do reviewer work.' }] });
    // the skill text is in the system prompt, so not again in the MCP instructions
    assert.equal(r.setup.discover.result.instructions, undefined);
    assert.equal(r.setup.discover.result._meta['io.modelcontextprotocol/serverInfo'].title, 'Demo');
    assert.deepEqual(r.setup.list.result.tools.map(x => x.name), ['whoami', 'merge', 'wait', 'boom']);
    assert.equal(r.setup.list.result.tools[0].ignored, undefined, 'only MCP keys reach the agent');
    assert.deepEqual(r.setup.list.result.tools[1].inputSchema, { type: 'object', properties: {} }, 'a tool without a schema gets an empty one');
    assert.deepEqual(JSON.parse(textOf(r.call)), { role: 'reviewer', agentId: 'codex', sessionId: ns.sessionId, cwd: t.home, args: { x: 1 } });
    assert.equal(textOf((await extTurn(t.c, ns.sessionId, 'ext: demo merge {"number":7}')).call), 'merged #7');
    const boom = (await extTurn(t.c, ns.sessionId, 'ext: demo boom')).call;
    assert.equal(boom.result.isError, true); assert.equal(textOf(boom), 'boom failed: kaboom');
    assert.equal((await extTurn(t.c, ns.sessionId, 'ext: demo nope')).call.error.code, -32602);
    // Stop: the harness cancels its request and the tool's signal fires
    await extTurn(t.c, ns.sessionId, 'ext: demo wait giveup');
    assert.deepEqual(t.options.aborted, [ns.sessionId]);
    // a directory the extension does not want: nothing declared, nothing added to the prompt
    const skip = fs.mkdtempSync(path.join(t.home, 'x-skip'));
    fs.renameSync(skip, skip + '-skip');
    const other = await t.c.call('session/new', { cwd: skip + '-skip' });
    assert.deepEqual(other.extensions, []);
    assert.deepEqual((await extTurn(t.c, other.sessionId, 'ext: demo whoami')).servers, []);
  } finally { await t.done(); }
});

test('a reload keeps the binding with new server ids, the old ones stop working, and a later bridge remembers', async () => {
  const t = await setup({ env: { MOCK_MCP_ACP: '1', MOCK_SYSPROMPT: '1' }, helper: [process.execPath, '-e', 'process.exit(1)'] });
  try {
    const ns = await t.c.call('session/new', { cwd: t.home });
    const first = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    await t.c.call('bridge/detach', { sessionId: ns.sessionId });
    assert.deepEqual(await t.hub.closeIdleSessions(Date.now() + 3600e3), [ns.sessionId]);
    const att = await t.c.call('bridge/attach', { sessionId: ns.sessionId });
    assert.deepEqual(att.extensions, ['demo']);
    const again = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    assert.equal(again.loads, 1);
    assert.deepEqual(again.loadSystemPrompt, first.systemPrompt, 'the same skill text on load');
    assert.notEqual(again.servers[0].serverId, first.servers[0].serverId);
    assert.equal(JSON.parse(textOf(again.call)).role, 'reviewer');
    assert.equal(t.extensions.owns(first.servers[0].serverId), false);
    const stale = await extTurn(t.c, ns.sessionId, 'ext: demo whoami stale');
    assert.match(stale.call.rpcError.message, /no MCP server leash-ext-demo-/);
    const later = new ExtensionHost({ extensions: [...t.extensions.extensions.values()], stateDir: t.stateDir });
    assert.deepEqual(later.names('codex', ns.sessionId), ['demo']);
    assert.deepEqual(later.names('agy', ns.sessionId), [], 'kept per agent');
  } finally { await t.done(); }
});

test('an agent that refuses a changed skill text on load still opens the conversation', async () => {
  const t = await setup({ env: { MOCK_MCP_ACP: '1', MOCK_SYSPROMPT: '1', MOCK_SYSPROMPT_STRICT: '1' }, helper: [process.execPath, '-e', 'process.exit(1)'] });
  try {
    const ns = await t.c.call('session/new', { cwd: t.home });
    await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    const ext = t.extensions.extensions.get('demo');
    const own = ext.instructions;
    ext.instructions = b => own(b) + ' (edited)';
    await t.c.call('bridge/detach', { sessionId: ns.sessionId });
    await t.hub.closeIdleSessions(Date.now() + 3600e3);
    await t.c.call('bridge/attach', { sessionId: ns.sessionId });
    const r = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    assert.equal(r.loadSystemPrompt, null, 'loaded without it');
    assert.equal(JSON.parse(textOf(r.call)).role, 'reviewer', 'the tools are there');
    assert.ok(t.logs.some(l => /without the extensions' skill text/.test(l)));
  } finally { await t.done(); }
});

test('an agent on this computer (agy): a stdio relay it starts, the skill text in its _meta, only a key in its env', async () => {
  const t = await setup({ id: 'agy', promptVia: 'antigravity', env: { MOCK_STDIO_DISCOVER: '1' } });
  try {
    const ns = await t.c.call('session/new', { cwd: t.home });
    assert.deepEqual(ns.extensions, ['demo']);
    const r = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    const decl = r.servers[0];
    assert.equal(decl.command, process.execPath); assert.deepEqual(decl.args, [RELAY_SCRIPT]);
    assert.deepEqual(decl.env.map(e => e.name), ['LEASH_MCP_URL', 'LEASH_MCP_KEY']);
    assert.match(decl.env[0].value, /^http:\/\/127\.0\.0\.1:\d+\/mcp$/);
    assert.equal(r.meta.antigravity.systemPrompt.append, 'You are the designer. Only do designer work.');
    assert.equal(r.systemPrompt, null);
    // agy asks server/discover first (MCP 2026-07-28) and goes on from its answer, no initialize
    assert.equal(r.setup.init, null);
    assert.deepEqual(r.setup.discover.result.supportedVersions, ['2026-07-28']);
    assert.equal(r.setup.discover.result.ttlMs, 0);
    assert.equal(r.setup.discover.result.cacheScope, 'private');
    assert.equal(r.setup.discover.result.instructions, undefined);
    assert.equal(r.setup.discover.result._meta['io.modelcontextprotocol/serverInfo'].name, 'leash-demo');
    assert.deepEqual(r.setup.list.result.tools.map(x => x.name), ['whoami', 'wait', 'boom'], 'no merge for the designer');
    assert.deepEqual(JSON.parse(textOf(r.call)), { role: 'designer', agentId: 'agy', sessionId: ns.sessionId, cwd: t.home, args: {} });
    assert.equal((await extTurn(t.c, ns.sessionId, 'ext: demo merge {"number":1}')).call.error.code, -32602, 'a tool the binding does not list cannot be called');
    await extTurn(t.c, ns.sessionId, 'ext: demo wait giveup');
    assert.deepEqual(t.options.aborted, [ns.sessionId], 'notifications/cancelled reaches the tool');
    // a key the bridge does not know (it restarted): the relay says what to do
    const relay = spawn(process.execPath, [RELAY_SCRIPT], { env: { ...process.env, LEASH_MCP_URL: decl.env[0].value, LEASH_MCP_KEY: 'not-a-key' }, stdio: ['pipe', 'pipe', 'inherit'] });
    const line = new Promise(res => readline.createInterface({ input: relay.stdout }).once('line', l => res(JSON.parse(l))));
    relay.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'tools/list' }) + '\n');
    const bad = await line;
    assert.equal(bad.id, 1); assert.match(bad.error.message, /no longer knows this conversation's key/);
    relay.stdin.end();
    // a client that opens with initialize (session-ful MCP) gets the revision it asked for
    const fresh = spawn(process.execPath, [RELAY_SCRIPT], { env: { ...process.env, LEASH_MCP_URL: decl.env[0].value, LEASH_MCP_KEY: decl.env[1].value }, stdio: ['pipe', 'pipe', 'inherit'] });
    const freshLine = new Promise(res => readline.createInterface({ input: fresh.stdout }).once('line', l => res(JSON.parse(l))));
    fresh.stdin.write(JSON.stringify({ jsonrpc: '2.0', id: 'i', method: 'initialize', params: { protocolVersion: '2025-03-26', capabilities: {}, clientInfo: { name: 't', version: '0' } } }) + '\n');
    const init = await freshLine;
    assert.equal(init.result.protocolVersion, '2025-03-26'); assert.equal(init.result.serverInfo.name, 'leash-demo'); assert.deepEqual(init.result.capabilities, { tools: {} });
    fresh.stdin.end();
    // after a reload the old key no longer works either
    await t.c.call('bridge/detach', { sessionId: ns.sessionId });
    await t.hub.closeIdleSessions(Date.now() + 3600e3);
    await t.c.call('bridge/attach', { sessionId: ns.sessionId });
    const again = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    assert.notEqual(again.servers[0].env[1].value, decl.env[1].value);
    assert.equal(again.loadMeta.antigravity.systemPrompt.append, 'You are the designer. Only do designer work.');
    const res = await fetch(decl.env[0].value, { method: 'POST', headers: { authorization: 'Bearer ' + decl.env[1].value }, body: '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' });
    assert.equal(res.status, 401);
  } finally { await t.done(); }
});

test('no way into the system prompt: the skill text rides in the MCP instructions', async () => {
  const t = await setup({ id: 'agy' });
  try {
    const ns = await t.c.call('session/new', { cwd: t.home });
    const r = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    assert.equal(r.setup.init.result.instructions, 'You are the designer. Only do designer work.');
    assert.equal(r.meta, null);
  } finally { await t.done(); }
});

test('an agent on this computer that has MCP over ACP still gets the stdio relay (Codex: its MCP over ACP fails), helper or not', async () => {
  // a local Claude Code has a helper too (run here): it is not remote
  const t = await setup({ env: { MOCK_MCP_ACP: '1', MOCK_SYSPROMPT: '1' }, helper: [process.execPath, '-e', 'process.exit(1)'], remote: false });
  try {
    assert.equal(t.hub.phoneUse, true);
    const ns = await t.c.call('session/new', { cwd: t.home });
    const r = await extTurn(t.c, ns.sessionId, 'ext: demo whoami');
    assert.equal(r.servers[0].command, process.execPath);
    assert.equal(r.setup.init.result.serverInfo.name, 'leash-demo');
    assert.deepEqual(r.systemPrompt, { mode: 'append', content: [{ type: 'text', text: 'You are the reviewer. Only do reviewer work.' }] });
    assert.equal(JSON.parse(textOf(r.call)).role, 'reviewer');
  } finally { await t.done(); }
});

test('an agent on another computer without MCP over ACP gets no extension, and the log says why', async () => {
  const t = await setup({ id: 'remote', helper: [process.execPath, '-e', 'process.exit(1)'] });
  try {
    const ns = await t.c.call('session/new', { cwd: t.home });
    assert.deepEqual(ns.extensions, []);
    assert.ok(t.logs.some(l => /remote takes no MCP server from the bridge/.test(l)));
  } finally { await t.done(); }
});

test('loadExtensions leaves out what it cannot load, and says why', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-ext-load-'));
  fs.mkdirSync(path.join(dir, 'half'));
  fs.writeFileSync(path.join(dir, 'half', 'index.mjs'), 'export default () => ({ attach() {}, tools() { return []; } });');
  fs.writeFileSync(path.join(dir, 'other.mjs'), 'export function create(o) { return { attach: () => o.x, tools: () => [], call: () => "" }; }');
  const logs = [];
  const got = await loadExtensions({ 'bad name!': {}, missing: {}, half: {}, off: { enabled: false }, mine: { path: 'other.mjs', x: 1 } }, { dir, log: (...a) => logs.push(a.join(' ')) });
  assert.deepEqual(got.map(e => e.name), ['mine']);
  assert.equal(got[0].title, 'mine');
  assert.ok(logs.some(l => /"bad name!" not loaded/.test(l)));
  assert.ok(logs.some(l => /missing not loaded/.test(l)));
  assert.ok(logs.some(l => /half not loaded: it has no call\(\)/.test(l)));
  assert.ok(!logs.some(l => /\boff\b/.test(l)));
  assert.deepEqual(await loadExtensions(undefined, { dir }), []);
});
