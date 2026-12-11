#!/usr/bin/env bash
# Run the Apple app's tests, with the end-to-end fixture served on this machine:
#   scripts/test-apple.sh [iphone|ipad|mac]...      (default: all three)
# Needs what scripts/build-apple.sh needs; run that first. Build products go
# to $OUTPOST_DERIVED_DATA (default /tmp/outpost-dd): outside any folder
# iCloud Drive syncs, where a failing test can hang (app/README.md).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DD="${OUTPOST_DERIVED_DATA:-/tmp/outpost-dd}"
WORK="$(mktemp -d)"
cleanup() {
  if [ -n "${FIXTURE_PID:-}" ]; then kill "$FIXTURE_PID" 2>/dev/null; wait "$FIXTURE_PID" 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# The fixture: a signed catalog, an archive, a planet map and the test
# model. A fresh one for each destination: the end-to-end test makes it act
# as if the internet had gone.
(cd "$ROOT/node/mobile" && go build -o "$WORK/apple-fixture" ./cmd/apple-fixture)
start_fixture() {
  if [ -n "${FIXTURE_PID:-}" ]; then kill "$FIXTURE_PID" 2>/dev/null; wait "$FIXTURE_PID" 2>/dev/null || true; fi
  rm -rf "$WORK/fixture" "$WORK/fixture.env"
  "$WORK/apple-fixture" -dir "$WORK/fixture" -zim "$ROOT/app/OutpostTests/Fixtures/small.zim" \
    -model "$ROOT/app/build/test-model/test-model.gguf" -env "$WORK/fixture.env" > "$WORK/fixture.log" 2>&1 &
  FIXTURE_PID=$!
  for _ in $(seq 50); do [ -s "$WORK/fixture.env" ] && break; sleep 0.2; done
  [ -s "$WORK/fixture.env" ] || { cat "$WORK/fixture.log"; echo "the fixture did not start" >&2; exit 1; }
  # shellcheck disable=SC1091
  . "$WORK/fixture.env"
  export TEST_RUNNER_OUTPOST_FIXTURE_URL="$OUTPOST_FIXTURE_URL" TEST_RUNNER_OUTPOST_FIXTURE_KEY="$OUTPOST_FIXTURE_KEY"
}

destination() {
  case "$1" in
    iphone) echo "platform=iOS Simulator,name=${OUTPOST_IPHONE:-iPhone 17},OS=latest" ;;
    ipad) echo "platform=iOS Simulator,name=${OUTPOST_IPAD:-iPad Pro 13-inch (M5)},OS=latest" ;;
    mac) echo "platform=macOS" ;;
    *) echo "unknown destination $1" >&2; exit 2 ;;
  esac
}
status=0
for d in "${@:-iphone ipad mac}"; do
  for one in $d; do
    echo "==> $one"
    start_fixture
    log="${TMPDIR:-/tmp}/outpost-test-$one.log"
    if ! xcodebuild -project "$ROOT/app/Outpost.xcodeproj" -scheme Outpost -destination "$(destination "$one")" \
         -derivedDataPath "$DD" test > "$log" 2>&1; then
      status=1
      grep -E "error: |failed \(|TEST FAILED" "$log" | head -20
    else
      grep -E "Executed [0-9]+ tests" "$log" | tail -1
    fi
    grep -E "skipped|\[outpost test\]" "$log" | grep -v "^Test Suite" | head -12 || true
    echo "    log: $log"
  done
done
exit $status
