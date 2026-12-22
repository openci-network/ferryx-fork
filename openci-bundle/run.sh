#!/usr/bin/env bash
# Entry point of the OpenCI workflow. Inputs arrive only as OPENCI_REPO, OPENCI_SHA, OPENCI_RUN_ID,
# OPENCI_TIMEOUT_SEC and the optional OPENCI_COMMAND_B64 and OPENCI_PROXY_TOKEN, and are validated against
# fixed patterns before anything uses them. The proxy address is a constant, never an input.
# Sourcing this file only defines functions (the tests use that); executing it runs the job.
# Exactly one OPENCI_REPORT marker is printed; the exit code is 0 only when the tests passed.
set -euo pipefail
export LC_ALL=C
umask 077

OPENCI_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
WORK=$OPENCI_DIR/work
RUNTIMES=$WORK/runtimes
BUDGET_SEC=10770
TEARDOWN_SEC=15
REPORTED=0
REPORT_FD=1
OPENCI_PROXY_URL=tls://proxy.openci.network:8443
# "direct": command mode reaches the internet from the runner host with minimal blocks; "proxy" goes through OPENCI_PROXY_URL.
OPENCI_NETWORK=direct
MAX_COMMAND_B64_CHARS=8192

report_fixed() {
  printf 'OPENCI_REPORT:%s\n' "$(printf '{"status":"%s","log":"%s"}' "$1" "$2" | base64 -w0)" >&"$REPORT_FD"
  REPORTED=1
}
die() {
  report_fixed error "$1"
  exit 1
}
on_exit() {
  # A forked child (for example an async child killed before exec) inherits this trap; only the main shell reports.
  [[ $BASHPID == "$$" ]] || return 0
  if declare -F cleanup_sandbox >/dev/null; then cleanup_sandbox; fi
  if ((REPORTED == 0)); then report_fixed error "the OpenCI script stopped unexpectedly"; fi
}

# Runs one foreground child in its own session/process group, so a termination signal can reach
# the child and every descendant and be waited out before this shell exits. Background jobs of a
# non-interactive bash inherit SIGINT/SIGQUIT ignored, so env restores default handling for every
# handled signal before setsid execs the child (letting the child's own signal traps run).
ACTIVE_CHILD=
SPAWNING=0
PENDING_SIGNAL=
PENDING_CODE=0
run_child() {
  local status=0 sig code
  SPAWNING=1
  env --default-signal=HUP,INT,QUIT,TERM setsid "$@" &
  ACTIVE_CHILD=$!
  SPAWNING=0
  if [[ -n $PENDING_SIGNAL ]]; then
    trap '' INT TERM HUP
    sig=$PENDING_SIGNAL code=$PENDING_CODE
    PENDING_SIGNAL=
    stop_active_child "$sig"
    exit "$code"
  fi
  wait "$ACTIVE_CHILD" || status=$?
  ACTIVE_CHILD=
  return "$status"
}
stop_active_child() {
  local sig=$1 pid=$ACTIVE_CHILD i=0
  [[ -n $pid ]] || return 0
  ACTIVE_CHILD=
  while { kill -0 -- "-$pid" 2>/dev/null || kill -0 "$pid" 2>/dev/null; } && ((i < 50)); do
    # Retry until the child has entered its process group, then signal the whole group.
    kill -s "$sig" -- "-$pid" 2>/dev/null || kill -s "$sig" "$pid" 2>/dev/null || true
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 -- "-$pid" 2>/dev/null; then kill -KILL -- "-$pid" 2>/dev/null || true; fi
  if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null || true; fi
  wait "$pid" 2>/dev/null || true
}
on_signal() {
  if [[ -z $ACTIVE_CHILD ]] && ((SPAWNING)); then
    # The fork has not recorded its pid yet; run_child stops it as soon as $! is known.
    # Keep the traps active here so a child forked after this point does not inherit ignored signals.
    PENDING_SIGNAL=$2
    PENDING_CODE=$1
    return 0
  fi
  trap '' INT TERM HUP
  if [[ -n $ACTIVE_CHILD ]]; then stop_active_child "$2"; fi
  exit "$1"
}

validate_inputs() {
  [[ ${OPENCI_REPO-} =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$ && ${OPENCI_REPO#*/} != . && ${OPENCI_REPO#*/} != .. ]] || die "invalid repo input"
  [[ ${OPENCI_SHA-} =~ ^[0-9a-f]{40}$ ]] || die "invalid sha input"
  [[ ${OPENCI_RUN_ID-} =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] || die "invalid run_id input"
  [[ ${OPENCI_TIMEOUT_SEC-} =~ ^[1-9][0-9]{0,4}$ ]] && ((OPENCI_TIMEOUT_SEC <= 10800)) || die "invalid timeout_sec input"
  [[ ${GITHUB_RUN_ID-} =~ ^[0-9]+$ && ${GITHUB_RUN_ATTEMPT-} =~ ^[0-9]+$ ]] || die "missing GitHub run context"
  # The command is decoded and checked again by the runner (UTF-8, at most 4096 bytes); here only its transport is vetted.
  local command_b64=${OPENCI_COMMAND_B64-}
  [[ $command_b64 =~ ^[A-Za-z0-9+/]*={0,2}$ ]] && ((${#command_b64} <= MAX_COMMAND_B64_CHARS)) || die "invalid command_b64 input"
  [[ ${OPENCI_PROXY_TOKEN-} =~ ^[A-Za-z0-9._-]{0,256}$ ]] || die "invalid proxy_token input"
}

# Some runner images ship Docker but no bubblewrap. Docker's default seccomp refuses nested user namespaces, so a
# repository's own sandbox tests fail there: install bubblewrap first when the runner can (root or passwordless sudo),
# and record the outcome in the job log without changing the sandbox choice.
ensure_bwrap() {
  local bwrap_status=already-present
  local -a as_root=()
  if ! command -v bwrap >/dev/null; then
    if ! command -v apt-get >/dev/null; then
      bwrap_status=skipped
    elif [[ $(id -u) == 0 ]]; then
      as_root=()
    elif sudo -n true 2>/dev/null; then
      # Passwordless sudo on an egress-only host (microVM runners): keep the proxy settings apt needs to reach the mirror.
      as_root=(sudo -n --preserve-env=http_proxy,https_proxy,HTTP_PROXY,HTTPS_PROXY,no_proxy,NO_PROXY)
    else
      bwrap_status=skipped
    fi
    if [[ $bwrap_status != skipped ]]; then
      if timeout 180 "${as_root[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends bubblewrap >/dev/null 2>&1 ||
        { timeout 120 "${as_root[@]}" apt-get update -qq >/dev/null 2>&1 &&
          timeout 180 "${as_root[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends bubblewrap >/dev/null 2>&1; } &&
        command -v bwrap >/dev/null; then
        bwrap_status=installed
      else
        bwrap_status=failed
      fi
    fi
  fi
  echo "openci: bwrap=$bwrap_status"
}

if [[ ${BASH_SOURCE[0]} != "$0" ]]; then return 0; fi

# The report marker must reach the workflow's stdout even when a signal trap runs while a
# foreground child's output redirection is in effect.
exec {REPORT_FD}>&1

# Any stray "::" in tool output stays inert for the rest of this step.
printf '::stop-commands::%s\n' "$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
trap on_exit EXIT
trap 'on_signal 130 INT' INT
trap 'on_signal 143 TERM' TERM
trap 'on_signal 129 HUP' HUP
validate_inputs

for tool in curl tar sha256sum sha512sum base64 ldd timeout setsid env; do
  command -v "$tool" >/dev/null || die "required tool missing: $tool"
done
ensure_bwrap
if ! command -v bwrap >/dev/null && ! command -v docker >/dev/null; then
  die "no network-isolated sandbox available (need bwrap or docker)"
fi

job=$GITHUB_RUN_ID-$GITHUB_RUN_ATTEMPT
# Commands may build whole projects, so the sandbox gets most of the runner: 85% of its memory (RSS watchdog),
# all its CPUs, and writable space up to its free disk minus a 1 GB reserve (set below, 20 GB at most).
mem_total_mb=$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo)
[[ $mem_total_mb =~ ^[0-9]+$ ]] || die "could not read the runner's memory"
SANDBOX_MEM_MB=$((mem_total_mb * 85 / 100))
((SANDBOX_MEM_MB < 3072)) && SANDBOX_MEM_MB=3072
((SANDBOX_MEM_MB > 65536)) && SANDBOX_MEM_MB=65536
SANDBOX_CPUS=$(nproc 2>/dev/null || echo 2)
((SANDBOX_CPUS > 64)) && SANDBOX_CPUS=64
SANDBOX_PIDS=2048
SANDBOX_TMP_MB=1024
SANDBOX_TMP_CAP_MB=20480
# The source streams from GitHub to disk, so memory no longer bounds it: the caps follow the job time and the runner's free disk.
SOURCE_ARCHIVE_MB=1024
SOURCE_FILE_MB=1024
SOURCE_ENTRIES=100000
SOURCE_DISK_RESERVE_MB=1024

mkdir -p -m 700 "$WORK"
free_mb=$(df -Pm "$WORK" | awk 'NR == 2 { print $4 }')
[[ $free_mb =~ ^[0-9]+$ ]] || die "could not read free disk space"
SOURCE_UNPACKED_MB=$((free_mb - SOURCE_DISK_RESERVE_MB))
((SOURCE_UNPACKED_MB > 4096)) && SOURCE_UNPACKED_MB=4096
((SOURCE_UNPACKED_MB >= 256)) || die "repository is too large for OpenCI: the runner has only ${free_mb} MB of free disk"
SANDBOX_TMP_MB=$((free_mb - SOURCE_DISK_RESERVE_MB))
((SANDBOX_TMP_MB > SANDBOX_TMP_CAP_MB)) && SANDBOX_TMP_MB=$SANDBOX_TMP_CAP_MB
((SANDBOX_TMP_MB >= 1024)) || SANDBOX_TMP_MB=1024
if ! run_child bash "$OPENCI_DIR/provision.sh" "$RUNTIMES" >"$WORK/provision.log" 2>&1; then
  tail -n 5 "$WORK/provision.log"
  die "could not provision the pinned runtimes"
fi
source "$OPENCI_DIR/sandbox.sh"
select_sandbox "openci-empty:$job" "openci.job=$job" || die "no network-isolated sandbox could be started; refusing to run"
# Runner-side facts for diagnosing nested sandboxes (job log only, not the customer report).
echo "openci: sandbox=${SANDBOX_KIND-} host_userns=$(unshare -U true 2>/dev/null && echo ok || echo blocked) uid=$(id -u)"

remaining=$((BUDGET_SEC - SECONDS))
test_timeout=$((remaining - TEARDOWN_SEC))
((test_timeout > OPENCI_TIMEOUT_SEC)) && test_timeout=$OPENCI_TIMEOUT_SEC
((test_timeout >= 1)) || die "not enough time left in the job"

mkdir -m 700 "$WORK/jobs" "$WORK/home"
result=$WORK/result.json
run_child timeout --kill-after=5 "$((remaining - 5))" env -i \
  PATH=/usr/bin:/bin HOME="$WORK/home" \
  OPENCI_BWRAP="$SANDBOX_BIN" OPENCI_PRLIMIT="$SANDBOX_PRLIMIT" OPENCI_WORK_DIR="$WORK/jobs" \
  OPENCI_GOROOT="$RUNTIMES/go" OPENCI_NODE_ROOT="$RUNTIMES/node" OPENCI_PYTHON_ROOT="$RUNTIMES/python" \
  OPENCI_ROOTFS="$RUNTIMES/debian" OPENCI_COMMAND_B64="${OPENCI_COMMAND_B64-}" \
  OPENCI_PROXY_URL="$OPENCI_PROXY_URL" OPENCI_PROXY_TOKEN="${OPENCI_PROXY_TOKEN-}" OPENCI_NETWORK="$OPENCI_NETWORK" \
  OPENCI_MEM_MB="$SANDBOX_MEM_MB" OPENCI_CPUS="$SANDBOX_CPUS" OPENCI_TMP_MB="$SANDBOX_TMP_MB" \
  OPENCI_MAX_PROCS="$SANDBOX_PIDS" OPENCI_MAX_TIMEOUT_SEC=10800 OPENCI_MAX_LOG_KB=16 \
  OPENCI_MAX_ARCHIVE_MB="$SOURCE_ARCHIVE_MB" OPENCI_MAX_UNPACKED_MB="$SOURCE_UNPACKED_MB" \
  OPENCI_MAX_FILE_MB="$SOURCE_FILE_MB" OPENCI_MAX_ENTRIES="$SOURCE_ENTRIES" \
  OPENCI_JOB_BUDGET_SEC="$test_timeout" \
  "$RUNTIMES/bun/bin/bun" "$OPENCI_DIR/batch.js" "$OPENCI_REPO" "$OPENCI_SHA" "$test_timeout" \
  >"$result" 2>/dev/null </dev/null || true

# exec replaces this shell, so its EXIT trap never runs: remove the Docker base image here.
REPORTED=1
cleanup_sandbox
exec "$RUNTIMES/bun/bin/bun" "$OPENCI_DIR/report.mjs" "$result"
