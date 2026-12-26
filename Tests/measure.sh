#!/bin/bash
# Launch one optimized test copy per scenario, with one foreground panel at a time.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
dir=$(mktemp -d build/measure.XXXXXXXX)
echo "Logs in $dir"
sed 's/^app.run()$/Measure.start(); app.run()/' Sources/main.swift > "$dir/main.swift"
grep -q '^Measure.start()' "$dir/main.swift"
sources=()
for file in Sources/*.swift; do
    if [[ "$file" != Sources/main.swift ]]; then sources+=("$file"); fi
done
swiftc -O -target "$(uname -m)-apple-macos14.0" "${sources[@]}" "$dir/main.swift" Tests/Measure.swift -o "$dir/Minimix"
measure_group() {
    local pids=() name app info pid
    for name in "$@"; do
        app="$dir/$name.app"
        mkdir -p "$app/Contents/MacOS"
        info="$app/Contents/Info.plist"
        cp Resources/Info.plist "$info"
        plutil -replace CFBundleIdentifier -string "local.minimix.measure.$(uuidgen)" "$info"
        cp "$dir/Minimix" "$app/Contents/MacOS/Minimix"
        codesign --force --sign - "$app"
        "$app/Contents/MacOS/Minimix" --background "$name" >"$dir/$name.log" 2>&1 &
        pids+=($!)
    done
    for pid in "${pids[@]}"; do wait "$pid"; done
    for name in "$@"; do cat "$dir/$name.log"; done
}
if [[ $# -eq 1 && $1 == menu-cycle ]]; then
    # Keep the cold run free from activity caused by opening the other windows.
    measure_group cpu1
    measure_group warmCPU1
elif [[ $# -gt 0 ]]; then
    measure_group "$@"
else
    measure_group dashboard idle input clock seconds
    measure_group power cpu1 cpu3
    measure_group devices all3
    measure_group monitor all30
    measure_group closed
fi
for log in "$dir"/*.log; do grep -q ' PASS ' "$log" || exit 1; done
