#!/usr/bin/env bash
# Re-runs a finished CI run of a push to main whose app jobs GitHub dropped: cancelled before any step
# started, with no runner (macOS arm64 runners are often short). Without its "Native App bundle" and
# "Native App tests" jobs a main commit has no build for app/Scripts/install-ci-build.sh to install.
#
# It re-runs only when every job that did not pass was dropped, at least one of them is an app job, the run is
# still the head of main (an older run's retry would take a scarce runner from the newest), and the run has
# not used up MAX_RETRIES. A real failure, a job cancelled by hand (even while queued) or a superseded run is left
# alone: a dropped job is told from those by GitHub's "not acquired by Runner" annotation.
#
# Env: GH_TOKEN, REPO (owner/name), RUN_ID, ATTEMPT (the finished attempt), HEAD_SHA, MAX_RETRIES (default 1).
set -euo pipefail

: "${REPO:?}" "${RUN_ID:?}" "${ATTEMPT:?}" "${HEAD_SHA:?}"
MAX_RETRIES="${MAX_RETRIES:-1}"
APP_JOBS='["Native App bundle", "Native App tests"]'

if [ "$ATTEMPT" -gt "$MAX_RETRIES" ]; then
  echo "Run $RUN_ID attempt $ATTEMPT: the retry limit ($MAX_RETRIES) is used up."
  exit 0
fi

head="$(gh api "repos/$REPO/commits/main" --jq .sha)"
if [ "$head" != "$HEAD_SHA" ]; then
  echo "Run $RUN_ID is for $HEAD_SHA, no longer the head of main ($head): not retried."
  exit 0
fi

# One line per job that did not pass: "dropped" or "other", its ID, then its name. A job cancelled with no runner
# and no step started is dropped only if GitHub's annotation says no runner took it: a queued job cancelled by hand
# or by a newer run's concurrency group has the same shape. Only that phrase counts; "Due to capacity constraints"
# also appears on superseded jobs.
# shellcheck disable=SC2016 # $job is jq's variable, not the shell's
candidates="$(gh api "repos/$REPO/actions/runs/$RUN_ID/attempts/$ATTEMPT/jobs?per_page=100" --jq '
  .jobs[]
  | select(.conclusion != "success" and .conclusion != "skipped" and .conclusion != "neutral")
  | . as $job
  | (if $job.conclusion == "cancelled"
        and (($job.runner_name // "") == "")
        and ((($job.steps // []) | map(select(.started_at != null)) | length) == 0)
      then "unstarted" else "other" end) + "\t" + ($job.id | tostring) + "\t" + $job.name')"

verdicts=""
while IFS=$'\t' read -r kind id name; do
  [ -n "$kind" ] || continue
  if [ "$kind" = unstarted ]; then
    notes="$(gh api "repos/$REPO/check-runs/$id/annotations" --jq '.[].message')"
    if printf '%s\n' "$notes" | grep -Fq "not acquired by Runner"; then kind=dropped; else kind=other; fi
  fi
  verdicts="$verdicts${verdicts:+$'\n'}$kind"$'\t'"$name"
done <<<"$candidates"

if [ -z "$verdicts" ]; then
  echo "Run $RUN_ID: no job to retry."
  exit 0
fi
echo "Jobs of run $RUN_ID attempt $ATTEMPT that did not pass:"
printf '%s\n' "$verdicts" | sed 's/^/  /'

if printf '%s\n' "$verdicts" | grep -q '^other'; then
  echo "Not every one was dropped: not retried."
  exit 0
fi
if ! printf '%s\n' "$verdicts" | cut -f2 | jq -R . | jq -s -e --argjson app "$APP_JOBS" 'any(.[]; IN($app[]))' >/dev/null; then
  echo "No app job was dropped: not retried."
  exit 0
fi

# Every job left is a dropped one, so --failed re-runs exactly those.
gh run rerun "$RUN_ID" --repo "$REPO" --failed
echo "Re-ran the dropped jobs of run $RUN_ID (attempt $((ATTEMPT + 1)))."
