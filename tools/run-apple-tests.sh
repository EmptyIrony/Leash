#!/bin/zsh
set -euo pipefail

REPO_DIR="${0:A:h:h}"
PROJECT="$REPO_DIR/ios/Leash.xcodeproj"
FAKE_BRIDGE="$REPO_DIR/ios/Tests/FakeBridge/fake-bridge.mjs"
LOCAL_ENV="$REPO_DIR/tools/install-leash-ios.local.env"

RUN_MAC=1
RUN_IPHONE=1
STRICT_BUGS="${LEASH_FAIL_ON_KNOWN_BUGS:-0}"
DEVICE_UDID="${LEASH_DEVICE:-}"
TEST_HOST="${LEASH_TEST_HOST:-}"
TOKEN="leash-test-token"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mac-only) RUN_IPHONE=0; shift ;;
    --iphone-only) RUN_MAC=0; shift ;;
    --strict-bugs) STRICT_BUGS=1; shift ;;
    --device) DEVICE_UDID="$2"; shift 2 ;;
    --host) TEST_HOST="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: ./tools/run-apple-tests.sh [--mac-only] [--iphone-only] [--strict-bugs] [--device <UDID>] [--host <LAN_IP>]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ -z "$DEVICE_UDID" && -f "$LOCAL_ENV" ]]; then
  source "$LOCAL_ENV"
  DEVICE_UDID="${LEASH_DEVICE:-}"
fi

DD_MAC="/tmp/leash-apple-tests-mac-dd"
DD_IOS="/tmp/leash-apple-tests-ios-dd"
BRIDGE_LOG="/tmp/leash-fake-bridge-$$.log"
BRIDGE_PID=""

cleanup() {
  if [[ -n "$BRIDGE_PID" ]]; then
    kill "$BRIDGE_PID" 2>/dev/null || true
    wait "$BRIDGE_PID" 2>/dev/null || true
  fi
  rm -f "$BRIDGE_LOG"
}
trap cleanup EXIT

detect_lan_ip() {
  if [[ -n "$TEST_HOST" ]]; then
    echo "$TEST_HOST"
    return
  fi
  local iface
  iface=$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')
  if [[ -n "$iface" ]]; then
    local ip
    ip=$(ipconfig getifaddr "$iface" 2>/dev/null || true)
    if [[ -n "$ip" ]]; then
      echo "$ip"
      return
    fi
  fi
  for iface in en0 en1; do
    local ip
    ip=$(ipconfig getifaddr "$iface" 2>/dev/null || true)
    if [[ -n "$ip" ]]; then
      echo "$ip"
      return
    fi
  done
  echo ""
}

detect_connected_iphone() {
  local json_tmp="/tmp/leash-devicectl-$$.json"
  xcrun devicectl list devices --json-output "$json_tmp" >/dev/null 2>&1 || { rm -f "$json_tmp"; return; }
  python3 - "$json_tmp" "$DEVICE_UDID" << 'PY'
import json, sys
path, preferred = sys.argv[1], sys.argv[2]
try:
    data = json.load(open(path))
except Exception:
    sys.exit(0)
devices = data.get("result", {}).get("devices", [])
candidates = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    if hw.get("platform") != "iOS" or hw.get("reality") != "physical":
        continue
    if hw.get("deviceType") != "iPhone":
        continue
    tunnel = conn.get("tunnelState") or ""
    transport = conn.get("transportType") or ""
    pairing = conn.get("pairingState") or ""
    udid = hw.get("udid") or ""
    if not udid:
        continue
    # devicectl reports tunnelState == "unavailable" (and no transportType) when the phone is not reachable
    if pairing == "paired" and (tunnel not in ("unavailable", "") or bool(transport)):
        candidates.append(udid)
if preferred and preferred in candidates:
    print(preferred)
elif candidates:
    print(candidates[0])
PY
  rm -f "$json_tmp"
}

echo "[1/3] Starting replay-only fake bridge..."
BIND_HOST="127.0.0.1"
if [[ "$RUN_IPHONE" -eq 1 ]]; then
  BIND_HOST="0.0.0.0"
fi
node "$FAKE_BRIDGE" --host "$BIND_HOST" --port 0 --token "$TOKEN" > "$BRIDGE_LOG" 2>&1 &
BRIDGE_PID=$!

for _ in {1..50}; do
  if grep -q "^READY " "$BRIDGE_LOG" 2>/dev/null; then
    break
  fi
  sleep 0.1
done

if ! grep -q "^READY " "$BRIDGE_LOG" 2>/dev/null; then
  echo "Fake bridge failed to start:" >&2
  cat "$BRIDGE_LOG" >&2 || true
  exit 1
fi

PORT=$(sed -n 's/^READY .*port=\([0-9]*\).*/\1/p' "$BRIDGE_LOG")
echo "Fake bridge ready on ${BIND_HOST}:${PORT}"

if [[ "$RUN_MAC" -eq 1 ]]; then
  echo ""
  echo "[2/3] Running macOS logic, invariant, crash regression, and fake-bridge replay tests (LeashMacTests)..."
  TEST_RUNNER_LEASH_FAKE_BRIDGE_HOST="127.0.0.1" \
  TEST_RUNNER_LEASH_FAKE_BRIDGE_PORT="$PORT" \
  TEST_RUNNER_LEASH_FAKE_BRIDGE_TOKEN="$TOKEN" \
  TEST_RUNNER_LEASH_FAIL_ON_KNOWN_BUGS="$STRICT_BUGS" \
  xcodebuild test \
    -project "$PROJECT" \
    -scheme LeashMac \
    -configuration Debug \
    -destination 'platform=macOS' \
    -derivedDataPath "$DD_MAC" \
    CODE_SIGNING_ALLOWED=NO
fi

if [[ "$RUN_IPHONE" -eq 1 ]]; then
  echo ""
  echo "[3/3] Running physical iPhone smoke test (LeashUITests)..."
  CONNECTED_UDID=$(detect_connected_iphone)
  if [[ -z "$CONNECTED_UDID" ]]; then
    echo "ERROR: No connected/unlocked physical iPhone found via devicectl." >&2
    echo "Plug in and unlock your iPhone (or run with --mac-only to run only macOS tests)." >&2
    xcrun devicectl list devices 2>&1 || true
    exit 1
  fi
  LAN_IP=$(detect_lan_ip)
  if [[ -z "$LAN_IP" ]]; then
    echo "ERROR: Could not detect Mac LAN IP for iPhone to reach fake bridge. Pass --host <LAN_IP>." >&2
    exit 1
  fi
  echo "Using iPhone UDID=${CONNECTED_UDID}, fake bridge at ws://${LAN_IP}:${PORT}/ws"
  TEST_RUNNER_LEASH_FAKE_BRIDGE_HOST="$LAN_IP" \
  TEST_RUNNER_LEASH_FAKE_BRIDGE_PORT="$PORT" \
  TEST_RUNNER_LEASH_FAKE_BRIDGE_TOKEN="$TOKEN" \
  xcodebuild test \
    -project "$PROJECT" \
    -scheme Leash \
    -configuration Debug \
    -destination "platform=iOS,id=${CONNECTED_UDID}" \
    -derivedDataPath "$DD_IOS" \
    -only-testing:LeashUITests/LeashSmokeUITests/testLaunchOpenChatSendMessageReceiveReply \
    -allowProvisioningUpdates
fi

echo ""
echo "=== All requested Apple tests finished cleanly ==="
