#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

FLUTTER_BIN="flutter"
if [ -x "$HOME/Build/flutter/bin/flutter" ]; then
    FLUTTER_BIN="$HOME/Build/flutter/bin/flutter"
fi

ROOT_DIR="$(dirname "$DIR")"
source "$ROOT_DIR/scripts/ram_guard.sh"
wtt_acquire_heavy_lock "build_android"
FLAVOR="github"
BUILD_FORMAT="apk"
TARGET_ABI=""
TARGET_TAG=""
BUILD_TYPE="release"
DO_INSTALL=false

for arg in "$@"; do
    case "$arg" in
        --play)
            FLAVOR="play"
            ;;
        --github)
            FLAVOR="github"
            ;;
        --aab)
            BUILD_FORMAT="aab"
            ;;
        --pixel9|--arm64)
            TARGET_ABI="android-arm64"
            TARGET_TAG="pixel9"
            ;;
        --tv|--android-tv)
            TARGET_ABI="android-arm,android-arm64"
            TARGET_TAG="tv"
            ;;
        --tv-universal)
            TARGET_ABI=""
            TARGET_TAG="tv"
            ;;
        --x64|--emulator)
            TARGET_ABI="android-x64"
            TARGET_TAG="emulator"
            ;;
        --universal)
            TARGET_ABI=""
            TARGET_TAG=""
            ;;
        --debug)
            BUILD_TYPE="debug"
            ;;
        --install)
            DO_INSTALL=true
            ;;
        *)
            echo "Usage: ./build_android.sh [--play|--github] [--aab] [--tv|--tv-universal|--pixel9|--x64|--universal] [--debug] [--install]"
            exit 1
            ;;
    esac
done

if [ "$BUILD_FORMAT" = "aab" ] && [ "$DO_INSTALL" = true ]; then
    echo "Error: --install cannot be used with --aab. Build an APK instead."
    exit 1
fi

if [ "$FLAVOR" = "play" ]; then
    PLAY_STORE_BUILD="true"
else
    PLAY_STORE_BUILD="false"
fi

if [ "$BUILD_FORMAT" = "aab" ]; then
    if [ "$BUILD_TYPE" = "debug" ]; then
        OUTPUT_NAME="wtt-organizer-${FLAVOR}-debug.aab"
    else
        OUTPUT_NAME="wtt-organizer-${FLAVOR}.aab"
    fi
elif [ "$FLAVOR" = "github" ]; then
    if [ "$BUILD_TYPE" = "debug" ]; then
        if [ -n "$TARGET_TAG" ]; then
            OUTPUT_NAME="wtt-organizer-${TARGET_TAG}-debug.apk"
        else
            OUTPUT_NAME="wtt-organizer.apk"
        fi
    elif [ -n "$TARGET_TAG" ]; then
        OUTPUT_NAME="wtt-organizer-${TARGET_TAG}.apk"
    else
        OUTPUT_NAME="wtt-organizer-release.apk"
    fi
else
    if [ "$BUILD_TYPE" = "debug" ]; then
        if [ -n "$TARGET_TAG" ]; then
            OUTPUT_NAME="wtt-organizer-play-${TARGET_TAG}-debug.apk"
        else
            OUTPUT_NAME="wtt-organizer-play-debug.apk"
        fi
    elif [ -n "$TARGET_TAG" ]; then
        OUTPUT_NAME="wtt-organizer-play-${TARGET_TAG}.apk"
    else
        OUTPUT_NAME="wtt-organizer-play.apk"
    fi
fi

if [ "$FLAVOR" = "github" ]; then
    "$DIR/download_mpv_v41.sh"

    # Enforce InitializerIsolate on Android to prevent Dart FFI trampoline crash on 32-bit ARM (XGIMI TV)
    python3 - << 'PYEOF'
import glob, os
for p in glob.glob(os.path.expanduser("~/.pub-cache/hosted/pub.dev/media_kit-*/lib/src/player/native/core/execmem_restriction.dart")):
    with open(p) as f:
        src = f.read()
    if "Platform.isAndroid) return true;" not in src:
        src = src.replace("bool _checkIfExecmemRestricted() {\n  if (Platform.isLinux || Platform.isAndroid) {", "bool _checkIfExecmemRestricted() {\n  if (Platform.isAndroid) return true;\n  if (Platform.isLinux || Platform.isAndroid) {")
        with open(p, "w") as f:
            f.write(src)
PYEOF
fi

echo "=================================================="
echo "🤖 [ANDROID BUILD] Building WTT Organizer"
echo "   Flavor: $FLAVOR | Format: $BUILD_FORMAT | Mode: $BUILD_TYPE | ABI: ${TARGET_ABI:-universal} | Target: $OUTPUT_NAME"
echo "=================================================="

BUILD_TIMESTAMP="$(date +%s)"
GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo '')"

BUILD_ARGS=()
if [ "$BUILD_FORMAT" = "aab" ]; then
    BUILD_ARGS+=("appbundle")
else
    BUILD_ARGS+=("apk")
fi

BUILD_NAME="${BUILD_NAME:-1.0.0}"
BUILD_ARGS+=("--flavor" "$FLAVOR" "--${BUILD_TYPE}" "--build-name=$BUILD_NAME" "--build-number=$BUILD_TIMESTAMP" "--dart-define=BUILD_TIMESTAMP=$BUILD_TIMESTAMP" "--dart-define=GIT_COMMIT=$GIT_COMMIT" "--dart-define=IS_PLAY_STORE=$PLAY_STORE_BUILD")

if [ "$BUILD_FORMAT" = "apk" ] && [ -n "$TARGET_ABI" ]; then
    BUILD_ARGS+=("--target-platform" "$TARGET_ABI")
fi

if [ "$BUILD_FORMAT" = "apk" ] && [ "$TARGET_TAG" = "tv" ]; then
    BUILD_ARGS+=("--dart-define=IS_TV=true")
fi

if [ -f "$DIR/.env" ]; then
    set -a
    source "$DIR/.env"
    set +a
fi
if [ -n "${SUPABASE_OAUTH_CLIENT_ID:-}" ]; then
    BUILD_ARGS+=("--dart-define=SUPABASE_OAUTH_CLIENT_ID=$SUPABASE_OAUTH_CLIENT_ID")
fi

wtt_wait_for_ram --build --label build_android
wtt_configure_gradle_env

"$FLUTTER_BIN" build "${BUILD_ARGS[@]}"

# Copy output artifact to bin/
mkdir -p "$ROOT_DIR/bin"
if [ "$BUILD_FORMAT" = "aab" ]; then
    if [ "$BUILD_TYPE" = "release" ]; then
        SOURCE_ARTIFACT="$DIR/build/app/outputs/bundle/${FLAVOR}Release/app-${FLAVOR}-release.aab"
    else
        SOURCE_ARTIFACT="$DIR/build/app/outputs/bundle/${FLAVOR}Debug/app-${FLAVOR}-debug.aab"
    fi
else
    if [ "$BUILD_TYPE" = "release" ]; then
        SOURCE_ARTIFACT="$DIR/build/app/outputs/flutter-apk/app-${FLAVOR}-release.apk"
    else
        SOURCE_ARTIFACT="$DIR/build/app/outputs/flutter-apk/app-${FLAVOR}-debug.apk"
    fi
fi

DEST_ARTIFACT="$ROOT_DIR/bin/$OUTPUT_NAME"
cp "$SOURCE_ARTIFACT" "$DEST_ARTIFACT"

STAMP_JSON="{\"build_number\": \"$BUILD_TIMESTAMP\", \"git_commit\": \"$GIT_COMMIT\", \"timestamp\": $BUILD_TIMESTAMP, \"apk\": \"$OUTPUT_NAME\", \"flavor\": \"$FLAVOR\"}"
echo "$STAMP_JSON" > "$ROOT_DIR/bin/.${OUTPUT_NAME}.version.json"
if [ "$FLAVOR" = "github" ] && [ "$BUILD_FORMAT" = "apk" ]; then
    echo "$STAMP_JSON" > "$ROOT_DIR/bin/.build_version.json"
fi

# Maintain legacy TV alias for GitHub APK builds
if [ "$FLAVOR" = "github" ] && [ "$BUILD_FORMAT" = "apk" ] && [ "$OUTPUT_NAME" = "wtt-organizer-tv.apk" ]; then
    cp "$SOURCE_ARTIFACT" "$ROOT_DIR/bin/wtt-organizer-tv-11.apk"
    echo "{\"build_number\": \"$BUILD_TIMESTAMP\", \"git_commit\": \"$GIT_COMMIT\", \"timestamp\": $BUILD_TIMESTAMP, \"apk\": \"wtt-organizer-tv-11.apk\", \"flavor\": \"$FLAVOR\"}" > "$ROOT_DIR/bin/.wtt-organizer-tv-11.apk.version.json"
fi

echo ""
echo "✅ Build completed successfully!"
ls -lh "$DEST_ARTIFACT"

if [ "$DO_INSTALL" = true ]; then
    echo ""
    echo "📲 Installing APK to connected device..."
    adb install -r "$DEST_ARTIFACT"
    echo "✅ Installed successfully!"
fi
