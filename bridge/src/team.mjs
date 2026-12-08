// Threads: one piece of work that agents pass between them, for the app's Team board. A thread remembers each agent's
// conversation in it (its current one, and earlier ones it moved on from) and who holds it now. Handing it over asks the agent that holds it to write a handoff note (in its
// own conversation, which then rests), and gives that note to the other agent: a new conversation of its own, or the
// one it already has in the thread; or, handed over "fresh", a new conversation even of the same agent (a clean
// context that carries on from the note). Everything here is generic: a thread knows agents, folders and text, nothing of a
// forge or a role. The board goes to every client as {op: 'team', board} whenever it changes.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { RpcError } from './acp.mjs';

/** How long an agent may take over its handoff note before the hand-over fails (it stays with that agent). */
export const NOTE_TIMEOUT_MS = 20 * 60 * 1000;
const MAX_ENTRIES = 200;
const MAX_TEXT = 8000;
/** Done threads count on the board for the day they were done; they are dropped after a week. */
const KEEP_DONE_MS = 7 * 24 * 3600 * 1000;

const clip = (s, n = MAX_TEXT) => { const t = String(s ?? '').trim(); return t.length > n ? t.slice(0, n) + '…' : t; };
const firstLine = (s, n = 80) => clip(String(s ?? '').trim().split('\n').find(l => l.trim()) ?? '', n);
const key = (agentId, sessionId) => agentId + ' ' + sessionId;
const subagentOf = u => u?._meta?.leash?.subagent ?? null;
const within = (p, root) => p === root || p.startsWith(root.endsWith('/') ? root : root + '/');

export const TEAM_CLIENT = 'team';

/** A question still queued behind the turn that is ending (it goes out right after). */
const waiting = (asked, s) => !!asked.itemId && s.queue.some(q => q.id === asked.itemId);

/** What one turn of a conversation said, from the log entries after seq "since": what the user typed (not what the
 *  thread sent), the agent's last answer (its text after its last tool call), how many tools it ran. Subagents and
 *  thoughts are left out. */
export function turnSummary(events, since) {
  const turn = events.filter(e => e.seq > since && !subagentOf(e.update));
  const you = [];
  let reply = [], all = [], tools = 0;
  for (const { update: u } of turn) {
    const k = u?.sessionUpdate;
    if (k === 'user_message_chunk' && u.content?.type === 'text' && u._meta?.leash?.synthetic) { if (u._meta.leash.clientId !== TEAM_CLIENT) you.push(u.content.text); }
    else if (k === 'tool_call') { tools++; reply = []; }
    else if (k === 'agent_message_chunk' && u.content?.type === 'text') { reply.push(u.content.text); all.push(u.content.text); }
  }
  return { you: you.join('\n').trim(), reply: (reply.join('') || all.join('')).trim(), tools };
}

export class Team {
  /** hubs: Map id -> Hub; order: agent ids; file: where threads are kept (null: memory only). */
  constructor({ hubs, order, file = null, log = () => {}, broadcast = () => {}, noteTimeoutMs = NOTE_TIMEOUT_MS }) {
    Object.assign(this, { hubs, order, file, log, broadcast, noteTimeoutMs });
    this.threads = new Map();
    /** Folders that are the same project on different agents' computers: [{agentId: dir}] (learned from hand-overs). */
    this.places = [];
    /** "agentId sessionId" -> threadId (agents pick their own ids) */
    this.bySession = new Map();
    /** conversations the bridge is asking for a handoff note (sessionId -> {itemId}): the turn that answers is the
     *  note, not a timeline entry; a turn that ends while the question still waits behind it is an entry as usual */
    this.asking = new Map();
    /** the stand-in client the bridge's own prompts go out as */
    this.client = { id: TEAM_CLIENT, send() {}, subs: new Set(), internal: true };
    this.#load();
    for (const h of hubs.values()) h.on('turn_end', s => this.#turnEnded(h, s));
  }

  // ------------------------------------------------------------------ state

  #load() {
    if (!this.file) return;
    let data;
    try { data = JSON.parse(fs.readFileSync(this.file, 'utf8')); } catch { return; }
    this.places = Array.isArray(data.places) ? data.places : [];
    for (const t of data.threads ?? []) {
      // a hand-over the last run was in the middle of did not finish: the thread stays with the agent it came from
      if (t.handoff) this.#fail(t, 'The bridge restarted while ' + this.#label(t.handoff.from) + ' was writing its handoff note.', { quiet: true });
      this.threads.set(t.id, t);
      this.#index(t);
    }
  }

  #save() {
    if (!this.file) return;
    clearTimeout(this.saveTimer);
    this.saveTimer = setTimeout(() => this.saveNow(), 200);
    this.saveTimer.unref?.();
  }

  saveNow() {
    if (!this.file) return;
    clearTimeout(this.saveTimer);
    const now = Date.now();
    for (const [id, t] of this.threads) if (t.doneAt && now - t.doneAt > KEEP_DONE_MS) { this.threads.delete(id); for (const [a, s] of Object.entries(t.sessions)) this.bySession.delete(key(a, s)); for (const r of t.retired ?? []) this.bySession.delete(key(r.agent, r.sessionId)); }
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      fs.writeFileSync(this.file + '.tmp', JSON.stringify({ version: 1, places: this.places, threads: [...this.threads.values()] }));
      fs.renameSync(this.file + '.tmp', this.file);
    } catch (e) { this.log('team: cannot save threads: ' + e.message); }
  }

  #changed(t) {
    if (t) t.updatedAt = Date.now();
    this.#save();
    this.broadcast({ op: 'team', board: this.board() });
  }

  #index(t) {
    for (const [a, sid] of Object.entries(t.sessions)) this.bySession.set(key(a, sid), t.id);
    for (const r of t.retired ?? []) this.bySession.set(key(r.agent, r.sessionId), t.id);
  }
  #label(agentId) { return this.hubs.get(agentId)?.label ?? agentId; }

  #entry(t, kind, fields) {
    t.entries.push({ id: crypto.randomBytes(5).toString('hex'), at: Date.now(), kind, ...fields });
    if (t.entries.length > MAX_ENTRIES) t.entries.splice(0, t.entries.length - MAX_ENTRIES);
  }

  // ------------------------------------------------------------------ board

  /** Everything a client draws the board from. Permission prompts are not here: clients have them as requests. */
  board() {
    const dayStart = new Date(); dayStart.setHours(0, 0, 0, 0);
    const threads = [...this.threads.values()];
    return {
      members: this.order.map(id => {
        const h = this.hubs.get(id);
        return { id, label: h.label, state: h.agentState, machine: h.remote ? 'remote:' + id : 'local', home: h.home,
          working: [...h.sessions.values()].some(s => s.running) };
      }),
      threads: threads.filter(t => !t.doneAt).map(t => this.#view(t)),
      // done today: counted, and listed so a thread marked done by mistake can be reopened
      done: threads.filter(t => t.doneAt && t.doneAt >= dayStart.getTime()).map(t => this.#view(t)),
      doneToday: threads.filter(t => t.doneAt && t.doneAt >= dayStart.getTime()).length,
      updatedAt: Date.now(),
    };
  }

  #view(t) {
    const holderSession = t.holder ? this.hubs.get(t.holder)?.sessions.get(t.sessions[t.holder]) : null;
    return { ...t, running: !!holderSession?.running };
  }

  /** Marks a conversation list's sessions that belong to a thread (session._leash.thread). */
  mark(sessions) {
    for (const s of sessions ?? []) {
      const t = this.threads.get(this.bySession.get(key(s._leash?.agent, s.sessionId)));
      const current = t && t.sessions[s._leash?.agent] === s.sessionId;
      if (t) s._leash = { ...(s._leash ?? {}), thread: { id: t.id, title: t.title, done: !!t.doneAt, ...(current ? {} : { earlier: true }) } };
    }
    return sessions;
  }

  // ------------------------------------------------------------------ calls

  async handle(client, method, p = {}) {
    switch (method) {
      case 'team/board': return this.board();
      case 'team/start': return this.start(p);
      case 'team/send': return this.send(p);
      case 'team/handOver': return this.handOver(p);
      case 'team/cancelHandOver': return this.cancelHandOver(p);
      case 'team/done': return this.done(p, true);
      case 'team/reopen': return this.done(p, false);
      case 'team/rename': {
        const t = this.#thread(p.threadId);
        if (!String(p.title ?? '').trim()) throw new RpcError(-32602, 'title required');
        t.title = clip(p.title, 120);
        this.#changed(t);
        return { thread: this.#view(t) };
      }
      default: throw new RpcError(-32601, 'method not found: ' + method);
    }
  }

  #thread(id) {
    const t = this.threads.get(id);
    if (!t) throw new RpcError(-32040, 'no thread ' + id);
    return t;
  }

  #hub(id) {
    const h = this.hubs.get(id);
    if (!h) throw new RpcError(-32010, 'unknown agent ' + id);
    if (h.agentState !== 'ready') throw new RpcError(-32041, h.label + ' is not running' + (h.agentError ? ': ' + h.agentError : ''));
    return h;
  }

  /**
   * A new thread. With sessionId it is that conversation (its agent holds it); otherwise a new conversation of
   * agent's in cwd, started with text. Resolves once the thread exists; the agent works on in the background.
   */
  async start({ agent, cwd, title, text, sessionId }) {
    const h = this.#hub(agent);
    if (sessionId && this.bySession.has(key(agent, sessionId))) throw new RpcError(-32042, 'that conversation is already in a thread');
    const words = String(text ?? '').trim();
    if (!sessionId && !words) throw new RpcError(-32602, 'text required');
    let sid = sessionId, dir = cwd;
    if (sid) {
      const s = await h.ensureLoaded(sid, cwd);
      dir = s.cwd;
      title = title || s.title;
    } else {
      dir = dir || h.home;
      const r = await h.newSession(this.client, { cwd: dir });
      sid = r.sessionId;
      this.#unwatch(h, sid);
    }
    const now = Date.now();
    const t = { id: crypto.randomBytes(6).toString('hex'), title: clip(title || firstLine(words, 60) || 'Untitled', 120), createdAt: now, updatedAt: now,
      holder: agent, usual: agent, from: null, heldSince: now, borrowedFrom: null, handoff: null, error: null,
      sessions: { [agent]: sid }, cwds: { [agent]: dir }, participants: [agent], retired: [], step: words ? firstLine(words) : '', doneAt: null, entries: [] };
    this.threads.set(t.id, t);
    this.#index(t);
    if (words) {
      this.#entry(t, 'you', { text: clip(words) });
      this.#prompt(t, agent, words);
    }
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  /** Something you say in a thread: to whoever holds it, in that agent's conversation. */
  async send({ threadId, text }) {
    const t = this.#thread(threadId);
    const words = String(text ?? '').trim();
    if (!words) throw new RpcError(-32602, 'text required');
    if (!t.holder) throw new RpcError(-32043, 'nobody holds this thread: hand it to an agent');
    if (t.handoff) throw new RpcError(-32044, 'wait for the hand-over to finish');
    this.#hub(t.holder);
    this.#entry(t, 'you', { text: clip(words) });
    t.error = null;
    this.#prompt(t, t.holder, words);
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  /**
   * Gives a thread to agent "to". The one holding it writes a handoff note first (its turn, in its conversation);
   * then "to" gets the note and your question. fresh: in a new conversation of its own even if it has one in the
   * thread, which is how the holder itself carries on with a clean context. Resolves at once; the board follows.
   */
  async handOver({ threadId, to, question = '', cwd, fresh = false }) {
    const t = this.#thread(threadId);
    if (t.handoff) throw new RpcError(-32044, 'a hand-over of this thread is already under way');
    if (t.doneAt) throw new RpcError(-32045, 'the thread is done; reopen it first');
    if (t.holder === to && !fresh) throw new RpcError(-32046, this.#label(to) + ' holds it already');
    if (t.holder === to && !t.sessions[to]) throw new RpcError(-32048, this.#label(to) + ' has no conversation in this thread yet');
    this.#hub(to);
    const q = clip(question, 2000);
    const from = t.holder;
    const dir = this.#placeFor(t, to, cwd);
    if (!dir) throw new RpcError(-32047, this.#label(to) + ' works on another computer: say which folder there has this project', { needsFolder: true, agent: to });
    t.error = null;
    // what a hand-over that does not happen puts back
    t.undo = { holder: t.holder, from: t.from, heldSince: t.heldSince, borrowedFrom: t.borrowedFrom };
    this.#entry(t, 'handoff', { from, to, question: q, ...(fresh ? { fresh: true } : {}) });
    if (!t.participants.includes(to)) t.participants.push(to);
    t.from = from;
    t.holder = to;
    t.heldSince = Date.now();
    if (from) {
      // back home: no longer borrowed; otherwise it stays borrowed from where it started
      const home = t.borrowedFrom ?? from;
      t.borrowedFrom = to === home ? null : home;
      t.handoff = { from, to, question: q, startedAt: Date.now(), cwd: dir, ...(fresh ? { fresh: true } : {}) };
      this.#changed(t);
      this.#runHandOver(t).catch(e => this.log('team: hand-over failed: ' + e.message));
    } else {
      this.#changed(t);
      this.#give(t, to, dir, { note: null, from: null, question: q }).catch(e => this.#failGive(t, e));
    }
    return { thread: this.#view(t) };
  }

  /** Stops a hand-over while the note is being written: the agent's turn is cancelled and it keeps the thread. */
  async cancelHandOver({ threadId }) {
    const t = this.#thread(threadId);
    if (!t.handoff) return { thread: this.#view(t) };
    // the note request comes out of the queue it waits in, or the turn writing the note stops
    this.asking.get(t.sessions[t.handoff.from])?.abort('You stopped the hand-over.');
    this.#fail(t, 'You stopped the hand-over.');
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  done({ threadId }, done) {
    const t = this.#thread(threadId);
    t.doneAt = done ? Date.now() : null;
    this.#entry(t, 'event', { agent: null, text: done ? 'done' : 'reopened' });
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  // ------------------------------------------------------------------ hand-over

  async #runHandOver(t) {
    const h = t.handoff;
    const sameComputer = !this.hubs.get(h.from)?.remote && !this.hubs.get(h.to)?.remote;
    let note;
    try {
      note = await this.ask(h.from, t.sessions[h.from], noteRequest({ to: this.#label(h.to), question: h.question, sameComputer, self: h.from === h.to }), { cwd: t.cwds[h.from] });
    } catch (e) {
      if (t.handoff === h) { this.#fail(t, this.#label(h.from) + ' could not write its handoff note: ' + e.message); this.#changed(t); }
      return;
    }
    if (t.handoff !== h) return;   // stopped meanwhile
    note = clip(note) || '(' + this.#label(h.from) + ' wrote no note.)';
    this.#entry(t, 'agent', { agent: h.from, text: note, note: true, work: null });
    t.handoff = null;
    this.#changed(t);
    try { await this.#give(t, h.to, h.cwd, { note, from: h.from, question: h.question, fresh: !!h.fresh }); }
    catch (e) { this.#failGive(t, e); }
  }

  /** "to" takes the thread: its own conversation in it carries on, or a new one starts with the note. */
  async #give(t, to, dir, { note, from, question, fresh = false }) {
    const h = this.#hub(to);
    const back = !!t.sessions[to] && !fresh;
    if (!back) {
      const r = await h.newSession(this.client, { cwd: dir });
      // the conversation it moves on from stays in the thread (and in the list, marked) as an earlier one
      if (t.sessions[to]) (t.retired ??= []).push({ agent: to, sessionId: t.sessions[to], cwd: t.cwds[to], until: Date.now() });
      t.sessions[to] = r.sessionId;
      t.cwds[to] = dir;
      this.bySession.set(key(to, r.sessionId), t.id);
      this.#unwatch(h, r.sessionId);
      if (from && t.cwds[from]) this.#learnPlace(from, t.cwds[from], to, dir);
    }
    t.step = question ? firstLine(question) : 'Picking up';
    t.undo = null;
    const sameComputer = !from || (!this.hubs.get(from)?.remote && !h.remote);
    this.#prompt(t, to, packet({ title: t.title, from: from && this.#label(from), note, question, back, sameComputer, self: from === to }));
    this.#changed(t);
  }

  #failGive(t, e) {
    this.#fail(t, this.#label(t.holder) + ' could not take it over: ' + e.message);
    this.#changed(t);
  }

  /** A hand-over that did not happen: the thread goes back to the agent it came from (or to nobody), with why. */
  #fail(t, why, { quiet = false } = {}) {
    if (t.undo) Object.assign(t, t.undo);
    else {
      t.holder = t.handoff?.from ?? t.from ?? null;
      t.from = null;
      t.heldSince = Date.now();
      if (t.borrowedFrom === t.holder) t.borrowedFrom = null;
    }
    t.undo = null;
    t.handoff = null;
    t.error = { text: why, at: Date.now() };
    if (!quiet) this.log('team: ' + why);
    this.#entry(t, 'event', { agent: null, text: why, error: true });
  }

  // ------------------------------------------------------------------ talking to agents

  /** A prompt from the thread into agent's conversation in it; the agent works on in the background. */
  #prompt(t, agent, text) {
    const h = this.hubs.get(agent);
    const sid = t.sessions[agent];
    (async () => {
      await h.ensureLoaded(sid, t.cwds[agent]);
      await h.prompt(this.client, { sessionId: sid, prompt: [{ type: 'text', text }] });
    })().catch(e => {
      t.error = { text: this.#label(agent) + ': ' + e.message, at: Date.now() };
      this.#entry(t, 'event', { agent, text: e.message, error: true });
      this.#changed(t);
    });
  }

  /**
   * Asks agent's conversation something and resolves its answer: the text after its last tool call in the turn that
   * took the question. A busy conversation gets it after its turn (or into it, where the agent takes steering).
   */
  async ask(agent, sessionId, text, { timeoutMs = this.noteTimeoutMs, cwd } = {}) {
    const h = this.#hub(agent);
    // asked.abort(why) takes the question back: out of the queue it waits in, or by stopping the turn that has it
    const asked = { itemId: null, sent: false, aborted: null, abort: why => { asked.aborted ??= why; } };
    this.asking.set(sessionId, asked);
    try {
      const s = await h.ensureLoaded(sessionId, cwd);
      let done = () => {};
      const ended = new Promise((resolve, reject) => {
        const timer = setTimeout(() => asked.abort('it took longer than ' + Math.round(timeoutMs / 60000) + ' min'), timeoutMs);
        timer.unref?.();
        const onEnd = x => {
          if (x !== s) return;
          if (waiting(asked, s)) {
            // the turn before ours ended and ours goes out right after it, unless that turn was stopped and kept
            // the queue (a plain Stop): then ours never goes
            setImmediate(() => { if (!s.running && waiting(asked, s)) asked.abort('its conversation was stopped before the note'); });
            return;
          }
          done();
          resolve();
        };
        done = () => { clearTimeout(timer); h.off('turn_end', onEnd); };
        asked.abort = why => {
          if (asked.aborted) return;
          asked.aborted = why;
          done();
          if (waiting(asked, s)) { try { h.unqueue({ sessionId, id: asked.itemId }); } catch {} }
          else if (asked.sent) h.handleCall(this.client, 'session/cancel', { sessionId }).catch(() => {});
          reject(new Error(why));
        };
        h.on('turn_end', onEnd);
      });
      ended.catch(() => {});
      if (asked.aborted) throw new Error(asked.aborted);
      asked.sent = true;
      const sending = h.prompt(this.client, { sessionId, prompt: [{ type: 'text', text }] });
      // a prompt that failed never ran: nothing to stop
      const r = await Promise.race([sending.catch(e => { asked.sent = false; throw e; }), ended.then(() => null)])
        .catch(e => { asked.abort(e.message); throw e; });
      if (r?.queued) {
        asked.itemId = r.id;
        // stopped while the prompt was on its way: take it back now
        if (asked.aborted) { try { h.unqueue({ sessionId, id: r.id }); } catch {} }
      }
      await ended;
      if (s.lastStopReason === 'cancelled') throw new Error('its turn was stopped');
      if (s.lastStopReason === 'error') throw new Error('its turn failed');
      if (s.lastStopReason === 'agent_exited') throw new Error('the agent exited');
      return turnSummary(s.events, s.turnSeq ?? 0).reply;
    } finally {
      // only ours: a newer question may have taken the place
      if (this.asking.get(sessionId) === asked) this.asking.delete(sessionId);
    }
  }

  /** The bridge's stand-in client does not keep a conversation open (or idle closing would never close it). */
  #unwatch(h, sid) {
    h.sessions.get(sid)?.subscribers.delete(this.client);
    this.client.subs.delete(sid);
  }

  /** Each turn of a thread's conversation adds what you said there and the agent's answer to the thread. */
  #turnEnded(h, s) {
    const t = this.threads.get(this.bySession.get(key(h.id, s.sessionId)));
    // an earlier conversation it moved on from is not the thread's any more
    if (!t || t.sessions[h.id] !== s.sessionId) return;
    const asked = this.asking.get(s.sessionId);
    if (asked && !waiting(asked, s)) return;
    const sum = turnSummary(s.events, s.turnSeq ?? 0);
    // what the thread sent itself is in it already (your words there, or a hand-over)
    if (sum.you) this.#entry(t, 'you', { text: clip(sum.you), agent: h.id });
    if (sum.reply) {
      this.#entry(t, 'agent', { agent: h.id, text: clip(sum.reply), note: false, work: { ms: Math.max(0, (s.turnEndedAt ?? Date.now()) - (s.turnStart || Date.now())), tools: sum.tools } });
      if (t.holder === h.id) t.step = firstLine(sum.reply);
    }
    if (s.lastStopReason === 'cancelled') this.#entry(t, 'event', { agent: h.id, text: 'stopped' });
    this.#changed(t);
  }

  // ------------------------------------------------------------------ folders

  /** Where "to" works on this thread: its folder in it, the one you name, the same folder on the same computer, or one
   *  learned from an earlier hand-over between these computers (null: ask). */
  #placeFor(t, to, cwd) {
    if (t.cwds[to]) return t.cwds[to];
    if (cwd) return String(cwd);
    const from = t.holder ?? t.participants[0];
    const dir = from ? t.cwds[from] : null;
    if (!dir) return this.hubs.get(to)?.home ?? null;
    const a = this.hubs.get(from), b = this.hubs.get(to);
    if (a && b && !a.remote && !b.remote) return dir;
    for (const p of this.places) {
      if (!p[from] || !p[to] || !within(dir, p[from])) continue;
      return p[to] + dir.slice(p[from].length);
    }
    return null;
  }

  #learnPlace(a, dirA, b, dirB) {
    if (!this.hubs.get(a)?.remote && !this.hubs.get(b)?.remote) return;
    let p = this.places.find(x => x[a] === dirA || x[b] === dirB);
    if (!p) { p = {}; this.places.push(p); }
    p[a] = dirA; p[b] = dirB;
  }
}

/** What the agent holding a thread is asked when you hand it over. */
export function noteRequest({ to, question, sameComputer, self = false }) {
  if (self) return [
    '[Leash] The user is moving this work to a fresh conversation of yours, to start over with a clean context.' + (question ? ' What they want from it: ' + question : ''),
    'Stop here and reply with a handoff note for that conversation, which will not see this one: the goal, what you did and what is left, the files and branch involved, decisions made and why, and anything open or uncertain.',
    'Do not start anything else. Your reply is passed on as it is; this conversation stays as it is.',
  ].join('\n');
  return [
    '[Leash] The user is handing this work over to ' + to + '.' + (question ? ' What they want ' + to + ' to do: ' + question : ''),
    'Stop here and reply with a handoff note for ' + to + ': the goal, what you did and what is left, the files and branch involved, and anything open or uncertain' + (question ? ', including the question above' : '') + '.',
    sameComputer
      ? to + ' works in the same folder on this computer and sees your changes as they are.'
      : to + ' works on another computer and cannot see uncommitted changes: commit your work to a branch and push it first, and name the branch in the note.',
    'Do not start anything else. Your reply is passed on as it is; your conversation rests until the work comes back to you.',
  ].join('\n');
}

/** What the agent taking a thread over is given. */
export function packet({ title, from, note, question, back, sameComputer = true, self = false }) {
  const lines = [];
  if (self) {
    lines.push('[Leash] You are carrying on this work in a fresh conversation (the user started over with a clean context): ' + title + '.');
    if (question) lines.push('What the user wants from you: ' + question);
    if (note) lines.push('', 'The handoff note you wrote in your earlier conversation:', note);
    lines.push('', 'Carry on from here.');
    return lines.join('\n');
  }
  if (!from) lines.push('[Leash] The user gave you this work: ' + title + '.');
  else if (back) lines.push('[Leash] ' + from + ' worked on this after you, and the user hands it back to you: ' + title + '.');
  else lines.push('[Leash] The user handed you this work from ' + from + ': ' + title + '.');
  if (question) lines.push('What the user wants from you: ' + question);
  if (note) lines.push('', from + '\'s handoff note:', note);
  if (from && !sameComputer) lines.push('', from + ' works on another computer: fetch the branch its note names before you start.');
  lines.push('', 'Carry on from here.');
  return lines.join('\n');
}
