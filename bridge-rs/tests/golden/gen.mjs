// Writes fixtures/*.json from the Node bridge's own functions, so the Rust port is checked against them.
// Run: node bridge-rs/tests/golden/gen.mjs   (from the repo root, with bridge/node_modules present)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = path.join(here, '../../../bridge/src');
const out = path.join(here, 'fixtures');
fs.mkdirSync(out, { recursive: true });
const write = (name, cases, indent = 1) => fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify(cases, null, indent) + '\n');
const load = async f => import(path.join(src, f));

const pngB64 = (w, h) => {
  const b = Buffer.alloc(33);
  Buffer.from([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 0, 0, 0, 13]).copy(b);
  b.write('IHDR', 12, 'latin1'); b.writeUInt32BE(w, 16); b.writeUInt32BE(h, 20);
  return b.toString('base64');
};

{
  const { phoneUpdate, imageSize } = await load('media.mjs');
  const png = pngB64(640, 480);
  const inputs = [
    { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'hi' } },
    { sessionUpdate: 'user_message_chunk', content: { type: 'image', mimeType: 'image/png', data: png, width: 1, extra: 'x' } },
    { sessionUpdate: 'user_message_chunk', content: { type: 'image', data: 'AAAA', uri: 'http://x' } },
    { sessionUpdate: 'user_message_chunk', content: { type: 'image', data: '', uri: 'http://x' } },
    { sessionUpdate: 'tool_call_update', toolCallId: 't', rawOutput: [{ type: 'image', source: { type: 'base64', media_type: 'image/jpeg', data: png } }, { type: 'text', text: 'ok' }] },
    { sessionUpdate: 'tool_call_update', toolCallId: 't', rawOutput: { type: 'image', file: { base64: png, type: 'image/png', originalSize: 9 } } },
    { sessionUpdate: 'tool_call_update', content: [{ type: 'content', content: { type: 'resource', resource: { uri: 'file:///a.png', mimeType: 'image/png', blob: png } } }] },
    { sessionUpdate: 'tool_call_update', content: [{ type: 'content', content: { type: 'resource', resource: { mimeType: 'text/plain', blob: png } } }] },
    { sessionUpdate: 'tool_call_update', _meta: { a: 1, claudeCode: { toolName: 'Read', toolResponse: { status: 'completed', isAsync: false, file: { base64: png } }, z: 2 }, b: 3 } },
    { sessionUpdate: 'tool_call_update', _meta: { claudeCode: { toolResponse: 'text' } } },
    { sessionUpdate: 'tool_call_update', _meta: { claudeCode: { toolResponse: null } } },
    { sessionUpdate: 'x', deep: [[{ type: 'image', mimeType: 'image/gif', data: Buffer.from('GIF89a\x05\x00\x07\x00', 'latin1').toString('base64') }]] },
  ];
  write('media_phone_update', inputs.map(i => ({ in: i, out: phoneUpdate(i) })));
  const jpeg = [0xff, 0xd8, 0xff, 0xc0, 0, 11, 8, 1, 0, 2, 0, 3];
  write('media_image_size', [jpeg, [0xff, 0xd8, 0xff, 0xda, 0, 2], [...Buffer.from('RIFF\0\0\0\0WEBPVP8X\0\0\0\0\0\0\0\0\x09\x00\x00\x0f\x00\x00', 'latin1')]]
    .map(b => ({ in: b, out: imageSize(Buffer.from(b)) })));
}
{
  const { normalizeUpdate, shellTranscript, compactEvents, fitSnapshot } = await load('hub.mjs');
  const tools = [
    { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'x' } },
    { sessionUpdate: 'tool_call', toolCallId: 'a', name: 'run_command', args: { CommandLine: 'ls', toolSummary: 'List files' } },
    { sessionUpdate: 'tool_call', toolCallId: 'b', name: 'view_file', args: { AbsolutePath: '/x' } },
    { sessionUpdate: 'tool_call', toolCallId: 'c', name: 'grep__search-x', args: {}, kind: 'read' },
    { sessionUpdate: 'tool_call_update', toolCallId: 'd', title: 'Read', content: [{ type: 'content', content: { type: 'text', text: 'hi' } }], rawOutput: { a: 1 } },
    { sessionUpdate: 'tool_call_update', toolCallId: 'e', title: 'Read', content: [], rawOutput: { a: 1 } },
    { sessionUpdate: 'tool_call', toolCallId: 'f', title: 'REPL', rawInput: { description: 'Do it' }, kind: 'other', _meta: { claudeCode: { toolName: 'REPL' } } },
    { sessionUpdate: 'tool_call', toolCallId: 'g', rawInput: {}, _meta: { claudeCode: { toolName: 'REPL' } } },
    { sessionUpdate: 'tool_call', toolCallId: 'h', name: 'browse_url', args: { summary: '' }, rawInput: 'kept' },
    { sessionUpdate: 'tool_call', toolCallId: 'i', title: 'T' },
    { sessionUpdate: 'tool_call', toolCallId: 'j' },
  ];
  write('hub_normalize_update', tools.map(i => ({ in: i, out: normalizeUpdate(structuredClone(i)) })));
  const shells = [
    ['ls <a> & b', { stdout: 'x>y', stderr: '', exitCode: 0 }],
    ['sleep 999', { stdout: '', stderr: 'partial', exitCode: null, signal: 'SIGKILL', timedOut: true }],
    ['yes', { stdout: 'y', stderr: 'e\n', exitCode: 2, truncated: true }],
    ['x', { stdout: undefined, exitCode: null }],
  ];
  write('hub_shell_transcript', shells.map(([command, r]) => ({ command, r, out: shellTranscript(command, r) })));
  const ev = (seq, update) => ({ seq, update });
  const sub = (u, child) => ({ ...u, _meta: { leash: { subagent: child } } });
  const compactIn = [
    [ev(1, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'he' } }), ev(2, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'llo' } }),
     ev(3, { sessionUpdate: 'agent_message_chunk', messageId: 'm', content: { type: 'text', text: 'a' } }), ev(4, { sessionUpdate: 'agent_message_chunk', messageId: 'm', content: { type: 'text', text: 'b' } }),
     ev(5, sub({ sessionUpdate: 'agent_message_chunk', messageId: 'm', content: { type: 'text', text: 'c' } }, 's1')),
     ev(6, { sessionUpdate: 'tool_call', toolCallId: 't1', title: 'Run', status: 'pending', kind: 'execute' }),
     ev(7, { sessionUpdate: 'agent_message_chunk', content: { type: 'image', data: 'x' } }),
     ev(8, { sessionUpdate: 'tool_call_update', toolCallId: 't1', status: 'completed', title: null, content: [{ type: 'content', content: { type: 'text', text: 'ok' } }] }),
     ev(9, { sessionUpdate: 'tool_call_update', toolCallId: 'zz', status: 'completed' }),
     ev(10, { sessionUpdate: 'agent_thought_chunk', content: { type: 'text', text: 't' } })],
  ];
  write('hub_compact_events', compactIn.map(i => ({ in: i, out: compactEvents(structuredClone(i)) })));
  const big = n => 'x'.repeat(n) + 'é😀';
  const fitCases = [];
  const base = [
    ev(1, { sessionUpdate: 'user_message_chunk', content: { type: 'text', text: 'hello' } }),
    ev(2, { sessionUpdate: 'tool_call', toolCallId: 't', title: big(500), rawInput: { command: big(400), n: 1 }, content: [{ type: 'content', content: { type: 'text', text: big(20000) } }] }),
    ev(3, sub({ sessionUpdate: 'subagent_update', sessionId: 's1', title: 'Sub' }, 's1')),
    ev(4, sub({ sessionUpdate: 'tool_call', toolCallId: 'u', title: 'x', rawInput: { a: big(1000) } }, 's1')),
    ev(5, sub({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: big(3000) } }, 's1')),
    ev(6, sub({ sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'more' } }, 's1')),
    ev(7, { sessionUpdate: 'tool_call_update', toolCallId: 't2', content: [{ type: 'diff', path: '/a.txt', oldText: big(400), newText: big(400) }, { type: 'diff', oldText: 'a', newText: 'b' }, { type: 'diff', newText: big(700) }], locations: [{ path: '/b' }] }),
    ev(8, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: big(2000) } }),
    ev(9, { sessionUpdate: 'agent_message_chunk', content: { type: 'text', text: 'end' } }),
  ];
  for (const budget of [1e9, 30000, 9000, 3000, 1200, 10]) {
    for (const [trimmed, noShed] of [[false, false], [true, false], [false, true]]) {
      fitCases.push({ budget, trimmed, noShed, out: fitSnapshot(structuredClone(base), budget, { trimmed, shed: !noShed }) });
    }
  }
  write('hub_fit_snapshot', [{ base, cases: fitCases }], 0);
}
console.log('fixtures written to', out);
