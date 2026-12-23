#!/usr/bin/env bash
# Tests retry-dropped-mac-jobs.sh with a fake gh, so it needs no network and re-runs nothing.
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/retry-dropped-mac-jobs.sh"
T="$(mktemp -d)"
export T # the fake gh reads its fixtures from here
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# The fake answers from $T/head and $T/jobs.json, runs the script's own --jq filters with jq, and records calls.
cat >"$T/bin/gh" <<'EOF'
#!/bin/bash
set -euo pipefail
echo "$*" >>"$T/calls"
filter=""
args=("$@")
while [ "$#" -gt 0 ]; do
  if [ "$1" = --jq ]; then filter="$2"; shift; fi
  shift
done
set -- "${args[@]}"
case "$1 $2" in
  "api repos/example/app/commits/main") jq -r "$filter" <<<"{\"sha\":\"$(cat "$T/head")\"}" ;;
  api\ repos/example/app/actions/runs/*/jobs*) jq -r "$filter" "$T/jobs.json" ;;
  "run rerun") ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"

# job NAME CONCLUSION [dropped]: one job record; "dropped" has no runner and no started step.
job() {
  if [ "${3:-}" = dropped ]; then
    printf '{"name":"%s","conclusion":"%s","runner_name":"","steps":[]}' "$1" "$2"
  else
    printf '{"name":"%s","conclusion":"%s","runner_name":"GitHub Actions 1","steps":[{"name":"Set up job","started_at":"2026-12-23T00:00:00Z"}]}' "$1" "$2"
  fi
}

# jobs JOB...: the attempt's jobs.
jobs() {
  local out="" one
  for one in "$@"; do out="$out${out:+,}$one"; done
  echo "{\"jobs\":[$out]}" >"$T/jobs.json"
}

run() { # run [ATTEMPT]: the script for run 42 of commit abc at that attempt
  : >"$T/calls"
  PATH="$T/bin:$PATH" REPO=example/app RUN_ID=42 ATTEMPT="${1:-1}" HEAD_SHA=abc "$SCRIPT" >"$T/out" 2>&1 ||
    fail "the script failed: $(cat "$T/out")"
}

expect_rerun() { # expect_rerun NAME [ATTEMPT]
  run "${2:-}"
  grep -q "^run rerun 42 --repo example/app --failed$" "$T/calls" || fail "$1: no rerun: $(cat "$T/out")"
  echo "ok - $1"
}

expect_left() { # expect_left NAME MESSAGE [ATTEMPT]
  run "${3:-}"
  ! grep -q "^run rerun" "$T/calls" || fail "$1: re-ran: $(cat "$T/out")"
  grep -Fq "$2" "$T/out" || fail "$1: missing '$2' in: $(cat "$T/out")"
  echo "ok - $1"
}

echo abc >"$T/head"

jobs "$(job Changes success)" "$(job "Native App bundle" cancelled dropped)" "$(job "Native App tests" success)"
expect_rerun "re-runs a dropped bundle job"

jobs "$(job "Native App tests" cancelled dropped)" "$(job "Go (macos-latest)" cancelled dropped)" "$(job "Native App bundle" success)"
expect_rerun "re-runs dropped app tests beside another dropped job"

expect_left "stops at the retry limit" "retry limit (1) is used up" 2
: >"$T/calls"
PATH="$T/bin:$PATH" REPO=example/app RUN_ID=42 ATTEMPT=2 HEAD_SHA=abc MAX_RETRIES=3 "$SCRIPT" >"$T/out" 2>&1 ||
  fail "the script failed: $(cat "$T/out")"
grep -q "^run rerun 42" "$T/calls" || fail "MAX_RETRIES=3 did not allow a second retry: $(cat "$T/out")"
echo "ok - MAX_RETRIES raises the limit"

echo def >"$T/head"
expect_left "leaves a run that is no longer the head of main" "no longer the head of main"
echo abc >"$T/head"

jobs "$(job "Native App bundle" cancelled dropped)" "$(job "Go (ubuntu-latest)" failure)"
expect_left "leaves a run with a real failure" "Not every one was dropped"

jobs "$(job "Native App bundle" cancelled)" "$(job "Native App tests" success)"
expect_left "leaves a job cancelled after it started" "Not every one was dropped"

jobs "$(job "Go (macos-latest)" cancelled dropped)" "$(job "Native App bundle" success)" "$(job "Native App tests" success)"
expect_left "leaves a run whose app jobs ran" "No app job was dropped"

jobs "$(job Changes success)" "$(job "Native App bundle" skipped)"
expect_left "leaves a run with nothing to retry" "no job to retry"

echo "retry tests passed"
