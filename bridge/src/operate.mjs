// operate: Phone Use's fast path. The agent names a goal; a loop taps through the front app toward it, with Jev
// (jev.mjs) judging each step and this code deciding: act on a clear yes, stop and hand back on anything else. One
// js call per step does the last action, waits for the screen to settle and reads it.

import { askJev, screenState, stepQuestions, YES, JevError } from './jev.mjs';

export const OPERATE_TOOL = {
  name: 'operate',
  title: 'Operate the phone toward a goal (fast)',
  description: 'Taps through the front app toward a plain-language goal, with a fast decision model (TypeSafe Jev) choosing each step: about a second a step instead of a turn of yours. ' +
    'It stops and hands back when the goal is reached (done), when it is unsure (need_help, with the screen and the options it weighed), at a control that deletes, sends, pays, confirms or allows (risky: yours to decide), ' +
    'on a switch, on an alert, when another app comes forward, or after maxSteps. It only taps and scrolls: launch the app, type text, flip switches and finish with js. Call it again after helping, with the same goal. ' +
    'It knows labels better than where things are: name the way when you know it, e.g. "Open Back Tap: Settings › Accessibility › Touch › Back Tap", in the language of the screen or with it in brackets. ' +
    'When the way is not known, give search words if the app has a search field (Settings does): they go in first and it picks from what they find. ' +
    'The goal and the labels on the screen go to TypeSafe.',
  inputSchema: { type: 'object', additionalProperties: false, required: ['goal'], properties: {
    goal: { type: 'string', description: 'What should be true when it is done, in plain words, e.g. "Turn off Back Tap in Settings"' },
    maxSteps: { type: 'number', description: 'At most this many taps (default 12, at most 30)' },
    search: { type: 'string', description: 'Words to type into the search field on the screen first, e.g. "Back Tap" in Settings: the quickest way to a setting whose place is not known' },
  } },
  annotations: { destructiveHint: true, openWorldHint: true },
};

const MAX_STEPS = 12, HARD_MAX = 30;
/** The runner-up has to be this far behind: a close call (0.77 against 0.63) is a guess, and a wrong turn costs more than asking. */
const MARGIN = 0.2;
const SAME_GOAL_MS = 10 * 60 * 1000;

/** Runs on the phone, inside Swipt's js session: the last action, a settled screen, and what can be done on it. */
const PHONE = String.raw`
const RISKY = /\b(delete|remove|erase|reset|sign ?out|log ?out|pay|purchase|buy|subscribe|send|transfer|confirm|allow|unpair|forget|uninstall)\b|删除|移除|抹掉|还原|退出|注销|支付|付款|购买|订阅|发送|转账|确认|允许|取消配对|卸载/i;
const flat = (root) => { const all = []; const walk = (e) => { all.push(e); for (const c of e.children) walk(c); }; walk(root); return all; };
const read = async () => {
  if (await device.locked.get()) return { locked: true };
  const s = await accessibility.snapshot({ scope: 'frontApp' });
  const all = flat(s.root);
  const bar = all.find(e => e.role === 'navigationBar' && !e.offScreen);
  // a row with a switch in it toggles when tapped: such rows are handed back, never tapped here
  const switches = all.filter(e => !e.offScreen && e.frame && (e.value === '0' || e.value === '1') && !e.traits.includes('staticText'));
  const hasSwitch = (e) => switches.some(w => { const cy = w.frame[1] + w.frame[3] / 2; return w === e || (cy > e.frame[1] && cy < e.frame[1] + e.frame[3]); });
  const items = [], els = [], seen = new Set();
  for (const e of all) {
    if (e.offScreen || e.inert || !e.frame || !e.point) continue;
    const field = e.traits.includes('textEntry') || e.traits.includes('searchField');
    if (!field && !e.traits.includes('button') && !e.traits.includes('link') && !(e.actions ?? []).includes('press')) continue;
    const label = (e.label || e.placeholder || e.identifier || '').replace(/\s+/g, ' ').trim();
    if (!label || label.length > 120) continue;
    const key = label + '|' + Math.round(e.point[0]) + ',' + Math.round(e.point[1]);
    if (seen.has(key)) continue;
    seen.add(key);
    els.push(e);
    const toggle = hasSwitch(e);
    items.push({ tab: e.traits.includes('tabBar') || undefined, partial: e.partial || undefined, label, field: field || undefined, toggle: toggle || undefined, value: e.secure || !e.value || toggle ? undefined : e.value.slice(0, 60), on: toggle ? switches.find(w => w === e || (w.frame[1] + w.frame[3] / 2 > e.frame[1] && w.frame[1] + w.frame[3] / 2 < e.frame[1] + e.frame[3]))?.value === '1' : undefined, selected: e.selected || undefined, disabled: e.disabled || undefined, risky: RISKY.test(label) || undefined, y: Math.round(e.point[1]) });
  }
  // a list with a checked row is a choice: picking another row changes a setting, so those rows are handed back
  if (items.some(i => i.selected && !i.tab)) for (const i of items) if (!i.tab && !i.field && !i.toggle) i.choice = true;
  // text that is not already part of a control's label
  const labels = items.map(i => i.label).join('\n');
  const texts = [...new Set(all.filter(e => !e.offScreen && e.traits.includes('staticText') && e.label && !e.secure).map(e => e.label.replace(/\s+/g, ' ').trim()).filter(t => t && t.length <= 160 && !labels.includes(t)))].slice(0, 40);
  return { app: s.app, title: (bar?.label || bar?.identifier || '').trim(), alert: all.some(e => /alert/i.test(e.role) && !e.offScreen), items, texts, els };
};
const sig = (v) => v.locked ? 'locked' : v.app + '|' + v.items.map(i => i.label + '@' + i.y).join('|');
// after an action: first the screen changes (or 2 s pass), then it holds still
const settled = async (before) => {
  let v = await read(), last = sig(v);
  if (before) for (let t = Date.now(); last === before && Date.now() - t < 2000; ) { await sleep(150); v = await read(); last = sig(v); }
  for (let i = 0; i < 10; i++) { await sleep(200); const w = await read(); const now = sig(w); if (now === last) return w; v = w; last = now; }
  return v;
};
const STEP = __STEP__;
const t0 = Date.now();
const S = globalThis.__leashOperate ??= {};
if (STEP.first) {
  const apps = await device.installedApplications();
  S.leash = apps.filter(a => /^(Leash|拴绳)$/i.test(a.name)).map(a => a.bundleId);
  S.names = Object.fromEntries(apps.map(a => [a.bundleId, a.name]));
}
if (STEP.tap !== undefined) {
  let el = S.els?.[STEP.tap];
  if (!el) throw new Error('the screen changed before the tap');
  if (el.partial) {
    // partly covered (by a bar at the screen's edge, say): a tap may land on what covers it, so bring it into view first
    const label = el.label;
    await accessibility.perform(el, 'scrollToVisible').catch(async () => { const { screen } = await device.info(); await input.swipe([screen.width / 2, screen.height * 0.6], [screen.width / 2, screen.height * 0.4], { durationMs: 200 }); });
    await sleep(300);
    el = (await accessibility.snapshot({ scope: 'frontApp' })).findAll({ label, partial: false, offScreen: false })[0] ?? el;
  }
  await accessibility.tap(el, { timeoutMs: 3000 });
} else if (STEP.search) {
  const el = S.els?.[STEP.search.tap];
  if (!el) throw new Error('the screen changed before the search');
  await accessibility.setText(el, STEP.search.text, { timeoutMs: 3000 });
} else if (STEP.scroll) {
  const { screen } = await device.info();
  // slow enough not to fling: about half a screen, so a row is not skipped over
  await input.swipe([screen.width / 2, screen.height * 0.65], [screen.width / 2, screen.height * 0.35], { durationMs: 700 });
}
const actMs = Date.now() - t0;
const v = await settled(STEP.first ? null : S.sig);
S.els = v.els;
const unchanged = !STEP.first && sig(v) === S.sig;
S.sig = sig(v);
delete v.els;
JSON.stringify({ ...v, unchanged, appName: S.names?.[v.app], leash: S.leash, actMs, readMs: Date.now() - t0 - actMs });
`;

/** The actions Jev weighs on a screen: each control, and scrolling. */
function actionsOf(screen) {
  const list = screen.items.map((c, i) => ({ tap: i, label: c.label, risky: !!c.risky, disabled: !!c.disabled, field: !!c.field, toggle: !!c.toggle, choice: !!c.choice,
    what: c.field ? 'tap the text field "' + c.label + '"' : c.choice ? 'choose "' + c.label + '"' + (c.selected ? ' (already chosen)' : '') : c.toggle ? 'turn ' + (c.on ? 'off' : 'on') + ' the switch "' + c.label + '"' : 'tap "' + c.label + '"' }));
  list.push({ scroll: true, label: '(scroll down)', what: 'scroll down to show more of the screen' });
  return list;
}

const parse = (text) => { let v = JSON.parse(text); if (typeof v === 'string') v = JSON.parse(v); return v; };

/**
 * The loop. js(code, timeoutMs) runs code on the phone and answers the js tool's text; jev: the settings (jev.mjs);
 * memory: what an earlier call with the same goal did (kept by the caller per conversation).
 */
export async function operate({ goal, maxSteps, search }, { js, jev, memory, signal = null, fetchImpl, log = () => {} }) {
  goal = String(goal ?? '').trim();
  if (!goal) return { status: 'refused', why: 'no goal' };
  search = typeof search === 'string' ? search.trim() : '';
  const limit = Math.min(HARD_MAX, Math.max(1, Math.floor(Number(maxSteps) || MAX_STEPS)));
  const same = memory.goal === goal && Date.now() - memory.at < SAME_GOAL_MS;
  const done = same ? [...memory.done] : [];
  const steps = [];
  let tokens = 0, step = {}, startApp = null, screen = null, searched = false;
  const seenAt = new Map();   // the same action on the same screen twice: going round in circles
  const finish = (status, why, extra = {}) => {
    Object.assign(memory, { goal, done, at: Date.now() });
    const view = screen && !screen.locked ? { app: screen.appName || screen.app, title: screen.title, controls: screen.items.map(c => c.label + (c.value ? ' (' + c.value + ')' : '') + (c.risky ? ' [risky]' : '')) } : undefined;
    return { status, why, steps, screen: view, jevTokens: tokens, ...extra };
  };
  const record = (what, p, title, ms = {}) => {
    done.push(what + ' on ' + (title || screen.appName || screen.app));
    steps.push({ action: what, ...(p != null ? { p: Math.round(p * 100) / 100 } : {}), ms });
  };
  for (let n = 0; ; n++) {
    if (signal?.aborted) return finish('stopped', 'stopped by the user');
    const t = Date.now();
    screen = parse(await js(PHONE.replace('__STEP__', () => JSON.stringify({ ...step, first: n === 0 })), 60000));
    const relayMs = Date.now() - t - (screen.actMs ?? 0) - (screen.readMs ?? 0);
    if (steps.length) Object.assign(steps.at(-1).ms, { act: screen.actMs, read: screen.readMs, relay: relayMs });
    if (screen.locked) return finish('stopped', 'the phone is locked');
    if ((screen.leash ?? []).includes(screen.app)) return finish('need_help', 'Leash is in front: open the app to operate first (operate never touches Leash)');
    startApp ??= screen.app;
    if (screen.app !== startApp) return finish('need_help', 'another app came forward: ' + (screen.appName || screen.app));
    if (screen.alert) return finish('need_help', 'an alert is shown');
    if (screen.unchanged && steps.length) return finish('need_help', '"' + steps.at(-1).action + '" changed nothing on the screen');
    if (n >= limit) return finish('stopped', 'reached maxSteps (' + limit + ')');

    // the search words go into the search field first, once; Jev then picks from what they found
    if (search && !searched) {
      const fields = screen.items.map((c, i) => [c, i]).filter(([c]) => c.field);
      const hit = fields.find(([c]) => /search|搜索|查找/i.test(c.label)) ?? fields[0];
      if (!hit) return finish('need_help', 'no search field on this screen for "' + search + '"');
      searched = true;
      record('search for "' + search + '"', null, screen.title);
      step = { search: { tap: hit[1], text: search } };
      continue;
    }

    const actions = actionsOf(screen);
    const tj = Date.now();
    let answers;
    try { const r = await askJev(jev, screenState(goal, screen, done), stepQuestions(actions), { signal, fetchImpl }); answers = r.answers; tokens += r.tokens; }
    catch (e) { if (signal?.aborted) return finish('stopped', 'stopped by the user'); throw e; }
    const jevMs = Date.now() - tj;
    const p = (k) => answers[k]?.noul ?? answers[k]?.probability ?? 0;
    const arrived = p('arrived');
    const ranked = actions.map((a, i) => ({ a, p: p('a' + i) })).sort((x, y) => y.p - x.p);
    const options = ranked.slice(0, 6).map(r => ({ action: r.a.what, p: Math.round(r.p * 100) / 100, ...(r.a.risky ? { risky: true } : {}) }));
    log('operate: ' + JSON.stringify({ title: screen.title, arrived, top: options.slice(0, 4), controls: screen.items.map(c => c.label).join(' | ') }));
    if (arrived >= YES) return finish('done', 'the goal looks achieved (p ' + arrived.toFixed(2) + ')', { jevMs });
    const best = ranked[0];
    if (best.p < YES) return finish('need_help', 'no action is a clear next step' + (search ? '' : ' (search words help when the way is not known)'), { options, arrived: Math.round(arrived * 100) / 100 });
    if (ranked[1] && ranked[1].p > best.p - MARGIN) return finish('need_help', 'more than one action looks right: "' + best.a.what + '" and "' + ranked[1].a.what + '"', { options });
    if (best.a.toggle) return finish('need_help', 'the next step is to ' + best.a.what + ', which is yours to do (switches are never flipped here)', { options });
    if (best.a.choice) return finish('need_help', 'the next step is to ' + best.a.what + ', which changes a setting: yours to do', { options });
    if (best.a.risky) return finish('need_help', 'the next step looks like "' + best.a.label + '", which is yours to decide (risky)', { options });
    if (best.a.disabled) return finish('need_help', '"' + best.a.label + '" is the next step but it is disabled', { options });
    if (best.a.field) return finish('need_help', 'the next step is typing into "' + best.a.label + '": call operate with search, or type with js', { options });
    const sig = best.a.what + '#' + screen.app + '|' + screen.title + '|' + screen.items.map(c => c.label).join('|');
    if (seenAt.has(sig)) return finish('need_help', 'going round in circles: "' + best.a.what + '" again', { options });
    seenAt.set(sig, 1);
    record(best.a.what, best.p, screen.title, { jev: jevMs });
    step = best.a.scroll ? { scroll: true } : { tap: best.a.tap };
  }
}
