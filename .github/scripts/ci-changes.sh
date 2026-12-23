#!/usr/bin/env bash
# Decides which CI jobs a change needs. Prints one key=value per line (GITHUB_OUTPUT format):
#
#   go_os   JSON list of Go job runners: Linux always, macOS only when Go code or its inputs change
#   core    "true" when the Core tests can be affected; they run on Linux
#   swift   "true" when the macOS run of the Core tests and the app self-tests can be affected
#   bundle  "true" when the packaging of the app bundle (build-app.sh, its inputs, the bundled qm) can be affected
#
# usage: ci-changes.sh --all            every job (a push to main)
#        ci-changes.sh BASE [HEAD]      the files that differ between BASE and HEAD (default HEAD)
#
# The path sets come from the code, so keep them in step with it:
#   - the Core tests decode internal/serve/testdata, scan app/Sources/App and read its sprites, and the
#     palette is generated into app/ from internal/palette, so all of these can break one;
#   - app/Tests holds only the Core tests, which Linux runs, so a change there needs no macOS job;
#   - the bundle packages app/ and a stamped qm from the Go module, then checks the qm version
#     (cmd/root.go), the bundled skills (cmd/skills.go, internal/skills) and an agent logo; a plain Go
#     change is covered by the macOS Go job, and a plain Swift one by the macOS tests' debug build, so
#     neither needs a release build too. A break only a release build shows, such as DEBUG-only code
#     used outside #if DEBUG, is caught by the push to main;
#   - the Go tests read nothing from app/ except docs and Swift source paths (internal/agentdocs),
#     which the always-on Linux job covers.
set -euo pipefail

all=false
files=""
if [ "${1:-}" = "--all" ]; then
  all=true
else
  base="${1:?usage: ci-changes.sh --all | BASE [HEAD]}"
  files="$(git diff --name-only "$base" "${2:-HEAD}")"
fi

go_mac=false
core=false
swift=false
bundle=false

if [ "$all" = true ]; then
  go_mac=true core=true swift=true bundle=true
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      .github/workflows/ci.yml | .github/scripts/ci-changes.sh)
        go_mac=true core=true swift=true bundle=true ;;
      app/Tests/*)
        core=true ;;
      app/Package.swift | app/Package.resolved | app/Resources/* | app/Scripts/* | app/Vendor/* | app/Sources/App/Resources/AgentLogos/*)
        core=true swift=true bundle=true ;;
      app/*)
        core=true swift=true ;;
      internal/serve/testdata/* | internal/palette/*)
        core=true swift=true go_mac=true ;;
      go.mod | go.sum | main.go | cmd/root.go | cmd/skills.go | internal/skills/*)
        go_mac=true bundle=true ;;
      *.go | internal/* | cmd/* | scripts/*)
        go_mac=true ;;
    esac
  done <<<"$files"
fi

if [ "$go_mac" = true ]; then
  echo 'go_os=["ubuntu-latest","macos-latest"]'
else
  echo 'go_os=["ubuntu-latest"]'
fi
echo "core=$core"
echo "swift=$swift"
echo "bundle=$bundle"
