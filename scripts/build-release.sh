#!/usr/bin/env bash
#
# Build a distributable Release build of Reel and zip it up.
#
# The result runs on any compatible Mac WITHOUT Xcode. Because it is not
# notarized through Apple's paid Developer Program, the first launch needs a
# one-time "Open Anyway" in System Settings → Privacy & Security (see README).
# To remove that step entirely you'd need a $99/year Apple Developer Program
# membership and a notarization step (notarytool + stapler) added below.
#
# Usage:  ./scripts/build-release.sh
# Output: dist/Reel.zip   ← upload this to a GitHub Release.

set -euo pipefail
cd "$(dirname "$0")/.."

APP_PATH="build/Build/Products/Release/Reel.app"

# Regenerate the Xcode project from project.yml if XcodeGen is installed
# (the project is also committed, so this is optional).
if command -v xcodegen >/dev/null 2>&1; then
  echo "▶︎ Regenerating Xcode project…"
  xcodegen generate
fi

echo "▶︎ Building Release…"
xcodebuild -project Reel.xcodeproj -scheme Reel -configuration Release \
  -derivedDataPath build \
  CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
  build

# Reuse the installed app's identity and designated requirement so rebuilding
# does not change the identity associated with its macOS privacy permissions.
# REEL_SIGNING_IDENTITY explicitly overrides this choice. On a fresh install,
# prefer Apple Development, then fall back to a stable ad-hoc requirement.
REEL_LOCAL_SIGNING_IDENTITY="${REEL_SIGNING_IDENTITY:-}"
REEL_INSTALLED_APP="${REEL_INSTALLED_APP:-/Applications/Reel.app}"
REEL_INSTALLED_REQUIREMENT=""
REEL_REQUIREMENT_ARGS=()

if [[ -z "$REEL_LOCAL_SIGNING_IDENTITY" && -d "$REEL_INSTALLED_APP" ]]; then
  REEL_INSTALLED_SIGNATURE="$(codesign -d -r- --verbose=2 "$REEL_INSTALLED_APP" 2>&1)"
  REEL_INSTALLED_REQUIREMENT="$(
    sed -n 's/^designated => //p' <<< "$REEL_INSTALLED_SIGNATURE"
  )"
  if [[ -z "$REEL_INSTALLED_REQUIREMENT" ]]; then
    echo "Could not read the installed Reel signing requirement." >&2
    exit 1
  fi
  REEL_REQUIREMENT_ARGS=(--requirements "=designated => $REEL_INSTALLED_REQUIREMENT")
  if [[ "$REEL_INSTALLED_SIGNATURE" == *"Signature=adhoc"* ]]; then
    REEL_LOCAL_SIGNING_IDENTITY="-"
  else
    REEL_CERT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/reel-signing.XXXXXX")"
    trap 'rm -rf "$REEL_CERT_DIR"' EXIT
    codesign -d --extract-certificates="$REEL_CERT_DIR/cert" "$REEL_INSTALLED_APP"
    REEL_INSTALLED_CERT="$(shasum -a 1 "$REEL_CERT_DIR/cert0" | awk '{print toupper($1)}')"
    REEL_LOCAL_SIGNING_IDENTITY="$(
      security find-identity -v -p codesigning |
        awk -v certificate="$REEL_INSTALLED_CERT" '$2 == certificate {print $2; exit}'
    )"
    if [[ -z "$REEL_LOCAL_SIGNING_IDENTITY" ]]; then
      echo "The installed Reel signing identity is unavailable. Keep its certificate and private key in Keychain before rebuilding." >&2
      exit 1
    fi
  fi
  echo "▶︎ Preserving the installed Reel signing identity…"
fi

if [[ -z "$REEL_LOCAL_SIGNING_IDENTITY" ]] && command -v security >/dev/null 2>&1; then
  REEL_LOCAL_SIGNING_IDENTITY="$(
    security find-identity -v -p codesigning |
      awk '/"Apple Development:/{print $2; exit}'
  )"
fi

if [[ -n "$REEL_LOCAL_SIGNING_IDENTITY" ]]; then
  echo "▶︎ Signing Reel…"
  codesign --force --deep --sign "$REEL_LOCAL_SIGNING_IDENTITY" \
    --options runtime \
    ${REEL_REQUIREMENT_ARGS[@]+"${REEL_REQUIREMENT_ARGS[@]}"} \
    --preserve-metadata=entitlements \
    "$APP_PATH"
else
  STABLE_REQUIREMENT='=designated => identifier "com.gamojo.reel"'
  echo "▶︎ Applying stable ad-hoc signing requirement…"
  codesign --force --deep --sign - --options runtime \
    --requirements "$STABLE_REQUIREMENT" \
    --preserve-metadata=entitlements \
    "$APP_PATH"
fi
codesign --verify --deep --strict "$APP_PATH"
if [[ -n "$REEL_INSTALLED_REQUIREMENT" ]]; then
  codesign --verify --strict -R "=$REEL_INSTALLED_REQUIREMENT" "$APP_PATH"
fi

echo "▶︎ Packaging…"
mkdir -p dist
rm -f dist/Reel.zip
ditto -c -k --keepParent "$APP_PATH" dist/Reel.zip

echo "✓ Done → dist/Reel.zip ($(du -h dist/Reel.zip | cut -f1))"
