#!/usr/bin/env bash
set -euo pipefail

# Installs the Questmaster.app that CI built for a push to main, so nothing is compiled here. It downloads
# the build with gh, checks its checksum and build attestation, and hands the bundle to install-app.sh,
# which verifies and swaps it in. --isolated is for test runs; see install-app.sh.
REPO=alexivison/questmaster
INSTALL_PATH="${QUESTMASTER_INSTALL_PATH:-/Applications/Questmaster.app}"
INSTALL_ARGS=()
RUN=""
COMMIT=""

usage() {
  echo "usage: $0 [--run RUN_ID | --commit SHA] [--install-path /Applications/Questmaster.app] [--isolated]" >&2
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --run)
      RUN="${2:?missing value for --run}"
      shift 2
      ;;
    --commit)
      COMMIT="${2:?missing value for --commit}"
      shift 2
      ;;
    --install-path)
      INSTALL_PATH="${2:?missing value for --install-path}"
      shift 2
      ;;
    --isolated)
      INSTALL_ARGS+=(--isolated)
      shift
      ;;
    *) usage ;;
  esac
done
if [ -n "$RUN" ] && [ -n "$COMMIT" ]; then usage; fi
case "$RUN" in *[!0-9]*) usage ;; esac

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source-path=SCRIPTDIR source=output.sh
source "$SCRIPT_DIR/output.sh"

die() {
  ui_error "install-ci-build: $*"
  exit 1
}

# The repository is on github.com, whatever host gh otherwise defaults to.
export GH_HOST=github.com
command -v gh >/dev/null 2>&1 || die "gh is required. With Homebrew installed, run: brew install gh"
gh auth status --active --hostname github.com >/dev/null 2>&1 || die "gh is not logged in to github.com. Run: gh auth login"

# artifact_of RUN_ID SHA: the name of the run's unexpired app artifact for commit SHA, or nothing.
artifact_of() {
  gh api "repos/$REPO/actions/runs/$1/artifacts?per_page=100" \
    --jq "[.artifacts[] | select(.expired | not) | .name | select(startswith(\"Questmaster-\") and endswith(\"-$2\"))][0] // empty"
}

# shortfall_of SHA: why commit SHA is not one to pick by default, or nothing when its CI tests passed.
shortfall_of() {
  gh run list --repo "$REPO" --workflow ci.yml --branch main --event push --commit "$1" --limit 1 --json conclusion,status \
    --jq 'if length == 0 then "it has no CI run" elif .[0].status != "completed" then "its CI tests have not finished" elif .[0].conclusion == "success" then empty else "its CI tests did not pass" end'
}

# no_build_reason_of RUN_ID: why a finished run has no app build, from its bundle job. A job cancelled before any step
# never got a runner, which says nothing about the build and is worth a rerun.
no_build_reason_of() {
  local kind
  # shellcheck disable=SC2016 # $job is jq's variable, not the shell's
  kind="$(gh api "repos/$REPO/actions/runs/$1/jobs?per_page=100" \
    --jq '[.jobs[] | select(.name == "Native App bundle")][0] as $job
      | if $job == null then "none"
        elif $job.conclusion == "cancelled" and (($job.steps // []) | length) == 0 then "no-runner"
        else ($job.conclusion // "none") end')" || return 1
  case "$kind" in
    no-runner) echo "no app build, its bundle job got no runner (to retry it: gh run rerun $1 --failed)" ;;
    cancelled) echo "no app build, its bundle job was cancelled" ;;
    failure) echo "no app build, its bundle job failed" ;;
    *) echo "no app build" ;;
  esac
}

# list_runs ARGS...: "id sha status" for the app bundle runs of main, newest first.
list_runs() {
  gh run list --repo "$REPO" --workflow app-bundle.yml --branch main --limit 20 "$@" --json databaseId,headSha,status,event \
    --jq '.[] | select(.event == "push" or .event == "workflow_dispatch") | "\(.databaseId) \(.headSha) \(.status)"'
}

# A run or commit named by the caller is taken whatever its CI tests did: the artifact exists only if the bundle job
# passed. Unnamed, only a finished run whose commit has no shortfall is picked.
if [ -n "$RUN" ]; then
  runs="$(gh api "repos/$REPO/actions/runs/$RUN" --jq 'select(.head_branch == "main" and (.event == "push" or .event == "workflow_dispatch")) | "\(.id) \(.head_sha) \(.status)"')" ||
    die "could not read run $RUN"
  [ -n "$runs" ] || die "run $RUN is not a build of main"
  none="run $RUN has no app build"
elif [ -n "$COMMIT" ]; then
  full="$(gh api "repos/$REPO/commits/$COMMIT" --jq .sha)" || die "could not find commit $COMMIT"
  runs="$(list_runs --commit "$full")" || die "could not list the app bundle runs"
  none="commit $full has no app build of main"
else
  # Unfinished runs are listed too, only to say why a newer commit was passed over.
  runs="$(list_runs)" || die "could not list the app bundle runs"
  none="none of the newest 20 finished main runs has an app build that passed its tests"
fi

found=""
skipped=()
while read -r id sha status; do
  [ -n "$id" ] || continue
  if [ "$status" != completed ] && [ -z "$RUN$COMMIT" ]; then
    skipped+=("${sha:0:12} (run $id): its app is still building")
    continue
  fi
  name="$(artifact_of "$id" "$sha")" || die "could not list the artifacts of run $id"
  if [ -z "$name" ]; then
    reason="$(no_build_reason_of "$id")" || die "could not list the jobs of run $id"
    skipped+=("${sha:0:12} (run $id): $reason")
    continue
  fi
  shortfall="$(shortfall_of "$sha")" || die "could not read the CI result of commit $sha"
  if [ -z "$shortfall" ] || [ -n "$RUN$COMMIT" ]; then
    found=1
    break
  fi
  skipped+=("${sha:0:12} (run $id): $shortfall")
done <<<"$runs"
[ -n "$found" ] || die "$none (a build appears when the App bundle workflow passes, and is kept 30 days). Build locally with app/Scripts/build-app.sh"

version="${name#Questmaster-}"
version="${version%-"$sha"}"

T="$(mktemp -d -t questmaster-ci-build)"
trap 'rm -rf "$T"' EXIT
ZIP="$T/download/Questmaster.app.zip"
APP="$T/bundle/Questmaster.app"

ui_title "Installing Questmaster $version"
[ -z "$shortfall" ] || echo "Note: commit ${sha:0:12}: $shortfall; installing its build as asked." >&2
# Unnamed, the newest build that qualifies may be older than main: say which newer commits were passed over, and why.
if [ -z "$RUN$COMMIT" ] && [ "${#skipped[@]}" -gt 0 ]; then
  echo "Note: main has ${#skipped[@]} newer commit(s) without a build to install; installing the newest one that has it:" >&2
  printf '  %s\n' "${skipped[@]}" >&2
fi

ui_step "Downloading the CI build" gh run download "$id" --repo "$REPO" --name "$name" --dir "$T/download" ||
  die "could not download $name from run $id"
[ -f "$ZIP" ] && [ -f "$T/download/SHA256SUMS" ] || die "$name lacks Questmaster.app.zip or SHA256SUMS"

want="$(awk '$2 == "Questmaster.app.zip" { print $1 }' "$T/download/SHA256SUMS")"
got="$(shasum -a 256 "$ZIP" | awk '{ print $1 }')"
[ "$want" = "$got" ] || die "checksum mismatch: CI recorded ${want:-nothing}, the download is $got"

# The attestation is GitHub's signed record that app-bundle.yml, running on main at this commit, made this file.
ui_step "Checking where it was built" gh attestation verify "$ZIP" --repo "$REPO" \
  --signer-workflow "$REPO/.github/workflows/app-bundle.yml" --source-ref refs/heads/main --source-digest "$sha" \
  --deny-self-hosted-runners ||
  die "the build attestation of $name did not verify"

ditto -x -k "$ZIP" "$T/bundle" || die "could not unpack $name"
[ -d "$APP" ] || die "$name holds no Questmaster.app"

# gh sets no quarantine mark; if one is there anyway, Gatekeeper would block this ad-hoc signed app.
if [ -n "$(find "$APP" -xattrname com.apple.quarantine -print -quit)" ]; then
  xattr -dr com.apple.quarantine "$APP" || die "could not remove the quarantine mark from the downloaded app"
  echo "Removed the com.apple.quarantine mark from the downloaded app."
fi

# The SDK the app records decides which system look and behaviour macOS gives it. Reported, never refused.
sdk="$(otool -l "$APP/Contents/MacOS/Questmaster" 2>/dev/null | awk '$1 == "sdk" { print $2; exit }' || true)"

UI_TITLED=1 "$SCRIPT_DIR/install-app.sh" --install-path "$INSTALL_PATH" --expect-version "$version" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"} "$APP"
printf 'CI build: run %s, commit %s, built against macOS SDK %s\n' "$id" "${sha:0:12}" "${sdk:-unknown}"
