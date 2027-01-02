#!/usr/bin/env bash
# The Swift client against a real Hub on this machine: joining, policy, models, audit and the work of Lumi.
# In the container of scripts/swift-linux.sh: TEST="scripts/swift-linux.sh test" scripts/ci/hub-live.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
ready=$(mktemp)
node services/hub/testing/live.mjs > "$ready" & hub=$!
trap 'kill "$hub" 2>/dev/null; rm -f "$ready"' EXIT
for _ in $(seq 100); do grep -q ASTER_HUB_CODE "$ready" && break; sleep 0.1; done
set -a; . "$ready"; set +a
: "${ASTER_HUB_CODE:?the Hub did not start}"
${TEST:-swift test --skip-build} --filter HubLiveTests
