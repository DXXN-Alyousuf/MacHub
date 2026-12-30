#!/bin/bash
# Builds "build/Mac Hub.app" and dist/MacHub-<version>.dmg (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")"
[ ! -e "/Volumes/Mac Hub" ] || { echo "Eject the Mac Hub disk image first."; exit 1; }
tools/ffmpeg/build.sh
swift build -c release
BIN="$(swift build -c release --show-bin-path)/MacHub"
VERSION=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
# Assembled outside Desktop: iCloud/Finder re-add metadata there, and codesign refuses it.
WORK=$(mktemp -d)
APP="$WORK/Mac Hub.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacHub"
strip -x "$APP/Contents/MacOS/MacHub"
cp tools/ffmpeg/out/ffmpeg "$APP/Contents/Helpers/ffmpeg"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png Resources/clearurls-rules.json ROADMAP.md "$APP/Contents/Resources/"
cp -R Resources/Licenses "$APP/Contents/Resources/"
cp LICENSE "$APP/Contents/Resources/Licenses/Apache-2.0.txt"
xattr -cr "$APP"
codesign --force --sign - --options runtime --identifier local.machub.ffmpeg "$APP/Contents/Helpers/ffmpeg"
# A fixed designated requirement keeps the privacy permissions across rebuilds.
# The hardened runtime keeps other programs from loading code into Mac Hub. Without its entitlements, macOS would refuse the microphone, camera and Finder.
codesign --force --sign - --options runtime --entitlements Resources/MacHub.entitlements -r='designated => identifier "local.machub"' "$APP"
mkdir -p build dist
rm -rf "build/Mac Hub.app"; ditto --noextattr --norsrc "$APP" "build/Mac Hub.app"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"; ln -s /Applications "$STAGE/Applications"
# The install window (picture, icon places) is written into a writable image, which is then packed.
DISK="/Volumes/Mac Hub"
# macOS notes that image's path in the layout, so it is made in /tmp: the DMG is public.
IMAGE=$(mktemp -d /tmp/machub.XXXXXX)/window.dmg
hdiutil create -volname "Mac Hub" -srcfolder "$STAGE" -fs HFS+ -format UDRW -size 200m "$IMAGE" >/dev/null
trap 'hdiutil detach -force "$DISK" >/dev/null 2>&1 || true' EXIT      # never leave it mounted, whatever goes wrong
hdiutil attach -nobrowse -noautoopen "$IMAGE" >/dev/null
swift Resources/dmg-window.swift "$DISK" "$VERSION"
hdiutil detach "$DISK" >/dev/null
trap - EXIT
hdiutil convert "$IMAGE" -format UDZO -o "$IMAGE.packed.dmg" >/dev/null
mv -f "$IMAGE.packed.dmg" "dist/MacHub-$VERSION.dmg"      # only now replace an earlier build of the same version
rm -f "$IMAGE"      # 200 MB
echo "Built build/Mac Hub.app and dist/MacHub-$VERSION.dmg"
