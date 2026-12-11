#!/usr/bin/env bash
# Build, sign and upload the Apple app to App Store Connect (TestFlight):
#   scripts/release-apple.sh 1.6.0
# Run it from a checkout of the release's tag (git checkout v1.6.0), after
# scripts/release.sh. It needs:
#   OUTPOST_TEAM        the Apple Developer team ID (10 characters); read from
#                       ~/.config/outpost-release/apple-team when not set
#   OUTPOST_ASC_KEY_ID  an App Store Connect API key's ID, whose file is
#                       ~/.config/outpost-release/AuthKey_<ID>.p8
#   OUTPOST_ASC_ISSUER  that key's issuer ID
# The two key settings are read from ~/.config/outpost-release/app-store-connect
# (lines OUTPOST_ASC_KEY_ID=... and OUTPOST_ASC_ISSUER=...) when not set.
# Exports are signed by hand (the key's role cannot use Xcode's cloud signing)
# with the team's Apple Distribution and Mac Installer Distribution
# certificates in the login keychain, and the App Store profiles named
# OUTPOST_PROFILE_IOS and OUTPOST_PROFILE_MAC (defaults below), all made once
# through the App Store Connect API (app/BLOCKERS.md, B8).
# The iPhone and iPad app and the Mac app are uploaded as one app record.
# Nothing here goes into the repository; nothing in CI holds these.
set -euo pipefail
VERSION="${1:?usage: scripts/release-apple.sh VERSION}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.3" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/app"
need() { [ -n "${!1:-}" ] || { echo "$1 is not set (see the top of this script, and app/BLOCKERS.md)" >&2; exit 1; }; }
TEAM_FILE="$HOME/.config/outpost-release/apple-team"
if [ -z "${OUTPOST_TEAM:-}" ] && [ -f "$TEAM_FILE" ]; then OUTPOST_TEAM="$(tr -d '[:space:]' < "$TEAM_FILE")"; fi
ASC_FILE="$HOME/.config/outpost-release/app-store-connect"
if [ -f "$ASC_FILE" ]; then
  [ -n "${OUTPOST_ASC_KEY_ID:-}" ] || OUTPOST_ASC_KEY_ID="$(sed -n 's/^OUTPOST_ASC_KEY_ID=//p' "$ASC_FILE")"
  [ -n "${OUTPOST_ASC_ISSUER:-}" ] || OUTPOST_ASC_ISSUER="$(sed -n 's/^OUTPOST_ASC_ISSUER=//p' "$ASC_FILE")"
fi
need OUTPOST_TEAM
need OUTPOST_ASC_KEY_ID
need OUTPOST_ASC_ISSUER
KEY="$HOME/.config/outpost-release/AuthKey_${OUTPOST_ASC_KEY_ID}.p8"
[ -f "$KEY" ] || { echo "no App Store Connect key at $KEY" >&2; exit 1; }
tag="$(git -C "$ROOT" describe --tags --exact-match 2>/dev/null || true)"
[ "$tag" = "v$VERSION" ] || { echo "check out tag v$VERSION first (now at ${tag:-no tag})" >&2; exit 1; }
[ -z "$(git -C "$ROOT" status --porcelain)" ] || { echo "the checkout has changes; release from a clean tag" >&2; exit 1; }

# The build number only goes up: minutes since 2026, enough for one a minute.
BUILD="$(( ($(date -u +%s) - 1767225600) / 60 ))"
export OUTPOST_VERSION="$VERSION" OUTPOST_BUILD="$BUILD" OUTPOST_TEAM
"$ROOT/scripts/build-apple.sh"

OUT="$APP/build/release-$VERSION"
rm -rf "$OUT" && mkdir -p "$OUT"
PROFILE_IOS="${OUTPOST_PROFILE_IOS:-Outpost App Store (iOS)}"
PROFILE_MAC="${OUTPOST_PROFILE_MAC:-Outpost App Store (Mac)}"
for platform in iOS macOS; do
  opts="$OUT/ExportOptions-$platform.plist"
  cp "$APP/ExportOptions.plist" "$opts"
  /usr/libexec/PlistBuddy -c "Set :teamID $OUTPOST_TEAM" -c "Add :provisioningProfiles dict" "$opts"
  if [ "$platform" = iOS ]; then
    /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:org.projectoutpost.app string $PROFILE_IOS" "$opts"
  else
    /usr/libexec/PlistBuddy -c "Add :provisioningProfiles:org.projectoutpost.app string $PROFILE_MAC" \
      -c "Add :installerSigningCertificate string 3rd Party Mac Developer Installer" "$opts"
  fi
done
auth=(-allowProvisioningUpdates -authenticationKeyPath "$KEY" -authenticationKeyID "$OUTPOST_ASC_KEY_ID" -authenticationKeyIssuerID "$OUTPOST_ASC_ISSUER")

for platform in iOS macOS; do
  echo "==> $platform: archive"
  xcodebuild -project "$APP/Outpost.xcodeproj" -scheme Outpost -configuration Release \
    -destination "generic/platform=$platform" -archivePath "$OUT/Outpost-$platform.xcarchive" "${auth[@]}" archive \
    > "$OUT/archive-$platform.log" 2>&1 || { tail -30 "$OUT/archive-$platform.log"; exit 1; }
  echo "==> $platform: export and upload"
  xcodebuild -exportArchive -archivePath "$OUT/Outpost-$platform.xcarchive" -exportOptionsPlist "$OUT/ExportOptions-$platform.plist" \
    -exportPath "$OUT/export-$platform" "${auth[@]}" > "$OUT/export-$platform.log" 2>&1 || { tail -30 "$OUT/export-$platform.log"; exit 1; }
done
echo "==> uploaded $VERSION ($BUILD). It appears in TestFlight once App Store Connect has processed it."
find "$OUT" -maxdepth 2 \( -name '*.ipa' -o -name '*.pkg' \) -exec shasum -a 256 {} \;
