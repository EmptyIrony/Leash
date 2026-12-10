import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import os from 'node:os';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import WebSocket from 'ws';
import { Hub } from '../src/hub.mjs';
import { Router } from '../src/router.mjs';
import { createServer } from '../src/server.mjs';
import { ExtensionHost } from '../src/extensions.mjs';
import { teamExtension, packet, standingText, AUTO_LIMIT, TEAM_HINT, MAX_STANDING } from '../src/team.mjs';

// Agents passing a thread on themselves: the "team" tools in a thread's conversations, the hand-over when the turn
// ends, and the approval after AUTO_LIMIT of them in a row. The mock calls a tool when its prompt has a line
// "ext: team <tool> <json>" (mock-agent.mjs), so a hand-over's question can carry the next agent's own call.

const here = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = 'team-auto-token';

class Client {
  constructor(port) {
    this.msgs = []; this.waiters = []; this.id = 1;
    this.ws = new WebSocket('ws://127.0.0.1:' + port + '/ws', { headers: { authorization: 'Bearer ' + TOKEN, 'x-leash-client': 'test' } });
    this.ws.on('message', d => { this.msgs.push(JSON.parse(String(d))); this.#check(); });
    this.opened = new Promise((res, rej) => { this.ws.once('open', res); this.ws.once('error', rej); });
  }
  #check() { for (const w of [...this.waiters]) { const m = this.msgs.find(w.pred); if (m) { this.waiters.splice(this.waiters.indexOf(w), 1); w.res(m); } } }
  wait(pred, ms = 8000) { return new Promise((res, rej) => { const w = { pred, res }; this.waiters.push(w); this.#check(); setTimeout(() => rej(new Error('wait timeout')), ms); }); }
  board(pred, ms = 8000) {
    const latest = () => this.msgs.findLast(m => m.op === 'team');
    return new Promise((res, rej) => {
      const w = { pred: m => m === latest() && pred(m.board), res: m => res(m.board) };
      this.waiters.push(w); this.#check();
      setTimeout(() => rej(new Error('board wait timeout; latest: ' + JSON.stringify(latest()?.board.threads.map(t => ({ holder: t.holder, auto: t.auto, approval: t.approval, next: t.next, waiting: t.waiting, entries: t.entries.map(e => e.kind + ':' + (e.agent ?? '') + ':' + String(e.text).slice(0, 50)) }))))), ms);
    });
  }
  async call(method, params) { const id = this.id++; this.ws.send(JSON.stringify({ op: 'call', id, method, params })); const m = await this.wait(x => x.op === 'result' && x.id === id); if (m.error) throw Object.assign(new Error(m.error.message), m.error); return m.result; }
  close() { this.ws.close(); }
}

async function setup({ teamFile = null, agyRemote = false, permission = '' } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-team-auto-'));
  fs.mkdirSync(path.join(home, 'game'));
  let router;
  const extensions = new ExtensionHost({ extensions: [teamExtension(() => router.team)], stateDir: path.join(home, '.leash'), log: () => {} });
  // agyRemote: Antigravity stands for an agent on another computer, which takes the team tools over ACP (MCP over ACP)
  const mk = (id, label, remote = false) => new Hub({ id, label, agentCommand: process.execPath, agentArgs: [path.join(here, 'mock-agent.mjs')], log: () => {}, home,
    agentEnv: { ...process.env, MOCK_MCP_ACP: remote ? '1' : '', MOCK_SYSPROMPT: '', MOCK_MCP_PERMISSION: permission }, extensions, locks: false, remote });
  const claude = mk('claude', 'Claude Code'), agy = mk('agy', 'Antigravity', agyRemote);
  router = new Router({ hubs: [claude, agy], teamFile });
  const server = createServer({ hub: router, token: TOKEN, log: () => {} });
  const srv = await server.listen('127.0.0.1', 0);
  await Promise.all([claude.startAgent(), agy.startAgent()]);
  const c = new Client(srv.address().port);
  await c.opened;
  await c.wait(m => m.op === 'ready');
  const userTexts = (hub, sid) => hub.sessions.get(sid).events.filter(e => e.update.sessionUpdate === 'user_message_chunk').map(e => e.update.content.text);
  return { claude, agy, router, c, home, extensions, userTexts, cwd: path.join(home, 'game'),
    done: async () => { c.close(); router.stop(); server.close(); await extensions.close(); } };
}

const thread = (b, id) => b.threads.find(t => t.id === id) ?? b.done.find(t => t.id === id);
/** A prompt line that has the agent call hand_over with these arguments. */
const pass = args => 'ext: team hand_over ' + JSON.stringify(args);
/** A chain of hand-overs: each agent's question has the next one's call, the last one says plain words. */
function chain(agents, end = 'all good') {
  let q = end;
  for (let i = agents.length - 1; i >= 0; i--) q = pass({ to: agents[i], note: 'note ' + (i + 1), question: q });
  return q;
}

test('an agent passes its thread on with hand_over: it happens when its turn ends, with its note, and the next agent is told who sent it', async () => {
  const t = await setup();
  try {
    // only a thread's conversations get the team tools
    const plain = await t.c.call('session/new', { cwd: t.cwd });
    assert.deepEqual(plain.extensions, []);

    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Menu', text: pass({ to: 'agy', note: 'Buttons are in, see menu.js', question: 'Review the press curve' }) });
    const first = t.userTexts(t.claude, th.sessions.claude)[0];
    assert.ok(first.startsWith(TEAM_HINT), 'the first prompt says how to pass it on');
    let b = await t.c.board(x => thread(x, th.id)?.holder === 'agy' && thread(x, th.id).entries.some(e => e.kind === 'agent' && e.agent === 'agy'));
    const moved = thread(b, th.id);
    assert.equal(moved.auto, 1);
    assert.equal(moved.from, 'claude');
    assert.equal(moved.borrowedFrom, null, 'the flow moved it, not you');
    assert.equal(moved.handoff, null, 'no second turn for a note');
    assert.deepEqual(moved.entries.map(e => e.kind + (e.note ? ':note' : '') + (e.auto ? ':auto' : '')), ['you', 'agent', 'agent:note', 'handoff:auto', 'agent']);
    assert.equal(moved.entries[2].text, 'Buttons are in, see menu.js');
    const given = t.userTexts(t.agy, moved.sessions.agy).at(-1);
    assert.match(given, /^\[Leash\] Claude Code handed you this work: Menu\./);
    assert.match(given, /What Claude Code wants from you: Review the press curve/);
    assert.match(given, /Claude Code's handoff note:\nButtons are in, see menu\.js/);
    assert.match(given, /pass it on with the hand_over tool/);
    // Claude Code was asked for no note: one prompt only
    assert.equal(t.userTexts(t.claude, th.sessions.claude).length, 1);
    // Antigravity ended its turn without passing it on while nobody drives the thread: it waits for you
    assert.equal(moved.waiting, true);
    // you step in: the count starts over and you drive it
    await t.c.call('team/send', { threadId: th.id, text: 'Looks fine' });
    b = await t.c.board(x => thread(x, th.id)?.entries.filter(e => e.kind === 'agent' && e.agent === 'agy').length === 2);
    assert.equal(thread(b, th.id).auto, 0);
    assert.equal(thread(b, th.id).waiting, false);
  } finally { await t.done(); }
});

test(`after ${AUTO_LIMIT} automatic hand-overs in a row the next one waits for your approval; approving lets it go and counts from zero`, async () => {
  const t = await setup();
  try {
    const agents = [];
    for (let i = 0; i <= AUTO_LIMIT; i++) agents.push(i % 2 ? 'claude' : 'agy');
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Ping', text: chain(agents) });
    let b = await t.c.board(x => thread(x, th.id)?.approval);
    let x = thread(b, th.id);
    assert.equal(x.auto, AUTO_LIMIT);
    assert.equal(x.approval.reason, 'limit');
    const asker = agents[AUTO_LIMIT - 1];
    assert.equal(x.holder, asker, 'it stays with the agent that asked');
    assert.equal(x.approval.from, asker);
    assert.equal(x.approval.to, agents[AUTO_LIMIT]);
    assert.equal(x.approval.note, 'note ' + (AUTO_LIMIT + 1));
    assert.equal(x.waiting, false, 'an approval is what it waits for');
    assert.equal(x.entries.filter(e => e.kind === 'handoff').length, AUTO_LIMIT);
    // while it waits, the holder cannot ask for another one
    const again = t.router.team.toolCall(asker, x.sessions[asker], 'hand_over', { to: agents[AUTO_LIMIT], note: 'n' });
    assert.equal(again.isError, true);

    await t.c.call('team/approve', { threadId: th.id });
    b = await t.c.board(y => { const z = thread(y, th.id); return z && !z.approval && z.holder === agents[AUTO_LIMIT] && z.waiting; });
    x = thread(b, th.id);
    assert.equal(x.auto, 0, 'the one you approved does not count');
    assert.equal(x.entries.filter(e => e.kind === 'handoff').length, AUTO_LIMIT + 1);
    assert.ok(x.entries.some(e => e.kind === 'event' && e.text === 'approved'));
    assert.match(t.userTexts(t[agents[AUTO_LIMIT]], x.sessions[agents[AUTO_LIMIT]]).at(-1), /What .+ wants from you: all good/);
  } finally { await t.done(); }
});

test('the limit is a setting; declining keeps the thread with the agent that asked and you drive it', async () => {
  const t = await setup();
  try {
    assert.equal((await t.c.call('team/settings', { autoLimit: 1 })).autoLimit, 1);
    await assert.rejects(t.c.call('team/settings', { autoLimit: -1 }), /whole number/);
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Two', text: chain(['agy', 'claude']) });
    let b = await t.c.board(x => thread(x, th.id)?.approval);
    assert.equal(b.autoLimit, 1);
    assert.equal(thread(b, th.id).holder, 'agy');
    await t.c.call('team/decline', { threadId: th.id });
    b = await t.c.board(x => !thread(x, th.id)?.approval);
    const x = thread(b, th.id);
    assert.equal(x.holder, 'agy');
    assert.equal(x.auto, 0);
    assert.equal(x.unattended, false);
    assert.equal(x.waiting, false);
    assert.deepEqual(x.entries.at(-1), { ...x.entries.at(-1), kind: 'event', text: 'declined', detail: 'Claude Code' });
    await assert.rejects(t.c.call('team/approve', { threadId: th.id }), /nothing waits/);
  } finally { await t.done(); }
});

test('standing instructions go with an agent\'s work as your words: the prompt that starts a thread and every hand-over to it, never a note request', async () => {
  const teamFile = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'leash-team-standing-')), 'team.json');
  let t = await setup({ teamFile });
  try {
    const r = await t.c.call('team/settings', { standing: { agy: '  You may merge pull requests you approved.  ' } });
    assert.deepEqual(r.standing, { agy: 'You may merge pull requests you approved.' });
    await assert.rejects(t.c.call('team/settings', { standing: { nobody: 'x' } }), /unknown agent nobody/);
    await assert.rejects(t.c.call('team/settings', { standing: { agy: 7 } }), /are text/);
    await assert.rejects(t.c.call('team/settings', { standing: { agy: 'x'.repeat(MAX_STANDING + 1) } }), /at most/);
    await assert.rejects(t.c.call('team/settings', { standing: ['agy'] }), /agentId: text/);
    assert.deepEqual(t.router.team.board().standing, { agy: 'You may merge pull requests you approved.' }, 'a refused change changes nothing');
    const agyText = standingText('You may merge pull requests you approved.');

    // Claude Code has none: its first prompt is as before; Antigravity's hand-over starts with its own
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Merge', text: pass({ to: 'agy', note: 'PR #3 is up' }) });
    assert.ok(t.userTexts(t.claude, th.sessions.claude)[0].startsWith(TEAM_HINT));
    let b = await t.c.board(x => thread(x, th.id)?.holder === 'agy' && thread(x, th.id).entries.some(e => e.kind === 'agent' && e.agent === 'agy'));
    const given = t.userTexts(t.agy, thread(b, th.id).sessions.agy).at(-1);
    assert.ok(given.startsWith(agyText + '\n\n[Leash] Claude Code handed you this work: Merge.'), given);
    // what you say in the thread yourself goes as it is
    await t.c.call('team/send', { threadId: th.id, text: 'Go on' });
    await t.c.board(x => thread(x, th.id)?.entries.filter(e => e.kind === 'agent' && e.agent === 'agy').length === 2);
    assert.equal(t.userTexts(t.agy, thread(b, th.id).sessions.agy).at(-1), 'Go on');

    // a thread that starts with Antigravity: after a schedule's preface, before the hint and your words
    await t.c.call('team/settings', { standing: { claude: 'Push branches, never main.' } });
    const { thread: th2 } = await t.c.call('team/start', { agent: 'agy', cwd: t.cwd, title: 'Two', text: 'Review #4' });
    const first = t.userTexts(t.agy, th2.sessions.agy)[0];
    assert.equal(first, [agyText, TEAM_HINT, 'Review #4'].join('\n\n'));
    // you hand it to Claude Code: its note request has no standing instructions, the hand-over has Claude Code's own
    await t.c.board(x => thread(x, th2.id) && !thread(x, th2.id).running);
    await t.c.call('team/handOver', { threadId: th2.id, to: 'claude', question: 'Fix it' });
    b = await t.c.board(x => thread(x, th2.id)?.holder === 'claude' && thread(x, th2.id).sessions.claude);
    const asked = t.userTexts(t.agy, th2.sessions.agy).at(-1);
    assert.match(asked, /^\[Leash\] The user is handing this work over to Claude Code/);
    const toClaude = t.userTexts(t.claude, thread(b, th2.id).sessions.claude).at(-1);
    assert.ok(toClaude.startsWith(standingText('Push branches, never main.') + '\n\n[Leash] The user handed you this work from Antigravity'), toClaude);

    // empty text removes them
    assert.deepEqual((await t.c.call('team/settings', { standing: { claude: '' } })).standing, { agy: 'You may merge pull requests you approved.' });
    t.router.team.saveNow();
  } finally { await t.done(); }
  // kept across restarts
  t = await setup({ teamFile });
  try { assert.deepEqual(t.router.team.board().standing, { agy: 'You may merge pull requests you approved.' }); }
  finally { await t.done(); }
});

test('finish marks the thread done when the turn ends', async () => {
  const t = await setup();
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Fin', text: 'ext: team finish {"summary":"merged #12"}' });
    const b = await t.c.board(x => x.done.some(y => y.id === th.id));
    const x = thread(b, th.id);
    assert.ok(x.doneAt);
    assert.deepEqual(x.entries.at(-1), { ...x.entries.at(-1), kind: 'event', agent: 'claude', text: 'finished', detail: 'merged #12' });
    assert.equal(b.doneToday, 1);
  } finally { await t.done(); }
});

test('a turn you stop drops the hand-over it asked for', async () => {
  const t = await setup();
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Stop', text: pass({ to: 'agy', note: 'n' }) + ' slow' });
    await t.c.board(x => thread(x, th.id)?.next?.to === 'agy');
    await t.c.call('session/cancel', { sessionId: th.sessions.claude });
    const b = await t.c.board(x => thread(x, th.id)?.entries.some(e => /did not happen/.test(e.text ?? '')));
    const x = thread(b, th.id);
    assert.equal(x.holder, 'claude');
    assert.equal(x.next, null);
    assert.equal(x.auto, 0);
  } finally { await t.done(); }
});

test('only the conversation that holds the thread can pass it on', async () => {
  const t = await setup();
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Who', text: pass({ to: 'agy', note: 'n' }) });
    const b = await t.c.board(x => thread(x, th.id)?.holder === 'agy' && thread(x, th.id).sessions.agy && !thread(x, th.id).running);
    const x = thread(b, th.id);
    const team = t.router.team;
    assert.match(team.toolCall('claude', x.sessions.claude, 'hand_over', { to: 'agy', note: 'n' }).content[0].text, /Antigravity holds this thread now/);
    assert.match(team.toolCall('claude', 'not-a-thread', 'hand_over', { to: 'agy', note: 'n' }).content[0].text, /not in a Leash thread/);
    assert.match(team.toolCall('agy', x.sessions.agy, 'hand_over', { to: 'codex', note: 'n' }).content[0].text, /No agent "codex"/);
    assert.match(team.toolCall('agy', x.sessions.agy, 'hand_over', { to: 'claude', note: ' ' }).content[0].text, /Write a handoff note/);
    // by label works too, and to itself is a fresh conversation
    assert.match(team.toolCall('agy', x.sessions.agy, 'hand_over', { to: 'Claude Code', note: 'n' }), /goes to Claude Code when this turn ends/);
    assert.match(team.toolCall('agy', x.sessions.agy, 'hand_over', { to: 'agy', note: 'n' }), /a fresh conversation/);
    // the tools tell who is on the team
    const defs = team.toolDefs('agy');
    assert.deepEqual(defs.map(d => d.name), ['hand_over', 'finish']);
    assert.deepEqual(defs[0].inputSchema.properties.to.enum, ['claude', 'agy']);
    assert.match(defs[0].description, /agy \(Antigravity; you: a fresh conversation of yours\)/);
  } finally { await t.done(); }
});

test('a hand-over that waits for you is kept across restarts; the limit too', async () => {
  const teamFile = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'leash-team-auto-file-')), 'team.json');
  let t = await setup({ teamFile });
  let id;
  try {
    await t.c.call('team/settings', { autoLimit: 0 });
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Keep', text: pass({ to: 'agy', note: 'kept note' }) });
    id = th.id;
    await t.c.board(x => thread(x, th.id)?.approval?.reason === 'limit');
    t.router.team.saveNow();
  } finally { await t.done(); }
  t = await setup({ teamFile });
  try {
    const b = t.router.team.board();
    assert.equal(b.autoLimit, 0);
    assert.equal(thread(b, id).approval.note, 'kept note');
    // the old conversations get the team tools when they load next
    assert.deepEqual(t.extensions.names('claude', thread(b, id).sessions.claude), ['team']);
  } finally { await t.done(); }
});

test('an agent on another computer: the first hand-over to it waits for its folder, then it passes the thread back over ACP, and the folder is remembered', async () => {
  const t = await setup({ agyRemote: true });
  try {
    const there = path.join(t.home, 'remote-game');
    fs.mkdirSync(there);
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Far', text: pass({ to: 'agy', note: 'pushed branch menu', question: pass({ to: 'claude', note: 'reviewed', question: 'thanks' }) }) });
    let b = await t.c.board(x => thread(x, th.id)?.approval);
    assert.equal(thread(b, th.id).approval.reason, 'folder');
    assert.equal(thread(b, th.id).holder, 'claude');
    await assert.rejects(t.c.call('team/approve', { threadId: th.id }), e => e.code === -32047);
    await t.c.call('team/approve', { threadId: th.id, cwd: there });
    // Antigravity takes it in that folder, and passes it back with its own tool call over ACP
    b = await t.c.board(x => { const y = thread(x, th.id); return y?.holder === 'claude' && y.entries.some(e => e.kind === 'handoff' && e.from === 'agy'); });
    const x = thread(b, th.id);
    assert.equal(x.cwds.agy, there);
    assert.equal(x.auto, 1, 'the approved one does not count, the one back does');
    assert.match(t.userTexts(t.agy, x.sessions.agy).at(-1), /works on another computer: fetch the branch/);
    assert.deepEqual(t.extensions.names('agy', x.sessions.agy), ['team']);
    // a new thread in the same folder: the folder there is known now, so no approval
    const { thread: th2 } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Far 2', text: pass({ to: 'agy', note: 'n' }) });
    b = await t.c.board(y => thread(y, th2.id)?.holder === 'agy' && thread(y, th2.id).sessions.agy);
    assert.equal(thread(b, th2.id).approval, null);
    assert.equal(thread(b, th2.id).cwds.agy, there);
  } finally { await t.done(); }
});

test('given work and left to it, an agent that ends its turn without passing it on waits for you; talking in the thread does not', async () => {
  const t = await setup();
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Plain', text: 'Look at the menu' });
    let b = await t.c.board(x => thread(x, th.id)?.waiting);
    assert.equal(thread(b, th.id).holder, 'claude');
    assert.equal(t.router.team.board().threads.length, 1);
    await t.c.call('team/send', { threadId: th.id, text: 'And the footer' });
    b = await t.c.board(x => thread(x, th.id)?.entries.filter(e => e.kind === 'agent').length === 2);
    assert.equal(thread(b, th.id).waiting, false);
  } finally { await t.done(); }
});

for (const permission of ['agy', 'claude']) test(`hand_over and finish pass without an Allow tap when the harness asks permission for MCP tools (${permission}'s naming); other tools still ask`, async () => {
  const t = await setup({ permission });
  try {
    const requests = () => t.c.msgs.filter(m => m.op === 'request');
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.cwd, title: 'Plan', text: pass({ to: 'agy', note: 'plan done', question: 'ext: team finish {"summary":"built"}' }) });
    const b = await t.c.board(x => thread(x, th.id)?.doneAt);
    const x = thread(b, th.id);
    assert.deepEqual(x.entries.filter(e => e.kind === 'handoff').map(e => e.from + '>' + e.to), ['claude>agy']);
    assert.ok(x.entries.some(e => e.kind === 'event' && e.text === 'finished'));
    assert.deepEqual(requests(), [], 'no permission request reached the clients');
    // anything else in the same conversation still asks
    t.c.call('session/prompt', { sessionId: x.sessions.agy, prompt: [{ type: 'text', text: 'edit please' }] }).catch(() => {});
    const req = await t.c.wait(m => m.op === 'request' && m.sessionId === x.sessions.agy);
    assert.equal(req.params.toolCall.title, 'Edit README.md');
  } finally { await t.done(); }
});

test('packet: an agent\'s hand-over says who sent it and how to pass it on', () => {
  const p = packet({ title: 'T', from: 'Codex', note: 'N', question: 'Fix it', back: true, auto: true, tools: true });
  assert.match(p, /^\[Leash\] Codex worked on this after you, and hands it back to you: T\./);
  assert.match(p, /What Codex wants from you: Fix it/);
  assert.match(p, /hand_over tool/);
  assert.doesNotMatch(packet({ title: 'T', from: 'Codex', note: 'N', question: '', back: false }), /hand_over/);
  assert.match(packet({ title: 'T', from: 'Codex', note: 'N', question: 'Q', back: false, self: true, auto: true }), /^\[Leash\] You passed this work on to a fresh conversation of yours/);
});
