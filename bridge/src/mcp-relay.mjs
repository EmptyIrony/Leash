#!/usr/bin/env node
// The stdio MCP server the bridge hands to an agent that cannot take MCP servers over ACP (agy): each message it
// reads goes to the bridge (POST LEASH_MCP_URL with LEASH_MCP_KEY, see extensions.mjs) and each answer comes back on
// stdout. It keeps no state and holds no secret but the key of its one conversation.
import readline from 'node:readline';

const url = process.env.LEASH_MCP_URL;
const key = process.env.LEASH_MCP_KEY;
if (!url || !key) { process.stderr.write('leash mcp relay: LEASH_MCP_URL and LEASH_MCP_KEY are required\n'); process.exit(2); }

const out = m => process.stdout.write(JSON.stringify(m) + '\n');
const fail = (id, message) => out({ jsonrpc: '2.0', id, error: { code: -32603, message } });
const inflight = new Set();

async function forward(line) {
  let m;
  try { m = JSON.parse(line); } catch { return out({ jsonrpc: '2.0', id: null, error: { code: -32700, message: 'Parse error' } }); }
  const request = m && typeof m.method === 'string' && m.id !== undefined && m.id !== null;
  let res;
  try { res = await fetch(url, { method: 'POST', headers: { 'content-type': 'application/json', authorization: 'Bearer ' + key }, body: line }); }
  catch (e) { if (request) fail(m.id, 'the Leash bridge could not be reached (' + (e.cause?.code ?? e.message) + ')'); return; }
  const body = await res.text().catch(() => '');
  if (!request) return;
  let answer = null; try { answer = JSON.parse(body); } catch {}
  if (answer && answer.id === m.id) out(answer);
  else if (res.status === 401) fail(m.id, 'the Leash bridge no longer knows this conversation\'s key (it restarted): reload the conversation');
  else fail(m.id, 'the Leash bridge answered HTTP ' + res.status + (body ? ': ' + body.slice(0, 200) : ''));
}

const rl = readline.createInterface({ input: process.stdin });
rl.on('line', line => {
  if (!line.trim()) return;
  const p = forward(line).catch(e => process.stderr.write('leash mcp relay: ' + e.message + '\n'));
  inflight.add(p); p.finally(() => inflight.delete(p));
});
// the agent closed our stdin: answer what is still on its way, then end
rl.on('close', async () => { await Promise.allSettled([...inflight]); process.exit(0); });
