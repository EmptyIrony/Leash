#!/bin/sh
# Downloads the Bun runtime leash-bridge embeds (build.rs) for a Rust target into bridge-rs/runtime/bun-<target>.zip,
# checked against the pinned SHA-256 in bridge-rs/runtime/SHA256SUMS (version: bridge-rs/runtime/BUN_VERSION).
# Usage: tools/fetch-bun.sh [rust-target]    (default: this machine's host target)
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RT="$ROOT/bridge-rs/runtime"
VERSION="$(tr -d ' \r\n' < "$RT/BUN_VERSION")"
TARGET="${1:-$(rustc -vV | sed -n 's/^host: //p')}"

# x64 takes the baseline build (no AVX2 needed): it runs on any x86-64 CPU
case "$TARGET" in
  aarch64-apple-darwin)                 ASSET=bun-darwin-aarch64 ;;
  x86_64-apple-darwin)                  ASSET=bun-darwin-x64-baseline ;;
  x86_64-unknown-linux-*)               ASSET=bun-linux-x64-baseline ;;
  aarch64-unknown-linux-*)              ASSET=bun-linux-aarch64 ;;
  x86_64-pc-windows-*)                  ASSET=bun-windows-x64-baseline ;;
  aarch64-pc-windows-*)                 ASSET=bun-windows-aarch64 ;;
  *) echo "error: no Bun build for $TARGET" >&2; exit 1 ;;
esac

EXPECTED="$(awk -v f="$ASSET.zip" '{ sub(/\r$/, "") } $2 == f { print $1 }' "$RT/SHA256SUMS")"
[ -n "$EXPECTED" ] || { echo "error: $ASSET.zip is not in $RT/SHA256SUMS" >&2; exit 1; }
OUT="$RT/bun-$TARGET.zip"

sum() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'; else shasum -a 256 "$1" | awk '{print $1}'; fi; }

if [ -f "$OUT" ] && [ "$(sum "$OUT")" = "$EXPECTED" ]; then echo "$OUT (Bun $VERSION, already there)"; exit 0; fi
TMP="$OUT.part"
curl -fL --retry 3 --proto '=https' --tlsv1.2 -o "$TMP" "https://github.com/oven-sh/bun/releases/download/bun-v$VERSION/$ASSET.zip"
ACTUAL="$(sum "$TMP")"
if [ "$ACTUAL" != "$EXPECTED" ]; then rm -f "$TMP"; echo "error: SHA-256 mismatch for $ASSET.zip: expected $EXPECTED, got $ACTUAL" >&2; exit 1; fi
mv "$TMP" "$OUT"
echo "$OUT (Bun $VERSION)"
