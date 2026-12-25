#!/usr/bin/env node
// Replay-only fake Leash bridge for Apple unit/integration tests and real-iPhone smoke testing.
// Zero external dependencies; speaks Leash's /health and /ws JSON WebSocket protocol from recorded ACP fixtures.

import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const FIXTURES_DIR = path.resolve(__dirname, '../../../fixtures/chat');

function parseArgs(argv) {
  const out = { host: '127.0.0.1', port: 0, token: 'leash-test-token', projects: null };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--host' && argv[i + 1]) out.host = argv[++i];
    else if (a === '--port' && argv[i + 1]) out.port = Number(argv[++i]);
    else if (a === '--token' && argv[i + 1]) out.token = argv[++i];
    else if (a === '--projects' && argv[i + 1]) out.projects = argv[++i];
  }
  return out;
}

function loadFixture(name) {
  return JSON.parse(fs.readFileSync(path.join(FIXTURES_DIR, `${name}.json`), 'utf8'));
}

const fixtures = {
  smoke: loadFixture('smoke-conversation'),
  liveCrash: loadFixture('live-thought-crash'),
  fullTurn: loadFixture('full-turn-tools-diff'),
  subagent: loadFixture('subagent-and-permission'),
  reconnect: loadFixture('reconnect-and-catchup'),
  queueShell: loadFixture('queue-shell-plan'),
};

const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

function encodeWsFrame(opcode, payloadBuf) {
  const len = payloadBuf.length;
  let header;
  if (len < 126) {
    header = Buffer.alloc(2);
    header[0] = 0x80 | opcode;
    header[1] = len;
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x80 | opcode;
    header[1] = 126;
    header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x80 | opcode;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(len), 2);
  }
  return Buffer.concat([header, payloadBuf]);
}

class WsClient {
  constructor(socket, onMessage, onClose) {
    this.socket = socket;
    this.onMessage = onMessage;
    this.onClose = onClose;
    this.buf = Buffer.alloc(0);
    this.closed = false;
    this.fragOpcode = null;
    this.fragChunks = [];
    this.attachedTo = new Set();

    socket.on('data', chunk => this._onData(chunk));
    socket.on('close', () => this._cleanup());
    socket.on('error', () => this._cleanup());
  }

  sendJson(obj) {
    if (this.closed || this.muted || this.socket.destroyed) return;
    const payload = Buffer.from(JSON.stringify(obj), 'utf8');
    this.socket.write(encodeWsFrame(0x1, payload));
  }

  /** The connection goes, without a word. */
  drop() {
    this.socket.destroy();
    this._cleanup();
  }

  sendPong(payload) {
    if (this.closed || this.muted || this.socket.destroyed) return;
    this.socket.write(encodeWsFrame(0xA, payload));
  }

  close() {
    if (this.closed) return;
    this.closed = true;
    try {
      this.socket.write(encodeWsFrame(0x8, Buffer.alloc(0)));
      this.socket.end();
    } catch {}
    this.onClose();
  }

  _cleanup() {
    if (this.closed) return;
    this.closed = true;
    this.onClose();
  }

  _onData(chunk) {
    this.buf = Buffer.concat([this.buf, chunk]);
    while (this.buf.length >= 2) {
      const b0 = this.buf[0];
      const b1 = this.buf[1];
      const fin = (b0 & 0x80) !== 0;
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;
      let offset = 2;
      if (len === 126) {
        if (this.buf.length < 4) return;
        len = this.buf.readUInt16BE(2);
        offset = 4;
      } else if (len === 127) {
        if (this.buf.length < 10) return;
        len = Number(this.buf.readBigUInt64BE(2));
        offset = 10;
      }
      const maskLen = masked ? 4 : 0;
      if (this.buf.length < offset + maskLen + len) return;

      let payload = this.buf.subarray(offset + maskLen, offset + maskLen + len);
      if (masked) {
        const mask = this.buf.subarray(offset, offset + 4);
        const unmasked = Buffer.alloc(len);
        for (let i = 0; i < len; i++) unmasked[i] = payload[i] ^ mask[i & 3];
        payload = unmasked;
      }
      this.buf = this.buf.subarray(offset + maskLen + len);

      if (opcode === 0x8) {
        this.close();
        return;
      }
      if (opcode === 0x9) {
        this.sendPong(payload);
        continue;
      }
      if (opcode === 0xA) continue;

      if (opcode !== 0x0) {
        this.fragOpcode = opcode;
        this.fragChunks = [payload];
      } else {
        this.fragChunks.push(payload);
      }

      if (fin && this.fragOpcode === 0x1) {
        const text = Buffer.concat(this.fragChunks).toString('utf8');
        this.fragOpcode = null;
        this.fragChunks = [];
        try {
          this.onMessage(JSON.parse(text));
        } catch {}
      }
    }
  }
}

const sleep = ms => new Promise(r => setTimeout(r, ms));

// A frame of a recorded prompt stream, with the id the app gave the prompt on its echo.
function withPromptId(frame, id) {
  const u = frame.update;
  if (frame.op !== 'update' || u?.sessionUpdate !== 'user_message_chunk' || u._meta?.leash?.shell) return frame;
  return { ...frame, update: { ...u, _meta: { ...u._meta, leash: { synthetic: true, ...u._meta?.leash, promptId: id } } } };
}

// Conversations "outbox-…" live as long as this process, whatever happens to a connection (bridge-rs hub/sent.rs in
// small): a prompt id runs once, and what is in a message says how the link treats it, the first time it comes:
//   [lost]    the connection goes before the bridge has it      [cut]   it goes once the bridge has it, before any answer
//   [queue]   it waits in the queue                             [stuck] the bridge takes it and never says anything
//   [gone]    the bridge shows it, and restarts before the agent has it
//   [refuse]  the bridge refuses it (each time)                 [unanswered] taken out of the queue, but the answer is lost
// GET /outbox/<session> tells what ran; /outbox/<session>/elsewhere (someone else writes), /restart (the bridge restarts:
// its queue is gone, and what was under way is unsure), /run (the queue goes out) change it.
const outboxSessions = new Map();
let boot = crypto.randomUUID();

function outboxSession(sid) {
  let s = outboxSessions.get(sid);
  if (!s) {
    s = { epoch: crypto.randomUUID(), seq: 0, events: [], prompts: new Map(), queue: [], ran: [], shells: [], treated: new Set(), stops: [], elsewhere: 0, files: 0 };
    outboxSessions.set(sid, s);
  }
  return s;
}

function record(sid, update) {
  const s = outboxSession(sid);
  s.seq += 1;
  s.events.push({ seq: s.seq, update });
  for (const c of clients) if (c.attachedTo.has(sid)) c.sendJson({ op: 'update', agentId: 'agy', sessionId: sid, epoch: s.epoch, seq: s.seq, update });
}

const textOf = blocks => blocks.filter(b => b.type === 'text').map(b => b.text ?? '').join('\n');

function runPrompt(sid, id, blocks) {
  const s = outboxSession(sid);
  s.ran.push(textOf(blocks));
  s.prompts.set(id, 'running');
  turn(sid, true);
  for (const content of blocks) record(sid, { sessionUpdate: 'user_message_chunk', content, _meta: { leash: { synthetic: true, promptId: id } } });
  record(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: `re: ${textOf(blocks)}` } });
  record(sid, { sessionUpdate: 'leash_turn_stats', stopReason: 'end_turn' });
  s.prompts.set(id, 'done');
  turn(sid, false);
}

// protocol::TurnPush
function turn(sid, running) {
  const push = { op: 'turn', agentId: 'agy', sessionId: sid, running, subagents: 0, bytesPerToken: 4 };
  Object.assign(push, running ? { startedAt: Date.now() } : { stopReason: 'end_turn', turnEndedAt: Date.now() });
  for (const c of clients) if (c.attachedTo.has(sid)) c.sendJson(push);
}

function pushQueue(sid) {
  const s = outboxSession(sid);
  const items = s.queue.map(q => ({ id: `q-${q.id}`, text: textOf(q.blocks), imageCount: 0, fileCount: 0, at: 1, promptId: q.id }));
  for (const c of clients) if (c.attachedTo.has(sid)) c.sendJson({ op: 'queue', agentId: 'agy', sessionId: sid, items });
  return items;
}

// The bridge restarts: a queue is gone, what was under way is unsure, and the log is the agent's (`kept` of it).
function restart(sid, kept) {
  const s = outboxSession(sid);
  boot = crypto.randomUUID();
  s.queue = [];
  for (const [id, state] of s.prompts) if (state === 'queued') s.prompts.delete(id); else if (state === 'running') s.prompts.set(id, 'unsure');
  if (kept < s.seq) { s.events = s.events.filter(e => e.seq <= kept); s.seq = kept; s.epoch = crypto.randomUUID(); }
  for (const c of clients) c.drop();
}

async function outboxCall(client, sid, method, params, ok, err) {
  const s = outboxSession(sid);
  const first = (id, mark, text) => text.includes(mark) && !s.treated.has(id + mark) && s.treated.add(id + mark);
  switch (method) {
    case 'bridge/attach': {
      client.attachedTo.add(sid);
      s.pageBytes = params.pageBytes ?? null;
      const same = params.epoch === s.epoch;
      return ok({
        sessionId: sid, cwd: '/tmp/leash-demo', epoch: s.epoch, lastSeq: s.seq, reset: !same, running: false, subagents: 0,
        lastStopReason: s.ran.length ? 'end_turn' : null, bytesPerToken: 4, title: 'Outbox', autoApprove: false, phoneUse: false, extensions: [],
        queue: s.queue.map(q => ({ id: `q-${q.id}`, text: textOf(q.blocks), imageCount: 0, fileCount: 0, at: 1, promptId: q.id })),
        outbox: params.outbox?.map(id => ({ id, state: s.prompts.get(id) ?? 'unknown' })),
        pending: [], availableCommands: [], configOptions: [], events: same ? s.events.filter(e => e.seq > params.sinceSeq) : s.events,
      });
    }
    case 'session/prompt': {
      const { id, prompt } = params;
      const text = textOf(prompt);
      if (first(id, '[lost]', text)) return client.drop();
      const known = s.prompts.get(id);
      if (known) return ok({ outcome: 'alreadySent', state: known });
      if (params.after && (!params.after.epoch || s.elsewhere > params.after.seq)) return ok({ outcome: 'movedOn' });
      if (text.includes('[refuse]')) return err(-32603, 'refused');
      if (first(id, '[stuck]', text)) { s.prompts.set(id, 'running'); return; }
      if (first(id, '[gone]', text)) {
        const kept = s.seq;
        s.prompts.set(id, 'running');
        turn(sid, true);
        for (const content of prompt) record(sid, { sessionUpdate: 'user_message_chunk', content, _meta: { leash: { synthetic: true, promptId: id } } });
        setTimeout(() => restart(sid, kept), 300);
        return;
      }
      if (text.includes('[queue]')) {
        s.prompts.set(id, 'queued');
        s.queue.push({ id, blocks: prompt });
        if (first(id, '[cut]', text)) return client.drop();
        pushQueue(sid);
        return ok({ outcome: 'queued', id: `q-${id}` });
      }
      if (first(id, '[cut]', text)) { client.attachedTo.delete(sid); runPrompt(sid, id, prompt); return client.drop(); }
      runPrompt(sid, id, prompt);
      return ok({ stopReason: 'end_turn' });
    }
    case 'bridge/unsend': {
      const state = s.prompts.get(params.id);
      if (state !== 'queued' && state) return ok({ state });
      s.queue = s.queue.filter(q => q.id !== params.id);
      s.prompts.set(params.id, 'dropped');
      pushQueue(sid);
      return ok({ state: 'dropped' });
    }
    case 'bridge/unqueue': {
      const q = s.queue.find(q => `q-${q.id}` === params.id);
      if (!q) return err(-32024, 'message already sent', { kind: 'alreadySent' });
      s.queue = s.queue.filter(x => x !== q);
      s.prompts.set(q.id, 'dropped');
      if (first(q.id, '[unanswered]', textOf(q.blocks))) return client.drop();
      pushQueue(sid);
      return ok({ id: params.id, prompt: q.blocks });
    }
    case 'bridge/requeue':
      return err(-32603, 'refused');
    case 'bridge/shell': {
      const { id, command } = params;
      if (command.includes('[refuse]')) return err(-32603, 'refused');
      if (first(id, '[lost]', command)) return client.drop();
      if (s.prompts.has(id)) return err(-32024, 'already sent', { kind: 'alreadySent' });
      s.prompts.set(id, 'done');
      s.shells.push(command);
      if (first(id, '[cut]', command)) return client.drop();
      return ok({ exitCode: 0, timedOut: false, truncated: false, prompted: true });
    }
    case 'bridge/upload':
      s.files += 1;
      return ok({ path: `/tmp/up/${params.name}`, name: params.name, uri: `file:///tmp/up/${params.name}`, size: 1, mimeType: 'text/plain' });
    case 'session/cancel':
      s.stops.push(params.turnStartedAt ?? null);
      return ok({ ok: true });
    case 'bridge/detach':
      client.attachedTo.delete(sid);
      return ok({ ok: true });
    default:
      return err(-32601, `fake bridge does not implement ${method}`);
  }
}

function outboxControl(sid, what) {
  const s = outboxSession(sid);
  if (what === 'elsewhere') {
    record(sid, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'someone else' }, _meta: { leash: { synthetic: true, promptId: crypto.randomUUID() } } });
    s.elsewhere = s.seq;
  }
  if (what === 'run') {
    const queue = s.queue.splice(0);
    pushQueue(sid);
    for (const q of queue) runPrompt(sid, q.id, q.blocks);
  }
  if (what === 'restart') restart(sid, s.seq);
  return { ran: s.ran, shells: s.shells, stops: s.stops, files: s.files, queued: s.queue.length, pageBytes: s.pageBytes };
}

// The link itself, for every connection: GET /link/mute (open ones say nothing any more, no pong either),
// /link/ready/<ms> (new ones wait that long for `ready`), /link (how many connections there were, and are).
const linkState = { readyDelay: 0, opened: 0 };
function linkControl(what, value) {
  if (what === 'mute') for (const c of clients) c.muted = true;
  if (what === 'ready') linkState.readyDelay = Number(value) || 0;
  return { opened: linkState.opened, open: clients.size };
}

function createSessionState() {
  const smokeAttach = structuredClone(fixtures.smoke.attach);
  return {
    smokeEvents: smokeAttach.events,
    smokeSeq: smokeAttach.lastSeq,
    reconnectAttachCount: 0,
  };
}

// An agent as the bridge lists it (bridge-rs protocol::AgentSummary).
function agentSummary(id, label, name, { turbo }) {
  return {
    id, label, state: 'ready', name, imageInput: true, home: '/tmp/leash-smoke',
    steering: true, turbo, btw: true, phoneUse: false, fork: false, canUpdate: false,
  };
}

let projectsMode = null;

function makeProjectsBoard(mode) {
  const now = Date.now();
  const ago = m => now - m * 60_000;
  const stats = { turns: 3, tools: 41, activeMs: 1260000, files: 4, adds: 182, dels: 37, commits: 2, checksPassed: 1, checksFailed: 0 };
  const active = mode === 'running' || mode === 'heavy' || mode === 'heavy-stream';
  const heavy = mode === 'heavy' || mode === 'heavy-stream';
  const task = (id, title, agent, status, created, since, spans, extra = {}) => ({
    id, title, agent, earlier: [], status, statusAt: ago(since), running: status === 'working' && active,
    step: extra.step ?? '', isolation: 'shared', outputs: [], spans: spans.map(([a, b]) => (b == null ? { start: ago(a) } : { start: ago(a), end: ago(b) })),
    stats, createdAt: ago(created), updatedAt: ago(since), ...(extra.wait ? { wait: extra.wait } : {}),
  });
  const tasks = [
    task('t1', '修复 Mac 聊天列表 NSTableView 第 312 行跳动', 'claude', active ? 'working' : 'readyForReview', 96, 9, [[96, 71], [60, 34], [9, active ? null : 2]], { step: active ? '测量重用行高缓存与滚动偏移' : '已修复' }),
    task('t2', '整理 1.4 中英文更新日志与截图', 'agy', active ? 'working' : 'readyForReview', 28, 4, [[28, active ? null : 1]], { step: active ? '归类 23 条提交并校对文案' : '已完成' }),
    ...(heavy ? [
      task('t2b', '核对 Windows 桌面端多窗口分栏焦点切换', 'agy', 'working', 54, 6, [[54, 30], [18, null]], { step: '检查 Compose 键盘事件与剪贴板同步' }),
      task('t2c', '补全协议层断线重连后状态对齐测试', 'claude', 'working', 44, 5, [[44, 22], [11, null]], { step: '运行 bridge-rs 集成场景回归' }),
      task('t2d', '排查远程代理心跳超时后的会话恢复延迟', 'claude', 'working', 36, 3, [[36, 15], [7, null]], { step: '比对 reconnect 帧序号与队列积压' }),
    ] : []),
    task('t3', '商店内购弹窗弱网回调假死排查', 'claude', 'waitingOnYou', 78, 12, [[78, 48], [26, 12]], { wait: { reason: 'permission', at: ago(12), detail: 'xcodebuild test' } }),
    task('t4', 'Live Activity 紧凑态两版对比', 'agy', 'waitingOnYou', 62, 14, [[62, 38], [30, 14]], { wait: { reason: 'decision', at: ago(14), detail: '选 A 还是 B？' } }),
    task('t5', '协议层边界回归测试', 'claude', 'readyForReview', 105, 22, [[105, 65], [50, 22]]),
    task('t6', '清理 bridge-rs 重连残留订阅', 'claude', 'done', 420, 360, [[420, 360]]),
    task('t7', '升级 Rust 依赖检查', 'agy', 'done', 280, 220, [[280, 220]]),
    task('t8', 'Bark 重复推送去重', 'claude', 'done', 170, 125, [[170, 125]]),
    ...(heavy ? [
      task('t9', '修复 Mac 侧边栏折叠状态持久化', 'agy', 'done', 520, 470, [[520, 470]]),
      task('t10', '优化项目时间线缩放与坐标对齐', 'claude', 'done', 340, 295, [[340, 295]]),
      task('t11', '合并 Android 端共享样式资源', 'agy', 'done', 210, 180, [[210, 180]]),
    ] : []),
  ];
  const count = s => tasks.filter(t => t.status === s).length;
  return {
    projects: [{
      id: 'p-bench', name: 'Leash', tint: 'indigo', agent: 'claude', cwd: '/tmp/leash-demo',
      coordinator: {
        sessionId: heavy ? 'live-thought-crash' : 'smoke-1', since: ago(120), running: heavy, pending: 0,
        step: heavy ? '等待 5 个任务回传并汇总检查结果' : '等待任务完成', contextUsed: 42000, contextSize: 200000, crowded: false, earlier: [],
      },
      tasks, counts: { working: count('working'), waiting: count('waitingOnYou'), review: count('readyForReview'), done: count('done') },
      stats, context: { revision: 1, chars: 64, preview: '# Leash Bench Notes', updatedAt: ago(5), by: 'coordinator' },
      reports: [], wakes: { enabled: true, used: 2, limit: 12, held: false }, createdAt: ago(500), updatedAt: ago(1),
    }],
    archived: [], waiting: count('waitingOnYou'), updatedAt: now,
  };
}

function projectsControl(mode) {
  if (mode === 'running' || mode === 'idle' || mode === 'heavy' || mode === 'heavy-stream') {
    projectsMode = mode;
    const board = makeProjectsBoard(mode);
    for (const c of clients) c.sendJson({ op: 'projects', board });
    return { mode, clients: clients.size };
  }
  return { mode: projectsMode };
}

// The hello (protocol::BridgeInfo, plus the requests still waiting).
function readyPayload() {
  const mode = projectsMode ?? cfg.projects;
  const emptyTeam = {
    members: [
      { id: 'agy', label: 'Antigravity', ready: true, remote: false, home: '/tmp/leash-smoke', working: false },
      { id: 'claude', label: 'Claude Code', ready: true, remote: false, home: '/tmp/leash-smoke', working: false },
    ],
    threads: [], done: [], doneToday: 0, schedules: [], autoLimit: 6, standing: {}, updatedAt: Date.now(),
  };
  const runningIds = mode === 'heavy' || mode === 'heavy-stream'
    ? ['live-thought-crash', 'midturn-error', 'heavy-run-1', 'heavy-run-2']
    : mode ? [] : ['live-thought-crash', 'midturn-error'];
  return {
    op: 'ready',
    bridge: {
      version: '0.1.0', protocolVersion: 1, hostname: 'leash-smoke', home: '/tmp/leash-smoke', platform: 'darwin',
      multiAgent: true, team: Boolean(mode), usage: false, boot,
    },
    agents: [
      agentSummary('agy', 'Antigravity', 'Antigravity', { turbo: true }),
      agentSummary('claude', 'Claude Code', 'Claude Code', { turbo: false }),
    ],
    pending: [],
    running: runningIds,
    ...(mode ? { team: emptyTeam, projects: makeProjectsBoard(mode) } : {}),
    desk: false,
  };
}

// A recorded conversation (fixtures/chat: the hub's item, the agent's fields and `_leash`) as session/list sends it
// (protocol::SessionEntry).
function sessionEntry(s) {
  const l = s._leash ?? {};
  const entry = {
    sessionId: s.sessionId, agent: l.agent ?? 'agy', cwd: s.cwd, title: s.title, updatedAt: s.updatedAt,
    running: l.running === true, subagents: l.subagents ?? 0, loaded: l.loaded === true, pending: l.pending ?? 0,
    lockedBy: l.lockedBy, stopReason: l.stopReason, turnEndedAt: l.turnEndedAt, seenAt: l.seenAt,
    markedUnread: l.markedUnread === true,
  };
  return Object.fromEntries(Object.entries(entry).filter(([, v]) => v !== undefined && v !== null));
}

// protocol::SessionList
function sessionListPayload() {
  const mode = projectsMode ?? cfg.projects;
  const heavy = mode === 'heavy' || mode === 'heavy-stream';
  const quietSessions = Boolean(mode) && !heavy;
  const base = [
    fixtures.smoke.session,
    fixtures.liveCrash.session,
    fixtures.fullTurn.session,
    fixtures.subagent.session,
    fixtures.reconnect.session,
    {
      sessionId: 'midturn-error',
      cwd: '/tmp/leash-demo',
      title: 'Midturn Error Session',
      updatedAt: '2026-12-13T11:10:00.000Z',
      _leash: { agent: 'agy', running: true, subagents: 0, loaded: true, pending: 0 },
    },
  ];
  const heavyExtras = heavy ? [
    { sessionId: 'heavy-run-1', cwd: '/tmp/leash-demo', title: '排查 Mac 项目页 timeline 重绘与文字缓存失效', updatedAt: '2026-12-26T04:12:00.000Z', _leash: { agent: 'claude', running: true, subagents: 1, loaded: true, pending: 0 } },
    { sessionId: 'heavy-run-2', cwd: '/tmp/leash-bridge', title: '梳理 bridge-rs 心跳保活与远程断线重连策略', updatedAt: '2026-12-26T04:11:00.000Z', _leash: { agent: 'agy', running: true, subagents: 0, loaded: true, pending: 0 } },
    { sessionId: 'heavy-idle-1', cwd: '/tmp/leash-demo', title: '整理 iOS 与 Mac 共享颜色与暗色模式对比度', updatedAt: '2026-12-26T03:50:00.000Z', _leash: { agent: 'agy', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-2', cwd: '/tmp/leash-demo', title: '评估协议层 typeshare 生成脚本与回归夹具', updatedAt: '2026-12-26T03:40:00.000Z', _leash: { agent: 'claude', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-3', cwd: '/tmp/leash-demo', title: '验证侧边栏文件夹缩进与项目看板横竖屏布局', updatedAt: '2026-12-26T03:30:00.000Z', _leash: { agent: 'claude', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-4', cwd: '/tmp/leash-bridge', title: '检查 Outbox 断网重试与重复消息去重逻辑', updatedAt: '2026-12-26T03:20:00.000Z', _leash: { agent: 'claude', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-5', cwd: '/tmp/leash-bridge', title: '补充 Android 桌面端单元测试与构建脚本说明', updatedAt: '2026-12-26T03:10:00.000Z', _leash: { agent: 'agy', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-6', cwd: '/tmp/leash-bridge', title: '同步 Live Activity 通知去重与静音规则', updatedAt: '2026-12-26T02:55:00.000Z', _leash: { agent: 'claude', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-7', cwd: '/tmp/leash-tools', title: '优化 Apple 静态检查脚本与大文件行数上限', updatedAt: '2026-12-26T02:40:00.000Z', _leash: { agent: 'agy', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-8', cwd: '/tmp/leash-tools', title: '核对发版打包签名与本地桥接重启提示', updatedAt: '2026-12-26T02:20:00.000Z', _leash: { agent: 'claude', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-9', cwd: '/tmp/leash-tools', title: '分析长时间待机后的内存占用与日志轮转', updatedAt: '2026-12-26T02:05:00.000Z', _leash: { agent: 'agy', running: false, subagents: 0, loaded: false, pending: 0 } },
    { sessionId: 'heavy-idle-10', cwd: '/tmp/leash-tools', title: '复核中文断词与长消息折行渲染性能', updatedAt: '2026-12-26T01:50:00.000Z', _leash: { agent: 'claude', running: false, subagents: 0, loaded: false, pending: 0 } },
  ] : [];
  return {
    sessions: [...base, ...heavyExtras].map(s => {
      const e = sessionEntry(s);
      if (quietSessions) e.running = false;
      return e;
    }),
    failed: [],
  };
}

async function handleCall(client, state, id, method, params) {
  const ok = result => client.sendJson({ op: 'result', id, result });
  // like the bridge: its own failures name a kind (bridge-rs protocol/errors.rs CallProblem), the message is for logs
  const err = (code, message, problem) => client.sendJson({ op: 'result', id, error: { code, message, ...(problem ? { problem } : {}) } });
  if (params?.sessionId?.startsWith('outbox-')) return outboxCall(client, params.sessionId, method, params, ok, err);

  switch (method) {
    case 'session/list':
      return ok(sessionListPayload());

    case 'bridge/quota':
      return ok({ quota: null });

    case 'projects/context':
      return ok({ markdown: '# Leash Bench Notes\n\nStatic notes tab for CPU measurement.', info: { revision: 1, chars: 64, preview: '# Leash Bench Notes', updatedAt: Date.now(), by: 'coordinator' } });

    case 'bridge/detach':
    case 'bridge/noticed':
      return ok({ ok: true });

    case 'session/cancel':
      return ok({ ok: true });

    case 'bridge/attach': {
      const sid = params?.sessionId;
      const sinceSeq = Number(params?.sinceSeq ?? 0);
      const epoch = params?.epoch ?? '';

      if (sid === 'smoke-1') {
        if (epoch === fixtures.smoke.attach.epoch && sinceSeq >= 0 && sinceSeq <= state.smokeSeq) {
          const missed = state.smokeEvents.filter(e => e.seq > sinceSeq);
          return ok({
            ...fixtures.smoke.attach,
            reset: false,
            lastSeq: state.smokeSeq,
            events: missed,
          });
        }
        return ok({
          ...fixtures.smoke.attach,
          reset: true,
          lastSeq: state.smokeSeq,
          events: state.smokeEvents,
        });
      }

      if (sid === 'live-thought-crash') {
        const mode = projectsMode ?? cfg.projects;
        if (mode === 'heavy-stream' && !state.heavyStreamTimer) {
          let seq = fixtures.liveCrash.attach.lastSeq;
          const epoch = fixtures.liveCrash.attach.epoch;
          const chunks = ['正在核对 ', 'Mac 侧边栏与 ', '项目时间线 ', '重绘开销，', '并记录帧率。'];
          let i = 0;
          state.heavyStreamTimer = setInterval(() => {
            if (!clients.has(client)) {
              clearInterval(state.heavyStreamTimer);
              state.heavyStreamTimer = null;
              return;
            }
            seq += 1;
            client.sendJson({
              op: 'update', agentId: 'agy', sessionId: sid, epoch, seq,
              update: { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: chunks[i++ % chunks.length] } },
            });
          }, 250);
        }
        return ok(fixtures.liveCrash.attach);
      }

      if (sid === 'full-turn-tools-diff') {
        return ok(fixtures.fullTurn.attach);
      }

      if (sid === 'subagent-and-permission') {
        return ok(fixtures.subagent.attach);
      }

      if (sid === 'reconnect-and-catchup') {
        state.reconnectAttachCount += 1;
        if (epoch === 'epoch-1' && sinceSeq === 8) {
          return ok({
            ...fixtures.reconnect.initialSnapshot,
            reset: false,
            lastSeq: 10,
            running: true,
            events: fixtures.reconnect.catchupMissed,
          });
        }
        if (epoch === 'epoch-1' && sinceSeq >= 10) {
          return ok(fixtures.reconnect.epoch2Snapshot);
        }
        return ok(fixtures.reconnect.initialSnapshot);
      }

      if (sid === 'catchup-race') {
        if (sinceSeq === 0) {
          return ok({
            sessionId: 'catchup-race',
            cwd: '/tmp/leash-demo',
            epoch: 'epoch-race-1',
            lastSeq: 10,
            reset: true,
            running: true,
            subagents: 0,
            lastStopReason: null,
            bytesPerToken: 4,
            title: 'Catchup Race',
            autoApprove: false,
            phoneUse: false,
            extensions: [],
            queue: [],
            pending: [],
            availableCommands: [],
            configOptions: [],
            events: [
              { seq: 10, update: { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'Start' } } },
            ],
          });
        }
        // Push live seq 13 while catch-up RPC [11, 12, 13] is in flight.
        client.sendJson({
          op: 'update',
          agentId: 'agy',
          sessionId: 'catchup-race',
          epoch: 'epoch-race-1',
          seq: 13,
          update: { sessionUpdate: 'agent_message_chunk', messageId: 'm-race', content: { type: 'text', text: '[chunk-13]' } },
        });
        await sleep(35);
        return ok({
          sessionId: 'catchup-race',
          cwd: '/tmp/leash-demo',
          epoch: 'epoch-race-1',
          lastSeq: 13,
          reset: false,
          running: false,
          subagents: 0,
          lastStopReason: 'end_turn',
          bytesPerToken: 4,
          title: 'Catchup Race',
          autoApprove: false,
          phoneUse: false,
          extensions: [],
          queue: [],
          pending: [],
          availableCommands: [],
          configOptions: [],
          events: [
            { seq: 11, update: { sessionUpdate: 'agent_message_chunk', messageId: 'm-race', content: { type: 'text', text: '[chunk-11]' } } },
            { seq: 12, update: { sessionUpdate: 'agent_message_chunk', messageId: 'm-race', content: { type: 'text', text: '[chunk-12]' } } },
            { seq: 13, update: { sessionUpdate: 'agent_message_chunk', messageId: 'm-race', content: { type: 'text', text: '[chunk-13]' } } },
          ],
        });
      }

      if (sid === 'midturn-error') {
        return ok({
          sessionId: 'midturn-error',
          cwd: '/tmp/leash-demo',
          epoch: 'epoch-mid-1',
          lastSeq: 2,
          reset: true,
          running: true,
          subagents: 0,
          lastStopReason: null,
          bytesPerToken: 4,
          title: 'Midturn Error Session',
          autoApprove: false,
          phoneUse: false,
          extensions: [],
          queue: [],
          pending: [],
          availableCommands: [],
          configOptions: [],
          events: [
            { seq: 1, update: { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'Long running turn' } } },
            { seq: 2, update: { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 'Working...' } } },
          ],
        });
      }

      return err(-32004, `unknown session ${sid}`, { kind: 'unknownSession' });
    }

    case 'session/prompt': {
      const sid = params?.sessionId;
      const blocks = Array.isArray(params?.prompt) ? params.prompt : [];
      const promptText = textOf(blocks);
      if (!params?.id) return err(-32602, 'invalid params: missing field `id`');

      if (sid === 'midturn-error') {
        return err(-32601, 'Antigravity does not support steering mid-turn', { kind: 'unsupported', agent: 'agy', feature: 'steering' });
      }

      if (sid === 'full-turn-tools-diff') {
        for (const frame of fixtures.fullTurn.promptStream) {
          client.sendJson(withPromptId(frame, params.id));
          await sleep(5);
        }
        return ok({ stopReason: 'end_turn' });
      }

      if (sid === 'subagent-and-permission') {
        for (const frame of fixtures.subagent.frames) {
          client.sendJson(withPromptId(frame, params.id));
          await sleep(5);
        }
        return ok({ stopReason: 'end_turn' });
      }

      if (sid === 'smoke-1') {
        const tpl = fixtures.smoke.replyTemplate;
        const epoch = fixtures.smoke.attach.epoch;
        const recordAndSend = update => {
          state.smokeSeq += 1;
          const seq = state.smokeSeq;
          state.smokeEvents.push({ seq, update });
          client.sendJson({ op: 'update', agentId: 'agy', sessionId: sid, epoch, seq, update });
        };

        client.sendJson({ op: 'turn', agentId: 'agy', sessionId: sid, running: true, subagents: 0, startedAt: Date.now(), bytesPerToken: 4 });
        recordAndSend({
          sessionUpdate: 'user_message_chunk',
          content: { type: 'text', text: promptText },
          _meta: { leash: { synthetic: true, promptId: params.id } },
        });
        await sleep(tpl.chunkDelayMs);
        for (const thought of tpl.thoughtChunks) {
          recordAndSend({ sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: thought } });
          await sleep(tpl.chunkDelayMs);
        }
        const replyParts = [tpl.answerPrefix, promptText, tpl.answerSuffix];
        for (const part of replyParts) {
          recordAndSend({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: part } });
          await sleep(tpl.chunkDelayMs);
        }
        recordAndSend({
          sessionUpdate: 'leash_turn_stats',
          usage: { inputTokens: 210, outputTokens: 24, thoughtTokens: 12 },
          durationMs: 280,
          ttftMs: 50,
          tokensPerSecond: 85.0,
          model: 'Gemini 4 Neon',
          stopReason: 'end_turn',
        });
        client.sendJson({ op: 'turn', agentId: 'agy', sessionId: sid, running: false, subagents: 0, stopReason: 'end_turn', turnEndedAt: Date.now(), bytesPerToken: 4 });
        return ok({ stopReason: 'end_turn' });
      }

      return err(-32004, `no recorded prompt stream for ${sid}`);
    }

    default:
      return err(-32601, `fake bridge does not implement ${method}`);
  }
}

const cfg = parseArgs(process.argv);
const clients = new Set();

const server = http.createServer((req, res) => {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  if (url.pathname === '/health') {
    const body = JSON.stringify({ ok: true, name: 'leash-fake-bridge' });
    res.writeHead(200, { 'content-type': 'application/json', 'content-length': Buffer.byteLength(body) });
    res.end(body);
    return;
  }
  const [, area, sid, what] = url.pathname.split('/');
  const control = area === 'outbox' && sid ? outboxControl(sid, what) : area === 'link' ? linkControl(sid, what) : area === 'projects' ? projectsControl(sid) : null;
  if (control) {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify(control));
    return;
  }
  res.writeHead(404);
  res.end();
});

server.on('upgrade', (req, socket) => {
  const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
  const auth = req.headers.authorization || '';
  const given = auth.startsWith('Bearer ') ? auth.slice(7) : url.searchParams.get('token');
  if (url.pathname !== '/ws' || given !== cfg.token) {
    socket.write('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
    socket.destroy();
    return;
  }
  const key = req.headers['sec-websocket-key'];
  if (!key) {
    socket.write('HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n');
    socket.destroy();
    return;
  }
  const accept = crypto.createHash('sha1').update(key + WS_GUID).digest('base64');
  socket.write(
    `HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`
  );
  socket.setNoDelay(true);

  const state = createSessionState();
  const client = new WsClient(
    socket,
    msg => {
      if (msg.op === 'ping') {
        client.sendJson({ op: 'pong', t: msg.t ?? null });
      } else if (msg.op === 'presence') {
        // accepted silently
      } else if (msg.op === 'reply') {
        if (msg.id != null) client.sendJson({ op: 'result', id: msg.id, result: { ok: true } });
        // protocol::ResolvedPush: the request's conversation comes from the recorded request frame
        const asked = fixtures.subagent.frames.find(f => f.op === 'request' && f.key === msg.key);
        if (msg.key) client.sendJson({ op: 'resolved', key: msg.key, sessionId: asked?.sessionId ?? 'unknown', reason: 'answered' });
      } else if (msg.op === 'call') {
        handleCall(client, state, msg.id, msg.method, msg.params).catch(e => {
          client.sendJson({ op: 'result', id: msg.id, error: { code: -32603, message: String(e?.message || e) } });
        });
      }
    },
    () => {
      if (state.heavyStreamTimer) { clearInterval(state.heavyStreamTimer); state.heavyStreamTimer = null; }
      clients.delete(client);
    }
  );
  clients.add(client);
  linkState.opened += 1;
  setTimeout(() => client.sendJson(readyPayload()), linkState.readyDelay);
});

server.listen(cfg.port, cfg.host, () => {
  const addr = server.address();
  process.stdout.write(`READY host=${addr.address} port=${addr.port} token=${cfg.token}\n`);
});

process.on('SIGTERM', () => {
  for (const c of clients) c.close();
  server.close(() => process.exit(0));
});
process.on('SIGINT', () => {
  for (const c of clients) c.close();
  server.close(() => process.exit(0));
});
