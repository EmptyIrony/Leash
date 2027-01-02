import { execFileSync } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
// The scenarios run.mjs plays against both bridges. A step is [name, async ctx => {...}]: ctx.call(method, params)
// sends a call and waits for its result; ctx.p.send / ctx.p.until talk to the socket directly; ctx.vars carries ids
// between steps. Everything the phone receives during a step is compared.
const text = t => [{ type: 'text', text: t }];
const newSession = async (c, agentId) => { const r = await c.call('session/new', { cwd: c.home, ...(agentId ? { agentId } : {}) }); c.vars.sid = r.result?.sessionId; return r; };
const prompt = (c, t, extra = {}) => c.call('session/prompt', { sessionId: c.vars.sid, id: randomUUID(), prompt: text(t), ...extra }, 15000);

/** Loads the conversation as the app does after a reconnect: what became of these messages, and the user's texts. */
async function attach(c, outbox) {
  const r = (await c.call('bridge/attach', { sessionId: c.vars.sid, sinceSeq: 0, outbox }, 15000)).result;
  const texts = r?.events?.map(e => e.update).filter(u => u.sessionUpdate === 'user_message_chunk').map(u => u.content.text);
  return { states: outbox.map(id => r?.outbox?.find(s => s.id === id)?.state), texts };
}

const must = (ok, what) => { if (!ok) throw new Error('not so: ' + what); };
/** The project c.vars.pid as the last board has it, once f holds. */
async function board(c, f, ms = 15000) {
  const last = () => c.p.inbox.findLast(m => m.op === 'projects')?.board.projects.find(p => p.id === c.vars.pid);
  await c.p.until(() => { const p = last(); return p && f(p); }, ms).catch(() => { throw new Error('no such board; the last: ' + JSON.stringify(last())); });
  return last();
}

/** Answers the next request to this client as a desktop app does; answer(payload, root): the result. */
async function asApp(c, kind, answer) {
  c.vars.answered ??= new Set();
  const m = await c.p.until(m => m.op === 'workspace_request' && !c.vars.answered.has(m.id), 15000);
  c.vars.answered.add(m.id);
  must(m.kind === kind, 'asked ' + kind + ', not ' + m.kind);
  c.p.send({ op: 'workspace_response', id: m.id, ok: true, payload: JSON.stringify(answer(JSON.parse(m.payload), m.root)) });
}

export const scenarios = [
  {
    name: 'basics',
    steps: [
      ['ping', async c => { c.p.send({ op: 'ping', t: 1 }); await c.p.until(m => m.op === 'pong'); }],
      ['info', c => c.call('bridge/info')],
      ['agents', c => c.call('bridge/agents')],
      ['new session', c => newSession(c)],
      ['prompt', c => prompt(c, 'hi')],
      ['list', c => c.call('session/list', { cwd: c.home })],
      ['unknown method', c => c.call('initialize')],
      ['unknown op', async c => { c.p.send({ op: 'nope' }); await c.p.until(m => m.op === 'error'); }],
    ],
  },
  {
    name: 'permission',
    steps: [
      ['new session', c => newSession(c)],
      ['edit asks', async c => {
        c.p.send({ op: 'call', id: 50, method: 'session/prompt', params: { sessionId: c.vars.sid, id: randomUUID(), prompt: text('edit it') } });
        const q = await c.p.until(m => m.op === 'request');
        c.vars.key = q.key;
      }],
      ['allow', async c => {
        c.p.send({ op: 'reply', id: 51, key: c.vars.key, result: { outcome: { outcome: 'selected', optionId: 'allow' } } });
        await c.p.until(m => m.op === 'result' && m.id === 50);
      }],
      ['reply twice', async c => { c.p.send({ op: 'reply', id: 52, key: c.vars.key, result: {} }); await c.p.until(m => m.id === 52); }],
      ['deny', async c => {
        c.p.send({ op: 'call', id: 53, method: 'session/prompt', params: { sessionId: c.vars.sid, id: randomUUID(), prompt: text('edit again') } });
        const q = await c.p.until(m => m.op === 'request' && m.key !== c.vars.key);
        c.p.send({ op: 'reply', id: 54, key: q.key, result: { outcome: { outcome: 'selected', optionId: 'deny' } } });
        await c.p.until(m => m.op === 'result' && m.id === 53);
      }],
      ['auto mode', async c => { await c.call('session/set_mode', { sessionId: c.vars.sid, modeId: 'auto' }); await prompt(c, 'edit quietly'); }],
    ],
  },
  {
    name: 'cancel and queue',
    // the mock's "stubborn" turn lasts 300 ms, as long as the board waits before it shows a turn: whether the board
    // goes out at all is a race on a slow machine, in either bridge (the team scenario covers the board)
    ignore: ['team'],
    steps: [
      ['new session', c => newSession(c)],
      ['slow, then a queued prompt', async c => {
        c.p.send({ op: 'call', id: 60, method: 'session/prompt', params: { sessionId: c.vars.sid, id: randomUUID(), prompt: text('slow one') } });
        await c.p.until(m => m.op === 'turn' && m.running);
        c.p.send({ op: 'call', id: 61, method: 'session/prompt', params: { sessionId: c.vars.sid, id: randomUUID(), prompt: text('after that') } });
        await c.p.until(m => m.op === 'queue' || (m.op === 'result' && m.id === 61));
      }],
      ['cancel', async c => {
        await c.call('session/cancel', { sessionId: c.vars.sid });
        await c.p.until(m => m.op === 'result' && m.id === 60);
        await c.p.until(m => m.op === 'result' && m.id === 61, 10000);
      }],
      ['stubborn', c => prompt(c, 'stubborn')],
    ],
  },
  {
    name: 'a message on a weak link',
    mockArgs: ['--store'],
    steps: [
      ['new session', c => newSession(c)],
      ['the link goes before the answer', async c => {
        c.vars.first = randomUUID();
        c.p.send({ op: 'call', id: 80, method: 'session/prompt', params: { sessionId: c.vars.sid, id: c.vars.first, prompt: text('hi from the train') } });
        await c.p.until(m => m.op === 'turn' && m.running);
        await c.connect();
        must((await attach(c, [c.vars.first])).states[0] !== 'unknown', 'the bridge knows the message');
        must((await prompt(c, 'hi from the train', { id: c.vars.first })).result?.outcome === 'alreadySent', 'a repeated id is not run');
      }],
      ['twice into the queue', async c => {
        c.vars.queued = randomUUID();
        c.p.send({ op: 'call', id: 81, method: 'session/prompt', params: { sessionId: c.vars.sid, id: randomUUID(), prompt: text('slow one') } });
        await c.p.until(m => m.op === 'turn' && m.running);
        must((await prompt(c, 'after that', { id: c.vars.queued })).result?.outcome === 'queued', 'it is queued');
        const again = (await prompt(c, 'after that', { id: c.vars.queued })).result;
        must(again?.outcome === 'alreadySent' && again.state === 'queued', 'it is queued once: ' + JSON.stringify(again));
      }],
      ['the bridge restarts', async c => {
        await c.connect({ restart: true });
        const { states } = await attach(c, [c.vars.first, c.vars.queued]);
        must(states[0] === 'done' && states[1] === 'unknown', 'one ran, the other went with the queue: ' + states);
        await prompt(c, 'after that', { id: c.vars.queued });
        must((await prompt(c, 'after that', { id: c.vars.queued })).result?.state === 'done', 'it ran');
        const { texts } = await attach(c, []);
        for (const t of ['hi from the train', 'after that']) must(texts.filter(x => x === t).length === 1, t + ' is there once: ' + JSON.stringify(texts));
      }],
    ],
  },
  {
    name: 'commands and config',
    steps: [
      ['new session', c => newSession(c)],
      ['commands', c => prompt(c, 'commands')],
      ['model', c => c.call('session/set_config_option', { sessionId: c.vars.sid, configId: 'model', value: 'gemini-4-carbon' })],
      ['bad mode', c => c.call('session/set_mode', { sessionId: c.vars.sid, modeId: 'nope' })],
      ['close', c => c.call('session/close', { sessionId: c.vars.sid })],
    ],
  },
  {
    name: 'subagents',
    steps: [
      ['new session', c => newSession(c)],
      ['delegate', async c => {
        c.p.send({ op: 'call', id: 70, method: 'session/prompt', params: { sessionId: c.vars.sid, id: randomUUID(), prompt: text('delegate please') } });
        const q = await c.p.until(m => m.op === 'request');
        c.p.send({ op: 'reply', id: 71, key: q.key, result: { outcome: { outcome: 'selected', optionId: 'allow' } } });
        await c.p.until(m => m.op === 'result' && m.id === 70);
      }],
    ],
  },
  {
    name: 'shell',
    steps: [
      ['new session', c => newSession(c)],
      ['echo', async c => {
        await c.call('bridge/shell', { sessionId: c.vars.sid, id: randomUUID(), command: 'echo leash' });
        await c.p.until(m => m.op === 'shell' && !m.running);
        await c.p.until(m => m.op === 'turn' && !m.running);
      }],
      ['empty', c => c.call('bridge/shell', { sessionId: c.vars.sid, id: randomUUID(), command: ' ' })],
      ['unknown session', c => c.call('bridge/shell', { sessionId: 'nope', id: randomUUID(), command: 'ls' })],
    ],
  },
  {
    name: 'two agents',
    agents: ['alpha', 'beta'],
    steps: [
      ['agents', c => c.call('bridge/agents')],
      ['new on beta', c => newSession(c, 'beta')],
      ['prompt beta', c => prompt(c, 'hi beta')],
      ['list all', c => c.call('session/list', {})],
      ['unknown agent', c => c.call('session/new', { cwd: c.home, agentId: 'gamma' })],
    ],
  },
  {
    name: 'read marks',
    steps: [
      ['new session', c => newSession(c)],
      ['prompt', async c => {
        await prompt(c, 'hi');
        // the turn's end comes with the bridge's clock, the one bridge/read stamps
        await c.p.until(m => m.op === 'turn' && m.sessionId === c.vars.sid && m.running === false && m.turnEndedAt > 0);
      }],
      ['read', async c => {
        const r = await c.call('bridge/read', { sessionId: c.vars.sid });
        if (!(r.result?.seenAt > 0) || r.result.markedUnread !== false) throw new Error('bad read: ' + JSON.stringify(r));
        await c.p.until(m => m.op === 'read' && m.sessionId === c.vars.sid);
      }],
      ['mark unread', c => c.call('bridge/read', { sessionId: c.vars.sid, unread: true })],
      ['list', async c => {
        const r = await c.call('session/list', {});
        const l = r.result?.sessions?.find(s => s.sessionId === c.vars.sid);
        if (!(l?.seenAt > 0) || l.markedUnread !== true || !(l.turnEndedAt > 0)) throw new Error('list lacks the read marks: ' + JSON.stringify(l));
      }],
      ['no session', c => c.call('bridge/read', {})],
    ],
  },
  {
    name: 'load old session',
    steps: [
      ['list', c => c.call('session/list', { cwd: '/tmp/proj' })],
      ['load', c => c.call('session/load', { sessionId: 'old-1', cwd: '/tmp/proj' })],
      ['detach', c => c.call('bridge/detach', { sessionId: 'old-1' })],
      ['attach', c => c.call('bridge/attach', { sessionId: 'old-1' })],
    ],
  },
  {
    name: 'team thread',
    agents: ['alpha', 'beta'],
    tail: 600,
    steps: [
      ['board', c => c.call('team/board')],
      ['start', async c => { const r = await c.call('team/start', { agent: 'alpha', cwd: c.home, text: 'Build the menu\nwith a springy press' }, 15000); c.vars.tid = r.result?.thread?.id; await c.p.until(m => m.op === 'team' && m.board.threads[0] && !m.board.threads[0].running, 15000); }],
      ['send', async c => { await c.call('team/send', { threadId: c.vars.tid, text: 'make it softer' }, 15000); }],
      ['empty send', c => c.call('team/send', { threadId: c.vars.tid, text: '  ' })],
      ['hand over', async c => {
        await c.call('team/handOver', { threadId: c.vars.tid, to: 'beta', question: 'Which curve?' }, 15000);
        await c.p.until(m => m.op === 'team' && m.board.threads[0]?.holder === 'beta' && !m.board.threads[0]?.handoff && !m.board.threads[0]?.running, 20000);
      }],
      ['hand to holder', c => c.call('team/handOver', { threadId: c.vars.tid, to: 'beta' })],
      ['done', c => c.call('team/done', { threadId: c.vars.tid })],
      ['reopen', c => c.call('team/reopen', { threadId: c.vars.tid })],
      ['rename', c => c.call('team/rename', { threadId: c.vars.tid, title: 'Menu' })],
      ['schedule', async c => { const r = await c.call('team/schedule', { agent: 'alpha', cwd: c.home, text: 'daily check', time: '09:00', days: [1, 2, 3, 4, 5] }); c.vars.sch = r.result?.schedule?.id ?? r.result?.id; }],
      ['unschedule', c => c.call('team/unschedule', { id: c.vars.sch })],
      ['bad agent', c => c.call('team/start', { agent: 'gamma', cwd: c.home, text: 'x' })],
    ],
  },
  {
    name: 'project',
    agents: ['alpha', 'beta'],
    tail: 600,
    steps: [
      // both mocks number their conversations from s1: alpha's go ahead, so none of the project's have the same one
      ['ids', async c => { for (let i = 0; i < 9; i++) await c.call('session/new', { cwd: c.home, agent: 'alpha' }); }],
      ['create', async c => {
        const r = await c.call('projects/create', { name: 'Game', agent: 'alpha', cwd: c.home, goal: 'hello', context: 'Use Rust.' });
        c.vars.pid = r.result.project.id;
        const b = await board(c, p => p.coordinator.sessionId && !p.coordinator.running && p.coordinator.step);
        c.vars.sid = b.coordinator.sessionId;
      }],
      // the coordinator starts a task with its own tool, as a model does; the news of it comes back by itself
      ['spawn', async c => {
        await prompt(c, 'ext: project spawn_task {"title":"Parser","prompt":"Write it. mock: askform commit newdoc"}');
        const p = await board(c, p => p.tasks[0]?.wait?.reason === 'question');
        must(p.tasks[0].agent === 'alpha' && p.counts.waiting === 1, 'the task asks');
        c.vars.tid = p.tasks[0].id;
        c.p.send({ op: 'reply', id: 70, key: p.tasks[0].wait.requestKey, result: { action: 'decline' } });
        const q = await board(c, p => p.tasks[0].status === 'readyForReview' && p.wakes.used === 1 && !p.coordinator.running);
        must(q.tasks[0].stats.commits === 1 && q.tasks[0].stats.files === 1, 'its outputs');
      }],
      ['the prompts as the apps see them', async c => {
        const r = await c.call('bridge/attach', { sessionId: c.vars.sid });
        const news = JSON.stringify(r).includes('"kind":"events"') || c.p.inbox.some(m => m.op === 'update' && m.update?._meta?.leash?.project?.kind === 'events');
        must(news, 'the news is marked');
        must(!JSON.stringify(c.p.inbox.filter(m => m.op === 'update' && m.update?.sessionUpdate === 'user_message_chunk')).includes('<leash-project'), 'no wrapper on the way to a phone');
      }],
      ['notes', async c => {
        const r = await c.call('projects/contextSet', { projectId: c.vars.pid, markdown: 'Use Rust 2024.', revision: 1 });
        must(r.result.info.revision === 2, 'saved');
        const old = await c.call('projects/contextSet', { projectId: c.vars.pid, markdown: 'x', revision: 1 });
        must(old.error?.kind === 'contextChanged' || JSON.stringify(old).includes('contextChanged'), 'an old revision is refused');
        await prompt(c, 'ext: project update_context {"markdown":"mine","revision":1}');
        must((await c.call('projects/context', { projectId: c.vars.pid })).result.markdown === 'Use Rust 2024.', 'the user keeps their words');
      }],
      ['hand off', async c => {
        await c.call('projects/taskHandoff', { projectId: c.vars.pid, taskId: c.vars.tid, to: 'beta', question: 'mock: say half' });
        await board(c, p => p.tasks[0].agent === 'beta' && (p.tasks[0].wait || p.tasks[0].status === 'readyForReview'), 20000);
      }],
      ['done and a report', async c => {
        await c.call('projects/taskStop', { projectId: c.vars.pid, taskId: c.vars.tid });
        await c.call('projects/taskStatus', { projectId: c.vars.pid, taskId: c.vars.tid, status: 'done' });
        await prompt(c, 'ext: project publish_report {"title":"Milestone","headline":"It parses.","body":"# Done"}');
        const p = await board(c, p => p.reports.length === 1 && p.counts.done === 1);
        const r = await c.call('projects/report', { projectId: c.vars.pid, reportId: p.reports[0].id });
        must(r.result.head.headline === 'It parses.' && r.result.lanes.length === 1, 'the report');
      }],
      ['marks in the list', async c => {
        const r = await c.call('session/list', {});
        must(r.result.sessions.some(s => s.project?.id === c.vars.pid && s.project.taskId === c.vars.tid), 'the task\'s conversation is marked');
      }],
      ['fresh coordinator', async c => {
        await board(c, p => !p.coordinator.running);
        await c.call('projects/coordinatorReset', { projectId: c.vars.pid });
        await board(c, p => p.coordinator.earlier.length === 1 && p.coordinator.step && !p.coordinator.running);
      }],
      ['archive and restore', async c => {
        const r = await c.call('projects/archive', { projectId: c.vars.pid });
        must(r.result.board.archived.length === 1 && !r.result.board.projects.length, 'archived');
        await c.call('projects/restore', { projectId: c.vars.pid });
        must((await c.call('projects/list')).result.board.projects.length === 1, 'back');
      }],
    ],
  },
  {
    // beta does not see this computer's files; the app that shows it is here opens the project's folder to it.
    // Only a macOS bridge has a folder that proves it (workspace/own.rs).
    name: 'a task through the app on this computer',
    on: 'darwin',
    agents: ['alpha', 'beta'],
    each: (id, repo) => id === 'beta' ? { container: true, env: { MOCK_MCP_ACP: '1' }, helper: [process.execPath, repo + '/bridge/remote/helper.mjs'] } : {},
    tail: 600,
    steps: [
      ['create', async c => {
        for (let i = 0; i < 9; i++) await c.call('session/new', { cwd: c.home, agent: 'alpha' });
        const r = await c.call('projects/create', { name: 'Game', agent: 'alpha', cwd: c.home, goal: 'hello' });
        c.vars.pid = r.result.project.id;
        const b = await board(c, p => p.coordinator.sessionId && !p.coordinator.running && p.coordinator.step);
        c.vars.sid = b.coordinator.sessionId;
        await c.call('bridge/attach', { sessionId: c.vars.sid });
      }],
      ['nobody is here', async c => {
        await prompt(c, 'ext: project spawn_task {"title":"Too soon","prompt":"mock: say x","agent":"beta"}');
        must(JSON.stringify(c.p.inbox).includes('Enable Local Workspace'), 'the coordinator is told what the user has to do');
        must((await board(c, () => true)).tasks.length === 0, 'no task');
      }],
      ['the app shows that it is here', async c => {
        const mac = { op: 'workspace_announce', enabled: true, peerId: 'mac-1', name: 'Mac', platform: 'macos', home: c.home, roots: [c.home], mcpServers: [], skills: [], abilities: ['tools', 'sameComputer'] };
        c.p.send(mac);
        const dir = execFileSync('/usr/bin/getconf', ['DARWIN_USER_TEMP_DIR'], { encoding: 'utf8' }).trim() + '/dev.leash.same-computer/';
        await asApp(c, 'sameComputer', (q, root) => { must(/^[0-9a-f]{32}$/.test(q.id) && !root, 'a name, no path'); return { word: fs.readFileSync(dir + q.id, 'utf8') }; });
      }],
      ['the task is bound', async c => {
        const asked = prompt(c, 'ext: project spawn_task {"title":"Far","prompt":"mock: say far","agent":"beta"}');
        await asApp(c, 'browse', (_, root) => { must(root === c.home, 'the project\'s folder'); return {}; });
        await asked;
        const p = await board(c, p => p.tasks[0]?.status === 'readyForReview');
        must(!p.workspace && p.tasks[0].agent === 'beta', 'the project is as it was');
        const s = (await c.call('session/list', {})).result.sessions.find(s => s.sessionId === p.tasks[0].sessionId && s.workspace);
        must(s?.workspace.peerId === 'mac-1' && s.workspace.root === c.home, 'its conversation works through the app');
      }],
    ],
  },
  {
    name: 'approve all in a project',
    agents: ['alpha'],
    steps: [
      ['create', async c => {
        const r = await c.call('projects/create', { name: 'Game', agent: 'alpha', cwd: c.home, goal: 'hello' });
        c.vars.pid = r.result.project.id;
        const b = await board(c, p => p.coordinator.sessionId && !p.coordinator.running && p.coordinator.step);
        c.vars.sid = b.coordinator.sessionId;
      }],
      // Turbo at the coordinator answers what waits in its task, and every app hears of the task's own Turbo
      ['on', async c => {
        await prompt(c, 'ext: project spawn_task {"title":"Edit","prompt":"mock: edit"}');
        const p = await board(c, p => p.tasks[0]?.wait?.reason === 'permission');
        c.vars.task = p.tasks[0].sessionId;
        await c.call('bridge/setAutoApprove', { sessionId: c.vars.sid, enabled: true });
        await board(c, p => p.tasks[0].status === 'readyForReview');
        await c.p.until(m => m.op === 'session_flags' && m.sessionId === c.vars.task && m.autoApprove);
      }],
      ['off', async c => {
        await c.call('bridge/setAutoApprove', { sessionId: c.vars.sid, enabled: false });
        await c.p.until(m => m.op === 'session_flags' && m.sessionId === c.vars.task && !m.autoApprove);
      }],
    ],
  },
  {
    name: 'extension',
    config: { extensions: { demo: { roles: { mock: 'reviewer' } }, broken: {} } },
    setup(home) {
      const dir = home + '/.leash/extensions';
      fs.mkdirSync(dir + '/demo', { recursive: true });
      fs.mkdirSync(dir + '/broken', { recursive: true });
      fs.writeFileSync(dir + '/demo/index.mjs', DEMO);
      fs.writeFileSync(dir + '/broken/index.mjs', 'export default () => ({ attach() {} });');
    },
    steps: [
      ['new session', c => newSession(c)],
      ['whoami', c => prompt(c, 'ext:demo whoami {"x":1}')],
      ['merge', c => prompt(c, 'ext:demo merge {"number":7}')],
      ['boom', c => prompt(c, 'ext:demo boom')],
      ['unknown tool', c => prompt(c, 'ext:demo nope')],
    ],
  },
];

const DEMO = `
export default async function create(options, { name, log }) {
  return {
    title: 'Demo',
    attach({ agentId, cwd }) { return { role: options.roles?.[agentId] ?? 'guest' }; },
    instructions(b) { return 'You are the ' + b.role + '. Only do ' + b.role + ' work.'; },
    tools(b) {
      return [
        { name: 'whoami', description: 'who is calling', inputSchema: { type: 'object', properties: {} } },
        ...(b.role === 'reviewer' ? [{ name: 'merge', description: 'merge a PR' }] : []),
        { name: 'boom', description: 'throws' },
      ];
    },
    async call(tool, args, ctx) {
      if (tool === 'whoami') return JSON.stringify({ role: ctx.binding.role, agentId: ctx.agentId, args });
      if (tool === 'merge') return { content: [{ type: 'text', text: 'merged #' + args.number }] };
      if (tool === 'boom') throw new Error('kaboom');
    },
  };
}
`;
