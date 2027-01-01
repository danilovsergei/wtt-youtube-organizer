#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

source "$DIR/../scripts/ram_guard.sh"
wtt_acquire_heavy_lock "build_flatpak"

DART_DEFINES=""
if [ -f "$DIR/.env" ]; then
    set -a
    source "$DIR/.env"
    set +a
    if [ -n "$SUPABASE_OAUTH_CLIENT_ID" ]; then
        DART_DEFINES="$DART_DEFINES --dart-define=SUPABASE_OAUTH_CLIENT_ID=$SUPABASE_OAUTH_CLIENT_ID"
    fi
fi

BUILD_TIMESTAMP="$(date +%s)"
GIT_COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo '')"
BUILD_NAME="${BUILD_NAME:-2.0.0}"
DART_DEFINES="$DART_DEFINES --build-name=$BUILD_NAME --build-number=$BUILD_TIMESTAMP --dart-define=BUILD_TIMESTAMP=$BUILD_TIMESTAMP --dart-define=GIT_COMMIT=$GIT_COMMIT" 

wtt_wait_for_ram --build --label build_flatpak_docker
BUILD_JOBS="$(wtt_calc_jobs --build)"
DOCKER_MEM_MB="$(wtt_calc_docker_mem_mb)"
echo "🔨 Compiling pure Flutter binary via Docker (RAM-aware: BUILD_JOBS=$BUILD_JOBS, DOCKER_MEM=${DOCKER_MEM_MB}m)..."
docker run --rm --memory="${DOCKER_MEM_MB}m" -e CMAKE_BUILD_PARALLEL_LEVEL="$BUILD_JOBS" -v "$(pwd)":/app -w /app flutter_linux_builder bash -c "
    git config --global --add safe.directory /app &&
    flutter clean &&
    flutter pub get &&
    flutter build linux --release $DART_DEFINES &&
    chown -R 1000:1000 /app
"

wtt_wait_for_ram --build --label flatpak_builder
BUILD_JOBS="$(wtt_calc_jobs --build)"
echo "🔨 Running flatpak-builder using standard io.github.danilovsergei.wtt.json manifest (jobs=$BUILD_JOBS)..."
flatpak-builder --jobs="$BUILD_JOBS" build-dir io.github.danilovsergei.wtt.json --force-clean --disable-rofiles-fuse --repo=repo

echo "🛡️ REGRESSION GATE: Verifying Deno and yt-dlp integration inside Flatpak sandbox..."
flatpak-builder --run build-dir io.github.danilovsergei.wtt.json /app/bin/deno --version
flatpak-builder --run build-dir io.github.danilovsergei.wtt.json /app/bin/yt-dlp_linux --js-runtimes "deno:/app/bin/deno" --version

echo "📦 Creating flatpak bundle..."
flatpak build-bundle repo wtt.flatpak io.github.danilovsergei.wtt

echo "✅ Flatpak build complete! Installing locally for verification..."
flatpak uninstall -y io.github.danilovsergei.wtt || true
flatpak install --user -y wtt.flatpak
cp wtt.flatpak ../bin/wtt.flatpak
