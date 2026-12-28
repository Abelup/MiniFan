#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"
APP="$BUILD/MiniFan.app"
HELPER_BIN="$BUILD/minifan-helper"
SDK="$(xcrun --show-sdk-path)"

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "[1/3] Compiling minifan-helper (arm64)..."
swiftc -O -swift-version 5 \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  -framework Foundation \
  -framework IOKit \
  "$ROOT/Sources/Shared/SMCClient.swift" \
  "$ROOT/Sources/Shared/Protocol.swift" \
  "$ROOT/Sources/Helper/main.swift" \
  -o "$HELPER_BIN"

echo "[2/3] Compiling MiniFan.app (arm64)..."
swiftc -O -swift-version 5 \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  -framework AppKit \
  -framework Foundation \
  -framework IOKit \
  "$ROOT/Sources/Shared/SMCClient.swift" \
  "$ROOT/Sources/Shared/Protocol.swift" \
  "$ROOT/Sources/App/ConflictDetector.swift" \
  "$ROOT/Sources/App/ThermalEngine.swift" \
  "$ROOT/Sources/App/HelperClient.swift" \
  "$ROOT/Sources/App/StatusView.swift" \
  "$ROOT/Sources/App/main.swift" \
  -o "$APP/Contents/MacOS/MiniFan"

install -m 644 "$ROOT/Resources/MiniFan.icns" "$APP/Contents/Resources/MiniFan.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>MiniFan</string>
  <key>CFBundleIdentifier</key>
  <string>local.minifan.app</string>
  <key>CFBundleName</key>
  <string>MiniFan</string>
  <key>CFBundleDisplayName</key>
  <string>MiniFan</string>
  <key>CFBundleIconFile</key>
  <string>MiniFan.icns</string>
  <key>CFBundleShortVersionString</key>
  <string>2.0.0</string>
  <key>CFBundleVersion</key>
  <string>201</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

echo "[3/3] Ad-hoc signing binaries..."
codesign --force --sign - "$HELPER_BIN"
codesign --force --deep --sign - "$APP"

echo "Build complete:"
echo "  Helper: $HELPER_BIN"
echo "  App:    $APP"
