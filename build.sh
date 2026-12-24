#!/bin/bash
# Builds "build/Mac Hub.app" and dist/MacHub-<version>.dmg (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacHub"
VERSION=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
# Assembled outside Desktop: iCloud/Finder re-add metadata there, and codesign refuses it.
WORK=$(mktemp -d)
APP="$WORK/Mac Hub.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacHub"
strip -x "$APP/Contents/MacOS/MacHub"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png Resources/clearurls-rules.json "$APP/Contents/Resources/"
cp -R Resources/Licenses "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/Licenses/Apache-2.0.txt"
xattr -cr "$APP"
# A fixed designated requirement keeps the privacy permissions across rebuilds.
# The hardened runtime keeps other programs from loading code into Mac Hub. Without its entitlements, macOS would refuse the microphone, camera and Finder.
codesign --force --sign - --options runtime --entitlements Resources/MacHub.entitlements -r='designated => identifier "local.machub"' "$APP"
mkdir -p build dist
rm -rf "build/Mac Hub.app"; ditto --noextattr --norsrc "$APP" "build/Mac Hub.app"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
rm -f "dist/MacHub-$VERSION.dmg"
hdiutil create -volname "Mac Hub" -srcfolder "$STAGE" -format UDZO "dist/MacHub-$VERSION.dmg" >/dev/null
echo "Built build/Mac Hub.app and dist/MacHub-$VERSION.dmg"
