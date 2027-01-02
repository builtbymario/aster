#!/usr/bin/env bash
# CI for the app: tests, bundle, speed, screenshots and package. Runs every stage even if one
# fails, so a single run says everything, and fails at the end.
set -uo pipefail
cd "$(dirname "$0")/../.."
failed=0
stage() { local name=$1 start=$SECONDS; shift; "$@" || { failed=1; echo "error: stage failed: $name"; }; echo "stage $name: $((SECONDS - start)) s"; }

tests() { swift build --build-tests && swift test --skip-build --filter AsterAppTests; }

wait_window() { for _ in $(seq 40); do grep -q launch-to-window "$1" && return 0; sleep 0.5; done; echo "error: no window in 20 s"; cat "$1"; return 1; }
cpu_ms() { ps -o time= -p "$1" | awk -F'[:.]' '{ print ($1 * 60 + $2) * 1000 + $3 * 10 }'; }
# Five launches of an app, the slowest first: the first one of all only warms the file cache.
launches() {
  local name=$1 log=dist/launches.log pid times=""; shift
  for _ in 0 1 2 3 4 5; do
    "$@" 2> "$log" & pid=$!
    wait_window "$log" || { kill "$pid"; return 1; }
    times="$times $(awk '/launch-to-window-ms/ { print $2 }' "$log")"
    kill "$pid"; wait "$pid" 2>/dev/null
  done
  echo "$name launches-ms$(echo "$times" | tr ' ' '\n' | tail -n +3 | sort -rn | tr '\n' ' ' | sed 's/^/ /')"
}
# An empty app on the same Mac tells how much of the launch is macOS's.
empty() {
  local folder=dist/Empty.app/Contents
  mkdir -p "$folder/MacOS" && swiftc -O -parse-as-library scripts/ci/empty-app.swift -o "$folder/MacOS/Empty" || return 1
  printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.aster.empty</string><key>CFBundleExecutable</key><string>Empty</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$folder/Info.plist"
  launches empty-app "$folder/MacOS/Empty"
  launches aster-demo dist/Aster.app/Contents/MacOS/Aster --demo
}
measure() {
  local app=dist/Aster.app/Contents/MacOS/Aster log=dist/launch.log pid before after
  # The first launch only warms the file cache: what matters is the launch of every day.
  "$app" --demo 2> "$log" & pid=$!
  wait_window "$log"; kill "$pid"; wait "$pid" 2>/dev/null
  "$app" --demo 2> "$log" & pid=$!
  wait_window "$log" || { kill "$pid"; return 1; }
  grep launch-to-window "$log"
  sleep 5; before=$(cpu_ms "$pid"); sleep 10; after=$(cpu_ms "$pid")
  echo "idle-cpu-percent $(awk "BEGIN { print ($after - $before) / 100 }")"
  footprint "$pid" 2>/dev/null | grep -m1 -i 'footprint:' || ps -o rss= -p "$pid" | awk '{ print "rss-mb", $1 / 1024 }'
  kill "$pid"; wait "$pid" 2>/dev/null; return 0
}
# What an app without a window is waiting for.
why_stuck() {
  mkdir -p dist/shots; screencapture -x -t jpg "dist/shots/real-stuck.jpg"
  log show --last 1m --style compact --predicate 'subsystem == "com.aster.desktop"' | tail -20
  sample "$1" 2 -file dist/stuck.txt >/dev/null 2>&1; grep -nE "^ +[+!:| ]*[0-9]+ .*(Aster|Security|SecItem|Keychain|securityd|mach_msg)" dist/stuck.txt | cut -c1-200 | head -60
}
# The app as a person opens it the first time: its real modules on an empty workspace, and again after a hard stop.
real() {
  local app=dist/Aster.app/Contents/MacOS/Aster log=dist/real.log folder pid before after round
  folder=$(mktemp -d)
  for round in first second; do
    "$app" --measure --workspace "$folder" 2> "$log" & pid=$!
    wait_window "$log" || { why_stuck "$pid"; kill "$pid"; return 1; }
    echo "real-$round $(grep launch-to-window "$log")"
    sleep 6
    log show --last 30s --style compact --predicate 'subsystem == "com.aster.desktop" && category == "startup"' | sed -n 's/.*startup\] /  /p'
    if grep launch-failed "$log"; then kill "$pid"; return 1; fi
    mkdir -p dist/shots; screencapture -x -t jpg "dist/shots/real-$round.jpg" || echo "no screen capture here"
    before=$(cpu_ms "$pid"); sleep 10; after=$(cpu_ms "$pid")
    echo "real-$round idle-cpu-percent $(awk "BEGIN { print ($after - $before) / 100 }")"
    footprint "$pid" 2>/dev/null | grep -m1 -i 'footprint:'
    kill -0 "$pid" || { echo "error: the app ended by itself"; cat "$log"; return 1; }
    kill -9 "$pid"; wait "$pid" 2>/dev/null
  done
  find "$folder" -maxdepth 2 | sed "s#$folder##"
  [ -n "$(find "$folder" -name '*.sqlite' -size +0)" ] || { echo "error: the workspace was not saved"; return 1; }
}
# A company's invitation may be what opens Aster: the link has to survive the launch and bring a window.
link() {
  local log=$PWD/dist/link.log folder pid title
  folder=$(mktemp -d); : > "$log"
  open -n -a "$PWD/dist/Aster.app" --stderr "$log" "aster://activity" --args --workspace "$folder" --measure || return 1
  wait_window "$log" || { pid=$(pgrep -n -x Aster) && { why_stuck "$pid"; kill "$pid"; }; return 1; }
  pid=$(pgrep -n -x Aster); sleep 3
  mkdir -p dist/shots; screencapture -x -t jpg dist/shots/real-link.jpg
  title=$(osascript -e 'tell application "System Events" to get name of window 1 of process "Aster"' 2>&1); echo "link opened: $title"
  kill "$pid"
  # Without permission to look at other apps only the picture tells.
  case $title in *Actividad* | *Activity* | *"not allowed"* | *error*) ;; *) echo "error: the link did not open its page"; return 1 ;; esac
}
shots() {
  mkdir -p dist/shots
  local language code=0
  for language in es en; do
    dist/Aster.app/Contents/MacOS/Aster --shots "$PWD/dist/shots" --language "$language" & local pid=$!
    ( sleep 240; kill "$pid" 2>/dev/null ) & local guard=$!
    wait "$pid" || code=1; kill "$guard" 2>/dev/null
  done
  ls dist/shots/*.jpg >/dev/null 2>&1 || { echo "error: no screenshots"; return 1; }
  return $code
}
print_shots() {
  local copy; copy=$(mktemp -d)
  for file in dist/shots/*.jpg; do
    sips -s format jpeg -s formatOptions 70 -Z 1200 "$file" --out "$copy/shot.jpg" >/dev/null
    echo "SHOT-BEGIN $(basename "$file" .jpg)"; base64 -i "$copy/shot.jpg" | fold -w 4000; echo; echo SHOT-END
  done
}

# A keychain of our own, unlocked, as on the Mac of somebody who has just signed in, and no Dock over the pictures.
prepare() {
  security default-keychain; security list-keychains
  local keychain="$PWD/dist/ci.keychain-db"; mkdir -p dist
  security create-keychain -p ci "$keychain" && security unlock-keychain -p ci "$keychain" && security set-keychain-settings "$keychain" || return 1
  security list-keychains -d user -s "$keychain" && security default-keychain -d user -s "$keychain" || return 1
  defaults write com.apple.dock autohide -bool true; killall Dock
}

stage tests tests
stage hub scripts/ci/hub-live.sh
stage relay scripts/ci/relay-live.sh
stage build env CONFIGURATION="${CONFIGURATION:-release}" scripts/mac/build-app.sh
if [ -d dist/Aster.app ]; then
  # Only on a runner: on somebody's Mac it would change their keychain and their Dock.
  [ -z "${CI:-}" ] || stage prepare prepare
  stage measure measure
  stage empty empty
  stage real real
  stage link link
  stage shots shots
  stage package scripts/mac/package.sh
  print_shots
fi
exit $failed
