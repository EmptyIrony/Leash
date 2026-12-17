import fs from 'node:fs';
// The scenarios run.mjs plays against both bridges. A step is [name, async ctx => {...}]: ctx.call(method, params)
// sends a call and waits for its result; ctx.p.send / ctx.p.until talk to the socket directly; ctx.vars carries ids
// between steps. Everything the phone receives during a step is compared.
const text = t => [{ type: 'text', text: t }];
const newSession = async (c, agentId) => { const r = await c.call('session/new', { cwd: c.home, ...(agentId ? { agentId } : {}) }); c.vars.sid = r.result?.sessionId; return r; };
const prompt = (c, t, extra = {}) => c.call('session/prompt', { sessionId: c.vars.sid, prompt: text(t), ...extra }, 15000);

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
        c.p.send({ op: 'call', id: 50, method: 'session/prompt', params: { sessionId: c.vars.sid, prompt: text('edit it') } });
        const q = await c.p.until(m => m.op === 'request');
        c.vars.key = q.key;
      }],
      ['allow', async c => {
        c.p.send({ op: 'reply', id: 51, key: c.vars.key, result: { outcome: { outcome: 'selected', optionId: 'allow' } } });
        await c.p.until(m => m.op === 'result' && m.id === 50);
      }],
      ['reply twice', async c => { c.p.send({ op: 'reply', id: 52, key: c.vars.key, result: {} }); await c.p.until(m => m.id === 52); }],
      ['deny', async c => {
        c.p.send({ op: 'call', id: 53, method: 'session/prompt', params: { sessionId: c.vars.sid, prompt: text('edit again') } });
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
        c.p.send({ op: 'call', id: 60, method: 'session/prompt', params: { sessionId: c.vars.sid, prompt: text('slow one') } });
        await c.p.until(m => m.op === 'turn' && m.running);
        c.p.send({ op: 'call', id: 61, method: 'session/prompt', params: { sessionId: c.vars.sid, prompt: text('after that') } });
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
        c.p.send({ op: 'call', id: 70, method: 'session/prompt', params: { sessionId: c.vars.sid, prompt: text('delegate please') } });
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
        await c.call('bridge/shell', { sessionId: c.vars.sid, command: 'echo leash' });
        await c.p.until(m => m.op === 'shell' && !m.running);
        await c.p.until(m => m.op === 'turn' && !m.running);
      }],
      ['empty', c => c.call('bridge/shell', { sessionId: c.vars.sid, command: ' ' })],
      ['unknown session', c => c.call('bridge/shell', { sessionId: 'nope', command: 'ls' })],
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
        const l = r.result?.sessions?.find(s => s.sessionId === c.vars.sid)?._leash;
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
