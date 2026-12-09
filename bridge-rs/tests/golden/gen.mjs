// Writes fixtures/*.json from the Node bridge's own functions, so the Rust port is checked against them.
// Run: node bridge-rs/tests/golden/gen.mjs   (from the repo root, with bridge/node_modules present)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = path.join(here, '../../../bridge/src');
const out = path.join(here, 'fixtures');
fs.mkdirSync(out, { recursive: true });
const write = (name, cases) => fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify(cases, null, 1) + '\n');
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
console.log('fixtures written to', out);
