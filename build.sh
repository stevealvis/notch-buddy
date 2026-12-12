#!/bin/zsh
# Builds Notch Buddy.app.   Usage:  ./build.sh          (build only)
#                                    ./build.sh install  (build, copy to /Applications, launch)
set -e
cd "$(dirname "$0")"

APP="build/Notch Buddy.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Workaround for a Command Line Tools bug ("redefinition of module SwiftBridging"):
# hide the duplicate module map from the compiler via a VFS overlay (no sudo needed).
FIX=()
CLT_SWIFT=/Library/Developer/CommandLineTools/usr/include/swift
if [[ -f $CLT_SWIFT/module.modulemap && -f $CLT_SWIFT/bridging.modulemap ]]; then
  mkdir -p .buildfix
  : > .buildfix/empty.modulemap
  print -r -- "{ \"version\": 0, \"case-sensitive\": \"false\", \"roots\": [ { \"type\": \"directory\", \"name\": \"$CLT_SWIFT\", \"contents\": [ { \"type\": \"file\", \"name\": \"module.modulemap\", \"external-contents\": \"$PWD/.buildfix/empty.modulemap\" } ] } ] }" > .buildfix/overlay.yaml
  FIX=(-vfsoverlay "$PWD/.buildfix/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$PWD/.buildfix/overlay.yaml")
fi

echo "▶ Compiling…"
swiftc "${FIX[@]}" -O -swift-version 5 -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework Carbon -framework AVFoundation -framework ServiceManagement -framework Vision -framework CoreMedia \
  Sources/*.swift -o "$APP/Contents/MacOS/NotchBuddy"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Notch Buddy</string>
  <key>CFBundleDisplayName</key><string>Notch Buddy</string>
  <key>CFBundleIdentifier</key><string>local.notchbuddy.app</string>
  <key>CFBundleExecutable</key><string>NotchBuddy</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSCameraUsageDescription</key><string>Buddy watches for hand gestures (wave, thumbs up, palm) only while Hand Gestures is switched on. Video is processed on-device and never saved.</string>
  <key>NSAppleEventsUsageDescription</key><string>Buddy controls apps like Music, Spotify and System Events when you ask it to.</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null
echo "✅ Built: $APP"

if [[ "$1" == "install" ]]; then
  pkill -x NotchBuddy 2>/dev/null || true
  rm -rf "/Applications/Notch Buddy.app"
  cp -R "$APP" /Applications/
  open "/Applications/Notch Buddy.app"
  echo "🚀 Installed to /Applications and launched."
fi
