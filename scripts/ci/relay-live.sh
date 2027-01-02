#!/usr/bin/env bash
# The Mac and a phone talking through the real relay on this machine, with real sockets.
set -euo pipefail
cd "$(dirname "$0")/../.."
(cd services/relay && npm install --no-audit --no-fund --no-package-lock --silent)
export ASTER_RELAY=127.0.0.1:8791
HOST=127.0.0.1 PORT=8791 node services/relay/server.mjs > /dev/null & relay=$!
trap 'kill "$relay" 2>/dev/null' EXIT
for _ in $(seq 100); do curl -sf "http://$ASTER_RELAY/health" > /dev/null && break; sleep 0.1; done
swift test --skip-build --filter aConversationThroughTheRealRelay
