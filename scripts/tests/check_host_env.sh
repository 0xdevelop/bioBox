#!/bin/bash
# Fixture checks for scripts/check_host_env.sh: detect-only vs missing
# items, official instruction text, no invented uv apt package.
# Isolated with bwrap so the real host NVIDIA stack cannot satisfy checks.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROOT}"
SRC="${ROOT}/scripts/check_host_env.sh"
[[ -f "${SRC}" ]] || { echo "missing ${SRC}" >&2; exit 1; }
bash -n "${SRC}"
command -v bwrap >/dev/null 2>&1 || { echo "bwrap is required for this fixture" >&2; exit 1; }

out="$(mktemp -d /tmp/check_host_env.XXXXXX)"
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
if [[ -f /etc/os-release ]]; then
  cp /etc/os-release "${out}/etc/os-release"
fi
cat > "${out}/bin/uv" <<'UVSTUB'
#!/bin/bash
if [[ "${1:-}" == "--version" ]]; then echo "uv 0.0.0-fixture"; exit 0; fi
if [[ "${1:-}" == "python" && "${2:-}" == "find" && "${3:-}" == "3.14" ]]; then
  echo "${UV_PYTHON_INSTALL_DIR:-/tmp}/python-3.14"
  exit 0
fi
exit 0
UVSTUB
cat > "${out}/bin/nvidia-smi" <<'SMISTUB'
#!/bin/bash
[[ "${1:-}" == "-L" ]] && echo "GPU 0: NVIDIA Testdevice (UUID: GPU-fixture)"
exit 0
SMISTUB
cat > "${out}/cuda/bin/nvcc" <<'NVCCSTUB'
#!/bin/bash
echo "Cuda compilation tools, release 13.0, V13.0.0"
exit 0
NVCCSTUB
chmod a+x "${out}/bin/uv" "${out}/bin/nvidia-smi" "${out}/cuda/bin/nvcc"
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

rc="$(run_check /usr/bin:/bin /tmp/out/cuda-missing "" "${out}/miss.log")"
[[ "${rc}" -ne 0 ]] || fail "missing deps should be non-zero: $(cat "${out}/miss.log")"
grep -q 'ubuntu-drivers' "${out}/miss.log" || fail "missing official ubuntu-drivers instruction: $(cat "${out}/miss.log")"
grep -q 'cuda-keyring_1.1-1_all.deb' "${out}/miss.log" || fail "missing official cuda-keyring instruction"
grep -q 'docs.nvidia.com/cuda/cuda-installation-guide-linux' "${out}/miss.log" || fail "missing official CUDA guide URL"
grep -q 'astral.sh/uv/install.sh' "${out}/miss.log" || fail "missing official uv installer"
if grep -Eqi 'apt install[[:space:]]+uv|apt-get install[[:space:]]+uv' "${out}/miss.log"; then
  fail "must not invent an apt package for uv"
fi
arch="$(uname -m)"
case "${arch}" in
  x86_64|amd64)
    grep -q 'product_arch=linux_amd64' "${out}/miss.log" || fail "expected linux_amd64"
    grep -q '/x86_64/cuda-keyring' "${out}/miss.log" || fail "linux_amd64 must use x86_64 CUDA repo"
    ;;
  aarch64|arm64)
    grep -q 'product_arch=linux_arm64' "${out}/miss.log" || fail "expected linux_arm64"
    grep -q '/sbsa/cuda-keyring' "${out}/miss.log" || fail "linux_arm64 must use sbsa CUDA repo"
    grep -q 'nvidia-driver-580-open' "${out}/miss.log" || fail "linux_arm64 must print official Spark/DGX 580-open instruction"
    if grep -q '/arm64/cuda-keyring' "${out}/miss.log"; then
      fail "linux_arm64 must not print ubuntu*/arm64 CUDA repo as the GB10/SBSA path"
    fi
    ;;
esac

echo "check_host_env fixture OK"
