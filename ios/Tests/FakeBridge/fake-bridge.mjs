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
  const out = { host: '127.0.0.1', port: 0, token: 'leash-test-token' };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--host' && argv[i + 1]) out.host = argv[++i];
    else if (a === '--port' && argv[i + 1]) out.port = Number(argv[++i]);
    else if (a === '--token' && argv[i + 1]) out.token = argv[++i];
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

    socket.on('data', chunk => this._onData(chunk));
    socket.on('close', () => this._cleanup());
    socket.on('error', () => this._cleanup());
  }

  sendJson(obj) {
    if (this.closed || this.socket.destroyed) return;
    const payload = Buffer.from(JSON.stringify(obj), 'utf8');
    this.socket.write(encodeWsFrame(0x1, payload));
  }

  sendPong(payload) {
    if (this.closed || this.socket.destroyed) return;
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

// The hello (protocol::BridgeInfo, plus the requests still waiting).
function readyPayload() {
  return {
    op: 'ready',
    bridge: {
      version: '0.1.0', protocolVersion: 1, hostname: 'leash-smoke', home: '/tmp/leash-smoke', platform: 'darwin',
      multiAgent: true, team: false, usage: false,
    },
    agents: [
      agentSummary('agy', 'Antigravity', 'Antigravity', { turbo: true }),
      agentSummary('claude', 'Claude Code', 'Claude Code', { turbo: false }),
    ],
    pending: [],
    running: ['live-thought-crash', 'midturn-error'],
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
  return {
    sessions: [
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
    ].map(sessionEntry),
    failed: [],
  };
}

async function handleCall(client, state, id, method, params) {
  const ok = result => client.sendJson({ op: 'result', id, result });
  // like the bridge: its own failures name a kind (bridge-rs protocol/errors.rs CallProblem), the message is for logs
  const err = (code, message, problem) => client.sendJson({ op: 'result', id, error: { code, message, ...(problem ? { problem } : {}) } });

  switch (method) {
    case 'session/list':
      return ok(sessionListPayload());

    case 'bridge/quota':
      return ok({ quota: null });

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
      const promptText = blocks.filter(b => b.type === 'text').map(b => b.text ?? '').join('\n');

      if (sid === 'midturn-error') {
        return err(-32601, 'Antigravity does not support steering mid-turn', { kind: 'unsupported', agent: 'agy', feature: 'steering' });
      }

      if (sid === 'full-turn-tools-diff') {
        for (const frame of fixtures.fullTurn.promptStream) {
          client.sendJson(frame);
          await sleep(5);
        }
        return ok({ stopReason: 'end_turn' });
      }

      if (sid === 'subagent-and-permission') {
        for (const frame of fixtures.subagent.frames) {
          client.sendJson(frame);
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
          _meta: { leash: { synthetic: true } },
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
    () => clients.delete(client)
  );
  clients.add(client);
  client.sendJson(readyPayload());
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
