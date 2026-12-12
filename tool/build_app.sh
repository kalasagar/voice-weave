#!/usr/bin/env bash
# Build Voice Weave (mock|real|release) with a stable local signing identity.
# Never launches the app. See tool/README.md.
set -uo pipefail

MODE="${1:-}"
IDENTITY="${VW_SIGN_IDENTITY:-MenuBarLanes Local Signing}"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
cd "$(dirname "$0")/.."

case "$MODE" in
  real) DD=/tmp/vw-dd2; DEFINES='' ;;
  realdev) DD=/tmp/vw-dd-realdev
        DEFINES="$(echo -n VW_DEV=true | base64)" ;;
  mock) DD=/tmp/vw-dd-mock
        DEFINES="$(echo -n VW_MOCK=true | base64),$(echo -n VW_DEV=true | base64)" ;;
  release)
    cat <<'EOF'
release (stub, nothing is run). Steps needed for Developer ID + notarization:
  1. flutter build macos --release
  2. codesign --force --deep --options runtime --timestamp \
       --entitlements macos/Runner/Release.entitlements \
       --sign "Developer ID Application: <needs data: name (TEAMID)>" "<path>/Voice Weave.app"
  3. ditto -c -k --keepParent "Voice Weave.app" VoiceWeave.zip
  4. xcrun notarytool submit VoiceWeave.zip --keychain-profile <needs data: profile> --wait
  5. xcrun stapler staple "Voice Weave.app"
  [needs data: Developer ID identity / team ID, notarytool profile]
EOF
    exit 0 ;;
  *) echo "usage: $0 mock|real|realdev|release" >&2; exit 2 ;;
esac

if ! security find-identity -v -p codesigning | grep -q "$IDENTITY"; then
  echo "signing identity '$IDENTITY' not found; refusing to fall back to ad-hoc" >&2
  exit 1
fi

config_only() { flutter build macos --config-only --debug; }

xb() {
  xcrun xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
    -configuration Debug -destination platform=macOS,arch=arm64 \
    -derivedDataPath "$DD" -jobs 1 -disableAutomaticPackageResolution \
    -skipPackageUpdates CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGN_STYLE=Manual \
    DEVELOPMENT_TEAM= DART_DEFINES="$DEFINES"
}

config_only || exit 1
LOG="$(mktemp -t vwbuild)"
if ! xb 2>&1 | tee "$LOG"; then
  # Known flake: linker error on FlutterSecureStorageDarwinPlugin; regenerate and retry once.
  if grep -q FlutterSecureStorageDarwinPlugin "$LOG"; then
    echo "linker flake detected, retrying once" >&2
    config_only && xb || { rm -f "$LOG"; exit 1; }
  else
    rm -f "$LOG"; exit 1
  fi
fi
rm -f "$LOG"

APP="$DD/Build/Products/Debug/Voice Weave.app"
DR="$(codesign -d -r- "$APP" 2>&1 | grep designated)"
echo "$DR"
if echo "$DR" | grep -q cdhash; then
  echo "WARNING: designated requirement is cdhash-pinned; grants will not survive rebuilds."
else
  echo "OK: designated requirement is not cdhash-pinned."
fi
echo "Built (not launched): $APP"
