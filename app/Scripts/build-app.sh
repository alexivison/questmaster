#!/usr/bin/env bash
set -euo pipefail

# Builds Questmaster.app, stamps it with the git version, and hands it to install-app.sh, which
# stages, verifies and swaps it in. --isolated is for test runs; see install-app.sh.
INSTALL_PATH="${QUESTMASTER_INSTALL_PATH:-/Applications/Questmaster.app}"
INSTALL_ARGS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --install-path)
      INSTALL_PATH="${2:?missing value for --install-path}"
      shift 2
      ;;
    --isolated)
      INSTALL_ARGS+=(--isolated)
      shift
      ;;
    *)
      echo "usage: $0 [--install-path /Applications/Questmaster.app] [--isolated]" >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$APP_DIR/.." && pwd)"
BUNDLE_DIR="$APP_DIR/.build/app/Questmaster.app"
RESOURCES_DIR="$APP_DIR/Resources"
INFO_PLIST="$RESOURCES_DIR/Info.plist"
ICNS_PATH="$RESOURCES_DIR/Questmaster.icns"
UI_REPO_ROOT="$REPO_ROOT"
# shellcheck source-path=SCRIPTDIR source=output.sh
source "$SCRIPT_DIR/output.sh"
# shellcheck source-path=SCRIPTDIR source=select-sdk.sh
source "$SCRIPT_DIR/select-sdk.sh"

"$SCRIPT_DIR/check-build-requirements.sh"

if [ ! -f "$ICNS_PATH" ]; then
  echo "missing app icon: $ICNS_PATH" >&2
  exit 1
fi

# One version for the whole bundle: Info.plist and the bundled qm report the same string, and
# install-app.sh refuses a bundle where they differ.
VERSION="$(git -C "$REPO_ROOT" describe --tags --always --dirty --match 'v[0-9]*')"

ui_title "Forging Questmaster $VERSION"
# A Command Line Tools SDK that needs Xcode's SwiftUI macro plugin is swapped for an installed one that works.
select_swift_sdk
SDK_VERSION="$(xcrun --sdk "${SDKROOT:-macosx}" --show-sdk-version)"
# macOS picks an app's compatibility behaviour from the SDK version its executable records. With Command Line Tools alone, Swift Build
# (the default since Swift 6.4) records the deployment target instead, and in an app that claims the 14.0 SDK hidden SwiftUI views take the
# clicks meant for the views under them. So the linker is told the version.
# Only the app product: a bare `swift build` also compiles the logic-test runner in release, which the bundle never ships.
ui_step "Compiling the app" swift build -c release --package-path "$APP_DIR" --product Questmaster \
  -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VERSION"
BIN_DIR="$(swift build -c release --package-path "$APP_DIR" --product Questmaster --show-bin-path)"
SWIFTPM_RESOURCE_BUNDLE="$(find "$BIN_DIR" -maxdepth 1 \( -name "Questmaster_Questmaster.bundle" -o -name "Questmaster_Questmaster.resources" \) -print -quit)"
if [ -z "$SWIFTPM_RESOURCE_BUNDLE" ]; then
  echo "missing SwiftPM resource bundle in $BIN_DIR" >&2
  exit 1
fi

rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Resources" "$BUNDLE_DIR/Contents/Frameworks"

cp "$INFO_PLIST" "$BUNDLE_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$BUNDLE_DIR/Contents/Info.plist"
cp "$ICNS_PATH" "$BUNDLE_DIR/Contents/Resources/Questmaster.icns"
ditto "$SWIFTPM_RESOURCE_BUNDLE" "$BUNDLE_DIR/Contents/Resources/$(basename "$SWIFTPM_RESOURCE_BUNDLE")"
cp "$BIN_DIR/Questmaster" "$BUNDLE_DIR/Contents/MacOS/Questmaster"
chmod 755 "$BUNDLE_DIR/Contents/MacOS/Questmaster"
RECORDED_SDK="$(otool -l "$BUNDLE_DIR/Contents/MacOS/Questmaster" | awk '$1 == "sdk" && !seen { print $2; seen = 1 }')"
if [ "$RECORDED_SDK" != "$SDK_VERSION" ]; then
  echo "the app records macOS SDK $RECORDED_SDK, but was built with $SDK_VERSION" >&2
  exit 1
fi
ui_done "Assembling the bundle"

find_ghostty_framework() {
  local root="$APP_DIR/.build/artifacts"
  if [ ! -d "$root" ]; then
    echo "missing SwiftPM artifacts directory: $root" >&2
    return 1
  fi

  find "$root" \
    \( -path "*/CGhosttyKitBinary.xcframework/macos-arm64/CGhosttyKitBinary.framework" \
    -o -path "*/GhosttyKit.xcframework/macos-arm64/CGhosttyKitBinary.framework" \) \
    -type d \
    -print \
    -quit
}

GHOSTTY_FRAMEWORK="$(find_ghostty_framework)"
if [ -z "$GHOSTTY_FRAMEWORK" ]; then
  echo "CGhosttyKitBinary.framework not found in SwiftPM artifacts" >&2
  exit 1
fi

ditto "$GHOSTTY_FRAMEWORK" "$BUNDLE_DIR/Contents/Frameworks/CGhosttyKitBinary.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLE_DIR/Contents/MacOS/Questmaster" 2>/dev/null || true
ui_done "Binding the Ghostty terminal"

ui_step "Forging qm" go -C "$REPO_ROOT" build -buildvcs=false -ldflags "-X github.com/alexivison/questmaster/cmd.stampedVersion=$VERSION" -o "$BUNDLE_DIR/Contents/Resources/qm" .
chmod 755 "$BUNDLE_DIR/Contents/Resources/qm"

if [ ! -x "$BUNDLE_DIR/Contents/Resources/qm" ]; then
  echo "bundled qm is not executable" >&2
  exit 1
fi
if [ ! -d "$BUNDLE_DIR/Contents/Frameworks/CGhosttyKitBinary.framework" ]; then
  echo "missing bundled Ghostty framework" >&2
  exit 1
fi
if [ ! -s "$BUNDLE_DIR/Contents/Resources/Questmaster.icns" ]; then
  echo "missing bundled app icon" >&2
  exit 1
fi
# SwiftPM's native build system writes the resource bundle flat; Swift Build (the default since Swift 6.4) writes a
# standard bundle with its files in Contents/Resources. The app reads either through Bundle.resourceURL.
RESOURCE_BUNDLE_DIR="$BUNDLE_DIR/Contents/Resources/$(basename "$SWIFTPM_RESOURCE_BUNDLE")"
if [ ! -s "$RESOURCE_BUNDLE_DIR/claude.svg" ] && [ ! -s "$RESOURCE_BUNDLE_DIR/Contents/Resources/claude.svg" ]; then
  echo "missing bundled SwiftPM agent logo resources" >&2
  exit 1
fi
if [ "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$BUNDLE_DIR/Contents/Info.plist")" != "14.0" ]; then
  echo "Info.plist LSMinimumSystemVersion must match macOS 14 target" >&2
  exit 1
fi

ui_step "Sealing the bundle" codesign --force --deep --sign - "$BUNDLE_DIR"
[ "${UI_FANCY}" = 1 ] || echo "Built $BUNDLE_DIR ($VERSION)"

UI_TITLED=1 "$SCRIPT_DIR/install-app.sh" --install-path "$INSTALL_PATH" --expect-version "$VERSION" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"} "$BUNDLE_DIR"
