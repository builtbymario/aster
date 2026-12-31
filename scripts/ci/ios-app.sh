#!/usr/bin/env bash
# CI for the iPhone app: translations, tests in the simulator, a release build and screenshots of the
# demo. Runs every stage even if one fails, so a single run says everything, and fails at the end.
set -uo pipefail
cd "$(dirname "$0")/../.."
failed=0 out=$PWD/dist/ios device="Aster CI"
project=(-project apps/ios/Aster.xcodeproj -scheme Aster -derivedDataPath "$out/build")
mkdir -p "$out/shots"
stage() { local name=$1 start=$SECONDS; shift; "$@" || { failed=1; echo "error: stage failed: $name"; }; echo "stage $name: $((SECONDS - start)) s"; }
quiet() { "$@" > "$out/log" 2>&1; local code=$?; grep -E 'error:|warning: .*\.swift|\.swift:[0-9]+.*warning:|✘|Test run|\*\* ' "$out/log" | sort -u | head -80; [ $code = 0 ] || tail -40 "$out/log"; return $code; }

translations() {
  python3 - <<'PY'
import glob, json, re, sys
table = json.load(open("apps/ios/App/Resources/en.json")); used = set()
for path in glob.glob("apps/ios/App/**/*.swift", recursive=True) + glob.glob("Sources/AsterMac/Services/Remote/Shared/*.swift"):
    text = open(path).read(); used |= set(re.findall(r'\bLF?\("([^"]*)"', text)) | set(re.findall(r'RemoteError\("([^"]*)"\)', text))
problems = [f"error: not translated: {k}" for k in sorted(used - set(table))] + [f"error: translation nobody uses: {k}" for k in sorted(set(table) - used)]
print("\n".join(problems)); sys.exit(bool(problems))
PY
}
simulator() {
  local kind runtime
  runtime=$(xcrun simctl list runtimes ios -j | python3 -c 'import json,sys; print([r["identifier"] for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"]][-1])')
  kind=$(xcrun simctl list runtimes ios -j | python3 -c 'import json,sys; r=[r for r in json.load(sys.stdin)["runtimes"] if r["isAvailable"]][-1]["supportedDeviceTypes"]; print(next((d["identifier"] for d in r if d["name"] in ("iPhone 17","iPhone 16")), r[0]["identifier"]))')
  echo "simulator $kind $runtime"
  id=$(xcrun simctl create "$device" "$kind" "$runtime") && xcrun simctl boot "$id" && xcrun simctl bootstatus "$id" > /dev/null
}
tests() { quiet xcodebuild "${project[@]}" -destination "id=$id" -parallel-testing-enabled NO test; }
# What people install: without the demo, for a real iPhone, not signed.
release() { quiet xcodebuild "${project[@]}" -configuration Release -destination generic/platform=iOS CODE_SIGNING_ALLOWED=NO build && ! grep -q 'MacBook de Ana' "$out/build/Build/Products/Release-iphoneos/Aster.app/Aster"; }
shot() {
  local name=$1 screen=$2 language=${3:-es}
  xcrun simctl launch --terminate-running-process "$id" com.aster.remote -demo "$screen" -AppleLanguages "($language)" -AppleLocale "${language}_ES" > /dev/null || return 1
  sleep 4
  xcrun simctl io "$id" screenshot --type=png "$out/shots/$name.png" 2> /dev/null
}
shots() {
  local app=$out/build/Build/Products/Debug-iphonesimulator/Aster.app
  xcrun simctl install "$id" "$app" || return 1
  xcrun simctl status_bar "$id" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
  # The first launch only warms the simulator.
  shot list list; shot list list
  for screen in pair confirm conversation running approval settings; do shot "$screen" "$screen"; done
  shot approval-en approval en
  xcrun simctl ui "$id" appearance dark
  shot list-dark list; shot conversation-dark conversation
  xcrun simctl ui "$id" appearance light; xcrun simctl ui "$id" content_size accessibility-large
  shot waiting-large waiting
  for file in "$out"/shots/*.png; do
    sips -s format jpeg -s formatOptions 70 -Z 1100 "$file" --out "$out/shot.jpg" > /dev/null
    echo "SHOT-BEGIN $(basename "$file" .png)"; base64 -i "$out/shot.jpg" | fold -w 4000; echo; echo SHOT-END
  done
}

stage translations translations
stage simulator simulator
stage tests tests
stage release release
[ -d "$out/build/Build/Products/Debug-iphonesimulator/Aster.app" ] && stage shots shots
xcrun simctl delete "$id" 2> /dev/null
exit $failed
