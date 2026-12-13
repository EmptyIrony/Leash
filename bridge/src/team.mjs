// Threads: one piece of work that agents pass between them, for the app's Team board. A thread remembers each agent's
// conversation in it (its current one, and earlier ones it moved on from) and who holds it now. Handing it over asks the agent that holds it to write a handoff note (in its
// own conversation, which then rests), and gives that note to the other agent: a new conversation of its own, or the
// one it already has in the thread; or, handed over "fresh", a new conversation even of the same agent (a clean
// context that carries on from the note). Everything here is generic: a thread knows agents, folders and text, nothing of a
// forge or a role. The board goes to every client as {op: 'team', board} whenever it changes.
//
// Schedules start a thread on their own: at a time of day (on this computer's clock), on every day or some weekdays,
// a new conversation of one agent's in a folder, with a message. A check every half minute runs what is due, so a run
// the computer slept through starts when it wakes (the same day only), and each schedule runs at most once a day. A
// run that cannot start (its agent is not running) tries again every few minutes until the day is over.
//
// Agents pass a thread on themselves too: a conversation of a thread has the bridge's own "team" MCP server (tools
// hand_over and finish; see teamExtension). A hand-over an agent asks for happens when its turn ends, with the note it
// gave, so it needs no second turn for the note. After autoLimit automatic hand-overs in a row (none of yours in
// between: a message, a hand-over, an approval) the next one waits for your approval, so two agents cannot bounce a
// thread between them for ever. A turn that ends without passing the thread on while nobody is driving it (you gave
// it work and left it, it moved on its own, or a schedule started it; not while you talk in it) waits for you.
//
// Standing instructions: text you write per agent in the Team settings, which goes with the work every time a thread
// reaches that agent (the prompt that starts a thread, every hand-over to it), as your words. They are how an agent
// learns what you allowed it once and for all (say, to merge what it approved); a reviewer that checks an agent's
// actions against what the user asked (Codex's auto review) counts only the user's own messages, not system prompts.
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { RpcError } from './acp.mjs';

/** How long an agent may take over its handoff note before the hand-over fails (it stays with that agent). */
export const NOTE_TIMEOUT_MS = 20 * 60 * 1000;
const MAX_ENTRIES = 200;
const MAX_TEXT = 8000;
/** how long a turn change waits before the board goes out (a turn handing straight to a queued one is one change) */
const BUSY_PUSH_MS = 300;
/** Done threads count on the board for the day they were done; they are dropped after a week. */
const KEEP_DONE_MS = 7 * 24 * 3600 * 1000;
/** How often schedules are checked; and how long a run that could not start waits before it tries again. */
export const SCHEDULE_TICK_MS = 30 * 1000;
export const SCHEDULE_RETRY_MS = 5 * 60 * 1000;
/** Automatic hand-overs in a row before the next one waits for your approval. */
export const AUTO_LIMIT = 6;
/** The longest standing instructions of one agent. */
export const MAX_STANDING = 4000;
/** The bridge's own MCP server in thread conversations (extensions.mjs keeps the name for it). */
export const TEAM_SERVER = 'team';
const WEEKDAYS = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];

const pad = n => String(n).padStart(2, '0');
/** "2026-12-08" in local time */
export const dayKey = ms => { const d = new Date(ms); return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate()); };
/** "8:30" or "08:30" -> "08:30"; null when it is not a time of day */
export function parseTime(s) {
  const m = /^\s*([01]?\d|2[0-3]):([0-5]\d)\s*$/.exec(String(s ?? ''));
  return m ? pad(+m[1]) + ':' + m[2] : null;
}
/** The schedule's time on the day of ms (local), as ms. */
function slotOn(s, ms) {
  const d = new Date(ms);
  const [h, m] = s.time.split(':').map(Number);
  d.setHours(h, m, 0, 0);
  return d.getTime();
}
const runsOn = (s, ms) => !s.days || s.days.includes(new Date(ms).getDay());

const clip = (s, n = MAX_TEXT) => { const t = String(s ?? '').trim(); return t.length > n ? t.slice(0, n) + '…' : t; };
const firstLine = (s, n = 80) => clip(String(s ?? '').trim().split('\n').find(l => l.trim()) ?? '', n);
const key = (agentId, sessionId) => agentId + ' ' + sessionId;
const subagentOf = u => u?._meta?.leash?.subagent ?? null;

/**
 * Pictures and attached files that go with something you say in a thread (or a hand-over), as ACP prompt blocks:
 * images as {mimeType, data} (base64), attachments as resource_link blocks the app uploaded to the agent's computer
 * first (bridge/upload). Also what the timeline keeps of them: the files' names and places and how many pictures,
 * never the pictures themselves (team.json stays small).
 */
export function extraBlocks(images, attachments) {
  const imgs = (Array.isArray(images) ? images : []).filter(i => typeof i?.data === 'string' && i.data);
  const atts = (Array.isArray(attachments) ? attachments : []).filter(a => a?.type === 'resource_link' && typeof a.uri === 'string' && a.uri);
  const blocks = [
    ...imgs.map(i => ({ type: 'image', mimeType: String(i.mimeType || 'image/jpeg'), data: i.data })),
    ...atts.map(a => ({ type: 'resource_link', uri: a.uri, name: String(a.name || path.basename(a.uri)),
      ...(a.mimeType ? { mimeType: String(a.mimeType) } : {}), ...(a.size != null ? { size: a.size } : {}) })),
  ];
  const files = atts.map(a => ({ name: String(a.name || path.basename(a.uri)), uri: a.uri, ...(a.size != null ? { size: a.size } : {}) }));
  return { blocks, seen: { ...(files.length ? { files } : {}), ...(imgs.length ? { images: imgs.length } : {}) } };
}
const within = (p, root) => p === root || p.startsWith(root.endsWith('/') ? root : root + '/');

export const TEAM_CLIENT = 'team';

/** Who is working on a board: members' and threads' running flags. */
const busyOf = b => JSON.stringify([b.members.map(m => [m.id, m.working]), b.threads.map(t => [t.id, t.running])]);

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
  constructor({ hubs, order, file = null, log = () => {}, broadcast = () => {}, noteTimeoutMs = NOTE_TIMEOUT_MS, now = () => Date.now(), scheduleTickMs = SCHEDULE_TICK_MS }) {
    Object.assign(this, { hubs, order, file, log, broadcast, noteTimeoutMs, now });
    this.autoLimit = AUTO_LIMIT;
    /** agentId -> your standing instructions for it (see the top of this file) */
    this.standing = {};
    this.threads = new Map();
    /** id -> schedule (see schedule()) */
    this.schedules = new Map();
    /** schedules whose run is starting right now (a start takes a moment; a check meanwhile must not start another) */
    this.firing = new Set();
    /** Folders that are the same project on different agents' computers: [{agentId: dir}] (learned from hand-overs). */
    this.places = [];
    /** "agentId sessionId" -> threadId (agents pick their own ids) */
    this.bySession = new Map();
    /** conversations the bridge is asking for a handoff note (sessionId -> {itemId}): the turn that answers is the
     *  note, not a timeline entry; a turn that ends while the question still waits behind it is an entry as usual */
    this.asking = new Map();
    /** the stand-in client the bridge's own prompts go out as */
    this.client = { id: TEAM_CLIENT, send() {}, subs: new Set(), internal: true };
    /** threadId -> pictures and files that go with your hand-over, kept out of the thread (and team.json) until the
     *  other agent gets them after the note; a restart meanwhile drops them */
    this.carry = new Map();
    this.#load();
    // conversations of threads from before the team tools: they get them the next time they load
    for (const t of this.threads.values()) for (const [a, sid] of Object.entries(t.sessions)) this.#grant(a, sid);
    for (const h of hubs.values()) h.on('turn_end', s => this.#turnEnded(h, s));
    // a turn starting or ending anywhere changes who is working: the board says so without waiting for a thread change
    for (const h of hubs.values()) h.on('turn', () => this.#busyChanged());
    if (scheduleTickMs > 0) { this.scheduleTimer = setInterval(() => this.tick(), scheduleTickMs); this.scheduleTimer.unref?.(); }
  }

  stop() { clearInterval(this.scheduleTimer); clearTimeout(this.busyTimer); this.saveNow(); }

  // ------------------------------------------------------------------ state

  #load() {
    if (!this.file) return;
    let data;
    try { data = JSON.parse(fs.readFileSync(this.file, 'utf8')); } catch { return; }
    this.places = Array.isArray(data.places) ? data.places : [];
    const limit = data.settings?.autoLimit;
    if (Number.isInteger(limit) && limit >= 0) this.autoLimit = limit;
    for (const [id, text] of Object.entries(data.settings?.standing ?? {})) if (typeof text === 'string' && text.trim()) this.standing[id] = clip(text, MAX_STANDING);
    for (const s of data.schedules ?? []) if (s?.id) this.schedules.set(s.id, s);
    for (const t of data.threads ?? []) {
      // a hand-over the last run was in the middle of did not finish: the thread stays with the agent it came from
      if (t.handoff) this.#fail(t, 'The bridge restarted while ' + this.#label(t.handoff.from) + ' was writing its handoff note.', { quiet: true });
      // a hand-over asked for in a turn the restart cut off: that turn never ended
      delete t.next;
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
      fs.writeFileSync(this.file + '.tmp', JSON.stringify({ version: 1, settings: { autoLimit: this.autoLimit, standing: this.standing }, places: this.places, schedules: [...this.schedules.values()], threads: [...this.threads.values()] }));
      fs.renameSync(this.file + '.tmp', this.file);
    } catch (e) { this.log('team: cannot save threads: ' + e.message); }
  }

  #changed(t) {
    if (t) t.updatedAt = Date.now();
    this.#save();
    const b = this.board();
    this.lastBusy = busyOf(b);
    this.broadcast({ op: 'team', board: b });
  }

  /** Pushes the board when an agent starts or stops working, or a thread's holder does (a short wait folds the burst
   *  of a turn handing straight to a queued one). */
  #busyChanged() {
    if (this.busyTimer) return;
    this.busyTimer = setTimeout(() => {
      this.busyTimer = null;
      const b = this.board();
      const busy = busyOf(b);
      if (busy === this.lastBusy) return;
      this.lastBusy = busy;
      this.broadcast({ op: 'team', board: b });
    }, BUSY_PUSH_MS);
    this.busyTimer.unref?.();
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
      schedules: [...this.schedules.values()].map(s => this.#scheduleView(s)),
      autoLimit: this.autoLimit,
      standing: this.standing,
      updatedAt: Date.now(),
    };
  }

  #view(t) {
    const holderSession = t.holder ? this.hubs.get(t.holder)?.sessions.get(t.sessions[t.holder]) : null;
    const running = !!holderSession?.running;
    // waiting: its holder stopped while nobody drives it, and has not started again
    return { ...t, running, waiting: !!t.waiting && !running && !t.handoff && !t.approval };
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
      case 'team/approve': return this.approve(p);
      case 'team/decline': return this.decline(p);
      case 'team/settings': {
        if (p.autoLimit !== undefined) {
          if (!Number.isInteger(p.autoLimit) || p.autoLimit < 0 || p.autoLimit > 100) throw new RpcError(-32602, 'autoLimit is a whole number from 0 to 100');
          this.autoLimit = p.autoLimit;
        }
        if (p.standing !== undefined) {
          // {agentId: text}: only the agents named change; empty text removes theirs
          if (!p.standing || typeof p.standing !== 'object' || Array.isArray(p.standing)) throw new RpcError(-32602, 'standing is {agentId: text}');
          for (const [id, text] of Object.entries(p.standing)) {
            if (!this.hubs.has(id)) throw new RpcError(-32010, 'unknown agent ' + id);
            if (typeof text !== 'string') throw new RpcError(-32602, 'standing instructions are text');
            if (text.trim().length > MAX_STANDING) throw new RpcError(-32602, 'standing instructions are at most ' + MAX_STANDING + ' characters');
          }
          for (const [id, text] of Object.entries(p.standing)) { if (text.trim()) this.standing[id] = text.trim(); else delete this.standing[id]; }
        }
        this.#changed();
        return { autoLimit: this.autoLimit, standing: this.standing };
      }
      case 'team/done': return this.done(p, true);
      case 'team/reopen': return this.done(p, false);
      case 'team/schedule': return this.schedule(p);
      case 'team/unschedule': {
        if (!this.schedules.delete(p.id)) throw new RpcError(-32049, 'no schedule ' + p.id);
        this.#changed();
        return {};
      }
      case 'team/runSchedule': {
        const s = this.schedules.get(p.id);
        if (!s) throw new RpcError(-32049, 'no schedule ' + p.id);
        if (this.firing.has(s.id)) throw new RpcError(-32050, 'it is starting already');
        return { thread: await this.#fire(s, { manual: true }) };
      }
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
  async start({ agent, cwd, title, text, sessionId, schedule = null, preface = '' }) {
    const h = this.#hub(agent);
    if (sessionId && this.bySession.has(key(agent, sessionId))) throw new RpcError(-32042, 'that conversation is already in a thread');
    const words = String(text ?? '').trim();
    if (!sessionId && !words) throw new RpcError(-32602, 'text required');
    let sid = sessionId, dir = cwd, tools = false;
    if (sid) {
      // a conversation you had already: the team tools come with its next load (this one, when it is not open yet)
      this.#grant(agent, sid);
      const s = await h.ensureLoaded(sid, cwd);
      dir = s.cwd;
      title = title || s.title;
      tools = !!h.extensions?.serves(h.id, sid, TEAM_SERVER);
    } else {
      dir = dir || h.home;
      const r = await h.newSession(this.client, { cwd: dir, teamThread: true });
      sid = r.sessionId;
      tools = (r.extensions ?? []).includes(TEAM_SERVER);
      this.#unwatch(h, sid);
    }
    const now = Date.now();
    const t = { id: crypto.randomBytes(6).toString('hex'), title: clip(title || firstLine(words, 60) || 'Untitled', 120), createdAt: now, updatedAt: now,
      holder: agent, usual: agent, from: null, heldSince: now, borrowedFrom: null, handoff: null, error: null,
      sessions: { [agent]: sid }, cwds: { [agent]: dir }, participants: [agent], retired: [], step: words ? firstLine(words) : '', doneAt: null, entries: [],
      // given work and left to it: a turn that ends without passing it on waits for you
      auto: 0, unattended: !!words, waiting: null, approval: null, next: null,
      ...(schedule ? { schedule } : {}) };
    this.threads.set(t.id, t);
    this.#index(t);
    if (words) {
      this.#entry(t, 'you', { text: clip(words) });
      this.#prompt(t, agent, [preface, standingText(this.standing[agent]), tools ? TEAM_HINT : '', words].filter(Boolean).join('\n\n'));
    }
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  // ------------------------------------------------------------------ schedules

  /**
   * Creates a schedule (no id) or changes one: agent, cwd, text, time ("08:30", this computer's clock), days (null: every
   * day; or weekday numbers, 0 = Sunday), title, enabled. A schedule made (or moved to a time) that has passed today
   * first runs on its next day.
   */
  schedule(p) {
    const old = p.id ? this.schedules.get(p.id) : null;
    if (p.id && !old) throw new RpcError(-32049, 'no schedule ' + p.id);
    const s = old ? { ...old } : { id: crypto.randomBytes(6).toString('hex'), createdAt: this.now(), enabled: true, lastRunDay: null, lastRunAt: null, lastThreadId: null, error: null };
    if (p.agent !== undefined) {
      if (!this.hubs.has(p.agent)) throw new RpcError(-32010, 'unknown agent ' + p.agent);
      s.agent = p.agent;
    }
    if (!s.agent) throw new RpcError(-32602, 'agent required');
    if (p.text !== undefined) s.text = clip(p.text);
    if (!s.text) throw new RpcError(-32602, 'text required');
    if (p.time !== undefined) {
      const time = parseTime(p.time);
      if (!time) throw new RpcError(-32602, 'time must be HH:MM');
      s.time = time;
    }
    if (!s.time) throw new RpcError(-32602, 'time required');
    if (p.days !== undefined) {
      const days = p.days == null ? null : [...new Set(p.days)].filter(d => Number.isInteger(d) && d >= 0 && d <= 6).sort();
      if (days && !days.length) throw new RpcError(-32602, 'days must name at least one weekday (0 = Sunday)');
      s.days = days && days.length === 7 ? null : days;
    }
    s.days ??= null;
    if (p.cwd !== undefined || !old) s.cwd = String(p.cwd ?? '').trim() || this.hubs.get(s.agent).home;
    if (p.title !== undefined || !old) s.title = clip(String(p.title ?? '').trim() || firstLine(s.text, 60), 120);
    if (p.enabled !== undefined) s.enabled = !!p.enabled;
    // from when it may run: a time that has passed already today waits for its next day
    if (!old || s.time !== old.time || String(s.days) !== String(old.days) || (s.enabled && !old.enabled)) s.armedAt = this.now();
    if (!s.enabled) s.error = null;
    s.updatedAt = this.now();
    // the same object: a run starting meanwhile marks the day on the schedule that is kept
    if (old) Object.assign(old, s); else this.schedules.set(s.id, s);
    this.#changed();
    return { schedule: this.#scheduleView(old ?? s) };
  }

  /** Starts every schedule that is due. Runs on a timer; tests call it with their own clock (this.now). */
  tick() {
    const now = this.now();
    for (const s of this.schedules.values()) if (this.#due(s, now)) this.#fire(s).catch(() => {});
  }

  #due(s, now) {
    if (!s.enabled || this.firing.has(s.id) || s.lastRunDay === dayKey(now) || !runsOn(s, now)) return false;
    const slot = slotOn(s, now);
    if (now < slot || slot < (s.armedAt ?? 0)) return false;
    // a run that could not start tries again a while later
    return !(s.error && s.error.at >= slot && now - s.error.at < SCHEDULE_RETRY_MS);
  }

  /** When it runs next: today's time while that is still to come or could not start yet, or a coming day's. */
  #next(s, now = this.now()) {
    if (!s.enabled) return null;
    for (let i = 0; i <= 7; i++) {
      const d = new Date(now); d.setDate(d.getDate() + i);
      const slot = slotOn(s, d.getTime());
      if (!runsOn(s, slot) || slot < (s.armedAt ?? 0)) continue;
      if (i === 0 && s.lastRunDay === dayKey(now)) continue;
      return slot;
    }
    return null;
  }

  #scheduleView(s) { return { ...s, next: this.#next(s), starting: this.firing.has(s.id) }; }

  /** Starts a schedule's thread. manual (Run Now): an extra run that leaves the day's own run as it is. */
  async #fire(s, { manual = false } = {}) {
    this.firing.add(s.id);
    const at = this.now();
    try {
      const { thread } = await this.start({ agent: s.agent, cwd: s.cwd, title: s.title + ' · ' + dayKey(at), text: s.text,
        schedule: { id: s.id, at, ...(manual ? { manual: true } : {}) }, preface: schedulePreface(s, at, manual) });
      if (!manual) s.lastRunDay = dayKey(at);
      s.lastRunAt = at;
      s.lastThreadId = thread.id;
      s.error = null;
      this.log('team: schedule "' + s.title + '" started thread ' + thread.id);
      this.#changed();
      return thread;
    } catch (e) {
      const again = s.error?.text === e.message;
      s.error = { text: e.message, at };
      // said once, not at every try
      if (!again) this.log('team: schedule "' + s.title + '" could not start: ' + e.message);
      this.#changed();
      if (manual) throw e;
      return null;
    } finally {
      this.firing.delete(s.id);
    }
  }

  /** Something you say in a thread: to whoever holds it, in that agent's conversation. */
  async send({ threadId, text, images, attachments }) {
    const t = this.#thread(threadId);
    const words = String(text ?? '').trim();
    const extra = extraBlocks(images, attachments);
    if (!words && !extra.blocks.length) throw new RpcError(-32602, 'text or attachment required');
    if (!t.holder) throw new RpcError(-32043, 'nobody holds this thread: hand it to an agent');
    if (t.handoff) throw new RpcError(-32044, 'wait for the hand-over to finish');
    this.#hub(t.holder);
    this.#touched(t);
    this.#entry(t, 'you', { text: clip(words), ...extra.seen });
    t.error = null;
    this.#prompt(t, t.holder, [...(words ? [{ type: 'text', text: words }] : []), ...extra.blocks]);
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  /**
   * Gives a thread to agent "to". The one holding it writes a handoff note first (its turn, in its conversation);
   * then "to" gets the note and your question. fresh: in a new conversation of its own even if it has one in the
   * thread, which is how the holder itself carries on with a clean context. images / attachments (see extraBlocks)
   * go to "to" with the note. Resolves at once; the board follows.
   */
  async handOver({ threadId, to, question = '', cwd, fresh = false, images, attachments }) {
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
    this.#touched(t);
    // a hand-over its holder asked for in the turn it is in gives way to yours
    t.next = null;
    const extra = extraBlocks(images, attachments);
    this.#moveTo(t, to, { question: q, fresh, seen: extra.seen });
    if (from) {
      t.handoff = { from, to, question: q, startedAt: Date.now(), cwd: dir, ...(fresh ? { fresh: true } : {}) };
      if (extra.blocks.length) this.carry.set(t.id, extra.blocks); else this.carry.delete(t.id);
      this.#changed(t);
      this.#runHandOver(t).catch(e => this.log('team: hand-over failed: ' + e.message));
    } else {
      this.#changed(t);
      this.#give(t, to, dir, { note: null, from: null, question: q, extra: extra.blocks }).catch(e => this.#failGive(t, e));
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
    this.#touched(t);
    t.next = null;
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
    const extra = this.carry.get(t.id) ?? [];
    this.carry.delete(t.id);
    this.#changed(t);
    try { await this.#give(t, h.to, h.cwd, { note, from: h.from, question: h.question, fresh: !!h.fresh, extra }); }
    catch (e) { this.#failGive(t, e); }
  }

  /** "to" takes the thread: its own conversation in it carries on, or a new one starts with the note. */
  async #give(t, to, dir, { note, from, question, fresh = false, auto = false, extra = [] }) {
    const h = this.#hub(to);
    const back = !!t.sessions[to] && !fresh;
    if (!back) {
      const r = await h.newSession(this.client, { cwd: dir, teamThread: true });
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
    // a conversation that is open now has the tools only if it was opened with them; one that is not opens with them
    const sid = t.sessions[to];
    const tools = !!h.extensions?.names(h.id, sid).includes(TEAM_SERVER) && (!h.sessions.get(sid)?.loaded || h.extensions.serves(h.id, sid, TEAM_SERVER));
    const given = packet({ title: t.title, from: from && this.#label(from), note, question, back, sameComputer, self: from === to, auto, tools });
    this.#prompt(t, to, [{ type: 'text', text: [standingText(this.standing[to]), given].filter(Boolean).join('\n\n') }, ...extra]);
    this.#changed(t);
  }

  /** Who holds the thread now, for a hand-over (yours or an agent's): the thread's timeline and lanes follow it. */
  #moveTo(t, to, { question, fresh = false, auto = false, seen = {} }) {
    const from = t.holder;
    // what a hand-over that does not happen puts back
    t.undo = { holder: t.holder, from: t.from, heldSince: t.heldSince, borrowedFrom: t.borrowedFrom };
    this.#entry(t, 'handoff', { from, to, question, ...(fresh ? { fresh: true } : {}), ...(auto ? { auto: true } : {}), ...seen });
    if (!t.participants.includes(to)) t.participants.push(to);
    t.from = from;
    t.holder = to;
    t.heldSince = Date.now();
    t.waiting = null;
    // back home: no longer borrowed; otherwise it stays borrowed from where it started. The agents' own passing is
    // the work's flow, nothing you borrowed.
    if (auto) t.borrowedFrom = null;
    else if (from) { const home = t.borrowedFrom ?? from; t.borrowedFrom = to === home ? null : home; }
    return from;
  }

  /** You did something in the thread: the automatic hand-overs count from zero again, and you drive it. */
  #touched(t) {
    t.auto = 0;
    t.unattended = false;
    t.waiting = null;
    if (t.approval) {
      this.#entry(t, 'event', { agent: null, text: 'The hand-over to ' + this.#label(t.approval.to) + ' that waited for you is dropped.' });
      t.approval = null;
    }
  }

  /** The team tools for an existing conversation of the thread (it gets them when it loads next). */
  #grant(agent, sessionId) {
    const h = this.hubs.get(agent);
    h?.extensions?.grant?.(h.id, sessionId, TEAM_SERVER, { agent });
  }

  // ------------------------------------------------------------------ hand-overs the agents ask for

  /** The team tools as an agent sees them (agent: whose conversation). */
  toolDefs(agent) {
    const members = this.order.map(id => {
      const h = this.hubs.get(id);
      const me = this.hubs.get(agent);
      const notes = [id === agent ? 'you: a fresh conversation of yours' : '', id !== agent && (h.remote || me?.remote) ? 'on another computer' : ''].filter(Boolean);
      return id + ' (' + h.label + (notes.length ? '; ' + notes.join(', ') : '') + ')';
    });
    return [
      { name: 'hand_over', title: 'Hand Over',
        description: 'Pass this Leash thread to another agent of the team when your part is done and the user\'s instructions (or the thread so far) say who takes it on. '
          + 'Team: ' + members.join(', ') + '. '
          + 'It happens when your turn ends: end your turn right after calling it, without working on. '
          + 'The note is all the other agent gets of your conversation: the goal, what you did and what is left, the files and branch, decisions and why, and anything open. '
          + 'An agent on another computer cannot see uncommitted changes: push a branch first and name it in the note. '
          + (this.autoLimit ? 'After ' + this.autoLimit + ' automatic hand-overs in a row the user approves the one after.' : 'The user approves every automatic hand-over.'),
        inputSchema: { type: 'object', properties: {
          to: { type: 'string', enum: [...this.order], description: 'The agent that takes it on' },
          note: { type: 'string', description: 'Your handoff note' },
          question: { type: 'string', description: 'What you want that agent to do, in a line (a review, a fix, a decision)' },
        }, required: ['to', 'note'] } },
      { name: 'finish', title: 'Finish',
        description: 'Mark this Leash thread done when the whole work is finished (merged, shipped, or nothing is left to do). It happens when your turn ends.',
        inputSchema: { type: 'object', properties: { summary: { type: 'string', description: 'How it ended, in a line' } } } },
    ];
  }

  /** A team tool called in agent's conversation sessionId. Resolves the tool's answer (text, or an error the agent reads). */
  toolCall(agent, sessionId, tool, args = {}) {
    const no = text => ({ content: [{ type: 'text', text }], isError: true });
    const t = this.threads.get(this.bySession.get(key(agent, sessionId)));
    if (!t) return no('This conversation is not in a Leash thread.');
    if (t.sessions[agent] !== sessionId) return no('This is an earlier conversation of the thread; it carries on elsewhere.');
    if (t.doneAt) return no('The thread is done.');
    if (t.holder !== agent) return no(this.#label(t.holder) + ' holds this thread now, not you.');
    if (t.handoff || this.asking.has(sessionId)) return no('The user is handing this thread over already.');
    if (t.approval) return no('A hand-over of this thread waits for the user already.');
    if (tool === 'finish') {
      t.next = { finish: true, summary: clip(args.summary, 500), at: Date.now() };
      this.#changed(t);
      return 'The thread is marked done when this turn ends.';
    }
    if (tool !== 'hand_over') return no('Unknown tool: ' + tool);
    const to = this.order.find(id => id === args.to) ?? this.order.find(id => this.#label(id).toLowerCase() === String(args.to ?? '').trim().toLowerCase());
    if (!to) return no('No agent "' + args.to + '" on the team. Team: ' + this.order.join(', ') + '.');
    const note = clip(args.note);
    if (!note) return no('Write a handoff note: the other agent sees nothing else of this conversation.');
    if (this.hubs.get(to).agentState !== 'ready') return no(this.#label(to) + ' is not running, so it cannot take the thread. Tell the user.');
    t.next = { to, note, question: clip(args.question, 2000), fresh: to === agent, at: Date.now() };
    this.#changed(t);
    const waits = (t.auto ?? 0) >= this.autoLimit;
    return (waits
      ? 'It waits for the user\'s approval: ' + (t.auto ?? 0) + ' automatic hand-overs in a row. '
      : 'It goes to ' + this.#label(to) + (to === agent ? ' (a fresh conversation)' : '') + ' when this turn ends. ')
      + 'End your turn now, with a line on what you passed on.';
  }

  /** What the holder asked for in the turn that just ended: done, a hand-over, or a hand-over waiting for you. */
  #carryOut(t, from, next) {
    if (next.finish) {
      t.doneAt = Date.now();
      this.#entry(t, 'event', { agent: from, text: 'finished', ...(next.summary ? { detail: next.summary } : {}) });
      return;
    }
    const { to, note, question, fresh } = next;
    this.#entry(t, 'agent', { agent: from, text: note, note: true, work: null });
    let reason = null, why = '';
    const dir = this.#placeFor(t, to);
    if ((t.auto ?? 0) >= this.autoLimit) { reason = 'limit'; why = (t.auto ?? 0) + ' automatic hand-overs in a row'; }
    else if (this.hubs.get(to)?.agentState !== 'ready') { reason = 'offline'; why = this.#label(to) + ' is not running'; }
    else if (!dir) { reason = 'folder'; why = this.#label(to) + ' works on another computer: say which folder there has this project'; }
    if (reason) {
      t.approval = { from, to, note, question, fresh, reason, why, at: Date.now() };
      this.log('team: ' + this.#label(from) + ' asks to hand "' + t.title + '" to ' + this.#label(to) + '; it waits for you (' + why + ')');
      return;
    }
    this.#pass(t, { to, dir, note, question, fresh });
  }

  /** An agent's hand-over goes ahead (count: it counts toward autoLimit; one you approved does not). */
  #pass(t, { to, dir, note, question, fresh, count = true }) {
    const from = this.#moveTo(t, to, { question, fresh, auto: true });
    t.error = null;
    t.unattended = true;
    if (count) t.auto = (t.auto ?? 0) + 1;
    this.#give(t, to, dir, { note, from, question, fresh, auto: true }).catch(e => this.#failGive(t, e));
  }

  /** Lets a hand-over that waits for you go ahead, to the agent it named or to another one (to); cwd: a folder for an
   *  agent on another computer, as with team/handOver. The automatic hand-overs count from zero again. */
  async approve({ threadId, to, cwd }) {
    const t = this.#thread(threadId);
    const a = t.approval;
    if (!a) throw new RpcError(-32051, 'nothing waits for approval in this thread');
    const target = to || a.to;
    this.#hub(target);
    const dir = this.#placeFor(t, target, cwd);
    if (!dir) throw new RpcError(-32047, this.#label(target) + ' works on another computer: say which folder there has this project', { needsFolder: true, agent: target });
    t.approval = null;
    t.auto = 0;
    this.#entry(t, 'event', { agent: null, text: 'approved' });
    this.#pass(t, { to: target, dir, note: a.note, question: a.question, fresh: a.fresh || target === a.from, count: false });
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  /** The hand-over that waits for you does not happen: the agent that asked keeps the thread, and you drive it. */
  decline({ threadId }) {
    const t = this.#thread(threadId);
    const a = t.approval;
    if (!a) throw new RpcError(-32051, 'nothing waits for approval in this thread');
    t.approval = null;
    this.#touched(t);
    this.#entry(t, 'event', { agent: null, text: 'declined', detail: this.#label(a.to) });
    this.#changed(t);
    return { thread: this.#view(t) };
  }

  #failGive(t, e) {
    this.#fail(t, this.#label(t.holder) + ' could not take it over: ' + e.message);
    // nobody drives it: the agent it stays with waits for you
    if (t.unattended && t.holder) t.waiting = { agent: t.holder, at: Date.now() };
    this.#changed(t);
  }

  /** A hand-over that did not happen: the thread goes back to the agent it came from (or to nobody), with why. */
  #fail(t, why, { quiet = false } = {}) {
    this.carry.delete(t.id);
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

  /** A prompt from the thread into agent's conversation in it (text, or ACP prompt blocks); the agent works on in the
   *  background. */
  #prompt(t, agent, content) {
    const h = this.hubs.get(agent);
    const sid = t.sessions[agent];
    const prompt = Array.isArray(content) ? content : [{ type: 'text', text: content }];
    (async () => {
      await h.ensureLoaded(sid, t.cwds[agent]);
      await h.prompt(this.client, { sessionId: sid, prompt });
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
      const sending = h.prompt(this.client, { sessionId, prompt: [{ type: 'text', text }], ...(h.steers ? { steer: true } : {}) });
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
    // you said something in its conversation itself: you drive it
    if (sum.you) this.#touched(t);
    const next = t.next;
    t.next = null;
    if (t.holder === h.id && !t.handoff && !t.doneAt) {
      const normal = !['cancelled', 'error', 'agent_exited'].includes(s.lastStopReason);
      if (next && normal) this.#carryOut(t, h.id, next);
      else {
        if (next) this.#entry(t, 'event', { agent: h.id, text: next.finish ? 'Its turn did not end normally, so the thread stays open.' : 'Its turn did not end normally, so the hand-over to ' + this.#label(next.to) + ' did not happen.' });
        if (t.unattended && !t.approval) t.waiting = { agent: h.id, at: Date.now() };
      }
    }
    // the hub says the turn ended before it marks the conversation idle: the board goes out once it has
    setImmediate(() => this.#changed(t));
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

/** What goes before a schedule's message, so the agent knows when it runs ("yesterday" is then plain) and that the
 *  user is probably not watching. */
export function schedulePreface(s, at, manual = false) {
  const d = new Date(at);
  const names = { '1,2,3,4,5': 'every weekday', '0,6': 'every weekend day' };
  const days = !s.days ? 'every day' : names[String(s.days)] ?? 'every ' + s.days.map(n => WEEKDAYS[n]).join(', ');
  let tz = '';
  try { tz = Intl.DateTimeFormat().resolvedOptions().timeZone; } catch {}
  return [
    '[Leash] ' + (manual ? 'The user started this run of a schedule by hand' : 'A schedule the user set up started this thread') + ': "' + s.title + '", ' + days + ' at ' + s.time + '.',
    'It is now ' + WEEKDAYS[d.getDay()] + ' ' + dayKey(at) + ' ' + pad(d.getHours()) + ':' + pad(d.getMinutes()) + (tz ? ' (' + tz + ')' : '') + ' on this computer.',
    manual ? '' : 'The user is probably not watching as it starts and reads your answer in the thread later: work on your own, and ask only what you cannot decide yourself.',
  ].filter(Boolean).join('\n');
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

/** What the agent taking a thread over is given. auto: the agent that had it passed it on (not the user); tools: this
 *  conversation has the team tools. */
export function packet({ title, from, note, question, back, sameComputer = true, self = false, auto = false, tools = false }) {
  const lines = [];
  const hint = tools ? ['', TEAM_HINT.replace('[Leash] ', '')] : [];
  if (self) {
    lines.push(auto
      ? '[Leash] You passed this work on to a fresh conversation of yours, to carry on with a clean context: ' + title + '.'
      : '[Leash] You are carrying on this work in a fresh conversation (the user started over with a clean context): ' + title + '.');
    if (question) lines.push((auto ? 'What you meant to do next: ' : 'What the user wants from you: ') + question);
    if (note) lines.push('', 'The handoff note you wrote in your earlier conversation:', note);
    lines.push(...hint, '', 'Carry on from here.');
    return lines.join('\n');
  }
  const asker = auto ? from : 'the user';
  if (!from) lines.push('[Leash] The user gave you this work: ' + title + '.');
  else if (back) lines.push('[Leash] ' + from + ' worked on this after you, and ' + (auto ? 'hands it back to you' : 'the user hands it back to you') + ': ' + title + '.');
  else lines.push(auto ? '[Leash] ' + from + ' handed you this work: ' + title + '.' : '[Leash] The user handed you this work from ' + from + ': ' + title + '.');
  if (question) lines.push('What ' + asker + ' wants from you: ' + question);
  if (note) lines.push('', from + '\'s handoff note:', note);
  if (from && !sameComputer) lines.push('', from + ' works on another computer: fetch the branch its note names before you start.');
  lines.push(...hint, '', 'Carry on from here.');
  return lines.join('\n');
}

/** Your standing instructions for an agent as they go out with its work ('' when there are none). */
export function standingText(text) {
  const words = String(text ?? '').trim();
  return words ? '[Leash] Standing instructions from the user, written in Leash\'s Team settings for you and sent with your work in every thread:\n' + words : '';
}

/** What a thread conversation with the team tools is told (its first prompt, every hand-over, its system prompt). */
export const TEAM_HINT = '[Leash] This is a thread of the Leash team. When your part is done and the user\'s instructions (or the thread so far) say who takes it on, '
  + 'pass it on with the hand_over tool of the "team" server; when the whole work is done, end it with finish. Otherwise end your turn and the user decides.';

/** The bridge's own extension (extensions.mjs): the team tools, in conversations created for a thread or granted to
 *  one (Team.#grant). team(): the Team, which is made after the hubs. */
export function teamExtension(team) {
  return {
    name: TEAM_SERVER,
    title: 'Leash Team',
    attach: ({ agentId, thread }) => (thread ? { agent: agentId } : null),
    instructions: () => TEAM_HINT.replace('[Leash] ', ''),
    tools: binding => team()?.toolDefs(binding?.agent) ?? [],
    call: (tool, args, { agentId, sessionId }) => {
      const t = team();
      if (!t) throw new Error('the Team board is not running');
      return t.toolCall(agentId, sessionId, tool, args);
    },
  };
}
