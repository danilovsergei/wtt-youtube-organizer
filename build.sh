#!/usr/bin/env bash
set -euo pipefail
project_dir=$(dirname "$(realpath "$0")")
mkdir -p "$project_dir/bin"

source "$project_dir/scripts/ram_guard.sh"
wtt_acquire_heavy_lock "build_cli"
wtt_wait_for_ram --build --label build_cli
BUILD_JOBS="$(wtt_calc_jobs --build)"
echo "🧠 [RAM_GUARD] build_cli: MemAvailable=$(wtt_available_ram_mb)MB, BUILD_JOBS=$BUILD_JOBS"

# 1. Build Go binary
bin_name="wtt-youtube-organizer"
echo "🐹 Building Go CLI: $bin_name..."
cd "$project_dir/cmd/$bin_name"
go build -p "$BUILD_JOBS" -ldflags="-s -w" -o "$project_dir/bin/$bin_name"

# 2. Build ytdlp-rookie if cargo is installed
if command -v cargo >/dev/null 2>&1; then
    echo "🦀 Building ytdlp-rookie from tools/ytdlp-rookie..."
    cd "$project_dir/tools/ytdlp-rookie"
    cargo build --release -j "$BUILD_JOBS"
    cp "$project_dir/tools/ytdlp-rookie/target/release/ytdlp-rookie" "$project_dir/bin/ytdlp-rookie"
    chmod +x "$project_dir/bin/ytdlp-rookie"
    echo "✅ Built bin/ytdlp-rookie"
fi
