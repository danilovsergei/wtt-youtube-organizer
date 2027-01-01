#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

source "$DIR/../scripts/ram_guard.sh"
wtt_acquire_heavy_lock "deploy_local"

DART_BIN="dart"
if [[ -x "$HOME/Build/flutter/bin/dart" ]]; then
  DART_BIN="$HOME/Build/flutter/bin/dart"
fi

TARGET_BIN="${TARGET_BIN:-$HOME/bin/wtt-streaming-server}"
STAGING_BIN="${TARGET_BIN}.new"

echo "=================================================="
echo "📡 [WTT SERVER DEPLOY] Testing, Compiling & Restarting"
echo "=================================================="

echo "🧪 1/4: Running wtt_server unit tests..."
wtt_wait_for_ram --test --label wtt_server_test
TEST_JOBS="$(wtt_calc_jobs --test)"
echo "🧠 [RAM_GUARD] deploy_local tests: MemAvailable=$(wtt_available_ram_mb)MB, TEST_JOBS=$TEST_JOBS"
"$DART_BIN" test --concurrency="$TEST_JOBS"

echo "🔨 2/4: Compiling AOT binary..."
wtt_wait_for_ram --build --label wtt_server_compile
mkdir -p "$(dirname "$TARGET_BIN")"
"$DART_BIN" compile exe bin/main.dart -o "$STAGING_BIN"
mv "$STAGING_BIN" "$TARGET_BIN"
mkdir -p "$DIR/../bin"
cp "$TARGET_BIN" "$DIR/../bin/wtt-streaming-server"

echo "🔄 3/4: Restarting wtt_stream_proxy.service..."
systemctl --user restart wtt_stream_proxy.service
for _ in $(seq 1 10); do
  if systemctl --user is-active --quiet wtt_stream_proxy.service && curl -fsS http://127.0.0.1:8080/health >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done
systemctl --user is-active --quiet wtt_stream_proxy.service

echo "🔍 4/4: Verifying /health and /api/updates/latest..."
curl -fsS http://127.0.0.1:8080/health
echo ""
curl -fsS http://127.0.0.1:8080/api/updates/latest
echo ""
echo "✅ Deployed $TARGET_BIN and verified wtt_stream_proxy.service is active!"
