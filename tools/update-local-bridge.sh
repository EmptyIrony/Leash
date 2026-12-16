#!/bin/sh
# Build, stably code-sign (so macOS TCC never invalidates permissions across rebuilds),
# atomically install ~/.local/bin/leash-bridge, and restart the LaunchAgent.
#
# Usage:
#   ./tools/update-local-bridge.sh [--no-restart] [--delay <seconds>]
set -eu

NO_RESTART=0
DELAY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --no-restart) NO_RESTART=1 ;;
    --delay) shift; DELAY="${1:-0}" ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
INSTALL_DIR="${LEASH_INSTALL_DIR:-$HOME/.local/bin}"
TARGET="$INSTALL_DIR/leash-bridge"
BIN="$REPO_DIR/bridge-rs/target/release/leash-bridge"
SIGN_IDENTIFIER="${LEASH_BRIDGE_IDENTIFIER:-dev.leash.bridge}"

echo "[1/3] Building release leash-bridge..."
(cd "$REPO_DIR/bridge-rs" && cargo build --release)

mkdir -p "$INSTALL_DIR"
TMP="$TARGET.new.$$"
install -m 0755 "$BIN" "$TMP"

if [ "$(uname -s)" = "Darwin" ]; then
  SIGN_ID="${LEASH_BRIDGE_SIGN_ID:-}"
  if [ -z "$SIGN_ID" ]; then
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
      | awk -F'"' '/Developer ID Application:/ { print $2; exit }')"
  fi
  if [ -z "$SIGN_ID" ]; then
    SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null \
      | awk -F'"' '/Apple Development:/ { print $2; exit }')"
  fi
  if [ -n "$SIGN_ID" ]; then
    echo "[2/3] Signing with stable identity ($SIGN_IDENTIFIER)..."
    /usr/bin/codesign --force --sign "$SIGN_ID" --identifier "$SIGN_IDENTIFIER" --timestamp=none "$TMP"
    /usr/bin/codesign -d -r- "$TMP" 2>&1 | sed 's/^/  /'
  else
    echo "[2/3] Warning: no Apple Development / Developer ID certificate found; keeping ad-hoc signature (macOS TCC will reset on rebuild)." >&2
  fi
fi

mv -f "$TMP" "$TARGET"
echo "Installed: $TARGET"

if [ "$(uname -s)" = "Darwin" ] && [ "$NO_RESTART" -eq 0 ]; then
  UID_NUM="$(id -u)"
  LABEL="${LEASH_BRIDGE_LABEL:-dev.leash.bridge}"
  if [ "$DELAY" -gt 0 ] 2>/dev/null; then
    echo "[3/3] Scheduling LaunchAgent restart ($LABEL) in ${DELAY}s..."
    nohup /bin/sh -c "sleep $DELAY; /bin/launchctl kickstart -k gui/$UID_NUM/$LABEL" >/dev/null 2>&1 </dev/null &
  else
    echo "[3/3] Restarting LaunchAgent ($LABEL)..."
    /bin/launchctl kickstart -k "gui/$UID_NUM/$LABEL"
  fi
else
  echo "[3/3] Skipping restart (--no-restart)."
fi
