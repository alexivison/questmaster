#!/usr/bin/env bash
# Decides which CI jobs a change needs. Prints one key=value per line (GITHUB_OUTPUT format):
#
#   go_os   JSON list of Go job runners: Linux always, macOS only when Go code or its inputs change
#   swift   "true" when the Swift logic tests can be affected
#   bundle  "true" when the app bundle (Swift build, build-app.sh, the bundled qm) can be affected
#
# usage: ci-changes.sh --all            every job (a push to main)
#        ci-changes.sh BASE [HEAD]      the files that differ between BASE and HEAD (default HEAD)
#
# The path sets come from the code, so keep them in step with it:
#   - the Swift tests decode internal/serve/testdata and the palette is generated into app/ from
#     internal/palette, so both can break a Swift test without touching app/;
#   - the bundle builds app/ and a stamped qm from the Go module, then checks the qm version
#     (cmd/root.go) and the bundled skills (cmd/skills.go, internal/skills); a plain Go change is
#     covered by the macOS Go job, so it does not need a second ten-minute Swift build;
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
swift=false
bundle=false

if [ "$all" = true ]; then
  go_mac=true swift=true bundle=true
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case "$f" in
      .github/workflows/ci.yml | .github/scripts/ci-changes.sh)
        go_mac=true swift=true bundle=true ;;
      app/*)
        swift=true bundle=true ;;
      internal/serve/testdata/* | internal/palette/*)
        swift=true go_mac=true ;;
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
echo "swift=$swift"
echo "bundle=$bundle"
