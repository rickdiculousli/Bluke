#!/bin/sh
set -eu

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$REPO_ROOT/tools/verify-changed.sh"

CMD_FULL_ANDROID="./gradlew --no-daemon -q assembleDebug testDebugUnitTest verifyRoborazziDebug"
CMD_FAST_ANDROID="./gradlew --no-daemon -q fastTest"
CMD_COMPANION="(cd companion && mise exec rust@1.99.0 -- cargo test --workspace --features bluke-mirror/rig)"
MSG_SKIP="verify-changed: skip (no Android or companion/ changes)"

FAILURES=0

assert_eq() {
  name="$1"
  expected="$2"
  actual="$3"
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL: %s\n  expected:\n%s\n  actual:\n%s\n' "$name" "$expected" "$actual" >&2
    FAILURES=$((FAILURES + 1))
  else
    printf 'PASS: %s\n' "$name"
  fi
}

run_case() {
  name="$1"
  files="$2"
  expected="$3"
  actual=$(VERIFY_CHANGED_FILES="$files" sh "$SCRIPT" --dry-run)
  assert_eq "$name" "$expected" "$actual"
}

run_case "companion-only" \
  "companion/Cargo.toml" \
  "$CMD_COMPANION"

run_case "pure-kotlin-bluetooth" \
  "app/src/main/java/dev/arnv/bluke/bluetooth/HidLifecycle.kt" \
  "$CMD_FAST_ANDROID"

run_case "pure-kotlin-unit-test" \
  "app/src/test/java/dev/arnv/bluke/mirror/MirrorProtocolTest.kt" \
  "$CMD_FAST_ANDROID"

run_case "ui-compose-file" \
  "app/src/main/java/dev/arnv/bluke/ui/HomeScreen.kt" \
  "$CMD_FULL_ANDROID"

run_case "activity-file" \
  "app/src/main/java/dev/arnv/bluke/MainActivity.kt" \
  "$CMD_FULL_ANDROID"

run_case "robolectric-screenshot-test-outside-ui" \
  "app/src/test/java/dev/arnv/bluke/HelpScreenshotTest.kt" \
  "$CMD_FULL_ANDROID"

run_case "android-res" \
  "app/src/main/res/values/strings.xml" \
  "$CMD_FULL_ANDROID"

run_case "gradle-properties" \
  "gradle.properties" \
  "$CMD_FULL_ANDROID"

run_case "app-build-gradle-kts" \
  "app/build.gradle.kts" \
  "$CMD_FULL_ANDROID"

run_case "deleted-kotlin-failsafe" \
  "app/src/main/java/dev/arnv/bluke/bluetooth/NonExistentDeleted.kt" \
  "$CMD_FULL_ANDROID"

run_case "pure-kotlin-plus-companion" \
  "app/src/main/java/dev/arnv/bluke/bluetooth/HidLifecycle.kt
companion/Cargo.toml" \
  "$CMD_FAST_ANDROID
$CMD_COMPANION"

run_case "verify-changed-self-edit" \
  "tools/verify-changed.sh" \
  "$CMD_FULL_ANDROID
$CMD_COMPANION"

run_case "docs-only" \
  "README.md
docs/proposals/README.md" \
  "$MSG_SKIP"

run_case "clean-main-empty-diff" \
  "" \
  "$CMD_FULL_ANDROID
$CMD_COMPANION"

TMP_LIST=$(mktemp)
trap 'rm -f "$TMP_LIST"' EXIT

printf 'app/src/main/java/dev/arnv/bluke/bluetooth/HidLifecycle.kt\n' >"$TMP_LIST"
ACTUAL_FILE_MODE=$(sh "$SCRIPT" --dry-run --files-file "$TMP_LIST")
assert_eq "files-file-pure-kotlin" "$CMD_FAST_ANDROID" "$ACTUAL_FILE_MODE"

: >"$TMP_LIST"
ACTUAL_EMPTY_FILE=$(sh "$SCRIPT" --dry-run --files-file "$TMP_LIST")
assert_eq "files-file-empty-clean-main" "$CMD_FULL_ANDROID
$CMD_COMPANION" "$ACTUAL_EMPTY_FILE"

if [ "$FAILURES" -gt 0 ]; then
  printf '%d test(s) failed\n' "$FAILURES" >&2
  exit 1
fi

printf 'All verify-changed tests passed.\n'
