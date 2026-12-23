#!/usr/bin/env bash
# Runs the app's self-tests (`Questmaster --run-logic-tests`) from the debug build and checks the run. It fails when the app exits
# non-zero, when no test passed (an emptied case table must not pass), and after a while with no output, when it also ends the app.
#
# Build first: swift build --package-path app [--build-tests]
#
# usage: run-self-tests.sh [APP_EXECUTABLE]     default: the package's debug build
#   QUESTMASTER_SELFTEST_INACTIVITY_SECONDS     seconds without output that count as a hang (default 150)
set -euo pipefail

# Longer than the app's own 120 s limit on a case, whose timer may fire late (GCD allows it a tenth): the app ends a hung run itself,
# with a summary of the failures before it, and this is for an app that cannot.
limit="${QUESTMASTER_SELFTEST_INACTIVITY_SECONDS:-150}"
package="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
executable="${1:-$(swift build --package-path "$package" --show-bin-path)/Questmaster}"
if [ ! -x "$executable" ]; then
  echo "run-self-tests: no app at $executable; run swift build --package-path app first" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkfifo "$work/output"
"$executable" --run-logic-tests >"$work/output" 2>&1 &
app=$!
exec 3<"$work/output"

last_run=none
passed=false
while true; do
  waited_from=$SECONDS
  if IFS= read -r -t "$limit" line <&3; then
    printf '%s\n' "$line"
    case "$line" in "RUN "*) last_run="${line#RUN }" ;; esac
    if [[ "$line" =~ ^Questmaster\ self-tests:\ [1-9][0-9]*\ passed ]]; then passed=true; fi
    continue
  fi
  # macOS's bash 3.2 gives a timeout and the end of the output the same status, so the clock tells them apart.
  if [ $((SECONDS - waited_from)) -lt "$limit" ]; then break; fi
  echo "TIMEOUT Questmaster self-tests: no output for $limit seconds (last RUN $last_run)" >&2
  kill "$app" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 "$app" 2>/dev/null || break
    sleep 0.2
  done
  kill -9 "$app" 2>/dev/null || true
  wait "$app" 2>/dev/null || true
  exit 1
done

status=0
wait "$app" || status=$?
if [ "$status" -ne 0 ]; then
  echo "run-self-tests: the app exited $status" >&2
  exit 1
fi
if [ "$passed" != true ]; then
  echo "run-self-tests: the app reported no passed tests" >&2
  exit 1
fi
