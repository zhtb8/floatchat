#!/bin/bash
# Build FloatChat.app into ~/Applications and sign ad hoc.
set -e
APP=~/Applications/FloatChat.app
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/FloatChat" "$(dirname "$0")/main.swift"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>FloatChat</string>
<key>CFBundleIdentifier</key><string>local.floatchat</string>
<key>CFBundleExecutable</key><string>FloatChat</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
echo "Built $APP"
