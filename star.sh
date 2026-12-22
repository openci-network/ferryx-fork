# openci: derived from .github/workflows/tests.yaml, job unit_tests (unit tests)
set -o pipefail
openci_note() { echo "[openci] note: $*"; }
# The path of an installed program. Launchers are told apart by file, not by path text: PATH may spell their directory in any way.
openci_installed() {
  local found launcher
  while IFS= read -r found && [ -n "$found" ]; do
    for launcher in /opt/openci/tools/*; do [ "$found" -ef "$launcher" ] && continue 2; done
    printf '%s\n' "$found"; return 0
  done <<<"$(type -aP "$1")"
  return 1
}
openci_need() {
  local cmd=$1 pkgs; shift; pkgs=("$@"); [ ${#pkgs[@]} -gt 0 ] || pkgs=("$cmd")
  openci_installed "$cmd" >/dev/null && return 0
  echo "[openci] installing ${pkgs[*]}"
  apt-get update -qq && apt-get install -y -qq --no-install-recommends "${pkgs[@]}" >/dev/null
}
# openci_checkout <submodules: false|true|recursive> <fetch-depth, 0 = full history>
# /work arrives as an archive: fetch its commit so history and submodules work, or fall back to a one-commit repository.
# Files already in /work are never overwritten. The one commit also holds the tracked files that .gitignore matches (-f). Without a
# repository the step goes on: only a step that uses git can fail.
openci_checkout() {
  openci_need git git ca-certificates || { echo "[openci] note: git could not be installed; continuing without a git repository" >&2; return 0; }
  git config --global --get-all safe.directory 2>/dev/null | grep -qxF "*" || git config --global --add safe.directory "*"
  if [ ! -d /work/.git ]; then
    local depth=(--depth "$2"); [ "$2" != 0 ] || depth=()
    if git -C /work init -q && git -C /work fetch -q "${depth[@]}" "https://github.com/$GITHUB_REPOSITORY" "$GITHUB_SHA" && git -C /work reset -q FETCH_HEAD; then
      git -C /work remote add origin "https://github.com/$GITHUB_REPOSITORY"
    else
      echo "[openci] note: the commit could not be fetched; continuing with a one-commit repository" >&2
      git -C /work add -A -f && git -C /work -c user.name=openci -c user.email=runner@openci.network commit -q --no-verify --allow-empty -m "OpenCI checkout of $GITHUB_SHA" ||
        { echo "[openci] note: the git repository could not be created; continuing without it" >&2; return 0; }
    fi
  fi
  case "$1" in
    true) git -C /work submodule update --init --depth 1 >&2 ;;
    recursive) git -C /work submodule update --init --recursive --depth 1 >&2 ;;
  esac
}
# openci_zig [version]: a ziglang.org release, by default the minimum_zig_version of ./build.zig.zon, else the latest stable one.
openci_zig() {
  local want=$1 found index version url sum mirror
  openci_need curl curl ca-certificates && openci_need xz xz-utils || return
  [ -n "$want" ] || want=$(sed -nE 's/.*minimum_zig_version *= *"([^"]+)".*/\1/p' build.zig.zon 2>/dev/null | head -n1)
  index=$(curl -fsSL --retry 3 https://ziglang.org/download/index.json) || { echo "[openci] the ziglang.org release list could not be fetched" >&2; return 1; }
  found=$(printf '%s' "$index" | WANT="$want" /opt/bun/bin/bun -e '
    const index = Object.entries(await Bun.stdin.json()), want = process.env.WANT;
    const pick = want && want !== "latest" ? index.find(([name, release]) => name === want || release.version === want) : index.find(([name]) => name !== "master");
    const build = pick?.[1]["x86_64-linux"];
    if (build) console.log(pick[1].version ?? pick[0], build.tarball, build.shasum);') || { echo "[openci] the ziglang.org release list could not be read" >&2; return 1; }
  [ -n "$found" ] || { echo "[openci] zig $want is not a release listed on ziglang.org" >&2; return 1; }
  read -r version url sum <<<"$found"
  # ziglang.org is slow and asks CI to use its community mirrors; the checksum of ziglang.org's own index decides what is accepted.
  for mirror in $(curl -fsSL --max-time 20 https://ziglang.org/download/community-mirrors.txt | shuf -n 4) "${url%/*}"; do
    if ! curl -fsSL --connect-timeout 10 --speed-limit 200000 --speed-time 15 -o /tmp/openci-zig.tar.xz "$mirror/${url##*/}?source=openci"; then
      echo "[openci] zig $version could not be downloaded from $mirror" >&2
      rm -f /tmp/openci-zig.tar.xz
      continue
    fi
    if echo "$sum  /tmp/openci-zig.tar.xz" | sha256sum --check --status; then break; fi
    echo "[openci] zig $version from $mirror did not match the sha256 from ziglang.org" >&2
    rm -f /tmp/openci-zig.tar.xz
  done
  [ -f /tmp/openci-zig.tar.xz ] || { echo "[openci] zig $version could not be downloaded" >&2; return 1; }
  mkdir -p "/usr/local/lib/zig-$version" && tar -xJf /tmp/openci-zig.tar.xz --no-same-owner --strip-components=1 -C "/usr/local/lib/zig-$version" || return
  rm -f /tmp/openci-zig.tar.xz
  ln -sfn "/usr/local/lib/zig-$version/zig" /usr/local/bin/zig
}
OPENCI_STEP_OUTCOME=(); OPENCI_STEP_CONCLUSION=(); OPENCI_RUNTIME_VALUES=()
openci_fail() { echo "[openci] step $1 failed (exit $2)"; exit "$2"; }
openci_truthy() { case "$1" in Z:|S:|B:0|N:0|N:NaN) return 1 ;; *) return 0 ;; esac; }
openci_text() {
  local t="${1%%:*}" v="${1#*:}"
  case "$t" in S|N) printf '%s' "$v" ;; B) [ "$v" = 1 ] && printf 'true' || printf 'false' ;; esac
}
openci_num() {
  local t="${1%%:*}" v="${1#*:}"
  case "$t" in
    N) printf '%s' "$v" ;;
    B) [ "$v" = 1 ] && printf '1' || printf '0' ;;
    Z) printf '0' ;;
    S)
      v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
      if [ -z "$v" ]; then printf '0'
      elif [[ $v =~ ^[+-]?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$ ]]; then printf '%s' "$v"
      elif [[ $v =~ ^0[xX][0-9a-fA-F]+$ ]]; then printf '%d' "$((v))"
      elif [[ $v =~ ^0[oO][0-7]+$ ]]; then printf '%d' "$((8#${v:2}))"
      else printf 'nan'; fi ;;
  esac
}
openci_eq() {
  local a="$1" b="$2" x y
  if [[ $a == S:* && $b == S:* ]]; then x="${a:2}"; y="${b:2}"; [ "${x,,}" = "${y,,}" ]; return; fi
  x=$(openci_num "$a"); y=$(openci_num "$b")
  [ "$x" != nan ] && [ "$y" != nan ] && awk -v x="$x" -v y="$y" 'BEGIN { exit !(x + 0 == y + 0) }'
}
openci_cmp() {
  local a b; a=$(openci_num "$2"); b=$(openci_num "$3")
  awk -v op="$1" -v a="$a" -v b="$b" 'BEGIN { if (a == "nan" || b == "nan") exit 1; a += 0; b += 0; if (op == "<") exit !(a < b); if (op == "<=") exit !(a <= b); if (op == ">") exit !(a > b); exit !(a >= b) }'
}
openci_contains() { local h n; h=$(openci_text "$1"); n=$(openci_text "$2"); h="${h,,}"; n="${n,,}"; [[ $h == *"$n"* ]]; }
openci_startswith() { local h n; h=$(openci_text "$1"); n=$(openci_text "$2"); h="${h,,}"; n="${n,,}"; [[ $h == "$n"* ]]; }
openci_endswith() { local h n; h=$(openci_text "$1"); n=$(openci_text "$2"); h="${h,,}"; n="${n,,}"; [[ $h == *"$n" ]]; }
openci_load() {
  local line name value delim nl=$'\n' re='^([A-Za-z_][A-Za-z0-9_]*)<<(.+)$'
  if [ -s "$GITHUB_ENV" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      if [[ $line =~ $re ]]; then
        name=${BASH_REMATCH[1]}; delim=${BASH_REMATCH[2]}; value=
        while IFS= read -r line && [ "$line" != "$delim" ]; do value+="${value:+$nl}$line"; done
        export "$name=$value"
      elif [[ $line == ?*=* && ${line%%=*} =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then export "${line%%=*}=${line#*=}"; fi
    done <"$GITHUB_ENV"
    : >"$GITHUB_ENV"
  fi
  if [ -s "$GITHUB_PATH" ]; then
    while IFS= read -r line || [ -n "$line" ]; do if [ -n "$line" ]; then PATH="$line:$PATH"; fi; done <"$GITHUB_PATH"
    export PATH
    : >"$GITHUB_PATH"
  fi
}
sudo() { while [ $# -gt 0 ]; do case "$1" in -E|-n|-H|-S) shift ;; *) break ;; esac; done; "$@"; }
sysctl() { case " $* " in *" -w "*|*=*) echo "[openci] note: sysctl $* ignored (the sandbox cannot change the host kernel)"; return 0 ;; esac; command sysctl "$@"; }
export -f sudo sysctl
# The job is uid 0 of a single-id namespace, so tar cannot chown extracted files to their archived owner (EINVAL): keep them ours.
export TAR_OPTIONS=--no-same-owner
export RUNNER_OS=Linux RUNNER_ARCH=X64 RUNNER_NAME=openci RUNNER_TEMP=/root/runner-temp GITHUB_WORKSPACE=/work GITHUB_EVENT_NAME=push
mkdir -p "$RUNNER_TEMP"
export GITHUB_ENV="$RUNNER_TEMP/github_env" GITHUB_PATH="$RUNNER_TEMP/github_path" GITHUB_OUTPUT="$RUNNER_TEMP/github_output" GITHUB_STEP_SUMMARY="$RUNNER_TEMP/github_step_summary"
: >"$GITHUB_ENV"; : >"$GITHUB_PATH"; : >"$GITHUB_OUTPUT"; : >"$GITHUB_STEP_SUMMARY"
export GITHUB_SHA='daf01ae6453136b9376d78f7e6b2b049951cadf8' GITHUB_REPOSITORY='jc01rho-dev/StarPilot'
export CI='1'
export PYTHONPATH='/work'
echo '[openci] derived from .github/workflows/tests.yaml, job unit_tests (unit tests): 14 steps'
echo '[openci] step 1: actions/checkout@v7'
{ openci_checkout false 1; } || openci_fail 1 $?
echo '[openci] step 2: Provide JavaScript runtime for Galaxy contract tests'
{ openci_note 'actions/setup-node@v7: requested node-version 24, using the mounted Node:' "$(node --version 2>&1 | head -n1)"; } || openci_fail 2 $?
echo '[openci] step 3: Provide pinned map provider toolchain'
{ openci_note 'actions/setup-go@v7: requested go-version 1.25.1, using the mounted Go:' "$(go version 2>&1 | head -n1)"; } || openci_fail 3 $?
echo '[openci] step 4: Fetch pinned map provider dependencies'
IFS= read -r -d '' step <<'OPENCI_STEP_4' || true
export GOTOOLCHAIN='local'
cd '/work/mapd_repo'
go mod download
OPENCI_STEP_4
bash -e -c "$step" bash || openci_fail 4 $?
openci_load
echo '[openci] step 5: ./tools/op.sh setup'
IFS= read -r -d '' step <<'OPENCI_STEP_5' || true
./tools/op.sh setup
OPENCI_STEP_5
bash -e -c "$step" bash || openci_fail 5 $?
OPENCI_STEP_OUTCOME[5]=success
OPENCI_STEP_CONCLUSION[5]=success
openci_load
echo '[openci] step 6: Build openpilot'
IFS= read -r -d '' step <<'OPENCI_STEP_6' || true
scons
OPENCI_STEP_6
bash -e -c "$step" bash || openci_fail 6 $?
OPENCI_STEP_OUTCOME[6]=success
OPENCI_STEP_CONCLUSION[6]=success
openci_load
echo '[openci] step 7: Provide H.264 encoder for Android Auto integration tests'
IFS= read -r -d '' step <<'OPENCI_STEP_7' || true
uv pip install --python .venv/bin/python --only-binary av av==19.0.1
.venv/bin/python -c "import av; assert 'libx264' in av.codecs_available"

OPENCI_STEP_7
bash -e -c "$step" bash || openci_fail 7 $?
openci_load
echo '[openci] step 8: Provide pinned OpenCV DNN for vision contract tests'
IFS= read -r -d '' step <<'OPENCI_STEP_8' || true
uv pip install --python .venv/bin/python --no-deps --only-binary :all: opencv-python-headless==4.11.0.86
.venv/bin/python -c "import cv2; assert cv2.__version__ == '4.11.0'; assert callable(cv2.dnn.readNetFromONNX); assert callable(cv2.dnn.NMSBoxes)"

OPENCI_STEP_8
bash -e -c "$step" bash || openci_fail 8 $?
openci_load
echo '[openci] step 9: Run unit tests'
IFS= read -r -d '' step <<'OPENCI_STEP_9' || true
export RAYLIB_BACKEND='headless'
export STARPILOT_TEST_DIAGNOSTICS='ci-results/host-test-diagnostics/unittest'
tools/op.sh test --json-output unit-test-results.json
OPENCI_STEP_9
bash -e -c "$step" bash || openci_fail 9 $?
openci_load
echo '[openci] step 10: Test GM vehicle configurations and CAN behavior'
IFS= read -r -d '' step <<'OPENCI_STEP_10' || true
tools/op.sh test opendbc_repo/opendbc/car/gm/tests --json-output gm-test-results.json
OPENCI_STEP_10
bash -e -c "$step" bash || openci_fail 10 $?
openci_load
echo '[openci] step 11: Test shared GM discovery, routing, and manual overrides'
IFS= read -r -d '' step <<'OPENCI_STEP_11' || true
.venv/bin/python -m pytest -q --import-mode=importlib opendbc_repo/opendbc/car/gm/tests/test_shared_discovery.py opendbc_repo/opendbc/car/gm/tests/test_automatic_discovery.py opendbc_repo/opendbc/car/gm/tests/test_bolt_vin_discovery.py --junitxml=gm-discovery-results.xml
OPENCI_STEP_11
bash -e -c "$step" bash || openci_fail 11 $?
openci_load
echo '[openci] step 12: Test native independent-axis protocol'
IFS= read -r -d '' step <<'OPENCI_STEP_12' || true
openpilot/selfdrive/pandad/tests/test_panda_usb
openpilot/selfdrive/pandad/tests/test_pandad_canprotocol
openpilot/selfdrive/pandad/tests/test_aol_protocol
openpilot/selfdrive/pandad/tests/test_aol_wire
openpilot/selfdrive/pandad/tests/test_panda_faults
openpilot/selfdrive/pandad/tests/test_producer_timing
openpilot/selfdrive/pandad/tests/test_producer_sink

OPENCI_STEP_12
bash -e -c "$step" bash || openci_fail 12 $?
openci_load
echo '[openci] step 13: Test map provider to host messaging'
IFS= read -r -d '' step <<'OPENCI_STEP_13' || true
export GOTOOLCHAIN='local'
export STARPILOT_SHADOW_IPC_REQUIRED='1'
export STARPILOT_SHADOW_EXEC_REQUIRED='1'
export STARPILOT_PYTHON='/work/.venv/bin/python'
cd '/work/mapd_repo'
go test -mod=readonly -race -run '^Test(MsgqNativeLayout|Shadow(GoPythonIPC|ExecutableHostGpsIPC))$' -count=1 -v
OPENCI_STEP_13
bash -e -c "$step" bash || openci_fail 13 $?
openci_load
echo '[openci] step 14: Save complete unit test results - skipped: condition depends on something the runner cannot know'
echo '[openci] all steps finished'
