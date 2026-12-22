#!/bin/bash
# Codespaces 용. 사용: sudo bash cs.sh <종류>...   (한 번에 준 것은 나란히 돈다) 끝나면 sudo bash cs.sh clean
[ "$(id -u)" = 0 ] || { echo "sudo 로 실행"; exit 1; }
B=/tmp/vc-tools; mkdir -p $B; command -v setfacl >/dev/null && setfacl -b -k $B; chmod 755 $B; U=https://raw.githubusercontent.com/openci-network/ferryx-fork/tool-cs-1306
export DOCKER_HOST=unix://$B/docker.sock HOME=$B/home UV_CACHE_DIR=$B/uv MSB_HOME=$B/msb PATH=$B/bin:$PATH UV_TOOL_BIN_DIR=$B/bin UV_TOOL_DIR=$B/uvtools; mkdir -p $HOME $B/bin; mkdir -p -m 700 $MSB_HOME
AIO=ghcr.io/agent-infra/sandbox@sha256:9a597aaa3716aca2fd42a517ceedc41063e5ceedcef43eb68bf7c059c0128b7a
CI=opensandbox/code-interpreter@sha256:3d4116d89de2c4b4915ca286f5b8db98cd735bd8ff7f7c928dcebf2526b75825
U24=ubuntu@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a
if [ "$1" = clean ]; then docker ps -aq | xargs -r docker rm -f >/dev/null 2>&1; pkill -f opensandbox-server; kill $(cat $B/docker.pid) 2>/dev/null; sleep 4; iptables -t nat -D POSTROUTING -s 10.201.0.0/24 ! -o vcbr0 -j MASQUERADE; iptables -D FORWARD -i vcbr0 -j ACCEPT; iptables -D FORWARD -o vcbr0 -j ACCEPT; ip link del vcbr0; rm -rf $B; echo 정리함; exit; fi
for f in star.sh inner.sh packages; do curl -fsSL --retry 3 -o $B/$f $U/$f; done
if ! docker info >/dev/null 2>&1; then
  ip link add vcbr0 type bridge; ip addr add 10.201.0.1/24 dev vcbr0; ip link set vcbr0 up
  iptables -t nat -A POSTROUTING -s 10.201.0.0/24 ! -o vcbr0 -j MASQUERADE; iptables -I FORWARD -i vcbr0 -j ACCEPT; iptables -I FORWARD -o vcbr0 -j ACCEPT; sysctl -qw net.ipv4.ip_forward=1
  (setsid dockerd --feature containerd-snapshotter=false --storage-driver overlay2 --containerd-namespace vctools --containerd-plugins-namespace vctools-plugins --data-root $B/docker --exec-root $B/exec -H $DOCKER_HOST -p $B/docker.pid --bridge vcbr0 --iptables=false --ip6tables=false --dns 8.8.8.8 >$B/dockerd.log 2>&1 &); for i in $(seq 40); do docker info >/dev/null 2>&1 && break; sleep 1; done
fi
docker info >/dev/null 2>&1 || { echo "SP dockerd 실패"; tail -5 $B/dockerd.log; exit 1; }
docker info -f 'SP 저장소 {{.Driver}} {{.DockerRootDir}}'; [ "$(docker info -f '{{.Driver}}')" = overlay2 ] || { echo "SP 저장 방식이 달라 멈춤"; exit 1; }
# 기본 디스크(/)를 지킨다: 시작할 때보다 1.5GB 넘게 줄면 내 컨테이너와 dockerd 를 멈춘다
free() { df -Pm / | awk 'NR==2{print $4}'; }; F0=$(free); echo "SP / 여유 $F0 M, 작업 디스크 여유 $(df -Pm $B | awk 'NR==2{print $4}')M"
( while sleep 3; do if [ $(free) -lt $((F0-1500)) ]; then echo "SP 기본 디스크가 줄어 멈춤 $(free)M" >>$B/guard.log; docker ps -aq | xargs -r docker rm -f; kill $(cat $B/docker.pid); exit; fi; done ) & GUARD=$!; trap 'kill $GUARD 2>/dev/null' EXIT
command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | UV_INSTALL_DIR=$B/bin sh >/dev/null 2>&1
one() { local K=$1 D=$B/$1 T=$SECONDS I S; rm -rf $D; mkdir -p $D; cp $B/star.sh $B/inner.sh $B/packages $D; echo "SP 도구 $K 시작 $(date -u +%T)"
  pull() { docker pull -q $1 >/dev/null || { echo "SP 이미지 못 받음 $1"; return 1; }; echo "SP 이미지 $(docker image inspect -f '{{.Size}}' $1 | awk '{print int($1/1e6)}')MB 받기 $((SECONDS-T))s"; }
  case $K in
  aio) pull $AIO && docker run -d --name aio --security-opt seccomp=unconfined -v $D:/sp $AIO >/dev/null; sleep 8; docker exec -u 0 aio bash /sp/inner.sh ;;
  docker-u24) pull $U24 && docker run --rm --name du24 -v $D:/sp $U24 bash /sp/inner.sh ;;
  msb-u24) curl -fsSL https://github.com/superradcompany/microsandbox/releases/download/v0.8.7/install.sh | sh -s -- --version v0.8.7 2>&1 | tail -4; export PATH=$MSB_HOME/bin:$PATH; msb --version || return; msb run --cpus 4 --memory 8G --root-disk 40G -v $D:/sp docker.io/library/$U24 -- bash /sp/inner.sh ;;
  osb-u24|osb-default) [ $K = osb-u24 ] && I=$U24 || I=$CI; pull $I
    ( flock 9; if ! curl -s localhost:18080/health >/dev/null; then uv tool install -q opensandbox-cli==1.3.1; uvx opensandbox-server@1.3.1 init-config $HOME/.sandbox.toml --example docker >/dev/null 2>&1; sed -i 's/^port = 8080/port = 18080/; s#^allowed_host_paths = .*#allowed_host_paths = ["'$B'"]#' $HOME/.sandbox.toml; (OPENSANDBOX_INSECURE_SERVER=YES setsid uvx opensandbox-server@1.3.1 9>&- >$B/server.log 2>&1 &); for i in $(seq 120); do curl -s localhost:18080/health >/dev/null && break; sleep 1; done; osb config init >/dev/null 2>&1; osb config set connection.domain localhost:18080 >/dev/null; osb config set connection.protocol http >/dev/null; fi ) 9>$B/lock
    echo '[{"name":"sp","host":{"path":"'$D'"},"mountPath":"/sp"}]' >$D/vol.json
    docker pull -q opensandbox/execd:release-1.3.0 >/dev/null
    osb sandbox create --image $I --timeout 90m --resource cpu=4 --resource memory=8Gi --ready-timeout 240s --volumes-file $D/vol.json -o json >$D/create.json 2>&1; S=$(grep -oE '"id": *"[^"]+' $D/create.json | head -1 | cut -d'"' -f4)
    if [ -z "$S" ]; then echo "SP 상자 못 만듦"; tail -6 $D/create.json; tail -8 $B/server.log; else echo "SP 상자 $S"; docker inspect -f 'SP 설정 {{.Config.Image}} user={{.Config.User}} capdrop={{.HostConfig.CapDrop}} sec={{.HostConfig.SecurityOpt}} mem={{.HostConfig.Memory}} pids={{.HostConfig.PidsLimit}}' $(docker ps -q) | cut -c1-260; osb command run $S -o raw --timeout 80m -- bash /sp/inner.sh; fi ;;
  esac 2>&1; echo "SP 전체 $K $((SECONDS-T))s"; }
for K in "$@"; do one $K > $B/$K.result 2>&1 & P="$P $!"; done; wait $P; echo "SP / 여유 끝 $(free)M"; cat $B/guard.log 2>/dev/null; for K in "$@"; do echo "===== $K"; tail -c 6000 $B/$K.result; done
