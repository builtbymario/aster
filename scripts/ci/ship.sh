#!/usr/bin/env bash
# Commits the given paths and pushes the current branch, one caller at a time. Prints the commit.
# ASTER_LOCAL=1 commits without pushing.
# usage: ship.sh "Message" path...
set -euo pipefail
message=$1; shift
# Shared contracts travel with every commit: a module must never land before the contract it uses.
set -- "$@" Sources/AsterKit Package.swift
cd "$(git rev-parse --show-toplevel)"
exec 9>"$(git rev-parse --git-dir)/aster-ship.lock"; flock -w 300 9
git add -A -- "$@"
if git diff --cached --quiet -- "$@"; then echo "nothing to commit" >&2; git rev-parse HEAD; exit 0; fi
trailer=$(git config aster.trailer || true)
git commit -q -m "$message${trailer:+

$trailer}" -- "$@"
if [ -n "${ASTER_LOCAL:-}" ]; then git rev-parse HEAD; exit 0; fi
branch=$(git branch --show-current)
for wait in 2 4 8 16 0; do
  if git push -q -u origin "$branch" >&2; then git rev-parse HEAD; exit 0; fi
  [ "$wait" = 0 ] || sleep "$wait"
done
exit 1
