#!/usr/bin/env bash
# Downloads the pinned toolchains and unpacks them as self-contained runtime roots.
#   usage: provision.sh <dest>        creates <dest>/{bun,go,node,python,ubuntu}
# Every archive is verified against the checksum pinned below before it is unpacked. Bun runs the
# runner itself; Go, Node and Python are only ever executed inside the sandbox, and ubuntu is the root
# filesystem that commands run in (copied per job, never modified here): Ubuntu Base 24.04, the release of GitHub's
# ubuntu-24.04 runners, so compilers and system libraries match what repositories are tested against there.
set -euo pipefail
export LC_ALL=C
umask 022

GO_URL=https://go.dev/dl/go1.27.5.linux-amd64.tar.gz
GO_SUM=sha256:174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
NODE_URL=https://nodejs.org/dist/v24.24.0/node-v24.24.0-linux-x64.tar.gz
NODE_SUM=sha256:dde10a3a9dc4b3a942ecd0aef322dd9ed3ad869eebe7988cfba8101efd6ea937
PYTHON_URL='https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.13.18%2B20261215-x86_64-unknown-linux-gnu-install_only.tar.gz'
PYTHON_SUM=sha256:f047c0214cc4e037b2189b0d48be9e499bb51d8342fe981d4584b2e1414f9740
BUN_URL=https://registry.npmjs.org/@oven/bun-linux-x64/-/bun-linux-x64-1.4.5.tgz
BUN_SUM=sha512:2165fd0442e8187014b4ca2791e49a35a6705f3464fa80f0e8c93e1c115777728760804d06c20646ea4c64f7203680db2692eeea00098c8a0854f66db75689d6

UBUNTU_URL=https://cdimage.ubuntu.com/ubuntu-base/releases/24.04.5/release/ubuntu-base-24.04.5-base-amd64.tar.gz
UBUNTU_SUM=sha256:e77b6f10c2590cef872b33ee9f635a0e3fd1f57fb074c0e52b5c7f56147a0c86

dest=${1:?usage: provision.sh <dest>}
mkdir -p "$dest/downloads"

# Runs one child command of a fetch job so a termination signal can stop it and reap it.
fetch_child=
stop_fetch_child() {
  if [[ -n ${fetch_child:-} ]]; then
    kill -TERM "$fetch_child" 2>/dev/null || true
    wait "$fetch_child" 2>/dev/null || true
    fetch_child=
  fi
}
on_fetch_signal() {
  stop_fetch_child
  exit 143
}
run_fetch_command() {
  "$@" &
  fetch_child=$!
  local status=0
  wait "$fetch_child" || status=$?
  fetch_child=
  return "$status"
}

# 시험용: 공개 이미지를 층마다 digest 로 확인하며 푼다
fetch_image() {
  local reg=$1 name=$2 digest=$3 tok hdr m d
  if [ "$reg" = ghcr.io ]; then tok=$(curl -fsS "https://ghcr.io/token?scope=repository:$name:pull" | grep -oE '"token":"[^"]+' | cut -d'"' -f4)
  else tok=$(curl -fsS "https://auth.docker.io/token?service=registry.docker.io&scope=repository:$name:pull" | grep -oE '"token":"[^"]+' | cut -d'"' -f4); reg=registry-1.docker.io; fi
  hdr="Authorization: Bearer $tok"; mkdir -p "$dest/ubuntu" "$dest/downloads/l"
  curl -fsSL -H "$hdr" -H 'Accept: application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json' -o "$dest/downloads/m.json" "https://$reg/v2/$name/manifests/$digest"
  echo "${digest#sha256:}  $dest/downloads/m.json" | sha256sum --check --status
  "$dest/node/bin/node" -e 'console.log(JSON.parse(require("fs").readFileSync(process.argv[1])).layers.map(l=>l.digest).join("\n"))' "$dest/downloads/m.json" > "$dest/downloads/layers"
  xargs -P 6 -I{} curl -fsSL --retry 3 -H "$hdr" -o "$dest/downloads/l/{}" "https://$reg/v2/$name/blobs/{}" < "$dest/downloads/layers"
  while read -r d; do
    echo "${d#sha256:}  $dest/downloads/l/$d" | sha256sum --check --status
    tar -tzf "$dest/downloads/l/$d" | { grep -E '(^|/)\.wh\.' || true; } | while read -r w; do case "$w" in */.wh..wh..opq) find "$dest/ubuntu/${w%/*}" -mindepth 1 -delete ;; *) rm -rf "$dest/ubuntu/$(dirname "$w")/$(basename "$w" | sed 's/^\.wh\.//')" ;; esac; done
    tar -xzf "$dest/downloads/l/$d" -C "$dest/ubuntu" --no-same-owner --no-same-permissions --delay-directory-restore --exclude='.wh.*' --exclude='dev/*'
    rm -f "$dest/downloads/l/$d"
  done < "$dest/downloads/layers"
  chmod 1777 "$dest/ubuntu/tmp"; chmod -R u+rwX "$dest/ubuntu"; rm -rf "$dest/downloads"/*
}

# fetch_root <name> <url> <algo:hex> <strip>
fetch_root() {
  local name=$1 url=$2 algo=${3%%:*} sum=${3#*:} strip=$4 file=$dest/downloads/$1.tgz
  trap on_fetch_signal INT TERM HUP
  run_fetch_command curl --proto '=https' --proto-redir '=https' --tlsv1.2 --fail --silent --show-error --location --max-redirs 5 \
    --retry 3 --connect-timeout 15 --max-time 150 --max-filesize 262144000 --output "$file" "$url"
  printf '%s  %s\n' "$sum" "$file" | "${algo}sum" --check --status
  mkdir -p "$dest/$name"
  run_fetch_command tar -xzf "$file" -C "$dest/$name" --strip-components="$strip" --no-same-owner
  rm -f "$file"
}

# The Node and Python binaries link against the host's glibc, which the sandbox does not have.
# Copy exactly the libraries ldd resolves, plus the dynamic loader, into the root's own lib/.
add_host_libraries() {
  local root=$1 exe=$2 listing lib
  listing=$(ldd "$root/bin/$exe")
  if grep -q 'not found' <<<"$listing"; then echo "host libraries missing for $exe" >&2; return 1; fi
  mkdir -p "$root/lib"
  while read -r lib; do
    cp -L "$lib" "$root/lib/${lib##*/}"
  done < <(grep -oE '/[^ ]+ \(0x' <<<"$listing" | sed 's/ (0x$//')
  [[ -f $root/lib/ld-linux-x86-64.so.2 ]]
}

fetch_root bun "$BUN_URL" "$BUN_SUM" 1 &
pids=($!)
fetch_root go "$GO_URL" "$GO_SUM" 1 &
pids+=($!)
fetch_root node "$NODE_URL" "$NODE_SUM" 1 &
pids+=($!)
fetch_root python "$PYTHON_URL" "$PYTHON_SUM" 1 &
pids+=($!)

remaining=("${pids[@]}")
cleanup_fetches() {
  local pid
  for pid in "${remaining[@]}"; do kill -TERM "$pid" 2>/dev/null || true; done
  for pid in "${remaining[@]}"; do wait "$pid" 2>/dev/null || true; done
  remaining=()
}
trap cleanup_fetches EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

# A failed fetch stops the jobs still running and waits for every job, so none keep downloading
# after provisioning fails. The exit status is that of the first failed job as before.
status=0
for i in "${!pids[@]}"; do
  rc=0
  wait "${pids[$i]}" || rc=$?
  if ((rc != 0)); then
    if ((status == 0)); then status=$rc; fi
    for pid in "${pids[@]:$((i + 1))}"; do kill -TERM "$pid" 2>/dev/null || true; done
  fi
  remaining=("${pids[@]:$((i + 1))}")
done
((status == 0)) || exit "$status"

add_host_libraries "$dest/node" node
add_host_libraries "$dest/python" python3
# The runtimes are mounted read-only, so this npm installs global packages into the job's writable /usr/local. This is npm's own
# built-in config file: a user's .npmrc, npm_config_prefix or --prefix still wins, and another npm (nvm, setup-node) never reads it.
mkdir -p "$dest/node/lib/node_modules/npm"
echo 'prefix=/usr/local' >"$dest/node/lib/node_modules/npm/npmrc"
fetch_image docker.io library/buildpack-deps sha256:95775b359277925d6ddb41faf9d36b86c56d7f5c1141b80bb8107be119e54c5c
rm -rf "$dest/downloads"
