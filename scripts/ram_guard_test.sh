#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GUARD="$REPO_ROOT/scripts/ram_guard.sh"

# Clear caller-inherited lock and tuning overrides (e.g., when run via verify_all.sh).
unset WTT_RAM_GUARD_LOCK_HELD MEMINFO_PATH WTT_NPROC_OVERRIDE \
  MIN_FREE_BUILD_RAM_MB PER_BUILD_JOB_RAM_MB MAX_BUILD_JOBS \
  MIN_FREE_TEST_RAM_MB PER_TEST_JOB_RAM_MB MAX_TEST_JOBS \
  RAM_WAIT_TIMEOUT_SEC RAM_POLL_INTERVAL_SEC RAM_GUARD_LOCK_DIR RAM_LOCK_TIMEOUT_SEC

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

assert_eq() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "  [PASS] $label ($actual)"
    PASS=$((PASS + 1))
  else
    echo "  [FAIL] $label: expected '$expected', got '$actual'" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "  [PASS] $label"
    PASS=$((PASS + 1))
  else
    echo "  [FAIL] $label: expected output to contain '$needle', got: $haystack" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_not_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "  [PASS] $label"
    PASS=$((PASS + 1))
  else
    echo "  [FAIL] $label: expected output NOT to contain '$needle', got: $haystack" >&2
    FAIL=$((FAIL + 1))
  fi
}

write_meminfo() {
  local path="$1"
  local avail_mb="$2"
  local avail_kb=$((avail_mb * 1024))
  printf 'MemTotal:       65536000 kB\nMemAvailable:   %d kB\n' "$avail_kb" > "$path"
}

echo "=== scripts/ram_guard.sh tests ==="

if [[ ! -x "$GUARD" ]]; then
  echo "  [FAIL] missing executable $GUARD" >&2
  exit 1
fi

# 1. High RAM (40960 MB, 32 CPUs)
MEM_HIGH="$TMP_DIR/mem_high"
write_meminfo "$MEM_HIGH" 40960
assert_eq "high RAM available-ram-mb" "$(MEMINFO_PATH="$MEM_HIGH" WTT_NPROC_OVERRIDE=32 "$GUARD" available-ram-mb)" "40960"
assert_eq "high RAM calc-jobs --build" "$(MEMINFO_PATH="$MEM_HIGH" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --build)" "12"
assert_eq "high RAM calc-jobs --test" "$(MEMINFO_PATH="$MEM_HIGH" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --test)" "8"
assert_eq "high RAM calc-gradle-xmx" "$(MEMINFO_PATH="$MEM_HIGH" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-gradle-xmx)" "6144"
assert_eq "high RAM calc-docker-mem" "$(MEMINFO_PATH="$MEM_HIGH" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-docker-mem)" "16384"
HIGH_GRADLE_OPTS="$(MEMINFO_PATH="$MEM_HIGH" WTT_NPROC_OVERRIDE=32 "$GUARD" gradle-opts)"
assert_contains "high RAM gradle-opts workers" "$HIGH_GRADLE_OPTS" "-Dorg.gradle.workers.max=12"
assert_contains "high RAM gradle-opts xmx" "$HIGH_GRADLE_OPTS" "-Dorg.gradle.jvmargs=-Xmx6144m"
assert_not_contains "high RAM gradle-opts keeps daemon" "$HIGH_GRADLE_OPTS" "-Dorg.gradle.daemon=false"

# 2. Medium RAM (14336 MB, 32 CPUs)
MEM_MED="$TMP_DIR/mem_med"
write_meminfo "$MEM_MED" 14336
assert_eq "medium RAM calc-jobs --build" "$(MEMINFO_PATH="$MEM_MED" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --build)" "3"
assert_eq "medium RAM calc-jobs --test" "$(MEMINFO_PATH="$MEM_MED" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --test)" "8"
assert_eq "medium RAM calc-gradle-xmx" "$(MEMINFO_PATH="$MEM_MED" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-gradle-xmx)" "3072"
assert_eq "medium RAM calc-docker-mem" "$(MEMINFO_PATH="$MEM_MED" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-docker-mem)" "6144"

# 3. Low RAM below floor (4096 MB, 32 CPUs)
MEM_LOW="$TMP_DIR/mem_low"
write_meminfo "$MEM_LOW" 4096
assert_eq "low RAM calc-jobs --build" "$(MEMINFO_PATH="$MEM_LOW" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --build)" "1"
assert_eq "low RAM calc-jobs --test" "$(MEMINFO_PATH="$MEM_LOW" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --test)" "1"
assert_eq "low RAM calc-gradle-xmx" "$(MEMINFO_PATH="$MEM_LOW" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-gradle-xmx)" "2048"
assert_eq "low RAM calc-docker-mem" "$(MEMINFO_PATH="$MEM_LOW" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-docker-mem)" "4096"
LOW_GRADLE_OPTS="$(MEMINFO_PATH="$MEM_LOW" WTT_NPROC_OVERRIDE=32 "$GUARD" gradle-opts)"
assert_contains "low RAM gradle-opts workers=1" "$LOW_GRADLE_OPTS" "-Dorg.gradle.workers.max=1"
assert_contains "low RAM gradle-opts xmx=2048" "$LOW_GRADLE_OPTS" "-Dorg.gradle.jvmargs=-Xmx2048m"
assert_contains "low RAM gradle-opts disables daemon" "$LOW_GRADLE_OPTS" "-Dorg.gradle.daemon=false"

# 4. Unreadable meminfo fallbacks
MISSING_MEM="$TMP_DIR/does_not_exist"
assert_eq "missing meminfo calc-gradle-xmx fallback" "$(MEMINFO_PATH="$MISSING_MEM" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-gradle-xmx)" "4096"
assert_eq "missing meminfo calc-docker-mem fallback" "$(MEMINFO_PATH="$MISSING_MEM" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-docker-mem)" "12288"

# 5. wait-ram recovery scales back up
MEM_RECOVER="$TMP_DIR/mem_recover"
write_meminfo "$MEM_RECOVER" 2048
(
  sleep 0.3
  write_meminfo "$MEM_RECOVER" 16384
) &
UPDATER_PID=$!
REC_ERR="$TMP_DIR/rec.err"
rec_rc=0
MEMINFO_PATH="$MEM_RECOVER" WTT_NPROC_OVERRIDE=32 RAM_POLL_INTERVAL_SEC=1 RAM_WAIT_TIMEOUT_SEC=5 \
  "$GUARD" wait-ram --build --label recover-test 2>"$REC_ERR" || rec_rc=$?
wait "$UPDATER_PID" || true
assert_eq "wait-ram recovery exit 0" "$rec_rc" "0"
assert_contains "wait-ram recovery logs recovered" "$(cat "$REC_ERR")" "recovered"
assert_eq "post-recovery calc-jobs --build scales up" "$(MEMINFO_PATH="$MEM_RECOVER" WTT_NPROC_OVERRIDE=32 "$GUARD" calc-jobs --build)" "4"

# 6. wait-ram timeout proceeds throttled (NEVER aborts)
MEM_STARVED="$TMP_DIR/mem_starved"
write_meminfo "$MEM_STARVED" 2048
THROT_ERR="$TMP_DIR/throt.err"
throt_rc=0
MEMINFO_PATH="$MEM_STARVED" WTT_NPROC_OVERRIDE=32 RAM_POLL_INTERVAL_SEC=1 RAM_WAIT_TIMEOUT_SEC=1 \
  "$GUARD" wait-ram --build --label starve-test 2>"$THROT_ERR" || throt_rc=$?
assert_eq "wait-ram timeout exits 0 (no abort)" "$throt_rc" "0"
assert_contains "wait-ram timeout logs throttled warning" "$(cat "$THROT_ERR")" "throttl"

# 7. wait-ram with RAM_WAIT_TIMEOUT_SEC=0 returns immediately with exit 0
IMM_ERR="$TMP_DIR/imm.err"
imm_rc=0
MEMINFO_PATH="$MEM_STARVED" WTT_NPROC_OVERRIDE=32 RAM_WAIT_TIMEOUT_SEC=0 \
  "$GUARD" wait-ram --build --label imm-test 2>"$IMM_ERR" || imm_rc=$?
assert_eq "wait-ram timeout=0 exits 0" "$imm_rc" "0"
assert_contains "wait-ram timeout=0 logs throttled notice" "$(cat "$IMM_ERR")" "throttl"

# 8. Invalid numeric env vars fail loudly
for bad_env in "MIN_FREE_BUILD_RAM_MB=abc" "PER_BUILD_JOB_RAM_MB=0" "MAX_TEST_JOBS=0"; do
  bad_rc=0
  env MEMINFO_PATH="$MEM_HIGH" "$bad_env" "$GUARD" calc-jobs --build >/dev/null 2>"$TMP_DIR/bad.err" || bad_rc=$?
  if (( bad_rc != 0 )); then
    echo "  [PASS] rejects invalid $bad_env"
    PASS=$((PASS + 1))
  else
    echo "  [FAIL] expected non-zero exit for $bad_env" >&2
    FAIL=$((FAIL + 1))
  fi
done

# 9. Lock mutual exclusion, wait-and-acquire, and re-entrancy
LOCK_DIR="$TMP_DIR/locks"
mkdir -p "$LOCK_DIR"
(
  RAM_GUARD_LOCK_DIR="$LOCK_DIR" bash -c "source '$GUARD' && wtt_acquire_heavy_lock holder && sleep 1.5"
) &
HOLDER_PID=$!
sleep 0.2

b_rc=0
RAM_GUARD_LOCK_DIR="$LOCK_DIR" RAM_LOCK_TIMEOUT_SEC=1 \
  bash -c "source '$GUARD' && wtt_acquire_heavy_lock contender" >/dev/null 2>&1 || b_rc=$?
if (( b_rc != 0 )); then
  echo "  [PASS] lock blocks second process while held (timeout=1s)"
  PASS=$((PASS + 1))
else
  echo "  [FAIL] expected lock contention failure while lock held" >&2
  FAIL=$((FAIL + 1))
fi

c_rc=0
RAM_GUARD_LOCK_DIR="$LOCK_DIR" RAM_LOCK_TIMEOUT_SEC=5 \
  bash -c "source '$GUARD' && wtt_acquire_heavy_lock waiter" >/dev/null 2>&1 || c_rc=$?
assert_eq "lock waiter succeeds after holder exits" "$c_rc" "0"
wait "$HOLDER_PID" || true

# Re-entrancy inside lock-holding parent must not deadlock (timeout=1 fails fast on regression)
re_rc=0
RAM_GUARD_LOCK_DIR="$LOCK_DIR" RAM_LOCK_TIMEOUT_SEC=1 bash -c "
  source '$GUARD'
  wtt_acquire_heavy_lock outer
  bash -c \"source '$GUARD' && wtt_acquire_heavy_lock inner\"
" >/dev/null 2>&1 || re_rc=$?
assert_eq "nested child re-entrancy exits 0" "$re_rc" "0"

# 10. Shell syntax check on guard and wired scripts
for script in \
  scripts/ram_guard.sh \
  scripts/ram_guard_test.sh \
  verify_all.sh \
  build.sh \
  frontend/build_flatpak.sh \
  frontend/build_linux.sh \
  frontend/build_android.sh \
  frontend/verify_ui.sh \
  frontend/verify_android_vm.sh \
  wtt_server/deploy_local.sh \
  wtt_server_app/build_server.sh \
  cmd/verify_go.sh \
  ocr_extractor/verify_ml.sh; do
  if [[ -f "$REPO_ROOT/$script" ]]; then
    if bash -n "$REPO_ROOT/$script"; then
      PASS=$((PASS + 1))
    else
      echo "  [FAIL] bash -n $script" >&2
      FAIL=$((FAIL + 1))
    fi
  fi
done
echo "  [PASS] bash -n checks completed"

for script in \
  frontend/verify_android_vm.sh \
  frontend/verify_android.sh \
  frontend/verify_android_tv.sh; do
  if grep -qiE 'nohup .*emulator.*-no-snapshot' "$REPO_ROOT/$script"; then
    echo "  [PASS] $script launches emulator with -no-snapshot"
    PASS=$((PASS + 1))
  else
    echo "  [FAIL] $script missing -no-snapshot on emulator launch line" >&2
    FAIL=$((FAIL + 1))
  fi
done

echo "=== Summary: $PASS passed, $FAIL failed ==="
if (( FAIL > 0 )); then
  exit 1
fi
