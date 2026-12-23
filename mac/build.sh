#!/bin/bash
# Mac uygulamasını derler: mac/build/Ekran Geçişi.app
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Ekran Geçişi.app"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.wintomac</string>
<key>CFBundleName</key><string>Ekran Geçişi</string>
<key>CFBundleExecutable</key><string>wintomac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Klavye ve mouse'u Windows bilgisayarına aktarmak için.</string>
</dict></plist>
P
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -import-objc-header Bridge.h main.swift Link.swift Capture.swift \
  -framework AppKit -framework IOKit -framework ServiceManagement -framework CoreDisplay -framework Carbon -framework Network \
  -o "$APP/Contents/MacOS/wintomac"
codesign --force --sign - "$APP"
echo "Hazır: $PWD/$APP"
