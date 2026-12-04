#!/bin/zsh
# Builds a signed, universal Grove.app in .build. --install copies it to ~/Applications and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
version=${GROVE_VERSION:-0.1.0}
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)
flags=(-c release --arch arm64 --arch x86_64)
swift build $flags
bin=$(swift build $flags --show-bin-path)
app=.build/Grove.app
rm -rf "$app" .build/Grove.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/GroveTab" "$app/Contents/MacOS/Grove"
"$bin/GroveTab" --icon .build/Grove.iconset
iconutil -c icns .build/Grove.iconset -o "$app/Contents/Resources/Grove.icns"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Grove</string>
  <key>CFBundleIdentifier</key><string>dev.grove.tab</string>
  <key>CFBundleName</key><string>Grove</string>
  <key>CFBundleDisplayName</key><string>Grove</string>
  <key>CFBundleIconFile</key><string>Grove</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHumanReadableCopyright</key><string>Grove</string>
  <key>NSAppleEventsUsageDescription</key><string>Grove types your messages into the terminal an agent is running in, and brings that terminal forward.</string>
</dict>
</plist>
PLIST
identity=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')
if [[ -n "$identity" ]]; then
  # Apple's timestamp server drops requests now and then; a retry is enough.
  for attempt in 1 2 3 4 5; do
    codesign --force --options runtime --timestamp --entitlements scripts/Grove.entitlements --sign "$identity" "$app" && break
    (( attempt == 5 )) && exit 1
    echo "Signing failed, retrying in $((attempt * 3)) s"
    sleep $((attempt * 3))
  done
else
  codesign --force --sign - "$app"
fi
if [[ "${1:-}" == "--install" ]]; then
  pkill -f "Grove.app/Contents/MacOS/Grove" || true
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Grove.app"
  cp -R "$app" "$HOME/Applications/Grove.app"
  open "$HOME/Applications/Grove.app"
  echo "$HOME/Applications/Grove.app"
else
  echo "$PWD/$app"
fi
