// operate (Phone Use's fast path): the loop's decisions, with a scripted phone and a scripted Jev.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { operate, OPERATE_TOOL } from '../src/operate.mjs';
import { jevSettings, JevError } from '../src/jev.mjs';
import { PhoneUse } from '../src/phone.mjs';

const JEV = { key: 'k', model: 'jev-test', url: 'http://jev.invalid/v1/systemone' };
const screen = (title, labels, extra = {}) => ({ app: 'com.apple.Preferences', appName: 'Settings', title, alert: false, texts: [], leash: ['app.leash'], actMs: 5, readMs: 10,
  items: labels.map(l => typeof l === 'string' ? { label: l, y: 0 } : l), ...extra });

/** A phone that answers the given screens in turn, and records each step it was asked to take. */
function phone(screens) {
  const steps = [];
  return { steps, js: async (code) => { steps.push(JSON.parse(code.match(/const STEP = (\{.*?\});/)[1])); const s = screens.shift(); if (!s) throw new Error('no more screens'); return JSON.stringify(JSON.stringify(s)); } };
}

/** A Jev that answers yes to the actions named in yes (by label) and to arrived when arrived(title) says so. */
function jev({ yes = {}, arrived = () => 0.02, fail = null } = {}) {
  const asked = [];
  const fetchImpl = async (url, { body }) => {
    const b = JSON.parse(body); asked.push(b);
    if (fail) return { ok: false, status: fail, text: async () => 'nope' };
    const answers = {};
    for (const [id, q] of Object.entries(b.questions)) {
      if (id === 'arrived') { answers[id] = { type: 'noul', noul: arrived(b.state.screen.title) }; continue; }
      const hit = Object.entries(yes).find(([label]) => q.instructions.includes('"' + label + '"') || (label === 'scroll' && q.instructions.includes('scroll down')));
      answers[id] = { type: 'noul', noul: hit ? hit[1] : 0.05 };
    }
    return { ok: true, status: 200, text: async () => JSON.stringify({ answers, usage: { input_tokens: 100 } }) };
  };
  return { asked, fetchImpl };
}

test('operate taps through to the goal, one step script and one Jev request a step', async () => {
  const p = phone([screen('Settings', ['General', 'Accessibility']), screen('Accessibility', ['Touch', 'Zoom']), screen('Touch', ['Back Tap'])]);
  const j = jev({ yes: { Accessibility: 0.95, Touch: 0.9 }, arrived: t => t === 'Touch' ? 0.9 : 0.02 });
  const r = await operate({ goal: 'Open Touch: Settings › Accessibility › Touch' }, { js: p.js, jev: JEV, memory: {}, fetchImpl: j.fetchImpl });
  assert.equal(r.status, 'done');
  assert.deepEqual(r.steps.map(s => s.action), ['tap "Accessibility"', 'tap "Touch"']);
  assert.deepEqual(p.steps, [{ first: true }, { tap: 1, first: false }, { tap: 0, first: false }]);
  assert.equal(j.asked.length, 3); assert.equal(r.jevTokens, 300);
  assert.equal(j.asked[0].model, 'jev-test');
  assert.deepEqual(j.asked[1].state.steps_done, ['tap "Accessibility" on Settings']);
  assert.ok(r.steps[0].ms.jev >= 0 && r.steps[0].ms.read === 10);
});

test('operate hands back whatever is not a clear, safe tap', async () => {
  const run = async (screens, yes, extra = {}) => operate({ goal: 'g', ...extra }, { js: phone(screens).js, jev: JEV, memory: {}, fetchImpl: jev({ yes }).fetchImpl });
  let r = await run([screen('S', ['A', 'B'])], { A: 0.5 });
  assert.equal(r.status, 'need_help'); assert.match(r.why, /no action is a clear/); assert.equal(r.options[0].action, 'tap "A"');
  r = await run([screen('S', ['A', 'B'])], { A: 0.9, B: 0.8 });
  assert.match(r.why, /more than one action/);
  r = await run([screen('S', ['A', 'B'])], { A: 0.77, B: 0.63 });   // a close call, though only one passes 0.7
  assert.match(r.why, /more than one action/);
  r = await run([screen('S', [{ label: 'Delete Account', risky: true, y: 0 }])], { 'Delete Account': 0.95 });
  assert.match(r.why, /risky/); assert.equal(r.options[0].risky, true);
  r = await run([screen('S', [{ label: 'Airplane Mode', toggle: true, on: false, y: 0 }])], { 'Airplane Mode': 0.95 });
  assert.match(r.why, /turn on the switch "Airplane Mode".*never flipped/);
  r = await run([screen('S', [{ label: 'None', choice: true, y: 0 }, { label: 'Screenshot', choice: true, selected: true, y: 1 }])], { None: 0.95 });
  assert.match(r.why, /choose "None".*changes a setting/);
  r = await run([screen('S', [{ label: 'Search', field: true, y: 0 }])], { Search: 0.95 });
  assert.match(r.why, /typing into "Search"/);
  r = await run([screen('S', ['A']), screen('S', ['A'], { unchanged: true })], { A: 0.95 });
  assert.match(r.why, /changed nothing/);
  r = await run([screen('S', ['A']), screen('T', ['B'], { app: 'com.other' })], { A: 0.95 });
  assert.match(r.why, /another app/);
  r = await run([screen('S', ['A'], { app: 'app.leash' })], {});
  assert.match(r.why, /Leash is in front/);
  r = await run([screen('S', ['A'], { alert: true })], {});
  assert.match(r.why, /alert/);
  r = await run([{ locked: true }], {});
  assert.equal(r.status, 'stopped'); assert.match(r.why, /locked/);
  r = await run([screen('S', ['A']), screen('S2', ['A']), screen('S3', ['A'])], { A: 0.95 }, { maxSteps: 2 });
  assert.equal(r.status, 'stopped'); assert.match(r.why, /maxSteps \(2\)/); assert.equal(r.steps.length, 2);
  r = await run([screen('S', ['A']), screen('S', ['A', 'x']), screen('S', ['A'])], { A: 0.95 });
  assert.match(r.why, /circles/);
});

test('operate: a failed Jev call is an error, never a no; Stop ends the loop; the same goal goes on where it was', async () => {
  await assert.rejects(operate({ goal: 'g' }, { js: phone([screen('S', ['A'])]).js, jev: JEV, memory: {}, fetchImpl: jev({ fail: 401 }).fetchImpl }), e => e instanceof JevError && /401.*key/.test(e.message));
  const stop = new AbortController(); stop.abort();
  assert.equal((await operate({ goal: 'g' }, { js: phone([]).js, jev: JEV, memory: {}, signal: stop.signal })).status, 'stopped');
  const memory = {};
  await operate({ goal: 'g' }, { js: phone([screen('S', ['A']), screen('T', ['B'])]).js, jev: JEV, memory, fetchImpl: jev({ yes: { A: 0.95 } }).fetchImpl });
  const j = jev({});
  await operate({ goal: 'g' }, { js: phone([screen('T', ['B'])]).js, jev: JEV, memory, fetchImpl: j.fetchImpl });
  assert.deepEqual(j.asked[0].state.steps_done, ['tap "A" on S']);
  const k = jev({});
  await operate({ goal: 'other' }, { js: phone([screen('T', ['B'])]).js, jev: JEV, memory, fetchImpl: k.fetchImpl });
  assert.deepEqual(k.asked[0].state.steps_done, ['none yet']);
  assert.equal((await operate({ goal: ' ' }, { js: phone([]).js, jev: JEV, memory: {} })).status, 'refused');
});

test('operate types the search words first, then picks from what they found', async () => {
  const p = phone([screen('Settings', ['General', { label: 'Search', field: true, y: 0 }]), screen('Settings', ['Back Tap', 'Cancel']), screen('Back Tap', ['Double Tap'])]);
  const j = jev({ yes: { 'Back Tap': 0.95 }, arrived: t => t === 'Back Tap' ? 0.9 : 0.02 });
  const r = await operate({ goal: 'Open Back Tap', search: 'Back Tap' }, { js: p.js, jev: JEV, memory: {}, fetchImpl: j.fetchImpl });
  assert.equal(r.status, 'done');
  assert.deepEqual(p.steps[1], { search: { tap: 1, text: 'Back Tap' }, first: false });
  const none = await operate({ goal: 'g', search: 'x' }, { js: phone([screen('S', ['A'])]).js, jev: JEV, memory: {}, fetchImpl: j.fetchImpl });
  assert.match(none.why, /no search field/);
  assert.equal(j.asked.length, 2);   // no Jev request for the search itself
  assert.deepEqual(r.steps.map(s => s.action), ['search for "Back Tap"', 'tap "Back Tap"']);
});

test('operate is offered only with a TypeSafe key', () => {
  assert.equal(jevSettings({}, {}), null);
  assert.equal(jevSettings({ typesafe: { key: 'a', enabled: false } }, { TYPESAFE_API_KEY: 'b' }), null);
  assert.deepEqual(jevSettings({}, { TYPESAFE_API_KEY: ' b ' }).key, 'b');
  assert.equal(jevSettings({ typesafe: { key: 'a', model: 'm' } }, { TYPESAFE_API_KEY: 'b' }).model, 'm');
  assert.equal(OPERATE_TOOL.inputSchema.required[0], 'goal');
});

test('PhoneUse lists operate with Jev and runs it through the phone', async () => {
  const relay = { phoneRelay: true, phonePosts: new Map(), send: () => {} };
  const off = new PhoneUse({ clients: new Set() });
  const id = off.declare().serverId;
  const list = await off.handle({ serverId: id, method: 'tools/list', params: {} });
  assert.ok(!list.result.tools.some(t => t.name === 'operate'));
  const on = new PhoneUse({ clients: new Set(), jev: JEV, fetchImpl: jev({}).fetchImpl });
  const id2 = on.declare().serverId;
  assert.ok((await on.handle({ serverId: id2, method: 'tools/list', params: {} })).result.tools.some(t => t.name === 'operate'));
  // no phone connected: the tool result says so, it is not a failure of the server
  const r = await on.handle({ serverId: id2, method: 'tools/call', params: { name: 'operate', arguments: { goal: 'g' } } });
  assert.equal(r.result.isError, true); assert.match(r.result.content[0].text, /Leash|phone/i);
  void relay;
});
