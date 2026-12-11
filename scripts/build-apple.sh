#!/usr/bin/env bash
# Build what the Apple app needs, then generate its Xcode project:
#   scripts/build-apple.sh            the node and the frameworks, then app/Outpost.xcodeproj
#   scripts/build-apple.sh --project  only the Xcode project (after editing app/project.yml)
# Set OUTPOST_TEAM to the Apple Developer team ID to sign for devices and the
# App Store; without it the app is signed to run on this computer and in the
# simulator only.
# Needs Go, Node, Xcode and XcodeGen (brew install xcodegen). Downloads are
# checked against scripts/apple-pins.sh and kept in app/build/downloads.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/app"
FW="$APP/Frameworks"
CACHE="$APP/build/downloads"
# shellcheck source=apple-pins.sh
. "$ROOT/scripts/apple-pins.sh"
VERSION="${OUTPOST_VERSION:-$(sed -n 's/.*"version":"\([0-9.]*\)".*/\1/p' "$ROOT/site/public/releases/latest.json")}"
BUILD="${OUTPOST_BUILD:-1}"
GOBIN_DIR="$(go env GOPATH)/bin"
export PATH="$PATH:$GOBIN_DIR"

project() {
  [ -f "$APP/project.yml" ] || { echo "==> no app/project.yml yet; skipping the Xcode project"; return 0; }
  command -v xcodegen >/dev/null 2>&1 || { echo "XcodeGen is needed: brew install xcodegen" >&2; exit 1; }
  mkdir -p "$APP/build"
  if [ -n "${OUTPOST_TEAM:-}" ]; then
    printf 'CODE_SIGN_STYLE = Automatic\nDEVELOPMENT_TEAM = %s\n' "$OUTPOST_TEAM" > "$APP/build/Signing.xcconfig"
  else
    # No Apple Developer team yet: sign to run on this computer only.
    printf 'CODE_SIGN_STYLE = Manual\nCODE_SIGN_IDENTITY = -\nDEVELOPMENT_TEAM =\nPROVISIONING_PROFILE_SPECIFIER =\n' > "$APP/build/Signing.xcconfig"
  fi
  (cd "$APP" && OUTPOST_VERSION="$VERSION" OUTPOST_BUILD="$BUILD" xcodegen generate --quiet)
  echo "==> $APP/Outpost.xcodeproj (version $VERSION)"
}
if [ "${1:-}" = "--project" ]; then project; exit 0; fi

sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
fetch() { # url sha256 file
  mkdir -p "$CACHE"
  if [ ! -f "$CACHE/$3" ] || [ "$(sha "$CACHE/$3")" != "$2" ]; then
    echo "==> downloading $3"
    curl -fsSL --retry 3 -o "$CACHE/$3.part" "$1"
    mv "$CACHE/$3.part" "$CACHE/$3"
  fi
  [ "$(sha "$CACHE/$3")" = "$2" ] || { echo "$3 does not match its pinned SHA-256; not using it" >&2; rm -f "$CACHE/$3"; exit 1; }
}

echo "==> dashboard"
(cd "$ROOT/node/web" && npm ci --silent && node build.mjs)

echo "==> OutpostCore.xcframework (the node)"
go install "golang.org/x/mobile/cmd/gomobile@$GOMOBILE_VERSION" "golang.org/x/mobile/cmd/gobind@$GOMOBILE_VERSION"
mkdir -p "$FW"
rm -rf "$FW/OutpostCore.xcframework"
(cd "$ROOT/node/mobile" && gomobile bind -target=ios,iossimulator,macos -iosversion=17.0 -macosversion=14.0 \
   -trimpath -ldflags "-s -w" -o "$FW/OutpostCore.xcframework" .)

echo "==> CoreKiwix.xcframework $COREKIWIX_VERSION"
fetch "$COREKIWIX_URL" "$COREKIWIX_SHA256" "corekiwix-$COREKIWIX_VERSION.tar.gz"
rm -rf "$FW/CoreKiwix.xcframework" "$CACHE/corekiwix"
mkdir -p "$CACHE/corekiwix"
tar -xzf "$CACHE/corekiwix-$COREKIWIX_VERSION.tar.gz" -C "$CACHE/corekiwix"
mv "$CACHE/corekiwix/"*/lib/CoreKiwix.xcframework "$FW/"

echo "==> llama.xcframework $LLAMA_TAG"
fetch "$LLAMA_URL" "$LLAMA_SHA256" "llama-$LLAMA_TAG.zip"
rm -rf "$FW/llama.xcframework" "$CACHE/llama"
mkdir -p "$CACHE/llama"
(cd "$CACHE/llama" && unzip -q "$CACHE/llama-$LLAMA_TAG.zip")
mv "$CACHE/llama/build-apple/llama.xcframework" "$FW/"

echo "==> the test model"
fetch "$TEST_MODEL_URL" "$TEST_MODEL_SHA256" "test-model.gguf"
mkdir -p "$APP/build/test-model"
cp "$CACHE/test-model.gguf" "$APP/build/test-model/test-model.gguf"

project
