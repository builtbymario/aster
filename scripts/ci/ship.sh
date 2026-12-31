#!/usr/bin/env bash
# Commits the given paths and pushes the current branch, one caller at a time. Prints the commit.
# usage: ship.sh "Message" path...
set -euo pipefail
message=$1; shift
cd "$(git rev-parse --show-toplevel)"
exec 9>"$(git rev-parse --git-dir)/aster-ship.lock"; flock -w 300 9
git add -A -- "$@"
if git diff --cached --quiet -- "$@"; then echo "nothing to commit" >&2; git rev-parse HEAD; exit 0; fi
git commit -q -m "$message${ASTER_TRAILER:+

$ASTER_TRAILER}" -- "$@"
branch=$(git branch --show-current)
for wait in 2 4 8 16 0; do
  if git push -q -u origin "$branch" >&2; then git rev-parse HEAD; exit 0; fi
  [ "$wait" = 0 ] || sleep "$wait"
done
exit 1
