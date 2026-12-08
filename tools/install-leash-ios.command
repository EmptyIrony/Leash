#!/bin/zsh
set -euo pipefail

# Signing identity, profile, device and team live in a git-ignored file next to this script
# (or at $LEASH_INSTALL_ENV): LEASH_PROFILE, LEASH_SIGN_ID, LEASH_DEVICE, LEASH_TEAM_ID, LEASH_APP_ID,
# and LEASH_REPO when the script runs from outside the repo.
ENV_FILE="${LEASH_INSTALL_ENV:-${0:A:h}/install-leash-ios.local.env}"
if [[ -f "$ENV_FILE" ]]; then
  source "$ENV_FILE"
fi

if [[ -d "${0:A:h}/../ios/Leash.xcodeproj" ]]; then
  REPO_DIR="${0:A:h:h}"
else
  REPO_DIR="${LEASH_REPO:?set LEASH_REPO in $ENV_FILE}"
fi

PROJECT="$REPO_DIR/ios/Leash.xcodeproj"
DD="/tmp/leash-reinstall-dd"
APP="$DD/Build/Products/Release-iphoneos/Leash.app"
PROFILE="${LEASH_PROFILE:?set LEASH_PROFILE in $ENV_FILE}"
SIGN_ID="${LEASH_SIGN_ID:?set LEASH_SIGN_ID in $ENV_FILE}"
DEVICE="${LEASH_DEVICE:?set LEASH_DEVICE in $ENV_FILE}"
TEAM_ID="${LEASH_TEAM_ID:?set LEASH_TEAM_ID in $ENV_FILE}"
APP_ID="${LEASH_APP_ID:?set LEASH_APP_ID in $ENV_FILE}"
BUNDLE_ID="${LEASH_BUNDLE_ID:-dev.leash.personal}"
ENT="/tmp/leash-entitlements.plist"

cleanup() {
  local exit_code=$?
  rm -rf "$DD" "$ENT"
  echo ""
  if [[ $exit_code -eq 0 ]]; then
    echo "=== 完成：Leash ($BUNDLE_ID) 已安装到 iPhone ==="
  else
    echo "=== 失败（退出码 $exit_code），请检查上方报错信息 ==="
  fi
  echo ""
  read -k 1 "?按任意键关闭窗口..."
  echo ""
}
trap cleanup EXIT

if [[ ! -d "$PROJECT" ]]; then
  echo "找不到工程目录: $PROJECT"
  exit 1
fi

if [[ ! -f "$PROFILE" ]]; then
  echo "找不到描述文件: $PROFILE"
  exit 1
fi

echo "[1/3] 编译 Release 版 Leash..."
xcodebuild -project "$PROJECT" \
  -scheme Leash \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DD" \
  CODE_SIGNING_ALLOWED=NO \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" \
  build

echo ""
echo "[2/3] 写入一年期描述文件并签名..."
cp "$PROFILE" "$APP/embedded.mobileprovision"

cat > "$ENT" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>application-identifier</key>
	<string>$APP_ID</string>
	<key>com.apple.developer.team-identifier</key>
	<string>$TEAM_ID</string>
	<key>get-task-allow</key>
	<false/>
	<key>keychain-access-groups</key>
	<array>
		<string>$TEAM_ID.*</string>
	</array>
</dict>
</plist>
EOF

if [[ -d "$APP/Frameworks" ]]; then
  for fw in "$APP/Frameworks/"*(N); do
    /usr/bin/codesign --force --sign "$SIGN_ID" --timestamp=none "$fw"
  done
fi

/usr/bin/codesign --force --sign "$SIGN_ID" \
  --entitlements "$ENT" \
  --timestamp=none \
  --generate-entitlement-der \
  "$APP"

echo ""
echo "[3/3] 安装到 iPhone ($DEVICE)..."
xcrun devicectl device install app --device "$DEVICE" "$APP"
