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
import { Team, turnSummary, noteRequest, packet, schedulePreface, TEAM_CLIENT } from '../src/team.mjs';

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

test('team/send with pictures and files: every block reaches the holder; the timeline keeps names and a count, never the picture', async () => {
  const teamFile = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'leash-teamfile-')), 'team.json');
  const t = await setup({ teamFile });
  try {
    const sent = [];
    const orig = t.claude.prompt.bind(t.claude);
    t.claude.prompt = (client, params) => { sent.push(params.prompt); return orig(client, params); };
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'make the boss' });
    await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    const picture = Buffer.from('a-picture-of-the-boss').toString('base64');
    const link = { type: 'resource_link', uri: 'file:///tmp/uploads/spec.pdf', name: 'spec.pdf', mimeType: 'application/pdf', size: 1234 };
    await t.c.call('team/send', { threadId: th.id, text: 'Like this one', images: [{ mimeType: 'image/png', data: picture }], attachments: [link] });
    const b = await t.c.board(x => thread(x, th.id)?.entries.filter(e => e.kind === 'agent').length === 2);
    assert.deepEqual(sent.at(-1), [
      { type: 'text', text: 'Like this one' },
      { type: 'image', mimeType: 'image/png', data: picture },
      link,
    ]);
    const you = thread(b, th.id).entries.filter(e => e.kind === 'you').at(-1);
    assert.equal(you.text, 'Like this one');
    assert.deepEqual(you.files, [{ name: 'spec.pdf', uri: 'file:///tmp/uploads/spec.pdf', size: 1234 }]);
    assert.equal(you.images, 1);
    // what the thread said is not taken for something you typed in the conversation itself
    assert.equal(thread(b, th.id).entries.filter(e => e.kind === 'you').length, 2);
    t.router.team.saveNow();
    const kept = fs.readFileSync(teamFile, 'utf8');
    assert.ok(kept.includes('spec.pdf'));
    assert.ok(!kept.includes(picture), 'no picture data in team.json');

    // files alone are something to say too; nothing at all is not
    await t.c.call('team/send', { threadId: th.id, text: '', attachments: [link] });
    assert.deepEqual(sent.at(-1), [link]);
    await assert.rejects(t.c.call('team/send', { threadId: th.id, text: '  ' }), e => e.code === -32602);
    await assert.rejects(t.c.call('team/send', { threadId: th.id, text: '', images: [{ mimeType: 'image/png' }], attachments: [{ type: 'text', text: 'x' }] }), e => e.code === -32602);
  } finally { t.done(); }
});

test('a hand-over with a picture and a file: the other agent gets them right after the note, and the timeline says so', async () => {
  const t = await setup();
  try {
    t.c.ws.on('message', d => { const m = JSON.parse(String(d)); if (m.op === 'request') t.c.reply(m.key, { outcome: { outcome: 'selected', optionId: 'allow' } }); });
    const sent = [];
    const orig = t.agy.prompt.bind(t.agy);
    t.agy.prompt = (client, params) => { sent.push(params.prompt); return orig(client, params); };
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: path.join(t.home, 'game'), text: 'make the boss' });
    await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    const picture = Buffer.from('sketch').toString('base64');
    const link = { type: 'resource_link', uri: 'file:///tmp/uploads/notes.md', name: 'notes.md' };
    await t.c.call('team/handOver', { threadId: th.id, to: 'agy', question: 'Draw it like the sketch', images: [{ data: picture }], attachments: [link] });
    const b = await t.c.board(x => { const y = thread(x, th.id); return y && !y.handoff && y.entries.some(e => e.kind === 'agent' && e.agent === 'agy'); });
    const given = sent.at(-1);
    assert.equal(given[0].type, 'text');
    assert.match(given[0].text, /What the user wants from you: Draw it like the sketch/);
    assert.deepEqual(given.slice(1), [{ type: 'image', mimeType: 'image/jpeg', data: picture }, { type: 'resource_link', uri: link.uri, name: 'notes.md' }]);
    const handoff = thread(b, th.id).entries.find(e => e.kind === 'handoff');
    assert.deepEqual(handoff.files, [{ name: 'notes.md', uri: link.uri }]);
    assert.equal(handoff.images, 1);
    assert.equal(t.router.team.carry.size, 0, 'nothing left waiting');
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

test('the board says who is working as turns start and end, without a thread change', async () => {
  const t = await setup();
  try {
    const { thread: th } = await t.c.call('team/start', { agent: 'claude', cwd: t.home, text: 'edit the readme' });
    const req = await t.c.wait(m => m.op === 'request');
    // the turn runs (it waits on a permission): its thread and its agent are at work
    let b = await t.c.board(x => thread(x, th.id)?.running && x.members.find(m => m.id === 'claude').working);
    assert.equal(b.members.find(m => m.id === 'agy').working, false);
    const pushes = t.c.msgs.filter(m => m.op === 'team').length;
    t.c.reply(req.key, { outcome: { outcome: 'selected', optionId: 'allow' } });
    b = await t.c.board(x => !thread(x, th.id).running && !x.members.find(m => m.id === 'claude').working);
    assert.ok(thread(b, th.id).entries.some(e => e.kind === 'agent'));
    // a conversation outside any thread counts for its agent too
    const { sessionId } = await t.c.call('session/new', { agent: 'agy', cwd: t.home });
    t.c.call('session/prompt', { agent: 'agy', sessionId, prompt: [{ type: 'text', text: 'edit this' }] }).catch(() => {});
    const req2 = await t.c.wait(m => m.op === 'request' && m.agentId === 'agy' && m.sessionId === sessionId);
    await t.c.board(x => x.members.find(m => m.id === 'agy').working);
    t.c.reply(req2.key, { outcome: { outcome: 'selected', optionId: 'allow' } });
    await t.c.board(x => !x.members.find(m => m.id === 'agy').working);
    assert.ok(t.c.msgs.filter(m => m.op === 'team').length - pushes < 10, 'no flood of boards');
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


// ------------------------------------------------------------------ schedules

const at = (d, h, m = 0) => new Date(2026, 11, d, h, m).getTime();

test('a schedule starts its thread once a day at its time, not on the day it was made after its time', async () => {
  const t = await setup();
  try {
    const team = t.router.team;
    let now = at(8, 10);
    team.now = () => now;
    const cwd = path.join(t.home, 'game');
    const { schedule: s } = await t.c.call('team/schedule', { agent: 'claude', cwd, time: '8:30', text: 'Audit all of yesterday\'s commits' });
    assert.equal(s.time, '08:30');
    assert.equal(s.title, 'Audit all of yesterday\'s commits');
    assert.equal(s.next, at(9, 8, 30), 'made at 10:00: first run tomorrow');
    team.tick();
    assert.equal(team.threads.size, 0);

    now = at(9, 8, 29); team.tick();
    assert.equal(team.threads.size, 0);
    now = at(9, 8, 30); team.tick(); team.tick();   // a second check while the first run starts
    const b = await t.c.board(x => x.threads.length === 1 && x.schedules[0].lastRunDay === '2026-12-09');
    const th = b.threads[0];
    assert.equal(th.title, 'Audit all of yesterday\'s commits · 2026-12-09');
    assert.equal(th.schedule.id, s.id);
    assert.equal(th.holder, 'claude');
    assert.deepEqual(th.entries.map(e => e.kind + ':' + (e.text ?? '')), ['you:Audit all of yesterday\'s commits'], 'the thread shows your message, not the preface');
    assert.equal(b.schedules[0].lastThreadId, th.id);
    assert.equal(b.schedules[0].next, at(10, 8, 30));
    // the agent was told when it runs
    await t.c.board(x => thread(x, th.id)?.entries.some(e => e.kind === 'agent'));
    const said = t.userTexts(t.claude, th.sessions.claude).join('');
    assert.match(said, /A schedule the user set up started this thread: "Audit all of yesterday's commits", every day at 08:30\./);
    assert.match(said, /It is now Wednesday 2026-12-09 08:30/);
    assert.match(said, /Audit all of yesterday's commits$/);

    now = at(9, 17); team.tick();
    assert.equal(team.threads.size, 1, 'once a day');
    // the computer slept through the next morning: it runs when it wakes, the same day
    now = at(10, 11, 5); team.tick();
    // changed while that run starts: still one run that day
    team.schedule({ id: s.id, text: 'Audit all of yesterday\'s commits, again' });
    await t.c.board(x => x.threads.length === 2 && x.schedules[0].lastRunDay === '2026-12-10');
    now = at(10, 11, 6); team.tick();
    assert.equal(team.threads.size, 2);
  } finally { t.done(); }
});

test('a schedule\'s run that cannot start (its agent is down) says why and tries again a while later', async () => {
  const t = await setup();
  try {
    const team = t.router.team;
    let now = at(8, 8);
    team.now = () => now;
    const { schedule: s } = await t.c.call('team/schedule', { agent: 'agy', time: '08:30', days: [1, 2, 3, 4, 5], text: 'Make the click sounds' });
    t.agy.agentState = 'down';
    now = at(8, 8, 30); team.tick();
    let b = await t.c.board(x => x.schedules[0]?.error);
    assert.match(b.schedules[0].error.text, /not running/);
    assert.equal(b.schedules[0].next, at(8, 8, 30), 'still due today');
    t.agy.agentState = 'ready';
    now = at(8, 8, 32); team.tick();
    assert.equal(team.threads.size, 0, 'waits before it tries again');
    now = at(8, 8, 36); team.tick();
    b = await t.c.board(x => x.threads.length === 1 && !x.schedules[0].error);
    assert.equal(b.schedules[0].lastRunDay, '2026-12-08');
    // weekdays only: Saturday the 12th is skipped
    assert.equal(b.schedules[0].next, at(9, 8, 30));
    now = at(12, 9); team.tick();
    assert.equal(team.threads.size, 1);
    assert.equal(team.schedule({ id: s.id }).schedule.next, at(14, 8, 30));
  } finally { t.done(); }
});

test('Run Now starts an extra run; pausing, editing and removing a schedule', async () => {
  const t = await setup();
  try {
    const team = t.router.team;
    let now = at(8, 7);
    team.now = () => now;
    const { schedule: s } = await t.c.call('team/schedule', { agent: 'claude', time: '08:30', text: 'Review', title: 'Morning review' });
    const { thread: th } = await t.c.call('team/runSchedule', { id: s.id });
    assert.equal(th.schedule.manual, true);
    assert.equal(th.title, 'Morning review · 2026-12-08');
    assert.equal(team.schedules.get(s.id).lastRunDay, null, 'the day\'s own run still comes');
    now = at(8, 8, 30); team.tick();
    await t.c.board(x => x.threads.length === 2);

    await t.c.call('team/schedule', { id: s.id, enabled: false });
    let b = await t.c.board(x => x.schedules[0]?.enabled === false);
    assert.equal(b.schedules[0].next, null);
    now = at(9, 8, 30); team.tick();
    assert.equal(team.threads.size, 2);
    // resumed after its time today: tomorrow
    now = at(9, 9);
    await t.c.call('team/schedule', { id: s.id, enabled: true });
    assert.equal(team.schedule({ id: s.id }).schedule.next, at(10, 8, 30));
    // moved to a time still to come today: today
    assert.equal(team.schedule({ id: s.id, time: '21:00' }).schedule.next, at(9, 21));

    await assert.rejects(t.c.call('team/schedule', { agent: 'claude', time: '25:00', text: 'x' }), /HH:MM/);
    await assert.rejects(t.c.call('team/schedule', { agent: 'nobody', time: '08:00', text: 'x' }), /unknown agent/);
    await assert.rejects(t.c.call('team/schedule', { agent: 'claude', time: '08:00', text: 'x', days: [] }), /at least one weekday/);
    await t.c.call('team/unschedule', { id: s.id });
    b = await t.c.board(x => x.schedules.length === 0);
    assert.equal(b.threads.length, 2, 'its threads stay');
  } finally { t.done(); }
});

test('schedules are kept across restarts and do not run twice on the same day', async () => {
  const teamFile = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'leash-team-file-')), 'team.json');
  let t = await setup({ teamFile });
  const now = at(8, 8, 40);
  try {
    t.router.team.now = () => at(8, 7);
    await t.c.call('team/schedule', { agent: 'claude', time: '08:30', text: 'Audit' });
    t.router.team.now = () => now;
    t.router.team.tick();
    await t.c.board(x => x.threads.length === 1 && x.schedules[0].lastRunDay);
  } finally { t.done(); }
  t = await setup({ teamFile });
  try {
    t.router.team.now = () => now;
    assert.equal(t.router.info().team.schedules.length, 1);
    t.router.team.tick();
    assert.equal(t.router.team.threads.size, 1);
    assert.equal(t.router.team.firing.size, 0);
  } finally { t.done(); }
});

test('schedulePreface: when it runs, in words', () => {
  const p = schedulePreface({ title: 'Sounds', time: '09:00', days: [0, 6] }, at(12, 9), false);
  assert.match(p, /every weekend day at 09:00/);
  assert.match(p, /Saturday 2026-12-12 09:00/);
  assert.match(schedulePreface({ title: 'x', time: '09:00', days: [1, 3] }, at(14, 9), true), /by hand: "x", every Monday, Wednesday at 09:00/);
});
