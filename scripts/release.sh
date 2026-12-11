#!/usr/bin/env bash
# Build, sign and stage an Outpost release into site/public/releases/.
#   scripts/release.sh 1.0.0
# Builds for Linux and macOS, on Intel/AMD and ARM, and for 64-bit Windows
# (an ARM PC with Windows 11 runs that build too).
# Needs Go, Node, zip and the release key (~/.config/outpost-release/release_ed25519).
set -euo pipefail
VERSION="${1:?usage: scripts/release.sh VERSION}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like 1.2.3" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
KEY="${OUTPOST_RELEASE_KEY:-$HOME/.config/outpost-release/release_ed25519}"
OUT="$ROOT/site/public/releases/v$VERSION"
[ -f "$KEY" ] || { echo "release key not found at $KEY" >&2; exit 1; }

echo "==> dashboard"
(cd "$ROOT/node/web" && npm ci --silent && npx tsc --noEmit && node build.mjs)
echo "==> tests"
(cd "$ROOT/node" && go vet ./... && GOOS=windows go vet ./... && GOOS=ios GOARCH=arm64 go build ./internal/... && go test -count=1 ./...)
command -v zip >/dev/null 2>&1 || { echo "zip is needed to pack the Windows build" >&2; exit 1; }

rm -rf "$OUT" && mkdir -p "$OUT"
BUILD="$(mktemp -d)"; trap 'rm -rf "$BUILD"' EXIT
FILES=""
for target in linux/amd64 linux/arm64 darwin/amd64 darwin/arm64 windows/amd64; do
  os="${target%/*}"; arch="${target#*/}"; name="outpost-$VERSION-$os-$arch.tar.gz"
  echo "==> $os/$arch"
  mkdir -p "$BUILD/$os-$arch"
  if [ "$os" = windows ]; then
    # Windows gets a .zip, which it can unpack without help. The same care
    # for a reproducible archive: fixed time (zip stores local time, so UTC),
    # no extra fields.
    name="outpost-$VERSION-$os-$arch.zip"
    (cd "$ROOT/node" && CGO_ENABLED=0 GOOS=$os GOARCH=$arch go build -trimpath -buildvcs=false \
       -ldflags "-s -w -buildid= -X main.version=$VERSION" -o "$BUILD/$os-$arch/outpost.exe" ./cmd/outpost)
    (cd "$BUILD/$os-$arch" && TZ=UTC touch -t 200001010000 outpost.exe && TZ=UTC zip -X -q -9 "$OUT/$name" outpost.exe)
    FILES="$FILES${FILES:+,}\"$name\""
    continue
  fi
  # Go signs Apple Silicon binaries itself (ad hoc), which is all macOS asks
  # of a program that was not downloaded through a browser.
  (cd "$ROOT/node" && CGO_ENABLED=0 GOOS=$os GOARCH=$arch go build -trimpath -buildvcs=false \
     -ldflags "-s -w -buildid= -X main.version=$VERSION" -o "$BUILD/$os-$arch/outpost" ./cmd/outpost)
  # Reproducible archive: fixed owner, mode and time.
  touch -t 200001010000 "$BUILD/$os-$arch/outpost"
  tar --format=ustar --uid 0 --gid 0 --uname "" --gname "" --numeric-owner -C "$BUILD/$os-$arch" -cf - outpost 2>/dev/null \
    | gzip -9n > "$OUT/$name" || {
      # BSD tar spelling
      (cd "$BUILD/$os-$arch" && touch -t 200001010000 outpost && tar --uid 0 --gid 0 --uname root --gname root -cf - outpost) | gzip -9n > "$OUT/$name"; }
  FILES="$FILES${FILES:+,}\"$name\""
done
(cd "$OUT" && shasum -a 256 outpost-*.tar.gz outpost-*.zip > SHA256SUMS)
ssh-keygen -Y sign -q -f "$KEY" -n outpost-release "$OUT/SHA256SUMS"
printf 'outpost-release %s\n' "$(cat "$KEY.pub")" > "$BUILD/allowed"
ssh-keygen -Y verify -f "$BUILD/allowed" -I outpost-release -n outpost-release -s "$OUT/SHA256SUMS.sig" < "$OUT/SHA256SUMS" >/dev/null
cat > "$ROOT/site/public/releases/latest.json" <<JSON
{"version":"$VERSION","date":"$(date -u +%Y-%m-%d)","files":[$FILES]}
JSON
rm -f "$ROOT/site/public/releases/latest.json.sig"
ssh-keygen -Y sign -q -f "$KEY" -n outpost-release-index "$ROOT/site/public/releases/latest.json"
cp "$ROOT/install/install.sh" "$ROOT/site/public/install.sh"
cp "$ROOT/install/install.ps1" "$ROOT/site/public/install.ps1"
echo "==> staged $OUT"
echo "==> commit this, then: git tag v$VERSION && git push origin main v$VERSION"
echo "==> and for the Apple app, from that tag: scripts/release-apple.sh $VERSION"
cat "$OUT/SHA256SUMS"
