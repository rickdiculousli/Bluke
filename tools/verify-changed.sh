#!/bin/sh
set -eu

DRY_RUN=0
FILES_FILE=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --files-file)
      if [ "$#" -lt 2 ]; then
        printf 'verify-changed: --files-file requires a path\n' >&2
        exit 2
      fi
      FILES_FILE="$2"
      shift 2
      ;;
    *)
      printf 'Usage: %s [--dry-run] [--files-file <path>]\n' "$0" >&2
      exit 2
      ;;
  esac
done

REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$REPO_ROOT"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"
export JAVA_HOME="${JAVA_HOME:-$(mise where java@temurin-21)}"

FORCE_FULL=0
CHANGED_FILES=""

if [ -n "$FILES_FILE" ]; then
  CHANGED_FILES=$(sed '/^$/d' "$FILES_FILE")
elif [ "${VERIFY_CHANGED_FILES+set}" = "set" ]; then
  CHANGED_FILES=$(printf '%s\n' "$VERIFY_CHANGED_FILES" | sed '/^$/d')
else
  BASE_REF=""
  if git rev-parse --verify --quiet origin/main >/dev/null 2>&1; then
    BASE_REF="origin/main"
  elif git rev-parse --verify --quiet main >/dev/null 2>&1; then
    BASE_REF="main"
  fi

  if [ -z "$BASE_REF" ]; then
    FORCE_FULL=1
  else
    MERGE_BASE=$(git merge-base "$BASE_REF" HEAD 2>/dev/null || true)
    if [ -z "$MERGE_BASE" ]; then
      FORCE_FULL=1
    else
      CHANGED_FILES=$(
        {
          git diff --name-only "$MERGE_BASE" HEAD
          git diff --name-only --cached
          git diff --name-only
          git ls-files --others --exclude-standard
        } | sed '/^$/d' | sort -u
      )
    fi
  fi
fi

if [ "$FORCE_FULL" -eq 0 ] && [ -z "$CHANGED_FILES" ]; then
  FORCE_FULL=1
fi

RUN_ANDROID="none"
RUN_COMPANION=0

if [ "$FORCE_FULL" -eq 1 ]; then
  RUN_ANDROID="full"
  RUN_COMPANION=1
else
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    case "$path" in
      tools/verify-changed.sh)
        RUN_ANDROID="full"
        RUN_COMPANION=1
        ;;
      companion/*)
        RUN_COMPANION=1
        ;;
      app/*|build.gradle.kts|settings.gradle.kts|gradle/*|gradle.properties|gradlew|*.gradle.kts)
        if [ "$RUN_ANDROID" = "none" ]; then
          RUN_ANDROID="fast"
        fi
        if [ "$RUN_ANDROID" != "full" ]; then
          case "$path" in
            app/src/main/res/*|app/src/main/assets/*|app/src/main/AndroidManifest.xml|app/src/test/screenshots/*|\
            *.gradle.kts|gradle/*|gradle.properties|gradlew|app/proguard-rules.pro|\
            app/src/main/java/dev/arnv/bluke/ui/*|*Activity.kt)
              RUN_ANDROID="full"
              ;;
            *)
              if [ ! -f "$path" ]; then
                RUN_ANDROID="full"
              else
                case "$path" in
                  *.kt)
                    if grep -Eq '@Composable|RobolectricTestRunner|captureRoboImage|captureMatrix' "$path"; then
                      RUN_ANDROID="full"
                    fi
                    ;;
                esac
              fi
              ;;
          esac
        fi
        ;;
    esac
  done <<EOF
$CHANGED_FILES
EOF
fi

if [ "$RUN_ANDROID" = "none" ] && [ "$RUN_COMPANION" -eq 0 ]; then
  printf 'verify-changed: skip (no Android or companion/ changes)\n'
  exit 0
fi

if [ "$RUN_ANDROID" = "full" ]; then
  ANDROID_CMD="./gradlew --no-daemon -q assembleDebug testDebugUnitTest verifyRoborazziDebug"
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '%s\n' "$ANDROID_CMD"
  else
    printf 'verify-changed: %s\n' "$ANDROID_CMD"
    ./gradlew --no-daemon -q assembleDebug testDebugUnitTest verifyRoborazziDebug
  fi
elif [ "$RUN_ANDROID" = "fast" ]; then
  ANDROID_CMD="./gradlew --no-daemon -q fastTest"
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '%s\n' "$ANDROID_CMD"
  else
    printf 'verify-changed: %s\n' "$ANDROID_CMD"
    ./gradlew --no-daemon -q fastTest
  fi
fi

if [ "$RUN_COMPANION" -eq 1 ]; then
  COMPANION_CMD="(cd companion && mise exec rust@1.99.0 -- cargo test --workspace --features bluke-mirror/rig)"
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '%s\n' "$COMPANION_CMD"
  else
    printf 'verify-changed: %s\n' "$COMPANION_CMD"
    (cd companion && mise exec rust@1.99.0 -- cargo test --workspace --features bluke-mirror/rig)
  fi
fi
