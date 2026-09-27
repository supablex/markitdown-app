#!/bin/zsh
# Kullanım: ./build.sh          -> dist/MarkItDown.app
#           ./build.sh install  -> ayrıca /Applications içine kopyalar
set -e
cd "$(dirname "$0")"
APP="dist/MarkItDown.app"
rm -rf dist build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build
cp MarkItDown.swift build/
swiftc -O build/MarkItDown.swift -o "$APP/Contents/MacOS/MarkItDown" -framework Cocoa -framework UniformTypeIdentifiers -framework Vision -framework Carbon -framework ServiceManagement
cp Info.plist "$APP/Contents/Info.plist"
[[ -f AppIcon.icns ]] || swift Icon.swift
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp mdlatex.py "$APP/Contents/Resources/"
codesign --force --sign - "$APP" >/dev/null
if [[ "$1" == "install" ]]; then
	osascript -e 'tell application id "com.gurayyilmaz.markitdown" to quit' 2>/dev/null || true
	rm -rf /Applications/MarkItDown.app
	cp -R "$APP" /Applications/
	echo "Yüklendi: /Applications/MarkItDown.app"
fi
echo "Hazır: $APP"
