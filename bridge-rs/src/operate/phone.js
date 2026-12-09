// The step script operate runs on the phone, inside Swipt's js session (operate/mod.rs puts the step in for __STEP__).
// Kept byte for byte as bridge/src/operate.mjs has it.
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
