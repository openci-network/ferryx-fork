#!/bin/bash
# 새 작업 환경 시험. 사용: bash go3.sh <u24|deb> <저장소> <커밋>
IMG=$1 R=$2 S=$3; B=$( [ -d /data ] && [ -w /data ] && echo /data || echo /tmp ); export RUNNER_TEMP=$(mktemp -d "$B/vc.XXXX"); mkdir -m 700 "$RUNNER_TEMP/openci"
for f in run.sh sandbox.sh provision.sh docker-shim.sh report.mjs batch.js; do curl -fsSL --retry 3 -o "$RUNNER_TEMP/openci/$f" "https://raw.githubusercontent.com/openci-network/ferryx-fork/img-check-1206/$IMG/$f" || exit 3; done
if [ -n "$MEASURE" ]; then for i in 1 2 3; do t0=$(date +%s%N); bash "$RUNNER_TEMP/openci/provision.sh" "$RUNNER_TEMP/pm" >/dev/null 2>&1; echo "VC provision $IMG $i $(( ($(date +%s%N)-t0)/1000000 ))ms exit=$?"; r="$RUNNER_TEMP/pm/ubuntu"; [ -d "$r" ] || r="$RUNNER_TEMP/pm/debian"; t0=$(date +%s%N); cp -a "$r" "$RUNNER_TEMP/cp"; echo "VC copy $IMG $i $(( ($(date +%s%N)-t0)/1000000 ))ms root=$(du -sm "$r" | cut -f1)M all=$(du -sm "$RUNNER_TEMP/pm" | cut -f1)M"; rm -rf "$RUNNER_TEMP/pm" "$RUNNER_TEMP/cp"; done; fi
echo "VC start $IMG $R $(date -u +%T) cpu=$(nproc) mem=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)M disk=$(df -Pm "$RUNNER_TEMP" | awk 'NR==2{print $4}')M"; T=$SECONDS
low=$RUNNER_TEMP/low; ( m=999999; while sleep 2; do a=$(df -Pm "$RUNNER_TEMP" | awk 'NR==2{print $4}'); [ "$a" -lt "$m" ] && m=$a && echo $m > "$low"; done ) & W=$!
GITHUB_RUN_ID=1 GITHUB_RUN_ATTEMPT=1 OPENCI_RUN_ID=11111111-1111-1111-1111-111111111111 OPENCI_TIMEOUT_SEC=3300 OPENCI_REPO=$R OPENCI_SHA=$S bash "$RUNNER_TEMP/openci/run.sh" > "$RUNNER_TEMP/out" 2>&1; c=$?; kill $W
echo "VC end $IMG $R exit=$c sec=$((SECONDS-T)) disk_low=$(cat "$low")M"; grep 'openci: ' "$RUNNER_TEMP/out"; grep -o 'OPENCI_REPORT:.*' "$RUNNER_TEMP/out" | tail -1 | cut -d: -f2 | base64 -d | tail -c 3500; echo; rm -rf "$RUNNER_TEMP"
