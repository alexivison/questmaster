#!/usr/bin/env bash
# Fake every prerequisite so these checks never use real tools or start a build.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$SCRIPT_DIR/check-build-requirements.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/Applications"

fail() { echo "FAIL: $*" >&2; exit 1; }

cat >"$T/tool" <<'EOF'
#!/bin/bash
case "${0##*/}" in
  uname)
    case "$1" in
      -s) echo "${TEST_OS:-Darwin}" ;;
      -m) echo "${TEST_ARCH:-arm64}" ;;
      *) exit 1 ;;
    esac
    ;;
  sw_vers) echo "${TEST_MACOS:-14.0}" ;;
  xcode-select) exit "${TEST_XCODE_STATUS:-0}" ;;
  swift)
    if [ "$1" = --version ]; then exit "${TEST_SWIFT_STATUS:-0}"; fi
    echo "unexpected compilation" >>"$TEST_BUILD_LOG"
    exit 1
    ;;
esac
EOF
chmod +x "$T/tool"
for tool in uname sw_vers xcode-select swift git go tmux; do
  ln -s "$T/tool" "$T/bin/$tool"
done
ln -s /bin/bash "$T/bin/bash"
ln -s /usr/bin/dirname "$T/bin/dirname"

check() { PATH="$T/bin" /bin/bash "$CHECK"; }

expect_refused() {
  local name="$1" message="$2"
  shift 2
  if env "$@" PATH="$T/bin" /bin/bash "$CHECK" >"$T/out" 2>&1; then
    fail "$name: accepted an unsupported setup"
  fi
  grep -Fq "$message" "$T/out" || fail "$name: missing guidance: $(cat "$T/out")"
  echo "ok - $name"
}

check || fail "supported setup was refused"
echo "ok - supported setup"
expect_refused "non-macOS" "requires macOS 14 or later" TEST_OS=Linux
expect_refused "Intel or Rosetta terminal" "requires Apple Silicon" TEST_ARCH=x86_64
expect_refused "older macOS" "requires macOS 14 or later" TEST_MACOS=13.7
expect_refused "missing Command Line Tools" "xcode-select --install" TEST_XCODE_STATUS=1
expect_refused "unusable Swift toolchain" "xcode-select --install" TEST_SWIFT_STATUS=1

rm "$T/bin/tmux"
expect_refused "missing tmux" "brew install tmux"
rm "$T/bin/go"
expect_refused "missing Go" "brew install go"
grep -Fq "brew install tmux" "$T/out" || fail "missing tools were not reported together"
rm "$T/bin/git"
expect_refused "missing Git" "Git is required"

# Exercise the build entry point: missing tmux must stop it before Swift compilation.
ln -s "$T/tool" "$T/bin/git"
ln -s "$T/tool" "$T/bin/go"
if PATH="$T/bin" HOME="$T/home" QUESTMASTER_STATE_ROOT="$T/state" TEST_BUILD_LOG="$T/build-log" \
  /bin/bash "$SCRIPT_DIR/build-app.sh" --install-path "$T/Applications/Questmaster.app" --isolated >"$T/out" 2>&1; then
  fail "the build accepted missing tmux"
fi
grep -Fq "brew install tmux" "$T/out" || fail "the build did not explain missing tmux: $(cat "$T/out")"
[ ! -e "$T/build-log" ] || fail "Swift compilation started before checking prerequisites"
[ ! -e "$T/Applications/Questmaster.app" ] || fail "the refused build installed an app"
echo "ok - missing tmux stops the build before compilation"

# SDK selection (select-sdk.sh): a fake xcrun names the default SDK and type-checks only against the SDKs
# listed in TEST_WORKING_SDKS, as an SDK that needs Xcode's SwiftUIMacros plugin fails without Xcode.
SDKS="$T/SDKs"
mkdir -p "$SDKS/MacOSX27.3.sdk" "$SDKS/MacOSX26.5.sdk" "$SDKS/MacOSX9.0.sdk" "$T/sdkbin"
ln -s MacOSX27.3.sdk "$SDKS/MacOSX.sdk"
ln -s MacOSX27.3.sdk "$SDKS/MacOSX27.sdk"
ln -s MacOSX26.5.sdk "$SDKS/MacOSX26.sdk"
cat >"$T/sdkbin/xcrun" <<'FAKE'
#!/bin/bash
if [ "$*" = "--sdk macosx --show-sdk-path" ]; then echo "$TEST_DEFAULT_SDK"; exit 0; fi
[ "$1" = swiftc ] || exit 2
while [ "$#" -gt 0 ]; do
  if [ "$1" = -sdk ]; then
    sdk="$(cd "$2" && pwd -P)"
    echo "${sdk##*/}" >>"$TEST_PROBE_LOG"
    case " $TEST_WORKING_SDKS " in *" ${sdk##*/} "*) exit 0 ;; esac
    echo "error: plugin for module 'SwiftUIMacros' not found" >&2
    exit 1
  fi
  shift
done
exit 2
FAKE
chmod +x "$T/sdkbin/xcrun"

# select_sdk WORKING [SDKROOT]: prints the SDKROOT select_swift_sdk leaves ("default" when unset), or "failed".
select_sdk() {
  (
    export PATH="$T/sdkbin:$PATH" TEST_DEFAULT_SDK="$SDKS/MacOSX.sdk" TEST_WORKING_SDKS="$1" TEST_PROBE_LOG="$T/probes"
    if [ -n "${2:-}" ]; then export SDKROOT="$2"; else unset SDKROOT; fi
    # shellcheck source-path=SCRIPTDIR source=select-sdk.sh
    source "$SCRIPT_DIR/select-sdk.sh"
    if select_swift_sdk 2>"$T/sdk-err"; then echo "${SDKROOT:-default}"; else echo failed; fi
  )
}

rm -f "$T/probes"
[ "$(select_sdk "MacOSX27.3.sdk MacOSX26.5.sdk")" = default ] || fail "a working default SDK was replaced"
[ "$(cat "$T/probes")" = MacOSX27.3.sdk ] || fail "a working default SDK took other probes: $(cat "$T/probes")"
echo "ok - a working default SDK is kept"

[ "$(select_sdk "MacOSX26.5.sdk MacOSX9.0.sdk")" = "$SDKS/MacOSX26.5.sdk" ] || fail "the newest working SDK was not chosen"
grep -Fq "building with MacOSX26.5.sdk" "$T/sdk-err" || fail "the switch was not explained: $(cat "$T/sdk-err")"
echo "ok - a default SDK that needs Xcode falls back to the newest working SDK"

[ "$(select_sdk "MacOSX9.0.sdk")" = "$SDKS/MacOSX9.0.sdk" ] || fail "an older working SDK was not chosen"
echo "ok - versions compare as numbers, not text"

rm -f "$T/probes"
[ "$(select_sdk "")" = failed ] || fail "no working SDK was accepted"
grep -Fq "xcode-select -s" "$T/sdk-err" || fail "no guidance when no SDK works: $(cat "$T/sdk-err")"
[ "$(tr '\n' ' ' <"$T/probes")" = "MacOSX27.3.sdk MacOSX26.5.sdk MacOSX9.0.sdk " ] || fail "wrong probes: $(tr '\n' ' ' <"$T/probes")"
echo "ok - no working SDK stops with guidance; links and the default's own directory are not probed again"

rm -f "$T/probes"
[ "$(select_sdk "" "/custom/MacOSX.sdk")" = "/custom/MacOSX.sdk" ] || fail "a set SDKROOT was replaced"
[ ! -e "$T/probes" ] || fail "a set SDKROOT was probed"
echo "ok - a set SDKROOT is kept as given"

echo "build prerequisite tests passed"
