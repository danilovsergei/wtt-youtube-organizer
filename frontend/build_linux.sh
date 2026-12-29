#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
cd "$DIR"

source "$DIR/../scripts/ram_guard.sh"
wtt_acquire_heavy_lock "build_linux"
wtt_wait_for_ram --build --label build_linux
CMAKE_BUILD_PARALLEL_LEVEL="$(wtt_calc_jobs --build)"
export CMAKE_BUILD_PARALLEL_LEVEL
echo "🧠 [RAM_GUARD] build_linux: MemAvailable=$(wtt_available_ram_mb)MB, CMAKE_BUILD_PARALLEL_LEVEL=$CMAKE_BUILD_PARALLEL_LEVEL"

echo "🚀 Starting Native Gentoo Build Environment..."

echo "🧹 Cleaning previous builds..."
flutter clean
flutter pub get

echo "🔨 Compiling raw native binary linked directly to your Gentoo system libraries..."
flutter build linux --release

echo ""
echo "✅ Native compilation complete!"
echo "You can now launch the lightning-fast native application directly by running:"
echo "$DIR/build/linux/x64/release/bundle/flutter_app"

