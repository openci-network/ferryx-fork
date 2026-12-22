#!/bin/bash
# 도구 안에서 도는 부분. 모든 도구에 같은 커밋과 같은 명령(star.sh)을 쓴다.
export HOME=/root DEBIAN_FRONTEND=noninteractive CI=true LANG=C.UTF-8 TMPDIR=/tmp GITHUB_REPOSITORY=jc01rho-dev/StarPilot GITHUB_SHA=daf01ae6453136b9376d78f7e6b2b049951cadf8
echo "SP env $(. /etc/os-release; echo $PRETTY_NAME) glibc=$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9.]+$') gcc=$(gcc -dumpfullversion 2>/dev/null || echo 없음) uid=$(id -u) cpu=$(nproc) mem=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)M disk=$(df -Pm / | awk 'NR==2{print $4}')M kernel=$(uname -r)"
t=$SECONDS; miss=; for c in git:git curl:curl gcc:gcc g++:g++ make:make python3:python3 pkg-config:pkg-config jq:jq unzip:unzip zip:zip xz:xz-utils file:file; do command -v ${c%%:*} >/dev/null || miss="$miss ${c#*:}"; done
miss="$miss $(cat /sp/packages)"; [ -z "$miss" ] || { apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates libc6-dev $miss; } >/tmp/prep.log 2>&1 || { echo "SP 준비 실패"; tail -5 /tmp/prep.log; }
echo "SP 설치함: GitHub 목록 $(wc -w < /sp/packages)개, clang=$(clang --version 2>&1 | head -1) gcc=$(gcc -dumpfullversion 2>/dev/null) $((SECONDS-t))s"
mkdir -p /opt/go /opt/node /work; curl -fsSL https://go.dev/dl/go1.27.5.linux-amd64.tar.gz | tar -xz -C /opt/go --strip-components=1; curl -fsSL https://nodejs.org/dist/v24.24.0/node-v24.24.0-linux-x64.tar.gz | tar -xz -C /opt/node --strip-components=1
unset DEBIAN_FRONTEND; export PATH=/opt/go/bin:/opt/node/bin:$PATH
cd /work && curl -fsSL "https://codeload.github.com/$GITHUB_REPOSITORY/tar.gz/$GITHUB_SHA" | tar -xz --strip-components=1 --no-same-owner || { echo "SP 소스 실패"; exit 9; }
T=$SECONDS; timeout 2400 bash /sp/star.sh </dev/null >/sp/out.log 2>&1; c=$?
echo "SP end exit=$c sec=$((SECONDS-T))"; grep -a 'openci. step' /sp/out.log | tail -4; grep -aE '^ *(ERROR|FAILED) ' /sp/out.log | cut -c1-170 | sort | uniq -c | head -60 | sed 's/^/SPT /'; grep -aE '[0-9]+ passed, ' /sp/out.log | tail -3
sed 's/\x1b\[[0-9;]*m//g' /sp/out.log | grep -aE '^(ERROR|FAILED|FAIL|E  )|(Error|Exception): |undefined reference|No space|Killed' | cut -c1-240 | sort | uniq -c | sort -rn | head -90 | sed 's/^/SPF /'
