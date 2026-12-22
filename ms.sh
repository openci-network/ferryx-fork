#!/bin/bash
# GHCR 공개 이미지 받기·풀기 시간 재기 (이미지는 실행하지 않음)
R=catthehacker/ubuntu T=act-24.04; B=$( [ -d /data ] && [ -w /data ] && echo /data || echo /tmp ); W=$(mktemp -d "$B/m.XXXX"); cd "$W"
A='Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json'
echo "MS 기기 $(date -u +%T) cpu=$(nproc) mem=$(awk '/MemTotal/{print int($2/1024)}' /proc/meminfo)M disk=$(df -Pm "$W" | awk 'NR==2{print $4}')M type=$(df -PT "$W" | awk 'NR==2{print $2}') uid=$(id -u) zstd=$(command -v zstd || echo 없음)"
TK=$(curl -fsSL "https://ghcr.io/token?scope=repository:$R:pull" | python3 -c 'import json,sys;print(json.load(sys.stdin)["token"])')
D=$(curl -fsSL -H "Authorization: Bearer $TK" -H "$A" https://ghcr.io/v2/$R/manifests/$T | python3 -c 'import json,sys;print(next(m["digest"] for m in json.load(sys.stdin)["manifests"] if m["platform"]["architecture"]=="amd64"))')
curl -fsSL -H "Authorization: Bearer $TK" -H "$A" https://ghcr.io/v2/$R/manifests/$D > m.json; python3 -c 'import json;m=json.load(open("m.json"));print("MS 층",len(m["layers"]),"압축",sum(l["size"] for l in m["layers"])//10**6,"MB");open("l","w").write("".join(l["digest"]+"\n" for l in m["layers"]))'
for i in 1 2; do rm -rf r b; mkdir r b; sync; t0=$(date +%s%N)
 n=0; while read -r d; do n=$((n+1)); curl -fsSL -H "Authorization: Bearer $TK" -o b/$(printf %03d $n) https://ghcr.io/v2/$R/blobs/$d & done < l; wait; t1=$(date +%s%N)
 k=0; while read -r d; do k=$((k+1)); echo "${d#sha256:}  b/$(printf %03d $k)"; done < l | sha256sum -c --quiet && ok=맞음 || ok=틀림; t2=$(date +%s%N)
 for f in b/*; do tar -xzf $f -C r --no-same-owner 2>>e; done; t3=$(date +%s%N)
 cp -a r c; t4=$(date +%s%N); echo "MS $i 받기 $(((t1-t0)/1000000))ms 검사 $(((t2-t1)/1000000))ms($ok) 풀기 $(((t3-t2)/1000000))ms 작업복사 $(((t4-t3)/1000000))ms 풀린크기 $(du -sm r | cut -f1)MB 남은디스크 $(df -Pm "$W" | awk 'NR==2{print $4}')M"; rm -rf c; done
sort e 2>/dev/null | uniq -c | sort -rn | head -3; cd /; rm -rf "$W"
