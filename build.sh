#!/bin/sh
# Builds KeepUp.app with the Command Line Tools only (no Xcode needed).
set -e
cd "$(dirname "$0")"
rm -rf KeepUp.app
mkdir -p KeepUp.app/Contents/MacOS
cp Info.plist KeepUp.app/Contents/
swiftc -O -target "$(uname -m)-apple-macos13.0" -I Sources/CPrivate Sources/KeepUp/*.swift -o KeepUp.app/Contents/MacOS/KeepUp
mkdir -p KeepUp.app/Contents/Frameworks
# perl loads this one and runs as arm64e on Apple silicon.
clang -dynamiclib -fobjc-arc -O2 -fvisibility=hidden -arch arm64 -arch arm64e -arch x86_64 -mmacosx-version-min=13.0 -framework Foundation Sources/MediaBridge/bridge.m -o KeepUp.app/Contents/Frameworks/MediaBridge.dylib
codesign --force --sign - KeepUp.app/Contents/Frameworks/MediaBridge.dylib
codesign --force --sign - KeepUp.app
