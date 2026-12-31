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

stage tests tests
stage build env CONFIGURATION="${CONFIGURATION:-release}" scripts/mac/build-app.sh
if [ -d dist/Aster.app ]; then
  stage measure measure
  stage shots shots
  stage package scripts/mac/package.sh
  print_shots
fi
exit $failed
