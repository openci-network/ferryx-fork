#!/bin/bash
# 공급처 비교 시험. 사용: bash go.sh mhc|star|ferryx  (Linux x86_64, bash·curl, root 또는 비밀번호 없는 sudo 와 bwrap/docker)
case $1 in mhc) R=jc01rho-dev/mhc S=c200ec6f631d1f496ee841ed055067fa9931a43a;; star) R=jc01rho-dev/StarPilot S=daf01ae6453136b9376d78f7e6b2b049951cadf8;; ferryx) R=Indosaram/ferryx S=6cf6d4118de0b0af95e0322c139528174cc80918;; *) exit 2;; esac
B=${VC_BASE:-$( [ -d /data ] && [ -w /data ] && echo /data || echo /tmp )}; export RUNNER_TEMP=$(mktemp -d "$B/vc.XXXX"); mkdir -m 700 "$RUNNER_TEMP/openci"
for f in run.sh sandbox.sh provision.sh docker-shim.sh report.mjs batch.js; do curl -fsSL --retry 3 -o "$RUNNER_TEMP/openci/$f" "https://raw.githubusercontent.com/openci-network/ferryx-fork/vendor-check-1140/openci/$f" || exit 3; done
echo "VC start $1 $(date -u +%T) cpu=$(nproc) mem=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)M disk=$(df -Pm "$RUNNER_TEMP" | awk 'NR==2{print $4}')M uid=$(id -u) kernel=$(uname -r)"; T=$SECONDS
GITHUB_RUN_ID=1 GITHUB_RUN_ATTEMPT=1 OPENCI_RUN_ID=11111111-1111-1111-1111-111111111111 OPENCI_TIMEOUT_SEC=${VC_SEC:-3300} OPENCI_REPO=$R OPENCI_SHA=$S bash "$RUNNER_TEMP/openci/run.sh" > "$RUNNER_TEMP/out" 2>&1; c=$?
echo "VC end $1 exit=$c sec=$((SECONDS-T))"; grep 'openci: ' "$RUNNER_TEMP/out"; grep -o 'OPENCI_REPORT:.*' "$RUNNER_TEMP/out" | tail -1 | cut -d: -f2 | base64 -d | tail -c 5000; echo
