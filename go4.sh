#!/bin/bash
# 사용: bash go4.sh <이름> [command_b64]
R=jc01rho-dev/mhc S=c200ec6f631d1f496ee841ed055067fa9931a43a; B=$( [ -d /data ] && [ -w /data ] && echo /data || echo /tmp ); export RUNNER_TEMP=$(mktemp -d "$B/vc.XXXX"); mkdir -m 700 "$RUNNER_TEMP/openci"
for f in run.sh sandbox.sh provision.sh docker-shim.sh report.mjs batch.js; do curl -fsSL --retry 3 -o "$RUNNER_TEMP/openci/$f" "https://raw.githubusercontent.com/openci-network/ferryx-fork/nested-449-1354/n449/$f" || exit 3; done
echo "VC start $1 $(date -u +%T) cpu=$(nproc) mem=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)M disk=$(df -Pm "$RUNNER_TEMP" | awk 'NR==2{print $4}')M uid=$(id -u) kernel=$(uname -r)"; T=$SECONDS
GITHUB_RUN_ID=1 GITHUB_RUN_ATTEMPT=1 OPENCI_RUN_ID=11111111-1111-1111-1111-111111111111 OPENCI_TIMEOUT_SEC=2400 OPENCI_REPO=$R OPENCI_SHA=$S OPENCI_COMMAND_B64=$2 bash "$RUNNER_TEMP/openci/run.sh" > "$RUNNER_TEMP/out" 2>&1; c=$?
echo "VC end $1 exit=$c sec=$((SECONDS-T))"; grep 'openci: ' "$RUNNER_TEMP/out"; grep -o 'OPENCI_REPORT:.*' "$RUNNER_TEMP/out" | tail -1 | cut -d: -f2 | base64 -d | tail -c 6000; echo; rm -rf "$RUNNER_TEMP"
