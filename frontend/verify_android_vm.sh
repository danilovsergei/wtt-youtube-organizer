#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

source "$DIR/../scripts/ram_guard.sh"
wtt_acquire_heavy_lock "verify_android_vm"

FLUTTER_BIN="flutter"
if [ -x "$HOME/Build/flutter/bin/flutter" ]; then
    FLUTTER_BIN="$HOME/Build/flutter/bin/flutter"
fi

ANDROID_SDK="${ANDROID_HOME:-$HOME/Android/sdk}"
ADB_BIN="adb"
if [ -x "$ANDROID_SDK/platform-tools/adb" ]; then
    ADB_BIN="$ANDROID_SDK/platform-tools/adb"
fi
EMULATOR_BIN="emulator"
if [ -x "$ANDROID_SDK/emulator/emulator" ]; then
    EMULATOR_BIN="$ANDROID_SDK/emulator/emulator"
fi

STARTED_EMULATOR=0
DEVICE=$("$ADB_BIN" devices | awk '$1 ~ /^emulator-[0-9]+$/ && $2 == "device" {print $1}' | tail -n 1)

if [ -z "$DEVICE" ]; then
    echo "⚠️ No running Android emulator found. Attempting to start Android_TV_1080p..."
    nohup "$EMULATOR_BIN" -avd Android_TV_1080p -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader >/tmp/emulator_tv_precommit.log 2>&1 </dev/null 200>&- &
    STARTED_EMULATOR=1
    for _ in $(seq 1 90); do
        DEVICE=$("$ADB_BIN" devices | awk '$1 ~ /^emulator-[0-9]+$/ && $2 == "device" {print $1}' | tail -n 1)
        if [ -n "$DEVICE" ]; then
            break
        fi
        sleep 1
    done
    if [ -z "$DEVICE" ]; then
        echo "❌ Timed out waiting for Android_TV_1080p emulator to appear in adb devices."
        exit 1
    fi
fi

for _ in $(seq 1 90); do
    if [ "$("$ADB_BIN" -s "$DEVICE" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ]; then
        break
    fi
    sleep 1
done

cleanup() {
    if [ "$STARTED_EMULATOR" -eq 1 ] && [ -n "$DEVICE" ]; then
        "$ADB_BIN" -s "$DEVICE" emu kill >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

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

echo "=================================================="
wtt_wait_for_ram --build --label verify_android_vm
wtt_configure_gradle_env
"$ADB_BIN" -s "$DEVICE" push "$DIR/test/assets/test_video.mp4" /data/local/tmp/test_video.mp4 2>/dev/null || true
"$ADB_BIN" -s "$DEVICE" push "$DIR/test/assets/test_audio1.mp4" /data/local/tmp/test_audio1.mp4 2>/dev/null || true
"$ADB_BIN" -s "$DEVICE" push "$DIR/test/assets/test_audio2.mp4" /data/local/tmp/test_audio2.mp4 2>/dev/null || true
echo "🤖 [ANDROID VM] Running Hermetic E2E Test on $DEVICE"
echo "=================================================="

$FLUTTER_BIN test integration_test/hermetic_e2e_test.dart --flavor github -d "$DEVICE" --timeout=120s

echo "⚡ [ANDROID VM] Running Paginated Loading E2E Test on $DEVICE"
$FLUTTER_BIN test integration_test/paginated_loading_e2e_test.dart --flavor github -d "$DEVICE" --timeout=120s

echo "🛑 [ANDROID VM] Running Extraction Error Overlay E2E Test on $DEVICE"
$FLUTTER_BIN test integration_test/extraction_error_e2e_test.dart --flavor github -d "$DEVICE" --timeout=120s

echo "⏯️ [ANDROID VM] Running Playback Progress Save/Resume E2E Test on $DEVICE"
$FLUTTER_BIN test integration_test/playback_progress_e2e_test.dart --flavor github -d "$DEVICE" --timeout=120s

echo "☁️ [ANDROID VM] Running Cloud Sync Two-Way Reconciliation E2E Test on $DEVICE"
$FLUTTER_BIN test integration_test/cloud_sync_e2e_test.dart --flavor github -d "$DEVICE" --timeout=120s

echo "=================================================="
echo "✅ [ANDROID VM] Hermetic verification passed on Android VM!"
echo "=================================================="
