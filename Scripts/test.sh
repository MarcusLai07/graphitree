#!/bin/bash
# Builds the checks target and runs the fixture checks.
# Usage: Scripts/test.sh
#            every check, in four processes at once
#        Scripts/test.sh <word>...
#            only the groups with one of those words in their name in Tests/main.swift, such as "backup"
#        Scripts/test.sh --codegraph <program> [samples.md]
#            the real codegraph, on made-up repos. Writes what it answered to samples.md
#        Scripts/test.sh --made-up <folder>
#            makes a home folder with made-up repos in it, mapped and indexed, for Scripts/shot.sh
# The first two print what failed and the count. Every line is in build.noindex/checks/.
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
cd "$(dirname "$0")/.."

xcodegen generate >/dev/null
logs=build.noindex/checks
mkdir -p "$logs"
rm -f "$logs"/*.log
# Xcode says a lot about simulators that has nothing to do with this, so only errors are shown.
if ! xcodebuild -project Graphitree.xcodeproj -scheme GraphitreeChecks -configuration Debug \
  -allowProvisioningUpdates -derivedDataPath build.noindex COMPILER_INDEX_STORE_ENABLE=NO build >"$logs/build.txt" 2>&1; then
  grep -E '(^|: )error:' "$logs/build.txt" | sort -u >&2 || tail -20 "$logs/build.txt" >&2
  echo "The build failed. All of it is in $logs/build.txt" >&2
  exit 1
fi
checks=build.noindex/Build/Products/Debug/GraphitreeChecks

case "${1:-}" in --*) exec "$checks" "$@" ;; esac

pids=() names=()
start() { # <log name> <arguments>
  "$checks" "${@:2}" >"$logs/$1.log" 2>&1 &
  pids+=($!) names+=("$1")
}
if [ -n "${1:-}" ]; then
  start only --only "$@"
else
  # The last set is every group the others don't name.
  for set in 0 1 2 3; do start "set-$set" --set "$set"; done
fi

failed=0 stopped=0
for i in "${!pids[@]}"; do
  status=0
  wait "${pids[$i]}" || status=$?
  log="$logs/${names[$i]}.log"
  if grep '^FAIL' "$log"; then failed=1; fi
  grep '^Groups: ' "$log" || true
  # A crash, or leaving early, fails without a FAIL line of its own.
  if ! tail -1 "$log" | grep -Eq '^(All checks passed\.|[0-9]+ check\(s\) failed\.)'; then
    stopped=$((stopped + 1))
    echo "FAIL  ${names[$i]} stopped before the end (exit $status). The last lines:"
    tail -5 "$log"
    status=1
  fi
  [ "$status" = 0 ] || failed=1
done
echo "$(cat "$logs"/*.log | grep -c '^ok') passed, $(cat "$logs"/*.log | grep -c '^FAIL' || true) failed$([ "$stopped" = 0 ] || echo ", $stopped set(s) stopped early"). Every line is in $logs/"
exit "$failed"
