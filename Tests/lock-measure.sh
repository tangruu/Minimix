#!/bin/bash
# Run from an unlocked session. Pass "real" to wait for a manual lock after READY.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-simulate}
[[ "$mode" == simulate || "$mode" == real ]] || exit 2
mkdir -p build
dir=$(mktemp -d build/lock.XXXXXXXX)
app="$dir/Minimix.app"
mkdir -p "$app/Contents/MacOS"
cp Resources/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string "local.minimix.measure.$(uuidgen)" "$app/Contents/Info.plist"
sed 's/^app.run()$/LockMeasure.start(); app.run()/' Sources/main.swift > "$dir/main.swift"
grep -q '^LockMeasure.start()' "$dir/main.swift"
files=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/main.swift ]]; then files+=("$file"); fi
done
flags=(-O)
if [[ ! -e Sources/SessionActivity.swift ]]; then flags+=(-D LOCK_BASELINE); fi
swiftc "${flags[@]}" -target "$(uname -m)-apple-macos14.0" "${files[@]}" "$dir/main.swift" Tests/{Measure,LockMeasure}.swift -o "$app/Contents/MacOS/Minimix"
codesign --force --sign - "$app"
echo "Test app $app"
"$app/Contents/MacOS/Minimix" --background "$mode" | tee "$dir/result.log"
grep -q 'LOCK TEST PASS' "$dir/result.log"
