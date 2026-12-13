// Phone Use: the "phone" MCP server the bridge serves to the agent, with Swipt behind a Leash that relays (phone.mjs).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import os from 'node:os';
import fs from 'node:fs';
import http from 'node:http';
import { fileURLToPath } from 'node:url';
import WebSocket from 'ws';
import { Hub } from '../src/hub.mjs';
import { createServer } from '../src/server.mjs';
import { PhoneUse, PhoneError, SwiptClient, mcpAnswer, FALLBACK_TOOLS, apiDigest } from '../src/phone.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = 'test-token-123';
const SWIPT_TOKEN = 'swipt-secret';

/** Swipt's MCP endpoint as far as the bridge uses it: sessions, a bearer token, answers as JSON or as an event stream. */
async function fakeSwipt() {
  const state = { inits: 0, sessions: new Set(), calls: [], seen: [], hanging: new Map() };
  const sse = (res, messages, headers = {}) => { res.writeHead(200, { 'content-type': 'text/event-stream', ...headers }); res.end(messages.map(m => 'event: message\ndata: ' + JSON.stringify(m) + '\n\n').join('')); };
  const srv = http.createServer(async (req, res) => {
    let body = ''; for await (const c of req) body += c;
    if (req.url !== '/mcp' || req.method !== 'POST') { res.writeHead(404); res.end(); return; }
    if (req.headers.authorization !== 'Bearer ' + SWIPT_TOKEN) { res.writeHead(401, { 'www-authenticate': 'Basic realm="swipt"' }); res.end('Unauthorized\n'); return; }
    const m = JSON.parse(body);
    const sid = req.headers['mcp-session-id'];
    state.seen.push({ method: m.method, sid: sid ?? null, version: req.headers['mcp-protocol-version'] ?? null });
    if (m.method === 'initialize') {
      const id = 'swipt-session-' + (++state.inits); state.sessions.add(id);
      return sse(res, [{ jsonrpc: '2.0', id: m.id, result: { protocolVersion: '2025-06-18', capabilities: { tools: {} }, serverInfo: { name: 'swipt', version: 'fake' } } }], { 'mcp-session-id': id });
    }
    if (!state.sessions.has(sid)) { res.writeHead(404); res.end('session not found\n'); return; }
    if (m.method === 'notifications/initialized') { res.writeHead(202); res.end(); return; }
    if (m.method === 'notifications/cancelled') {
      // the script ends, and the call it belonged to is answered
      const waiting = state.hanging.get(m.params.requestId); state.hanging.delete(m.params.requestId);
      if (waiting) sse(waiting, [{ jsonrpc: '2.0', id: m.params.requestId, result: { content: [{ type: 'text', text: 'the call was cancelled' }], isError: true } }]);
      res.writeHead(202); res.end(); return;
    }
    if (m.method === 'tools/list') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ jsonrpc: '2.0', id: m.id, result: { tools: [
        { name: 'js', title: 'Control the device', description: 'Run JavaScript on the fake device', inputSchema: { type: 'object', properties: { code: { type: 'string' }, timeoutMs: { type: 'number' } }, required: ['code'] }, _meta: { 'anthropic/alwaysLoad': true }, execution: { taskSupport: 'optional' } },
        { name: 'js_api', description: 'declarations', inputSchema: { type: 'object' }, annotations: { readOnlyHint: true } },
      ] } }));
      return;
    }
    if (m.method === 'tools/call') {
      const code = String(m.params.arguments?.code ?? '');
      state.calls.push({ sid, name: m.params.name, code });
      if (code.includes('hang')) { state.hanging.set(m.id, res); return; }   // a script that never ends by itself
      const result = code.includes('boom') ? { content: [{ type: 'text', text: 'ReferenceError: boom' }], isError: true }
        : code.includes('shot') ? { content: [{ type: 'image', data: 'aW1hZ2U=', mimeType: 'image/png' }, { type: 'text', text: 'done' }] }
        : { content: [{ type: 'text', text: 'ran ' + code + ' in ' + sid }] };
      // a progress notification first, as for a long script
      return sse(res, [{ jsonrpc: '2.0', method: 'notifications/progress', params: { progressToken: 1, progress: 1 } }, { jsonrpc: '2.0', id: m.id, result }]);
    }
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify({ jsonrpc: '2.0', id: m.id, error: { code: -32601, message: 'Method not found' } }));
  });
  await new Promise(r => srv.listen(0, '127.0.0.1', r));
  return { state, url: 'http://127.0.0.1:' + srv.address().port + '/mcp', close: () => { srv.closeAllConnections?.(); srv.close(); } };
}

class Client {
  constructor(port) {
    this.msgs = []; this.waiters = []; this.id = 1;
    this.ws = new WebSocket('ws://127.0.0.1:' + port + '/ws', { headers: { authorization: 'Bearer ' + TOKEN, 'x-leash-client': 'test' } });
    this.ws.on('message', d => { const m = JSON.parse(String(d)); this.msgs.push(m); this.onFrame?.(m); this.#check(); });
    this.opened = new Promise((res, rej) => { this.ws.once('open', res); this.ws.once('error', rej); });
  }
  #check() { for (const w of [...this.waiters]) { const i = this.msgs.findIndex(w.pred); if (i >= 0) { this.waiters.splice(this.waiters.indexOf(w), 1); w.res(this.msgs[i]); } } }
  wait(pred, ms = 3000) { return new Promise((res, rej) => { const timer = setTimeout(() => rej(new Error('wait timeout')), ms); const w = { pred, res: m => { clearTimeout(timer); res(m); } }; this.waiters.push(w); this.#check(); }); }
  send(m) { this.ws.send(JSON.stringify(m)); }
  async call(method, params) { const id = this.id++; this.send({ op: 'call', id, method, params }); const m = await this.wait(x => x.op === 'result' && x.id === id, 5000); if (m.error) throw Object.assign(new Error(m.error.message), m.error); return m.result; }
  close() { this.ws.close(); }
  /** What Leash on the iPhone does: say Swipt is reachable, and POST what the bridge hands over, adding its own token. */
  relay(url, token = SWIPT_TOKEN) {
    this.posts = [];
    this.onFrame = async m => {
      if (m.op !== 'phone_request') return;
      this.posts.push(m);
      if (this.mute) return;
      try {
        const res = await fetch(url, { method: 'POST', headers: { ...m.headers, authorization: 'Bearer ' + token }, body: m.body });
        this.send({ op: 'phone_response', id: m.id, status: res.status, headers: { 'Content-Type': res.headers.get('content-type') ?? '', ...(res.headers.get('mcp-session-id') ? { 'Mcp-Session-Id': res.headers.get('mcp-session-id') } : {}) }, body: await res.text() });
      } catch (e) { this.send({ op: 'phone_response', id: m.id, error: e.cause?.code ?? e.message }); }
    };
    this.send({ op: 'phone', available: true });
  }
}

async function setup({ acp = true } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-phone-'));
  const hub = new Hub({ agentCommand: process.execPath, agentArgs: [path.join(here, 'mock-agent.mjs')], agentEnv: { ...process.env, MOCK_MCP_ACP: acp ? '1' : '' }, log: () => {}, home, stateDir: path.join(home, '.leash') });
  const server = createServer({ hub, token: TOKEN, log: () => {} });
  const srv = await server.listen('127.0.0.1', 0);
  await hub.startAgent();
  return { hub, port: srv.address().port, home, done: () => { hub.stop(); server.close(); } };
}

/** Prompt the mock to call js with the code (a different one each turn) and return what its "phone" server told it. */
async function phoneTurn(c, sessionId, code, extra = '') {
  const got = c.wait(m => m.op === 'update' && m.sessionId === sessionId && m.update._meta?.mockPrompt === extra + 'phone: ' + code, 8000);
  await c.call('session/prompt', { sessionId, prompt: [{ type: 'text', text: extra + 'phone: ' + code }] });
  return (await got).update._meta.mockMcp;
}
const textOf = call => call.result.content.map(b => b.text ?? '').join('');
const settle = () => new Promise(r => setTimeout(r, 30));
async function until(cond, ms = 3000) { for (const end = Date.now() + ms; !cond(); await settle()) if (Date.now() > end) throw new Error('until timeout'); }

test('js_api answers what operating the phone needs first, the rest by module', () => {
  const full = [
    'declare const input: typeof import("@swipt/api/ios/input");\ndeclare function show(i: unknown): void;\n',
    'declare module "@swipt/api" {\n  export type Point = [x: number, y: number];\n}\n',
    'declare module "@swipt/api/image" {\n  export interface RasterImage {}\n}\n',
    'declare module "@swipt/api/ios/accessibility" {\n  export function find(): void;\n}\n',
    'declare module "@swipt/api/ios/input" {\n  export function tap(): void;\n}\n',
    'declare module "@swipt/api/ios/app-intents" {\n  export function run(): void;\n}\n',
    'declare namespace Web {\n  interface AbortController {}\n}\ndeclare function setTimeout(h: () => void): number;\n',
  ].join('\n');
  const first = apiDigest(full);
  for (const s of ['declare function show', 'type Point', 'function find', 'function tap', 'in points']) assert.ok(first.includes(s), s);
  for (const s of ['interface AbortController', 'function run', 'interface RasterImage']) assert.ok(!first.includes(s), s);
  assert.match(first, /@swipt\/api\/image \(\d+ KB\)/); assert.match(first, /\n\/\/ {3}web /);
  const some = apiDigest(full, ['image', 'ios/app-intents', 'web', 'nope']);
  for (const s of ['interface RasterImage', 'function run', 'interface AbortController', 'declare function setTimeout', 'Not a module: nope']) assert.ok(some.includes(s), s);
  assert.ok(!some.includes('function tap'));
  assert.equal(apiDigest(full, ['all']), full);
  assert.equal(apiDigest('declare const x: number;'), 'declare const x: number;');
});

test('mcpAnswer finds the answer in JSON and in an event stream, past notifications and other ids', () => {
  const answer = { jsonrpc: '2.0', id: 7, result: { ok: true } };
  assert.deepEqual(mcpAnswer('application/json', JSON.stringify(answer), 7), answer);
  assert.equal(mcpAnswer('application/json', JSON.stringify(answer), 8), null);
  assert.equal(mcpAnswer('application/json; charset=utf-8', 'not json', 7), null);
  const stream = ': keepalive\r\n\r\nevent: message\r\ndata: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}\r\n\r\nevent: message\ndata: ' + JSON.stringify(answer) + '\n\n';
  assert.deepEqual(mcpAnswer('text/event-stream', stream, 7), answer);
  assert.equal(mcpAnswer('text/event-stream', stream, 9), null);
  assert.deepEqual(mcpAnswer('application/json', JSON.stringify({ jsonrpc: '2.0', id: 7, error: { code: -1, message: 'x' } }), 7).error.code, -1);
});

test('a conversation with Phone Use: the agent lists Swipt\'s tools and runs js on the phone through Leash', async () => {
  const swipt = await fakeSwipt();
  const t = await setup();
  const phone = new Client(t.port), mac = new Client(t.port);
  try {
    await phone.opened; await mac.opened;
    const ready = await phone.wait(m => m.op === 'ready');
    assert.equal(ready.agent.info.agentCapabilities.mcpCapabilities.acp, true);
    assert.equal(t.hub.agentSummary().phoneUse, true);
    phone.relay(swipt.url); await settle();

    const ns = await phone.call('session/new', { cwd: t.home, phoneUse: true });
    assert.equal(ns.phoneUse, true);
    const mcp = await phoneTurn(phone, ns.sessionId, '6 * 7');
    // what the agent was given: one acp server, and nothing of ours besides (no phoneUse flag reached it)
    assert.equal(mcp.servers.length, 1);
    assert.equal(mcp.servers[0].type, 'acp'); assert.equal(mcp.servers[0].name, 'phone'); assert.match(mcp.servers[0].serverId, /^leash-phone-/);
    // the harness's setup: discovery answered by the bridge, the tool list by Swipt
    const d = mcp.setup.discover.result;
    assert.equal(d.resultType, 'complete'); assert.deepEqual(d.supportedVersions, ['2026-07-28']); assert.deepEqual(d.capabilities, { tools: {} });
    assert.equal(d.ttlMs, 0); assert.equal(d.cacheScope, 'private');
    assert.equal(d._meta['io.modelcontextprotocol/serverInfo'].name, 'leash-phone');
    assert.match(d.instructions, /Never operate Leash itself/);
    const tools = mcp.setup.list.result.tools;
    assert.deepEqual(tools.map(x => x.name), ['js', 'js_api']);
    assert.equal(tools[1].inputSchema.properties.modules.type, 'array');   // js_api takes modules here, not in Swipt
    assert.equal(tools[0].description, 'Run JavaScript on the fake device');
    assert.equal(tools[0].execution, undefined, 'only the fields of a tool definition pass');
    // the call ran in Swipt, in the MCP session the bridge opened for this conversation
    assert.equal(mcp.call.result.resultType, 'complete'); assert.equal(mcp.call.result.isError, false);
    assert.equal(textOf(mcp.call), 'ran 6 * 7 in swipt-session-1');
    assert.deepEqual(swipt.state.seen.map(x => x.method), ['initialize', 'notifications/initialized', 'tools/list', 'tools/call']);
    assert.deepEqual(swipt.state.seen.slice(1).map(x => [x.sid, x.version]), Array(3).fill(['swipt-session-1', '2025-06-18']));
    // the phone was handed bodies and MCP headers only; the token is its own; the Mac got none of it
    assert.ok(phone.posts.every(p => !JSON.stringify(p).includes(SWIPT_TOKEN) && !('authorization' in p.headers)));
    assert.deepEqual(Object.keys(phone.posts.at(-1).headers).sort(), ['accept', 'content-type', 'mcp-protocol-version', 'mcp-session-id']);
    assert.ok(!mac.msgs.some(m => m.op === 'phone_request'));
    // a script's error and a picture come back as Swipt gave them
    const boom = await phoneTurn(phone, ns.sessionId, 'boom()');
    assert.equal(boom.call.result.isError, true); assert.equal(textOf(boom.call), 'ReferenceError: boom');
    const shot = await phoneTurn(phone, ns.sessionId, 'shot()');
    // (this test reads the agent's copy through an update, where the bridge files picture bytes under a reference)
    assert.deepEqual(shot.call.result.content.map(b => [b.type, b.mimeType ?? b.text]), [['image', 'image/png'], ['text', 'done']]);
    // an unknown tool is the agent's mistake (an MCP error), a server it never declared a failure of the binding
    assert.equal((await phoneTurn(phone, ns.sessionId, 'a', 'strangetool ')).call.error.code, -32602);
    assert.equal((await phoneTurn(phone, ns.sessionId, 'b', 'strayserver ')).call.rpcError.code, -33001);
    // Stop: the agent cancels its request, the script on the phone is ended, and Swipt's word on it is the result
    const stopped = await phoneTurn(phone, ns.sessionId, 'hang forever', 'giveup ');
    assert.equal(stopped.call.result.isError, true); assert.equal(textOf(stopped.call), 'the call was cancelled');
    assert.equal(swipt.state.seen.at(-1).method, 'notifications/cancelled');
    assert.equal(t.hub.mcpCalls.size, 0);
    // the conversation says so, here and on other devices
    assert.equal((await mac.call('bridge/attach', { sessionId: ns.sessionId })).phoneUse, true);
    const plain = await mac.call('session/new', { cwd: t.home });
    assert.equal(plain.phoneUse, false);
    assert.equal((await mac.call('bridge/attach', { sessionId: plain.sessionId })).phoneUse, false);
  } finally { phone.close(); mac.close(); t.done(); swipt.close(); }
});

test('Phone Use survives a reload of the conversation and a restart of the bridge; Swipt ending its session is ridden out', async () => {
  const swipt = await fakeSwipt();
  const t = await setup();
  const phone = new Client(t.port);
  try {
    await phone.opened; await phone.wait(m => m.op === 'ready');
    phone.relay(swipt.url); await settle();
    const ns = await phone.call('session/new', { cwd: t.home, phoneUse: true });
    const first = await phoneTurn(phone, ns.sessionId, 'one');
    // closed for sitting idle, then opened again: session/load declares the same server
    await phone.call('bridge/detach', { sessionId: ns.sessionId });
    assert.deepEqual(await t.hub.closeIdleSessions(Date.now() + 3600e3), [ns.sessionId]);
    await phone.call('bridge/attach', { sessionId: ns.sessionId });
    const again = await phoneTurn(phone, ns.sessionId, 'two');
    assert.equal(again.connects, 2, 'the agent set the session up twice');
    assert.deepEqual(again.servers, first.servers);
    assert.equal(textOf(again.call), 'ran two in swipt-session-1');
    // Swipt forgot the session (idle for an hour, or restarted): a new one, and the call goes through
    swipt.state.sessions.clear();
    assert.equal(textOf((await phoneTurn(phone, ns.sessionId, 'three')).call), 'ran three in swipt-session-2');
    // a bridge started later knows which conversations have the phone
    const file = path.join(t.home, '.leash', 'phone-use-agy.json');
    assert.deepEqual(Object.keys(JSON.parse(fs.readFileSync(file, 'utf8')).sessions), [ns.sessionId]);
    const later = new PhoneUse({ clients: new Set(), stateFile: file });
    assert.equal(later.has(ns.sessionId), true);
    assert.deepEqual(later.declarations(ns.sessionId), first.servers);
    assert.deepEqual(later.declarations('some-other-session'), []);
  } finally { phone.close(); t.done(); swipt.close(); }
});

test('a phone that cannot be used is a tool result the model reads, and the tools stay listed', async () => {
  const swipt = await fakeSwipt();
  const t = await setup();
  const phone = new Client(t.port);
  try {
    await phone.opened; await phone.wait(m => m.op === 'ready');
    // no Leash with Phone Use is connected: the harness still gets its tool list (the built-in copy)
    const ns = await phone.call('session/new', { cwd: t.home, phoneUse: true });
    const none = await phoneTurn(phone, ns.sessionId, 'nobody');
    assert.deepEqual(none.setup.list.result.tools.map(x => x.name), FALLBACK_TOOLS.map(x => x.name));
    assert.equal(none.call.result.isError, true);
    assert.match(textOf(none.call), /Leash is not connected on an iPhone with Phone Use set up/);
    // Swipt refuses the token Leash has
    phone.relay(swipt.url, 'wrong-token'); await settle();
    assert.match(textOf((await phoneTurn(phone, ns.sessionId, 'token')).call), /Swipt refused the token/);
    // Leash cannot reach Swipt at all (not running, VPN off)
    phone.relay('http://127.0.0.1:9/mcp'); await settle();
    const refused = await phoneTurn(phone, ns.sessionId, 'refused');
    assert.equal(refused.call.result.isError, true);
    assert.match(textOf(refused.call), /Leash could not reach Swipt on the phone \(.+\)\. Swipt has to be running/, 'with what the phone said went wrong');
    // back: the same conversation works, nothing had to be reloaded
    phone.relay(swipt.url); await settle();
    assert.equal(textOf((await phoneTurn(phone, ns.sessionId, 'ok')).call), 'ran ok in swipt-session-1');
    // Leash goes away in the middle of a call (iOS suspended it)
    phone.send({ op: 'call', id: 9999, method: 'session/prompt', params: { sessionId: ns.sessionId, prompt: [{ type: 'text', text: 'phone: hang' }] } });
    await until(() => swipt.state.calls.some(c => c.code === 'hang'));
    const watcher = new Client(t.port); await watcher.opened;
    await watcher.call('bridge/attach', { sessionId: ns.sessionId });
    const seen = watcher.wait(m => m.op === 'update' && m.update._meta?.mockPrompt === 'phone: hang', 8000);
    phone.close();
    assert.match(textOf((await seen).update._meta.mockMcp.call), /Leash lost its connection to the bridge during the call/);
    // Leash turned Phone Use off in its Settings
    watcher.relay(swipt.url); await settle();
    watcher.send({ op: 'phone', available: false }); await settle();
    assert.match(textOf((await phoneTurn(watcher, ns.sessionId, 'off')).call), /Leash is not connected on an iPhone with Phone Use set up/);
    watcher.close();
  } finally { phone.close(); t.done(); swipt.close(); }
});

test('an agent without MCP over ACP: Phone Use is refused, and nothing is declared to it', async () => {
  const t = await setup({ acp: false });
  const c = new Client(t.port);
  try {
    await c.opened; await c.wait(m => m.op === 'ready');
    assert.equal(t.hub.agentSummary().phoneUse, false);
    await assert.rejects(c.call('session/new', { cwd: t.home, phoneUse: true }), e => e.code === -32601 && /no MCP over ACP/.test(e.message));
    const ns = await c.call('session/new', { cwd: t.home });
    assert.equal(ns.phoneUse, false);
    assert.deepEqual(t.hub.withSessionMeta({ mcpServers: [] }).mcpServers, []);
  } finally { c.close(); t.done(); }
});

test('SwiptClient: one handshake for requests that start together; a time limit is a PhoneError', async () => {
  const swipt = await fakeSwipt();
  try {
    const post = async ({ body, headers }, timeoutMs) => {
      const res = await fetch(swipt.url, { method: 'POST', headers: { ...headers, authorization: 'Bearer ' + SWIPT_TOKEN }, body, signal: AbortSignal.timeout(timeoutMs) })
        .catch(() => { throw new PhoneError('timeout', timeoutMs + ' ms'); });
      return { status: res.status, headers: Object.fromEntries(res.headers), body: await res.text() };
    };
    const c = new SwiptClient({ post });
    const [a, b] = await Promise.all([c.request('tools/list', {}), c.request('tools/call', { name: 'js', arguments: { code: 'p' } })]);
    assert.equal(a.tools.length, 2); assert.equal(b.content[0].text, 'ran p in swipt-session-1');
    assert.equal(swipt.state.inits, 1);
    await assert.rejects(c.request('tools/call', { name: 'js', arguments: { code: 'hang' } }, { timeoutMs: 150 }), e => e instanceof PhoneError && e.kind === 'timeout');
    await assert.rejects(c.request('nope/nothing', {}), e => e instanceof PhoneError && e.kind === 'protocol' && /Method not found/.test(e.message));
    // Swipt answers only to a Host it knows (403): the text names the fix
    const refused = new SwiptClient({ post: async () => ({ status: 403, headers: { 'content-type': 'text/plain' }, body: 'Forbidden: invalid Host header "example:1"\n' }) });
    await assert.rejects(refused.request('tools/list', {}), e => e.kind === 'refused' && /invalid Host header/.test(e.detail) && /127\.0\.0\.1/.test(e.text()));
    // already cancelled: nothing is sent
    const gone = new AbortController(); gone.abort();
    const calls = swipt.state.calls.length;
    await assert.rejects(c.request('tools/call', { name: 'js', arguments: { code: 'never' } }, { signal: gone.signal }), e => e.kind === 'cancelled');
    assert.equal(swipt.state.calls.length, calls);
  } finally { swipt.close(); }
});
