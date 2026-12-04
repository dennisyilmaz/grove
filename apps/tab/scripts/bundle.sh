#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
app=.build/Grove.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/GroveTab "$app/Contents/MacOS/Grove"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Grove</string>
  <key>CFBundleIdentifier</key><string>dev.grove.tab</string>
  <key>CFBundleName</key><string>Grove</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Grove types your messages into the terminal an agent is running in, and brings that terminal forward.</string>
</dict>
</plist>
PLIST
identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
codesign --force --sign "${identity:--}" "$app"
if [[ "${1:-}" == "--install" ]]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Grove.app"
  cp -R "$app" "$HOME/Applications/Grove.app"
  app="$HOME/Applications/Grove.app"
  node scripts/install-hooks.mjs "$app/Contents/MacOS/Grove"
  echo "$app"
else
  echo "$PWD/$app"
fi
