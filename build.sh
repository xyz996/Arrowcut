#!/bin/zsh
# Builds Arrowcut.app next to this script. `./build.sh <folder>` builds it somewhere else.
set -e
VERSION=1.8.1
BUILD=10

cd "$(dirname "$0")"
APP="${1:-.}/Arrowcut.app"
mkdir -p .build

if ! swift build -c release > .build/log.txt 2>&1; then
    grep -E "error:" .build/log.txt | sort -u || tail -20 .build/log.txt
    echo "Build failed. The whole log is in .build/log.txt"
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Arrowcut" "$APP/Contents/MacOS/"
cp Resources/* "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>Arrowcut</string>
    <key>CFBundleExecutable</key><string>Arrowcut</string>
    <key>CFBundleIdentifier</key><string>local.arrowcut.app</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
codesign --force --sign - "$APP" 2>/dev/null
echo "Built $APP"
