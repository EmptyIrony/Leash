// Renders design/icon/*.svg into the AppIcon asset with headless Chromium: the three 1024px PNGs iOS and watchOS
// mask themselves, and the Mac's sizes, which carry their own shape (macOS draws an icon as it is).
// Usage: node tools/make-icon.mjs
import { execFileSync } from 'node:child_process';
import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const src = path.join(root, 'design/icon');
const out = path.join(root, 'ios/Leash/Assets.xcassets/AppIcon.appiconset');
const browser = process.env.CHROMIUM ?? 'chromium';
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'leash-icon-'));

/** Screenshots `body` (an SVG `side`px square) as a PNG of that size. */
function render(name, body, png, side = 1024, background = '#000') {
  const html = path.join(tmp, name + '.html');
  fs.writeFileSync(html, `<html><body style="margin:0;background:${background}">${body}</body></html>`);
  execFileSync(browser, ['--headless=new', '--no-sandbox', '--disable-gpu', '--hide-scrollbars',
    ...(background === 'transparent' ? ['--default-background-color=00000000'] : []),
    '--force-device-scale-factor=1', `--window-size=${side},${side}`, `--screenshot=${path.join(out, png)}`, 'file://' + html],
    { stdio: 'ignore' });
  const head = fs.readFileSync(path.join(out, png)).subarray(16, 24);
  const [w, h] = [head.readUInt32BE(0), head.readUInt32BE(4)];
  if (w !== side || h !== side) throw new Error(`${png}: ${w}x${h}, expected ${side}x${side}`);
}

for (const [svg, png] of [
  ['leash-icon.svg', 'icon-1024.png'],
  ['leash-icon-dark.svg', 'icon-1024-dark.png'],
  ['leash-icon-tinted.svg', 'icon-1024-tinted.png'],
]) {
  render(svg, fs.readFileSync(path.join(src, svg), 'utf8'), png);
  console.log(`${png} <- ${svg}`);
}

// macOS: the full-bleed icon inside Apple's icon grid for the Mac, an 824px continuous-corner square centred on the
// 1024px canvas with the template's drop shadow. The shape is a superellipse (|x|^5 + |y|^5 = 1), which follows the
// system's icon mask closely; a plain rounded rectangle would show its corners next to other apps in the Dock.
const half = 412;
const shape = Array.from({ length: 360 }, (_, i) => {
  const t = (i / 360) * 2 * Math.PI;
  const p = v => Math.sign(v) * Math.abs(v) ** (2 / 5);
  return `${i ? 'L' : 'M'}${(512 + half * p(Math.cos(t))).toFixed(2)} ${(512 + half * p(Math.sin(t))).toFixed(2)}`;
}).join('') + 'Z';
const inner = fs.readFileSync(path.join(src, 'leash-icon.svg'), 'utf8')
  .replace('<svg ', `<svg x="${512 - half}" y="${512 - half}" `)
  .replace('width="1024" height="1024"', `width="${half * 2}" height="${half * 2}"`);
const mac = side => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="${side}" height="${side}">
  <defs>
    <clipPath id="mac-shape"><path d="${shape}"/></clipPath>
    <filter id="mac-shadow" x="-10%" y="-10%" width="120%" height="125%">
      <feDropShadow dx="0" dy="10" stdDeviation="10" flood-color="#000" flood-opacity="0.3"/>
    </filter>
  </defs>
  <g filter="url(#mac-shadow)"><g clip-path="url(#mac-shape)">${inner}</g></g>
</svg>`;
for (const side of [16, 32, 64, 128, 256, 512, 1024]) {
  render('mac-' + side, mac(side), `mac-${side}.png`, side, 'transparent');
  console.log(`mac-${side}.png <- leash-icon.svg`);
}
fs.rmSync(tmp, { recursive: true });
