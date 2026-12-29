#!/bin/bash
# Runs all checks on a simulated controller. Never opens a USB device.
# Optional arguments: a private memory copy of a real controller with stock 5.4.4, then a private
# folder with the receiver firmware files. Without that folder the receiver is not simulated.
set -euo pipefail
cd "$(dirname "$0")"
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
sources=()
copy=(); [ -z "${1:-}" ] || copy=("$1")
for file in Sources/*.swift Sources/Dongle/*.swift; do [ "$file" = Sources/App.swift ] || sources+=("$file"); done
xcrun swiftc -module-cache-path "$out/cache" -parse-as-library -O "${sources[@]}" Tests/Tests.swift -o "$out/Tests" & first=$!
xcrun swiftc -module-cache-path "$out/cache-dongle" -parse-as-library -O "${sources[@]}" Tests/Dongle/*.swift -o "$out/Dongle" & second=$!
wait "$first"; wait "$second"
[ -z "${2:-}" ] || export RETAIL="$2/G7Pro-2.44.ufw"
jobs=()
for part in window beside xbox360 any-choices any-cuts; do [ "$part" != window ] && [ -z "${2:-}" ] || { "$out/Dongle" "${2:-}" "$part" & jobs+=($!); }; done
for part in 0 1 2 3 4 5; do "$out/Tests" "$part" 6 ${copy[@]+"${copy[@]}"} & jobs+=($!); done
failed=0
for job in "${jobs[@]}"; do wait "$job" || failed=1; done
[ "$failed" = 0 ] || { echo "FAILED"; exit 1; }
echo "All checks passed"
