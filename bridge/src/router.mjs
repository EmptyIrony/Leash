// Routes phone clients across several agent hubs (Antigravity, Claude Code, …).
import { RpcError } from './acp.mjs';
import { Team } from './team.mjs';

/** How often connected clients get the session list again, if it changed (conversations started on the computer). */
const SESSION_SYNC_MS = 30000;
/** After a turn or a new conversation here: long enough for the agent to have written it down. */
const SESSION_SYNC_SOON_MS = 1000;
/** An agent that has not answered a sync's list by then is left out of it, so the others still go out. */
const SESSION_SYNC_TIMEOUT_MS = 20000;

/** `promise`, or a failure after `ms` (0: however long it takes). */
function within(promise, ms) {
  if (!ms) return promise;
  let timer;
  const late = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error('timed out')), ms); });
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
}

export class Router {
  constructor({ hubs, log = () => {}, teamFile = null, noteTimeoutMs, sessionSyncMs = SESSION_SYNC_MS, sessionSyncSoonMs = SESSION_SYNC_SOON_MS }) {
    if (!hubs?.length) throw new Error('router needs at least one hub');
    this.hubs = new Map(hubs.map(h => [h.id, h]));
    this.order = hubs.map(h => h.id);
    this.clients = new Set();
    this.nextClientId = 1;
    this.owner = new Map();          // sessionId -> hub id
    this.log = log;
    // threads that agents pass between them (the Team board), across every hub
    this.team = new Team({ hubs: this.hubs, order: this.order, file: teamFile, log, noteTimeoutMs, broadcast: m => this.broadcast(m) });
    // the session list, pushed ({op: 'sessions'}) when it changed: every sessionSyncMs, and soon after something here
    this.syncSoonMs = sessionSyncSoonMs;
    this.syncedList = null;          // JSON of what was last pushed
    this.listVersion = 0;            // moves when a list being gathered is already out of date
    this.syncing = false;
    this.syncTimer = null;
    this.soonTimer = null;
    if (sessionSyncMs > 0) {
      this.syncTimer = setInterval(() => this.syncSessions(), sessionSyncMs);
      this.syncTimer.unref?.();
      const changed = () => { this.listVersion++; this.syncSoon(); };
      for (const h of hubs) { h.on('created', changed); h.on('turn', changed); }
    }
  }

  broadcast(msg) { for (const c of this.clients) c.send(msg); }

  /** A Mac with someone at it is connected ({op: 'presence', desk: true}): it alerts, the phones hold back. */
  get deskAttended() {
    for (const c of this.clients) if (c.desk) return true;
    return false;
  }

  /** Tell every client when that changes ({op: 'desk', attended}); `ready` carries it as `desk`. */
  deskChanged() {
    const now = this.deskAttended;
    if (now === !!this.lastDesk) return;
    this.lastDesk = now;
    this.broadcast({ op: 'desk', attended: now });
  }

  syncSoon() {
    if (this.soonTimer) return;
    this.soonTimer = setTimeout(() => { this.soonTimer = null; this.syncSessions(); }, this.syncSoonMs);
    this.soonTimer.unref?.();
  }

  /** Gather the merged list once for everyone connected and send it if it differs from the last one sent. */
  async syncSessions() {
    if (!this.clients.size || this.syncing) return;
    this.syncing = true;
    const version = this.listVersion;
    try {
      const r = await this.listAll(null, {}, { timeoutMs: SESSION_SYNC_TIMEOUT_MS });
      // a turn or a new conversation while we were asking: this one would undo it on screen
      if (version !== this.listVersion) return this.syncSoon();
      const { errors } = r._leash;
      const json = JSON.stringify([r.sessions, errors]);
      if (json === this.syncedList) return;
      this.syncedList = json;
      this.broadcast({ op: 'sessions', sessions: r.sessions, errors });
    } catch (e) {
      this.log('session sync failed: ' + e.message);
    } finally {
      this.syncing = false;
    }
  }

  /** New conversations without an agent go to the first agent that can run here (a missing one is skipped). */
  get defaultId() { return this.order.find(id => !this.hubs.get(id).unavailable) ?? this.order[0]; }

  get agentState() { return this.hubs.get(this.defaultId).agentState; }

  addClient(send, meta = {}) {
    const client = { id: this.nextClientId++, send, subs: new Set(), ...meta };
    this.clients.add(client);
    for (const h of this.hubs.values()) h.attachClient(client);
    send({ op: 'ready', ...this.info() });
    return client;
  }

  removeClient(client) {
    this.clients.delete(client);
    if (!this.clients.size) this.syncedList = null;
    for (const h of this.hubs.values()) h.removeClient(client);
    this.deskChanged();   // the Mac went away (closed, asleep, its socket timed out)
  }

  info() {
    const hubs = this.order.map(id => this.hubs.get(id));
    const first = this.hubs.get(this.defaultId).info();
    return {
      bridge: { ...first.bridge, multiAgent: true, team: true },
      agent: first.agent,                              // legacy single-agent field
      agents: hubs.map(h => h.agentSummary()),
      pending: hubs.flatMap(h => [...h.pending.values()].map(p => h.pendingMsg(p))),
      running: hubs.flatMap(h => h.info().running),   // a turn waiting on its subagents counts
      quota: first.quota,
      team: this.team.board(),
      desk: this.deskAttended,
    };
  }

  hubFor(params = {}) {
    const sid = params.sessionId;
    // the hub that already knows a session wins over a client's guess
    if (sid) {
      const known = this.owner.get(sid);
      if (known) return this.hubs.get(known);
      for (const h of this.hubs.values()) if (h.ownsSession(sid)) return h;
    }
    if (params.agent) {
      const h = this.hubs.get(params.agent);
      if (!h) throw new RpcError(-32010, 'unknown agent ' + params.agent);
      return h;
    }
    return this.hubs.get(this.defaultId);
  }

  async handleCall(client, method, params = {}) {
    if (method === 'bridge/info') return this.info();
    if (method === 'bridge/agents') return { agents: this.order.map(id => this.hubs.get(id).agentSummary()) };
    if (method.startsWith('team/')) return this.team.handle(client, method, params ?? {});
    const { agent, ...rest } = params ?? {};

    if (method === 'session/list' && !agent) return this.listAll(client, rest);
    // request keys carry their hub ("claude:r3"), like replies
    // (a turn end names its hub as `agent`)
    if (method === 'bridge/noticed') {
      const hub = this.hubs.get(String(rest.key ?? '').split(':')[0]) ?? (agent && this.hubs.get(agent)) ?? this.hubs.get(this.defaultId);
      return hub.handleCall(client, method, rest);
    }

    const hub = this.hubFor(params);
    const r = await hub.handleCall(client, method, rest);
    if (method === 'session/new' && r?.sessionId) this.owner.set(r.sessionId, hub.id);
    if (method === 'session/list') { for (const s of r?.sessions ?? []) this.owner.set(s.sessionId, hub.id); this.team.mark(r?.sessions); }
    if ((method === 'bridge/attach' || method === 'session/load') && rest.sessionId) this.owner.set(rest.sessionId, hub.id);
    return r;
  }

  /** Merged session list across agents (newest first); an agent that is down just reports an error. */
  async listAll(client, params, { timeoutMs = 0 } = {}) {
    const results = await Promise.all(this.order.map(async id => {
      const h = this.hubs.get(id);
      if (h.agentState !== 'ready') return { id, error: h.agentState + (h.agentError ? ': ' + h.agentError : '') };
      try { return { id, r: await within(h.handleCall(client, 'session/list', params), timeoutMs) }; }
      catch (e) { return { id, error: e.message }; }
    }));
    const sessions = [];
    const errors = {};
    for (const { id, r, error } of results) {
      if (error) { errors[id] = error; continue; }
      for (const s of r?.sessions ?? []) { this.owner.set(s.sessionId, id); sessions.push(s); }
    }
    sessions.sort((a, b) => String(b.updatedAt ?? '').localeCompare(String(a.updatedAt ?? '')));
    this.team.mark(sessions);
    return { sessions, nextCursor: null, _leash: { errors } };
  }

  reply(client, key, result, error) {
    const id = String(key).split(':')[0];
    const hub = this.hubs.get(id) ?? this.hubs.get(this.defaultId);
    return hub.reply(client, key, result, error);
  }

  stop() { clearInterval(this.syncTimer); clearTimeout(this.soonTimer); this.team.stop(); for (const h of this.hubs.values()) h.stop(); }
}
