#!/bin/bash
# Only package the isolated output of bash build.sh --release.
set -euo pipefail
cd "$(dirname "$0")"
app="$PWD/build/release/Minimix.app"
if [[ -L build/release || -L "$app" || ! -x "$app/Contents/MacOS/Minimix" ]]; then
    echo "未找到独立发布包，请先运行 bash build.sh --release。" >&2
    exit 1
fi
version=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
test "$version" = "$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")"
codesign --verify --strict --deep "$app"
signature=$(codesign -dv --verbose=4 "$app" 2>&1)
if ! grep -qx 'Signature=adhoc' <<< "$signature"; then
    echo "当前发布流程仅打包临时签名版本，请先用 bash build.sh --release 构建发布包。" >&2
    exit 1
fi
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
