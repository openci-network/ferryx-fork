#!/bin/bash
# 사용: bash tool.sh aio | osb-default | osb-u24 | docker-u24 | msb-u24   (root)
K=$1; D=$(mktemp -d "$( [ -w /data ] && echo /data || echo ${VC_BASE:-/tmp} )/sp.XXXX"); U=https://raw.githubusercontent.com/openci-network/ferryx-fork/tool-star-1225
for f in star.sh inner.sh; do curl -fsSL --retry 3 -o "$D/$f" "$U/$f"; done; chmod -R a+rwX "$D"
AIO=ghcr.io/agent-infra/sandbox@sha256:9a597aaa3716aca2fd42a517ceedc41063e5ceedcef43eb68bf7c059c0128b7a
CI=opensandbox/code-interpreter@sha256:3d4116d89de2c4b4915ca286f5b8db98cd735bd8ff7f7c928dcebf2526b75825
U24=ubuntu@sha256:2cdbdced2e493da98397988c0b9d4da21e8d4e4294a9bda51ee17d2df95e246a
if ! docker info >/dev/null 2>&1 && [ $K != msb-u24 ]; then apt-get update -qq; DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker.io >/dev/null 2>&1; docker info >/dev/null 2>&1 || (dockerd --data-root "$D/docker" >"$D/dockerd.log" 2>&1 &); for i in $(seq 30); do docker info >/dev/null 2>&1 && break; sleep 1; done; fi
echo "SP 도구 $K $(date -u +%T) disk=$(df -Pm "$D" | awk 'NR==2{print $4}')M docker=$(docker version -f '{{.Server.Version}}' 2>&1 | head -1)"; T=$SECONDS
pull() { docker pull -q "$1" >/dev/null && echo "SP 이미지 $(docker image inspect -f '{{.Size}}' "$1" | awk '{print int($1/1e6)}')MB 받기 $((SECONDS-T))s"; }
case $K in
aio) pull $AIO; docker run -d --name s --security-opt seccomp=unconfined -v "$D:/sp" $AIO >/dev/null; sleep 5; docker exec -u 0 s bash /sp/inner.sh ;;
docker-u24) pull $U24; docker run --name s -v "$D:/sp" $U24 bash /sp/inner.sh ;;
osb-*) [ $K = osb-u24 ] && I=$U24 || I=$CI; pull $I; export HOME=/root PATH=/root/.local/bin:$PATH; curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null 2>&1
  uvx opensandbox-server@1.3.1 init-config ~/.sandbox.toml --example docker 2>&1 | tail -1; (OPENSANDBOX_INSECURE_SERVER=YES uvx opensandbox-server@1.3.1 >"$D/server.log" 2>&1 &); for i in $(seq 90); do curl -s localhost:8080/health >/dev/null && break; sleep 1; done
  uv tool install -q opensandbox-cli==1.3.1; osb config init >/dev/null 2>&1; osb config set connection.domain localhost:8080 >/dev/null; osb config set connection.protocol http >/dev/null
  R=$(osb sandbox create --image $I --timeout 55m --resource cpu=$(nproc) --resource memory=7Gi --ready-timeout 180s -o json 2>&1); S=$(echo "$R" | grep -oE '"id": *"[^"]+' | head -1 | cut -d'"' -f4); echo "SP 상자 ${S:-실패}"; [ -n "$S" ] || { echo "$R" | tail -8; tail -15 "$D/server.log"; exit 1; }
  B=$(docker ps --format '{{.ID}} {{.Image}}' | grep -v egress | head -1 | cut -d' ' -f1); docker inspect -f 'SP 설정 user={{.Config.User}} capdrop={{.HostConfig.CapDrop}} capadd={{.HostConfig.CapAdd}} sec={{.HostConfig.SecurityOpt}} mem={{.HostConfig.Memory}} cpu={{.HostConfig.NanoCpus}} pids={{.HostConfig.PidsLimit}}' $B
  docker cp "$D/star.sh" $B:/star.sh; docker exec -u 0 $B mkdir -p /sp; docker exec -u 0 $B mv /star.sh /sp/star.sh; docker cp "$D/inner.sh" $B:/sp/inner.sh; osb command run "$S" -o raw --timeout 50m -- bash /sp/inner.sh ;;
esac; echo "SP 전체 $((SECONDS-T))s disk=$(df -Pm "$D" | awk 'NR==2{print $4}')M"
