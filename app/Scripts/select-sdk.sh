# shellcheck shell=bash
# Sourced by build-app.sh. Picks the macOS SDK the app compiles against and exports it as SDKROOT.
#
# A Command Line Tools SDK can declare SwiftUI's property wrappers (@State) as macros whose plugin,
# SwiftUIMacros, ships only with Xcode: the 27.3 SDK did, and with no Xcode every @State fails to compile.
# The probe type-checks one @State against an SDK, which is the check that fails, not a guess from paths.
# A set SDKROOT is kept as given.

# swift_sdk_works SDK: whether SwiftUI's @State type-checks against SDK.
swift_sdk_works() {
  local probe status=0
  probe="$(mktemp -d -t questmaster-sdk)"
  printf 'import SwiftUI\nstruct Probe: View { @State private var value = 0; var body: some View { Text("") } }\n' >"$probe/probe.swift"
  xcrun swiftc -typecheck -target arm64-apple-macos14.0 -sdk "$1" "$probe/probe.swift" >"$probe/out" 2>&1 || status=$?
  rm -rf "$probe"
  return "$status"
}

# select_swift_sdk: keeps a set SDKROOT; else keeps the default SDK if it works; else exports the newest
# other installed macOS SDK that works, with a note on stderr. Fails with guidance when none does.
select_swift_sdk() {
  if [ -n "${SDKROOT:-}" ]; then
    return 0
  fi
  local default resolved dir candidate
  default="$(xcrun --sdk macosx --show-sdk-path)"
  if swift_sdk_works "$default"; then
    return 0
  fi
  resolved="$(cd "$default" && pwd -P)"
  dir="$(dirname "$default")"
  # Real directories only (the MacOSX.sdk and MacOSX27.sdk links name the same SDKs), newest version first.
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    [ -L "$dir/$candidate" ] && continue
    [ "$(cd "$dir/$candidate" && pwd -P)" = "$resolved" ] && continue
    if swift_sdk_works "$dir/$candidate"; then
      export SDKROOT="$dir/$candidate"
      printf '  The default macOS SDK (%s) cannot compile SwiftUI without Xcode; building with %s.\n' \
        "$(basename "$resolved")" "$candidate" >&2
      return 0
    fi
  done < <(find "$dir" -maxdepth 1 -name 'MacOSX*.sdk' -exec basename {} \; | sort -r -V)
  {
    printf 'The macOS SDK at %s cannot compile SwiftUI: its @State needs the SwiftUIMacros plugin, which ships only with Xcode,\n' "$resolved"
    printf 'and no other installed macOS SDK works. Install Xcode and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer\n'
    printf 'or set SDKROOT to a working macOS SDK.\n'
  } >&2
  return 1
}
