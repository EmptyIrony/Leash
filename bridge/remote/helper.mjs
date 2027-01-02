#!/usr/bin/env node
// Helper the Mac bridge runs on the Claude Code host over SSH (one shot, JSON on stdout):
//   helper.mjs browse [path]      list a directory (under $HOME)
//   helper.mjs read <path> [max] [mode] [cwd]
//                                 read a file (under $HOME; a relative path is taken from cwd): text (default), or
//                                 mode "base64" for the whole file's bytes (download / inline images), refused past max
//   helper.mjs upload <sessionId> <name> <bytes>
//                                 store a file sent from the phone (base64 on stdin, exactly <bytes> once decoded) in
//                                 ~/.leash/uploads/<sessionId>/ and return its path; prunes stale/over-cap uploads
//                                 automatically; the Mac bridge runs this file locally for agents on the Mac itself
//   helper.mjs prune-uploads      remove expired (>72h) or over-budget (>256 MiB) files under ~/.leash/uploads/
//   helper.mjs quota              Claude subscription limits via the local "/usage" command (0 tokens)
//   helper.mjs locks              Claude Code sessions another live process (terminal / desktop app) has open
//   helper.mjs exec <cwd> <cmd>   run a "!" shell command for the phone in a conversation's folder (login shell,
//                                 stdin closed, 120 s timeout, output capped); the Mac bridge runs this file locally
//                                 for agents on the Mac itself
//   helper.mjs btw                a side question (/btw) about a conversation; stdin {sessionId, cwd, question, model?,
//                                 env?}. Answered by a throwaway fork of the session with no tools; nothing is saved
//   helper.mjs usage-scan         read-only incremental scan of local Claude/Codex JSONL transcripts; stdin {agent,
//                                 cursors?, maxEntries?}; returns sanitized per-call token usage and updated cursors
//   helper.mjs checkpoint-create <cwd>
//                                 capture a git tree snapshot of the working directory (without touching .git/index)
//   helper.mjs checkpoint-diff <cwd> <tree> [savedHead]
//                                 list files modified between the current working directory and a saved checkpoint tree
//   helper.mjs checkpoint-restore <cwd> <tree>
//                                 restore only files that differ from a saved checkpoint tree (preserving .git/index & HEAD)
//   helper.mjs worktree-create <cwd> <project> <task> <branch>
//                                 a git worktree for a project's task in ~/.leash/worktrees/<project>/<task>, on a new
//                                 branch from the folder's HEAD; {supported: false, reason} where that cannot be
//   helper.mjs worktree-status <path> [base] [baseHead]
//                                 a working directory's branch, HEAD, uncommitted changes and commits the base lacks
//   helper.mjs worktree-merge <root> <path> <branch>
//                                 merge a clean worktree's HEAD into <root>'s checkout (--no-ff), then remove it and its
//                                 branch; a merge that cannot be is taken back whole
//   helper.mjs worktree-remove <root> <path> <branch> <base> <baseHead> [force]
//                                 remove a worktree and its branch; refused while work would be lost, unless forced
//   helper.mjs host-word <port>   in a container: the word the bridge offers for a moment at this port of the container's
//                                 host; {word: null} without one. The bridge tells by it that this is a container on its
//                                 own computer
//   helper.mjs update <harness>   run native CLI update (`agy update`, `claude update`, `codex update`) on this host
import fs from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { execFile, spawn } from 'node:child_process';
import { statSync } from 'node:fs';

// Platform helpers (Node builtins only: helper.mjs runs standalone on any host straight from a checkout).
const pathApi = (platform = process.platform) => (platform === 'win32' ? path.win32 : path.posix);
const defaultIsFile = p => { try { return statSync(p).isFile(); } catch { return false; } };
const pathExts = (env = process.env) => (env.PATHEXT || env.PathExt || '.COM;.EXE;.BAT;.CMD').split(';').map(s => s.trim().toUpperCase()).filter(s => s.startsWith('.'));

function extraBinDirs({ platform = process.platform, env = process.env, home: h = os.homedir() } = {}) {
  const api = pathApi(platform);
  if (platform === 'win32') {
    const local = env.LOCALAPPDATA || api.join(h, 'AppData', 'Local');
    const roaming = env.APPDATA || api.join(h, 'AppData', 'Roaming');
    return [
      api.join(local, 'agy', 'bin'), api.join(local, 'Programs', 'agy', 'bin'),
      api.join(local, 'Programs', 'Antigravity', 'bin'), api.join(local, 'Antigravity'),
      api.join(local, 'Microsoft', 'WinGet', 'Links'), api.join(roaming, 'npm'),
      api.join(h, '.local', 'bin'), api.join(h, '.antigravity', 'bin'), api.join(h, '.gemini', 'bin'),
    ];
  }
  return [api.join(h, '.local/bin'), api.join(h, 'bin'), '/opt/homebrew/bin', '/usr/local/bin', '/usr/bin', '/snap/bin',
    api.join(h, '.antigravity/bin'), api.join(h, '.gemini/bin')];
}

function findCommand(cmd, { platform = process.platform, env = process.env, home: h = os.homedir(), isFile = defaultIsFile } = {}) {
  if (!cmd) return null;
  const api = pathApi(platform);
  const win = platform === 'win32';
  const exts = win ? pathExts(env) : [''];
  const variants = base => !win ? [base] : exts.includes(api.extname(base).toUpperCase()) ? [base] : exts.map(e => base + e.toLowerCase());
  if (/[\\/]/.test(cmd) || api.isAbsolute(cmd)) return variants(cmd).find(isFile) ?? null;
  const pathVar = (win ? (env.PATH ?? env.Path) : env.PATH) || '';
  const dirs = [...pathVar.split(api.delimiter).map(d => d.replace(/^"(.*)"$/, '$1')), ...extraBinDirs({ platform, env, home: h })];
  for (const d of dirs) {
    if (!d) continue;
    for (const p of variants(api.join(d, cmd))) if (isFile(p)) return p;
  }
  return null;
}

function killTree(child, { platform = process.platform, signal = 'SIGTERM' } = {}) {
  if (!child?.pid) return;
  if (platform === 'win32') {
    try { spawn('taskkill', ['/pid', String(child.pid), '/T', '/F'], { stdio: 'ignore', windowsHide: true }).on?.('error', () => {}); return; } catch {}
  }
  try { child.kill(signal); } catch {}
}

function shellSpec(command, { platform = process.platform, env = process.env } = {}) {
  if (platform !== 'win32') return { command: env.SHELL || '/bin/bash', args: ['-lc', command], options: { detached: true } };
  const ps = findCommand('pwsh', { platform, env }) || findCommand('powershell', { platform, env }) || 'powershell.exe';
  const script = '[Console]::OutputEncoding=[Text.Encoding]::UTF8; $OutputEncoding=[Text.Encoding]::UTF8\n' + command +
    '\nif ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) { exit $LASTEXITCODE }';
  return { command: ps, args: ['-NoLogo', '-NoProfile', '-NonInteractive', '-Command', script], options: { windowsHide: true } };
}

const expandHome = (p, h, platform = process.platform) =>
  platform === 'win32' ? p.replace(/^~(?=$|[\\/])/, () => h) : p.replace(/^~(?=$|\/)/, () => h);

function pathFromFileUri(uri, platform = process.platform) {
  const s = String(uri ?? '');
  if (!/^file:\/\//i.test(s)) return s;
  let p = s.slice(7);
  try { p = decodeURIComponent(p); } catch {}
  return platform === 'win32' ? pathApi(platform).normalize(p.replace(/^\/(?=[A-Za-z]:)/, '')) : p;
}

function normInput(s, h, platform = process.platform) {
  s = pathFromFileUri(String(s), platform);
  if (platform === 'win32') s = s.replace(/^[\\/]+(?=[A-Za-z]:)/, '');
  return expandHome(s, h, platform);
}

function safePath(p, { cwd = '', home: h, platform = process.platform } = {}) {
  const api = pathApi(platform);
  const norm = s => normInput(s, h, platform);
  const abs = p ? api.resolve(cwd ? norm(cwd) : h, norm(p)) : h;
  const rel = api.relative(h, abs);
  if (rel === '..' || rel.startsWith('..' + api.sep) || api.isAbsolute(rel)) return null;
  return abs;
}

const RESERVED_UPLOAD = /^(con|prn|aux|nul|com[1-9]|lpt[1-9])$/i;
function safeUploadName(name, platform = process.platform) {
  const api = pathApi(platform);
  let n = api.basename(String(name ?? '')).normalize('NFC').replace(/[\x00-\x1f\x7f/\\:*?"<>|\[\]()\s]+/g, '_').replace(/^[._]+/, '');
  if (platform === 'win32') n = n.replace(/[._ ]+$/, '');
  if (!n) n = 'file';
  if (n.length > 120) { const ext = api.extname(n).slice(0, 16); n = n.slice(0, 120 - ext.length) + ext; }
  if (platform === 'win32' && RESERVED_UPLOAD.test(n.replace(/\..*$/, ''))) n = '_' + n;
  return n;
}

const home = os.homedir();
// The bridge sends argv as one base64url(JSON) token so ssh's re-joining into a remote shell string
// can never split or interpret it (paths with spaces, $(…), ; …).
let argv = process.argv.slice(2);
if (argv[0] === '--b64') argv = JSON.parse(Buffer.from(argv[1] ?? '', 'base64url').toString('utf8'));
const [cmd, arg, arg2] = argv;
const out = v => { process.stdout.write(JSON.stringify(v)); };
// problem: the kind the apps word (bridge-rs/src/protocol/errors.rs CallProblem); message is English for logs
const fail = (code, message, problem) => { out({ error: { code, message, ...(problem ? { problem } : {}) } }); process.exitCode = 1; };
/** A file system error as a CallProblem: not there, or the system's code. */
const fsProblem = e => e?.code === 'ENOENT' ? { kind: 'fileNotFound', ...(e.path ? { path: e.path } : {}) }
  : typeof e?.code === 'string' && e.syscall ? { kind: 'fileUnreadable', ...(e.path ? { path: e.path } : {}), io: e.code } : undefined;

function safe(p, cwd) {
  const abs = safePath(p, { cwd, home });
  if (!abs) throw Object.assign(new Error('path outside home directory'), { code: -32005, problem: { kind: 'outsideHome', path: String(p ?? '') } });
  return abs;
}

async function browse(p) {
  const abs = safe(p);
  const ents = await fs.readdir(abs, { withFileTypes: true });
  const dirs = [], files = [];
  for (const e of ents) { if (e.name.startsWith('.')) continue; if (e.isDirectory()) dirs.push(e.name); else if (e.isFile()) files.push(e.name); }
  dirs.sort((a, b) => a.localeCompare(b)); files.sort((a, b) => a.localeCompare(b));
  let isGit = false; try { await fs.access(path.join(abs, '.git')); isGit = true; } catch {}
  return { path: abs, parent: path.relative(abs, home) === '' ? null : path.dirname(abs), isGit, dirs, files: files.slice(0, 500) };
}

const MIME = {
  png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', gif: 'image/gif', webp: 'image/webp', heic: 'image/heic', svg: 'image/svg+xml',
  bmp: 'image/bmp', tif: 'image/tiff', tiff: 'image/tiff', ico: 'image/x-icon', pdf: 'application/pdf', zip: 'application/zip',
  json: 'application/json', md: 'text/markdown', txt: 'text/plain', csv: 'text/csv', html: 'text/html', htm: 'text/html',
  mp4: 'video/mp4', mov: 'video/quicktime', mp3: 'audio/mpeg', m4a: 'audio/mp4', wav: 'audio/wav',
  docx: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  xlsx: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  pptx: 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
};
function mimeFor(p) { return MIME[path.extname(String(p)).slice(1).toLowerCase()] ?? 'application/octet-stream'; }
const MAX_DOWNLOAD = 32 * 1024 * 1024;   // base64 grows it by 4/3; the phone accepts frames up to 64 MiB

async function read(p, maxBytes = 512 * 1024, mode = 'text', cwd = '') {
  const abs = safe(p, cwd);
  const st = await fs.stat(abs);
  if (!st.isFile()) throw Object.assign(new Error('not a file'), { code: -32006, problem: { kind: 'notAFile', path: abs } });
  if (mode === 'base64') {
    const cap = Math.min(Number(maxBytes) || MAX_DOWNLOAD, MAX_DOWNLOAD);
    if (st.size > cap) throw Object.assign(new Error(`file too large (${(st.size / 1048576).toFixed(1)} MB; limit ${Math.round(cap / 1048576)} MB)`), { code: -32007, problem: { kind: 'fileTooLarge', size: st.size, limit: cap } });
    const buf = await fs.readFile(abs);
    return { path: abs, size: buf.length, mimeType: mimeFor(abs), binary: buf.subarray(0, 8000).includes(0), data: buf.toString('base64') };
  }
  const n = Math.min(st.size, Math.max(1, Math.min(Number(maxBytes) || 524288, 4 * 1024 * 1024)));
  const fh = await fs.open(abs, 'r');
  try {
    const buf = Buffer.alloc(n); await fh.read(buf, 0, n, 0);
    const binary = buf.subarray(0, 8000).includes(0);
    return { path: abs, size: st.size, truncated: st.size > n, binary, text: binary ? null : buf.toString('utf8') };
  } finally { await fh.close(); }
}

const DEFAULT_READ_CHUNK = 1024 * 1024;
const MAX_READ_CHUNK = 4 * 1024 * 1024;

async function readChunk(p, offsetArg = 0, lengthArg = DEFAULT_READ_CHUNK, cwd = '') {
  const abs = safe(p, cwd);
  const st = await fs.stat(abs);
  if (!st.isFile()) throw Object.assign(new Error('not a file'), { code: -32006, problem: { kind: 'notAFile', path: abs } });
  const offset = Number(offsetArg);
  if (!Number.isInteger(offset) || offset < 0) throw Object.assign(new Error('offset must be a non-negative integer'), { code: -32602 });
  if (offset > st.size) throw Object.assign(new Error('offset out of range'), { code: -32602 });
  const reqLen = Number(lengthArg);
  const length = Number.isFinite(reqLen) && reqLen > 0 ? Math.min(Math.floor(reqLen), MAX_READ_CHUNK) : DEFAULT_READ_CHUNK;
  const toRead = Math.min(length, st.size - offset);
  const fh = await fs.open(abs, 'r');
  try {
    const buf = Buffer.alloc(toRead);
    let got = 0;
    while (got < toRead) {
      const { bytesRead } = await fh.read(buf, got, toRead - got, offset + got);
      if (bytesRead <= 0) break;
      got += bytesRead;
    }
    const slice = buf.subarray(0, got);
    const binary = offset === 0 ? slice.subarray(0, 8000).includes(0) : false;
    return {
      path: abs,
      size: st.size,
      offset,
      bytes: got,
      eof: offset + got >= st.size || got === 0,
      mimeType: mimeFor(abs),
      binary,
      data: slice.toString('base64'),
    };
  } finally { await fh.close(); }
}

function claudeBin() {
  if (process.env.CLAUDE_CODE_EXECUTABLE) return process.env.CLAUDE_CODE_EXECUTABLE;
  return findCommand('claude') ?? 'claude';
}

/** "/usage" is a local Claude Code command: no model call, no persisted session. */
function quota() {
  const claude = claudeBin();
  return new Promise((resolve, reject) => {
    const child = execFile(claude, ['-p', '/usage', '--output-format', 'stream-json', '--verbose', '--no-session-persistence',
      '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}'],   // don't spin up the user's MCP servers for a quota read
      { cwd: os.tmpdir(), env: process.env, timeout: 45000, maxBuffer: 8 * 1024 * 1024 }, (err, stdout) => {
        let report = null, text = '';
        for (const line of String(stdout || '').split('\n')) {
          if (!line.trim()) continue;
          try {
            const j = JSON.parse(line);
            if (j.usage_report) report = j.usage_report;
            const blocks = j?.message?.content;
            if (Array.isArray(blocks)) {
              const t = blocks.filter(b => b?.type === 'text' && typeof b.text === 'string').map(b => b.text).join('\n');
              if (t) text = t;
            } else if (typeof j?.local_command_source === 'string' && !text) {
              text = j.local_command_source.replace(/^<local-command-stdout>|<\/local-command-stdout>$/g, '');
            }
          } catch {}
        }
        if (!report && !text) return reject(err || new Error('no usage_report from claude /usage'));
        const out = normalize(report, text);
        if (!out.pools.length) return reject(err || new Error('empty quota from claude /usage'));
        resolve(out);
      });
    child.stdin?.end();
  });
}

const MONTHS = { jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, oct: 10, nov: 11, dec: 12 };

function zonedWallToUtcMs(y, mo, d, h, mi, tz) {
  const target = Date.UTC(y, mo - 1, d, h, mi, 0);
  if (!tz) return new Date(y, mo - 1, d, h, mi, 0).getTime();
  const fmt = new Intl.DateTimeFormat('en-US', {
    timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit',
    hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
  });
  const partsAsUtc = ms => {
    const p = Object.fromEntries(fmt.formatToParts(new Date(ms)).filter(x => x.type !== 'literal').map(x => [x.type, Number(x.value)]));
    return Date.UTC(p.year, p.month - 1, p.day, p.hour === 24 ? 0 : p.hour, p.minute, p.second);
  };
  let guess = target;
  for (let i = 0; i < 2; i++) guess += target - partsAsUtc(guess);
  return guess;
}

function parseResetTime(raw, nowMs) {
  if (!raw) return null;
  let s = raw.trim();
  let tz = null;
  const tzM = s.match(/\(([^)]+)\)\s*$/);
  if (tzM) { tz = tzM[1].trim(); s = s.slice(0, tzM.index).trim(); }
  const timeM = s.match(/(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s*$/i);
  if (!timeM) return null;
  let h = Number(timeM[1]);
  const mi = timeM[2] ? Number(timeM[2]) : 0;
  const ap = timeM[3]?.toLowerCase();
  if (ap === 'am') h = h === 12 ? 0 : h;
  else if (ap === 'pm') h = h === 12 ? 12 : h + 12;
  const datePart = s.slice(0, timeM.index).replace(/(?:,|\bat\b)\s*$/i, '').trim();
  const dateM = datePart.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\s+(\d{1,2})(?:,?\s*(\d{4}))?/i);
  try {
    const nowFmt = new Intl.DateTimeFormat('en-US', { ...(tz ? { timeZone: tz } : {}), year: 'numeric', month: '2-digit', day: '2-digit' });
    const np = Object.fromEntries(nowFmt.formatToParts(new Date(nowMs)).filter(x => x.type !== 'literal').map(x => [x.type, Number(x.value)]));
    let ms;
    if (dateM) {
      const mo = MONTHS[dateM[1].toLowerCase().slice(0, 3)];
      const d = Number(dateM[2]);
      let y = dateM[3] ? Number(dateM[3]) : np.year;
      ms = zonedWallToUtcMs(y, mo, d, h, mi, tz);
      if (!dateM[3] && ms < nowMs - 86400e3) ms = zonedWallToUtcMs(y + 1, mo, d, h, mi, tz);
    } else {
      ms = zonedWallToUtcMs(np.year, np.month, np.day, h, mi, tz);
      if (ms <= nowMs - 60e3) {
        const next = new Date(Date.UTC(np.year, np.month - 1, np.day + 1));
        ms = zonedWallToUtcMs(next.getUTCFullYear(), next.getUTCMonth() + 1, next.getUTCDate(), h, mi, tz);
      }
    }
    return Number.isFinite(ms) ? new Date(ms).toISOString().replace(/\.\d+Z$/, 'Z') : null;
  } catch { return null; }
}

/** Fallback when Claude Code leaves usage_report.rate_limits.limits null (e.g. 2.1.354+) while printing the /usage text. */
function parseUsageTextLimits(text, nowMs) {
  const limits = [];
  for (const rawLine of String(text || '').split('\n')) {
    const line = rawLine.trim();
    const m = line.match(/^Current\s+(session|week|day|month)(?:\s*\(([^)]+)\))?\s*:\s*([0-9]+(?:\.[0-9]+)?)%\s*used\b(.*)$/i);
    if (!m) continue;
    const period = m[1].toLowerCase();
    const scopeRaw = m[2]?.trim() || '';
    const pct = Number(m[3]);
    if (!Number.isFinite(pct)) continue;
    const resetM = (m[4] || '').match(/·\s*resets\s+([^·]+?)\s*$/i);
    const modelName = scopeRaw && !/^all\s+models$/i.test(scopeRaw) ? scopeRaw : null;
    const group = period === 'session' ? 'session' : period === 'week' ? 'weekly' : period === 'day' ? 'daily' : 'monthly';
    const kind = period === 'session' ? 'session' : period === 'week' ? (modelName ? 'weekly_scoped' : 'weekly_all') : period;
    limits.push({
      kind,
      group,
      percent: pct,
      resets_at: parseResetTime(resetM?.[1], nowMs),
      is_active: true,
      ...(modelName ? { scope: { model: { display_name: modelName } } } : {}),
    });
  }
  return limits;
}

function normalize(report, text = '') {
  const nowMs = Date.now();
  const structured = Array.isArray(report?.rate_limits?.limits) ? report.rate_limits.limits : [];
  const limits = structured.length ? structured : parseUsageTextLimits(text, nowMs);
  const main = { id: 'claude', label: 'Claude', buckets: [] };
  const scoped = [];
  for (const l of limits) {
    const frac = typeof l.percent === 'number' ? Math.max(0, Math.min(1, 1 - l.percent / 100)) : null;
    const b = { id: l.kind + (l.scope?.model?.display_name ? ':' + l.scope.model.display_name : ''), window: l.group === 'session' ? '5h' : (l.group || 'other'), remainingFraction: frac, resetTime: l.resets_at ? new Date(l.resets_at).toISOString().replace(/\.\d+Z$/, 'Z') : null, active: !!l.is_active };
    if (l.scope?.model?.display_name) scoped.push({ id: 'claude-' + l.scope.model.display_name.toLowerCase().replace(/\W+/g, '-'), label: 'Claude · ' + l.scope.model.display_name, model: l.scope.model.display_name, buckets: [b] });
    else main.buckets.push(b);
  }
  const order = { '5h': 0, weekly: 2, other: 4 };
  main.buckets.sort((a, b) => (order[a.window] ?? 3) - (order[b.window] ?? 3));
  return { planTier: null, pools: [main, ...scoped].filter(p => p.buckets.length), fetchedAt: nowMs };
}

/** starttime (field 22 of /proc/<pid>/stat); comm (field 2) may contain spaces and ')' so split after the last ')'. */
async function procStart(pid) {
  try {
    const s = await fs.readFile('/proc/' + Number(pid) + '/stat', 'utf8');
    return s.slice(s.lastIndexOf(')') + 2).split(' ')[19] ?? null;   // rest starts at field 3
  } catch { return null; }
}

/**
 * Claude Code writes ~/.claude/sessions/<pid>.json for every running claude process (undocumented, may change).
 * Files outlive their process, so a holder only counts when the pid is alive in our pid namespace with the same
 * start time. sdk-* entrypoints are our own claude-agent-acp children (and `claude -p`), not "another device".
 *   held:    [{sessionId, pid, entrypoint, kind, name, status, cwd, basis}]   live foreign holders that are busy
 *            (status other than "idle": busy, shell, …); a conversation merely open in a terminal is not held
 *   touched: {sessionId: ms}   last start/update of any foreign process on that session (alive or not, any namespace)
 */
async function locks() {
  const dir = path.join(process.env.CLAUDE_CONFIG_DIR || path.join(home, '.claude'), 'sessions');
  const now = Date.now();
  let ownNs = null; try { ownNs = await fs.readlink('/proc/self/ns/pid'); } catch {}
  let names = [];
  try { names = await fs.readdir(dir); } catch { return { now, held: [], touched: {}, supported: false }; }
  const held = [], touched = {};
  for (const n of names) {
    if (!/^\d+\.json$/.test(n)) continue;
    let j; try { j = JSON.parse(await fs.readFile(path.join(dir, n), 'utf8')); } catch { continue; }
    if (!j?.sessionId || String(j.entrypoint ?? '').startsWith('sdk')) continue;
    const at = Math.max(Number(j.updatedAt) || 0, Number(j.startedAt) || 0);
    if (at > (touched[j.sessionId] ?? 0)) touched[j.sessionId] = at;
    if (!ownNs || (j.pidDomain && !String(j.pidDomain).endsWith(':' + ownNs))) continue;  // other pid namespace: cannot verify
    const st = await procStart(j.pid);
    if (st == null || (j.procStart != null && String(j.procStart) !== st)) continue;      // dead, or pid reused
    if (!j.status || j.status === 'idle') continue;                                          // open but idle: not locked
    held.push({ sessionId: j.sessionId, pid: j.pid, entrypoint: j.entrypoint ?? null, kind: j.kind ?? null, name: j.name ?? null, status: j.status, cwd: j.cwd ?? null, basis: 'busy' });
  }
  return { now, held, touched, supported: !!ownNs };
}

const SHELL_TIMEOUT_MS = 120000;
const SHELL_MAX_CHARS = 30000;   // per stream, like Claude Code's own bash output cap

/** Plain text for the phone: no ANSI colours, carriage-return progress lines collapsed to their last state. */
function clean(s) {
  return s.replace(/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)/g, '').replace(/\x1b\[[0-9;?]*[ -\/]*[@-~]/g, '').replace(/\x1b[@-_]/g, '')
    .replace(/\r\n/g, '\n').split('\n').map(l => { l = l.replace(/\r+$/, ''); return l.slice(l.lastIndexOf('\r') + 1); }).join('\n');
}

async function exec(cwd, command) {
  // not limited to $HOME like browse/read: the command itself can go anywhere, the folder is only where it starts
  let dir = path.resolve(cwd ? normInput(cwd, home) : home);
  try { if (!(await fs.stat(dir)).isDirectory()) dir = home; } catch { dir = home; }
  const shell = shellSpec(command);   // login shell on Unix; PowerShell on Windows
  return new Promise(resolve => {
    const env = { ...process.env, TERM: 'dumb', NO_COLOR: '1', GIT_TERMINAL_PROMPT: '0', PAGER: 'cat', GIT_PAGER: 'cat' };
    const child = spawn(shell.command, shell.args, { cwd: dir, env, stdio: ['ignore', 'pipe', 'pipe'], ...shell.options });
    const bufs = { stdout: '', stderr: '' };
    let truncated = false, timedOut = false, done = false;
    const take = k => d => { if (bufs[k].length < SHELL_MAX_CHARS) { bufs[k] += d; if (bufs[k].length > SHELL_MAX_CHARS) { bufs[k] = bufs[k].slice(0, SHELL_MAX_CHARS); truncated = true; } } else truncated = true; };
    child.stdout.setEncoding('utf8'); child.stderr.setEncoding('utf8');
    child.stdout.on('data', take('stdout')); child.stderr.on('data', take('stderr'));
    const killGroup = () => { if (process.platform === 'win32') killTree(child); else { try { process.kill(-child.pid, 'SIGKILL'); } catch {} } };
    const timer = setTimeout(() => { timedOut = true; killGroup(); }, SHELL_TIMEOUT_MS);
    const finish = (exitCode, signal) => {
      if (done) return; done = true; clearTimeout(timer);
      // let go of pipes a backgrounded grandchild may still hold, or this helper (and the bridge's call) can't end
      child.stdout.destroy(); child.stderr.destroy(); child.unref();
      resolve({ stdout: clean(bufs.stdout), stderr: clean(bufs.stderr), exitCode, signal: signal ?? null, timedOut, truncated, cwd: dir });
    };
    child.on('error', e => { bufs.stderr += e.message; finish(127, null); });
    // a backgrounded grandchild ("cmd &") can hold the pipes open: don't wait for it past the shell's own exit
    child.on('exit', (code, signal) => setTimeout(() => finish(code, signal), 300));
    child.on('close', (code, signal) => finish(code, signal));
  });
}

/** Stored names stay readable (Unicode kept) but safe inside a markdown link and a path: no separators, spaces or brackets. */
const uploadName = name => safeUploadName(name);
const DEFAULT_UPLOAD_TTL_MS = 72 * 60 * 60 * 1000;      // 3 days
const DEFAULT_UPLOAD_MAX_BYTES = 256 * 1024 * 1024;     // 256 MiB total cap across all uploaded copies

function envPositiveNumber(name, fallback) {
  const n = Number(process.env[name]);
  return Number.isFinite(n) && n >= 0 ? n : fallback;
}

function uploadsRoot() {
  return process.env.LEASH_UPLOADS_DIR || path.join(home, '.leash', 'uploads');
}

/**
 * Removes uploaded copies older than `maxAgeMs` and evicts oldest files when total size exceeds `maxTotalBytes`,
 * then removes empty session subdirectories. Never deletes `keepPath` (the file just written).
 */
async function pruneUploads(root = uploadsRoot(), {
  now = Date.now(),
  maxAgeMs = envPositiveNumber('LEASH_UPLOAD_TTL_MS', DEFAULT_UPLOAD_TTL_MS),
  maxTotalBytes = envPositiveNumber('LEASH_UPLOAD_MAX_BYTES', DEFAULT_UPLOAD_MAX_BYTES),
  keepPath = null,
} = {}) {
  const keepAbs = keepPath ? path.resolve(keepPath) : null;
  const keepDir = keepAbs ? path.dirname(keepAbs) : null;
  let topEntries;
  try { topEntries = await fs.readdir(root, { withFileTypes: true }); }
  catch (e) { if (e.code === 'ENOENT') return { removedFiles: 0, removedBytes: 0, remainingFiles: 0, remainingBytes: 0 }; throw e; }

  const files = [];
  const subdirs = [];
  for (const ent of topEntries) {
    const full = path.resolve(root, ent.name);
    if (ent.isDirectory()) {
      subdirs.push(full);
      let children;
      try { children = await fs.readdir(full, { withFileTypes: true }); } catch { continue; }
      for (const ch of children) {
        if (!ch.isFile()) continue;
        const fp = path.resolve(full, ch.name);
        try {
          const st = await fs.stat(fp);
          files.push({ path: fp, size: st.size, mtimeMs: st.mtimeMs });
        } catch {}
      }
    } else if (ent.isFile()) {
      try {
        const st = await fs.stat(full);
        files.push({ path: full, size: st.size, mtimeMs: st.mtimeMs });
      } catch {}
    }
  }

  let removedFiles = 0, removedBytes = 0;
  const kept = [];
  for (const f of files) {
    if (f.path !== keepAbs && now - f.mtimeMs > maxAgeMs) {
      try { await fs.unlink(f.path); removedFiles++; removedBytes += f.size; continue; } catch {}
    }
    kept.push(f);
  }

  let totalBytes = kept.reduce((sum, f) => sum + f.size, 0);
  if (totalBytes > maxTotalBytes) {
    kept.sort((a, b) => a.mtimeMs - b.mtimeMs);
    const survivors = [];
    for (const f of kept) {
      if (totalBytes > maxTotalBytes && f.path !== keepAbs) {
        try { await fs.unlink(f.path); removedFiles++; removedBytes += f.size; totalBytes -= f.size; continue; } catch {}
      }
      survivors.push(f);
    }
    kept.length = 0;
    kept.push(...survivors);
  }

  for (const d of subdirs) {
    if (d === keepDir) continue;
    try {
      const rem = await fs.readdir(d);
      if (rem.length === 0) await fs.rmdir(d);
    } catch {}
  }

  return { removedFiles, removedBytes, remainingFiles: kept.length, remainingBytes: totalBytes };
}

async function upload(sessionId, name, bytes) {
  const want = Number(bytes);
  let b64 = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) b64 += chunk;
  const buf = Buffer.from(b64.replace(/\s+/g, ''), 'base64');
  if (!Number.isFinite(want) || buf.length !== want) throw Object.assign(new Error(`upload arrived incomplete (${buf.length} of ${want} bytes); the host transport may not forward stdin`), { code: -32008, problem: { kind: 'uploadFailed' } });
  const sid = String(sessionId ?? '').replace(/[^A-Za-z0-9._-]+/g, '_').replace(/^\.+/, '') || 'misc';
  const root = uploadsRoot();
  const dir = path.join(root, sid);
  await fs.mkdir(dir, { recursive: true });
  const base = uploadName(name);
  const ext = path.extname(base), stem = base.slice(0, base.length - ext.length);
  for (let i = 1; i < 1000; i++) {
    const p = path.join(dir, i === 1 ? base : `${stem}-${i}${ext}`);
    try {
      await fs.writeFile(p, buf, { flag: 'wx' });
      await pruneUploads(root, { keepPath: p }).catch(() => {});
      return { path: p, name: path.basename(p), size: buf.length, mimeType: mimeFor(p) };
    }
    catch (e) { if (e.code !== 'EEXIST') throw e; }
  }
  throw Object.assign(new Error('too many files with this name'), { code: -32008, problem: { kind: 'uploadFailed' } });
}

const BTW_TIMEOUT_MS = 150000;   // under the bridge's own limit: its kill only reaches the local ssh
const BTW_PREAMBLE = '<system-reminder>This is a side question (/btw) from the user, asked while the main task may still be ' +
  'running elsewhere (a tool call without a result may still be in progress). Answer it directly in one response from ' +
  'what you already know of this conversation. You have no ' +
  'tools in this reply, so do not try to use any, and do not continue or restart the main task.</system-reminder>\n\n';

/**
 * /btw: `claude -p --resume <id> --fork-session --no-session-persistence` reads the conversation as it is on disk
 * (also mid-turn) and answers once; no tools, no MCP servers, nothing written back, so the conversation and its
 * lock state are untouched.
 */
async function btw() {
  let raw = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) raw += chunk;
  let req; try { req = JSON.parse(raw); } catch { throw Object.assign(new Error('btw: bad request'), { code: -32602 }); }
  const sid = String(req.sessionId ?? '');
  if (!/^[A-Za-z0-9][A-Za-z0-9-]*$/.test(sid)) throw Object.assign(new Error('btw: bad session id'), { code: -32602 });
  const question = String(req.question ?? '').trim();
  if (!question) throw Object.assign(new Error('btw: empty question'), { code: -32602 });
  let dir = path.resolve(req.cwd ? normInput(req.cwd, home) : home);
  try { if (!(await fs.stat(dir)).isDirectory()) dir = home; } catch { dir = home; }
  const args = ['-p', BTW_PREAMBLE + question, '--resume', sid, '--fork-session', '--no-session-persistence',
    '--output-format', 'json', '--tools', '', '--strict-mcp-config', '--mcp-config', '{"mcpServers":{}}', '--max-turns', '1'];
  const model = typeof req.model === 'string' ? req.model : '';
  if (model && model !== 'default' && !model.startsWith('-')) args.push('--model', model);
  // the session's own settings env (Code Mode): Claude Code reads it from --settings, not from the process env
  const sEnv = Object.fromEntries(Object.entries(req.env ?? {}).filter(([k, v]) => /^[A-Z0-9_]+$/.test(k) && typeof v === 'string'));
  if (Object.keys(sEnv).length) args.push('--settings', JSON.stringify({ env: sEnv }));
  const started = Date.now();
  return new Promise((resolve, reject) => {
    execFile(claudeBin(), args, { cwd: dir, env: process.env, timeout: BTW_TIMEOUT_MS, maxBuffer: 16 * 1024 * 1024 }, (err, stdout, stderr) => {
      let j = null;
      try { j = JSON.parse(String(stdout || '').trim().split('\n').pop()); } catch {}
      if (!j) {
        const why = err?.killed ? 'timed out' : (String(stderr || '').trim().split('\n').pop() || err?.message || 'no answer');
        return reject(Object.assign(new Error('btw: ' + why), { code: -32603 }));
      }
      if (j.is_error && !j.result) return reject(Object.assign(new Error('btw: ' + (j.subtype || 'failed')), { code: -32603 }));
      resolve({
        text: String(j.result ?? ''),
        durationMs: Date.now() - started,
        model: Object.keys(j.modelUsage ?? {})[0] ?? null,
        usage: j.usage ?? null,
        modelUsage: j.modelUsage ?? null,
        costUsd: typeof j.total_cost_usd === 'number' && Number.isFinite(j.total_cost_usd) ? j.total_cost_usd : null,
      });
    });
  });
}

function fnv1aHex(s) {
  let h = 0xcbf29ce484222325n;
  const buf = Buffer.from(String(s), 'utf8');
  for (const b of buf) {
    h ^= BigInt(b);
    h = (h * 0x100000001b3n) & 0xffffffffffffffffn;
  }
  return h.toString(16).padStart(16, '0');
}

function numU64(obj, keys) {
  if (!obj || typeof obj !== 'object') return 0;
  for (const k of keys) {
    const v = obj[k];
    if (typeof v === 'number' && Number.isFinite(v) && v >= 0) return Math.floor(v);
  }
  return 0;
}

function codexStemSid(filePath) {
  const stem = path.basename(filePath, '.jsonl');
  if (stem.length >= 36) {
    const tail = stem.slice(-36);
    if (tail[8] === '-' && tail[13] === '-' && tail[18] === '-' && tail[23] === '-') return tail;
  }
  return stem || fnv1aHex(filePath);
}

async function collectJsonlFiles(dir, outList) {
  let entries;
  try { entries = await fs.readdir(dir, { withFileTypes: true }); } catch { return; }
  for (const e of entries) {
    const full = path.join(dir, e.name);
    if (e.isDirectory()) await collectJsonlFiles(full, outList);
    else if (e.isFile() && e.name.endsWith('.jsonl')) outList.push(full);
  }
}

function usageScanDirs(agent) {
  const dirs = [];
  const seen = new Set();
  const add = p => { if (p && !seen.has(p)) { seen.add(p); dirs.push(p); } };
  if (agent === 'codex') {
    const codexHome = (process.env.CODEX_HOME || '').trim();
    if (codexHome) add(path.join(codexHome, 'sessions'));
    else add(path.join(home, '.codex', 'sessions'));
  } else {
    const raw = (process.env.CLAUDE_CONFIG_DIR || '').trim();
    if (raw) {
      for (const part of raw.split(',').map(s => s.trim()).filter(Boolean)) add(path.join(part, 'projects'));
    }
    if (!dirs.length) {
      add(path.join(home, '.claude', 'projects'));
      add(path.join(home, '.config', 'claude', 'projects'));
    }
  }
  return dirs;
}

async function usageScan() {
  let raw = '';
  process.stdin.setEncoding('utf8');
  for await (const chunk of process.stdin) raw += chunk;
  let req = {};
  if (raw.trim()) {
    try { req = JSON.parse(raw); } catch { throw Object.assign(new Error('usage-scan: bad request'), { code: -32602 }); }
  }
  const agent = req.agent === 'codex' ? 'codex' : 'claude';
  const prevCursors = (req.cursors && typeof req.cursors === 'object') ? req.cursors : {};
  const maxEntries = Math.max(100, Math.min(20000, Number(req.maxEntries) || 4000));

  const files = [];
  for (const d of usageScanDirs(agent)) await collectJsonlFiles(d, files);
  files.sort();

  const claudeByKey = new Map();
  const entries = [];
  const updatedCursors = {};
  let filesScanned = 0;
  let hasMore = false;
  let emitted = 0;

  for (const filePath of files) {
    if (emitted >= maxEntries) { hasMore = true; break; }
    let st;
    try { st = await fs.stat(filePath); } catch { continue; }
    if (!st.isFile() || st.size === 0) continue;
    const fileSize = st.size;
    const mtimeMs = Math.floor(st.mtimeMs);
    const prev = prevCursors[filePath];
    if (prev && prev.mtimeMs === mtimeMs && prev.size === fileSize) continue;

    const reset = !prev || fileSize < (Number(prev.offset) || 0);
    const cur = reset ? {
      mtimeMs, size: fileSize, offset: 0, sessionId: null, model: null, cwd: null,
      lastTotalTokens: 0, lastTotalInput: 0, lastTotalOutput: 0, lastTotalCached: 0, lastTotalCacheWrite: 0,
    } : {
      mtimeMs, size: fileSize, offset: Number(prev.offset) || 0,
      sessionId: prev.sessionId ?? null, model: prev.model ?? null, cwd: prev.cwd ?? null,
      lastTotalTokens: Number(prev.lastTotalTokens) || 0,
      lastTotalInput: Number(prev.lastTotalInput) || 0,
      lastTotalOutput: Number(prev.lastTotalOutput) || 0,
      lastTotalCached: Number(prev.lastTotalCached) || 0,
      lastTotalCacheWrite: Number(prev.lastTotalCacheWrite) || 0,
    };

    const fh = await fs.open(filePath, 'r').catch(() => null);
    if (!fh) continue;
    filesScanned++;
    const fileHash = fnv1aHex(filePath);
    const fallbackSid = agent === 'codex' ? codexStemSid(filePath) : (path.basename(filePath, '.jsonl') || fileHash);
    let offset = cur.offset;
    const CHUNK = 256 * 1024;
    const readBuf = Buffer.allocUnsafe(CHUNK);
    let carry = Buffer.alloc(0);
    let hitCap = false;

    try {
      while (offset < fileSize && !hitCap) {
        const toRead = Math.min(CHUNK, fileSize - offset);
        const { bytesRead } = await fh.read(readBuf, 0, toRead, offset);
        if (bytesRead <= 0) break;
        const slice = readBuf.subarray(0, bytesRead);
        const buf = carry.length ? Buffer.concat([carry, slice]) : slice;
        let pos = 0;
        while (pos < buf.length) {
          const nl = buf.indexOf(0x0a, pos);
          if (nl === -1) break;
          const lineStart = offset - carry.length + pos;
          const lineLen = nl - pos + 1;
          const line = buf.subarray(pos, nl).toString('utf8');
          pos = nl + 1;

          if (agent === 'claude') {
            if (!line.includes('"usage"')) continue;
            let d; try { d = JSON.parse(line); } catch { continue; }
            const msg = d?.message;
            const usage = msg?.usage;
            if (!msg || typeof msg !== 'object' || !usage || typeof usage !== 'object') continue;
            const model = typeof msg.model === 'string' ? msg.model.trim() : '';
            if (!model || model === '<synthetic>') continue;
            const ts = Date.parse(String(d.timestamp ?? ''));
            if (!Number.isFinite(ts) || ts < 0) continue;

            const topThought = numU64(usage, ['thoughtTokens', 'thinkingTokens']) || numU64(usage.output_tokens_details, ['thinking_tokens', 'reasoning_tokens']);
            const sid = String(d.sessionId || d.session_id || fallbackSid).trim() || fallbackSid;
            const cwd = typeof d.cwd === 'string' && d.cwd.trim() ? d.cwd.trim() : null;
            const costUsd = typeof d.costUSD === 'number' && Number.isFinite(d.costUSD) && d.costUSD >= 0 ? d.costUSD : null;
            const msgId = typeof msg.id === 'string' ? msg.id.trim() : '';
            const reqId = typeof d.requestId === 'string' ? d.requestId.trim() : '';
            const uuid = typeof d.uuid === 'string' ? d.uuid.trim() : '';
            const baseExtKey = (msgId && reqId) ? `claude:${msgId}:${reqId}`
              : msgId ? `claude:msg:${msgId}`
              : uuid ? `claude:uuid:${uuid}`
              : `claude:off:${fileHash}:${lineStart}`;

            cur.sessionId = sid;
            cur.model = model;
            if (cwd) cur.cwd = cwd;

            const pushClaudeUsage = (extKey, itemModel, uObj, thoughtVal, itemCost) => {
              const inp = numU64(uObj, ['input_tokens', 'inputTokens']);
              const cr = numU64(uObj, ['cache_read_input_tokens', 'cachedReadTokens', 'cachedInputTokens']);
              let cw = numU64(uObj, ['cache_creation_input_tokens', 'cachedWriteTokens', 'cacheWriteInputTokens']);
              const cc = uObj.cache_creation;
              const cw5 = numU64(cc, ['ephemeral_5m_input_tokens']) || numU64(uObj, ['ephemeral_5m_input_tokens', 'cachedWrite5mTokens']);
              const cw1h = numU64(cc, ['ephemeral_1h_input_tokens']) || numU64(uObj, ['ephemeral_1h_input_tokens', 'cachedWrite1hTokens']);
              if (cw === 0 && (cw5 + cw1h) > 0) cw = cw5 + cw1h;
              const outTok = numU64(uObj, ['output_tokens', 'outputTokens']);
              const total = inp + cr + cw + outTok;
              if (total === 0) return;

              const prevEntry = claudeByKey.get(extKey);
              if (!prevEntry || outTok > prevEntry.tokens.outputTokens || (outTok === prevEntry.tokens.outputTokens && total > prevEntry.tokens.totalTokens)) {
                const item = {
                  extKey, ts, sessionId: sid, cwd, model: itemModel, reportedCostUsd: itemCost,
                  tokens: {
                    inputTokens: inp, cachedReadTokens: cr, cachedWriteTokens: cw,
                    cachedWrite5mTokens: cw5, cachedWrite1hTokens: cw1h,
                    outputTokens: outTok, thoughtTokens: thoughtVal, totalTokens: total,
                    thoughtSeparate: false, isSingleCall: true,
                  },
                };
                if (!prevEntry) emitted++;
                claudeByKey.set(extKey, item);
              }
            };

            const iters = Array.isArray(usage.iterations) && usage.iterations.length > 0 ? usage.iterations : null;
            if (iters) {
              const advisorFallback = typeof d.advisorModel === 'string' && d.advisorModel.trim() ? d.advisorModel.trim() : null;
              let lastPrimary = -1;
              for (let i = iters.length - 1; i >= 0; i--) {
                if (iters[i]?.type !== 'advisor_message') { lastPrimary = i; break; }
              }
              for (let i = 0; i < iters.length; i++) {
                const it = iters[i];
                if (!it || typeof it !== 'object') continue;
                const isAdvisor = it.type === 'advisor_message';
                const iterModel = (typeof it.model === 'string' && it.model.trim())
                  ? it.model.trim()
                  : (isAdvisor && advisorFallback ? advisorFallback : model);
                const extKey = i === 0 ? baseExtKey : `${baseExtKey}:i${i}`;
                const iterThought = numU64(it.output_tokens_details, ['thinking_tokens', 'reasoning_tokens']) || (i === lastPrimary ? topThought : 0);
                pushClaudeUsage(extKey, iterModel, it, iterThought, iters.length === 1 ? costUsd : null);
              }
            } else {
              pushClaudeUsage(baseExtKey, model, usage, topThought, costUsd);
            }
          } else {
            if (!line.includes('"token_count"') && !line.includes('"turn_context"') && !line.includes('"session_meta"')) continue;
            let d; try { d = JSON.parse(line); } catch { continue; }
            const payload = d?.payload;
            if (!payload || typeof payload !== 'object') continue;
            if (d.type === 'session_meta') {
              const id = String(payload.id || payload.session_id || '').trim();
              if (id) cur.sessionId = id;
              if (typeof payload.cwd === 'string' && payload.cwd.trim()) cur.cwd = payload.cwd.trim();
              if (typeof payload.model === 'string' && payload.model.trim()) cur.model = payload.model.trim();
            } else if (d.type === 'turn_context') {
              const m = String(payload.model || payload.collaboration_mode?.settings?.model || '').trim();
              if (m) cur.model = m;
              if (typeof payload.cwd === 'string' && payload.cwd.trim()) cur.cwd = payload.cwd.trim();
            } else if (d.type === 'event_msg' && payload.type === 'token_count') {
              const info = payload.info;
              if (!info || typeof info !== 'object') continue;
              const ts = Date.parse(String(d.timestamp ?? ''));
              if (!Number.isFinite(ts) || ts < 0) continue;
              const tot = info.total_token_usage;
              const hasTot = !!(tot && typeof tot === 'object');
              const tIn = hasTot ? numU64(tot, ['input_tokens']) : 0;
              const tCr = hasTot ? numU64(tot, ['cached_input_tokens', 'cache_read_input_tokens']) : 0;
              const tCw = hasTot ? numU64(tot, ['cache_write_input_tokens', 'cache_creation_input_tokens']) : 0;
              const tOut = hasTot ? numU64(tot, ['output_tokens']) : 0;
              const tTot = hasTot ? numU64(tot, ['total_tokens']) : 0;
              if (hasTot && tTot > 0 && tTot === cur.lastTotalTokens && tIn === cur.lastTotalInput && tOut === cur.lastTotalOutput && tCr === cur.lastTotalCached && tCw === cur.lastTotalCacheWrite) continue;

              const last = info.last_token_usage;
              let uncached = 0, cr = 0, cw = 0, outTok = 0, thought = 0;
              if (last && typeof last === 'object') {
                const rawIn = numU64(last, ['input_tokens']);
                cr = numU64(last, ['cached_input_tokens', 'cache_read_input_tokens']);
                cw = numU64(last, ['cache_write_input_tokens', 'cache_creation_input_tokens']);
                outTok = numU64(last, ['output_tokens']);
                thought = numU64(last, ['reasoning_output_tokens', 'reasoning_tokens']);
                uncached = Math.max(0, rawIn - cr);
              } else if (hasTot && tTot > cur.lastTotalTokens) {
                const dIn = Math.max(0, tIn - cur.lastTotalInput);
                cr = Math.max(0, tCr - cur.lastTotalCached);
                cw = Math.max(0, tCw - cur.lastTotalCacheWrite);
                outTok = Math.max(0, tOut - cur.lastTotalOutput);
                uncached = Math.max(0, dIn - cr);
              }
              if (hasTot) {
                cur.lastTotalTokens = tTot;
                cur.lastTotalInput = tIn;
                cur.lastTotalOutput = tOut;
                cur.lastTotalCached = tCr;
                cur.lastTotalCacheWrite = tCw;
              }
              const total = uncached + cr + cw + outTok;
              if (total === 0) continue;
              entries.push({
                extKey: `codex:${fileHash}:${lineStart}`,
                ts,
                sessionId: cur.sessionId || fallbackSid,
                cwd: cur.cwd,
                model: String(info.model || cur.model || 'unknown').trim() || 'unknown',
                reportedCostUsd: null,
                tokens: {
                  inputTokens: uncached, cachedReadTokens: cr, cachedWriteTokens: cw,
                  cachedWrite5mTokens: 0, cachedWrite1hTokens: 0,
                  outputTokens: outTok, thoughtTokens: thought, totalTokens: total,
                  thoughtSeparate: false, isSingleCall: true,
                },
              });
              emitted++;
            }
          }

          if (emitted >= maxEntries) {
            cur.offset = lineStart + lineLen;
            cur.mtimeMs = 0; // force next pagination batch to resume this file
            hitCap = true;
            hasMore = true;
            break;
          }
        }
        if (!hitCap) {
          carry = Buffer.from(buf.subarray(pos));
          offset += bytesRead;
          cur.offset = offset - carry.length;
        }
      }
    } finally {
      await fh.close().catch(() => {});
    }

    updatedCursors[filePath] = cur;
  }

  const outEntries = agent === 'claude' ? Array.from(claudeByKey.values()) : entries;
  return { filesScanned, hasMore, entries: outEntries, cursors: updatedCursors };
}

const CHECKPOINT_SHA_RE = /^[0-9a-f]{40,64}$/i;
const CHECKPOINT_GIT_TIMEOUT_MS = 10000;
const CHECKPOINT_MAX_UNTRACKED_BYTES = (() => {
  const raw = process.env.LEASH_CHECKPOINT_MAX_UNTRACKED_BYTES;
  if (raw !== undefined && raw !== '') {
    const n = Number(raw);
    if (Number.isFinite(n) && n >= 0) return Math.floor(n);
  }
  return 10 * 1024 * 1024;
})();

function runGit(cwd, args, { env = process.env, timeout = CHECKPOINT_GIT_TIMEOUT_MS, binary = false, stdin = null } = {}) {
  return new Promise((resolve, reject) => {
    const git = findCommand('git') || 'git';
    const child = execFile(git, args, {
      cwd,
      env,
      timeout,
      maxBuffer: 64 * 1024 * 1024,
      encoding: binary ? 'buffer' : 'utf8',
      windowsHide: true,
    }, (err, stdout, stderr) => {
      if (err) {
        const msg = (Buffer.isBuffer(stderr) ? stderr.toString('utf8') : String(stderr || '')).trim() || err.message;
        const e = new Error(msg);
        e.code = err.code;
        reject(e);
        return;
      }
      resolve(stdout);
    });
    if (stdin != null && child.stdin) {
      child.stdin.on('error', () => {});
      child.stdin.end(stdin);
    }
  });
}

async function resolveCheckpointRoot(cwd) {
  if (!cwd) return null;
  const dir = normInput(cwd, home);
  try {
    const st = await fs.stat(dir);
    if (!st.isDirectory()) return null;
  } catch {
    return null;
  }
  try {
    const inside = (await runGit(dir, ['rev-parse', '--is-inside-work-tree'])).trim();
    if (inside !== 'true') return null;
    const root = (await runGit(dir, ['rev-parse', '--show-toplevel'])).trim();
    if (!root) return null;
    // Skip dotfiles repos rooted directly in $HOME to avoid scanning the entire home directory.
    if (path.resolve(root) === path.resolve(home)) return null;
    return root;
  } catch {
    return null;
  }
}

async function captureWorktreeTree(root) {
  const tmpIdx = path.join(
    os.tmpdir(),
    `leash-cp-${process.pid}-${Date.now()}-${Math.random().toString(16).slice(2)}.idx`
  );
  const env = { ...process.env, GIT_INDEX_FILE: tmpIdx };
  try {
    // Seed temporary index from the repo's real index (if any) so tracked files update via `git add -u`
    // without ever touching the real `.git/index`.
    const realIdxRel = (await runGit(root, ['rev-parse', '--git-path', 'index'])).trim();
    if (realIdxRel) {
      const realIdx = path.resolve(root, realIdxRel);
      await fs.copyFile(realIdx, tmpIdx).catch(() => {});
    }
    await runGit(root, ['add', '-u'], { env });

    // Add untracked non-ignored files, skipping oversized binaries (>10 MiB by default) so unignored exports,
    // recordings, or game packs never bloat `.git/objects/` or stall turn startup.
    const rawUntracked = await runGit(root, ['ls-files', '--others', '--exclude-standard', '-z'], { env, binary: true });
    const smallUntracked = [];
    let skippedLargeFiles = 0;
    let start = 0;
    while (start < rawUntracked.length) {
      const nul = rawUntracked.indexOf(0, start);
      if (nul < 0) break;
      const rel = rawUntracked.subarray(start, nul).toString('utf8');
      start = nul + 1;
      if (!rel) continue;
      const st = await fs.lstat(path.join(root, rel)).catch(() => null);
      if (!st || st.isDirectory()) continue;
      if (st.isFile() && st.size > CHECKPOINT_MAX_UNTRACKED_BYTES) {
        skippedLargeFiles++;
        continue;
      }
      smallUntracked.push(rel);
    }
    if (smallUntracked.length > 0) {
      const stdin = Buffer.from(smallUntracked.join('\0') + '\0', 'utf8');
      await runGit(root, ['update-index', '--add', '-z', '--stdin'], { env, stdin });
    }

    const tree = (await runGit(root, ['write-tree'], { env })).trim();
    if (!CHECKPOINT_SHA_RE.test(tree)) throw new Error('invalid git tree hash');
    return { tree, skippedLargeFiles };
  } finally {
    await fs.rm(tmpIdx, { force: true }).catch(() => {});
  }
}

async function readGitHead(root) {
  try {
    const head = (await runGit(root, ['rev-parse', '--verify', 'HEAD'])).trim();
    return CHECKPOINT_SHA_RE.test(head) ? head : null;
  } catch {
    return null;
  }
}

function parseRawDiffTreeZ(buf) {
  const entries = [];
  let i = 0;
  while (i < buf.length) {
    const nul1 = buf.indexOf(0, i);
    if (nul1 < 0) break;
    const header = buf.subarray(i, nul1).toString('utf8');
    const nul2 = buf.indexOf(0, nul1 + 1);
    if (nul2 < 0) break;
    const relPath = buf.subarray(nul1 + 1, nul2).toString('utf8');
    i = nul2 + 1;
    if (!header.startsWith(':') || !relPath) continue;
    const parts = header.slice(1).split(' ');
    if (parts.length < 5) continue;
    const [oldMode, newMode, oldSha, newSha, status] = parts;
    entries.push({ oldMode, newMode, oldSha, newSha, status: status[0], path: relPath });
  }
  return entries;
}

async function checkpointCreate(cwd) {
  const root = await resolveCheckpointRoot(cwd);
  if (!root) return { supported: false, reason: 'not_git' };
  const { tree, skippedLargeFiles } = await captureWorktreeTree(root);
  const head = await readGitHead(root);
  return { supported: true, root, tree, head, skippedLargeFiles };
}

async function checkpointDiff(cwd, targetTree, savedHead) {
  const root = await resolveCheckpointRoot(cwd);
  if (!root) return { supported: false, reason: 'not_git' };
  if (!CHECKPOINT_SHA_RE.test(String(targetTree || ''))) return { supported: false, reason: 'invalid_tree' };
  try {
    const kind = (await runGit(root, ['cat-file', '-t', targetTree])).trim();
    if (kind !== 'tree') return { supported: false, reason: 'missing_tree' };
  } catch {
    return { supported: false, reason: 'missing_tree' };
  }
  const { tree: curTree } = await captureWorktreeTree(root);
  const raw = await runGit(root, ['diff-tree', '-r', '--raw', '-z', '--no-renames', curTree, targetTree], { binary: true });
  const entries = parseRawDiffTreeZ(raw).filter(e => e.oldMode !== '160000' && e.newMode !== '160000');
  const head = await readGitHead(root);
  const headChanged = !!(savedHead && head && savedHead !== head);
  return {
    supported: true,
    root,
    changedFileCount: entries.length,
    files: entries.slice(0, 25).map(e => e.path),
    headChanged,
  };
}

async function pruneEmptyParents(absFile, root) {
  const resolvedRoot = path.resolve(root);
  let cur = path.dirname(path.resolve(absFile));
  while (cur !== resolvedRoot && cur.startsWith(resolvedRoot + path.sep)) {
    try {
      const items = await fs.readdir(cur);
      if (items.length > 0) break;
      await fs.rmdir(cur);
      cur = path.dirname(cur);
    } catch {
      break;
    }
  }
}

async function checkpointRestore(cwd, targetTree) {
  const root = await resolveCheckpointRoot(cwd);
  if (!root) fail(-32030, 'workspace is not a git repository', { kind: 'noCheckpoint' });
  if (!CHECKPOINT_SHA_RE.test(String(targetTree || ''))) fail(-32602, 'invalid checkpoint tree');
  try {
    const kind = (await runGit(root, ['cat-file', '-t', targetTree])).trim();
    if (kind !== 'tree') fail(-32031, 'checkpoint snapshot is no longer available', { kind: 'noCheckpoint' });
  } catch (e) {
    if (typeof e.code === 'number') throw e;
    fail(-32031, 'checkpoint snapshot is no longer available', { kind: 'noCheckpoint' });
  }
  const { tree: curTree } = await captureWorktreeTree(root);
  const raw = await runGit(root, ['diff-tree', '-r', '--raw', '-z', '--no-renames', curTree, targetTree], { binary: true });
  const entries = parseRawDiffTreeZ(raw).filter(e => e.oldMode !== '160000' && e.newMode !== '160000');
  const resolvedRoot = path.resolve(root);
  let deletedCount = 0;
  let writtenCount = 0;
  const restoredFiles = [];

  for (const e of entries) {
    const abs = path.resolve(resolvedRoot, e.path);
    if (abs !== resolvedRoot && !abs.startsWith(resolvedRoot + path.sep)) continue;
    if (e.status === 'D') {
      await fs.rm(abs, { recursive: true, force: true });
      await pruneEmptyParents(abs, resolvedRoot);
      deletedCount++;
      restoredFiles.push(e.path);
    } else {
      await fs.mkdir(path.dirname(abs), { recursive: true });
      if (e.newMode === '120000') {
        const target = (await runGit(root, ['cat-file', 'blob', e.newSha])).trim();
        await fs.rm(abs, { recursive: true, force: true });
        await fs.symlink(target, abs);
      } else {
        const data = await runGit(root, ['cat-file', 'blob', e.newSha], { binary: true });
        const st = await fs.lstat(abs).catch(() => null);
        if (st && (st.isSymbolicLink() || st.isDirectory())) {
          await fs.rm(abs, { recursive: true, force: true });
        }
        await fs.writeFile(abs, data);
        if (process.platform !== 'win32' && (e.newMode === '100755' || e.oldMode === '100755')) {
          await fs.chmod(abs, e.newMode === '100755' ? 0o755 : 0o644).catch(() => {});
        }
      }
      writtenCount++;
      restoredFiles.push(e.path);
    }
  }

  return {
    restored: true,
    root,
    revertedFileCount: restoredFiles.length,
    deletedCount,
    writtenCount,
    files: restoredFiles.slice(0, 25),
  };
}

// ---- a project's tasks in worktrees of their own (bridge-rs/src/projects/worktree.rs)

const WORKTREE_GIT_TIMEOUT_MS = 120_000;
const winPath = p => (process.platform === 'win32' ? p.toLowerCase() : p);
const real = async p => fs.realpath(p).catch(() => path.resolve(p));
const exists = p => fs.lstat(p).then(() => true, () => false);
const refused = message => Object.assign(new Error(message), { code: -32602 });

/** git's output, trimmed. Its exit code is `exit` on the error (never `code`, which would be answered as an RPC code). */
async function git(cwd, args, { timeout = 20_000 } = {}) {
  try {
    return String(await runGit(cwd, args, { timeout, env: { ...process.env, LC_ALL: 'C', GIT_TERMINAL_PROMPT: '0', GIT_EDITOR: 'true' } })).trim();
  } catch (e) {
    const err = new Error(e.message);
    err.exit = e.code;
    throw err;
  }
}
const gitOk = (cwd, args) => git(cwd, args).then(() => true, () => false);
const isDirty = async cwd => (await git(cwd, ['--no-optional-locks', 'status', '--porcelain'], { timeout: WORKTREE_GIT_TIMEOUT_MS })) !== '';

async function worktreeCreate(cwd, project, task, branch) {
  for (const id of [project, task]) if (!/^[\w-]+$/.test(id || '')) throw refused('bad id');
  if (!/^[\w][\w./-]*$/.test(branch || '')) throw refused('bad branch');
  const root = await resolveCheckpointRoot(cwd);
  if (!root) return { supported: false, reason: 'not_git' };
  const baseHead = await readGitHead(root);
  if (!baseHead) return { supported: false, reason: 'no_commits' };
  const base = await git(root, ['symbolic-ref', '--short', '-q', 'HEAD']).catch(() => '') || baseHead;
  const dest = path.join(home, '.leash', 'worktrees', project, task);
  if (await exists(dest)) return { supported: false, reason: 'failed', message: dest + ' exists already' };
  await fs.mkdir(path.dirname(dest), { recursive: true });
  let name = branch;
  for (let i = 2; await gitOk(root, ['show-ref', '--verify', '--quiet', 'refs/heads/' + name]); i++) name = branch + '-' + i;
  try {
    await git(root, ['worktree', 'add', '-b', name, dest, baseHead], { timeout: WORKTREE_GIT_TIMEOUT_MS });
  } catch (e) {
    return { supported: false, reason: 'failed', message: e.message.slice(0, 400) };
  }
  // the same folder inside the repository as the project's
  const rel = path.relative(await real(root), await real(normInput(cwd, home)));
  const sub = rel && !rel.startsWith('..') && !path.isAbsolute(rel) ? path.join(dest, rel) : dest;
  return {
    supported: true, root, path: dest, cwd: (await exists(sub)) ? sub : dest, branch: name, base, baseHead,
    // changes in the project's folder that the worktree does not have
    dirty: await isDirty(root).catch(() => false),
  };
}

async function ahead(cwd, tip, bases) {
  for (const b of bases) {
    if (!b) continue;
    const n = await git(cwd, ['rev-list', '--count', tip, '--not', b, '--']).catch(() => null);
    if (n != null) return Number(n);
  }
  return null;
}

async function worktreeStatus(p, base, baseHead) {
  const dir = normInput(p, home);
  const head = (await exists(dir)) ? await readGitHead(dir) : null;
  if (!head) return { exists: false };
  const bases = [base, baseHead].filter(Boolean);
  const n = await ahead(dir, 'HEAD', bases);
  let commits = [];
  if (n) {
    const against = (await gitOk(dir, ['rev-parse', '--verify', '--quiet', bases[0] + '^{commit}'])) ? bases[0] : bases[1];
    commits = (await git(dir, ['log', '-50', '--format=%H %s', 'HEAD', '--not', against, '--'])).split('\n').filter(Boolean)
      .map(l => ({ hash: l.slice(0, l.indexOf(' ')), subject: l.slice(l.indexOf(' ') + 1).slice(0, 200) }));
  }
  return {
    exists: true, head, subject: (await git(dir, ['log', '-1', '--format=%s'])).slice(0, 200),
    branch: await git(dir, ['symbolic-ref', '--short', '-q', 'HEAD']).catch(() => ''),
    ahead: n ?? 0, dirty: await isDirty(dir), commits,
  };
}

/** The worktree's path, once it is one of ours: under ~/.leash/worktrees and known to this repository. */
async function ownWorktree(root, p) {
  const base = await real(path.join(home, '.leash', 'worktrees'));
  const dir = await real(normInput(p, home));
  const parts = path.relative(base, dir).split(path.sep);
  if (parts.length !== 2 || parts.some(x => !/^[\w-]+$/.test(x))) throw refused('not a worktree of a project: ' + dir);
  for (const l of (await git(root, ['worktree', 'list', '--porcelain'])).split('\n')) {
    if (l.startsWith('worktree ') && winPath(await real(l.slice(9))) === winPath(dir)) return dir;
  }
  throw refused('this repository has no worktree ' + dir);
}

/** What git is in the middle of in a checkout (a merge, a rebase…), or null. */
async function underWay(root) {
  for (const f of ['MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-merge', 'rebase-apply']) {
    if (await exists(path.resolve(root, await git(root, ['rev-parse', '--git-path', f])))) return f;
  }
  return null;
}

async function worktreeMerge(rootArg, p, branch) {
  const root = normInput(rootArg, home);
  const dir = await ownWorktree(root, p);
  const head = await readGitHead(dir);
  if (!head) return { merged: false, reason: 'failed', message: 'the worktree has no commit' };
  if (await isDirty(dir)) return { merged: false, reason: 'dirty' };
  const into = await git(root, ['symbolic-ref', '--short', '-q', 'HEAD']).catch(() => '');
  if (!(await gitOk(root, ['merge-base', '--is-ancestor', head, 'HEAD']))) {
    // a merge or rebase of the user's own is never touched
    const busy = await underWay(root);
    if (busy) return { merged: false, reason: 'conflict', message: 'the folder is in the middle of something else (' + busy + ')' };
    // tried on paper first (git 2.38 and later; an older one says it knows no such option)
    try { await git(root, ['merge-tree', '--write-tree', 'HEAD', head], { timeout: WORKTREE_GIT_TIMEOUT_MS }); }
    catch (e) { if (e.exit === 1) return { merged: false, reason: 'conflict', message: 'the branches conflict' }; }
    try {
      await git(root, ['-c', 'merge.autostash=false', 'merge', '--no-ff', '--no-edit', '-m', `Merge branch '${branch}'`, head], { timeout: WORKTREE_GIT_TIMEOUT_MS });
    } catch (e) {
      // only a merge that got under way has anything to take back, and it can only be this one
      if (await underWay(root)) await git(root, ['merge', '--abort'], { timeout: WORKTREE_GIT_TIMEOUT_MS });
      return { merged: false, reason: /overwritten|conflict/i.test(e.message) ? 'conflict' : 'failed', message: e.message.slice(0, 400) };
    }
  }
  return { merged: true, into, head: await readGitHead(root), ...(await dropWorktree(root, dir, branch, false)) };
}

/** Removes the worktree, then its branch: git itself refuses (without force) what would lose work. */
async function dropWorktree(root, dir, branch, force) {
  try {
    await git(root, ['worktree', 'remove', ...(force ? ['--force'] : []), dir], { timeout: WORKTREE_GIT_TIMEOUT_MS });
  } catch (e) {
    return { removed: false, message: e.message.slice(0, 400) };
  }
  const branchGone = !!branch && await gitOk(root, ['branch', force ? '-D' : '-d', '--', branch]);
  await fs.rmdir(path.dirname(dir)).catch(() => {});   // the project's folder of worktrees, once it is empty
  return { removed: true, branchGone };
}

async function worktreeRemove(rootArg, p, branch, base, baseHead, force) {
  const root = normInput(rootArg, home);
  const dir = await ownWorktree(root, p);
  const there = await exists(dir);
  const dirty = there && await isDirty(dir);
  const ref = 'refs/heads/' + branch;
  const has = branch && await gitOk(root, ['show-ref', '--verify', '--quiet', ref]);
  const tips = [has && ref, there && await readGitHead(dir)].filter(Boolean);
  let n = 0;
  for (const tip of tips) n = Math.max(n, await ahead(root, tip, [base, baseHead]) ?? 1);
  if ((dirty || n > 0) && force !== 'force') return { removed: false, reason: 'unmerged', ahead: n, dirty };
  // nothing is lost by now, or the user said so; -d would still ask that HEAD has the branch
  const r = await dropWorktree(root, dir, '', dirty);
  if (r.removed && has) r.branchGone = await gitOk(root, ['branch', '-D', '--', branch]);
  return r;
}

function stripAnsi(s) {
  return String(s || '')
    .replace(/\x1b\[[0-9;?]*[ -/]*[@-~]/g, '')
    .replace(/\x1b\][^\x07]*(?:\x07|\x1b\\)/g, '');
}

function extractVersion(raw) {
  const clean = stripAnsi(raw);
  for (const tok of clean.split(/[\s(),;\[\]]+/)) {
    const trimmed = tok.replace(/^v/, '').replace(/\.+$/, '');
    if (/^\d+\.\d+(?:\.\d+)?(?:[-+][\w.-]+)?$/.test(trimmed)) return trimmed;
  }
  const line = clean.split('\n').map(l => l.trim()).find(Boolean);
  return line ? line.slice(0, 48) : null;
}

function summarizeOutput(raw) {
  const lines = stripAnsi(raw).split('\n').map(l => l.trim().replace(/\r/g, '')).filter(Boolean);
  if (!lines.length) return null;
  return (lines.length <= 2 ? lines : lines.slice(-2)).join(' · ').slice(0, 220);
}

function runCaptured(bin, args, timeoutMs) {
  return new Promise((resolve, reject) => {
    let stdout = '';
    let stderr = '';
    let timedOut = false;
    const child = spawn(bin, args, { stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
    const timer = setTimeout(() => {
      timedOut = true;
      killTree(child);
    }, timeoutMs);
    child.stdout?.on('data', d => { stdout += d.toString('utf8'); });
    child.stderr?.on('data', d => { stderr += d.toString('utf8'); });
    child.on('error', err => { clearTimeout(timer); reject(err); });
    child.on('close', code => {
      clearTimeout(timer);
      if (timedOut) { reject(new Error('update timed out')); return; }
      const combined = [stdout.trim(), stderr.trim()].filter(Boolean).join('\n');
      resolve({ ok: code === 0, code, combined: stripAnsi(combined) });
    });
  });
}

async function updateHarness(harness) {
  const name = String(harness || '').toLowerCase();
  if (!['agy', 'claude', 'codex'].includes(name)) fail(-32602, 'unsupported harness: ' + harness);
  const envOverride = name === 'claude' ? process.env.CLAUDE_CODE_EXECUTABLE : name === 'codex' ? process.env.CODEX_PATH : null;
  const bin = (envOverride && findCommand(envOverride)) || findCommand(name);
  if (!bin) fail(-32040, `${name} CLI not found on remote host`);
  let previousVersion = null;
  try {
    const v1 = await runCaptured(bin, ['--version'], 5000);
    if (v1.ok) previousVersion = extractVersion(v1.combined);
  } catch {}
  let upd;
  try {
    upd = await runCaptured(bin, ['update'], 240_000);
  } catch (e) {
    fail(-32040, e.message || `${name} update failed`);
  }
  if (!upd.ok) fail(-32040, summarizeOutput(upd.combined) || `${name} update failed (exit ${upd.code})`);
  let version = null;
  try {
    const v2 = await runCaptured(bin, ['--version'], 5000);
    if (v2.ok) version = extractVersion(v2.combined);
  } catch {}
  const lower = upd.combined.toLowerCase();
  const upToDatePhrases = [
    'already up to date', 'already up-to-date', 'is up to date', 'is up-to-date', 'up to date',
    'already on the latest', 'already the latest', 'already latest', 'already at the latest',
    'no update available', 'no updates available', 'newest version',
  ];
  const alreadyLatest = (previousVersion && version && previousVersion !== version)
    ? false
    : (upToDatePhrases.some(p => lower.includes(p)) || !!(previousVersion && version && previousVersion === version));
  return {
    ok: true,
    previousVersion,
    version,
    alreadyLatest,
    message: summarizeOutput(upd.combined),
  };
}

/** 64 hex digits at most from a port of the computer this container runs on; no other answer is passed on. */
async function hostWord(port) {
  const n = Number(port);
  if (!Number.isInteger(n) || n < 1 || n > 65535) fail(-32602, 'bad port');
  for (const host of ['host.docker.internal', 'host.containers.internal']) {
    const text = await new Promise(resolve => {
      let got = '';
      const s = net.connect({ host, port: n });
      const end = () => { clearTimeout(timer); s.destroy(); resolve(got); };
      const timer = setTimeout(end, 3000);
      s.setEncoding('latin1');
      s.on('data', d => { got += d; if (got.length > 64) end(); });
      s.on('end', end);
      s.on('error', end);
    });
    if (/^[0-9a-f]{64}$/.test(text)) return { word: text };
  }
  return { word: null };
}

try {
  if (cmd === 'browse') out(await browse(arg));
  else if (cmd === 'read') out(await read(arg, arg2, argv[3], argv[4]));
  else if (cmd === 'read-chunk') out(await readChunk(arg, arg2, argv[3], argv[4]));
  else if (cmd === 'upload') out(await upload(arg, arg2, argv[3]));
  else if (cmd === 'prune-uploads') out(await pruneUploads());
  else if (cmd === 'quota') out(await quota());
  else if (cmd === 'locks') out(await locks());
  else if (cmd === 'exec') out(await exec(arg, arg2));
  else if (cmd === 'btw') out(await btw());
  else if (cmd === 'usage-scan') out(await usageScan());
  else if (cmd === 'checkpoint-create') out(await checkpointCreate(arg));
  else if (cmd === 'checkpoint-diff') out(await checkpointDiff(arg, arg2, argv[3]));
  else if (cmd === 'checkpoint-restore') out(await checkpointRestore(arg, arg2));
  else if (cmd === 'worktree-create') out(await worktreeCreate(arg, arg2, argv[3], argv[4]));
  else if (cmd === 'worktree-status') out(await worktreeStatus(arg, arg2, argv[3]));
  else if (cmd === 'worktree-merge') out(await worktreeMerge(arg, arg2, argv[3]));
  else if (cmd === 'worktree-remove') out(await worktreeRemove(arg, arg2, argv[3], argv[4], argv[5], argv[6]));
  else if (cmd === 'host-word') out(await hostWord(arg));
  else if (cmd === 'update') out(await updateHarness(arg));
  else fail(-32601, 'unknown helper command ' + cmd);
} catch (e) { fail(typeof e.code === 'number' ? e.code : -32603, e.message, e.problem ?? fsProblem(e)); }
