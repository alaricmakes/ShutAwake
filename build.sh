#!/bin/zsh
set -euo pipefail

# The folder this script is in, so the project can live anywhere.
PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="ShutAwake"
BUNDLE_ID="io.github.alaricmakes.ShutAwake"
BUILD_DIR="$PROJECT_DIR/build"
LOG="$PROJECT_DIR/build.log"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
INSTALL_PATH="/Applications/${APP_NAME}.app"

# Keep a copy of everything in build.log, to help when something fails.
exec > >(/usr/bin/tee "$LOG") 2>&1
echo "== $(date '+%Y-%m-%d %H:%M:%S')"

rm -rf "$BUILD_DIR"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "[1/5] Generating AppIcon.icns..."
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"
cp "$PROJECT_DIR/AppIcon.png" "$BUILD_DIR/icon_1024.png"

for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$BUILD_DIR/icon_1024.png" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
  double=$((sz * 2))
  sips -z $double $double "$BUILD_DIR/icon_1024.png" --out "$ICONSET_DIR/icon_${sz}x${sz}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "[2/5] Writing Info.plist..."
cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>ShutAwake</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.7.3</string>
    <key>CFBundleVersion</key>
    <string>22</string>
    <key>LSHasLocalizedDisplayName</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# The bundle is ShutAwake.app everywhere; Finder shows the Chinese name on Chinese systems.
write_app_name() {
  mkdir -p "$APP_BUNDLE/Contents/Resources/$1.lproj"
  printf 'CFBundleDisplayName = "%s";\nCFBundleName = "%s";\n' "$2" "$2" \
    > "$APP_BUNDLE/Contents/Resources/$1.lproj/InfoPlist.strings"
}
write_app_name en "ShutAwake"
write_app_name zh-Hans "防休眠开关"
write_app_name zh-Hant "防睡眠開關"
for lang in es ja ko; do write_app_name $lang "ShutAwake"; done

# Interface texts, one JSON file per language. A broken file stops the build.
mkdir -p "$APP_BUNDLE/Contents/Resources/Strings"
for file in "$PROJECT_DIR"/Strings/*.json; do
  plutil -convert json -o /dev/null "$file"
  cp "$file" "$APP_BUNDLE/Contents/Resources/Strings/"
done

echo "[3/5] Compiling C hardware bridge & Swift binary (arm64)..."
clang -c -O2 \
  -target arm64-apple-macos14.0 \
  "$PROJECT_DIR/HardwareBridge.c" \
  -o "$BUILD_DIR/HardwareBridge.o"

swiftc -O -parse-as-library \
  -target arm64-apple-macos14.0 \
  -import-objc-header "$PROJECT_DIR/HardwareBridge.h" \
  -framework Cocoa \
  -framework SwiftUI \
  -framework ServiceManagement \
  -framework IOKit \
  -framework LocalAuthentication \
  -framework UserNotifications \
  "$PROJECT_DIR/ShutAwake.swift" \
  "$BUILD_DIR/HardwareBridge.o" \
  -o "$APP_BUNDLE/Contents/MacOS/ShutAwake"

echo "[4/5] Ad-hoc signing app bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "[5/5] Installing to /Applications..."
# Copy and verify first; the installed app is only touched once the new copy is known good.
STAGING_DIR="$(mktemp -d "${INSTALL_PATH:h}/.ShutAwake-install.XXXXXX")"
NEW_APP="$STAGING_DIR/new/${APP_NAME}.app"
OLD_APP="$STAGING_DIR/old/${APP_NAME}.app"

cleanup_install() {
  # Put the previous version back if the swap did not finish.
  if [[ -d "$OLD_APP" && ! -d "$INSTALL_PATH" ]]; then
    mv "$OLD_APP" "$INSTALL_PATH" || { echo "Previous version kept at: $OLD_APP" >&2; return; }
    echo "Install failed; previous version restored." >&2
  fi
  rm -rf "$STAGING_DIR"
}
trap cleanup_install EXIT

mkdir -p "$STAGING_DIR/new" "$STAGING_DIR/old"
cp -R "$APP_BUNDLE" "$NEW_APP"
codesign --verify --strict "$NEW_APP"

pkill -x ShutAwake 2>/dev/null || true
for _ in {1..50}; do
  pgrep -x ShutAwake >/dev/null || break
  sleep 0.1
done

if [[ -d "$INSTALL_PATH" ]]; then mv "$INSTALL_PATH" "$OLD_APP"; fi
mv "$NEW_APP" "$INSTALL_PATH"

echo "Build and installation complete!"
ls -ld "$INSTALL_PATH"
open "$INSTALL_PATH"
