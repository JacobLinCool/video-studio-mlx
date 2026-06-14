#!/usr/bin/env bash
# Build Video Studio MLX as a regular macOS .app bundle.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-debug}"
APP_NAME="Video Studio MLX"
BUNDLE_ID="cool.jacoblin.VideoStudioMLX"
SWIFT_DIR="$ROOT/swift"
DIST_DIR="$ROOT/dist"
APP_DIR="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
EXECUTABLE="$SWIFT_DIR/.build/$CONFIG/video-studio-mlx"
SERVER_EXECUTABLE="$SWIFT_DIR/.build/$CONFIG/vsm-server"

"$ROOT/scripts/build-swift.sh" "$CONFIG"

rm -rf "$APP_DIR"
mkdir -p "$MACOS" "$RESOURCES"
cp "$EXECUTABLE" "$MACOS/$APP_NAME"
chmod +x "$MACOS/$APP_NAME"
cp "$SERVER_EXECUTABLE" "$MACOS/vsm-server"
chmod +x "$MACOS/vsm-server"

if [ -f "$SWIFT_DIR/.build/$CONFIG/mlx.metallib" ]; then
    cp "$SWIFT_DIR/.build/$CONFIG/mlx.metallib" "$MACOS/mlx.metallib"
    cp "$SWIFT_DIR/.build/$CONFIG/mlx.metallib" "$RESOURCES/mlx.metallib"
fi

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>26.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

echo "App bundle: $APP_DIR"
