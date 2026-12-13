#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$DIR"

DART_BIN="dart"
if [[ -x "/home/geonix/Build/flutter/bin/dart" ]]; then
  DART_BIN="/home/geonix/Build/flutter/bin/dart"
fi

TARGET_BIN="/home/geonix/bin/wtt-streaming-server"
STAGING_BIN="${TARGET_BIN}.new"

echo "=================================================="
echo "📡 [WTT SERVER DEPLOY] Testing, Compiling & Restarting"
echo "=================================================="

echo "🧪 1/4: Running wtt_server unit tests..."
"$DART_BIN" test

echo "🔨 2/4: Compiling AOT binary..."
mkdir -p "$(dirname "$TARGET_BIN")"
"$DART_BIN" compile exe bin/main.dart -o "$STAGING_BIN"
mv "$STAGING_BIN" "$TARGET_BIN"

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
