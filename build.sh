#!/bin/sh
# Builds KeepUp.app with the Command Line Tools only (no Xcode needed).
set -e
cd "$(dirname "$0")"
rm -rf KeepUp.app
mkdir -p KeepUp.app/Contents/MacOS
cp Info.plist KeepUp.app/Contents/
swiftc -O -target "$(uname -m)-apple-macos13.0" -I Sources/CPrivate Sources/KeepUp/*.swift -o KeepUp.app/Contents/MacOS/KeepUp
codesign --force --sign - KeepUp.app
