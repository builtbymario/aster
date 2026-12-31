#!/usr/bin/env bash
# Tests the Mac layer and then drives real apps on the runner's desktop, measuring as it goes.
# A commit whose title contains "Measure" runs the moving target for the full 60 seconds.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
export ASTER_SCOPE=mac NSUnbufferedIO=YES
swift test --filter AsterMacTests

work=${RUNNER_TEMP:-$(mktemp -d)}/estela; mkdir -p "$work/Banco.app/Contents/MacOS"
swiftc -O -swift-version 5 scripts/ci/estela/Banco.swift -o "$work/Banco.app/Contents/MacOS/Banco"
cat > "$work/Banco.app/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.aster.banco</string><key>CFBundleName</key><string>Banco</string><key>CFBundleExecutable</key><string>Banco</string><key>CFBundlePackageType</key><string>APPL</string><key>NSHighResolutionCapable</key><true/></dict></plist>
P
codesign -s - --force "$work/Banco.app"
cp scripts/ci/estela/pagina.html "$work/"
case "$(git log -1 --format=%s)" in *Measure*) seconds=60 ;; *) seconds=8 ;; esac
status=0
ASTER_LIVE=1 ASTER_LIVE_WORK="$work" ASTER_LIVE_SECONDS=$seconds swift test --skip-build --filter EstelaLive || status=$?
for shot in "$work"/shots/*.jpg; do [ -e "$shot" ] && { echo "SHOT-BEGIN $(basename "$shot" .jpg)"; base64 < "$shot" | fold -w 4000; echo "SHOT-END"; }; done
[ -f "$work/results.md" ] && cat "$work/results.md"
exit $status
