#!/usr/bin/env bash
set -e
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$DIR/.." && pwd)"

BUILD_TIMESTAMP="$(date +%s)"
GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo '')"

mkdir -p "$ROOT_DIR/bin"
echo "{\"build_number\": \"$BUILD_TIMESTAMP\", \"git_commit\": \"$GIT_COMMIT\", \"timestamp\": $BUILD_TIMESTAMP}" > "$ROOT_DIR/bin/.server_build_version.json"

echo "🤖 [SERVER BUILD] Building WTT Server APK (versionCode: $BUILD_TIMESTAMP)"
source "$ROOT_DIR/scripts/ram_guard.sh"
wtt_acquire_heavy_lock "build_server"
wtt_wait_for_ram --build --label build_server
wtt_configure_gradle_env
FLUTTER_BIN="flutter"
if [[ -x "$HOME/Build/flutter/bin/flutter" ]]; then
    FLUTTER_BIN="$HOME/Build/flutter/bin/flutter"
fi
cd "$DIR"
BUILD_NAME="${BUILD_NAME:-1.0.0}"
"$FLUTTER_BIN" build apk --release \
    --build-name="$BUILD_NAME" \
    --build-number="$BUILD_TIMESTAMP" \
    --dart-define=BUILD_TIMESTAMP="$BUILD_TIMESTAMP" \
    --dart-define=GIT_COMMIT="$GIT_COMMIT"

cp "$DIR/build/app/outputs/flutter-apk/app-release.apk" "$ROOT_DIR/bin/wtt-server.apk"
echo "✅ Built $ROOT_DIR/bin/wtt-server.apk"
