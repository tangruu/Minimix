#!/bin/bash
# Run from a logged-in macOS desktop. This opens and closes test windows.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
dir=$(mktemp -d build/tests.XXXXXXXX)
app="$dir/MinimixTests.app"
mkdir -p "$app/Contents/MacOS"
info="$app/Contents/Info.plist"
cp Resources/Info.plist "$info"
plutil -replace CFBundleExecutable -string MinimixTests "$info"
plutil -replace CFBundleIdentifier -string "local.minimix.tests.$(uuidgen)" "$info"
plutil -replace CFBundleVersion -string "$(date +%Y%m%d.%H%M)" "$info"
# Install the tests immediately before the normal AppKit event loop.
sed 's/^app.run()$/Regression.start(); app.run()/' Sources/main.swift > "$dir/main.swift"
grep -q '^Regression.start()' "$dir/main.swift"
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/main.swift ]]; then sources+=("$file"); fi
done
swiftc -O -target "$(uname -m)-apple-macos14.0" "${sources[@]}" "$dir/main.swift" Tests/Regression.swift -o "$app/Contents/MacOS/MinimixTests"
codesign --force --sign - "$app"
"$app/Contents/MacOS/MinimixTests"
