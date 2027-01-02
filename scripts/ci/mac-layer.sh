#!/usr/bin/env bash
# Tests the Mac layer and then drives real apps on the runner's desktop, measuring as it goes.
# A commit whose title contains "Measure" runs the moving target for the full 60 seconds.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
export ASTER_SCOPE=mac NSUnbufferedIO=YES

# Runs a command with a time limit. A test that hangs says where instead of holding the runner.
limited() {
  local seconds=$1 command guard status=0; shift
  "$@" & command=$!
  ( sleep "$seconds" || exit 0; echo "error: still running after $seconds s: $*"
    for process in $(pgrep -f 'swiftpm-testing-helper|xctest'); do sample "$process" 1 -mayDie 2>/dev/null | sed -n '/Call graph/,/Total number/p' | grep -E 'Thread_|Aster' | cut -c1-200 | head -120; done
    pkill -f 'swiftpm-testing-helper|xctest'; kill "$command" ) 2>/dev/null & guard=$!
  wait "$command" || status=$?
  # Waiting for it keeps the shell's "Terminated" out of the pictures printed later.
  pkill -P "$guard" 2>/dev/null || true; wait "$guard" 2>/dev/null || true
  return $status
}
swift build --build-tests 2>&1 | grep -vE '^\[[0-9]+/[0-9]+\]'
unit=0; limited 150 swift test --skip-build --filter AsterMacTests || unit=$?

work=${RUNNER_TEMP:-$(mktemp -d)}/estela; mkdir -p "$work/Banco.app/Contents/MacOS"
swiftc -O -swift-version 5 scripts/ci/estela/Banco.swift -o "$work/Banco.app/Contents/MacOS/Banco"
cat > "$work/Banco.app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.aster.banco</string><key>CFBundleName</key><string>Banco</string><key>CFBundleExecutable</key><string>Banco</string><key>CFBundlePackageType</key><string>APPL</string><key>NSHighResolutionCapable</key><true/></dict></plist>
P
codesign -s - --force "$work/Banco.app"
cp scripts/ci/estela/*.html "$work/"
case "$(git log -1 --format=%s)" in *Measure*) seconds=60 ;; *) seconds=8 ;; esac
status=0
ASTER_LIVE=1 ASTER_LIVE_WORK="$work" ASTER_LIVE_SECONDS=$seconds limited $((600 + 2 * seconds)) swift test --skip-build --filter EstelaLive || status=$?
for shot in "$work"/shots/*.jpg; do [ -e "$shot" ] && { echo "SHOT-BEGIN $(basename "$shot" .jpg)"; base64 < "$shot" | fold -w 4000; echo "SHOT-END"; }; done
[ -f "$work/results.md" ] && cat "$work/results.md"
exit $((unit + status))
