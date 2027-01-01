// A fake `agy acp` that speaks enough ACP v1 to exercise the bridge.
import readline from 'node:readline';
import crypto from 'node:crypto';
import fs from 'node:fs';
import { spawn } from 'node:child_process';

const sessions = new Map(); // id -> {cwd, history: [update]}
let n = 0; let pid = 1000;
const pendingClient = new Map();
const out = m => process.stdout.write(JSON.stringify(m) + '\n');
const update = (sessionId, u) => { out({ jsonrpc: '2.0', method: 'session/update', params: { sessionId, update: u } }); sessions.get(sessionId)?.history.push(u); store(); };
const ask = (method, params) => { const id = pid++; return Object.assign(new Promise(res => { pendingClient.set(id, res); out({ jsonrpc: '2.0', id, method, params }); }), { id }); };
const sleep = ms => new Promise(r => setTimeout(r, ms));
// MOCK_MODES: "1" (agy-like configOptions + modes, starting in "default"), "modes-only" (no mode configOption),
// "no-auto" (no "auto" choice), or "plan" (starts in "plan"). In "auto" mode, plain edits run without asking.
// "claude" and "codex": the modes those have; in Bypass permissions and Full access edits run without asking too.
// MOCK_KEEP_MODE=1: a loaded conversation is in the mode it was left in. MOCK_REFUSE_MODE: an id it does not switch to.
// MOCK_SLOW_MODE=1: it answers session/set_config_option a while after it has switched, and has said so.
// "setmode:<id>" in a prompt: the agent goes to that mode by itself.
const MOCK_MODES = process.env.MOCK_MODES || '';
// MOCK_ORCHESTRATOR: "1" starts sessions on an agy-like Orchestrator model (with no thought_level option) and restores
// thought_level once switched to a standalone model.
const MOCK_ORCHESTRATOR = process.env.MOCK_ORCHESTRATOR === '1';
const defaultModel = () => MOCK_ORCHESTRATOR ? 'gemini-pro-orchestrator-neon' : 'gemini-4-hydrogen';
const OWN_MODES = {
  claude: [{ id: 'default', name: 'Manual' }, { id: 'acceptEdits', name: 'Accept edits' }, { id: 'plan', name: 'Plan' }, { id: 'bypassPermissions', name: 'Bypass permissions' }],
  codex: [{ id: 'read-only', name: 'Read-only' }, { id: 'workspace-write', name: 'Workspace access' }, { id: 'agent-full-access', name: 'Full access' }],
};
const RUNS_ALL = ['bypassPermissions', 'agent-full-access'];
const modeChoices = () => {
  if (OWN_MODES[MOCK_MODES]) return OWN_MODES[MOCK_MODES];
  const all = [
    { id: 'default', name: 'Default' },
    { id: 'accept-edits', name: 'Accept edits' },
    ...(MOCK_MODES === 'no-auto' ? [] : [{ id: 'auto', name: 'Auto' }]),
    { id: 'plan', name: 'Plan' },
  ];
  return all;
};
const initialMode = () => MOCK_MODES === 'plan' ? 'plan' : MOCK_MODES === 'codex' ? 'workspace-write' : 'default';
const modesObj = (mode = initialMode()) => MOCK_MODES ? { currentModeId: mode, availableModes: modeChoices() } : null;
const configOptions = (model = defaultModel(), mode = initialMode()) => {
  const isOrch = String(model).toLowerCase().includes('orchestrator');
  const modelChoices = MOCK_ORCHESTRATOR
    ? [
        { value: 'gemini-pro-orchestrator-neon', name: 'Orchestrator (Neon)' },
        { value: 'gemini-pro-orchestrator-argon', name: 'Orchestrator (Argon)' },
        { value: 'gemini-4-neon', name: 'Gemini 4 Neon' },
        { value: 'gemini-4-argon', name: 'Gemini 4 Argon' },
        { value: 'gemini-4-carbon', name: 'Gemini 4 Carbon' },
        { value: 'gemini-4-hydrogen', name: 'Gemini 4 Hydrogen' },
      ]
    : [{ value: 'gemini-4-hydrogen', name: 'Gemini 4 Hydrogen' }, { value: 'gemini-4-carbon', name: 'Gemini 4 Carbon' }];
  return [
    { id: 'model', name: 'Model', category: 'model', type: 'select', currentValue: model, options: modelChoices },
    ...(!isOrch ? [{ id: 'thought_level', name: 'Thinking', category: 'thought_level', type: 'select', currentValue: 'medium', options: [{ value: 'low', name: 'Low' }, { value: 'medium', name: 'Medium' }, { value: 'high', name: 'High' }] }] : []),
    ...(MOCK_MODES && MOCK_MODES !== 'modes-only'
      ? [{ id: 'mode', name: 'Mode', category: 'mode', type: 'select', currentValue: mode, options: modeChoices().map(m => ({ value: m.id, name: m.name })) }]
      : []),
  ];
};
const cancelled = new Set();
// MOCK_STEERING=1: advertise ACP steering (like Claude Code's adapter).
// MOCK_AGY_STEER=1: advertise agy's `_meta.antigravity` and accept overlapping `session/prompt` mid-turn (resolving P1
// early with end_turn and letting the running step finish before replying to P2; rejecting while waiting on permission).
const STEERING = process.env.MOCK_STEERING === '1';
const AGY_STEER = process.env.MOCK_AGY_STEER === '1';
const busy = new Set();
const steered = new Map(); // sessionId -> [text]
const activePrompt = new Map(); // sessionId -> { reply: fn, pendingAsk: number }
// MOCK_MCP_ACP=1: take MCP servers the client serves over this connection ("type": "acp"), like claude-agent-acp;
// like its harness, ask each one what it is and what tools it has while the session is set up.
const MCP_ACP = process.env.MOCK_MCP_ACP === '1';
// MOCK_MCP_PERMISSION: ask for permission before an "ext:" tool call, named as "agy" (name: mcp_<server>_<tool>) or
// "claude" (_meta.claudeCode.toolName: mcp__<server>__<tool>) names it; a call that is not allowed does not happen. As agy
// asks since 1.5.26, through call_mcp_tool: "agy-lazy"; "agy-before" names the tool only in the tool_call before the
// request, "agy-title" in a title alone
const MCP_PERMISSION = process.env.MOCK_MCP_PERMISSION || '';
const MCP_META = { 'io.modelcontextprotocol/protocolVersion': '2026-07-28', 'io.modelcontextprotocol/clientInfo': { name: 'mock-harness', version: '0' }, 'io.modelcontextprotocol/clientCapabilities': {} };
let mcpRequests = 0;
const mcp = (serverId, method, params = {}, meta = {}) => ask('mcp/message', { serverId, requestId: 'mock-mcp-' + (++mcpRequests), method, params: { ...params, _meta: { ...MCP_META, ...meta } } });
// what the bridge said about an "ext:" call before it answered; the flag "progress" asks for it, as Claude Code always does
const mcpNotes = [];
// MOCK_SYSPROMPT=1: take ACP's systemPrompt (append), like claude-agent-acp and codex-acp; like codex-acp, refuse a load
// that would change it when MOCK_SYSPROMPT_STRICT=1
const SYSPROMPT = process.env.MOCK_SYSPROMPT === '1';
const SYSPROMPT_STRICT = process.env.MOCK_SYSPROMPT_STRICT === '1';
// MOCK_FORK=1: advertise ACP session/fork (like agy >= 1.5.23) and keep forked sessions in session/list even after close
const FORK = process.env.MOCK_FORK === '1';
// MOCK_REWIND=1: advertise AIR _session/rewind + session/fork and emit cursor_update before turns after the first (like codex-acp)
const REWIND = process.env.MOCK_REWIND === '1';
// MOCK_STD_REWIND=1: mimic claude-agent-acp v1 (no sessionCapabilities.rewind in initialize; enables standard
// session/rewind from clientCapabilities.session.{cursors,rewind} and switches subagents to AIR draft if _meta.jetbrains.air is set)
const STD_REWIND = process.env.MOCK_STD_REWIND === '1';
// MOCK_AIR_FORK=1: attach step-keyed messageIds to agent_message_chunk and honor _meta.jetbrains.air.fork in session/fork (like agy acp)
const AIR_FORK = process.env.MOCK_AIR_FORK === '1';
let clientCaps = null;
async function connectMcp(s, servers) {
  for (const c of Object.values(s.stdio ?? {})) c.child.kill();
  s.staleServerId = s.mcpServers?.findLast(x => x.type === 'acp')?.serverId ?? null;   // what the last setup was given
  s.mcpServers = servers ?? [];
  s.mcpConnects = (s.mcpConnects ?? 0) + 1;
  const acp = s.mcpServers.find(x => x.type === 'acp');
  if (acp) s.mcp = { discover: await mcp(acp.serverId, 'server/discover'), list: await mcp(acp.serverId, 'tools/list') };
  // every server by name, as a harness sets them up: acp ones over this connection, stdio ones as processes (like agy)
  s.setup = {}; s.stdio = {};
  for (const x of s.mcpServers) {
    if (x === acp) s.setup[x.name] = s.mcp;
    else if (x.type === 'acp') s.setup[x.name] = { discover: await mcp(x.serverId, 'server/discover'), list: await mcp(x.serverId, 'tools/list') };
    else if (x.command) {
      const c = stdioClient(x);
      s.stdio[x.name] = c;
      // MOCK_STDIO_DISCOVER=1: like agy, ask server/discover first and fall back to initialize only when it fails
      const discover = process.env.MOCK_STDIO_DISCOVER === '1' ? await c.request('server/discover', { _meta: MCP_META }) : null;
      let init = null;
      if (!discover?.result) {
        init = await c.request('initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'mock-harness', version: '0' } });
        c.notify('notifications/initialized');
      }
      s.setup[x.name] = { discover, init, list: await c.request('tools/list') };
    }
  }
}
/** An MCP client of a stdio server: the command started with the env it was declared with. */
function stdioClient(server) {
  const env = { ...process.env };
  for (const { name, value } of server.env ?? []) env[name] = value;
  const child = spawn(server.command, server.args ?? [], { env, stdio: ['pipe', 'pipe', 'inherit'] });
  let next = 1; const waiting = new Map();
  readline.createInterface({ input: child.stdout }).on('line', l => { const m = JSON.parse(l); waiting.get(m.id)?.(m); waiting.delete(m.id); });
  const send = m => child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...m }) + '\n');
  const request = (method, params = {}) => { const id = next++; return Object.assign(new Promise(res => { waiting.set(id, res); send({ id, method, params }); }), { id }); };
  return { child, request, notify: (method, params = {}) => send({ method, params }) };
}

// a pre-existing "desktop" conversation
sessions.set('photo-1', { cwd: '/tmp/proj', title: 'Copy selection', cwdPastHead: true, updatedAt: '2026-11-23T01:00:00Z', history: [] });
sessions.set('old-1', { cwd: '/tmp/proj', title: 'Old chat', history: [
  { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'hello from the desktop' } },
  { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Hi! ' } },
  { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'How can I help?' } },
] });

// --store: like a real agent, still have the conversations after a restart (a file in the agent's folder)
const STORE = process.argv.includes('--store') ? 'mock-sessions.json' : null;
function store() {
  if (STORE) fs.writeFileSync(STORE, JSON.stringify({ n, sessions: [...sessions].map(([id, s]) => [id, { cwd: s.cwd, title: s.title, model: s.model, mode: s.mode, history: s.history }]) }));
}
if (STORE && fs.existsSync(STORE)) {
  const kept = JSON.parse(fs.readFileSync(STORE, 'utf8'));
  n = kept.n;
  for (const [id, s] of kept.sessions) sessions.set(id, s);
}

async function handle(m) {
  const r = (result) => out({ jsonrpc: '2.0', id: m.id, result });
  const e = (code, message) => out({ jsonrpc: '2.0', id: m.id, error: { code, message } });
  const p = m.params || {};
  switch (m.method) {
    case 'initialize':
      clientCaps = p.clientCapabilities ?? null;
      return r({ protocolVersion: 1, agentInfo: { name: 'mock-agy', version: '0.0.1' }, agentCapabilities: { loadSession: true, promptCapabilities: { image: true }, sessionCapabilities: { list: {}, close: {}, ...(SYSPROMPT ? { systemPrompt: {} } : {}), ...(FORK || REWIND || STD_REWIND || AIR_FORK ? { fork: {} } : {}) }, ...(MCP_ACP ? { mcpCapabilities: { http: true, acp: true } } : {}), ...(AGY_STEER ? { _meta: { antigravity: { turnUsage: true } } } : {}) }, authMethods: [], ...(STEERING || REWIND ? { _meta: { ...(STEERING ? { steering: { supported: true } } : {}), ...(REWIND ? { jetbrains: { air: { version: 1, capabilities: ['sessionRewind'] } } } : {}) } } : {}) });
    case 'session/rewind': {
      if (!STD_REWIND || clientCaps?.session?.cursors == null || clientCaps?.session?.rewind == null) return e(-32601, 'method not found ' + m.method);
      const s = sessions.get(p.sessionId);
      if (!s) return e(-32002, 'conversation not found');
      const idx = s.turns?.findIndex(t => t.cursorId === p.cursorId) ?? -1;
      if (idx < 0) return e(-32602, 'unknown cursorId: ' + p.cursorId);
      const cutHist = s.turns[idx].historyStart;
      s.history = s.history.slice(0, cutHist);
      s.turns = s.turns.slice(0, idx);
      s.rewoundTo = p.cursorId;
      return r({});
    }
    case '_session/rewind': {
      if (!REWIND) return e(-32601, 'method not found ' + m.method);
      const s = sessions.get(p.sessionId);
      if (!s) return e(-32002, 'conversation not found');
      const idx = s.turns?.findIndex(t => t.cursorId === p.cursorId) ?? -1;
      if (idx < 0) return e(-32602, 'unknown cursorId: ' + p.cursorId);
      const cutHist = s.turns[idx].historyStart;
      s.history = s.history.slice(0, cutHist);
      s.turns = s.turns.slice(0, idx);
      s.rewoundTo = p.cursorId;
      return r({ rewound: true });
    }
    case '_session/steering': {
      if (!STEERING) return e(-32601, 'method not found ' + m.method);
      const text = p.prompt?.filter(b => b.type === 'text').map(b => b.text).join(' | ') ?? '';
      if (!busy.has(p.sessionId) || text.includes('late')) return r({ outcome: 'promptRequired', reason: 'noRunningTurn' });
      steered.get(p.sessionId)?.push(text);
      return r({ outcome: 'injected' });
    }
    case 'session/new': {
      const id = 's' + (++n);
      const s = { cwd: p.cwd, history: [], systemPrompt: p.systemPrompt ?? null, meta: p._meta ?? null, model: defaultModel(), mode: initialMode() };
      sessions.set(id, s);
      await connectMcp(s, p.mcpServers);
      return r({ sessionId: id, configOptions: configOptions(s.model, s.mode), ...(MOCK_MODES ? { modes: modesObj(s.mode) } : {}) });
    }
    case 'session/fork': {
      if (!FORK && !REWIND && !AIR_FORK) return e(-32601, 'method not found ' + m.method);
      const parent = sessions.get(p.sessionId);
      if (!parent) return e(-32002, 'conversation not found');
      const airForkMid = p._meta?.jetbrains?.air?.fork?.messageId;
      if (AIR_FORK && airForkMid) {
        const hit = parent.history.findLastIndex(u => u.messageId === airForkMid);
        if (hit < 0) return e(-32602, 'unknown air fork messageId: ' + airForkMid);
      }
      const id = 'f' + (++n);
      // start with the default model (so hub syncs parentModel if parent switched models)
      const s = { cwd: p.cwd || parent.cwd, history: parent.history.slice(), systemPrompt: p.systemPrompt ?? null, meta: p._meta ?? null, model: 'gemini-4-hydrogen', mode: initialMode(), forkedFrom: p.sessionId, forkCursor: p.cursorId ?? null, airForkMessageId: airForkMid ?? null, mcpServers: p.mcpServers ?? [] };
      sessions.set(id, s);
      return r({ sessionId: id, configOptions: configOptions(s.model, s.mode), ...(MOCK_MODES ? { modes: modesObj(s.mode) } : {}) });
    }
    // like Claude Code's SDK: a session whose cwd sits past the head of its transcript (first prompt with a photo)
    // is left out of an unscoped list, but a list scoped to its directory finds it
    // MOCK_LIST_PROMPTED=1: like Claude Code, a new conversation is listed only once it has a message
    case 'session/list': return r({ sessions: [...sessions].filter(([, s]) => p.cwd == null ? !s.cwdPastHead : s.cwd === p.cwd)
      .filter(([, s]) => process.env.MOCK_LIST_PROMPTED !== '1' || s.history.length)
      .map(([id, s]) => ({ sessionId: id, cwd: s.cwd, title: s.title ?? null, updatedAt: s.updatedAt ?? '2026-11-23T00:00:00Z' })) });
    case 'session/load': {
      // a conversation with a picture in its replayed history, left out of session/list
      if (p.sessionId === 'pics-1') {
        update(p.sessionId, { sessionUpdate: 'user_message_chunk', content: { type: 'image', mimeType: 'image/png', data: 'cmVwbGF5ZWQtcGljdHVyZQ==' } });
        return r({ configOptions: configOptions() });
      }
      if (p.sessionId === 'agy-sub-1') {
        update(p.sessionId, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'audit audio' } });
        update(p.sessionId, { sessionUpdate: 'tool_call', toolCallId: 'call_hist_1', name: 'invoke_subagent', status: 'completed', kind: 'other', title: 'Run invoke_subagent',
          args: { Role: 'SFX Auditor', TypeName: 'DeepInvestigator', Model: 'pro', Prompt: 'Check all WAV files' },
          rawInput: { Role: 'SFX Auditor', TypeName: 'DeepInvestigator', Model: 'pro', Prompt: 'Check all WAV files' } });
        update(p.sessionId, { sessionUpdate: 'tool_call', toolCallId: 'call_hist_2', name: 'invoke_subagent', status: 'failed', kind: 'other', title: 'Run invoke_subagent',
          args: { Role: 'Broken Worker', TypeName: 'DeepCoder', Model: 'inherit', Prompt: 'Fix code' },
          rawInput: { Role: 'Broken Worker', TypeName: 'DeepCoder', Model: 'inherit', Prompt: 'Fix code' } });
        update(p.sessionId, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Audit complete.' } });
        return r({ configOptions: configOptions() });
      }
      const s = sessions.get(p.sessionId); if (!s) return e(-32602, 'no such session');
      if (SYSPROMPT_STRICT && p.systemPrompt && JSON.stringify(p.systemPrompt) !== JSON.stringify(s.systemPrompt)) return e(-32602, 'Changing systemPrompt requires an idle, persisted session; create a new session instead');
      s.loads = (s.loads ?? 0) + 1;
      s.loadSystemPrompt = p.systemPrompt ?? null; s.loadMeta = p._meta ?? null;
      // like agy acp: reloading a closed session starts back in initialMode()
      if (process.env.MOCK_KEEP_MODE !== '1') s.mode = initialMode();
      await connectMcp(s, p.mcpServers);
      const hist = s.history.slice(); s.history = [];
      for (const u of hist) update(p.sessionId, u);
      const loadedOpts = process.env.MOCK_EMPTY_CONFIG_REPLY === '1' ? [] : configOptions(s.model, s.mode);
      return r({ configOptions: loadedOpts, ...(MOCK_MODES ? { modes: modesObj(s.mode) } : {}) });
    }
    case 'session/set_config_option': {
      const s = sessions.get(p.sessionId);
      const emptyReply = process.env.MOCK_EMPTY_CONFIG_REPLY === '1';
      if (p.configId === 'mode') {
        if (p.value === process.env.MOCK_REFUSE_MODE) return e(-32603, 'cannot switch to ' + p.value);
        if (s) s.mode = p.value;
        const opts = configOptions(s?.model, p.value);
        update(p.sessionId, { sessionUpdate: 'current_mode_update', currentModeId: p.value });
        if (!emptyReply) update(p.sessionId, { sessionUpdate: 'config_option_update', configOptions: opts });
        if (process.env.MOCK_SLOW_MODE === '1') await sleep(300);
        return r({ configOptions: emptyReply ? [] : opts });
      }
      if (s && p.configId === 'model') s.model = p.value;
      return r({ configOptions: emptyReply ? [] : configOptions(p.value, s?.mode) });
    }
    case 'session/set_mode': {
      const s = sessions.get(p.sessionId);
      if (s) s.mode = p.modeId;
      update(p.sessionId, { sessionUpdate: 'current_mode_update', currentModeId: p.modeId });
      return r({});
    }
    case 'session/close': return r({});
    case 'session/prompt': {
      if (busy.has(p.sessionId)) {
        if (AGY_STEER) {
          const cur = activePrompt.get(p.sessionId);
          if (cur?.pendingAsk > 0) {
            return e(-32603, `Can't add this prompt to session ${p.sessionId}: the running prompt is waiting for a permission or question answer; answer it or send session/cancel, then send this prompt again`);
          }
          const text = p.prompt?.filter(b => b.type === 'text').map(b => b.text).join(' | ') ?? '';
          steered.get(p.sessionId)?.push(text);
          if (cur) {
            const prevReply = cur.reply;
            cur.reply = r;
            prevReply({ stopReason: 'end_turn', usage: { inputTokens: 1000, outputTokens: 40, thoughtTokens: 10, totalTokens: 1050 } });
          }
          return;
        }
        if (!STEERING) return e(-32000, 'a prompt is already running in this session');
      }
      busy.add(p.sessionId);
      const slot = { reply: r, pendingAsk: 0 };
      activePrompt.set(p.sessionId, slot);
      try { return await prompt(m, p, v => slot.reply(v)); } finally { busy.delete(p.sessionId); activePrompt.delete(p.sessionId); }
    }
    default: return e(-32601, 'method not found ' + m.method);
  }
}

async function prompt(m, p, r) {
      const sid = p.sessionId; const full = p.prompt?.filter(b => b.type === 'text').map(b => b.text).join(' | ') ?? '';
      // the bridge's prompts in a project quote notes, answers and earlier briefs: there only the last "mock: …" line counts
      const told = full.includes('<leash-project') ? [...full.matchAll(/mock: ([^\n]*)/g)].at(-1)?.[1] ?? '' : null;
      const text = told ?? full;
      const sess = sessions.get(sid);
      if (sess?.forkedFrom) {
        update(sid, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 'Side thought' } });
        let perm = null; let elicit = null;
        if (text.includes('askperm')) {
          perm = await ask('session/request_permission', { sessionId: sid, toolCall: { toolCallId: 'fp1', title: 'Run cmd' }, options: [
            { optionId: 'allow', name: 'Allow', kind: 'allow_once' }, { optionId: 'deny', name: 'Deny', kind: 'reject_once' }] });
        }
        if (text.includes('askform')) {
          elicit = await ask('elicitation/create', { sessionId: sid, message: 'Pick one', requestedSchema: { type: 'object', properties: {} } });
        }
        const reply = JSON.stringify({
          from: sess.forkedFrom,
          forkId: sid,
          cwd: sess.cwd,
          mcpServers: sess.mcpServers,
          meta: sess.meta,
          systemPrompt: sess.systemPrompt,
          model: sess.model,
          prompt: text,
          perm,
          elicit,
        });
        update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: reply.slice(0, 20) } });
        update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: reply.slice(20) } });
        update(sid, { sessionUpdate: 'session_info_update', title: 'Fork side title' });
        return r({ stopReason: 'end_turn' });
      }
      if (!steered.has(sid)) steered.set(sid, []);
      const sObj = sessions.get(sid);
      sObj.turns = sObj.turns || [];
      const turnIdx = sObj.turns.length;
      const historyStart = sObj.history.length;
      const turnId = `t${turnIdx}`;
      const cursorId = turnIdx > 0 ? `before:${turnId}` : null;
      sObj.turns.push({ turnId, cursorId, historyStart });
      if ((REWIND || (STD_REWIND && clientCaps?.session?.cursors != null && clientCaps?.session?.rewind != null)) && cursorId) {
        update(sid, { sessionUpdate: 'cursor_update', cursorId, capabilities: { fork: {}, rewind: {} }, anchor: { type: 'agent_message', messageId: `m${turnIdx - 1}`, position: 'after' } });
      }
      sObj.history.push({ sessionUpdate: 'user_message_chunk', content: { type: 'text', text: full } });
      cancelled.delete(sid);
      if (text.includes('commands')) update(sid, { sessionUpdate: 'available_commands_update', availableCommands: [{ name: 'review', description: 'Review a PR', input: { hint: 'pr-number' } }] });
      update(sid, { sessionUpdate: 'agent_thought_chunk', ...(AIR_FORK || REWIND ? { messageId: `th${turnIdx}` } : {}), content: { type: 'text', text: 'Thinking about it' } });
      for (const w of told?.includes('say ') ? [told.split('say ')[1]] : ['Sure', ', ', 'editing ', 'the file.']) { update(sid, { sessionUpdate: 'agent_message_chunk', ...(AIR_FORK || REWIND ? { messageId: `m${turnIdx}` } : {}), content: { type: 'text', text: w } }); await sleep(5); }
      if (told !== null) {
        if (told.includes('plan')) update(sid, { sessionUpdate: 'plan', entries: [{ content: 'Read it', status: 'completed', priority: 'medium' }, { content: 'Write the parser', status: 'in_progress', priority: 'medium' }] });
        if (told.includes('newdoc')) {
          const doc = (sObj.cwd ? sObj.cwd.replace(/[\\/]$/, '') : '/tmp/proj') + '/STUDY.md';
          update(sid, { sessionUpdate: 'tool_call', toolCallId: 'd' + turnIdx, title: 'Write STUDY.md', kind: 'edit', status: 'completed', locations: [{ path: doc }], content: [{ type: 'diff', path: doc, oldText: null, newText: 'one\ntwo\n' }] });
        }
        if (told.includes('commit')) update(sid, { sessionUpdate: 'tool_call', toolCallId: 'g' + turnIdx, title: 'git commit -m "Fix it"', kind: 'execute', status: 'completed', rawInput: { command: 'git commit -m "Fix it"' }, content: [{ type: 'content', content: { type: 'text', text: '[main 1a2b3c4] Fix it\n 1 file changed' } }] });
        const usage = told.match(/usage (\d+) (\d+)/);
        if (usage) update(sid, { sessionUpdate: 'usage_update', used: Number(usage[1]), size: Number(usage[2]) });
        if (told.includes('askform')) await ask('elicitation/create', { sessionId: sid, mode: 'form', message: 'Which one?', requestedSchema: { type: 'object', properties: {} } });
        if (told.includes('die')) process.exit(1);
      }
      const goes = text.match(/setmode:([\w-]+)/)?.[1];
      if (goes) {
        sObj.mode = goes;
        update(sid, { sessionUpdate: 'current_mode_update', currentModeId: goes });
      }
      // not in an "ext:" prompt: there it is in the tool's arguments
      if (text.includes('edit') && !text.startsWith('ext:')) {
        update(sid, { sessionUpdate: 'tool_call', toolCallId: 't1', title: 'Edit README.md', kind: 'edit', status: 'pending', locations: [{ path: '/tmp/proj/README.md' }], content: [{ type: 'diff', path: '/tmp/proj/README.md', oldText: 'a\nb\n', newText: 'a\nc\n' }] });
        const autoOk = (sessions.get(sid)?.mode === 'auto' && !text.includes('risky')) || RUNS_ALL.includes(sessions.get(sid)?.mode);
        let ok = true;
        if (!autoOk) {
          const slot = activePrompt.get(sid);
          if (slot) slot.pendingAsk++;
          let res;
          try {
            res = await ask('session/request_permission', { sessionId: sid, toolCall: { toolCallId: 't1', title: 'Edit README.md' }, options: [
              { optionId: 'allow', name: 'Allow', kind: 'allow_once' }, { optionId: 'always', name: 'Always allow', kind: 'allow_always' }, { optionId: 'deny', name: 'Deny', kind: 'reject_once' }] });
          } finally {
            if (slot) slot.pendingAsk--;
          }
          if (res?.outcome?.outcome === 'cancelled' || cancelled.has(sid)) return r({ stopReason: 'cancelled' });
          ok = res?.outcome?.optionId !== 'deny';
        }
        update(sid, { sessionUpdate: 'tool_call_update', toolCallId: 't1', status: ok ? 'completed' : 'failed' });
        update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: ok ? ' Done.' : ' Skipped.' } });
      }
      if (text.includes('delegate')) {
        // like claude-agent-acp: declaring _meta.jetbrains.air downgrades subagents from RFD (subagent_update)
        // to AIR's older draft (subagent_spawned / subagent_state_update)
        const isAir = clientCaps?._meta?.jetbrains?.air != null && typeof clientCaps._meta.jetbrains.air === 'object';
        const c = 'child-' + sid, g = 'grand-' + sid;
        if (isAir) {
          update(sid, { sessionUpdate: 'subagent_spawned', subagentSessionId: c, name: 'Explore', task: 'Explore the repo', capabilities: {} });
          update(c, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'child looks' } });
          update(sid, { sessionUpdate: 'subagent_state_update', subagentSessionId: c, state: 'completed' });
          update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'parent done' } });
        } else {
        // like claude-agent-acp's subagents RFD form: a child session announced on the parent, its own updates and
        // permission requests on the child's id, a grandchild announced on the child
        update(sid, { sessionUpdate: 'subagent_update', sessionId: c, title: 'Explore the repo', description: 'Explore', state: { state: 'running' } });
        update(c, { sessionUpdate: 'session_message', messageId: 'm-in', senderSessionId: sid, recipientSessionId: c, content: [{ type: 'text', text: 'look around' }] });
        update(c, { sessionUpdate: 'config_option_update', configOptions: [{ id: 'model', name: 'Model', category: 'model', type: 'select', currentValue: 'fable', options: [{ value: 'fable', name: 'Fable 5.2' }] }] });
        update(c, { sessionUpdate: 'available_commands_update', availableCommands: [] });
        update(c, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'child looks' } });
        update(c, { sessionUpdate: 'tool_call', toolCallId: 'ct1', title: 'Edit a.txt', kind: 'edit', status: 'pending', _meta: { claudeCode: { toolName: 'Edit', parentToolUseId: 'launch-1' } } });
        const res = await ask('session/request_permission', { sessionId: c, toolCall: { toolCallId: 'ct1', title: 'Edit a.txt' }, options: [{ optionId: 'allow', name: 'Allow', kind: 'allow_once' }, { optionId: 'deny', name: 'Deny', kind: 'reject_once' }] });
        update(c, { sessionUpdate: 'tool_call_update', toolCallId: 'ct1', status: res?.outcome?.optionId === 'allow' ? 'completed' : 'failed' });
        update(c, { sessionUpdate: 'subagent_update', sessionId: g, title: 'Nested', state: { state: 'running' } });
        update(g, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'grandchild' } });
        update(g, { sessionUpdate: 'session_info_update', title: 'not the root title' });
        update(c, { sessionUpdate: 'subagent_update', sessionId: g, state: { state: 'idle', stopReason: 'end_turn' } });
        update(c, { sessionUpdate: 'agent_message_chunk', messageId: 'shared', content: { type: 'text', text: 'child final' } });
        update(sid, { sessionUpdate: 'agent_message_chunk', messageId: 'shared', content: { type: 'text', text: 'parent done' } });
        // "bg": a background subagent that is still working when the parent's prompt returns
        if (!text.includes('bg')) update(sid, { sessionUpdate: 'subagent_update', sessionId: c, state: { state: 'idle', stopReason: 'end_turn' } });
        // "bgend": that background subagent finishes a moment after the prompt returned
        if (text.includes('bgend')) setTimeout(() => update(sid, { sessionUpdate: 'subagent_update', sessionId: c, state: { state: 'idle', stopReason: 'end_turn' } }), 300);
        }
      }
      if (text.includes('orchestrate')) {
        // like agy / Orchestrator: invoke_subagent is emitted only as a tool_call (no subagent_update) and completes
        // immediately when launched while the subagent keeps running until the parent turn ends
        update(sid, { sessionUpdate: 'tool_call', toolCallId: 'call_orch_1', name: 'invoke_subagent', status: 'in_progress', kind: 'other', title: 'Run invoke_subagent',
          args: { Role: 'Feature Coder', TypeName: 'DeepCoder', Model: 'pro', Prompt: 'Implement widget' },
          rawInput: { Role: 'Feature Coder', TypeName: 'DeepCoder', Model: 'pro', Prompt: 'Implement widget' } });
        update(sid, { sessionUpdate: 'tool_call_update', toolCallId: 'call_orch_1', status: 'completed' });
        update(sid, { sessionUpdate: 'tool_call', toolCallId: 'call_orch_2', name: 'invoke_subagent', status: 'in_progress', kind: 'other', title: 'Run invoke_subagent',
          args: { Role: 'Failing Researcher', TypeName: 'DeepInvestigator', Model: 'inherit', Prompt: 'Search logs' },
          rawInput: { Role: 'Failing Researcher', TypeName: 'DeepInvestigator', Model: 'inherit', Prompt: 'Search logs' } });
        update(sid, { sessionUpdate: 'tool_call_update', toolCallId: 'call_orch_2', status: 'failed', rawOutput: { error: 'quota exceeded' } });
        if (text.includes('killall')) {
          update(sid, { sessionUpdate: 'tool_call', toolCallId: 'call_kill_1', name: 'manage_subagents', status: 'in_progress', kind: 'other', title: 'Run manage_subagents',
            args: { Action: 'kill_all' }, rawInput: { Action: 'kill_all' } });
          update(sid, { sessionUpdate: 'tool_call_update', toolCallId: 'call_kill_1', status: 'completed' });
        } else {
          await sleep(40);
        }
        update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'Orchestrator finished.' } });
      }
      // "phone: <code>": call the js tool of the session's acp MCP server, as the model would
      let mockMcp;
      if (text.includes('phone:')) {
        const s = sessions.get(sid);
        const serverId = text.includes('strayserver') ? 'not-declared' : s.mcpServers?.find(x => x.type === 'acp')?.serverId;
        const call = serverId ? mcp(serverId, 'tools/call', { name: text.includes('strangetool') ? 'nope' : 'js', arguments: { code: text.split('phone:')[1].trim() } }) : null;
        // "giveup": cancel the call a moment later, as the harness does when the turn is stopped
        if (call && text.includes('giveup')) setTimeout(() => out({ jsonrpc: '2.0', method: '$/cancel_request', params: { requestId: call.id } }), 150);
        mockMcp = { servers: s.mcpServers ?? [], connects: s.mcpConnects ?? 0, setup: s.mcp ?? null, call: await call };
      }
      // "ext: <server> <tool> <json arguments>": call a tool of one of the session's MCP servers, acp or stdio (to the
      // end of that line, so it may sit inside a longer prompt)
      let mockExt;
      if (text.includes('ext:')) {
        const s = sessions.get(sid);
        const [server, tool, ...rest] = text.slice(text.indexOf('ext:') + 4).split('\n')[0].trim().split(' ');
        const json = rest.filter(w => w !== 'giveup' && w !== 'stale' && w !== 'slow' && w !== 'progress').join(' ');   // flags may follow the arguments
        const args = json ? JSON.parse(json) : {};
        const decl = s.mcpServers?.find(x => x.name === server);
        let call = null;
        let allowed = true;
        if (MCP_PERMISSION && decl) {
          const lazy = { name: 'call_mcp_tool', rawInput: { ServerName: server, ToolName: tool, Arguments: args } };
          if (MCP_PERMISSION === 'agy-before') update(sid, { sessionUpdate: 'tool_call', toolCallId: 'mcp1', title: 'MCP Tool ' + tool, kind: 'other', status: 'pending', ...lazy });
          const toolCall = MCP_PERMISSION.startsWith('agy-')
            ? { toolCallId: 'mcp1', title: 'MCP Tool ' + tool, kind: 'other', status: 'pending', ...(MCP_PERMISSION === 'agy-lazy' ? lazy : {}) }
            : MCP_PERMISSION === 'claude'
            ? { toolCallId: 'mcp1', title: tool, kind: 'other', rawInput: args, _meta: { claudeCode: { toolName: 'mcp__' + server + '__' + tool, mcpServer: { name: server, source: 'dynamic' } } } }
            : { toolCallId: 'mcp1', name: 'mcp_' + server + '_' + tool, title: 'Run mcp_' + server + '_' + tool, kind: 'other', status: 'pending', rawInput: args, args };
          const res = await ask('session/request_permission', { sessionId: sid, toolCall, options: [{ optionId: 'allow', name: 'Allow', kind: 'allow_once' }, { optionId: 'deny', name: 'Deny', kind: 'reject_once' }] });
          allowed = res?.outcome?.optionId === 'allow';
          if (!allowed) call = 'denied';
        }
        if (allowed && decl?.type === 'acp') {
          const pending = mcp(text.includes('stale') ? s.staleServerId ?? decl.serverId : decl.serverId, 'tools/call', { name: tool, arguments: args }, text.includes('progress') ? { progressToken: 'token-1' } : {});
          if (text.includes('giveup')) setTimeout(() => out({ jsonrpc: '2.0', method: '$/cancel_request', params: { requestId: pending.id } }), 150);
          call = await pending;
        } else if (allowed && decl?.command) {
          const c = s.stdio[server];
          const pending = c.request('tools/call', { name: tool, arguments: args });
          if (text.includes('giveup')) setTimeout(() => c.notify('notifications/cancelled', { requestId: pending.id, reason: 'stopped' }), 150);
          call = await pending;
        }
        mockExt = { servers: s.mcpServers ?? [], setup: s.setup?.[server] ?? null, call, systemPrompt: s.systemPrompt, meta: s.meta, loads: s.loads ?? 0, loadSystemPrompt: s.loadSystemPrompt ?? null, loadMeta: s.loadMeta ?? null, notes: [...mcpNotes], requests: mcpRequests };
      }
      if (text.includes('fail-with-usage')) {
        update(sid, { sessionUpdate: 'usage_update', _meta: { antigravity: { turnUsage: { inputTokens: 2400, cachedReadTokens: 800, cachedWriteTokens: 0, outputTokens: 120, thoughtTokens: 40, totalTokens: 3320 } } } });
        return out({ jsonrpc: '2.0', id: m.id, error: { code: -32099, message: 'simulated mid-turn failure' } });
      }
      if (text.includes('stubborn')) await sleep(300);   // ignores cancel and ends normally
      if (text.includes('slow')) { for (let i = 0; i < 40 && !cancelled.has(sid); i++) await sleep(25); if (cancelled.has(sid)) return r({ stopReason: 'cancelled' }); }
      for (const s of steered.get(sid).splice(0)) update(sid, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: ' steered: ' + s } });
      // "bigreply <n>": one message and one tool output of n characters, each in a single update (one stdout line)
      const big = text.match(/bigreply (\d+)/);
      if (big) {
        const n = Number(big[1]);
        const body = '0123456789abcdef'.repeat(Math.ceil(n / 16)).slice(0, n);
        update(sid, { sessionUpdate: 'agent_message_chunk', messageId: 'big', content: { type: 'text', text: body } });
        update(sid, { sessionUpdate: 'tool_call', toolCallId: 'big1', title: 'Big output', kind: 'execute', status: 'completed', content: [{ type: 'content', content: { type: 'text', text: body } }] });
      }
      // "textreply <n>": a tool-free reply of n characters in two chunks
      const tr = text.match(/textreply (\d+)/);
      if (tr) {
        const n = Number(tr[1]);
        const body = 'abcdefghij'.repeat(Math.ceil(n / 10)).slice(0, n);
        update(sid, { sessionUpdate: 'agent_message_chunk', messageId: 'tr', content: { type: 'text', text: body.slice(0, n >> 1) } });
        update(sid, { sessionUpdate: 'agent_message_chunk', messageId: 'tr', content: { type: 'text', text: body.slice(n >> 1) } });
      }
      // what reached the agent of each picture in the prompt
      const mockImages = p.prompt?.filter(b => b.type === 'image').map(b => crypto.createHash('sha256').update(b.data ?? '').digest('hex'));
      // MOCK_LIST_ONLY_TITLE=1: mimic agy acp omitting session_info_update and only exposing the title in session/list
      if (process.env.MOCK_LIST_ONLY_TITLE === '1') {
        if (text.includes('send-info')) {
          update(sid, { sessionUpdate: 'session_info_update', title: 'Authoritative Info Title' });
        } else if (text.startsWith('rename-in-list:')) {
          sObj.title = text.slice('rename-in-list:'.length).trim();
        } else if (text.includes('upgrade-title')) {
          sObj.title = 'Upgraded Summary';
        } else if (text.includes('broken-utf8')) {
          sObj.title = '哇塞，我觉得这个功能有点太爽了，\uFFFD...';
        } else if (!sObj.title) {
          sObj.title = text.slice(0, 20) + '...';
        }
      } else {
        update(sid, { sessionUpdate: 'session_info_update', title: 'Chat: ' + text.slice(0, 20), _meta: { mockPrompt: full, ...(mockImages?.length ? { mockImages } : {}), ...(mockMcp ? { mockMcp } : {}), ...(mockExt ? { mockExt } : {}) } });
      }
      return r({ stopReason: 'end_turn', usage: { inputTokens: 1000, outputTokens: 40, thoughtTokens: 10, totalTokens: 1050 } });
}

readline.createInterface({ input: process.stdin }).on('line', line => {
  if (!line.trim()) return;
  const m = JSON.parse(line);
  if (m.method === 'session/cancel') { cancelled.add(m.params.sessionId); return; }
  if (m.method === 'mcp/message' && m.id == null) { mcpNotes.push(m.params); return; }
  if (m.method && m.id != null) { handle(m); return; }
  if (!m.method && pendingClient.has(m.id)) { const f = pendingClient.get(m.id); pendingClient.delete(m.id); f(m.error ? { rpcError: m.error } : m.result); }
});
