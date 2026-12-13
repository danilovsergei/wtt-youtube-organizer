#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_ROOT"

FLUTTER_BIN="flutter"
if [[ -x "/home/geonix/Build/flutter/bin/flutter" ]]; then
  FLUTTER_BIN="/home/geonix/Build/flutter/bin/flutter"
fi

DART_BIN="dart"
if [[ -x "/home/geonix/Build/flutter/bin/dart" ]]; then
  DART_BIN="/home/geonix/Build/flutter/bin/dart"
fi

RUN_LIVE=false
if [[ "${1:-}" == "--live" ]]; then
  RUN_LIVE=true
elif [[ -n "${1:-}" ]]; then
  echo "Usage: $0 [--live]"
  exit 1
fi

echo "=================================================="
echo "🛡️  [VERIFY ALL] Running Full Local Verification"
echo "=================================================="

echo "🎨 1/4: Frontend unit & widget tests..."
(cd "$REPO_ROOT/frontend" && "$FLUTTER_BIN" test test/unit/ test/widgets/ test/f5_refresh_test.dart)

echo "📡 2/4: WTT Streaming Server unit tests..."
(cd "$REPO_ROOT/wtt_server" && "$DART_BIN" test)

echo "🐹 3/4: Go CLI, WTT API & Hermetic Importer tests..."
"$REPO_ROOT/cmd/verify_go.sh"

echo "🤖 4/4: Python ML Extractor unit tests..."
"$REPO_ROOT/florence_extractor/verify_ml.sh"

if [[ "$RUN_LIVE" == true ]]; then
  echo ""
  echo "🌐 [LIVE SMOKE] Verifying external & local service contracts..."

  # 1. Live Supabase PostgREST 3-RPC smoke test (guards against PGRST203 & contract drift)
  SUPABASE_URL="${SUPABASE_URL:-https://yxegxufjztnsogjrqsqw.supabase.co}" \
  SUPABASE_PUBLISHABLE_KEY="${SUPABASE_PUBLISHABLE_KEY:-sb_publishable_YLN9F1xMInlM8BbwF_dA3Q_rBU9V687}" \
  python3 - <<'PYEOF'
import json, os, urllib.request, urllib.error, sys

supabase_url = os.environ["SUPABASE_URL"]
supabase_key = os.environ["SUPABASE_PUBLISHABLE_KEY"]

def post_rpc(name, payload):
    url = f"{supabase_url}/rest/v1/rpc/{name}"
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "apikey": supabase_key,
            "Authorization": f"Bearer {supabase_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            assert resp.status == 200, f"{name} returned HTTP {resp.status}"
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        print(f"❌ Supabase {name} failed with HTTP {e.code}: {e.read().decode('utf-8', errors='replace')}", file=sys.stderr)
        sys.exit(1)

tok = "verify_all_smoke_tok"
created = post_rpc("create_device_pairing", {
    "p_device_name": "VerifyAllSmoke",
    "p_secret_token": tok,
    "p_creator_payload": None,
})
code = str(created.get("code", ""))
session_id = str(created.get("session_id", ""))
assert len(code) == 6 and session_id, f"Unexpected create_device_pairing response: {created}"

info = post_rpc("get_device_pairing_info", {"p_code": code})
assert info.get("valid") is True, f"Unexpected get_device_pairing_info response: {info}"

claim = post_rpc("claim_device_pairing", {"p_session_id": session_id, "p_secret_token": tok})
assert claim.get("status") == "pending", f"Unexpected claim_device_pairing response: {claim}"
print(f"✅ Supabase pairing RPCs OK (create/info/claim, code={code})")
PYEOF

  # 2. Local wtt-streaming-server update-feed + real APK versionCode consistency check
  python3 - <<PYEOF
import glob, json, os, re, subprocess, sys, urllib.request

bin_dir = "${REPO_ROOT}/bin"
aapt2_candidates = sorted(glob.glob("/home/geonix/Android/sdk/build-tools/*/aapt2"))
assert aapt2_candidates, "aapt2 not found under /home/geonix/Android/sdk/build-tools/*/aapt2"
aapt2 = aapt2_candidates[-1]

def read_apk_version_code(apk_path):
    proc = subprocess.run([aapt2, "dump", "badging", apk_path], capture_output=True, text=True, check=True)
    m = re.search(r"versionCode='(\d+)'", proc.stdout)
    assert m, f"Could not parse versionCode from {apk_path}"
    return m.group(1)

server_checked = False
for suffix, label in [("", "phone"), ("?target=tv", "tv")]:
    url = f"http://127.0.0.1:8080/api/updates/latest{suffix}"
    with urllib.request.urlopen(url, timeout=5) as resp:
        assert resp.status == 200, f"{url} returned {resp.status}"
        data = json.loads(resp.read().decode("utf-8"))

    apk_name = data["download_url"].rsplit("/", 1)[-1]
    apk_path = os.path.join(bin_dir, apk_name)
    assert os.path.isfile(apk_path), f"Advertised APK missing: {apk_path}"

    sidecar = os.path.join(bin_dir, f".{apk_name}.version.json")
    assert os.path.isfile(sidecar), f"Missing per-APK sidecar for {apk_name}: {sidecar}"
    stamp = json.loads(open(sidecar, encoding="utf-8").read())
    assert str(stamp["build_number"]) == str(data["build_number"]), (
        f"Feed/sidecar mismatch for {apk_name}: feed={data['build_number']} sidecar={stamp['build_number']}"
    )

    apk_vc = read_apk_version_code(apk_path)
    assert apk_vc == str(data["build_number"]), (
        f"APK versionCode mismatch for {apk_name}: apk={apk_vc} feed={data['build_number']}"
    )
    print(f"✅ Update feed ({label}) OK: {apk_name} (feed={data['build_number']}, aapt2 versionCode={apk_vc})")

    if not server_checked:
        srv_name = data["server_download_url"].rsplit("/", 1)[-1]
        srv_path = os.path.join(bin_dir, srv_name)
        assert os.path.isfile(srv_path), f"Advertised server APK missing: {srv_path}"
        srv_vc = read_apk_version_code(srv_path)
        assert srv_vc == str(data["server_build_number"]), (
            f"Server APK versionCode mismatch for {srv_name}: apk={srv_vc} feed={data['server_build_number']}"
        )
        print(f"✅ Update feed (server) OK: {srv_name} (feed={data['server_build_number']}, aapt2 versionCode={srv_vc})")
        server_checked = True
PYEOF
fi

echo "=================================================="
echo "✅ [VERIFY ALL] All local verification checks passed!"
echo "=================================================="
