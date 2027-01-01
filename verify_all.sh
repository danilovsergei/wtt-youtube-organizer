#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$REPO_ROOT"

RUN_LIVE=false
SELECTED_SUITE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --live)
      RUN_LIVE=true
      shift
      ;;
    --suite)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --suite requires a suite name." >&2
        exit 1
      fi
      SELECTED_SUITE="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--suite <name>] [--live]"
      exit 0
      ;;
    *)
      echo "Usage: $0 [--suite <name>] [--live]" >&2
      exit 1
      ;;
  esac
done

source "$REPO_ROOT/scripts/ram_guard.sh"
wtt_acquire_heavy_lock "verify_all"
echo "🧠 [RAM_GUARD] MemAvailable=$(wtt_available_ram_mb)MB, TEST_JOBS=$(wtt_calc_jobs --test)"

python3 -u - "$REPO_ROOT" "$SELECTED_SUITE" <<'PYEOF'
import json
from pathlib import Path
import subprocess
import sys

repo_root = Path(sys.argv[1])
selected = sys.argv[2]
cfg_path = repo_root / ".agents" / "delivery.json"

if not cfg_path.is_file():
    print(f"Error: missing {cfg_path}", file=sys.stderr)
    sys.exit(1)

try:
    cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
except Exception as exc:
    print(f"Error: invalid JSON in {cfg_path}: {exc}", file=sys.stderr)
    sys.exit(1)

if not isinstance(cfg, dict):
    print(f"Error: root JSON must be an object in {cfg_path}", file=sys.stderr)
    sys.exit(1)

suites = cfg.get("suites")
if not isinstance(suites, list):
    print(f"Error: 'suites' must be a list in {cfg_path}", file=sys.stderr)
    sys.exit(1)

if not suites:
    print(
        f"Error: no suites configured in {cfg_path}. "
        "Add test or check commands before running verify_all.sh.",
        file=sys.stderr,
    )
    sys.exit(1)

if selected:
    to_run = [s for s in suites if isinstance(s, dict) and s.get("name") == selected]
    if not to_run:
        available = ", ".join(str(s.get("name", "?")) for s in suites if isinstance(s, dict))
        print(f"Error: unknown suite '{selected}'. Available: {available}", file=sys.stderr)
        sys.exit(1)
else:
    to_run = suites

print("==================================================")
print(f"🛡️  [VERIFY ALL] Running {len(to_run)} suite(s) from .agents/delivery.json")
print("==================================================")

for idx, suite in enumerate(to_run, start=1):
    if not isinstance(suite, dict):
        print(f"Error: invalid suite entry at index {idx - 1}", file=sys.stderr)
        sys.exit(1)
    name = str(suite.get("name") or f"suite-{idx}")
    cmd = suite.get("command")
    if not isinstance(cmd, str) or not cmd.strip():
        print(f"Error: suite '{name}' is missing a non-empty 'command'", file=sys.stderr)
        sys.exit(1)
    print(f"\n[{idx}/{len(to_run)}] Suite '{name}': {cmd}")
    proc = subprocess.run(cmd, cwd=str(repo_root), shell=True)
    if proc.returncode != 0:
        print(f"\n[verify_all] Suite '{name}' failed with exit code {proc.returncode}.", file=sys.stderr)
        sys.exit(proc.returncode)
PYEOF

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
android_sdk = os.environ.get("ANDROID_HOME") or os.path.expanduser("~/Android/sdk")
aapt2_candidates = sorted(glob.glob(os.path.join(android_sdk, "build-tools", "*", "aapt2")))
assert aapt2_candidates, f"aapt2 not found under {android_sdk}/build-tools/*/aapt2"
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
