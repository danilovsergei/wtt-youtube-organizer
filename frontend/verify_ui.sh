#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

source "$DIR/../scripts/ram_guard.sh"
wtt_acquire_heavy_lock "verify_ui"

# Resolve flutter and dart executables
FLUTTER_BIN="flutter"
if [ -x "$HOME/Build/flutter/bin/flutter" ]; then
    FLUTTER_BIN="$HOME/Build/flutter/bin/flutter"
fi
DART_BIN="dart"
if [ -x "$HOME/Build/flutter/bin/dart" ]; then
    DART_BIN="$HOME/Build/flutter/bin/dart"
fi

# Independent OS Watchdog Timeout (2 minutes max per test phase)
WATCHDOG_TIMEOUT="120s"

run_with_watchdog() {
    local label="$1"
    shift
    echo "$label"
    local exit_code=0
    timeout --kill-after=10s "$WATCHDOG_TIMEOUT" "$@" || exit_code=$?
    if [ "$exit_code" -ne 0 ]; then
        if [ "$exit_code" -eq 124 ] || [ "$exit_code" -eq 137 ]; then
            echo ""
            echo "❌ [TIMEOUT ERROR] Command exceeded $WATCHDOG_TIMEOUT limit and was killed by the independent OS watchdog!"
            echo "   Terminated command: $*"
            echo ""
        fi
        exit "$exit_code"
    fi
}

echo "=================================================="
echo "🎨 [UI SUITE] Running Flutter Verification"
echo "   (Independent Watchdog Timeout: $WATCHDOG_TIMEOUT)"
echo "=================================================="

echo "🛡️ Verifying stream playback architectural constraints..."
if grep -rn -E -- "('-4'|'--force-ipv4')" lib/video/; then
    echo "❌ REGRESSION: Found prohibited forced IPv4 flag in lib/video/! This breaks dual-stack networks with HTTP 403 Forbidden."
    exit 1
fi

if grep -rn -i "skipping external audio" lib/video/ || grep -rn "isHls.*setAudioTrack" lib/video/; then
    echo "❌ REGRESSION: Found conditional audio track bypass in lib/video/! All YouTube adaptive HD video streams (including HLS format 312) are video-only and MUST ALWAYS attach audio."
    exit 1
fi

if ! grep -A 45 "Future<void> fetchData" lib/main.dart | grep -q "fetchTournamentMatches"; then
    echo "❌ REGRESSION: FilterController.fetchData must call fetchTournamentMatches to reload matches on refresh!"
    exit 1
fi

run_with_watchdog "🔍 1/4: Analyzing Dart code (lib/)..." $FLUTTER_BIN analyze lib/ --no-fatal-infos

wtt_wait_for_ram --test --label verify_ui_tests
TEST_JOBS="$(wtt_calc_jobs --test)"
echo "🧠 [RAM_GUARD] verify_ui tests: MemAvailable=$(wtt_available_ram_mb)MB, TEST_JOBS=$TEST_JOBS"

run_with_watchdog "🧪 2/4: Running Unit Tests..." $FLUTTER_BIN test --concurrency="$TEST_JOBS" test/unit/

run_with_watchdog "📱 3/4: Running Responsive & Widget Tests..." $FLUTTER_BIN test --concurrency="$TEST_JOBS" test/widgets/ test/f5_refresh_test.dart

run_with_watchdog "📡 4/4: Running WTT Streaming Server Unit Tests..." bash -c "cd '$DIR/../wtt_server' && '$DART_BIN' test --concurrency='$TEST_JOBS'"

if [ "${1:-}" != "--no-e2e" ]; then
    wtt_wait_for_ram --test --label verify_ui_e2e
    CMAKE_BUILD_PARALLEL_LEVEL="$(wtt_calc_jobs --build)"
    export CMAKE_BUILD_PARALLEL_LEVEL
    echo "🧠 [RAM_GUARD] verify_ui E2E: MemAvailable=$(wtt_available_ram_mb)MB, CMAKE_BUILD_PARALLEL_LEVEL=$CMAKE_BUILD_PARALLEL_LEVEL"
    export PATH="/usr/lib/llvm/22/bin:$PATH"
    export DISPLAY="${DISPLAY:-:0}"
    export WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-wayland-0}"
    export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/1000}"
    # Clear stale Chrome Remote Desktop audio env vars when their sockets are gone
    # so MPV connects to the active PipeWire/PulseAudio daemon instead of crashing in ALSA.
    if [ -n "${PIPEWIRE_REMOTE:-}" ] && [ ! -S "${XDG_RUNTIME_DIR}/${PIPEWIRE_REMOTE}" ]; then
        unset PIPEWIRE_REMOTE
    fi
    if [ -n "${PULSE_RUNTIME_PATH:-}" ] && [ ! -S "${PULSE_RUNTIME_PATH}/native" ]; then
        unset PULSE_RUNTIME_PATH PULSE_SINK
    fi
    # Preload libgcc_s.so.1 so libmpv's LuaJIT uses GNU unwinder instead of Flutter 3.50's exported LLVM _Unwind_RaiseException.
    LIBGCC_S=$(ldconfig -p 2>/dev/null | awk '/libgcc_s\.so\.1 .*x86-64/{print $NF; exit}')
    if [ -n "${LIBGCC_S:-}" ] && [ -f "$LIBGCC_S" ]; then
        export LD_PRELOAD="${LIBGCC_S}${LD_PRELOAD:+:$LD_PRELOAD}"
    fi
    WESTON_CID=""
    WESTON_XDG=""
    cleanup_weston() {
        if [ -n "$WESTON_CID" ]; then
            docker rm -f "$WESTON_CID" >/dev/null 2>&1 || true
        fi
        if [ -n "$WESTON_XDG" ]; then
            rm -rf "$WESTON_XDG" 2>/dev/null || true
        fi
    }
    trap cleanup_weston EXIT

    if command -v docker >/dev/null 2>&1 && docker image inspect flutter_linux_builder >/dev/null 2>&1; then
        WESTON_XDG="/tmp/wtt_weston_xdg_$$"
        mkdir -p "$WESTON_XDG" && chmod 700 "$WESTON_XDG"
        WESTON_CID=$(docker run -d --rm --memory=1g -u "$(id -u):$(id -g)" -e XDG_RUNTIME_DIR=/tmp/xdg -v "$WESTON_XDG:/tmp/xdg" flutter_linux_builder weston --backend=headless-backend.so --socket=wayland-0 --width=1920 --height=1080 200>&-)
        for _ in $(seq 1 25); do
            [ -S "$WESTON_XDG/wayland-0" ] && break
            sleep 0.2
        done
        if [ -S "$WESTON_XDG/wayland-0" ]; then
            export WAYLAND_DISPLAY="$WESTON_XDG/wayland-0"
            export GDK_BACKEND="wayland"
            unset DISPLAY
        fi
    fi
    run_with_watchdog "🚀 4/5: Running Hermetic E2E Desktop Test (App Boot, Match Click, Seeking, Video Playback)..." $FLUTTER_BIN test integration_test/hermetic_e2e_test.dart -d linux
    run_with_watchdog "⚡ 5/6: Running Paginated Loading E2E Desktop Test (Infinite Scroll, On-Demand Matches)..." $FLUTTER_BIN test integration_test/paginated_loading_e2e_test.dart -d linux
    run_with_watchdog "🛑 6/7: Running Extraction Error Overlay E2E Desktop Test..." $FLUTTER_BIN test integration_test/extraction_error_e2e_test.dart -d linux
    run_with_watchdog "⏯️  7/8: Running Playback Progress Save/Resume E2E Desktop Test..." $FLUTTER_BIN test integration_test/playback_progress_e2e_test.dart -d linux
    run_with_watchdog "☁️  8/10: Running Cloud Sync Two-Way Reconciliation E2E Desktop Test..." $FLUTTER_BIN test integration_test/cloud_sync_e2e_test.dart -d linux
    run_with_watchdog "⏸️  9/10: Running Supabase Paused Detection & Keep-Alive E2E Desktop Test..." $FLUTTER_BIN test integration_test/supabase_keepalive_paused_e2e_test.dart -d linux
    run_with_watchdog "🔗 10/11: Running Device Pairing & Facilitated Cloud Sync E2E Desktop Test..." $FLUTTER_BIN test integration_test/device_pairing_e2e_test.dart -d linux
    run_with_watchdog "🚀 11/11: Running Pure Dart Streaming Server & Scrubbing E2E Desktop Test..." $FLUTTER_BIN test integration_test/dart_streaming_server_e2e_test.dart -d linux
fi

echo "=================================================="
echo "✅ [UI SUITE] All UI verification checks passed!"
echo "=================================================="
