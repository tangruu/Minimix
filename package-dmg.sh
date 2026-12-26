#!/bin/bash
# Package the signed output of bash build.sh without modifying an installed app.
set -euo pipefail
cd "$(dirname "$0")"
app="$PWD/build/Minimix.app"
version=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
test "$version" = "$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"
codesign --verify --strict --deep "$app"
"$app/Contents/MacOS/Minimix" --check

work=$(mktemp -d "$PWD/build/dmg.XXXXXXXX")
image="$work/Minimix-$version.dmg"
mount="$work/mount"
mkdir "$work/stage" "$mount"
ditto --norsrc --noextattr --noqtn "$app" "$work/stage/Minimix.app"
ln -s /Applications "$work/stage/Applications"
hdiutil create -volname Minimix -fs HFS+ -srcfolder "$work/stage" -format UDZO "$image"
hdiutil verify "$image"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mount" "$image"
trap 'hdiutil detach "$mount"' EXIT
test "$(readlink "$mount/Applications")" = /Applications
diff -qr "$app" "$mount/Minimix.app"
codesign --verify --deep --strict --verbose=2 "$mount/Minimix.app"
"$mount/Minimix.app/Contents/MacOS/Minimix" --check
hdiutil detach "$mount"
trap - EXIT
mv "$image" "build/Minimix-$version.dmg"
shasum -a 256 "build/Minimix-$version.dmg"
