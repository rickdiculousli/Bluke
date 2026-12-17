#!/bin/sh
# Builds Bluke's debug APK on k16, publishes it to Helm via helm-publish-apk,
# and verifies Helm serves the new build over Tailscale HTTPS.
# Run from the main checkout after landing on main:
#   sh ~/repos/Bluke/deploy/deploy.sh --notes "Short summary"
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
export PATH

NOTES=""
VERSION=""
NOTIFY=1

usage() {
  cat <<'EOF'
Usage:
  deploy/deploy.sh [--notes <text>] [--version <ver>] [--no-notify]

Options:
  --notes <text>     Release notes for Helm and the push notification (default: HEAD commit subject)
  --version <ver>    Override Helm version string (default: <versionName>-debug.<short-sha>)
  --no-notify        Skip the Helm Web Push notification
  -h, --help         Show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --notes)
      [ $# -ge 2 ] || { echo "deploy/deploy.sh: --notes requires a value" >&2; exit 2; }
      NOTES=$2
      shift 2
      ;;
    --version)
      [ $# -ge 2 ] || { echo "deploy/deploy.sh: --version requires a value" >&2; exit 2; }
      VERSION=$2
      shift 2
      ;;
    --no-notify)
      NOTIFY=0
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "deploy/deploy.sh: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

PUBLISH_BIN=$(command -v helm-publish-apk || true)
if [ -z "$PUBLISH_BIN" ] || [ ! -x "$PUBLISH_BIN" ]; then
  echo "deploy/deploy.sh: helm-publish-apk not found in PATH or ~/.local/bin (deploy ~/repos/helm first)" >&2
  exit 1
fi

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"
if [ -z "${JAVA_HOME:-}" ]; then
  JAVA_HOME=$(mise where java@temurin-21)
  export JAVA_HOME
fi

(cd "$ROOT" && ./gradlew --no-daemon -q assembleDebug)

APK="$ROOT/app/build/outputs/apk/debug/app-debug.apk"
META="$ROOT/app/build/outputs/apk/debug/output-metadata.json"
if [ ! -f "$APK" ]; then
  echo "deploy/deploy.sh: expected APK not found at $APK" >&2
  exit 1
fi

COMMIT=$(git -C "$ROOT" rev-parse --short HEAD)
DIRTY=$(git -C "$ROOT" status --porcelain)

if [ -z "$VERSION" ]; then
  VERSION_NAME=""
  if [ -f "$META" ]; then
    VERSION_NAME=$(node -e '
      const fs = require("fs");
      try {
        const meta = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
        const name = meta.elements?.[0]?.versionName;
        if (typeof name === "string" && name.trim()) process.stdout.write(name.trim());
      } catch {}
    ' "$META")
  fi
  if [ -n "$VERSION_NAME" ]; then
    VERSION="${VERSION_NAME}-debug.${COMMIT}"
  else
    VERSION="debug.${COMMIT}"
  fi
  if [ -n "$DIRTY" ]; then
    VERSION="${VERSION}-dirty"
  fi
fi

if [ -z "$NOTES" ]; then
  NOTES=$(git -C "$ROOT" log -1 --pretty=%s)
fi

if [ "$NOTIFY" -eq 1 ]; then
  PUBLISH_OUT=$("$PUBLISH_BIN" bluke "$APK" --version "$VERSION" --commit "$COMMIT" --notes "$NOTES" --notify)
else
  PUBLISH_OUT=$("$PUBLISH_BIN" bluke "$APK" --version "$VERSION" --commit "$COMMIT" --notes "$NOTES")
fi
printf '%s\n' "$PUBLISH_OUT"

PUBLIC_URL="${HELM_PUBLIC_URL:-https://k16.tail227c11.ts.net:8443}"
PUBLIC_URL="${PUBLIC_URL%/}"
EXPECTED_FILE=$(printf '%s\n' "$PUBLISH_OUT" | sed -n '1s/^Published \([^ ]*\) .*/\1/p')
if [ -z "$EXPECTED_FILE" ]; then
  EXPECTED_FILE="bluke-${VERSION}.apk"
fi

APKS_JSON=$(curl -fsS "${PUBLIC_URL}/api/apks") || {
  echo "deploy/deploy.sh: ${PUBLIC_URL}/api/apks did not answer" >&2
  exit 1
}

if ! printf '%s' "$APKS_JSON" | node -e '
  const fs = require("fs");
  const expected = process.argv[1];
  const data = JSON.parse(fs.readFileSync(0, "utf8"));
  const group = (data.apps || []).find(a => a.app === "bluke");
  const match = group?.versions?.find(v => v.filename === expected);
  if (!match) {
    console.error(`deploy/deploy.sh: ${expected} not listed by ${process.argv[2]}/api/apks`);
    process.exit(1);
  }
' "$EXPECTED_FILE" "$PUBLIC_URL"; then
  exit 1
fi

echo "Bluke ${VERSION} (${COMMIT}) is live at ${PUBLIC_URL}/#/box/apks"
