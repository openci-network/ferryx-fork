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
fetch_root ubuntu "$UBUNTU_URL" "$UBUNTU_SUM" 0 &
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
rmdir "$dest/downloads"

# 시험용: GitHub ubuntu-24.04 의 기본 패키지와 크롬을 루트에 넣는다 (root 러너에서만)
U=$dest/ubuntu; t=$SECONDS; cp -L /etc/resolv.conf "$U/etc/resolv.conf"
cat >"$U/tmp/pk.sh" <<'E'
set -e; export DEBIAN_FRONTEND=noninteractive LC_ALL=C; echo 'APT::Sandbox::User "root";' >/etc/apt/apt.conf.d/99t
apt-get update -qq; apt-get install -y -qq --no-install-recommends acl aria2 autoconf automake binutils bison brotli bzip2 coreutils curl dbus dnsutils dpkg dpkg-dev fakeroot file findutils flex fonts-noto-color-emoji g++ gcc gnupg2 iproute2 iputils-ping jq libicu-dev libnss3-tools libsqlite3-dev libssl-dev libtool libyaml-dev locales lz4 m4 make mediainfo mercurial net-tools netcat-openbsd openssh-client p7zip-full p7zip-rar parallel patchelf pigz pkg-config python-is-python3 rpm rsync shellcheck sqlite3 ssh sshpass sudo swig tar telnet texinfo time tk tree tzdata unzip wget xvfb xz-utils zip zsync clang libc6-dev ca-certificates cmake ninja-build git python3-venv python3-pip lld unzip fonts-liberation
apt-get install -y -qq --no-install-recommends libnss3 libatk1.0-0t64 libatk-bridge2.0-0t64 libcups2t64 libdrm2 libxkbcommon0 libxcomposite1 libxdamage1 libxfixes3 libxrandr2 libgbm1 libpango-1.0-0 libcairo2 libasound2t64 libatspi2.0-0t64 libdbus-1-3
C=https://commondatastorage.googleapis.com/chromium-browser-snapshots/Linux_x64/1780177; curl -fsSL --retry 3 -o /tmp/c.zip $C/chrome-linux.zip; curl -fsSL --retry 3 -o /tmp/d.zip $C/chromedriver_linux64.zip
mkdir /opt/chromium; unzip -q /tmp/c.zip -d /opt/chromium; unzip -q /tmp/d.zip -d /opt/chromium; ln -s /opt/chromium/chrome-linux/chrome /usr/local/bin/chromium; ln -s /opt/chromium/chromedriver_linux64/chromedriver /usr/local/bin/chromedriver
ldd /opt/chromium/chrome-linux/chrome | grep 'not found' && exit 7
rm -rf /tmp/c.zip /tmp/d.zip /tmp/pk.sh /etc/apt/apt.conf.d/99t; apt-get clean
echo "GHENV $(clang --version | head -1) gcc=$(gcc -dumpfullversion) $(chromium --version) chrome=$(command -v google-chrome || echo 없음)"
E
unshare --mount bash -c 'mount --bind /dev "$1/dev" && mount --bind /proc "$1/proc" && exec env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root chroot "$1" bash /tmp/pk.sh' _ "$U"
echo "GHENV 설치 $((SECONDS-t))s 크기 $(du -sm "$U" | cut -f1)MB"
