#!/bin/bash

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT}"
SRC="${ROOT}/scripts/check_host_env.sh"
[[ -f "${SRC}" ]] || { echo "missing ${SRC}" >&2; exit 1; }
bash -n "${SRC}"
source "$SRC"
bb_host_load_versions
stale_python="${BB_HOST_PYTHON_PIN%.*}.$((${BB_HOST_PYTHON_PIN##*.} + 1))"
mkdir -p "$ROOT/tmp"
out="$(mktemp -d "$ROOT/tmp/check-host-env.XXXXXX")"
trap 'rm -rf "${out}"' EXIT

fail() { echo "check_host_env fixture FAILED: $*" >&2; exit 1; }

"${SRC}" --help | grep -q "check_host_env.sh" || fail "help missing usage"
set +e
"${SRC}" something-else >"${out}/unknown.log" 2>&1
rc=$?
set -e
[[ "${rc}" -eq 2 ]] || fail "unknown arg rc=${rc}"

mkdir -p "${out}/bin" "${out}/cuda/bin" "${out}/home" "${out}/empty" "${out}/etc"
printf 'root:x:0:0:root:/root:/bin/bash\nfixture:x:1000:1000:fixture:/tmp/out/home:/bin/bash\n' > "${out}/etc/passwd"
printf 'root:x:0:\nfixture:x:1000:\n' > "${out}/etc/group"
if [[ -f /etc/nsswitch.conf ]]; then
  cp /etc/nsswitch.conf "${out}/etc/nsswitch.conf"
else
  printf 'passwd: files\ngroup: files\n' > "${out}/etc/nsswitch.conf"
fi
printf 'ID=ubuntu\nVERSION_ID="24.04"\n' > "$out/etc/os-release"
printf '#!/bin/bash\nif [[ $1 == --version ]]; then echo "Python %s"; else echo %s; fi\n' \
  "$BB_HOST_PYTHON_PIN" "$BB_HOST_PYTHON_PIN" > "$out/bin/managed-python"
chmod +x "$out/bin/managed-python"
printf '#!/bin/bash\nuv_pin=%s\npython_pin=%s\n' "$BB_HOST_UV_PIN" "$BB_HOST_PYTHON_PIN" > "$out/bin/uv"
cat >> "$out/bin/uv" <<'UVSTUB'
if [[ $0 != */runtime/uv/* ]]; then
  touch "$HOME/uv-attempt"
  exit 92
fi
if [[ "${1:-}" == "--version" ]]; then echo "uv $uv_pin"; exit 0; fi
if [[ "$*" == "python install $python_pin --no-bin" ]]; then
  [[ ! -e "$HOME/python-failure" ]] || exit 88
  mkdir -p "$UV_PYTHON_INSTALL_DIR"
  cp "$HOME/../bin/managed-python" "$UV_PYTHON_INSTALL_DIR/python-managed"
  exit 0
fi
if [[ "${1:-}" == "python" && "${2:-}" == "find" && "${3:-}" == "$python_pin" ]]; then
  [[ "${UV_OFFLINE:-}" == 1 && "${UV_PYTHON_DOWNLOADS:-}" == never ]] || exit 1
  [[ "$*" == *--managed-python* && -z "$VIRTUAL_ENV" && -z "$UV_PYTHON" ]] || exit 1
  [[ "$UV_CACHE_DIR" == "${UV_PYTHON_INSTALL_DIR%/python}/cache" ]] || exit 1
  [[ ! -f "$HOME/no-python" ]] || exit 1
  if [[ -f "$HOME/outside" ]]; then echo /usr/bin/true; exit 0; fi
  [[ -x "$UV_PYTHON_INSTALL_DIR/python-managed" ]] || exit 1
  echo "${UV_PYTHON_INSTALL_DIR:-/tmp}/python-managed"
  exit 0
fi
if [[ "$1 $2" == 'venv --python' && "$3" == "$UV_PYTHON_INSTALL_DIR/python-managed" && $# == 4 ]]; then
  mkdir -p "$4/bin"
  python=$3
  if [[ -f "$HOME/foreign-venv" ]]; then python=/usr/bin/true; fi
  ln -s "$python" "$4/bin/python"
  exit 0
fi
# 到达首个依赖步骤即停止，不安装任何包。
if [[ "$1 $2 $3" == 'pip install --python' ]]; then
  [[ "$UV_LINK_MODE" == copy && -z "${UV_NO_CACHE:-}" && "$UV_CACHE_DIR" == "${4%/venv/bin/python}/runtime/uv/cache" ]] || exit 84
  [[ "$*" == *' --no-deps '* && "$*" == *' --only-binary :all: --require-hashes -r '* ]] || exit 81
  grep -q '^torch==.* --hash=sha256:' "${!#}" || exit 82
  echo "$0 $4"
  exit 83
fi
exit 93
UVSTUB
cat > "${out}/bin/nvidia-smi" <<'SMISTUB'
#!/bin/bash
[[ "${1:-}" == "-L" ]] || exit 2
case "${BB_TEST_SMI:-ok}" in
  ok) echo "GPU 0: NVIDIA Testdevice (UUID: GPU-fixture)" ;;
  empty) echo "No devices were found" ;;
  mismatch) echo "Failed to initialize NVML: Driver/library version mismatch (GPU-fixture)" >&2; exit 255 ;;
  *) echo "GPU 0: GPU-fixture private-prefix" >&2; exit "$BB_TEST_SMI" ;;
esac
SMISTUB
cat > "${out}/cuda/bin/nvcc" <<'NVCCSTUB'
#!/bin/bash
echo "Cuda compilation tools, release ${BB_TEST_CUDA:-13.0}, V13.0.0"
exit 0
NVCCSTUB
chmod a+x "${out}/bin/uv" "${out}/bin/nvidia-smi" "${out}/cuda/bin/nvcc"
# 本地验证兼容性和拒绝路径，全部输入来自夹具，不调用真实安装器。
mkdir -p "$out/portable"
ln -s "$(command -v sha256sum)" "$out/portable/sha256sum"
cat > "$out/portable/uname" <<'STUB'
#!/bin/bash
case "$1" in -s) echo Linux ;; -m) echo "${BB_TEST_MACHINE:-x86_64}" ;; -r) echo fixture-kernel ;; *) exit 1 ;; esac
STUB
cat > "$out/portable/modinfo" <<'STUB'
#!/bin/bash
[[ "$*" == "-k fixture-kernel nvidia" && -f "$HOME/module" ]]
STUB
cat > "$out/portable/curl" <<'STUB'
#!/bin/bash
touch "$HOME/network-attempt"
exit 91
STUB
chmod +x "$out/portable/"{uname,modinfo,curl}
bb_test_host_fixture() {
  env -i PATH="$out/portable:$out/bin:/usr/bin:/bin" HOME="$out/home" \
    HOST_ENV_PREFIX="$out/private-prefix" CUDA_HOME="$out/cuda" UV="$out/foreign/uv" \
    UV_LINK_MODE=hardlink UV_NO_CACHE=1 \
    UV_INSTALL_DIR="$out/foreign" UV_PYTHON_INSTALL_DIR="$out/foreign/python" UV_CACHE_DIR="$out/foreign/cache" \
    UV_BIN="$out/foreign/uv" BB_RUNTIME_PYTHON="$out/foreign/python" \
    BB_HOST_UV_PIN=latest BB_HOST_PYTHON_PIN=from-host \
    VIRTUAL_ENV="$out/foreign" UV_PYTHON="$out/foreign/python" \
    bash "$@"
}
mkdir "$out/standalone"
cp "$SRC" "$out/standalone/"
info="$out/standalone/BUILD_INFO.txt"
for invalid in missing duplicate floating expression; do
  case "$invalid" in
    missing) ;;
    duplicate) printf 'uv_version=%s\nuv_version=%s\npython_version=%s\n' "$BB_HOST_UV_PIN" "$BB_HOST_UV_PIN" "$BB_HOST_PYTHON_PIN" > "$info" ;;
    floating) printf 'uv_version=latest\npython_version=%s\n' "$BB_HOST_PYTHON_PIN" > "$info" ;;
    expression) printf 'uv_version=%s\npython_version=$(touch "$HOME/eval")\n' "$BB_HOST_UV_PIN" > "$info" ;;
  esac
  if bb_test_host_fixture "$out/standalone/check_host_env.sh" check > "$out/bad" 2>&1; then fail "accepted $invalid version metadata"; fi
  grep -q '版本记录' "$out/bad" || fail "missed $invalid version metadata"
  [[ ! -e "$out/home/eval" && ! -e "$out/private-prefix" ]] || fail 'executed metadata or modified prefix'
done
tools="$out/private-prefix/runtime/uv"
bb_test_host_fixture -c 'unset HOST_ENV_PREFIX; export BIOBOX_PREFIX="$HOME/old"; bash "$1" check' _ "$SRC" >"$out/system" 2>&1 ||
  fail 'host checks required shared tools'
if bb_test_host_fixture -c 'unset HOST_ENV_PREFIX; export BIOBOX_PREFIX="$HOME/old"; bash "$1" prepare' \
    _ "$ROOT/scripts/prepare_runtime_tools.sh" >"$out/unbound" 2>&1; then fail 'prepared tools without a release'; fi
[[ ! -e "$out/home/old" && ! -e "$out/home/network-attempt" ]] || fail 'prepared shared tools'
mkdir -p "$out/foreign" "$out/home/.local/bin"
cp "$out/bin/uv" "$out/foreign/uv"
cp "$out/bin/uv" "$out/home/.local/bin/uv"
if bb_test_host_fixture "$SRC" check >"$out/report" 2>&1; then fail 'external uv accepted'; fi
[[ ! -e "$out/home/uv-attempt" && ! -e "$out/private-prefix" ]] || fail 'external uv executed or prefix created'
mkdir -p "$tools/bin" "$tools/python"
cp "$out/bin/managed-python" "$tools/python/python-managed"
ln -s "$out/foreign/uv" "$tools/bin/uv"
if bb_test_host_fixture "$SRC" check >"$out/report" 2>&1; then fail 'foreign uv symlink'; fi
[[ ! -e "$out/home/uv-attempt" ]] || fail 'executed linked external uv'
rm "$tools/bin/uv"
cp "$out/bin/uv" "$tools/bin/uv"
touch "$out/home/outside"
if bb_test_host_fixture "$SRC" check >"$out/report" 2>&1; then fail 'external Python accepted'; fi
rm "$out/home/outside"
bb_test_host_fixture "$SRC" check >"$out/report" 2>&1 || fail 'portable check'
grep -q 'all required host checks passed' "$out/report" || fail 'missing summary'
if grep -Eq 'GPU-fixture|UUID|private-prefix|/bin/uv|/bin/nvcc|python-managed' "$out/report"; then
  fail 'host output includes private identifiers or paths'
fi
if bb_test_host_fixture "$SRC" install >"$out/obsolete" 2>&1; then
  fail 'check accepted install'
else
  [[ $? == 2 ]] || fail 'old install mode must return 2'
fi
touch "$out/home/no-python"
if bb_test_host_fixture "$SRC" check >"$out/python" 2>&1; then
  fail 'missing Python should fail the standalone check'
fi
grep -Fq "Python $BB_HOST_PYTHON_PIN unavailable" "$out/python" || fail 'missed missing Python'
grep -q '已找到 uv' "$out/python" || fail 'did not explain uv reuse'
grep -q '可继续运行安装脚本' "$out/python" || fail 'did not distinguish user tools from system requirements'
if grep -Eq 'docs.astral.sh|DGX Dashboard|ubuntu-drivers' "$out/python"; then
  fail 'missing Python should not suggest reinstalling uv or drivers'
fi

bb_test_host_failure() {
  local machine=$1 platform=$2 smi=$3 cuda=$4 expected=$5 rc=0
  bb_test_host_fixture -c '
    source "$1"
    export BB_TEST_MACHINE="$3" BB_TEST_SMI="$5" BB_TEST_CUDA="$6"
    map_product_arch
    bb_host_detect_system "$2"
    [[ "$BB_HOST_PLATFORM" == "$4" ]] || exit 90
    bb_host_check_system
  ' _ "$SRC" "$out" "$machine" "$platform" "$smi" "$cuda" >"$out/failure" 2>&1 || rc=$?
  [[ "$rc" == 1 ]] || fail "$machine $platform smi=$smi cuda=$cuda returned $rc"
  grep -Fq "$expected" "$out/failure" || fail "missing $expected in $platform guidance"
  if grep -Eq 'sudo |apt(-get)? install|ubuntu-drivers install|nvidia-driver-|cuda-keyring|cuda-toolkit-|GPU-fixture|private-prefix' "$out/failure"; then
    fail "$platform suggested installation or printed private data"
  fi
}

mkdir -p "$out/sys/class/dmi/id" "$out/proc/device-tree"
echo NVIDIA_DGX_Spark > "$out/sys/class/dmi/id/product_name"
touch "$out/etc/dgx-release"
bb_test_host_failure aarch64 dgx-spark 4 13.0 '当前用户无权访问'
if grep -Eq 'DGX Dashboard|ubuntu-drivers' "$out/failure"; then fail 'suggested an update for a permission issue'; fi
bb_test_host_failure aarch64 dgx-spark 9 13.0 'modinfo 未查到'
grep -q 'DGX Dashboard' "$out/failure" || fail 'missing Spark update guide'
if grep -Eq 'ubuntu-drivers|SBSA|CUDA_HOME|x86_64' "$out/failure"; then
  fail 'Spark driver failure included unrelated advice'
fi
touch "$out/home/module"
bb_test_host_failure aarch64 dgx-spark 9 12.0 '当前内核有 nvidia 模块'
[[ "$(grep -c 'DGX Dashboard' "$out/failure")" == 1 ]] || fail 'expected one Spark update guide'
grep -q 'CUDA_HOME' "$out/failure" || fail 'missing CUDA diagnostic'
if grep -Eq 'ubuntu-drivers|SBSA|x86_64' "$out/failure"; then fail 'mixed platform guidance'; fi
echo 'Generic ARM64' > "$out/sys/class/dmi/id/product_name"
printf 'NVIDIA DGX Spark\0' > "$out/proc/device-tree/model"
bb_test_host_failure arm64 dgx-spark ok 12.0 'DGX Dashboard'
printf 'Generic ARM64\0' > "$out/proc/device-tree/model"
bb_test_host_failure aarch64 dgx-os mismatch 13.0 'NVML 用户态库与已加载的驱动版本不一致'
if grep -Eq 'DGX Spark|ubuntu-drivers' "$out/failure"; then fail 'assumed Spark from DGX OS'; fi
mv "$out/etc/dgx-release" "$out/empty/"
bb_test_host_failure aarch64 ubuntu 12 12.0 '无法找到或加载 NVML'
grep -q 'SBSA' "$out/failure" || fail 'missing ARM64 CUDA guidance'
if grep -Eq 'DGX|x86_64' "$out/failure"; then fail 'assumed Spark or x86 on ARM64'; fi
bb_test_host_failure x86_64 ubuntu empty 12.0 '未列出 GPU'
grep -q 'ubuntu-drivers list' "$out/failure" || fail 'missing Ubuntu driver lookup'
grep -q 'x86_64' "$out/failure" || fail 'missing x86_64 CUDA guidance'
if grep -Eq 'DGX|SBSA' "$out/failure"; then fail 'ARM64 guidance on x86'; fi
bb_test_host_failure x86_64 ubuntu ok 12.0 'CUDA_HOME'
if grep -q 'ubuntu-drivers' "$out/failure"; then fail 'CUDA failure suggested driver change'; fi
mv "$out/etc/os-release" "$out/empty/"
bb_test_host_failure aarch64 linux 255 13.0 'nvidia-smi -L 返回 255'
grep -q 'docs.nvidia.com/datacenter' "$out/failure" || fail 'missing distribution-neutral driver guide'
if grep -Eq 'ubuntu-drivers|DGX' "$out/failure"; then fail 'invented Linux distribution'; fi
mv "$out/empty/os-release" "$out/etc/"

printf '#!/bin/bash\nexit 9\n' >"$out/portable/nvidia-smi"
chmod +x "$out/portable/nvidia-smi"
if bb_test_host_fixture "$SRC" check >"$out/both" 2>&1; then fail 'ignored driver and Python failures'; fi
grep -q '请先解决系统项' "$out/both" || fail 'missing system blocker'
if grep -q '可继续运行安装脚本' "$out/both"; then fail 'encouraged install with missing driver'; fi
mv "$out/home/no-python" "$out/empty/"
mv "$out/bin/uv" "$out/portable/original-uv"
printf '#!/bin/bash\ntouch "$HOME/uv-attempt"\nexit 1\n' >"$out/bin/uv"
chmod +x "$out/bin/uv"
# 缺系统条件时不可进入用户工具检查或安装。
if bb_test_host_fixture "$ROOT/scripts/prepare_runtime_tools.sh" prepare >"$out/blocked" 2>&1; then
  fail 'preparation ignored unavailable device'
fi
grep -q 'NVIDIA driver or device: unavailable' "$out/blocked" || fail 'missed driver failure'
[[ ! -e "$tools/cache" && ! -e "$out/home/network-attempt" && ! -e "$out/home/uv-attempt" ]] || fail 'unexpected setup side effect'
mv "$out/portable/original-uv" "$out/bin/uv"
mv "$out/portable/nvidia-smi" "$out/empty/"
bb_test_host_fixture "$SRC" check >"$out/restored" 2>&1 || fail 'fixture state leaked across host checks'
mv "$out/private-prefix" "$out/prefix"
# 安装器返回成功也必须复核实际版本，不继续用错误版本安装 Python。
printf '#!/bin/bash\necho "uv 0.0.0"\n' > "$out/bin/stale-uv"
chmod +x "$out/bin/stale-uv"
cat > "$out/portable/curl" <<'STUB'
#!/bin/bash
echo 'cp "$HOME/../bin/stale-uv" "$UV_UNMANAGED_INSTALL/uv"'
STUB
if bb_test_host_fixture "$ROOT/scripts/prepare_runtime_tools.sh" prepare > "$out/stale" 2>&1; then fail 'wrong uv accepted from installer'; fi
grep -Fq "未找到符合要求的本套 uv $BB_HOST_UV_PIN" "$out/stale" || fail 'missing version recheck'
cat > "$out/portable/curl" <<STUB
#!/bin/bash
[[ "\$*" == "-LsSf https://astral.sh/uv/$BB_HOST_UV_PIN/install.sh" ]] || exit 91
echo 'cp "\$HOME/../bin/uv" "\$UV_UNMANAGED_INSTALL/uv"'
STUB
# 先中断，再禁止重新获取 uv。同一个入口重试只补 Python。
touch "$out/home/python-failure"
if bb_test_host_fixture "$ROOT/scripts/prepare_runtime_tools.sh" prepare >"$out/failed" 2>&1; then fail 'ignored Python install error'; fi
grep -Fq "安装 Python $BB_HOST_PYTHON_PIN 失败" "$out/failed" || fail 'missing Python failure'
[[ -x "$tools/uv" && ! -e "$tools/python/python-managed" ]] || fail 'unexpected partial tools'
mv "$out/home/python-failure" "$out/empty/"
printf '#!/bin/bash\ntouch "$HOME/network-attempt"\nexit 91\n' > "$out/portable/curl"
bb_test_host_fixture "$ROOT/scripts/prepare_runtime_tools.sh" prepare >"$out/prepare" 2>&1 || fail 'local tool preparation failed'
[[ ! -e "$out/home/network-attempt" ]] || fail 'reinstalled matching uv'
[[ -x "$tools/uv" && -x "$tools/python/python-managed" && ! -e "$out/foreign/python" ]] || fail 'wrong installation root'
grep -Fxq "[host-env] 本套 uv $BB_HOST_UV_PIN 使用 $tools/uv" "$out/prepare" || fail 'missing uv identity'
grep -Fxq "[host-env] 本套 Python $BB_HOST_PYTHON_PIN 使用 $tools/python/python-managed" "$out/prepare" || fail 'missing Python identity'
bb_test_host_fixture "$SRC" check >"$out/after" 2>&1 || fail 'local uv not reused'
bb_test_host_fixture -c '
  source "$1"
  original=$PATH
  bb_runtime_prepare_tools "$HOST_ENV_PREFIX"
  [[ "$PATH" == "$original" ]] || exit 40
  if ( UV_BIN=/usr/bin/true ) || ( BB_RUNTIME_PYTHON=/usr/bin/true ); then exit 41; fi
' _ "$ROOT/scripts/prepare_runtime_tools.sh" > "$out/readonly" 2>&1 || fail 'tool selection not locked or PATH changed'

bb_test_suite_tools() (
  local suite=$1 pkg="$out/package-$1" prefix="$out/private-prefix/runtime/$1"
  local release="$prefix/releases/fixture" upper
  local tools="$release/runtime/uv"
  upper="$(echo "$suite" | tr 'a-z' 'A-Z')"
  mkdir -p "$tools/python"
  cp "$out/bin/uv" "$tools/uv"
  cp "$out/bin/managed-python" "$tools/python/python-managed"
  local script="$pkg/scripts/prepare_runtime_$suite.sh" conf="$prefix/conf/$suite.env"
  mkdir -p "$pkg/scripts" "$pkg/src/$suite" "$pkg/deps" "$pkg/conf" "$prefix/conf" "$prefix/bin"
  cp "$ROOT/scripts/"{check_host_env,prepare_runtime_tools,runtime_env}.sh "$pkg/scripts/"
  cp "$ROOT/bb_build/gen_runtime_versions.env" "$pkg/BUILD_INFO.txt"
  cp "$ROOT/scripts/suites/$suite/prepare_runtime_$suite.sh" "$script"
  cp "$ROOT/bb_suites/$suite/$suite.env" "$pkg/conf/"
  touch "$pkg/src/$suite/setup.py"
  local lock="$pkg/deps/$suite.txt" digest
  cp "$ROOT/bb_suites/$suite/locks/linux_amd64.txt" "$lock"
  sed -n 's/^# src_sha=//p' "$lock" > "$pkg/src/SRC_SHA"
  digest=$(sha256sum < "$lock")
  printf 'dependency_lock_sha256=%s\n' "${digest%% *}" >> "$pkg/BUILD_INFO.txt"
  local preflight='APP="$2" PKG="$3"; source "$1"; bb_runtime_check_host'
  if bb_test_host_fixture -c "$preflight" _ "$ROOT/scripts/install_common.sh" "$suite" "$pkg" >"$pkg/preflight" 2>&1; then
    fail "$suite accepted a new package without a tool scope"
  fi
  grep -q '工具归属' "$pkg/preflight" || fail "$suite missed invalid tool scope"
  echo 'uv_scope=release' >> "$pkg/BUILD_INFO.txt"
  bb_test_host_fixture -c "$preflight" _ "$ROOT/scripts/install_common.sh" "$suite" "$pkg" >"$pkg/preflight" 2>&1 ||
    { cat "$pkg/preflight" >&2; fail "$suite release preflight"; }
  sed "s|@PREFIX@|$prefix|g" "$pkg/conf/$suite.env" > "$conf"
  cat >> "$conf" <<CONF
UV_BIN=$out/foreign/uv
BB_RUNTIME_PYTHON=/usr/bin/true
VENV=$out/foreign
PREFIX=$out/foreign
PATH=/nonexistent
export CUDA_VISIBLE_DEVICES='7'
RUNTIME_CACHE_DIR="custom cache"
CONF
  cp "$conf" "$pkg/original"
  local prepare="export ${upper}_PREFIX=\"\$2\" ${upper}_ENV_FILE=\"\$3\" BIOBOX_PREFIX=\"\$HOST_ENV_PREFIX\" SKIP_WEIGHTS=1; exec bash \"\$1\""
  if bb_test_host_fixture -c "export BB_TEST_MACHINE=aarch64; $prepare" _ "$script" "$release" "$conf" > "$pkg/rejected" 2>&1; then fail "$suite accepted wrong architecture"; fi
  grep -q '依赖清单与平台' "$pkg/rejected" || { cat "$pkg/rejected" >&2; fail "$suite lock architecture"; }
  echo 'extra==1' >> "$lock"
  if bb_test_host_fixture -c "$prepare" _ "$script" "$release" "$conf" > "$pkg/rejected" 2>&1; then fail "$suite accepted modified lock"; fi
  grep -q '依赖清单缺失或摘要不符' "$pkg/rejected" || fail "$suite missed lock digest"
  cp "$ROOT/bb_suites/$suite/locks/linux_amd64.txt" "$lock"
  touch "$out/home/foreign-venv"
  if bb_test_host_fixture -c "$prepare" _ "$script" "$release" "$conf" > "$pkg/rejected" 2>&1; then fail "$suite accepted external Python"; fi
  grep -q '未绑定本套托管的 Python' "$pkg/rejected" || fail "$suite missed external Python after venv creation"
  rm "$out/home/foreign-venv"
  printf '#!/bin/bash\necho "Python %s"\n' "$stale_python" > "$tools/python/old"
  chmod +x "$tools/python/old"
  ln -sfn "$tools/python/old" "$release/venv/bin/python"
  bb_host_check_venv "$release" "$release/venv" || fail "$suite rollback refused old local interpreter"
  if bb_test_host_fixture -c "$prepare" _ "$script" "$release" "$conf" > "$pkg/stale" 2>&1; then fail "$suite reused old Python"; fi
  grep -Fq '未使用本次选定的 Python' "$pkg/stale" || fail "$suite missed interpreter mismatch"
  mv "$release/venv" "$pkg/old-venv"
  if bb_test_host_fixture -c "$prepare" _ "$script" "$release" "$conf" > "$pkg/log" 2>&1; then fail "$suite ignored dependency failure"; fi
  grep -Fq '命令 rc=83' "$pkg/log" || { cat "$pkg/log" >&2; fail "$suite did not reach local uv"; }
  grep -Fxq "$tools/uv $release/venv/bin/python" "$release/logs/install_torch.log" || fail "$suite tool paths"
  cp "$ROOT/bb_suites/$suite/$suite-run" "$ROOT/scripts/runtime_env.sh" "$prefix/bin/"
  ln -s releases/fixture "$prefix/current"
  cat > "$prefix/current/venv/bin/$suite" <<'CLI'
#!/bin/bash
prefix="$HOST_ENV_PREFIX/runtime/${0##*/}"
[[ "$1" == --help && "$VIRTUAL_ENV" == "$prefix/current/venv" && "$CUDA_VISIBLE_DEVICES" == 7 &&
   "$XDG_CACHE_HOME" == "$prefix/custom cache/xdg" ]]
CLI
  chmod +x "$prefix/current/venv/bin/$suite"
  bb_test_host_fixture "$prefix/bin/$suite-run" --help || fail "$suite launcher"
  cmp -s "$conf" "$pkg/original" || fail "$suite config changed"
  echo 'UV_BIN=$(touch "$HOME/uv-attempt")' >> "$conf"
  if bb_test_host_fixture "$prefix/bin/$suite-run" --help > "$pkg/invalid" 2>&1; then fail "$suite accepted shell expression"; fi
  grep -q '字面量' "$pkg/invalid" || fail "$suite configuration error missing"
  echo 'RUNTIME_CACHE_DIR=`pwd`' > "$conf"
  if bb_test_host_fixture "$prefix/bin/$suite-run" --help > "$pkg/invalid" 2>&1; then fail "$suite accepted backticks"; fi
  grep -q '第 1 行' "$pkg/invalid" || fail "$suite missed backtick expression"
  [[ ! -e "$out/home/uv-attempt" ]] || fail "$suite executed external uv or shell expression"
)
for suite in protenix pxdesign; do bb_test_suite_tools "$suite"; done

# 损坏的本套工具不能由 PATH 中的同名程序顶替。
printf '#!/bin/bash\necho "uv 0.0.0"\n' > "$tools/uv"
if bb_test_host_fixture "$SRC" check >"$out/version" 2>&1; then fail 'accepted stale uv'; fi
grep -Fq "本包要求 $BB_HOST_UV_PIN" "$out/version" || fail 'missing uv version mismatch'
cp "$out/bin/uv" "$tools/uv"
printf '#!/bin/bash\necho "Python %s"\n' "$stale_python" > "$tools/python/python-managed"
if bb_test_host_fixture "$SRC" check >"$out/version" 2>&1; then fail 'accepted wrong Python version'; fi
printf '#!/bin/bash\necho unknown\n' > "$tools/uv"
printf '#!/bin/bash\nexit 91\n' > "$out/portable/curl"
if bb_test_host_fixture "$ROOT/scripts/prepare_runtime_tools.sh" prepare >"$out/repair" 2>&1; then fail 'accepted broken uv'; fi
grep -Fq '安装本套目录内的 uv' "$out/repair" || fail 'no local repair attempt'
[[ ! -e "$out/home/uv-attempt" ]] || fail 'external uv fallback'
cp "$out/bin/uv" "$tools/uv"
cp "$out/bin/managed-python" "$tools/python/python-managed"
mv "$tools/cache" "$out/empty/cache"
ln -s "$out/foreign" "$tools/cache"
if bb_test_host_fixture "$ROOT/scripts/prepare_runtime_tools.sh" prepare >"$out/redirect" 2>&1; then fail 'foreign cache symlink'; fi
echo 'portable host tests PASS (fixtures only)'
[[ "${1:-}" == --portable ]] && exit 0
command -v bwrap >/dev/null 2>&1 || { echo 'bwrap is required for the Linux isolation tests' >&2; exit 1; }

# hide real nvidia-smi if we bind /usr
cat > "${out}/hidden" <<'HID'
#!/bin/bash
exit 127
HID
chmod a+x "${out}/hidden"

common_binds=(
  --unshare-user --unshare-net --tmpfs /
  --dev /dev --tmpfs /tmp --tmpfs /proc
  --ro-bind /usr /usr --ro-bind /bin /bin --ro-bind /lib /lib
  --bind "${out}/etc" /etc
  --bind "${out}" /tmp/out
  --ro-bind "${SRC}" /opt/check_host_env.sh
  --ro-bind "$ROOT/bb_build/gen_runtime_versions.env" /opt/BUILD_INFO.txt
  --bind "${out}/hidden" /usr/bin/nvidia-smi
  --uid 1000 --gid 1000
  --setenv HOME /tmp/out/home
  --setenv USER fixture
  --setenv TMPDIR /tmp
)
if [[ -d /lib64 ]]; then common_binds+=(--ro-bind /lib64 /lib64); fi

run_check() {
  local path=$1 cuda=$2 uv=$3 logfile=$4
  set +e
  bwrap "${common_binds[@]}" \
    --setenv PATH "${path}" \
    --setenv CUDA_HOME "${cuda}" \
    --setenv HOST_ENV_PREFIX /tmp/out/prefix \
    ${uv:+--setenv UV "${uv}"} \
    bash /opt/check_host_env.sh check \
    >"${logfile}" 2>&1
  echo $?
  set -e
}

rc="$(run_check /tmp/out/bin:/usr/bin:/bin /tmp/out/cuda /tmp/out/bin/uv "${out}/ok.log")"
[[ "${rc}" -eq 0 ]] || fail "check with stubs failed rc=${rc}: $(cat "${out}/ok.log")"
grep -q '\[host-env\]' "${out}/ok.log" || fail "missing [host-env] prefix"
grep -q 'product_arch=linux_' "${out}/ok.log" || fail "missing product_arch"
if grep -q 'sudo apt install' "${out}/ok.log"; then
  fail "ok check should not print apt install"
fi

mv "$out/prefix" "$out/empty/prefix"
rc="$(run_check /usr/bin:/bin /tmp/out/cuda-missing "" "${out}/miss.log")"
[[ "${rc}" -ne 0 ]] || fail "missing deps should be non-zero: $(cat "${out}/miss.log")"
grep -q 'ubuntu-drivers' "${out}/miss.log" || fail "missing official ubuntu-drivers instruction: $(cat "${out}/miss.log")"
if grep -Eq 'DGX|sudo |cuda-keyring|nvidia-driver-|ubuntu-drivers install' "$out/miss.log"; then
  fail "generic Ubuntu must not assume Spark or prescribe package installation"
fi
grep -q 'docs.nvidia.com/cuda/cuda-installation-guide-linux' "${out}/miss.log" || fail "missing official CUDA guide URL"
grep -q 'docs.astral.sh/uv/getting-started/installation/' "${out}/miss.log" || fail "missing uv documentation"
if grep -Eqi 'apt install[[:space:]]+uv|apt-get install[[:space:]]+uv' "${out}/miss.log"; then
  fail "must not invent an apt package for uv"
fi
arch="$(uname -m)"
case "${arch}" in
  x86_64|amd64)
    grep -q 'product_arch=linux_amd64' "${out}/miss.log" || fail "expected linux_amd64"
    grep -q 'x86_64' "${out}/miss.log" || fail "missing x86_64 CUDA guidance"
    ;;
  aarch64|arm64)
    grep -q 'product_arch=linux_arm64' "${out}/miss.log" || fail "expected linux_arm64"
    grep -q 'SBSA' "${out}/miss.log" || fail "missing ARM64 CUDA guidance"
    ;;
esac

echo "check_host_env fixture OK"
