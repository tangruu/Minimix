#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
dir=$(mktemp -d build/chip-leaks.XXXXXXXX)
swiftc -O -target "$(uname -m)-apple-macos14.0" Sources/LivePower.swift Sources/ChipPower.swift Tests/ChipPowerCycles.swift -o "$dir/ChipPowerCycles"
leaks -quiet --atExit -- "$dir/ChipPowerCycles" | tee "$dir/leaks.log"
grep -q '^PASS:' "$dir/leaks.log"
grep -q ' 0 leaks for 0 total leaked bytes' "$dir/leaks.log"
