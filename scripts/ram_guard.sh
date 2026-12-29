#!/usr/bin/env bash
# Shared RAM-aware throttling, memory cap calculation, and heavy-job lock helper.
# Safe to source (`source scripts/ram_guard.sh`) or execute directly
# (`scripts/ram_guard.sh <subcommand> [args]`).
#
# All diagnostics go to stderr so stdout of calculation subcommands stays clean.

_wtt_ram_guard_validate_int() {
  local name="$1"
  local val="$2"
  local min="${3:-0}"
  if ! [[ "$val" =~ ^[0-9]+$ ]]; then
    echo "[RAM_GUARD] Error: $name must be a non-negative integer (got '$val')." >&2
    return 1
  fi
  if (( 10#$val < min )); then
    echo "[RAM_GUARD] Error: $name must be >= $min (got '$val')." >&2
    return 1
  fi
}

_wtt_ram_guard_load_defaults() {
  MEMINFO_PATH="${MEMINFO_PATH:-/proc/meminfo}"
  MIN_FREE_BUILD_RAM_MB="${MIN_FREE_BUILD_RAM_MB:-8192}"
  PER_BUILD_JOB_RAM_MB="${PER_BUILD_JOB_RAM_MB:-2048}"
  MAX_BUILD_JOBS="${MAX_BUILD_JOBS:-12}"
  MIN_FREE_TEST_RAM_MB="${MIN_FREE_TEST_RAM_MB:-6144}"
  PER_TEST_JOB_RAM_MB="${PER_TEST_JOB_RAM_MB:-1024}"
  MAX_TEST_JOBS="${MAX_TEST_JOBS:-8}"
  RAM_WAIT_TIMEOUT_SEC="${RAM_WAIT_TIMEOUT_SEC:-120}"
  RAM_POLL_INTERVAL_SEC="${RAM_POLL_INTERVAL_SEC:-3}"
  RAM_GUARD_LOCK_DIR="${RAM_GUARD_LOCK_DIR:-${XDG_RUNTIME_DIR:-/tmp}}"
  RAM_LOCK_TIMEOUT_SEC="${RAM_LOCK_TIMEOUT_SEC:-0}"

  _wtt_ram_guard_validate_int MIN_FREE_BUILD_RAM_MB "$MIN_FREE_BUILD_RAM_MB" 0 || return 1
  _wtt_ram_guard_validate_int PER_BUILD_JOB_RAM_MB "$PER_BUILD_JOB_RAM_MB" 1 || return 1
  _wtt_ram_guard_validate_int MAX_BUILD_JOBS "$MAX_BUILD_JOBS" 1 || return 1
  _wtt_ram_guard_validate_int MIN_FREE_TEST_RAM_MB "$MIN_FREE_TEST_RAM_MB" 0 || return 1
  _wtt_ram_guard_validate_int PER_TEST_JOB_RAM_MB "$PER_TEST_JOB_RAM_MB" 1 || return 1
  _wtt_ram_guard_validate_int MAX_TEST_JOBS "$MAX_TEST_JOBS" 1 || return 1
  _wtt_ram_guard_validate_int RAM_WAIT_TIMEOUT_SEC "$RAM_WAIT_TIMEOUT_SEC" 0 || return 1
  _wtt_ram_guard_validate_int RAM_POLL_INTERVAL_SEC "$RAM_POLL_INTERVAL_SEC" 1 || return 1
  _wtt_ram_guard_validate_int RAM_LOCK_TIMEOUT_SEC "$RAM_LOCK_TIMEOUT_SEC" 0 || return 1
}

_wtt_ram_guard_nproc() {
  if [[ -n "${WTT_NPROC_OVERRIDE:-}" ]]; then
    _wtt_ram_guard_validate_int WTT_NPROC_OVERRIDE "$WTT_NPROC_OVERRIDE" 1 || return 1
    echo "$WTT_NPROC_OVERRIDE"
    return 0
  fi
  nproc 2>/dev/null || echo 4
}

wtt_available_ram_mb() {
  local meminfo="${MEMINFO_PATH:-/proc/meminfo}"
  if [[ ! -r "$meminfo" ]]; then
    return 0
  fi
  awk '/^MemAvailable:/ && $2 ~ /^[0-9]+$/ {print int($2/1024); exit}' "$meminfo"
}

wtt_calc_jobs() {
  _wtt_ram_guard_load_defaults || return 1
  local mode="build"
  if [[ "${1:-}" == "--test" ]]; then
    mode="test"
  elif [[ "${1:-}" == "--build" || -z "${1:-}" ]]; then
    mode="build"
  else
    echo "[RAM_GUARD] Error: unknown calc-jobs mode '$1' (expected --build or --test)." >&2
    return 1
  fi

  local reserve_mb per_job_mb cap_jobs
  if [[ "$mode" == "test" ]]; then
    reserve_mb="$MIN_FREE_TEST_RAM_MB"
    per_job_mb="$PER_TEST_JOB_RAM_MB"
    cap_jobs="$MAX_TEST_JOBS"
  else
    reserve_mb="$MIN_FREE_BUILD_RAM_MB"
    per_job_mb="$PER_BUILD_JOB_RAM_MB"
    cap_jobs="$MAX_BUILD_JOBS"
  fi

  local max_jobs
  max_jobs="$(_wtt_ram_guard_nproc)" || return 1
  if (( max_jobs > cap_jobs )); then
    max_jobs="$cap_jobs"
  fi
  if (( max_jobs < 1 )); then
    max_jobs=1
  fi

  local avail_mb
  avail_mb="$(wtt_available_ram_mb)"
  if [[ -n "$avail_mb" ]]; then
    local usable_mb=$(( avail_mb - reserve_mb ))
    if (( usable_mb <= 0 )); then
      echo 1
      return 0
    fi
    local ram_jobs=$(( usable_mb / per_job_mb ))
    if (( ram_jobs < 1 )); then
      ram_jobs=1
    fi
    if (( ram_jobs < max_jobs )); then
      max_jobs="$ram_jobs"
    fi
  fi

  echo "$max_jobs"
}

wtt_calc_gradle_xmx() {
  _wtt_ram_guard_load_defaults || return 1
  local avail_mb
  avail_mb="$(wtt_available_ram_mb)"
  if [[ -z "$avail_mb" ]]; then
    echo 4096
    return 0
  fi
  local usable_mb=$(( avail_mb - MIN_FREE_BUILD_RAM_MB ))
  local xmx=$(( usable_mb / 2 ))
  if (( xmx < 2048 )); then
    xmx=2048
  elif (( xmx > 6144 )); then
    xmx=6144
  fi
  echo "$xmx"
}

wtt_calc_docker_mem_mb() {
  _wtt_ram_guard_load_defaults || return 1
  local avail_mb
  avail_mb="$(wtt_available_ram_mb)"
  if [[ -z "$avail_mb" ]]; then
    echo 12288
    return 0
  fi
  local usable_mb=$(( avail_mb - MIN_FREE_BUILD_RAM_MB ))
  if (( usable_mb < 4096 )); then
    echo 4096
  elif (( usable_mb > 16384 )); then
    echo 16384
  else
    echo "$usable_mb"
  fi
}

# Waits briefly for MemAvailable to rise above the floor, then ALWAYS returns 0
# (temporary throttle only; never aborts a build or test run on low RAM).
wtt_wait_for_ram() {
  _wtt_ram_guard_load_defaults || return 1
  local mode="build"
  local label="job"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --test) mode="test" ;;
      --build) mode="build" ;;
      --label)
        if [[ $# -lt 2 ]]; then
          echo "[RAM_GUARD] Error: --label requires a value." >&2
          return 1
        fi
        label="$2"
        shift
        ;;
      *)
        echo "[RAM_GUARD] Error: unknown wait-ram argument '$1'." >&2
        return 1
        ;;
    esac
    shift
  done

  local reserve_mb
  if [[ "$mode" == "test" ]]; then
    reserve_mb="$MIN_FREE_TEST_RAM_MB"
  else
    reserve_mb="$MIN_FREE_BUILD_RAM_MB"
  fi

  local avail_mb
  avail_mb="$(wtt_available_ram_mb)"
  if [[ -z "$avail_mb" || $avail_mb -ge $reserve_mb ]]; then
    return 0
  fi

  if (( RAM_WAIT_TIMEOUT_SEC == 0 )); then
    echo "[RAM_GUARD] $label: MemAvailable ${avail_mb}MB < ${reserve_mb}MB floor; proceeding in throttled mode (1 job)." >&2
    return 0
  fi

  echo "[RAM_GUARD] $label: MemAvailable ${avail_mb}MB < ${reserve_mb}MB floor; waiting up to ${RAM_WAIT_TIMEOUT_SEC}s before throttling to 1 job..." >&2
  local start_ts="$SECONDS"
  while true; do
    local elapsed=$(( SECONDS - start_ts ))
    if (( elapsed >= RAM_WAIT_TIMEOUT_SEC )); then
      echo "[RAM_GUARD] $label: MemAvailable still ${avail_mb}MB after ${elapsed}s; continuing in throttled mode (no abort)." >&2
      return 0
    fi
    local sleep_sec="$RAM_POLL_INTERVAL_SEC"
    local remaining=$(( RAM_WAIT_TIMEOUT_SEC - elapsed ))
    if (( sleep_sec > remaining )); then
      sleep_sec="$remaining"
    fi
    sleep "$sleep_sec"
    avail_mb="$(wtt_available_ram_mb)"
    if [[ -z "$avail_mb" || $avail_mb -ge $reserve_mb ]]; then
      echo "[RAM_GUARD] $label: MemAvailable recovered to ${avail_mb:-unknown}MB; resuming normal RAM-aware scaling." >&2
      return 0
    fi
  done
}

wtt_gradle_opts() {
  _wtt_ram_guard_load_defaults || return 1
  local jobs xmx avail_mb opts
  jobs="$(wtt_calc_jobs --build)" || return 1
  xmx="$(wtt_calc_gradle_xmx)" || return 1
  opts="-Dorg.gradle.workers.max=${jobs} -Dorg.gradle.jvmargs=-Xmx${xmx}m"
  avail_mb="$(wtt_available_ram_mb)"
  if [[ -n "$avail_mb" ]] && (( avail_mb < MIN_FREE_BUILD_RAM_MB )); then
    opts="${opts} -Dorg.gradle.daemon=false"
  fi
  echo "$opts"
}

wtt_configure_gradle_env() {
  _wtt_ram_guard_load_defaults || return 1
  local jobs xmx avail_mb opts
  jobs="$(wtt_calc_jobs --build)" || return 1
  xmx="$(wtt_calc_gradle_xmx)" || return 1
  avail_mb="$(wtt_available_ram_mb)"
  opts="-Dorg.gradle.workers.max=${jobs} -Dorg.gradle.jvmargs=-Xmx${xmx}m"
  if [[ -n "$avail_mb" ]] && (( avail_mb < MIN_FREE_BUILD_RAM_MB )); then
    opts="${opts} -Dorg.gradle.daemon=false"
  fi
  if [[ "${GRADLE_OPTS:-}" != *"-Dorg.gradle.workers.max="* ]]; then
    export GRADLE_OPTS="${GRADLE_OPTS:+$GRADLE_OPTS }${opts}"
  fi
  echo "[RAM_GUARD] Gradle configured: MemAvailable=${avail_mb:-unknown}MB, workers=${jobs}, Xmx=${xmx}m" >&2
}

# Serializes heavy builds/tests per user via FD 200. Re-entrant for nested
# calls inside the same process tree via WTT_RAM_GUARD_LOCK_HELD=1.
# Remember to close FD 200 (`200>&-`) when spawning long-lived daemons.
wtt_acquire_heavy_lock() {
  _wtt_ram_guard_load_defaults || return 1
  local label="${1:-job}"
  if [[ "${WTT_RAM_GUARD_LOCK_HELD:-0}" == "1" ]]; then
    return 0
  fi
  if ! command -v flock >/dev/null 2>&1; then
    echo "[RAM_GUARD] Warning: flock not found; running '$label' without serialization lock." >&2
    return 0
  fi

  mkdir -p "$RAM_GUARD_LOCK_DIR" 2>/dev/null || true
  local lockfile="${RAM_GUARD_LOCK_DIR}/wtt_organizer_heavy_$(id -u).lock"
  if ! exec 200>"$lockfile"; then
    echo "[RAM_GUARD] Warning: could not open lockfile '$lockfile'; running '$label' unlocked." >&2
    return 0
  fi

  if flock -n 200; then
    export WTT_RAM_GUARD_LOCK_HELD=1
    return 0
  fi

  if (( RAM_LOCK_TIMEOUT_SEC > 0 )); then
    echo "[RAM_GUARD] $label: waiting up to ${RAM_LOCK_TIMEOUT_SEC}s for active heavy build/test lock ($lockfile)..." >&2
    if ! flock -w "$RAM_LOCK_TIMEOUT_SEC" 200; then
      echo "[RAM_GUARD] $label: timed out waiting for heavy lock after ${RAM_LOCK_TIMEOUT_SEC}s." >&2
      exec 200>&-
      return 1
    fi
  else
    echo "[RAM_GUARD] $label: waiting for active heavy build/test lock ($lockfile)..." >&2
    if ! flock 200; then
      echo "[RAM_GUARD] $label: failed to acquire heavy lock ($lockfile)." >&2
      exec 200>&-
      return 1
    fi
  fi

  export WTT_RAM_GUARD_LOCK_HELD=1
}

_wtt_ram_guard_main() {
  set -euo pipefail
  local cmd="${1:-}"
  if [[ -z "$cmd" ]]; then
    echo "Usage: $0 {available-ram-mb|calc-jobs|calc-gradle-xmx|calc-docker-mem|wait-ram|gradle-opts} [args]" >&2
    exit 1
  fi
  shift
  case "$cmd" in
    available-ram-mb) wtt_available_ram_mb "$@" ;;
    calc-jobs) wtt_calc_jobs "$@" ;;
    calc-gradle-xmx) wtt_calc_gradle_xmx "$@" ;;
    calc-docker-mem) wtt_calc_docker_mem_mb "$@" ;;
    wait-ram) wtt_wait_for_ram "$@" ;;
    gradle-opts) wtt_gradle_opts "$@" ;;
    *)
      echo "Usage: $0 {available-ram-mb|calc-jobs|calc-gradle-xmx|calc-docker-mem|wait-ram|gradle-opts} [args]" >&2
      exit 1
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  _wtt_ram_guard_main "$@"
fi
