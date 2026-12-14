#!/usr/bin/env node
// Structural & modularization lint for Apple targets (ios/Leash, ios/LeashMac, ios/SharedDesign, tests).
// Single source of truth for file size limits, domain folder hygiene, cross-platform guards, and tool links.

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const repoRoot = path.resolve(__dirname, '..');
const iosRoot = path.join(repoRoot, 'ios');

const MAX_PROD_LINES = 500;
const MAX_TEST_LINES = 600;

const violations = [];
let filesChecked = 0;

function rel(filePath) {
  return path.relative(repoRoot, filePath).split(path.sep).join('/');
}

function addViolation(rule, filePath, line, message, hint) {
  violations.push({
    rule,
    file: rel(filePath),
    line: line ?? 1,
    message,
    hint,
  });
}

function walk(dir, results = []) {
  if (!fs.existsSync(dir)) return results;
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.name.startsWith('.')) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      if (
        entry.name === 'Vendor' ||
        entry.name === 'Assets.xcassets' ||
        entry.name === 'DerivedData' ||
        entry.name === 'build' ||
        entry.name.endsWith('.xcodeproj') ||
        entry.name.endsWith('.xcframework')
      ) {
        continue;
      }
      walk(full, results);
    } else {
      results.push(full);
    }
  }
  return results;
}

function stripLineComments(line) {
  const idx = line.indexOf('//');
  return idx >= 0 ? line.slice(0, idx) : line;
}

function checkMaxLines(filePath, lines, isTest) {
  const limit = isTest ? MAX_TEST_LINES : MAX_PROD_LINES;
  if (lines.length > limit) {
    addViolation(
      'max-lines',
      filePath,
      limit + 1,
      `File has ${lines.length} lines (limit: ${limit}).`,
      isTest
        ? 'Split test cases by scenario into a sibling *Tests.swift file.'
        : 'Split by responsibility into a sibling Type+Aspect.swift extension or component file in the same domain folder.'
    );
  }
}

function checkDomainDirectory(filePath) {
  const r = rel(filePath);
  const ext = path.extname(filePath);
  const parent = path.posix.dirname(r);

  if (ext === '.swift') {
    if (parent === 'ios/Leash/Core') {
      addViolation(
        'domain-directory',
        filePath,
        1,
        'Loose Swift file directly under ios/Leash/Core/.',
        'Move into a domain subdirectory (e.g. Core/App, Core/Chat, Core/System, Core/Team, Core/Transport, Core/Voice).'
      );
    } else if (parent === 'ios/Leash/Views') {
      addViolation(
        'domain-directory',
        filePath,
        1,
        'Loose Swift file directly under ios/Leash/Views/.',
        'Move into a feature subdirectory (e.g. Views/Chat, Views/Markdown, Views/Activity, Views/Team, Views/Sessions, Views/Settings, Views/Voice, Views/Root).'
      );
    } else if (parent === 'ios/LeashMac') {
      addViolation(
        'domain-directory',
        filePath,
        1,
        'Loose Swift file directly under ios/LeashMac/.',
        'Move into a feature subdirectory (e.g. App, Chat, Inspector, Overlays, Settings, Sidebar, Team, Voice, Welcome).'
      );
    }
  } else if ((ext === '.c' || ext === '.h') && parent === 'ios/LeashMac') {
    addViolation(
      'domain-directory',
      filePath,
      1,
      `Loose C/header file directly under ios/LeashMac/.`,
      'Move into its feature subdirectory (e.g. ios/LeashMac/Voice/) and update relative #include paths.'
    );
  }
}

function checkPlatformGuards(filePath, lines) {
  const r = rel(filePath);
  if (!r.startsWith('ios/Leash/')) return;
  const base = path.basename(filePath);

  const firstCodeIndex = lines.findIndex((l) => {
    const t = l.trim();
    return t.length > 0 && !t.startsWith('//') && !t.startsWith('/*') && !t.startsWith('*');
  });
  const firstCode = firstCodeIndex >= 0 ? lines[firstCodeIndex].trim() : '';

  if (base.startsWith('IOS')) {
    if (firstCode !== '#if os(iOS)') {
      addViolation(
        'platform-guard',
        filePath,
        Math.max(1, firstCodeIndex + 1),
        `Shared-target iOS file ${base} must be guarded with #if os(iOS) because ios/Leash compiles into LeashMac too.`,
        'Wrap the entire file in #if os(iOS) ... #endif.'
      );
    }
  } else if (base.startsWith('Mac') || base.includes('+Mac')) {
    if (firstCode !== '#if os(macOS)') {
      addViolation(
        'platform-guard',
        filePath,
        Math.max(1, firstCodeIndex + 1),
        `Shared-target macOS file ${base} must be guarded with #if os(macOS) because ios/Leash compiles into iOS Leash too.`,
        'Wrap the entire file in #if os(macOS) ... #endif.'
      );
    }
  }

  // Track #if / #else / #endif stack to verify UIKit / AppKit imports are guarded.
  const stack = [];
  for (let i = 0; i < lines.length; i++) {
    const trimmed = lines[i].trim();
    if (trimmed.startsWith('#if ')) {
      stack.push(trimmed);
    } else if (trimmed.startsWith('#elseif ')) {
      if (stack.length > 0) stack[stack.length - 1] = trimmed;
    } else if (trimmed === '#else') {
      if (stack.length > 0) {
        const prev = stack[stack.length - 1];
        if (prev.includes('os(iOS)')) stack[stack.length - 1] = '#else(not-iOS)';
        else if (prev.includes('os(macOS)')) stack[stack.length - 1] = '#else(not-macOS)';
        else stack[stack.length - 1] = '#else';
      }
    } else if (trimmed === '#endif') {
      stack.pop();
    } else if (/^(@\w+\s+)*import\s+UIKit\b/.test(trimmed)) {
      const guarded = stack.some((s) => s.includes('os(iOS)') || s === '#else(not-macOS)');
      if (!guarded) {
        addViolation(
          'platform-guard',
          filePath,
          i + 1,
          'Unguarded `import UIKit` inside shared ios/Leash/ target.',
          'Wrap `import UIKit` in #if os(iOS) ... #endif.'
        );
      }
    } else if (/^(@\w+\s+)*import\s+AppKit\b/.test(trimmed)) {
      const guarded = stack.some((s) => s.includes('os(macOS)') || s === '#else(not-iOS)');
      if (!guarded) {
        addViolation(
          'platform-guard',
          filePath,
          i + 1,
          'Unguarded `import AppKit` inside shared ios/Leash/ target.',
          'Wrap `import AppKit` in #if os(macOS) ... #endif.'
        );
      }
    }
  }
}

function checkExtensionFile(filePath, lines) {
  const base = path.basename(filePath, '.swift');
  const plusIdx = base.indexOf('+');
  if (plusIdx <= 0) return;

  const ownerType = base.slice(0, plusIdx);
  const hasAnyExtension = lines.some((l) => /^\s*extension\s+[A-Za-z0-9_.]+\b/.test(l));
  if (!hasAnyExtension) {
    addViolation(
      'extension-file',
      filePath,
      1,
      `Extension file ${base}.swift does not contain any \`extension\` declaration.`,
      `Add \`extension ${ownerType}\` or rename the file without \`+\`.`
    );
  }

  const redeclRe = new RegExp(
    `^(?:@\\w+(?:\\([^)]*\\))?\\s+)*(?:(?:public|internal|fileprivate|private|open|final|indirect)\\s+)*(?:class|struct|actor)\\s+${ownerType}\\b`
  );
  const sendableDelegateRe =
    /^\s*extension\s+[A-Za-z0-9_.]+\s*:\s*[^{]*\b(URLSessionDelegate|URLSessionTaskDelegate|URLSessionDataDelegate|URLSessionWebSocketDelegate|Sendable)\b/;

  for (let i = 0; i < lines.length; i++) {
    const code = stripLineComments(lines[i]);
    if (redeclRe.test(code)) {
      addViolation(
        'extension-file',
        filePath,
        i + 1,
        `Extension file ${base}.swift declares primary type \`${ownerType}\`.`,
        `Keep the primary declaration in ${ownerType}.swift and only put extensions in ${base}.swift.`
      );
    }
    if (sendableDelegateRe.test(code)) {
      addViolation(
        'sendable-conformance',
        filePath,
        i + 1,
        `Sendable-inheriting conformance in separate extension file ${base}.swift triggers Swift retroactive Sendable warnings.`,
        `Move this conformance into ${ownerType}.swift alongside the class declaration.`
      );
    }
  }
}

function checkLocalCIncludes(filePath, lines) {
  const dir = path.dirname(filePath);
  for (let i = 0; i < lines.length; i++) {
    const m = lines[i].match(/^\s*#include\s+"([^"]+)"/);
    if (!m) continue;
    const target = path.resolve(dir, m[1]);
    if (!fs.existsSync(target)) {
      addViolation(
        'local-include',
        filePath,
        i + 1,
        `Local #include "${m[1]}" does not resolve to an existing file (${rel(target)}).`,
        'Fix the relative header path after moving the C file.'
      );
    }
  }
}

function checkEmbedPreviewSync() {
  const scriptPath = path.join(repoRoot, 'tools/embed-preview.mjs');
  if (!fs.existsSync(scriptPath)) return;
  const src = fs.readFileSync(scriptPath, 'utf8');
  const m = src.match(/new URL\(['"]([^'"]+\.swift)['"]\s*,\s*import\.meta\.url\)/);
  if (!m) return;
  const swiftPath = path.resolve(path.dirname(scriptPath), m[1]);
  if (!fs.existsSync(swiftPath)) {
    addViolation(
      'embed-preview-sync',
      scriptPath,
      1,
      `tools/embed-preview.mjs references missing Swift file: ${m[1]}.`,
      'Update the path in tools/embed-preview.mjs to point to the file defining EmbedHost.'
    );
    return;
  }
  const swiftSrc = fs.readFileSync(swiftPath, 'utf8');
  for (const token of ['static let script = #"""', 'static let headTags = """', 'static let themes']) {
    if (!swiftSrc.includes(token)) {
      addViolation(
        'embed-preview-sync',
        swiftPath,
        1,
        `Missing expected EmbedHost symbol \`${token}\` required by tools/embed-preview.mjs.`,
        'Keep EmbedHost script/headTags/themes in the file referenced by tools/embed-preview.mjs.'
      );
    }
  }
}

// Run checks
const targetDirs = [
  { dir: path.join(iosRoot, 'Leash'), isTest: false },
  { dir: path.join(iosRoot, 'LeashMac'), isTest: false },
  { dir: path.join(iosRoot, 'SharedDesign'), isTest: false },
  { dir: path.join(iosRoot, 'LeashMacTests'), isTest: true },
  { dir: path.join(iosRoot, 'LeashUITests'), isTest: true },
];

for (const { dir, isTest } of targetDirs) {
  for (const filePath of walk(dir)) {
    const ext = path.extname(filePath);
    if (ext === '.swift') {
      filesChecked++;
      const lines = fs.readFileSync(filePath, 'utf8').split(/\r?\n/);
      // Trim trailing empty element from final newline when counting lines (matches `wc -l`)
      if (lines.length > 0 && lines[lines.length - 1] === '') lines.pop();
      checkMaxLines(filePath, lines, isTest);
      if (!isTest) {
        checkDomainDirectory(filePath);
        checkPlatformGuards(filePath, lines);
        checkExtensionFile(filePath, lines);
      }
    } else if ((ext === '.c' || ext === '.h') && !isTest) {
      filesChecked++;
      const lines = fs.readFileSync(filePath, 'utf8').split(/\r?\n/);
      checkDomainDirectory(filePath);
      checkLocalCIncludes(filePath, lines);
    }
  }
}

checkEmbedPreviewSync();

if (violations.length > 0) {
  console.error(`Apple lint failed (${violations.length} issue${violations.length === 1 ? '' : 's'} across ${filesChecked} files):\n`);
  for (const v of violations) {
    console.error(`  [${v.rule}] ${v.file}:${v.line}`);
    console.error(`    ${v.message}`);
    if (v.hint) console.error(`    Fix: ${v.hint}`);
  }
  process.exit(1);
}

console.log(`Apple lint passed (${filesChecked} files checked; max ${MAX_PROD_LINES} prod / ${MAX_TEST_LINES} test lines, domain layout & platform guards OK).`);
