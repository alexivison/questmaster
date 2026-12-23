#!/usr/bin/env bash
# Tests install-ci-build.sh with a fake gh, so it needs no network. Everything it touches (HOME, the state
# root and the install path) lives in one temporary directory, and every run passes --isolated, so
# /Applications, ~/.local/bin, the real state root, LaunchServices and the daemon are never touched.
# The fake bundles hold a shell script as qm, so nothing is compiled.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/install-ci-build.sh"

T="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$T"' EXIT

APP="$T/Applications/Questmaster.app"
STATE="$T/state"
FAKE="$T/fake"
mkdir -p "$T/Applications" "$T/home" "$T/bin" "$FAKE"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# The fake answers from fixtures in $FAKE and runs the script's own --jq filters on them with jq.
cat >"$T/bin/gh" <<'EOF'
#!/bin/bash
set -euo pipefail
echo "$*" >>"$FAKE/calls"

jq_filter="" workflow="" commit="" name="" dir="" args=("$@")
while [ "$#" -gt 0 ]; do
  case "$1" in
    --jq) jq_filter="$2"; shift ;;
    --workflow) workflow="$2"; shift ;;
    --commit) commit="$2"; shift ;;
    --name) name="$2"; shift ;;
    --dir) dir="$2"; shift ;;
  esac
  shift
done
set -- "${args[@]}"

case "$1 $2" in
  "auth status") exit "${FAKE_AUTH_STATUS:-0}" ;;
  "run list")
    jq -c --arg commit "$commit" 'map(select($commit == "" or .headSha == $commit))' \
      "$FAKE/runs-$workflow.json" | jq -r "$jq_filter"
    ;;
  "run download")
    [ -d "$FAKE/dl/$3/$name" ] || { echo "no artifact matches $name" >&2; exit 1; }
    mkdir -p "$dir"
    cp "$FAKE/dl/$3/$name"/* "$dir/"
    ;;
  "attestation verify") exit "${FAKE_ATTEST_STATUS:-0}" ;;
  api\ repos/*/commits/*) jq -r "$jq_filter" <<<"{\"sha\":\"$(cat "$FAKE/commit-${2##*/}")\"}" ;;
  api\ repos/*/artifacts\?*)
    id="${2%/artifacts*}"
    file="$FAKE/artifacts-${id##*/}.json"
    if [ -f "$file" ]; then jq -r "$jq_filter" "$file"; else jq -r "$jq_filter" <<<'{"artifacts":[]}'; fi
    ;;
  api\ repos/*/jobs\?*)
    id="${2%/jobs*}"
    jq -r "$jq_filter" "$FAKE/jobs-${id##*/}.json"
    ;;
  api\ repos/*/actions/runs/*) jq -r "$jq_filter" "$FAKE/run-${2##*/}.json" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh"

sha_of() { printf '%040d' "$1"; }

# publish RUN VERSION [quarantined]: the artifact CI would upload for run RUN, as app-bundle.yml packages it.
publish() {
  local run="$1" version="$2" src="$T/src/$1/Questmaster.app" name out
  name="Questmaster-$version-$(sha_of "$run")"
  out="$FAKE/dl/$run/$name"
  mkdir -p "$src/Contents/MacOS" "$src/Contents/Resources" "$out"
  cat >"$src/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Questmaster</string>
<key>CFBundleIdentifier</key><string>com.example.questmaster-ci-build-test</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
</dict></plist>
PLIST
  cp /usr/bin/true "$src/Contents/MacOS/Questmaster"
  printf '#!/bin/sh\necho '\''{"version":"%s"}'\''\n' "$version" >"$src/Contents/Resources/qm"
  chmod 755 "$src/Contents/Resources/qm"
  codesign --force --sign - "$src" 2>/dev/null
  if [ "${3:-}" = quarantined ]; then
    xattr -w com.apple.quarantine "0081;00000000;test;" "$src/Contents/Info.plist"
  fi
  ditto -c -k --keepParent "$src" "$out/Questmaster.app.zip"
  (cd "$out" && shasum -a 256 Questmaster.app.zip >SHA256SUMS)
  printf '{"artifacts":[{"name":"%s","expired":false}]}\n' "$name" >"$FAKE/artifacts-$run.json"
}

# bundle_job RUN CONCLUSION[+ran]: the bundle job of a run that published nothing; +ran gives the job a step, else it
# has none (it never got a runner when cancelled).
bundle_job() {
  local steps="[]"
  case "$2" in *+ran) steps='[{"name":"Checkout"}]' ;; esac
  printf '{"jobs":[{"name":"Native App bundle","conclusion":"%s","steps":%s}]}\n' "${2%+ran}" "$steps" >"$FAKE/jobs-$1.json"
}

# ci RUN:CONCLUSION...: how the CI tests of each run's commit ended; "running" is a CI run that has not finished.
ci() {
  local pair out="" status conclusion
  for pair in "$@"; do
    status=completed conclusion="${pair#*:}"
    if [ "$conclusion" = running ]; then status=in_progress conclusion=""; fi
    out="$out${out:+,}{\"headSha\":\"$(sha_of "${pair%:*}")\",\"status\":\"$status\",\"conclusion\":\"$conclusion\"}"
  done
  echo "[$out]" >"$FAKE/runs-ci.yml.json"
}

# run_record RUN [BRANCH]
run_record() {
  printf '{"id":%s,"head_sha":"%s","status":"completed","head_branch":"%s","event":"push"}\n' \
    "$1" "$(sha_of "$1")" "${2:-main}" >"$FAKE/run-$1.json"
}

# runs ID:STATUS...: the app bundle runs `gh run list` returns, newest first.
runs() {
  local pair out=""
  for pair in "$@"; do
    out="$out${out:+,}{\"databaseId\":${pair%:*},\"headSha\":\"$(sha_of "${pair%:*}")\",\"status\":\"${pair#*:}\",\"event\":\"push\"}"
  done
  echo "[$out]" >"$FAKE/runs-app-bundle.yml.json"
}

install_build() { # install_build ARGS...: runs the script on the isolated paths, with the fake gh
  rm -f "$FAKE/calls"
  PATH="$T/bin:$PATH" FAKE="$FAKE" HOME="$T/home" QUESTMASTER_STATE_ROOT="$STATE" \
    "$SCRIPT" --install-path "$APP" --isolated "$@"
}

installed_version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist"; }

expect_installed() { # expect_installed NAME VERSION RUN ARGS...
  local name="$1" version="$2" run="$3"
  shift 3
  install_build "$@" >"$T/out" 2>&1 || {
    cat "$T/out" >&2
    fail "$name: install failed"
  }
  [ "$(installed_version)" = "$version" ] || fail "$name: installed $(installed_version), want $version"
  grep -q "^run download $run " "$FAKE/calls" || fail "$name: did not download run $run: $(cat "$FAKE/calls")"
  echo "ok - $name"
}

# shellcheck disable=SC2012 # the test's own directory, plain names only
snapshot() { echo "$(stat -f %i "$APP"):$(installed_version) $(readlink "$STATE/bin/current/qm") $(ls -A "$T/Applications" | tr '\n' ' ')"; }

expect_refused() { # expect_refused NAME MESSAGE ARGS...: the run fails with MESSAGE and changes nothing
  local name="$1" message="$2" before
  shift 2
  before="$(snapshot)"
  if install_build "$@" >"$T/out" 2>&1; then
    cat "$T/out" >&2
    fail "$name: install succeeded"
  fi
  grep -Fq -- "$message" "$T/out" || fail "$name: missing '$message' in: $(cat "$T/out")"
  [ "$(snapshot)" = "$before" ] || fail "$name: the install changed"
  echo "ok - $name"
}

# The names the script reads from CI have to be the ones the workflows give.
WORKFLOWS="$SCRIPT_DIR/../../.github/workflows"
grep -q "name: Native App bundle$" "$WORKFLOWS/app-bundle.yml" ||
  fail "app-bundle.yml no longer names a job 'Native App bundle', which install-ci-build.sh looks for"
[ -f "$WORKFLOWS/ci.yml" ] || fail "ci.yml, whose result install-ci-build.sh reads, is gone"

# Newest first: 110 is still building, 109's CI tests failed, 108's have not finished, 107 has no CI run, 103's bundle
# job failed and 102's got no runner.
publish 100 v1-test
publish 101 v2-test
publish 107 v7-test
publish 108 v8-test
publish 109 v9-test
bundle_job 103 failure+ran
bundle_job 102 cancelled
runs 110:in_progress 109:completed 108:completed 107:completed 103:completed 102:completed 101:completed 100:completed
ci 109:failure 108:running 103:success 102:success 101:success 100:success
run_record 100

expect_installed "picks the newest finished build whose CI tests passed" v2-test 101
grep -q "CI build: run 101, commit 000000000000, built against macOS SDK [0-9]" "$T/out" ||
  fail "the summary lacks the run, commit or SDK: $(cat "$T/out")"
grep -q -- "attestation verify .*--signer-workflow alexivison/questmaster/.github/workflows/app-bundle.yml --source-ref refs/heads/main --source-digest $(sha_of 101)" "$FAKE/calls" ||
  fail "the attestation was not checked against the workflow, main and the commit: $(cat "$FAKE/calls")"
grep -q "^Note: main has 6 newer commit(s) without a build to install" "$T/out" ||
  fail "the newer commits passed over were not counted: $(cat "$T/out")"
for why in "$(sha_of 110 | cut -c1-12) (run 110): its app is still building" \
  "$(sha_of 109 | cut -c1-12) (run 109): its CI tests did not pass" \
  "$(sha_of 108 | cut -c1-12) (run 108): its CI tests have not finished" \
  "$(sha_of 107 | cut -c1-12) (run 107): it has no CI run" \
  "$(sha_of 103 | cut -c1-12) (run 103): no app build, its bundle job failed" \
  "$(sha_of 102 | cut -c1-12) (run 102): no app build, its bundle job got no runner (to retry it: gh run rerun 102 --failed)"; do
  grep -Fq "  $why" "$T/out" || fail "missing why a newer commit was passed over: '$why' in: $(cat "$T/out")"
done
! grep -q "run 101):\|run 100):" "$T/out" || fail "the installed or an older run was listed as passed over: $(cat "$T/out")"
echo "ok - names each newer commit passed over, and why"

expect_installed "honours --run" v1-test 100 --run 100

sha_of 109 >"$FAKE/commit-abc109"
expect_installed "honours --commit, also of a commit whose CI tests failed" v9-test 109 --commit abc109
grep -q "its CI tests did not pass; installing its build as asked" "$T/out" || fail "the failed tests were not noted: $(cat "$T/out")"

run_record 108
expect_installed "honours --run of a commit whose CI tests have not finished" v8-test 108 --run 108
grep -q "its CI tests have not finished; installing its build as asked" "$T/out" || fail "the unfinished tests were not noted: $(cat "$T/out")"

run_record 104 topic
expect_refused "refuses a run that is not a build of main" "run 104 is not a build of main" --run 104

publish 105 v5-test
run_record 105
echo "tampered" >>"$FAKE/dl/105/Questmaster-v5-test-$(sha_of 105)/Questmaster.app.zip"
expect_refused "refuses a checksum mismatch" "checksum mismatch" --run 105

FAKE_ATTEST_STATUS=1 expect_refused "refuses a build whose attestation does not verify" "did not verify"

publish 106 v6-test
run_record 106
rm -r "$FAKE/dl/106"
expect_refused "refuses a failed download" "could not download" --run 106

runs 109:completed 108:completed 102:completed
expect_refused "says when no build qualifies" "none of the newest 20 finished main runs has an app build"

runs 101:completed
FAKE_AUTH_STATUS=1 expect_refused "refuses when gh is logged out" "gh auth login"

before="$(snapshot)"
if PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$T/home" QUESTMASTER_STATE_ROOT="$STATE" \
  "$SCRIPT" --install-path "$APP" --isolated >"$T/out" 2>&1; then
  fail "ran without gh"
fi
grep -Fq "brew install gh" "$T/out" || fail "missing gh was not explained: $(cat "$T/out")"
[ "$(snapshot)" = "$before" ] || fail "a run without gh changed the install"
echo "ok - refuses when gh is missing"

publish 111 v11-test quarantined
runs 111:completed
ci 111:success
expect_installed "installs a quarantined download" v11-test 111
grep -q "Removed the com.apple.quarantine mark" "$T/out" || fail "removing the quarantine mark was not said: $(cat "$T/out")"
! grep -q "^Note:" "$T/out" || fail "the newest run qualifies, yet something was noted: $(cat "$T/out")"
[ -z "$(find "$APP" -xattrname com.apple.quarantine)" ] || fail "the installed app still has a quarantine mark"
echo "ok - the quarantine mark is removed, and said so"

echo "CI build install tests passed"
