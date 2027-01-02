#!/bin/bash
# Measures the core in release and fails when something goes over its budget. The runner is shared and
# slower than any Mac, so a result that misses once is measured again before it counts.
set -euo pipefail
swift build -c release --product aster
aster="$(swift build -c release --show-bin-path)/aster"
failed=()
for module in store ai agent flow pulse; do
  "$aster" bench "$module" || "$aster" bench "$module" || failed+=("$module")
done
"$aster" policy check docs/mdm/aster-ejemplo.mobileconfig > /dev/null
[ ${#failed[@]} -eq 0 ] || { echo "Over budget twice: ${failed[*]}"; exit 1; }
