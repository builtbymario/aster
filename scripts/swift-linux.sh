#!/usr/bin/env bash
# Runs `swift <args>` for the core on Linux inside the aster-swift container (see scripts/swift-linux.Dockerfile).
# BUILD=name keeps a separate build folder, so several people or agents can build at once.
#   BUILD=store scripts/swift-linux.sh test --filter AsterStoreTests
# Variables that begin with ASTER_ go in with it.
set -euo pipefail
cd "$(dirname "$0")/.."
command="$1"; shift
exec docker exec -e NO_COLOR=1 $(compgen -e ASTER_ | sed "s/^/-e /") aster-swift swift "$command" --scratch-path "/builds/${BUILD:-main}" -j "${JOBS:-3}" "$@"
