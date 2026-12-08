import { test } from 'node:test';
import assert from 'node:assert/strict';
import path from 'node:path';
import os from 'node:os';
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { EventEmitter } from 'node:events';
import WebSocket from 'ws';
import { Hub } from '../src/hub.mjs';
import { Router } from '../src/router.mjs';
import { createServer } from '../src/server.mjs';
import { Team, turnSummary, noteRequest, packet, TEAM_CLIENT } from '../src/team.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const TOKEN = 'team-token';

class Client {
  constructor(port) {
    this.msgs = []; this.waiters = []; this.id = 1;
    this.ws = new WebSocket('ws://127.0.0.1:' + port + '/ws', { headers: { authorization: 'Bearer ' + TOKEN, 'x-leash-client': 'test' } });
    this.ws.on('message', d => { this.msgs.push(JSON.parse(String(d))); this.#check(); });
    this.opened = new Promise((res, rej) => { this.ws.once('open', res); this.ws.once('error', rej); });
  }
  #check() { for (const w of [...this.waiters]) { const m = this.msgs.find(w.pred); if (m) { this.waiters.splice(this.waiters.indexOf(w), 1); w.res(m); } } }
  wait(pred, ms = 5000) { return new Promise((res, rej) => { const w = { pred, res }; this.waiters.push(w); this.#check(); setTimeout(() => rej(new Error('wait timeout')), ms); }); }
  /** the board once the predicate holds for the latest one */
  board(pred, ms = 5000) {
    const latest = () => this.msgs.findLast(m => m.op === 'team');
    return new Promise((res, rej) => {
      const w = { pred: m => m === latest() && pred(m.board), res: m => res(m.board) };
      this.waiters.push(w); this.#check();
      setTimeout(() => rej(new Error('board wait timeout; latest: ' + JSON.stringify(latest()?.board.threads.map(t => ({ holder: t.holder, handoff: t.handoff, sessions: t.sessions, entries: t.entries.map(e => e.kind + ':' + (e.agent ?? '') + ':' + String(e.text).slice(0, 40)) }))))), ms);
    });
  }
  async call(method, params) { const id = this.id++; this.ws.send(JSON.stringify({ op: 'call', id, method, params })); const m = await this.wait(x => x.op === 'result' && x.id === id); if (m.error) throw Object.assign(new Error(m.error.message), m.error); return m.result; }
  reply(key, result) { this.ws.send(JSON.stringify({ op: 'reply', key, result })); }
  close() { this.ws.close(); }
}

async function setup({ agyRemote = false, steering = false, teamFile = null } = {}) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-team-'));
  fs.mkdirSync(path.join(home, 'game'));
  const mk = (id, label, extra = {}) => new Hub({ id, label, agentCommand: process.execPath, agentArgs: [path.join(here, 'mock-agent.mjs')], log: () => {}, home,
    agentEnv: { ...process.env, ...(steering ? { MOCK_STEERING: '1' } : {}) }, ...extra });
  const claude = mk('claude', 'Claude Code'), agy = mk('agy', 'Antigravity', { remote: agyRemote });
  const router = new Router({ hubs: [claude, agy], teamFile });
  const server = createServer({ hub: router, token: TOKEN, log: () => {} });
  const srv = await server.listen('127.0.0.1', 0);
  await Promise.all([claude.startAgent(), agy.startAgent()]);
  const c = new Client(srv.address().port);
  await c.opened;
  await c.wait(m => m.op === 'ready');
  const userTexts = (hub, sid) => hub.sessions.get(sid).events.filter(e => e.update.sessionUpdate === 'user_message_chunk').map(e => e.update.content.text);
  return { claude, agy, router, c, home, userTexts, done: () => { c.close(); router.stop(); server.close(); } };
}

const thread = (b, id) => b.threads.find(t => t.id === id);

test('a thread is handed over: the holder writes a note, the other agent gets it in a conversation of its own, and it comes back', async () => {
  const t = await setup();
  try {
    const ready = t.router.info();
    assert.equal(ready.bridge.team, true);
    assert.deepEqual(ready.team.members.map(m => [m.id, m.machine]), [['claude', 'local'], ['agy', 'local']]);
    const cwd = path.join(t.home, 'game');
    // the mock asks before an edit, and every note it writes says "editing"
    t.c.ws.on('message', d => { const m = JSON.parse(String(d)); if (m.op === 'request') t.c.reply(m.key, { outcome: { outcome: 'selected', optionId: 'allow' } }); });
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd, text: 'Build the main menu buttons\nwith a springy press' });
    assert.equal(th.title, 'Build the main menu buttons');
    assert.equal(th.holder, 'claude');
    // its first turn's answer lands in the thread
    let b = await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    const first = thread(b, th.id);
    assert.deepEqual(first.entries.map(e => e.kind), ['you', 'agent']);
    assert.equal(first.entries[1].text, 'Sure, editing the file.');
    assert.equal(first.entries[1].work.tools, 0);
    const claudeSid = first.sessions.claude;

    // hand it to Antigravity: Claude Code is asked for a note, and the board shows it writing one
    await t.c.call('team/handOver', { threadId: th.id, to: 'agy', question: 'Which spring curve fits the rest of the motion?' });
    b = await t.c.board(x => thread(x, th.id)?.handoff);
    assert.equal(thread(b, th.id).holder, 'agy');
    assert.equal(thread(b, th.id).handoff.from, 'claude');
    assert.equal(thread(b, th.id).borrowedFrom, 'claude');
    b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.sessions.agy && y.entries.some(e => e.kind === 'agent' && e.agent === 'agy'); });
    const moved = thread(b, th.id);
    assert.deepEqual(moved.participants, ['claude', 'agy']);
    assert.equal(moved.cwds.agy, cwd, 'same computer: same folder');
    assert.deepEqual(moved.entries.map(e => e.kind + (e.note ? ':note' : '')), ['you', 'agent', 'handoff', 'agent:note', 'agent']);
    // what each conversation was told
    const askText = t.userTexts(t.claude, claudeSid).at(-1);
    assert.match(askText, /handing this work over to Antigravity\. What they want Antigravity to do: Which spring curve/);
    assert.match(askText, /same folder on this computer/);
    const given = t.userTexts(t.agy, moved.sessions.agy).at(-1);
    assert.match(given, /^\[Leash\] The user handed you this work from Claude Code: Build the main menu buttons\./);
    assert.match(given, /What the user wants from you: Which spring curve/);
    assert.match(given, /Claude Code's handoff note:\nSure, editing the file\./);
    // the conversation list marks both conversations with their thread
    const list = await t.c.call('session/list', {});
    for (const sid of [claudeSid, moved.sessions.agy]) assert.equal(list.sessions.find(s => s.sessionId === sid)?._leash.thread.id, th.id, sid);

    // something said in the thread goes to whoever holds it
    await t.c.call('team/send', { threadId: th.id, text: 'Use the softer one' });
    b = await t.c.board(x => thread(x, th.id)?.entries.filter(e => e.kind === 'agent' && e.agent === 'agy').length === 2);
    assert.equal(t.userTexts(t.agy, moved.sessions.agy).at(-1), 'Use the softer one');

    // hand it back: Antigravity writes its note, Claude Code's own conversation carries on with it
    await t.c.call('team/handOver', { threadId: th.id, to: 'claude', question: '' });
    b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.holder === 'claude' && y.entries.at(-1).kind === 'agent' && y.entries.at(-1).agent === 'claude'; });
    const back = thread(b, th.id);
    assert.equal(back.borrowedFrom, null, 'home again');
    assert.equal(back.sessions.claude, claudeSid, 'the same conversation');
    assert.match(t.userTexts(t.claude, claudeSid).at(-1), /^\[Leash\] Antigravity worked on this after you, and the user hands it back to you/);
    // nothing of the bridge's own stays subscribed
    for (const h of [t.claude, t.agy]) for (const s of h.sessions.values()) assert.ok(![...s.subscribers].some(x => x.id === TEAM_CLIENT));

    await t.c.call('team/done', { threadId: th.id });
    b = await t.c.board(x => !thread(x, th.id));
    assert.equal(b.doneToday, 1);
    assert.deepEqual(b.done.map(x => x.id), [th.id], 'listed, to reopen');
    await t.c.call('team/reopen', { threadId: th.id });
    b = await t.c.board(x => thread(x, th.id));
    assert.equal(b.done.length, 0);
  } finally { t.done(); }
});

test('fresh: the holder carries on in a new conversation of its own; the old one stays as an earlier one', async () => {
  const t = await setup();
  try {
    t.c.ws.on('message', d => { const m = JSON.parse(String(d)); if (m.op === 'request') t.c.reply(m.key, { outcome: { outcome: 'selected', optionId: 'allow' } }); });
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'make the boss' });
    await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    const old = th.sessions.claude;
    await assert.rejects(t.c.call('team/handOver', { threadId: th.id, to: 'claude' }), /holds it already/);
    await t.c.call('team/handOver', { threadId: th.id, to: 'claude', question: 'only the second phase now', fresh: true });
    const b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.sessions.claude !== old && y.entries.at(-1).kind === 'agent' && !y.entries.at(-1).note; });
    const y = thread(b, th.id);
    assert.equal(y.holder, 'claude');
    assert.equal(y.borrowedFrom, null);
    assert.deepEqual(y.participants, ['claude']);
    assert.deepEqual(y.retired.map(r => [r.agent, r.sessionId]), [['claude', old]]);
    assert.equal(y.entries.find(e => e.kind === 'handoff').fresh, true);
    assert.match(t.userTexts(t.claude, old).at(-1), /moving this work to a fresh conversation of yours/);
    const given = t.userTexts(t.claude, y.sessions.claude).at(-1);
    assert.match(given, /^\[Leash\] You are carrying on this work in a fresh conversation .*: make the boss\.\nWhat the user wants from you: only the second phase now/);
    assert.match(given, /The handoff note you wrote in your earlier conversation:\nSure, editing the file\./);
    // both are marked in the list; the old one as earlier
    const list = await t.c.call('session/list', {});
    assert.equal(list.sessions.find(s => s.sessionId === old && s._leash.agent === 'claude')._leash.thread.earlier, true);
    assert.equal(list.sessions.find(s => s.sessionId === y.sessions.claude && s._leash.agent === 'claude')._leash.thread.earlier, undefined);
    // a turn in the old conversation is not the thread's any more
    const n = y.entries.length;
    await t.c.call('bridge/attach', { sessionId: old, agent: 'claude' });
    await t.c.call('session/prompt', { sessionId: old, agent: 'claude', prompt: [{ type: 'text', text: 'hello there' }] });
    await new Promise(r => setTimeout(r, 100));
    assert.equal(t.router.team.threads.get(th.id).entries.length, n);
  } finally { t.done(); }
});

test('a busy holder writes its note after the turn it is in (queued), and the hand-over can be stopped meanwhile', async () => {
  const t = await setup();
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'edit the readme' });
    const req = await t.c.wait(m => m.op === 'request');
    await t.c.call('team/handOver', { threadId: th.id, to: 'agy', question: 'take over' });
    await new Promise(r => setTimeout(r, 100));
    const s = t.claude.sessions.get(th.sessions.claude);
    assert.equal(s.queue.length, 1, 'the note request waits behind the running turn');
    assert.ok(t.router.team.threads.get(th.id).handoff, 'still writing');
    t.c.reply(req.key, { outcome: { outcome: 'selected', optionId: 'allow' } });
    const b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.sessions.agy; });
    const y = thread(b, th.id);
    assert.equal(y.entries.find(e => e.note).text, 'Sure, editing the file.');
    assert.equal(y.entries.filter(e => e.kind === 'agent' && e.agent === 'claude' && !e.note).length, 1, 'the turn it was in is an entry; the note turn is the note only');

    // stopped while writing: it stays with the holder, with why
    const { thread: t2 } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'edit again' });
    await t.c.wait(m => m.op === 'request' && m.sessionId === t2.sessions.claude);
    await t.c.call('team/handOver', { threadId: t2.id, to: 'agy' });
    await new Promise(r => setTimeout(r, 100));
    const s2 = t.claude.sessions.get(t2.sessions.claude);
    assert.equal(s2.queue.length, 1);
    const r = await t.c.call('team/cancelHandOver', { threadId: t2.id });
    assert.equal(s2.queue.length, 0, 'the note request is taken back, not left for the next message');
    assert.ok([...t.claude.pending.values()].some(p => p.sessionId === t2.sessions.claude), 'the turn it was in goes on');
    assert.equal(r.thread.holder, 'claude');
    assert.equal(r.thread.from, null, 'as it was');
    assert.equal(r.thread.handoff, null);
    assert.match(r.thread.error.text, /stopped the hand-over/);
    await assert.rejects(t.c.call('team/handOver', { threadId: t2.id, to: 'claude' }), /holds it already/);
  } finally { t.done(); }
});

test('a hand-over whose note fails leaves the thread exactly as it was', async () => {
  const t = await setup();
  try {
    t.c.ws.on('message', d => { const m = JSON.parse(String(d)); if (m.op === 'request') t.c.reply(m.key, { outcome: { outcome: 'selected', optionId: 'allow' } }); });
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'make it' });
    await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    await t.c.call('team/handOver', { threadId: th.id, to: 'agy' });
    let b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.sessions.agy && y.entries.at(-1).agent === 'agy'; });
    const before = thread(b, th.id);
    assert.equal(before.borrowedFrom, 'claude');
    // Antigravity's note turn fails: it keeps the thread, still borrowed, so Hand Back stays
    const real = t.agy.prompt.bind(t.agy);
    t.agy.prompt = async () => { throw Object.assign(new Error('agent busy elsewhere'), { code: -32000 }); };
    await t.c.call('team/handOver', { threadId: th.id, to: 'claude' });
    b = await t.c.board(x => thread(x, th.id)?.error);
    const after = thread(b, th.id);
    t.agy.prompt = real;
    for (const k of ['holder', 'from', 'heldSince', 'borrowedFrom']) assert.deepEqual(after[k], before[k], k);
    assert.match(after.error.text, /Antigravity could not write its handoff note: agent busy elsewhere/);
    assert.equal(after.handoff, null);
  } finally { t.done(); }
});

test('with steering, the note request goes into the running turn', async () => {
  const t = await setup({ steering: true });
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'edit the readme' });
    const req = await t.c.wait(m => m.op === 'request');
    await t.c.call('team/handOver', { threadId: th.id, to: 'agy' });
    await new Promise(r => setTimeout(r, 100));
    assert.equal(t.claude.sessions.get(th.sessions.claude).queue.length, 0, 'injected, not queued');
    t.c.reply(req.key, { outcome: { outcome: 'selected', optionId: 'allow' } });
    const b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.sessions.agy; });
    // the note is what it said after its last tool call (the mock answers a steered message by repeating it)
    assert.match(thread(b, th.id).entries.find(e => e.note).text, /^Done\. steered: \[Leash\] The user is handing this work over to Antigravity/);
  } finally { t.done(); }
});

test('another computer: the first hand-over asks for the folder there, later ones remember it', async () => {
  const t = await setup({ agyRemote: true });
  try {
    const cwd = path.join(t.home, 'game');
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd, text: 'make the boss' });
    await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    await assert.rejects(t.c.call('team/handOver', { threadId: th.id, to: 'agy' }), e => e.code === -32047 && e.data?.needsFolder === true);
    assert.equal(t.router.team.threads.get(th.id).holder, 'claude', 'nothing changed');
    const there = path.join(t.home, 'remote-game');
    fs.mkdirSync(there);
    await t.c.call('team/handOver', { threadId: th.id, to: 'agy', cwd: there });
    let b = await t.c.board(x => thread(x, th.id)?.sessions.agy);
    assert.match(t.userTexts(t.claude, th.sessions.claude).at(-1), /another computer .*commit your work to a branch and push it/);
    assert.equal(thread(b, th.id).cwds.agy, there);
    // a thread in a folder inside the same project goes to the matching folder there
    fs.mkdirSync(path.join(cwd, 'server'));
    const { thread: t2 } = await t.c.call('team/start', { agent: 'claude', cwd: path.join(cwd, 'server'), text: 'make the loot' });
    await t.c.board(x => thread(x, t2.id)?.entries.some(e => e.kind === 'agent'));
    await t.c.call('team/handOver', { threadId: t2.id, to: 'agy' });
    b = await t.c.board(x => thread(x, t2.id)?.sessions.agy);
    assert.equal(thread(b, t2.id).cwds.agy, path.join(there, 'server'));
  } finally { t.done(); }
});

test('threads are kept across restarts; a hand-over cut short by one stays with its holder', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-team-state-'));
  const file = path.join(dir, 'team.json');
  const now = Date.now();
  fs.writeFileSync(file, JSON.stringify({ version: 1, places: [{ claude: '/a', agy: '/b' }], threads: [
    { id: 'x', title: 'T', holder: 'agy', from: 'claude', borrowedFrom: 'claude', handoff: { from: 'claude', to: 'agy', question: '' }, sessions: { claude: 's1' }, cwds: { claude: '/a' }, participants: ['claude', 'agy'], entries: [], heldSince: now, doneAt: null },
  ] }));
  const hub = Object.assign(new EventEmitter(), { label: 'Claude Code', sessions: new Map(), agentState: 'ready', remote: false, home: '/h' });
  const team = new Team({ hubs: new Map([['claude', hub], ['agy', Object.assign(new EventEmitter(), { label: 'Antigravity', sessions: new Map(), agentState: 'ready', remote: true, home: '/h2' })]]), order: ['claude', 'agy'], file });
  const x = team.threads.get('x');
  assert.equal(x.holder, 'claude');
  assert.equal(x.handoff, null);
  assert.equal(x.borrowedFrom, null);
  assert.match(x.error.text, /bridge restarted while Claude Code was writing/);
  assert.deepEqual(team.mark([{ sessionId: 's1', _leash: { agent: 'claude' } }])[0]._leash.thread, { id: 'x', title: 'T', done: false });
  assert.equal(team.mark([{ sessionId: 's1', _leash: { agent: 'agy' } }])[0]._leash.thread, undefined, 'the same id of another agent');
  team.saveNow();
  assert.deepEqual(JSON.parse(fs.readFileSync(file, 'utf8')).places, [{ claude: '/a', agy: '/b' }]);
});

test('turnSummary: what the user typed, the answer after the last tool call; subagents, thoughts and the thread\'s own prompts left out', () => {
  const ev = (seq, update) => ({ seq, update });
  const events = [
    ev(1, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'old turn' } }),
    ev(2, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'from the phone' }, _meta: { leash: { synthetic: true, clientId: 3 } } }),
    ev(3, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: '[Leash] handed' }, _meta: { leash: { synthetic: true, clientId: TEAM_CLIENT } } }),
    ev(4, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 'hmm' } }),
    ev(5, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Let me look.' } }),
    ev(6, { sessionUpdate: 'tool_call', toolCallId: 'a' }),
    ev(7, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'sub says hi' }, _meta: { leash: { subagent: 'c1' } } }),
    ev(8, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'All ' } }),
    ev(9, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'done.' } }),
  ];
  assert.deepEqual(turnSummary(events, 1), { you: 'from the phone', reply: 'All done.', tools: 1 });
  assert.equal(turnSummary(events.slice(0, 5), 1).reply, 'Let me look.');
  assert.match(noteRequest({ to: 'Codex', question: '', sameComputer: true }), /^\[Leash\] The user is handing this work over to Codex\.\n/);
  assert.equal(packet({ title: 'T', from: null, note: null, question: 'q', back: false }), '[Leash] The user gave you this work: T.\nWhat the user wants from you: q\n\nCarry on from here.');
});
