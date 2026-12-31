// Packs the desktop app's icon PNGs into the .ico the Windows installer needs (Leash.exe, Start menu, Installed apps).
// Sizes below 256 px are stored as 32-bit bitmaps, which every Windows icon reader takes; 256 px stays a PNG.
// Usage: node tools/make-ico.mjs   (after changing android/desktop/src/main/resources/icons)
import fs from 'node:fs'; import path from 'node:path'; import zlib from 'node:zlib';

const root = path.resolve(path.dirname(new URL(import.meta.url).pathname), '..');
const src = path.join(root, 'android/desktop/src/main/resources/icons');
const out = path.join(root, 'android/desktop/installer/leash.ico');

/** The RGBA rows of an 8-bit, non-interlaced RGBA PNG. */
function decode(png, side) {
  const [w, h, depth, color, , , interlace] = [png.readUInt32BE(16), png.readUInt32BE(20), ...png.subarray(24, 29)];
  if (w !== side || h !== side || depth !== 8 || color !== 6 || interlace !== 0) throw new Error(`not a ${side}px RGBA PNG`);
  const idat = [];
  for (let at = 8; at < png.length;) {
    const size = png.readUInt32BE(at);
    if (png.toString('latin1', at + 4, at + 8) === 'IDAT') idat.push(png.subarray(at + 8, at + 8 + size));
    at += size + 12;
  }
  const raw = zlib.inflateSync(Buffer.concat(idat));
  const stride = side * 4;
  const px = Buffer.alloc(stride * side);
  for (let y = 0; y < side; y++) {
    const filter = raw[y * (stride + 1)];
    for (let x = 0; x < stride; x++) {
      const a = x >= 4 ? px[y * stride + x - 4] : 0;
      const b = y ? px[(y - 1) * stride + x] : 0;
      const c = x >= 4 && y ? px[(y - 1) * stride + x - 4] : 0;
      const p = a + b - c;
      const [pa, pb, pc] = [Math.abs(p - a), Math.abs(p - b), Math.abs(p - c)];
      const paeth = pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      px[y * stride + x] = raw[y * (stride + 1) + 1 + x] + [0, a, b, (a + b) >> 1, paeth][filter];
    }
  }
  return px;
}

/** An icon bitmap: header (height counts the mask too), BGRA rows bottom-up, then an empty mask (the alpha channel rules). */
function bitmap(px, side) {
  const head = Buffer.alloc(40);
  head.writeUInt32LE(40, 0); head.writeInt32LE(side, 4); head.writeInt32LE(side * 2, 8);
  head.writeUInt16LE(1, 12); head.writeUInt16LE(32, 14);
  const rows = Buffer.alloc(side * side * 4);
  for (let y = 0; y < side; y++) for (let x = 0; x < side; x++) {
    const from = ((side - 1 - y) * side + x) * 4, to = (y * side + x) * 4;
    rows[to] = px[from + 2]; rows[to + 1] = px[from + 1]; rows[to + 2] = px[from]; rows[to + 3] = px[from + 3];
  }
  const mask = Buffer.alloc(Math.ceil(side / 32) * 4 * side);
  head.writeUInt32LE(rows.length + mask.length, 20);
  return Buffer.concat([head, rows, mask]);
}

const images = [16, 32, 64, 128, 256].map(side => {
  const png = fs.readFileSync(path.join(src, `leash-${side}.png`));
  return { side, data: side === 256 ? png : bitmap(decode(png, side), side) };
});
const dir = Buffer.alloc(6 + 16 * images.length);
dir.writeUInt16LE(1, 2); dir.writeUInt16LE(images.length, 4);
let at = dir.length;
images.forEach(({ side, data }, i) => {
  const e = 6 + 16 * i;
  dir[e] = dir[e + 1] = side % 256;   // 0 stands for 256
  dir.writeUInt16LE(1, e + 4); dir.writeUInt16LE(32, e + 6);
  dir.writeUInt32LE(data.length, e + 8); dir.writeUInt32LE(at, e + 12);
  at += data.length;
});
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out, Buffer.concat([dir, ...images.map(i => i.data)]));
console.log(`${path.relative(root, out)}: ${at} bytes, ${images.map(i => i.side).join(' ')} px`);
