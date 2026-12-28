#!/bin/bash

set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"

# 只读核对整合安装的当前版本。不启动服务，不执行安装目录中的程序。
bb_test_installed_isolation() (
  local APP release tools
  [[ $(uname -s) == Linux && $1 == /* && -d "$1" ]] || { echo '请在 Linux 上指定安装目录的绝对路径。' >&2; exit 1; }
  source "$repo/example_files/install_bioBox.sh"
  source "$repo/scripts/check_host_env.sh"
  APP_DIR=$(realpath -e -- "$1") || exit 1
  RUNTIME_DIR="$APP_DIR/runtime"
  [[ -f "$APP_DIR/BUILD_INFO.txt" ]] || { echo '缺少整合安装清单。' >&2; exit 1; }
  bb_install_lock || exit 1
  bb_install_load_runtimes installed || exit 1
  [[ ${#RUNTIME_APPS[@]} -ge 2 ]] || { echo '跨套件验收至少需要两个套件。' >&2; exit 1; }
  bb_install_runtime_dirs_ok "${RUNTIME_APPS[@]}" || exit 1
  for APP in "${RUNTIME_APPS[@]}"; do
    printf -v "${APP^^}_PREFIX" %s "$RUNTIME_DIR/$APP" || exit 1
    source "$repo/scripts/install_common.sh"
    bb_runtime_verify_current || exit 1
    release=$(realpath -e -- "$PREFIX/current") || exit 1
    tools="$release/runtime/uv"
    [[ -f "$release/BUILD_INFO.txt" && ! -L "$release/BUILD_INFO.txt" &&
       $(sed -n '/^uv_scope=/p' "$release/BUILD_INFO.txt") == uv_scope=release &&
       -d "$tools/cache" && -O "$tools/cache" && -w "$tools/cache" &&
       ( -f "$tools/uv" && -x "$tools/uv" || -f "$tools/bin/uv" && -x "$tools/bin/uv" ) ]] ||
      { echo "$APP 缺少版本私有工具或缓存。" >&2; exit 1; }
    bb_host_check_venv "$release" "$release/venv" || exit 1
    # 按完整路径检查符号链接，硬链接按设备号和 inode 判定，允许 uv 缓存内部复用。
    find "$release/venv" "$tools" -type l -print0 | xargs -0 -r realpath -ez -- |
      LC_ALL=C awk -v RS='\0' -v root="$release/" 'index($0, root) != 1 {bad=1} END {exit bad}' ||
      { echo "$APP 存在损坏或越出本版本的链接。" >&2; exit 1; }
    find "$release/venv" -type f -writable -printf "$APP venv %D:%i %n\n" || exit 1
    find "$tools" -type f -writable -printf "$APP tools %D:%i %n\n" || exit 1
    [[ "$PREFIX/current" -ef "$release" ]] || { echo "$APP 检查期间版本已切换。" >&2; exit 1; }
  done | LC_ALL=C awk -v expected="${#RUNTIME_APPS[@]}" '
    { files[$1]++; areas[$1,$2]++ }
    $4 > 1 {
      if ($3 in suite) {
        if (suite[$3] != $1) shared[$3] = 1
        if (area[$3] != $2) linked[$3] = 1
      } else { suite[$3] = $1; area[$3] = $2 }
    }
    END {
      if (length(areas) != 2 * expected) { print "套件可写文件检查不完整。" > "/dev/stderr"; exit 1 }
      for (app in files) print app, "writable_files=" files[app]
      print "shared_between_suites=" length(shared), "linked_venv_tools=" length(linked)
      if (length(shared) || length(linked)) exit 1
    }' || exit 1
  echo "PASS installed runtime isolation"
)

if [[ ${1:-} == --installed-prefix ]]; then
  [[ $# == 2 ]] || { echo "usage: $0 --installed-prefix /path/to/installation" >&2; exit 2; }
  bb_test_installed_isolation "$2"
  exit 0
fi

mkdir -p "$repo/tmp"
out="${TEST_OUT:-$(mktemp -d "$repo/tmp/install-update-restore.XXXXXX")}"
mkdir -p "$out"
out=$(cd "$out" && pwd)

write_runtime_stub() {
  local dest=$1
  cat > "$dest" <<'STUB'
#!/bin/bash
set -euo pipefail
me=$(basename "$0")
app=${me#install_}
app=${app%.sh}
prefix_var=$(echo "$app" | tr 'a-z' 'A-Z')_PREFIX
prefix=${!prefix_var}
cmd=${1:-}
current_of() { if [[ -L "$prefix/current" ]]; then basename "$(readlink "$prefix/current")"; fi; }
if [[ "$cmd" == --prepare ]]; then
  [[ ! -e "$prefix/fail-prepare" ]] || exit 42
  [[ ! -e "$prefix/not-ready" ]] || exit 10
  if [[ "$2" == update ]]; then target=new; else target=v1; fi
  mkdir -p "$prefix/releases/$target"
  printf '%s\n' "$target"
  exit 0
elif [[ "$cmd" == --activate ]]; then
  [[ "$(current_of)" == "$3" && -d "$prefix/releases/$2" ]] || exit 43
  if [[ -n "$3" ]]; then cmd=update; else cmd=install; fi
elif [[ "$cmd" == --prune ]]; then
  [[ "$(current_of)" == "$2" && "$(readlink "$prefix/previous")" == "releases/$3" ]]
  exit
fi
case "$cmd" in
  install)
    if [[ -f "$prefix/not-ready" ]]; then exit 10; fi
    mkdir -p "$prefix/releases/v1" "$prefix/conf" "$prefix/bin"
    echo "$app" > "$prefix/.installed_by"
    ln -sfn releases/v1 "$prefix/current"
    if [[ -n "${APP_DIR:-}" ]]; then
      echo "fixture $app installed" >> "$APP_DIR/events.log"
    fi
    ;;
  update)
    if [[ -f "$prefix/fail-update" ]]; then
      echo "fixture $app update fail" >&2
      exit 42
    fi
    cur=$(current_of)
    mkdir -p "$prefix/releases/new"
    if [[ -n "$cur" && "$cur" != "new" ]]; then
      ln -sfn "releases/${cur}" "$prefix/previous"
    fi
    ln -sfn releases/new "$prefix/current"
    if [[ -n "${APP_DIR:-}" ]]; then
      echo "fixture $app updated" >> "$APP_DIR/events.log"
    fi
    ;;
  rollback)
    if [[ -f "$prefix/fail-rollback" ]]; then
      echo "fixture $app rollback fail" >&2
      exit 1
    fi
    [[ -L "$prefix/previous" ]] || exit 1
    prev=$(basename "$(readlink "$prefix/previous")")
    ln -sfn "releases/${prev}" "$prefix/current"
    rm "$prefix/previous"
    if [[ -n "${APP_DIR:-}" ]]; then
      echo "fixture $app rolled back" >> "$APP_DIR/events.log"
    fi
    ;;
  uninstall)
    rm -f "$prefix/current" "$prefix/previous"
    rm -rf "$prefix/releases" "$prefix/bin"
    if [[ -n "${APP_DIR:-}" ]]; then
      echo "fixture $app uninstalled" >> "$APP_DIR/events.log"
    fi
    ;;
  status)
    echo "$app current=$(current_of)"
    ;;
  *)
    echo "unsupported $cmd" >&2
    exit 2
    ;;
esac
if [[ "$cmd" == install || "$cmd" == update ]]; then
  mkdir -p "$prefix/current/venv/bin" "$prefix/bin" "$prefix/current/runtime/uv/python"
  echo uv_scope=release > "$prefix/current/BUILD_INFO.txt"
  cp /usr/bin/true "$prefix/current/runtime/uv/python/managed"
  ln -sfn ../../runtime/uv/python/managed "$prefix/current/venv/bin/python"
  for entry in "$prefix/current/venv/bin/$app" "$prefix/bin/$app-run"; do
    printf '#!/bin/bash\nexit 99\n' > "$entry"
    chmod +x "$entry"
  done
fi
STUB
  chmod a+x "$dest"
}

write_systemctl_stub() {
  local dest=$1
  cat > "$dest" <<'CTL'
#!/bin/bash
set -euo pipefail
cd "${BB_TEST_STATE_DIR:-/fixture-state}"
printf '%s\n' "$*" >> systemctl.log
if [[ "${1:-}" == "--user" ]]; then
  shift
fi
if [[ "${1:-}" == "show" ]]; then
  unit="${@: -1}"
  if [[ "$unit" == "bb_service.service" ]]; then
    if [[ -f bb_service.show.rc ]]; then
      rc=$(cat bb_service.show.rc)
      if [[ -f bb_service.show.out ]]; then
        cat bb_service.show.out
      fi
      exit "$rc"
    fi
    if [[ -f bb_service.show.out ]]; then
      cat bb_service.show.out
      exit 0
    fi
    printf 'LoadState=not-found\nActiveState=inactive\nUnitFileState=\n'
    exit 0
  fi
  file="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/$unit"
  if [[ ! -f "$file" ]]; then
    printf 'LoadState=not-found\nActiveState=inactive\n'
    exit 0
  fi
  printf 'LoadState=loaded\nNeedDaemonReload=no\nFragmentPath=%s\n' "$file"
  if [[ -e activating ]]; then echo ActiveState=activating
  elif [[ -f "${unit%.service}.active" ]]; then echo ActiveState=active
  else echo ActiveState=inactive; fi
  if [[ -e override ]]; then echo 'ExecStart={ path=/foreign/bioBox ; }'; else sed -n 's/^ExecStart=\(.*\)$/ExecStart={ path=\1 ; }/p' "$file"; fi
  if [[ -e foreign ]]; then echo WorkingDirectory=/foreign; else grep '^WorkingDirectory=' "$file"; fi
  exit 0
fi
[[ ! -f "fail-${1:-}" ]] || exit 1
unit="${@: -1}"
if [[ "$1" == start && -f fail-start-once ]]; then
  rm fail-start-once
  exit 1
fi
if [[ ( "$1" == start || "$1" == restart ) && -f inactive-once ]]; then
  rm inactive-once
  exit 0
fi
case "$1" in
  start|restart) touch "${unit%.service}.active" ;;
  stop|disable) rm -f "${unit%.service}.active" ;;
esac
if [[ "${1:-}" == "daemon-reload" && -f fail-reload-once ]]; then
  rm fail-reload-once
  exit 1
fi
if [[ "${1:-}" == "is-active" ]]; then
  unit="${@: -1}"
  if [[ "$unit" == bioBox*.service && -f "${unit%.service}.active" ]]; then
    exit 0
  fi
  if [[ "$unit" == "bb_service.service" ]]; then
    if [[ -f bb_service.active ]]; then
      exit 0
    fi
    exit 4
  fi
  exit 3
fi
if [[ "${1:-}" == "is-enabled" ]]; then
  exit 1
fi
exit 0
CTL
  chmod a+x "$dest"
}

write_loginctl_stub() {
  local dest=$1
  cat > "$dest" <<'CTL'
#!/bin/bash
set -euo pipefail
cd "${BB_TEST_STATE_DIR:-/fixture-state}"
printf '%s\n' "$*" >> loginctl.log
if [[ "${1:-}" == "show-user" ]]; then
  if [[ -f linger ]]; then
    echo "yes"
  else
    echo "no"
  fi
  exit 0
fi
if [[ "${1:-}" == "enable-linger" ]]; then
  echo "${2:-}" > linger
  exit 0
fi
if [[ "${1:-}" == "disable-linger" ]]; then
  rm -f linger
  exit 0
fi
exit 0
CTL
  chmod a+x "$dest"
}

write_runuser_stub() {
  local dest=$1
  cat > "$dest" <<'CTL'
#!/bin/bash
set -euo pipefail
log="${BB_TEST_STATE_DIR:-/fixture-state}/runuser.log"
printf '%s\n' "$*" >> "$log"
# runuser -u user -- cmd...
if [[ "${1:-}" == "-u" ]]; then
  shift
  user=$1
  shift
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  echo "as_user=$user" >> "$log"
  exec "$@"
fi
exec "$@"
CTL
  chmod a+x "$dest"
}

setup_world() {
  local world=$1 app
  local mode=${2:-existing} # existing | empty
  local root="$out/$world"
  rm -rf "$root"
  local home="$root/home"
  local app_root="$home/.bioBox"
  local systemd_user="$home/.config/systemd/user"
  local sys_systemd="$root/root/etc/systemd/system"
  local pkg="$root/pkg/bioBox"
  local bindir="$root/bin"
  local statedir="$root/state"
  local fake_etc="$root/etc"
  mkdir -p "$systemd_user" "$sys_systemd" "$pkg/runtime/protenix" "$pkg/runtime/pxdesign" "$bindir" "$statedir" "$home" "$fake_etc/systemd/system" "$root/root/tmp"
  printf 'root:x:0:0:root:/root:/bin/bash\nfixture:x:1000:1000:fixture:/home/fixture:/bin/bash\n' > "$fake_etc/passwd"
  printf 'root:x:0:\nfixture:x:1000:\n' > "$fake_etc/group"
  if [[ -f /etc/nsswitch.conf ]]; then
    cp /etc/nsswitch.conf "$fake_etc/nsswitch.conf"
  else
    printf 'passwd: files\ngroup: files\n' > "$fake_etc/nsswitch.conf"
  fi
  if [[ -f /etc/os-release ]]; then
    cp /etc/os-release "$fake_etc/os-release"
  fi
  if [[ "$mode" == "existing" ]]; then
    mkdir -p "$app_root/conf" "$app_root/data" "$app_root/runtime/protenix/conf" "$app_root/runtime/pxdesign/conf"
    printf '#!/bin/bash\n[[ "$1" == version ]] || exit 1\necho "旧版 v0.0.13"\n' > "$app_root/bioBox"
    chmod a+x "$app_root/bioBox"
    cp "$app_root/bioBox" "$statedir/old-binary"
    printf 'version=v0.0.13\n' > "$app_root/BUILD_INFO.txt"
    printf '# old-unit\nExecStart=/home/fixture/.bioBox/bioBox\nWorkingDirectory=/home/fixture/.bioBox\n' > "$systemd_user/bioBox.service"
    cp "$systemd_user/bioBox.service" "$statedir/old-unit"
    printf 'keep-config-sentinel\n' > "$app_root/conf/config.yaml"
    printf 'keep-protenix-env\n' > "$app_root/runtime/protenix/conf/protenix.env"
    printf 'keep-pxdesign-env\n' > "$app_root/runtime/pxdesign/conf/pxdesign.env"
    printf 'sqlite-biobox-sentinel\n' > "$app_root/data/bioBox.db"
    for app in protenix pxdesign; do
      mkdir -p "$app_root/runtime/$app/releases/old"
      echo "$app" > "$app_root/runtime/$app/.installed_by"
      ln -sfn releases/old "$app_root/runtime/$app/current"
    done
  fi
  cat > "$pkg/bioBox" <<'BINARY'
#!/bin/bash
if [[ "$1" == resource ]]; then
  [[ "$4" == status && "$6" == --summary ]] || exit 1
  [[ -n "$5" ]] || exit 2
  [[ "$5" != protenix.* || -z "${PROTENIX_ENV_FILE:-}" ]] || exit 2
  if [[ -f "$3/$5.check-error" ]]; then
    echo "$5  暂不可用，资源配置不可用"
    exit 1
  fi
  if [[ -f "$3/$5.missing" ]]; then
    echo "$5  暂不可用，缺少资源"
    exit 3
  fi
  echo "$5  资源校验通过"
  exit 0
fi
cat <<'VERSION'
new-binary
VERSION
BINARY
  printf 'keep\n' > "$root/pkg/bioBox_other.zip"
  mkdir -p "$root/pkg/other/.bioBox"
  printf 'keep\n' > "$root/pkg/other/.bioBox/bioBox"
  chmod a+x "$pkg/bioBox"
  cp -f example_files/bioBox.service "$pkg/bioBox.service"
  mkdir -p "$pkg/example_datas"
  printf 'example-asset\n' > "$pkg/example_datas/README.md"
  printf 'example-index\n' > "$pkg/example_datas/INDEX.md"
  printf 'example-call\n' > "$pkg/example_datas/bbcall.sh"
  chmod a+x "$pkg/example_datas/bbcall.sh"
  printf '%s\n' version=fixture commit=testdummy00 'runtimes=protenix pxdesign' \
    check_set.protenix=protenix.v1 check_set.pxdesign=pxdesign.preview > "$pkg/BUILD_INFO.txt"
  cat "$repo/bb_build/gen_runtime_versions.env" >> "$pkg/BUILD_INFO.txt"
  cp -f example_files/install_bioBox.sh "$pkg/install_bioBox.sh"
  cp -f scripts/check_host_env.sh "$pkg/"
  chmod a+x "$pkg/install_bioBox.sh" "$pkg/check_host_env.sh"
  bash "$repo/scripts/write_update_materials.sh" "$pkg"
  write_runtime_stub "$pkg/runtime/protenix/install_protenix.sh"
  write_runtime_stub "$pkg/runtime/pxdesign/install_pxdesign.sh"
  write_systemctl_stub "$bindir/systemctl"
  write_loginctl_stub "$bindir/loginctl"
  write_runuser_stub "$bindir/runuser"
  mkdir -p "$app_root/runtime/uv/python"
  source "$pkg/check_host_env.sh"
  bb_host_load_versions
  printf '#!/bin/bash\necho "Python %s"\n' "$BB_HOST_PYTHON_PIN" > "$app_root/runtime/uv/python/python-managed"
  chmod +x "$app_root/runtime/uv/python/python-managed"
  cat > "$app_root/runtime/uv/uv" <<UVSTUB
#!/bin/bash
if [[ "\${1:-}" == "--version" ]]; then echo "uv $BB_HOST_UV_PIN"; exit 0; fi
if [[ "\$*" == "python find $BB_HOST_PYTHON_PIN "* ]]; then
  echo "\$UV_PYTHON_INSTALL_DIR/python-managed"
  exit 0
fi
exit 93
UVSTUB
  chmod a+x "$app_root/runtime/uv/uv"
  printf '#!/bin/bash\nexit 91\n' > "$bindir/curl"
  chmod a+x "$bindir/curl"
  cat > "$bindir/nvidia-smi" <<'SMISTUB'
#!/bin/bash
if [[ "${1:-}" == "-L" ]]; then
  echo "GPU 0: NVIDIA Testdevice (UUID: GPU-fixture)"
fi
exit 0
SMISTUB
  chmod a+x "$bindir/nvidia-smi"
  mkdir -p "$root/cuda/bin"
  cat > "$root/cuda/bin/nvcc" <<'NVCCSTUB'
#!/bin/bash
echo "Cuda compilation tools, release 13.0, V13.0.0"
exit 0
NVCCSTUB
  chmod a+x "$root/cuda/bin/nvcc"
  mkdir -p "$root/binds"
  echo "$root/cuda" > "$root/binds/cuda_home"
  echo "$home" > "$root/binds/home"
  echo "$app_root" > "$root/binds/app_root"
  echo "$systemd_user" > "$root/binds/systemd_dir"
  echo "$sys_systemd" > "$root/binds/sys_systemd"
  echo "$pkg" > "$root/binds/pkg"
  echo "$bindir" > "$root/binds/bindir"
  echo "$statedir" > "$root/binds/statedir"
  echo "$fake_etc" > "$root/binds/fake_etc"
}

run_installer() {
  local world=$1
  local input_seq=$2
  local extra_setup=${3:-}
  local role=${4:-user}
  local home app_root systemd_dir sys_systemd pkg bindir statedir fake_etc
  home=$(cat "$out/$world/binds/home")
  app_root=$(cat "$out/$world/binds/app_root")
  systemd_dir=$(cat "$out/$world/binds/systemd_dir")
  sys_systemd=$(cat "$out/$world/binds/sys_systemd")
  pkg=$(cat "$out/$world/binds/pkg")
  bindir=$(cat "$out/$world/binds/bindir")
  statedir=$(cat "$out/$world/binds/statedir")
  fake_etc=$(cat "$out/$world/binds/fake_etc")
  local binds=(
    --unshare-user --unshare-net --tmpfs /
    --dev /dev --proc /proc
    --tmpfs /tmp
    --ro-bind /usr /usr
    --ro-bind /bin /bin
    --ro-bind /lib /lib
    --bind "$fake_etc" /etc
    --bind "$sys_systemd" /etc/systemd/system
    --bind "$(dirname "$pkg")" /opt/pkg
    --bind "$bindir" /fixture-bin
    --bind "$statedir" /fixture-state
    --bind "$home" /home/fixture
    --chdir /opt/pkg/bioBox
    --setenv PATH /fixture-bin:/usr/bin:/bin
    --setenv HOME /home/fixture
    --setenv USER fixture
    --setenv LOGNAME fixture
    --unsetenv BIOBOX_PREFIX
    --unsetenv BB_TEST_STATE_DIR
    --unsetenv XDG_CONFIG_HOME
    --setenv CUDA_HOME /opt/cuda-13.0
    --setenv TMPDIR /tmp
    --unsetenv TEMP
    --unsetenv TMP
    --ro-bind "$(cat "$out/$world/binds/cuda_home")" /opt/cuda-13.0
  )
  if [[ -d /lib64 ]]; then binds+=(--ro-bind /lib64 /lib64); fi
  if [[ -d /sbin ]]; then binds+=(--ro-bind /sbin /sbin); fi
  if [[ "$role" == "root" ]]; then
    binds+=(--uid 0 --gid 0 --unsetenv SUDO_USER)
  else
    binds+=(--uid 1000 --gid 1000)
    if [[ "$role" == "sudo" ]]; then
      # bwrap 只映射一个属主。让真实 install -o/-g 在 fixture 身份下写文件，仅模拟调用者的 id -u。
      binds+=(--setenv SUDO_USER fixture)
      cat > "$bindir/id" <<'ID'
#!/bin/bash
if [[ $# == 1 && $1 == -u ]]; then echo 0; exit 0; fi
exec /usr/bin/id "$@"
ID
      chmod +x "$bindir/id"
    fi
  fi
  if [[ -n "$extra_setup" ]]; then
    # shellcheck disable=SC2206
    binds+=($extra_setup)
  fi
  set +e
  printf '%b' "$input_seq" | bwrap "${binds[@]}" bash -c "${extra_cmd_prefix:-} bash ./install_bioBox.sh" \
    >"$out/$world/installer.log" 2>&1
  local rc=$?
  set -e
  echo "$rc" > "$out/$world/installer.rc"
}

run_update() {
  local world=$1
  extra_cmd_prefix=""
  run_installer "$world" '2\nyes\n' "${2:-}" "${3:-user}"
}

run_install() {
  local world=$1
  extra_cmd_prefix=""
  run_installer "$world" '1\n' "${2:-}" "${3:-user}"
}

run_uninstall() {
  local world=$1
  extra_cmd_prefix=""
  run_installer "$world" '3\nyes\n' "${2:-}" "${3:-user}"
}

current_of() { basename "$(readlink "$1")"; }

fail() { echo "instance update restore fixture FAILED: $*" >&2; exit 1; }

assert_no_side_effects() {
  local world=$1
  local statedir="$out/$world/state"
  if [[ -f "$statedir/systemctl.log" ]] && grep -Eq '^(--user )?(stop|start|enable|disable|restart|daemon-reload)([[:space:]]|$)' "$statedir/systemctl.log"; then
    fail "$world unexpectedly mutated systemd: $(cat "$statedir/systemctl.log")"
  fi
  local app
  app=$(cat "$out/$world/binds/app_root")
  if [[ -f "$app/events.log" ]]; then
    fail "$world unexpectedly touched runtimes: $(cat "$app/events.log")"
  fi
  if [[ -f "$statedir/loginctl.log" ]] && grep -Eq 'enable-linger|disable-linger' "$statedir/loginctl.log"; then
    fail "$world unexpectedly changed linger: $(cat "$statedir/loginctl.log")"
  fi
}

bb_test_install_cleanup() {
  local world=$1 result=$2 root="$out/$1/pkg"
  grep -qx keep "$root/bioBox_other.zip" || fail "$world removed adjacent archive"
  grep -qx keep "$root/other/.bioBox/bioBox" || fail "$world removed unrelated installation"
  grep -qx new-binary "$root/bioBox/bioBox" || fail "$world removed unpacked program"
  if [[ $result == success ]]; then
    [[ ! -e "$root/bioBox/install_bioBox.sh" ]] || fail "$world kept completed installer"
  else
    cmp "$repo/example_files/install_bioBox.sh" "$root/bioBox/install_bioBox.sh" || fail "$world lost installer"
  fi
}

assert_user_unit() {
  local unit=$1
  local prefix=$2
  [[ -f "$unit" ]] || fail "missing user unit $unit"
  grep -q "ExecStart=${prefix}/bioBox" "$unit" || fail "unit ExecStart does not follow prefix: $(cat "$unit")"
  grep -q "WorkingDirectory=${prefix}" "$unit" || fail "unit WorkingDirectory does not follow prefix"
  if grep -E '^[[:space:]]*User=' "$unit"; then
    fail "user unit must not set User= (got $(grep -E '^[[:space:]]*User=' "$unit"))"
  fi
  grep -q 'WantedBy=default.target' "$unit" || fail "user unit should WantedBy=default.target"
}

bb_test_runtime_mv() {
  if [[ "$OSTYPE" == darwin* ]]; then
    # BSD mv -h 和 GNU mv -T 均替换链接本身。
    mkdir -p "$1"
    printf '%s\n' '#!/bin/bash' '[[ $1 == -T ]] || exec /bin/mv "$@"' 'exec /bin/mv -h "$2" "$3"' > "$1/mv"
    chmod +x "$1/mv"
  fi
}

# 独立包和菜单更新共用同一份模拟依赖，不执行下载或 GPU 命令。
bb_test_runtime_package() {
  local PKG=$1 suite=$2 digest
  mkdir -p "$PKG/scripts" "$PKG/deps"
  cp "$repo/scripts/check_host_env.sh" "$repo/scripts/runtime_env.sh" "$repo/scripts/prepare_runtime_tools.sh" "$PKG/scripts/"
  echo "version=fixture" > "$PKG/BUILD_INFO.txt"
  cat "$repo/bb_build/gen_runtime_versions.env" >> "$PKG/BUILD_INFO.txt"
  echo "uv_scope=release" >> "$PKG/BUILD_INFO.txt"
  echo 'fixture==1 --hash=sha256:example' > "$PKG/deps/$suite.txt"
  digest=$(sha256sum < "$PKG/deps/$suite.txt")
  echo "dependency_lock_sha256=${digest%% *}" >> "$PKG/BUILD_INFO.txt"
  cat > "$PKG/scripts/prepare_runtime_$suite.sh" <<'ENVSTUB'
#!/bin/bash
[[ "${SKIP_WEIGHTS:-}" == 1 ]] || exit 10
suite=$(basename "$0" .sh)
suite=${suite#prepare_runtime_}
var="$(echo "$suite" | tr 'a-z' 'A-Z')_PREFIX"
env_file="${var%_PREFIX}_ENV_FILE"
src="${var%_PREFIX}_SRC"
mode="${src}_MODE"
repo_src="REPO_$src"
[[ -z "${SRC_SHA:-}${SRC_SHA_FILE:-}${!src}${!mode}${!repo_src}" ]] || exit 43
[[ "${!env_file}" == "${!var%/releases/*}/conf/$suite.env" ]] || exit 41
if [[ "$suite" == pxdesign ]]; then
  [[ "$PXDESIGN_DATA" == "${!var%/releases/*}/data" ]] || exit 42
fi
if [[ -n "${FIXTURE_FAIL_PREPARE:-}" ]]; then
  mkdir -p "${!var}/logs"
  echo 'failure details' > "${!var}/logs/install_deps.log"
  exit 42
fi
if [[ -n "${BB_TEST_STATE_DIR:-}" && -f "$BB_TEST_STATE_DIR/test-downloads" ]]; then
  cache="${!var}/runtime/uv/cache"
  [[ ! -e "${!var}/venv" ]] || exit 55
  mkdir -p "$cache" "${!var}/logs" "${!var}/venv"
  if [[ ! -f "$cache/package" ]]; then
    echo "$suite" >> "$BB_TEST_STATE_DIR/downloads"
    echo "$suite" > "$cache/package"
  fi
  [[ "$(<"$cache/package")" == "$suite" ]] || exit 56
  if [[ -f "$BB_TEST_STATE_DIR/partial" ]]; then
    mkdir -p "$cache/items" "$cache/links"
    [[ ! -L "$cache/links/common" || -e "$cache/links/common" ]] || exit 58
    for package in common "extra-$(cat "$BB_TEST_STATE_DIR/partial")"; do
      if [[ ! -f "$cache/items/$package" ]]; then
        echo "$package" >> "$BB_TEST_STATE_DIR/requests"
        echo "$package" > "$cache/items/$package"
      fi
      [[ "$(<"$cache/items/$package")" == "$package" ]] || exit 57
    done
    ln -sfn ../items/common "$cache/links/common"
  fi
  if [[ "$suite" == pxdesign && -e "$BB_TEST_STATE_DIR/disconnect" ]]; then
    source "$(dirname "$0")/prepare_runtime_tools.sh"
    bb_test_transfer() {
      echo 'cause: Git operation failed'
      echo 'private-token (exit status: 128)'
      echo 'error: RPC 失败。curl 92 HTTP/2 stream 5 was not closed cleanly: CANCEL (err 8)'
      return 1
    }
    bb_runtime_run_step '[fixture]' "${!var}/logs" git bb_test_transfer || exit 1
  fi
fi
mkdir -p "${!var}/venv/bin" "${!var}/runtime/uv/python"
info="$(dirname "$0")/../BUILD_INFO.txt"
printf '#!/bin/bash\necho "Python %s"\n' "$(sed -n 's/^python_version=//p' "$info")" > "${!var}/runtime/uv/python/python"
chmod +x "${!var}/runtime/uv/python/python"
tool="${!var}/runtime/uv/uv"
echo 1 > "${!var}/venv/fixture-version"
printf '%s\n' '#!/bin/bash' "pin=$(sed -n 's/^uv_version=//p' "$info")" \
  'if [[ "$*" == --version ]]; then echo "uv $pin"; exit; fi' \
  'if [[ "$*" == "python find "* ]]; then echo "$UV_PYTHON_INSTALL_DIR/python"; exit; fi' \
  '[[ -z "${UV_CONFIG_FILE:-}" && "$*" == "--no-config --offline --no-cache pip freeze --python "* ]] || exit 50' \
  'echo "fixture==$(<"${7%/bin/python}/fixture-version")"' > "$tool"
chmod +x "$tool"
ln -s "${!var}/runtime/uv/python/python" "${!var}/venv/bin/python"
printf '#!/bin/bash\nexit %s\n' "${FIXTURE_VERIFY_RC:-0}" > "${!var}/venv/bin/$suite"
chmod +x "${!var}/venv/bin/$suite"
ENVSTUB
}

bb_test_runtime_environment() (
  local suite=$1 prefix_var
  unset BIOBOX_PREFIX
  APP=$suite CLI=$suite PKG="$out/environment-$suite/pkg"
  export HOME="$out/environment-$suite/home"
  prefix_var="$(echo "$suite" | tr 'a-z' 'A-Z')_PREFIX"
  export "$prefix_var=$out/environment-$suite/user/runtime/$suite"
  source "$repo/scripts/install_common.sh"
  [[ "$PREFIX" == "$out/environment-$suite/user/runtime/$suite" ]] || fail "$suite escaped the test prefix"
  bb_test_runtime_package "$PKG" "$suite"
  mkdir -p "$PREFIX/releases/old"
  ln -s releases/old "$PREFIX/current"
  mkdir -p "$PKG/foreign/uv/cache"
  echo untouched > "$PKG/foreign/uv/cache/other"
  echo damaged > "$PKG/foreign/biobox.sha256"
  ln -s "$PKG/foreign" "$PREFIX/releases/.uv-retry"
  export SRC_SHA=foreign SRC_SHA_FILE=foreign UV_CONFIG_FILE=foreign
  export "${APP_UPPER}_SRC=foreign" "${APP_UPPER}_SRC_MODE=git" "REPO_${APP_UPPER}_SRC=foreign"
  bb_prepare_runtime_release new
  grep -qx untouched "$PKG/foreign/uv/cache/other" || fail "$suite used a foreign retry directory"
  unlink "$PREFIX/releases/.uv-retry"
  [[ -f "$PREFIX/releases/new/BUILD_INFO.txt" ]] || fail "$suite lost the environment"
  if ( export FIXTURE_VERIFY_RC=1; bb_prepare_runtime_release broken ); then
    fail "$suite ignored a real environment error"
  fi
  [[ ! -d "$PREFIX/releases/broken" && "$(current_of "$PREFIX/current")" == old ]] || fail "$suite changed current on failure"
  printf '%s\n' "$suite" > "$MARKER"
  ln -s releases/new "$PREFIX/previous"
  bb_test_runtime_mv "$PKG/test-bin"
  PATH="$PKG/test-bin:$PATH"
  ln -sfn /usr/bin/true "$PREFIX/previous/venv/bin/python"
  if ( cmd_rollback ); then fail "$suite standalone rollback accepted foreign Python"; fi
  [[ "$(current_of "$PREFIX/current")" == old ]] || fail "$suite switched after failed ownership check"
  ln -sfn "$PREFIX/releases/new/runtime/uv/python/python" "$PREFIX/previous/venv/bin/python"
  echo 2 > "$PREFIX/previous/venv/fixture-version"
  if ( cmd_rollback ); then fail "$suite accepted dependency drift"; fi
  echo 1 > "$PREFIX/previous/venv/fixture-version"
  echo 'extra==1' >> "$PREFIX/previous/dependency.lock"
  if ( cmd_rollback ); then fail "$suite accepted damaged dependency lock"; fi
  [[ "$(current_of "$PREFIX/current")" == old ]] || fail "$suite switched on lock failure"
  cp "$PKG/deps/$suite.txt" "$PREFIX/previous/dependency.lock"
  cmd_rollback
  [[ "$(current_of "$PREFIX/current")" == new && ! -L "$PREFIX/previous" && -d "$PREFIX/releases/old" ]] || fail "$suite did not consume the target"
  cmd_rollback
  [[ "$(current_of "$PREFIX/current")" == new ]] || fail "$suite flipped on repeated rollback"
  bb_runtime_check_host() { :; }
  mkdir -p "$PKG/bin" "$PREFIX/conf"
  touch "$PREFIX/conf/$suite.env"
  echo 'commit=upgrade' >> "$PKG/BUILD_INFO.txt"
  touch "$PKG/bin/$suite-run"
  main update > "$PKG/update.log"
  grep -q '不复用旧版本的缓存' "$PKG/update.log" || fail "$suite omitted fresh dependency reason"
  cmp -s "$repo/scripts/runtime_env.sh" "$PREFIX/bin/runtime_env.sh" || fail "$suite missing runtime config reader"
  [[ "$(current_of "$PREFIX/current")" == fixture-upgrade && "$(current_of "$PREFIX/previous")" == new ]] || fail "$suite wrong target after next upgrade"
  # 同一包且自检正常时不应再进入准备步骤，哪怕该步骤一执行就会失败。
  FIXTURE_FAIL_PREPARE=1 main update > "$PKG/reuse.log"
  grep -q '跳过依赖下载和构建' "$PKG/reuse.log" || fail "$suite did not skip dependency preparation"
  [[ "$(current_of "$PREFIX/current")" == fixture-upgrade ]] || fail "$suite refused verified environment"
  echo 2 > "$PREFIX/current/venv/fixture-version"
  if ( export FIXTURE_FAIL_PREPARE=1; main update ); then fail "$suite reused altered environment"; fi
  echo 1 > "$PREFIX/current/venv/fixture-version"
  [[ "$(current_of "$PREFIX/current")" == fixture-upgrade ]] || fail "$suite switched on dependency failure"
  # 回退到没有锁定清单的历史版本时，仍然执行解释器和入口校验。
  echo 'version=legacy' > "$PREFIX/previous/BUILD_INFO.txt"
  rm "$PREFIX/previous/dependency.lock"
  cmd_rollback
  [[ "$(current_of "$PREFIX/current")" == new && ! -L "$PREFIX/previous" ]] || fail "$suite failed rollback after upgrade"

  # 整合包将同一对准备和启用函数拆开调用，在旧版仍运行时保护两个链接及命令入口。
  local target
  export BIOBOX_PREFIX="$out/environment-$suite/user"
  mkdir -p "$BIOBOX_PREFIX/runtime/uv/python"
  cp /usr/bin/true "$BIOBOX_PREFIX/runtime/uv/python/python"
  # 存量整合版本的解释器属于旧共享工具。仅状态检查与回退可用，不能复用为新版。
  mv "$PREFIX/current/runtime" "$PKG/standalone-tools"
  ln -sfn "$BIOBOX_PREFIX/runtime/uv/python/python" "$PREFIX/current/venv/bin/python"
  cp "$PKG/standalone-tools/uv/uv" "$BIOBOX_PREFIX/runtime/uv/uv"
  cp "$PKG/deps/$suite.txt" "$PREFIX/current/dependency.lock"
  grep -v '^uv_scope=' "$PKG/BUILD_INFO.txt" > "$PREFIX/current/BUILD_INFO.txt"
  main status || fail "$suite legacy status"
  if verify_release "$PREFIX/current"; then fail "$suite reused shared Python"; fi
  ln -s releases/fixture-upgrade "$PREFIX/previous"
  echo old > "$PREFIX/bin/$suite-run"
  if ( export FIXTURE_FAIL_PREPARE=1; main --prepare update ); then fail 'preparation failure lost'; fi
  grep -Fq 'failure details' "$PREFIX/logs/install_deps.log" || fail 'failed step log removed with release'
  target="$(main --prepare update)"
  [[ "$target" == fixture-upgrade-* && -f "$PREFIX/releases/$target/BUILD_INFO.txt" ]] || fail 'bad target'
  [[ $(current_of "$PREFIX/current") == new && $(current_of "$PREFIX/previous") == fixture-upgrade &&
     -e "$PREFIX/previous/venv/bin/$suite" && "$(<"$PREFIX/bin/$suite-run")" == old ]] || fail 'early switch'
  if ( main --activate "$target" changed ); then fail 'old version changed during preparation'; fi
  echo 'extra==1' >> "$PREFIX/releases/$target/dependency.lock"
  if ( main --activate "$target" new ); then fail "$suite accepted lock changed after preparation"; fi
  cp "$PKG/deps/$suite.txt" "$PREFIX/releases/$target/dependency.lock"
  ln -sfn "$BIOBOX_PREFIX/runtime/uv/python/python" "$PREFIX/releases/$target/venv/bin/python"
  if ( main --activate "$target" new ); then fail "$suite accepted redirected candidate"; fi
  ln -sfn "$PREFIX/releases/$target/runtime/uv/python/python" "$PREFIX/releases/$target/venv/bin/python"
  main --activate "$target" new
  [[ $(current_of "$PREFIX/current") == "$target" && $(current_of "$PREFIX/previous") == new ]] || fail 'switch failed'
  if ( main --prune "$target" changed ); then fail "$suite cleaned a changed history"; fi
  [[ -d "$PREFIX/releases/fixture-upgrade" ]] || fail "$suite pruned before update confirmation"
  [[ "$(main --prepare update)" == "$target" ]] || fail "$suite rebuilt the verified suffixed release"
  main status --previous || fail "$suite lost shared rollback tools"
  ln -s "$BIOBOX_PREFIX/runtime/uv" "$PREFIX/current/runtime/uv/cache"
  if main status; then fail "$suite accepted a cache redirected to shared tools"; fi
  rm "$PREFIX/current/runtime/uv/cache"
  mv "$PREFIX/current/runtime" "$PKG/hidden-tools"
  ln -sfn "$BIOBOX_PREFIX/runtime/uv/python/python" "$PREFIX/current/venv/bin/python"
  if main status; then fail "$suite missing new tools fell back to legacy"; fi
  mv "$PKG/hidden-tools" "$PREFIX/current/runtime"
  ln -sfn "$PREFIX/releases/$target/runtime/uv/python/python" "$PREFIX/current/venv/bin/python"
  main rollback
  main rollback
  [[ "$(current_of "$PREFIX/current")" == new && ! -L "$PREFIX/previous" ]] || fail "$suite legacy rollback flipped"
  main rollback --restore "$target" new
  [[ "$(current_of "$PREFIX/current")" == "$target" ]] || fail "$suite could not restore private version"
  if [[ "$suite" == reader ]]; then
    (
      source "$repo/example_files/install_bioBox.sh"
      SCRIPT_DIR="$PKG/scripts" RUNTIME_DIR="$BIOBOX_PREFIX/runtime"
      bb_install_prune_legacy_uv
      [[ -x "$PREFIX/previous/venv/bin/python" ]] || fail 'pruned active rollback tools'
      mv "$PREFIX/previous" "$PKG/saved-link"
      mv "$PREFIX/releases/new" "$PKG/saved-old"
      mkdir "$RUNTIME_DIR/unlisted"
      bb_install_prune_legacy_uv
      [[ -d "$RUNTIME_DIR/uv" ]] || fail 'unrecognized suite lost tools'
      rmdir "$RUNTIME_DIR/unlisted"
      touch "$RUNTIME_DIR/uv/.keep"
      bb_install_prune_legacy_uv
      [[ -f "$RUNTIME_DIR/uv/.keep" ]] || fail 'pruned unrecognized files'
      rm "$RUNTIME_DIR/uv/.keep"
      bb_install_prune_legacy_uv
      [[ ! -e "$RUNTIME_DIR/uv" && -x "$PREFIX/current/venv/bin/python" ]] || fail 'unused shared tools not reclaimed'
    )
  fi

  # 旧版仅写过配置和标记，没有 current 的实例需要在更新时首次安装套件。
  PREFIX="$out/environment-legacy/runtime/$suite"
  MARKER="$PREFIX/.installed_by"
  export BIOBOX_PREFIX="${PREFIX%/runtime/*}"
  mkdir -p "$PREFIX/conf"
  echo "$suite" > "$MARKER"
  echo keep > "$PREFIX/conf/$suite.env"
  target="$(main --prepare install)"
  [[ "$target" == fixture-upgrade && ! -L "$PREFIX/current" && ! -e "$PREFIX/bin/$suite-run" ]] || fail 'early first install'
  main --activate "$target" ""
  [[ $(current_of "$PREFIX/current") == "$target" && "$(<"$PREFIX/conf/$suite.env")" == keep ]] || fail 'lost legacy configuration'
  [[ "$(main --prepare update)" == "$target" ]] || fail 'did not reuse healthy version'
  [[ ! -e "$BIOBOX_PREFIX/runtime/uv" ]] || fail "$suite created shared tools"
  mkdir -p "$PREFIX/current/runtime/uv/cache"
)
for suite in protenix pxdesign reader; do bb_test_runtime_environment "$suite"; done

# 只变化主程序、套件源码或单项依赖，均走正式套件的准备和启用入口。
bb_test_runtime_upgrade() (
  local suite=$1 root="$out/upgrade-$1" target old digest
  local APP=$suite CLI=$suite PKG="$root/pkg"
  local BIOBOX_PREFIX="$root/instance"
  export BB_TEST_STATE_DIR="$root/state"
  export "$(echo "$suite" | tr 'a-z' 'A-Z')_PREFIX=$BIOBOX_PREFIX/runtime/$suite"
  source "$repo/scripts/install_common.sh"
  bb_test_runtime_package "$PKG" "$suite"
  bb_test_runtime_mv "$root/bin"
  PATH="$root/bin:$PATH"
  mkdir -p "$PKG/bin" "$PKG/conf" "$BB_TEST_STATE_DIR"
  touch "$PKG/bin/$suite-run" "$PKG/conf/$suite.env" "$BB_TEST_STATE_DIR/test-downloads"
  echo 1 > "$BB_TEST_STATE_DIR/partial"
  printf '%s\n' "product=$suite" goos=linux goarch=arm64 dirty=0 commit=a commit_head=a build_time=1 \
    "src_sha=$(printf '%040d' 1)" >> "$PKG/BUILD_INFO.txt"
  bb_runtime_check_host() { :; }
  main install
  old="$PREFIX/releases/fixture-a"
  sed 's/^version=.*/version=new/;s/^commit=.*/commit=b/;s/^commit_head=.*/commit_head=b/;s/^build_time=.*/build_time=2/' \
    "$old/BUILD_INFO.txt" > "$PKG/BUILD_INFO.txt"
  # 已发布的独立环境没有成功安装时的缓存快照，也可以整套沿用。
  mv "$old/runtime/uv.sha256" "$root/saved-index"
  target="$(FIXTURE_FAIL_PREPARE=1 main --prepare update)"
  [[ "$target" == fixture-a ]] || fail "$suite rebuilt on main-only change"
  main --activate "$target" fixture-a
  [[ ! -L "$PREFIX/previous" && $(info_get "$old/BUILD_INFO.txt" commit) == a ]] || fail "$suite relabelled current"
  if bb_runtime_seed_downloads "$root/no-index"; then fail "$suite accepted an unrecorded cache"; fi
  mv "$root/saved-index" "$old/runtime/uv.sha256"
  cp -a "$PREFIX" "$root/moved"
  if ( PREFIX="$root/moved"; bb_runtime_seed_downloads "$PREFIX/releases/other" ); then fail "$suite accepted a moved cache"; fi
  cp "$PKG/BUILD_INFO.txt" "$root/prepared"
  echo 'env_policy=modified' >> "$PKG/BUILD_INFO.txt"
  if ( main --activate "$target" fixture-a ); then fail "$suite accepted changed policy"; fi
  sed 's/^src_sha=.*/src_sha=2222222222222222222222222222222222222222/' "$root/prepared" > "$PKG/BUILD_INFO.txt"
  main update
  [[ $(current_of "$PREFIX/current") == new-b && $(current_of "$PREFIX/previous") == fixture-a &&
     ! "$PREFIX/current/venv" -ef "$old/venv" && ! "$PREFIX/current/runtime/uv/cache/package" -ef "$old/runtime/uv/cache/package" &&
     $(wc -l < "$BB_TEST_STATE_DIR/downloads") -eq 1 ]] || fail "$suite failed private cache copy"
  echo bad > "$PREFIX/current/runtime/uv/cache/items/common"
  grep -qx common "$old/runtime/uv/cache/items/common" || fail "$suite shared writable cache"
  # 旧锁变化后不能复用整个 venv，未损坏的缓存仍应保留。
  echo '# changed input' >> "$PKG/deps/$suite.txt"
  digest=$(sha256sum < "$PKG/deps/$suite.txt")
  sed "s/^commit=.*/commit=c/;s/^dependency_lock_sha256=.*/dependency_lock_sha256=${digest%% *}/" \
    "$PREFIX/current/BUILD_INFO.txt" > "$PKG/BUILD_INFO.txt"
  main update
  [[ $(current_of "$PREFIX/current") == new-c && $(grep -cx common "$BB_TEST_STATE_DIR/requests") == 2 &&
     $(grep -cx extra-1 "$BB_TEST_STATE_DIR/requests") == 1 ]] || fail "$suite did not isolate damaged cache entry"
  echo 2 > "$BB_TEST_STATE_DIR/partial"
  echo '# next input' >> "$PKG/deps/$suite.txt"
  digest=$(sha256sum < "$PKG/deps/$suite.txt")
  sed "s/^commit=.*/commit=d/;s/^dependency_lock_sha256=.*/dependency_lock_sha256=${digest%% *}/" \
    "$PREFIX/current/BUILD_INFO.txt" > "$PKG/BUILD_INFO.txt"
  main update
  [[ $(current_of "$PREFIX/current") == new-d && $(wc -l < "$BB_TEST_STATE_DIR/requests") -eq 4 &&
     $(grep -cx extra-2 "$BB_TEST_STATE_DIR/requests") == 1 ]] || fail "$suite downloaded unchanged dependencies"
  sed 's/^python_version=.*/python_version=3.0.0/' "$PREFIX/current/BUILD_INFO.txt" > "$PKG/BUILD_INFO.txt"
  bb_runtime_seed_downloads "$root/tool-change"
  [[ ! -e "$root/tool-change/runtime/uv/python" && -f "$root/tool-change/runtime/uv/cache/package" &&
     -x "$root/tool-change/runtime/uv/uv" ]] || fail "$suite reused the wrong Python or discarded the matching tools"
  cp "$PREFIX/current/BUILD_INFO.txt" "$PKG/BUILD_INFO.txt"
  echo 'echo "Python 3.0.0"' >> "$PREFIX/current/runtime/uv/python/python"
  if ( export FIXTURE_FAIL_PREPARE=1; main update ); then fail "$suite reused a changed interpreter"; fi
  [[ $(current_of "$PREFIX/current") == new-d && $(current_of "$PREFIX/previous") == new-c ]] ||
    fail "$suite lost history on failed repair"
)
for suite in protenix pxdesign reader; do bb_test_runtime_upgrade "$suite"; done

# 复用上面三个已升级的夹具，验证跨套件和同套件缓存的两种串用。
bb_test_isolation_fixture() (
  local root="$out/environment-legacy" first last log="$out/isolation.log"
  first="$root/runtime/protenix/current"
  last="$root/runtime/reader/current"
  printf '%s\n' 'runtimes=protenix pxdesign reader' check_set.protenix= check_set.pxdesign= check_set.reader= > "$root/BUILD_INFO.txt"
  bb_test_installed_isolation "$root"
  if ( flock -n 8 && bb_test_installed_isolation "$root" ) 8< "$root" >"$log" 2>&1; then fail 'checked during update'; fi
  grep -q '无法锁定安装目录' "$log" || fail 'missed concurrent update'
  ln "$first/venv/fixture-version" "$last/venv/other name"
  if bb_test_installed_isolation "$root" >"$log" 2>&1; then fail 'shared writable file accepted'; fi
  grep -q '^shared_between_suites=1 ' "$log" || fail 'shared inode not reported'
  rm "$last/venv/other name"
  ln "$first/venv/fixture-version" "$first/runtime/uv/cache/file"
  if bb_test_installed_isolation "$root" >"$log" 2>&1; then fail 'writable dependency linked to cache'; fi
  grep -q 'linked_venv_tools=1$' "$log" || fail 'cache hard link not reported'
  rm "$first/runtime/uv/cache/file"
  ln -s "$first/runtime/uv/cache" "$last/venv/foreign"
  if bb_test_installed_isolation "$root" >"$log" 2>&1; then fail 'foreign symlink accepted'; fi
  grep -q '越出本版本' "$log" || fail 'foreign symlink not reported'
  rm "$last/venv/foreign"
)
if [[ $(uname -s) == Linux ]]; then bb_test_isolation_fixture; fi

# 从夹具加载原安装函数，服务管理只记录调用。覆盖 macOS 也能独立复核的清单边界。
bb_test_install_inventory() (
  local world=inventory root="$out/inventory" log="$out/inventory/report.log" invalid
  setup_world "$world" existing
  source "$root/pkg/bioBox/install_bioBox.sh"
  export HOME="$root/home" APP_DIR="$root/home/.bioBox" PROTENIX_ENV_FILE="$root/foreign.env"
  RUNTIME_DIR="$APP_DIR/runtime"
  SYSTEMD_PATH="$root/home/.config/systemd/user"
  INSTALL_USER=fixture HAVE_BOOT_AUTH=0
  id() { [[ "$1" == -u ]] && echo 1000; }
  bb_install_check_host() { :; }
  linger_state() { echo no; }
  systemctl_user() {
    echo "$*" >> "$root/state/systemctl.log"
    if [[ "$1" == stop && -f "$root/state/fail-stop" ]]; then return 1; fi
    if [[ "$1" == show ]]; then
      echo ActiveState=active
      printf 'LoadState=loaded\nFragmentPath=%s/bioBox.service\nWorkingDirectory=%s\nNeedDaemonReload=no\n' "$SYSTEMD_PATH" "$APP_DIR"
      echo "ExecStart={ path=$APP_DIR/bioBox ; }"
    fi
    [[ "$1" != restart || ! -f "$root/state/fail-restart" ]]
  }
  local pkg_info="$SCRIPT_DIR/BUILD_INFO.txt" installed_info="$APP_DIR/BUILD_INFO.txt"
  local before="$root/state/old-info"
  printf 'ExecStart=%s/bioBox\nWorkingDirectory=%s\n' "$APP_DIR" "$APP_DIR" > "$SYSTEMD_PATH/bioBox.service"
  RUNTIME_DIR="$APP_DIR/no-runtimes" rollbackRuntime </dev/null > "$log"
  grep -q '当前安装没有可回退的运行时' "$log" || fail 'empty legacy rollback'
  status > "$log"
  grep -q '旧安装未记录资源检查项' "$log" || fail 'missing legacy marker fallback'
  grep -q 'pxdesign 运行环境未就绪' "$log" || fail 'legacy marked runtime missing'
  printf 'version=v0.0.17\nruntimes=protenix pxdesign\n' > "$installed_info"
  cp "$installed_info" "$before"
  status > "$log"
  if grep -Eq '资源检查失败|查看详情' "$log"; then fail 'legacy status guessed resource IDs'; fi
  rollbackRuntime <<< yes > "$log"
  assert_no_side_effects "$world"

  for invalid in 'runtimes=../reader' 'runtimes=reader reader' 'runtimes=reader\nruntimes=reader' \
    'runtimes=reader other' 'runtimes=reader\ncheck_set.reader=reader.test' \
    'runtimes=reader\ncheck_set.other=other.test'; do
    printf '%b\ncheck_set.reader=\n' "$invalid" > "$pkg_info"
    if bb_install_load_runtimes package 2>"$log"; then fail "accepted bad manifest: $invalid"; fi
  done
  printf 'runtimes=reader\ncheck_set.reader=other.test\n' > "$pkg_info"
  if bb_install_load_runtimes package 2>"$log"; then fail 'accepted another runtime resource set'; fi
  printf 'runtimes=uv\ncheck_set.uv=\n' > "$pkg_info"
  if bb_install_load_runtimes package 2>"$log"; then fail 'accepted shared tool directory'; fi

  # 旧清单须随失败更新恢复；只有成功才切换到新清单。
  mkdir -p "$SCRIPT_DIR/runtime/reader" "$SCRIPT_DIR/runtime/reporter"
  write_runtime_stub "$SCRIPT_DIR/runtime/reader/install_reader.sh"
  write_runtime_stub "$SCRIPT_DIR/runtime/reporter/install_reporter.sh"
  printf '%s\n' 'runtimes=reader protenix reporter' 'check_set.reporter=' \
    'check_set.protenix=protenix.v1' 'check_set.reader=reader.files' > "$pkg_info"
  cp "$SCRIPT_DIR/UPDATE_LIST.txt" "$root/list"
  grep -vx BUILD_INFO.txt "$root/list" > "$SCRIPT_DIR/UPDATE_LIST.txt"
  if bb_install_check_package 2>"$log"; then fail 'package omits installed metadata'; fi
  printf 'BUILD_INFO.txt\nBUILD_INFO.txt\n' >> "$SCRIPT_DIR/UPDATE_LIST.txt"
  if bb_install_check_package 2>"$log"; then fail 'package repeats installed metadata'; fi
  cp "$root/list" "$SCRIPT_DIR/UPDATE_LIST.txt"
  bb_install_check_package
  # 静态核对整合包，不运行候选程序。分别修改根清单、套件清单和链接后摘要。
  (
    local app digest info binary
    cp -R "$SCRIPT_DIR" "$root/bound"
    SCRIPT_DIR="$root/bound"
    info="$SCRIPT_DIR/BUILD_INFO.txt"
    binary="$SCRIPT_DIR/bioBox"
    for app in "${RUNTIME_APPS[@]}"; do
      printf 'product=%s\n' "$app" > "$SCRIPT_DIR/runtime/$app/BUILD_INFO.txt"
      digest=$(sha256sum < "$SCRIPT_DIR/runtime/$app/BUILD_INFO.txt")
      printf 'runtime_info_sha256.%s=%s\n' "$app" "${digest%% *}" >> "$info"
    done
    digest=$(sha256sum < "$info")
    printf '#!/bin/bash\ntouch "%s/probed"\nexit 1\n\0bioBox.build-info.sha256=%s\0' "$root" "${digest%% *}" > "$binary"
    if bb_install_check_package 2>"$log"; then fail 'accepted bound package without binary digest'; fi
    digest=$(sha256sum < "$binary")
    printf 'user_unit_by_prefix_binary_sha256=%s\n' "${digest%% *}" >> "$info"
    bb_install_check_package
    [[ ! -e "$root/probed" ]] || fail 'executed candidate while checking build info'
    cp "$info" "$root/verified"
    sed 's/reader.files/reader.other/' "$root/verified" > "$info"
    if bb_install_check_package 2>"$log"; then fail 'accepted modified runtime mapping'; fi
    grep -q '内置构建记录' "$log" || fail 'missing build record diagnostic'
    grep -v '^runtime_info_sha256\.' "$root/verified" > "$info"
    if bb_install_check_package 2>"$log"; then fail 'downgraded by removing digest fields'; fi
    cp "$root/verified" "$info"
    bb_install_check_package
    echo 'uv_version=1.2.3' >> "$SCRIPT_DIR/runtime/reader/BUILD_INFO.txt"
    if runtime_cmd reader --prepare update 2>"$log"; then fail 'accepted suite changed after preflight'; fi
    grep -q '内置构建记录' "$log" || fail 'missing late runtime check'
    if bb_install_check_package 2>"$log"; then fail 'accepted modified runtime metadata'; fi
    APP_DIR="$root/bound"
    echo 'version=other' >> "$info"
    bb_install_load_runtimes installed >"$log" 2>&1
    grep -q '跳过资源映射' "$log" || fail 'trusted stale inventory after binary-only update'
    [[ " ${RUNTIME_APPS[*]} " != *' reader '* ]] || fail 'accepted stale runtime from mismatched record'
  )
  # 第二个套件准备失败，首个候选版本要清理，旧服务不能被停掉。
  touch "$RUNTIME_DIR/protenix/fail-prepare"
  if bb_install_apply_package >"$log" 2>&1; then fail 'failed preparation accepted'; fi
  rm "$RUNTIME_DIR/protenix/fail-prepare"
  grep -Fq '准备失败' "$log" || fail 'missing preparation diagnostic'
  [[ ! -e "$RUNTIME_DIR/reader/releases/v1" && ! -e "$RUNTIME_DIR/reader/current" ]] || fail 'staged reader left behind'
  [[ $(current_of "$RUNTIME_DIR/protenix/current") == old ]] || fail 'preparation changed current'
  assert_no_side_effects "$world"
  touch "$root/state/fail-stop"
  if bb_install_apply_package >"$log" 2>&1; then fail 'stop failure accepted'; fi
  rm "$root/state/fail-stop"
  [[ ! -e "$RUNTIME_DIR/reporter/releases/v1" && ! -e "$RUNTIME_DIR/protenix/releases/new" &&
     ! -e "$RUNTIME_DIR/reader/current" && $(current_of "$RUNTIME_DIR/protenix/current") == old ]] ||
    fail 'stop failure left candidates or changed active runtimes'
  touch "$RUNTIME_DIR/protenix/fail-update"
  if bb_install_apply_package >"$log" 2>&1; then fail 'failed activation accepted'; fi
  rm "$RUNTIME_DIR/protenix/fail-update"
  grep -Fq '运行环境切换失败' "$log" || fail 'missing activation failure'
  [[ ! -e "$RUNTIME_DIR/reader/current" && ! -e "$RUNTIME_DIR/reporter/releases/v1" &&
     $(current_of "$RUNTIME_DIR/protenix/current") == old ]] || fail 'partial activation not restored'
  grep -qx 'start bioBox.service' "$root/state/systemctl.log" || fail 'old service not restarted'
  touch "$root/state/fail-restart"
  if bb_install_apply_package >"$log" 2>&1; then fail 'restart failure accepted'; fi
  cmp "$before" "$installed_info" || fail 'previous runtime list not restored'
  cmp "$root/state/old-binary" "$APP_DIR/bioBox" || fail 'previous binary not restored'
  [[ ! -e "$RUNTIME_DIR/reader/current" ]] || fail 'new runtime not undone'
  rm "$installed_info"
  if bb_install_apply_package >"$log" 2>&1; then fail 'restart failure accepted on legacy instance'; fi
  [[ ! -e "$installed_info" ]] || fail 'failed update left a new list on a legacy instance'
  rm "$root/state/fail-restart"
  bb_install_apply_package >"$log" 2>&1
  cmp "$pkg_info" "$installed_info" || fail 'new runtime list not installed'
  grep -q 'reader.files  资源校验通过' "$log" || fail 'missing added resource check'
  grep -q 'protenix.v1  资源校验通过' "$log" || fail 'host env leaked into status'
  grep -q 'reporter 运行环境已安装' "$log" || fail 'missing runtime without resources'
  [[ $(grep -c '资源校验通过' "$log") == 2 ]] || fail 'duplicate check for runtime without resources'
  local python="$RUNTIME_DIR/reader/current/venv/bin/python"
  ln -sfn "$RUNTIME_DIR/reporter/current/runtime/uv/python/managed" "$python"
  status > "$log"
  grep -q '^reader 运行环境未就绪' "$log" || fail 'menu 5 accepted another runtime Python'
  grep -q '^reporter 运行环境已安装' "$log" || fail 'unrelated runtime blocked'
  ln -sfn ../../runtime/uv/python/managed "$python"
  status > "$log"
  grep -q '^reader 运行环境已安装' "$log" || fail 'repaired Python not recognized'
  [[ $(current_of "$RUNTIME_DIR/pxdesign/current") == old ]] || fail 'unlisted runtime changed'
  BB_INSTALL_PENDING_APPS=(reporter)
  bb_install_report > "$log"
  if grep -Eq ' prepare |download_enabled| status protenix.v1' "$log"; then fail 'inherited resource instructions'; fi

  BB_INSTALL_PENDING_APPS=(reader)
  bb_install_report > "$log"
  grep -q ' status reader.files$' "$log" || fail 'legacy interruption omitted the affected set'
  if grep -Eq ' prepare |download_enabled' "$log"; then fail 'legacy interruption guessed policy'; fi
  touch "$APP_DIR/reader.files.missing" "$APP_DIR/protenix.v1.missing"
  status > "$log"
  [[ $(grep -c '重启对应的用户服务后再复查' "$log") == 1 ]] || fail 'missing or duplicate config guidance'
  grep -q '仅资源文件变化时刷新复查' "$log" || fail 'file recheck missing in menu 5'
  if grep -Eq ' prepare |选择 2 更新|download_enabled' "$log"; then fail 'menu 5 offered premature actions'; fi
  rm "$APP_DIR/reader.files.missing" "$APP_DIR/protenix.v1.missing"

  # 解压目录换成其他版本，查询和回退仍须以已装版本为准。
  printf 'runtimes=pxdesign\ncheck_set.pxdesign=pxdesign.preview\n' > "$pkg_info"
  status > "$log"
  grep -q 'reader.files  资源校验通过' "$log" || fail 'status read the unpacked list'
  mv "$SCRIPT_DIR/runtime/protenix" "$root/withheld"
  : > "$root/state/systemctl.log"
  if rollbackRuntime <<< yes > "$log" 2>&1; then fail 'rollback accepted a missing installer'; fi
  [[ ! -s "$root/state/systemctl.log" ]] || fail 'rollback stopped service before package validation'
  mv "$root/withheld" "$SCRIPT_DIR/runtime/protenix"
  rollbackRuntime <<< yes > "$log"
  [[ $(current_of "$RUNTIME_DIR/protenix/current") == old ]] || fail 'rollback read the unpacked list'
  echo 'PASS runtime inventory, legacy status, resource isolation and failed update restoration'
)
bb_test_install_inventory

bb_test_install_identity() {
  printf '%s\n' '#!/bin/bash' 'if [[ $1 != -u ]]; then echo fixture; elif [[ $# == 1 && -n "$SUDO_USER" ]]; then echo 0; else echo 1000; fi' > "$1/bin/id"
  printf '%s\n' '#!/bin/bash' 'echo "fixture:x:1000:1000:fixture:$HOME:/bin/bash"' > "$1/bin/getent"
  chmod +x "$1/bin/id" "$1/bin/getent"
  if [[ "$OSTYPE" == darwin* ]]; then
    printf '%s\n' '#!/bin/bash' '[[ "$*" == "-n 9" && ! -f "$BB_TEST_STATE_DIR/locked" ]]' > "$1/bin/flock"
    chmod +x "$1/bin/flock"
  fi
}

bb_test_instance_setup() {
  setup_world "$1" existing
  bb_test_install_identity "$root"
  bb_test_runtime_mv "$root/bin"
  printf '%s\n' '#!/bin/bash' 'case "$1" in -s) echo Linux ;; -m) echo aarch64 ;; esac' > "$root/bin/uname"
  chmod +x "$root/bin/uname"
  printf 'ExecStart=%s/bioBox\nWorkingDirectory=%s\n' "$first" "$first" > "$units/bioBox.service"
  cp "$units/bioBox.service" "$state/old-unit"
  touch "$state/bioBox.active"
}

bb_test_instance_menu() {
  cp "$repo/example_files/install_bioBox.sh" "$pkg/"
  printf '%b' "$2" | env -i HOME="$home" BIOBOX_PREFIX="$1" BB_TEST_STATE_DIR="$state" SUDO_USER="${3:-}" \
    CUDA_HOME="$root/cuda" PATH="$root/bin:/usr/bin:/bin:/sbin" bash "$pkg/install_bioBox.sh" >"$log" 2>&1
}

# 同一个用户管理两个独立前缀。所有命令只对本用例的文件和模拟服务生效。
bb_test_install_instances() (
  local root="$out/instances" pkg="$out/instances/pkg/bioBox" state="$out/instances/state"
  local home="$root/home" units="$root/home/.config/systemd/user" log="$root/installer.log"
  local first="$home/.bioBox" second="$home/second" unit action digest
  bb_test_instance_setup instances
  cat > "$root/bin/date" <<'DATE'
#!/bin/bash
case "$1" in
  +%Y-%m-%d_%H-%M-%S) echo 2026-12-23_12-00-00 ;;
  +%s%3N) echo 1797998400001 ;;
  *) exec /bin/date "$@" ;;
esac
DATE
  chmod +x "$root/bin/date"
  bb_test_instance_reject_package() {
    local before lines=0
    before=$(mktemp -d "$root/before.XXXXXXXX")
    cp -R "$home" "$before/home"
    if [[ -f "$state/systemctl.log" ]]; then lines=$(wc -l < "$state/systemctl.log"); fi
    if bb_test_instance_menu "$second" "$1"; then fail "accepted incompatible package: $2"; fi
    grep -Fq "$2" "$log" || fail "wrong rejection: $(cat "$log")"
    if grep -Eq 'host-env|开始更新|开始安装' "$log" ||
       tail -n "+$((lines+1))" "$state/systemctl.log" | grep -Ev '^(--user )?(show|is-active|is-enabled) '; then
      fail 'package check ran after preparation or service action'
    fi
    diff -rq --no-dereference "$before/home" "$home" || fail 'bad package changed an installation or unit'
    [[ -x "$pkg/install_bioBox.sh" && ! -f "$state/probed" ]] || fail 'lost installer or ran candidate'
  }
  mkdir -p "$second/conf" "$second/runtime"
  cp -R "$first/runtime/uv" "$second/runtime/"
  echo second > "$second/conf/config.yaml"
  cp "$pkg/BUILD_INFO.txt" "$state/legacy-info"
  bb_test_instance_reject_package '1\n' '无法确认包内主程序支持'
  echo 'user_unit_by_prefix_binary_sha256=invalid' >> "$pkg/BUILD_INFO.txt"
  bb_test_instance_reject_package '1\n' '摘要重复或无效'
  cp "$state/legacy-info" "$pkg/BUILD_INFO.txt"
  digest=$(sha256sum < "$pkg/bioBox")
  printf 'user_unit_by_prefix_binary_sha256=%s\n' "${digest%% *}" >> "$pkg/BUILD_INFO.txt"
  cp "$pkg/BUILD_INFO.txt" "$state/valid-info"
  printf 'user_unit_by_prefix_binary_sha256=%s\n' "${digest%% *}" >> "$pkg/BUILD_INFO.txt"
  bb_test_instance_reject_package '1\n' '摘要重复或无效'
  cp "$state/valid-info" "$pkg/BUILD_INFO.txt"
  bb_test_instance_menu "$second" '1\n' || fail "second install: $(cat "$log")"
  unit=$(basename "$units"/bioBox-*.service)
  assert_user_unit "$units/$unit" "$second"
  grep -Fxq -- "--user start $unit" "$state/systemctl.log" || fail "wrong second start"
  cp "$pkg/bioBox" "$state/valid-program"
  printf '%s\n' '#!/bin/bash' ': > "$BB_TEST_STATE_DIR/probed"' > "$pkg/bioBox"
  bb_test_instance_reject_package '1\nyes\n' 'SHA-256 摘要不符'
  bb_test_instance_reject_package '2\nyes\n' 'SHA-256 摘要不符'
  cp "$state/legacy-info" "$pkg/BUILD_INFO.txt"
  bb_test_instance_reject_package '2\nyes\n' '无法确认包内主程序支持'
  cp "$state/valid-info" "$pkg/BUILD_INFO.txt"
  cp "$state/valid-program" "$pkg/bioBox"
  # 预检之后换包，停服前仍要拒绝。套件开始安装后只能使用已核验的副本。
  cp "$pkg/check_host_env.sh" "$state/check"
  printf '%s\n' '#!/bin/bash' 'echo swapped > "$(dirname "$0")/bioBox"' > "$pkg/check_host_env.sh"
  bb_test_instance_reject_package '2\nyes\n' 'SHA-256 摘要不符'
  cp "$state/valid-program" "$pkg/bioBox"
  printf '%s\n' '#!/bin/bash' 'echo version=other > "$(dirname "$0")/BUILD_INFO.txt"' > "$pkg/check_host_env.sh"
  bb_test_instance_reject_package '2\nyes\n' 'BUILD_INFO.txt 或 UPDATE_LIST.txt 已变化'
  cp "$state/check" "$pkg/check_host_env.sh"
  cp "$state/valid-info" "$pkg/BUILD_INFO.txt"
  local stub="$pkg/runtime/protenix/install_protenix.sh"
  cp "$stub" "$state/runtime-stub"
  cp "$pkg/UPDATE_LIST.txt" "$state/valid-list"
  {
    echo 'echo swapped > "$(dirname "$0")/../../bioBox"'
    echo 'echo version=other > "$(dirname "$0")/../../BUILD_INFO.txt"'
    echo 'echo bioBox > "$(dirname "$0")/../../UPDATE_LIST.txt"'
    cat "$state/runtime-stub"
  } > "$stub"
  bb_test_instance_menu "$second" '2\nyes\n' || fail "second update: $(cat "$log")"
  grep -Fxq swapped "$pkg/bioBox" || fail 'unpacked program was not changed during update'
  cmp "$state/valid-program" "$second/bioBox" || fail 'installed a different program after preflight'
  cmp "$state/valid-info" "$second/BUILD_INFO.txt" || fail 'installed different metadata after preflight'
  cp "$state/runtime-stub" "$stub"
  cp "$state/valid-list" "$pkg/UPDATE_LIST.txt"
  cp "$state/valid-program" "$pkg/bioBox"
  cp "$state/valid-info" "$pkg/BUILD_INFO.txt"
  grep -Fxq -- "--user restart $unit" "$state/systemctl.log" || fail "wrong second restart"
  bb_test_instance_menu "$second" '5\n' || fail 'second status'
  grep -Fq "status ${unit%.service} --no-pager" "$log" || fail 'status hint targets another unit'
  cp "$units/$unit" "$state/own-unit"
  for action in 3 4 5; do
    cp "$state/old-unit" "$units/$unit"
    if bb_test_instance_menu "$second" "$action\nyes\n"; then fail "wrong unit accepted by menu $action"; fi
    cp "$state/own-unit" "$units/$unit"
    touch "$state/foreign"
    if bb_test_instance_menu "$second" "$action\nyes\n"; then fail "foreign service accepted by menu $action"; fi
    rm "$state/foreign"
    touch "$state/override"
    if bb_test_instance_menu "$second" "$action\nyes\n"; then fail "foreign ExecStart accepted by menu $action"; fi
    rm "$state/override"
  done
  [[ -f "$state/${unit%.service}.active" && -x "$second/bioBox" ]] || fail 'conflict mutated second instance'
  if bb_test_instance_menu "$second/nested" '1\n'; then fail 'nested prefix accepted'; fi
  if [[ "$OSTYPE" == darwin* ]]; then
    touch "$state/locked"
  else
    exec 8< "$second"
    flock -n 8
  fi
  if bb_test_instance_menu "$second" '4\nyes\n'; then fail 'allowed a concurrent rollback'; fi
  grep -q '无法锁定安装目录' "$log" || fail 'missing lock diagnostic'
  [[ $(current_of "$second/runtime/protenix/current") == new && -e "$state/${unit%.service}.active" ]] || fail 'lock conflict changed instance'
  if [[ "$OSTYPE" == darwin* ]]; then rm "$state/locked"; else exec 8<&-; fi
  bb_test_instance_menu "$second" '4\nyes\n' || fail "second rollback: $(cat "$log")"
  [[ $(current_of "$second/runtime/protenix/current") == v1 ]] || fail 'wrong rollback target'
  bb_test_instance_menu "$second" '4\nyes\n' || fail 'repeat rollback'
  [[ $(current_of "$second/runtime/protenix/current") == v1 && -e "$state/bioBox.active" ]] || fail 'repeat changed instances'
  echo first-backup > "$second/bioBox.bak_2026-12-23_12-00-00"
  bb_test_instance_menu "$second" '2\nyes\n' || fail 'upgrade after rollback'
  grep -qx first-backup "$second/bioBox.bak_2026-12-23_12-00-00" || fail 'overwrote same-second backup'
  [[ -x "$second/bioBox.bak_2026-12-23_12-00-00_1797998400001" ]] || fail 'missing same-second backup'
  [[ $(current_of "$second/runtime/protenix/previous") == v1 && $(current_of "$first/runtime/protenix/current") == old ]] || fail 'upgrade crossed instances'
  touch "$state/linger"
  bb_test_instance_menu "$second" '3\nyes\n' fixture || fail "second uninstall: $(cat "$log")"
  [[ -f "$state/linger" ]] || fail 'disabled lingering for peer'
  [[ ! -e "$second" && ! -e "$units/$unit" && -e "$state/bioBox.active" ]] || fail 'uninstall crossed prefixes'
  cmp "$state/old-unit" "$units/bioBox.service"
  cmp "$state/old-binary" "$first/bioBox"
  if grep -Eq '^--user (stop|start|restart|enable|disable).* bioBox\.service$' "$state/systemctl.log"; then fail 'touched default service'; fi

  # 旧自定义前缀仍使用原单元。禁止把改过的工作目录当作可卸载的安装。
  mv "$first" "$second"
  printf 'ExecStart=%s/bioBox\nWorkingDirectory=%s\n' "$second" "$second" > "$units/bioBox.service"
  bb_test_instance_menu "$second" '5\n' || fail "legacy status: $(cat "$log")"
  grep -Fq 'status bioBox --no-pager' "$log" || fail 'lost legacy unit'
  echo 'different program' >> "$pkg/bioBox"
  bb_test_instance_reject_package '2\nyes\n' 'SHA-256 摘要不符'
  cp "$state/valid-program" "$pkg/bioBox"
  cp "$state/legacy-info" "$pkg/BUILD_INFO.txt"
  bb_test_instance_menu "$second" '2\nyes\n' || fail "legacy fixed unit update: $(cat "$log")"
  grep -Fxq -- '--user restart bioBox.service' "$state/systemctl.log" || fail 'lost legacy service on update'
  echo 'WorkingDirectory=/foreign' >> "$units/bioBox.service"
  if bb_test_instance_menu "$second" '3\nyes\n'; then fail 'duplicate directory accepted'; fi
  [[ -x "$second/bioBox" ]] || fail 'deleted ambiguous installation'
  echo 'PASS independent installs, conflicting units and legacy prefix'
)
bb_test_install_instances

bb_test_runtime_history() {
  local app=$1 pkg=$2 suite prefix release cli
  for suite in protenix pxdesign; do
    prefix="$app/runtime/$suite"
    mkdir -p "$pkg/runtime/$suite/scripts" "$prefix/bin"
    cp "$repo/bb_suites/$suite/install_$suite.sh" "$pkg/runtime/$suite/"
    cp "$repo/scripts/install_common.sh" "$repo/scripts/check_host_env.sh" "$pkg/runtime/$suite/scripts/"
    for release in old prior; do
      cli="$prefix/releases/$release/venv/bin/$suite"
      mkdir -p "$(dirname "$cli")"
      ln -s ../../../../../uv/python/python-managed "$(dirname "$cli")/python"
      printf '#!/bin/bash\nexit 0\n' > "$cli"
      chmod +x "$cli"
    done
    ln -s releases/prior "$prefix/previous"
    ln -s "../current/venv/bin/$suite" "$prefix/bin/$suite-run"
  done
}

# 菜单 2 经真实套件脚本切换，整包失败时必须仍能用菜单 4 回到更新前的上一版。
bb_test_update_recovery() (
  local world="update_history_$1" suite dir prefix reason
  local root="$out/$world" pkg="$out/$world/pkg/bioBox" state="$out/$world/state"
  local home="$root/home" units="$root/home/.config/systemd/user" log="$root/installer.log"
  local first="$home/.bioBox"
  bb_test_instance_setup "$world"
  bb_test_runtime_history "$first" "$pkg"
  printf 'runtimes=protenix pxdesign\n' >> "$first/BUILD_INFO.txt"
  cp "$first/BUILD_INFO.txt" "$state/old-info"
  for suite in protenix pxdesign; do
    dir="$pkg/runtime/$suite"
    bb_test_runtime_package "$dir" "$suite"
    printf '%s\n' "product=$suite" goos=linux goarch=arm64 dirty=0 commit=next >> "$dir/BUILD_INFO.txt"
    mkdir -p "$dir/bin"
    echo next > "$dir/bin/$suite-run"
  done
  # 前一个套件有独立的配置读取脚本，后一个旧版没有。
  echo old > "$first/runtime/protenix/bin/runtime_env.sh"
  case "$1" in
    fresh)
      mv "$first" "$root/old"
      # macOS 的 realpath 不支持 -m。Linux 覆盖前缀尚未创建的情况。
      if [[ "$OSTYPE" == darwin* ]]; then mkdir "$first"; fi
      mv "$units/bioBox.service" "$root/old-unit"
      rm "$state/bioBox.active"
      for suite in protenix pxdesign; do
        mkdir -p "$pkg/runtime/$suite/conf"
        echo "keep-$suite-env" > "$pkg/runtime/$suite/conf/$suite.env"
      done
      touch "$state/test-downloads" "$state/disconnect"
      if bb_test_instance_menu "$first" '1\n'; then fail "$world accepted interruption"; fi
      assert_no_side_effects "$world"
      [[ ! -e "$first/bioBox" && ! -e "$units/bioBox.service" ]] || fail "$world started early"
      for suite in protenix pxdesign; do
        prefix="$first/runtime/$suite"
        [[ ! -L "$prefix/current" && ! -d "$prefix/releases/fixture-next" &&
           -f "$prefix/releases/.uv-retry/uv/cache/package" ]] || fail "$world $suite: $(tail -12 "$log")"
      done
      if [[ "$OSTYPE" == darwin* ]]; then touch "$state/locked"; else exec 8< "$first"; flock -n 8; fi
      if bb_test_instance_menu "$first" '1\n'; then fail 'concurrent first install'; fi
      grep -q '无法锁定安装目录' "$log" || fail 'missing first install lock'
      if [[ "$OSTYPE" == darwin* ]]; then rm "$state/locked"; else exec 8<&-; fi
      rm "$state/disconnect"
      bb_test_instance_menu "$first" '1\n' || fail "$world retry: $(tail -15 "$log")"
      [[ -e "$state/bioBox.active" && -x "$first/bioBox" ]] || fail "$world service not active"
      for suite in protenix pxdesign; do
        prefix="$first/runtime/$suite"
        [[ $(current_of "$prefix/current") == fixture-next && ! -L "$prefix/previous" &&
           ! -e "$prefix/releases/.uv-retry" && $(grep -cx "$suite" "$state/downloads") == 1 ]] ||
          fail "$world did not reuse $suite cache"
      done
      return ;;
    retry|changed) touch "$state/test-downloads" "$state/disconnect"; reason='准备失败' ;;
    activate) rm "$pkg/runtime/pxdesign/bin/pxdesign-run"; reason='运行环境切换失败' ;;
    list) echo 'missing-file' >> "$pkg/UPDATE_LIST.txt"; reason='更新清单执行失败' ;;
    restart) touch "$state/fail-restart"; reason='重启失败' ;;
    inactive) touch "$state/inactive-once"; reason='重启失败' ;;
    restore)
      touch "$state/fail-restart"
      printf '#!/bin/bash\nexit 1\n' > "$first/runtime/protenix/current/venv/bin/protenix"
      reason='runtime restore incomplete'
      ;;
    success|mixed) reason="" ;;
  esac
  if bb_test_instance_menu "$first" '2\nyes\n'; then
    [[ -z "$reason" ]] || fail "$world accepted a failed update"
  else
    [[ -n "$reason" ]] && grep -q "$reason" "$log" || fail "$world unexpected failure: $(tail -16 "$log")"
    cmp "$state/old-binary" "$first/bioBox"
    cmp "$state/old-info" "$first/BUILD_INFO.txt"
    cmp "$state/old-unit" "$units/bioBox.service"
    if [[ "$1" == restore ]]; then
      [[ ! -e "$state/bioBox.active" && -d "$first/runtime/protenix/releases/prior" &&
         $(current_of "$first/runtime/pxdesign/current") == old &&
         $(current_of "$first/runtime/pxdesign/previous") == prior ]] || fail "$world mixed service or lost history"
      if grep -qx -- '--user start bioBox.service' "$state/systemctl.log"; then fail "$world started a mixed service"; fi
      compgen -G "$first/.bioBox.*/runtime/protenix/previous" >/dev/null || fail "$world missing recovery snapshot"
      return
    fi
    if [[ -e "$state/disconnect" ]]; then
      assert_no_side_effects "$world"
      local failed="$first/runtime/pxdesign/logs/install_git.log"
      grep -Fq "$failed" "$log" && [[ $(grep -c 'curl 92' "$failed") == 2 ]] ||
        fail "$world failed to report both attempts at the retained path"
      grep -Fq '退出码 128，curl 92' "$log" || fail "$world lost transport failure"
      if grep -Eq 'private-token|step=git 完成' "$log"; then fail "$world leaked stderr or claimed success"; fi
    else
      grep -qx -- '--user start bioBox.service' "$state/systemctl.log" || fail "$world did not restart original service"
    fi
  fi
  [[ -f "$state/bioBox.active" ]] || fail "$world stopped service"
  grep -qx keep-config-sentinel "$first/conf/config.yaml" || fail "$world changed config"
  grep -qx sqlite-biobox-sentinel "$first/data/bioBox.db" || fail "$world changed user data"
  if compgen -G "$first/.bioBox.*" >/dev/null; then fail "$world left temporary backups"; fi
  for suite in protenix pxdesign; do
    prefix="$first/runtime/$suite"
    grep -qx "keep-$suite-env" "$prefix/conf/$suite.env" || fail "$world changed settings"
    if [[ -z "$reason" ]]; then
      [[ $(current_of "$prefix/current") == fixture-next && $(current_of "$prefix/previous") == old &&
         ! -e "$prefix/releases/prior" ]] || fail "$world retained the wrong history"
      cmp "$pkg/runtime/$suite/bin/$suite-run" "$prefix/bin/$suite-run"
    else
      [[ $(current_of "$prefix/current") == old && $(readlink "$prefix/previous") == releases/prior &&
         -d "$prefix/previous" && ! -d "$prefix/releases/fixture-next" ]] || fail "$world lost $suite history or kept candidate"
      [[ $(readlink "$prefix/bin/$suite-run") == "../current/venv/bin/$suite" ]] || fail "$world lost $suite entry"
    fi
  done
  if [[ -e "$state/disconnect" ]]; then
    for suite in protenix pxdesign; do
      prefix="$first/runtime/$suite"
      [[ -f "$prefix/releases/.uv-retry/uv/cache/package" && ! -e "$prefix/releases/.uv-retry/venv" ]] ||
        fail "$world lost $suite downloads or kept an incomplete environment"
    done
    if [[ "$1" == changed ]]; then
      echo altered > "$first/runtime/pxdesign/releases/.uv-retry/uv/cache/package"
      echo 'build_time=different' >> "$pkg/runtime/protenix/BUILD_INFO.txt"
    fi
    rm "$state/disconnect"
    bb_test_instance_menu "$first" '2\nyes\n' || fail "$world retry: $(tail -20 "$log")"
    for suite in protenix pxdesign; do
      prefix="$first/runtime/$suite"
      [[ $(current_of "$prefix/current") == fixture-next && $(current_of "$prefix/previous") == old &&
         ! -e "$prefix/releases/.uv-retry" && -e "$state/bioBox.active" ]] || fail "$world did not finish"
      local count=1
      if [[ "$1" == changed ]]; then count=2; fi
      [[ $(grep -cx "$suite" "$state/downloads") == "$count" ]] || fail "$world $suite wrong download count"
    done
  elif [[ "$1" == mixed ]]; then
    # 两个套件都有历史版本。只更新其中一个，另一个不能跟着回退到更早的版本。
    for suite in protenix pxdesign; do
      sed 's/^commit=next/commit=mixed/' "$first/runtime/$suite/current/BUILD_INFO.txt" > "$pkg/runtime/$suite/BUILD_INFO.txt"
    done
    echo env_policy=changed >> "$pkg/runtime/pxdesign/BUILD_INFO.txt"
    touch "$state/fail-restart"
    if bb_test_instance_menu "$first" '2\nyes\n'; then fail "$world ignored restart failure"; fi
    grep -q '重启失败' "$log" || fail "$world: $(tail -18 "$log")"
    for suite in protenix pxdesign; do
      prefix="$first/runtime/$suite"
      [[ $(current_of "$prefix/current") == fixture-next && $(current_of "$prefix/previous") == old &&
         -d "$prefix/previous" ]] || fail "$world lost $suite history"
    done
    rm "$state/fail-restart"
    bb_test_instance_menu "$first" '2\nyes\n' || fail "$world: $(tail -18 "$log")"
    prefix="$first/runtime/protenix"
    [[ $(current_of "$prefix/current") == fixture-next && ! -L "$prefix/previous" && ! -e "$prefix/releases/old" &&
       $(current_of "$first/runtime/pxdesign/current") == fixture-mixed &&
       $(current_of "$first/runtime/pxdesign/previous") == fixture-next ]] || fail "$world incorrect rollback targets"
    bb_test_instance_menu "$first" '4\nyes\n' || fail "$world rollback: $(tail "$log")"
    [[ $(current_of "$prefix/current") == fixture-next && $(current_of "$first/runtime/pxdesign/current") == fixture-next &&
       ! -L "$first/runtime/pxdesign/previous" ]] || fail "$world reverted an unrelated suite"
  elif [[ -z "$reason" ]]; then
    # 同一版本不换链接，但入口仍会被更新。重启失败也须恢复两个文件。
    echo changed > "$pkg/runtime/protenix/bin/protenix-run"
    echo changed > "$pkg/runtime/protenix/scripts/runtime_env.sh"
    touch "$state/fail-restart"
    if bb_test_instance_menu "$first" '2\nyes\n'; then fail "$world accepted same-version restart failure"; fi
    grep -q '复用已自检' "$log" && grep -q '重启失败' "$log" || fail "$world missed same-version failure"
    prefix="$first/runtime/protenix"
    [[ $(current_of "$prefix/current") == fixture-next && $(current_of "$prefix/previous") == old &&
       $(<"$prefix/bin/protenix-run") == next && -f "$state/bioBox.active" ]] || fail "$world broke same-version recovery"
    cmp "$repo/scripts/runtime_env.sh" "$prefix/bin/runtime_env.sh"
  else
    [[ $(<"$first/runtime/protenix/bin/runtime_env.sh") == old &&
       ! -e "$first/runtime/pxdesign/bin/runtime_env.sh" ]] || fail "$world changed runtime_env.sh"
    bb_test_instance_menu "$first" '4\nyes\n' || fail "$world rollback: $(tail "$log")"
    : > "$state/systemctl.log"
    bb_test_instance_menu "$first" '4\nyes\n' || fail "$world repeated rollback"
    assert_no_side_effects "$world"
    for suite in protenix pxdesign; do
      prefix="$first/runtime/$suite"
      [[ $(current_of "$prefix/current") == prior && ! -L "$prefix/previous" ]] || fail "$world flipped $suite"
    done
  fi
)
bb_update_history_cases=(fresh retry changed activate list restart inactive restore success mixed)
for world in "${bb_update_history_cases[@]}"; do bb_test_update_recovery "$world"; done
echo "PASS update recovery with runtime history (${#bb_update_history_cases[@]} cases)"

# 从菜单 4 调用包内的真实安装脚本。只有服务管理、用户身份和套件 CLI 用夹具代替。
bb_test_rollback_menu() (
  local world="rollback_$1" mode=$2 suite prefix cli
  local root="$out/$world" input='4\nyes\n' rc=0 expected=1 actions="" active=yes
  local first=old second=old link
  setup_world "$world" existing
  local app="$root/home/.bioBox" pkg="$root/pkg/bioBox" state="$root/state" log="$root/installer.log"
  [[ "$app" == "$(cat "$root/binds/app_root")" && -f "$app/BUILD_INFO.txt" ]] || fail "invalid fixture prefix"
  cd "$root"
  if [[ "$1" != legacy_unowned ]]; then
    printf 'runtimes=protenix pxdesign\n' >> "$app/BUILD_INFO.txt"
  fi
  touch "$state/bioBox.active" "$state/systemctl.log"
  bb_test_runtime_history "$app" "$pkg"
  prefix="$app/runtime/pxdesign"
  cli="$prefix/releases/prior/venv/bin/pxdesign"
  local stop='--user stop bioBox.service' start='--user start bioBox.service'
  case "$1" in
    cancel) input='4\nn\n'; expected=0 ;;
    dangling) mv "$prefix/releases/prior" "$prefix/releases/moved" ;;
    outside)
      mkdir "$app/foreign"
      mv "$prefix/releases/prior" "$app/foreign/prior"
      ln -sfn ../../foreign/prior "$prefix/previous"
      ;;
    invalid) printf '#!/bin/bash\nexit 1\n' > "$cli" ;;
    foreign_python) ln -sfn /usr/bin/true "$(dirname "$cli")/python" ;;
    wrong_owner|legacy_unowned)
      echo another > "$prefix/.installed_by"
      if [[ "$1" == legacy_unowned ]]; then
        # 没有套件清单的旧安装只选择安装标记匹配的目录。
        first=prior expected=0 actions="$stop"$'\n'"$start"
      fi
      ;;
    unknown) touch "$state/fail-is-active" ;;
    activating) touch "$state/activating" ;;
    stop_failed) touch "$state/fail-stop"; actions="$stop" ;;
    start_failed|restart_failed|inactive_once)
      actions="$stop"$'\n'"$start"$'\n'"$stop"$'\n'"$start"
      case "$1" in
        start_failed) touch "$state/fail-start-once" ;;
        inactive_once) touch "$state/inactive-once" ;;
        restart_failed) touch "$state/fail-start"; active=no ;;
      esac
      ;;
    ok|stopped)
      first=prior second=prior
      actions="$stop"$'\n'"$start"
      expected=0
      ;;
    partial|partial_stopped|restore_failed)
      # 第二套件通过停服前检查，第一套件完成切换后再让第二套件失败。
      cat > "$cli" <<'CLI'
#!/bin/bash
if [[ $(readlink "$APP_DIR/runtime/protenix/current") == releases/prior ]]; then
  touch "$APP_DIR/failed-after-switch"
  exit 1
fi
CLI
      actions="$stop"$'\n'"$start"
      if [[ "$1" == restore_failed ]]; then
        printf '#!/bin/bash\nexit 1\n' > "$app/runtime/protenix/releases/old/venv/bin/protenix"
        first=prior active=no actions="$stop"
      fi
      ;;
  esac
  if [[ "$1" == *stopped ]]; then
    rm "$state/bioBox.active"
    active=no actions=""
  fi
  bb_test_rollback_run() {
    rc=0
    if [[ "$mode" == --environment-only ]]; then
      printf '%b' "$input" | env -i HOME="$root/home" BIOBOX_PREFIX="$app" BB_TEST_STATE_DIR="$state" \
        PATH="$root/bin:/usr/bin:/bin" bash "$pkg/install_bioBox.sh" >"$log" 2>&1 || rc=$?
    else
      run_installer "$world" "$input"
      rc=$(cat "$root/installer.rc")
    fi
  }
  if [[ "$mode" == --environment-only ]]; then
    bb_test_runtime_mv "$root/bin"
    bb_test_install_identity "$root"
    printf 'ExecStart=%s/bioBox\nWorkingDirectory=%s\n' "$app" "$app" > "$root/home/.config/systemd/user/bioBox.service"
    cp "$root/home/.config/systemd/user/bioBox.service" "$state/old-unit"
  fi
  bb_test_rollback_run
  [[ $rc == "$expected" ]] || fail "$world exit $rc: $(cat "$log")"
  [[ "$(grep -Ev '^--user (is-active|show) ' "$state/systemctl.log" || true)" == "$actions" ]] || fail "$world service actions: $(cat "$state/systemctl.log")"
  [[ "$active" == yes && -f "$state/bioBox.active" || "$active" == no && ! -f "$state/bioBox.active" ]] || fail "$world changed service state"
  for suite in protenix pxdesign; do
    prefix="$app/runtime/$suite"
    release=$first
    [[ "$suite" == protenix ]] || release=$second
    [[ $(readlink "$prefix/current") == "releases/$release" ]] || fail "$world wrong $suite current"
    if [[ $release == prior ]]; then
      [[ ! -L "$prefix/previous" ]] || fail "$world kept a reverse target"
      continue
    fi
    link=releases/prior
    if [[ "$1" == outside && "$suite" == pxdesign ]]; then link=../../foreign/prior; fi
    [[ $(readlink "$prefix/previous") == "$link" ]] || fail "$world wrong $suite previous"
  done
  case "$1" in
    partial*|restore_failed) [[ -f "$app/failed-after-switch" ]] || fail "$world did not reach the partial switch" ;;
  esac
  case "$1" in
    partial*) grep -q '已恢复操作前的运行时' "$log" || fail "$world restore was not reported" ;;
    cancel) grep -q 'protenix 运行时 old -> prior' "$log" && grep -q 'pxdesign 运行时 old -> prior' "$log" || fail "$world missing version preview" ;;
    restore_failed) grep -q '恢复不完整' "$log" || fail "$world missing recovery diagnostic" ;;
    start_failed|inactive_once|restart_failed) grep -q '启动用户服务失败' "$log" || fail "$world missing start diagnostic" ;;
    outside) grep -q 'previous 的版本路径无效' "$log" || fail "$world missed foreign link" ;;
    foreign_python) grep -q '未绑定本套托管的 Python' "$log" || fail "$world missed foreign Python" ;;
    ok|stopped) [[ $(grep -c '运行环境已安装，当前版本 prior' "$log") == 2 ]] || fail "$world wrong runtime summary" ;;
  esac
  case "$1" in
    partial|partial_stopped|start_failed|inactive_once)
      if [[ $1 == partial* ]]; then printf '#!/bin/bash\nexit 0\n' > "$cli"; fi
      bb_test_rollback_run
      [[ $rc == 0 ]] || fail "$world retry failed: $(cat "$log")"
      ;;
  esac
  case "$1" in
    ok|stopped|partial|partial_stopped|start_failed|inactive_once)
      : > "$state/systemctl.log"
      bb_test_rollback_run
      [[ $rc == 0 ]] || fail "$world repeated rollback failed"
      assert_no_side_effects "$world"
      for suite in protenix pxdesign; do
        prefix="$app/runtime/$suite"
        [[ $(readlink "$prefix/current") == releases/prior && ! -L "$prefix/previous" ]] || fail "$world flipped $suite"
      done
      [[ "$active" == yes && -f "$state/bioBox.active" || "$active" == no && ! -f "$state/bioBox.active" ]] || fail "$world wrong service state on retry"
      ;;
  esac
  cmp "$state/old-binary" "$app/bioBox"
  cmp "$state/old-unit" "$root/home/.config/systemd/user/bioBox.service"
  grep -qx keep-config-sentinel "$app/conf/config.yaml" || fail "$world changed config"
  bb_test_install_cleanup "$world" retained
)

bb_rollback_cases=(partial partial_stopped restore_failed dangling outside foreign_python invalid wrong_owner legacy_unowned
  cancel ok stopped unknown activating stop_failed start_failed restart_failed inactive_once)
for world in "${bb_rollback_cases[@]}"; do bb_test_rollback_menu "$world" "${1:-}"; done
echo "PASS runtime rollback menu (${#bb_rollback_cases[@]} cases)"

bb_test_resource_guidance() (
  local native="$out/resource_guidance/bioBox" log="$out/resource_guidance/stderr.log" rc
  mkdir -p "$(dirname "$native")"
  cat > "$native" <<'RESOURCE_STUB'
#!/bin/bash
case "${RESOURCE_GUIDANCE_STATE:-download_disabled}" in
  download_disabled) printf '{"state":"download_disabled"}\n' ;;
  source_missing) printf '{"state":"source_missing"}\n' ;;
  awaiting_confirmation) printf '{"state":"awaiting_confirmation"}\n' ;;
  misconfigured) printf '{"state":"misconfigured"}\n'; exit 1 ;;
  *) printf '{"state":"unknown"}\n' ;;
esac
exit 3
RESOURCE_STUB
  chmod a+x "$native"
  source "$repo/scripts/prepare_runtime_tools.sh"
  for state in download_disabled source_missing awaiting_confirmation misconfigured; do
    : > "$log"
    if RESOURCE_GUIDANCE_STATE="$state" bb_runtime_prepare_resources "$native" protenix.v1 "$out/resource_guidance" "" 2>"$log"; then
      fail "resource guidance accepted $state"
    else
      rc=$?
    fi
    [[ $rc == 10 ]] || fail "resource guidance returned $rc for $state"
    grep -q 'resource --root' "$log" || fail "resource guidance omitted status for $state"
    if grep -Eq '选择 2 更新|PXDesign 补丁|confirmation_token|--confirm' "$log"; then
      fail "direct preparation leaked another workflow or a confirmation for $state"
    fi
    if [[ "$state" == awaiting_confirmation ]]; then
      grep -q 'prepare protenix.v1' "$log" || fail "resource guidance omitted prepare for $state"
    elif grep -q 'prepare protenix.v1' "$log"; then
      fail "resource guidance offered prepare for $state"
    fi
    if [[ "$state" == misconfigured ]]; then
      grep -q '不要执行 prepare' "$log" || fail "misconfigured guidance omitted stop condition"
    else
      grep -q '原来的运行环境准备命令' "$log" || fail "direct preparation did not identify its own entry point for $state"
    fi
    if [[ "$state" == download_disabled || "$state" == source_missing ]]; then
      grep -q '整组无法下载' "$log" || fail "resource guidance missed group block for $state"
    fi
  done
  if RESOURCE_GUIDANCE_STATE=unknown bb_runtime_prepare_resources "$native" fixture "$out/resource_guidance" "" 2>"$log"; then
    fail "unexpected status was accepted"
  else
    rc=$?
  fi
  [[ "$rc" == 1 ]] && grep -Fq '集合 fixture，状态 unknown，退出码 3。' "$log" || fail "unexpected status lost its diagnostic"
  if bb_runtime_prepare_resources "$native.missing" fixture "$out/resource_guidance" "" 2>"$log"; then
    fail "missing resource command was accepted"
  else
    rc=$?
  fi
  [[ "$rc" == 1 ]] && grep -Fq '无法检查 fixture。' "$log" || fail "missing command lost its diagnostic"
)
bb_test_resource_guidance

# 依赖管理器的输出会混入源地址和构建脚本输出，终端只能显示安全的进度字段。
bb_test_runtime_progress() (
  local dir="$out/runtime-progress" report="$out/runtime-progress.out" rc=0
  mkdir -p "$dir"
  source "$repo/scripts/prepare_runtime_tools.sh"
  cat > "$dir/events" <<'EVENTS'
Resolved 32 packages in 7.20s
Downloading first-pkg (12.4MiB)
Downloading second_pkg (523.6MiB)
Downloading second_pkg (523.6MiB)
 Downloaded first-pkg
 Downloaded first-pkg
Downloading https://private.invalid/private-token (7MiB)
 Downloaded leak @ https://private.invalid/private-token
Building file:///private-token
   Updating https://private.invalid/private-token (0123456789abcdef0123456789abcdef01234567)
   Building local-pkg @ file:///private-token
      Built demo==1.2.3
 Downloaded second_pkg
Prepared 4 packages in 1m 2s
Installed 4 packages in 42ms
EVENTS
  bb_runtime_run_step '[fixture]' "$dir" torch cat "$dir/events" >"$report" 2>&1
  cmp "$dir/events" "$dir/install_torch.log" || fail 'step log changed'
  [[ $(LC_ALL=C ls -ld "$dir/install_torch.log" | cut -c1-10) == -rw------- ]] || fail 'raw log not private'
  grep -Fq '已安装 4 已报告下载完成 2' "$report" || fail 'missing install summary or duplicate completion'
  [[ $(wc -l < "$report") -eq 3 ]] || fail 'redirected output should only contain step summaries'
  if grep -Eq 'private-token|https:|leak @|%|正在下载' "$report" || grep -q $'\r' "$report"; then fail 'raw progress in redirected output'; fi

  # uv 只向终端报告单个文件的传输量。模拟同一个包的多次刷新，最后校验失败。
  cat >"$dir/uv fixture" <<'UV'
#!/bin/bash
[[ "$1 $2" == 'pip install' && "$3" == 'argument with spaces' ]] || exit 81
echo 'Resolved 1 package in 1ms' >&2
if [[ -t 2 ]]; then
  printf '\r\033[2K⠙ Preparing packages... (0/1)     torch    ------------------------------ 512.00 KiB/4.00 MiB    \033[1A\r' >&2
  # 在发出下一帧之前，外层终端必须已经收到本帧。等命令结束再刷新会在这里失败。
  for i in {1..30}; do
    grep -Eq '12% .*torch 512\.00 KiB/4\.00 MiB' "$BB_TEST_PROGRESS_DIR/tty" && break
    sleep 0.1
  done
  grep -Eq '12% .*torch 512\.00 KiB/4\.00 MiB' "$BB_TEST_PROGRESS_DIR/tty" || exit 82
  sleep 2
  printf '\033[2K⠙ Preparing packages... (0/2)     small    ------------------------------ 1.00 MiB/1.50 MiB    torch    ------------------------------ 2.00 MiB/4.00 MiB    \033[2A\r' >&2
  printf '\033[2Ktorch    ------------------------------ 4.00 MiB/4.00 MiB    \033[1A\r' >&2
else
  echo 'Downloading torch (4.0MiB)' >&2
fi
echo 'error: private-token hash mismatch' >&2
exit 43
UV
  chmod +x "$dir/uv fixture"
  local UV_BIN="$dir/uv fixture"
  if bb_runtime_run_step '[fixture]' "$dir" torch "$UV_BIN" pip install 'argument with spaces' >"$report" 2>&1; then
    fail 'redirected uv failure lost'
  fi
  grep -q 'Downloading torch' "$dir/install_torch.log" && grep -q 'rc=43' "$report" || fail 'redirected uv changed'
  if grep -Eq '%|private-token' "$report"; then fail 'redirected uv transfer leaked'; fi

  # 真实伪终端中连续完成 100 个包，只允许原地刷新。末包事件本身不能代表命令成功。
  local tty_cmd
  export BB_TEST_PROGRESS_DIR="$dir"
  tty_cmd='
    source scripts/prepare_runtime_tools.sh
    stty rows 24 cols 88
    bb_runtime_run_step "[fixture]" "$BB_TEST_PROGRESS_DIR" wheels cat "$BB_TEST_PROGRESS_DIR/events"
    UV_BIN="$BB_TEST_PROGRESS_DIR/uv fixture"
    bb_runtime_run_step "[fixture]" "$BB_TEST_PROGRESS_DIR" torch "$UV_BIN" pip install "argument with spaces" && exit 1
    stty cols 40
    printf "\033[2Klong-package-name -------- 512.00 MiB/1.00 GiB\n" |
      bb_runtime_uv_capture "$BB_TEST_PROGRESS_DIR/narrow.log" | bb_runtime_progress "[narrow]" 1
    stty cols 52
    { echo "Downloading slow (1.1GiB)"; sleep 2; echo " Downloaded slow"; } | bb_runtime_progress "[wait]" 1
    bb_test_progress_failure() {
      echo "Resolved 100 packages"
      for i in {1..100}; do echo " Downloaded item-$i"; done
      return 42
    }
    bb_runtime_run_step "[fixture]" "$BB_TEST_PROGRESS_DIR" deps bb_test_progress_failure && exit 1
    exit 0
  '
  if [[ "$OSTYPE" == darwin* ]]; then
    TERM=xterm script -qF /dev/null /bin/bash -c "$tty_cmd" </dev/null >"$dir/tty"
  else
    TERM=xterm SHELL=/bin/bash script -qefc "$tty_cmd" /dev/null </dev/null >"$dir/tty"
  fi
  [[ $(grep -c '% 已确认 .*\/100 ' "$dir/tty") == 1 ]] || fail 'percentages printed on separate lines'
  [[ $(grep -c '% .*torch .*MiB' "$dir/tty") == 1 ]] || fail 'missing single-line transfer'
  tr '\r' '\n' < "$dir/tty" >"$report"
  if grep -q 'rc=82' "$report"; then fail 'first transfer frame buffered until exit'; fi
  grep -Eq '12% .*torch 512\.00 KiB/4\.00 MiB' "$report" || fail 'incorrect mixed byte units'
  grep -Eq '50% .*torch 2\.00/4\.00 MiB [0-9.]+ [KM]iB/s ETA 00:' "$report" || fail 'missing size, speed or ETA'
  grep -Eq '50% long[^ ]*~ 512.00MiB/1.00GiB --MiB/s$' "$report" || fail 'narrow terminal lost GiB total or speed'
  grep -q 'rc=43' "$report" && grep -q 'private-token hash mismatch' "$dir/install_torch.log" || fail 'uv failure lost'
  if grep -q $'\033' "$dir/install_torch.log" || grep -q '0% 已确认 0/1 包' "$report"; then fail 'raw frames or false zero'; fi
  [[ $(grep -c '100%' "$report") == 1 ]] && grep -q '100% .*step=wheels 完成' "$report" || fail 'premature completion'
  grep -q '99% 已确认 99/100 ' "$report" && grep -q 'rc=42' "$report" || fail 'missing last progress or failure'
  grep -Fq 'first-pkg (12.4MiB)' "$report" || fail 'missing package and size'
  [[ $(grep -c '正在下载 second_pkg' "$report") == 1 ]] || fail 'duplicate download'
  grep -Fq 'Git 0123456789ab' "$report" || fail 'missing git dependency'
  grep -Fq '正在构建 local-pkg' "$report" || fail 'missing build'
  grep -Fq '构建完成 demo==1.2.3' "$report" || fail 'missing version'
  grep -Fq '6% 已确认 2/32 包' "$report" || fail 'used a moving download count instead of resolved packages'
  if grep -Eq '% .*已安装 ' "$report"; then fail 'stale download percentage during installation'; fi
  grep -Eq '等待.*slow' "$report" && grep -q '下载完成 slow' "$report" || fail 'silent download missing'
  if grep 'slow' "$report" | grep -q '%'; then fail 'invented a percentage without a total'; fi
  if grep -Eq 'private-token|https:|leak @' "$report"; then fail 'untrusted output in progress'; fi
  printf 'Checked 1 package in 5ms\n' | bb_runtime_progress '[cached]' 1 >"$report"
  grep -Fq '已检查 1' "$report" || fail 'cache hit missing'
  if grep -q '下载' "$report"; then fail 'cache hit reported a download'; fi
  bb_runtime_run_step '[fixture]' "$dir" deps bash -c 'echo "error: private-token" >&2; exit 42' >"$report" 2>&1 || rc=$?
  [[ "$rc" != 0 ]] && grep -Fq 'rc=42' "$report" || fail 'lost installer failure'
  grep -Fq 'private-token' "$dir/install_deps.log" || fail 'missing stderr in step log'
  if grep -Fq 'private-token' "$report"; then fail 'unfiltered error in terminal'; fi

  # 同一条命令仅对确认的 HTTP/2 中断重试，不为普通 Git 错误或摘要失败重试。
  bb_test_git_attempt() {
    echo "$1" >> "$dir/attempts"
    if [[ $(wc -l < "$dir/attempts") -eq 2 ]]; then return 0; fi
    echo 'cause: Git operation failed'
    echo 'private-token (exit status: 128)'
    echo "$1"
    return 1
  }
  bb_runtime_run_step '[fixture]' "$dir" git bb_test_git_attempt 'curl 92 HTTP/2 stream 5 was not closed cleanly' >"$report" 2>&1
  [[ $(wc -l < "$dir/attempts") -eq 2 ]] && grep -q 'step=git 完成' "$report" ||
    fail 'did not recover from one disconnect'
  if grep -q 'private-token' "$report"; then fail 'retry leaked raw output'; fi
  local error
  for error in 'Authentication failed' 'Hash mismatch' 'unknown revision'; do
    : > "$dir/attempts"
    if bb_runtime_run_step '[fixture]' "$dir" git bb_test_git_attempt "$error" >"$report" 2>&1; then
      fail "retried $error"
    fi
    [[ $(wc -l < "$dir/attempts") -eq 1 ]] || fail "wrong retry count for $error"
  done
  ln -s "$dir/events" "$dir/install_invalid.log"
  if bb_runtime_run_step '[fixture]' "$dir" invalid touch "$dir/unexpected" >"$report" 2>&1; then
    fail 'accepted symlink for raw log'
  fi
  [[ ! -e "$dir/unexpected" ]] || fail 'ran without a usable step log'
)
bb_test_runtime_progress

if [[ ${1:-} == --environment-only ]]; then
  echo "runtime separation and resource guidance tests PASS (fixtures only)"
  exit 0
fi

# Case 1: first runtime updates, second fails; both currents must go back, old service starts.
setup_world complete_restore existing
touch "$(cat "$out/complete_restore/binds/app_root")/runtime/pxdesign/fail-update"
run_update complete_restore
app=$(cat "$out/complete_restore/binds/app_root")
systemd=$(cat "$out/complete_restore/binds/systemd_dir")
rc=$(cat "$out/complete_restore/installer.rc")
[[ "$rc" -eq 1 ]] || fail "complete_restore exit $rc: $(cat "$out/complete_restore/installer.log")"
[[ "$(current_of "$app/runtime/protenix/current")" == old ]] || fail "protenix not restored"
[[ "$(current_of "$app/runtime/pxdesign/current")" == old ]] || fail "pxdesign not restored"
cmp "$out/complete_restore/state/old-binary" "$app/bioBox" || fail "binary changed"
cmp "$out/complete_restore/state/old-unit" "$systemd/bioBox.service" || fail "unit changed"
grep -qx keep-config-sentinel "$app/conf/config.yaml" || fail "config changed during failed update"
if ! grep -Eq '(^|[[:space:]])--user start bioBox.service$' "$out/complete_restore/state/systemctl.log"; then
  fail "old service not started: $(cat "$out/complete_restore/state/systemctl.log")"
fi
grep -q 'runtimes restored' "$out/complete_restore/installer.log" || fail "missing restore message"
bb_test_install_cleanup complete_restore failed

# Case 2: first runtime updates, second fails, rollback of the first also fails; do not start mixed.
setup_world mixed_no_start existing
touch "$(cat "$out/mixed_no_start/binds/app_root")/runtime/pxdesign/fail-update"
touch "$(cat "$out/mixed_no_start/binds/app_root")/runtime/protenix/fail-rollback"
run_update mixed_no_start
app=$(cat "$out/mixed_no_start/binds/app_root")
rc=$(cat "$out/mixed_no_start/installer.rc")
[[ "$rc" -eq 1 ]] || fail "mixed_no_start exit $rc"
[[ "$(current_of "$app/runtime/protenix/current")" == new ]] || fail "expected leftover protenix=new"
[[ "$(current_of "$app/runtime/pxdesign/current")" == old ]] || fail "expected pxdesign=old"
cmp "$out/mixed_no_start/state/old-binary" "$app/bioBox" || fail "binary changed in mixed case"
if grep -Eq '(^|[[:space:]])--user start bioBox.service$' "$out/mixed_no_start/state/systemctl.log"; then
  fail "mixed state started the service"
fi
grep -Fq 'not starting bioBox with a mixed runtime, binary or BUILD_INFO.txt' "$out/mixed_no_start/installer.log" || fail "missing mixed-state message"

# Case 3: clean new install as the regular user (no linger auth).
setup_world clean_install_ok empty
run_install clean_install_ok
rc=$(cat "$out/clean_install_ok/installer.rc")
[[ "$rc" -eq 0 ]] || fail "clean_install_ok exit $rc: $(cat "$out/clean_install_ok/installer.log")"
app_clean=$(cat "$out/clean_install_ok/binds/app_root")
[[ "$app_clean" == *"/home/.bioBox" ]] || fail "expected default user prefix, got $app_clean"
grep -qx new-binary "$app_clean/bioBox" || fail "clean_install_ok did not install bioBox"
assert_user_unit "$(cat "$out/clean_install_ok/binds/systemd_dir")/bioBox.service" "/home/fixture/.bioBox"
bb_test_install_cleanup clean_install_ok success
[[ ! -f "$app_clean/conf/config.yaml" ]] || fail "clean install must not copy config.yaml; program should generate it"
grep -Fq '资源状态尚未确认' "$out/clean_install_ok/installer.log" || fail "missing config was treated as a known status"
[[ -d "$app_clean/data" ]] || fail "clean install should create data/"
[[ -f "$app_clean/example_datas/README.md" ]] || fail "clean install should install example_datas"
if grep -q enable-linger "$out/clean_install_ok/state/loginctl.log" 2>/dev/null; then
  fail "user install must not enable-linger without authorization"
fi
[[ ! -f "$(cat "$out/clean_install_ok/binds/sys_systemd")/bioBox.service" ]] || fail "must not write /etc/systemd/system/bioBox.service"
grep -q '开机未登录自启不是用户级单元的默认能力' "$out/clean_install_ok/installer.log" || fail "clean install must explain boot autostart is not default"
if ! grep -Eq '(^|[[:space:]])--user start bioBox.service$' "$out/clean_install_ok/state/systemctl.log"; then
  fail "clean_install_ok did not start user unit"
fi

# Case 4: self-update as the user succeeds, does not touch config/env, no linger/sudo.
setup_world biobox_self_update_ok existing
run_update biobox_self_update_ok
app_upd=$(cat "$out/biobox_self_update_ok/binds/app_root")
rc=$(cat "$out/biobox_self_update_ok/installer.rc")
[[ "$rc" -eq 0 ]] || fail "biobox_self_update_ok exit $rc: $(cat "$out/biobox_self_update_ok/installer.log")"
grep -qx new-binary "$app_upd/bioBox" || fail "biobox_self_update_ok did not update bioBox"
assert_user_unit "$(cat "$out/biobox_self_update_ok/binds/systemd_dir")/bioBox.service" "/home/fixture/.bioBox"
bb_test_install_cleanup biobox_self_update_ok success
grep -Fq '用户级服务 bioBox.service 正在运行' "$out/biobox_self_update_ok/installer.log" || fail "service state missing after update"
for suite in protenix pxdesign; do
  grep -Fq "$suite 运行环境已安装" "$out/biobox_self_update_ok/installer.log" || fail "$suite environment missing after update"
done
for set_id in protenix.v1 pxdesign.preview; do
  grep -Fq "$set_id  资源校验通过" "$out/biobox_self_update_ok/installer.log" || fail "$set_id status missing after update"
done
if grep -Eq '查看详情|资源检查失败|无需再次安装或更新|选择 2 更新' "$out/biobox_self_update_ok/installer.log"; then
  fail "ready resources prompted corrective action"
fi
grep -qx keep-config-sentinel "$app_upd/conf/config.yaml" || fail "update must not touch config.yaml"
grep -qx keep-protenix-env "$app_upd/runtime/protenix/conf/protenix.env" || fail "update must not overwrite protenix.env"
grep -qx 'sqlite-biobox-sentinel' "$app_upd/data/bioBox.db" || fail "biobox_self_update_ok modified bioBox.db"
if grep -Eq 'enable-linger|disable-linger' "$out/biobox_self_update_ok/state/loginctl.log" 2>/dev/null; then
  fail "update must not change linger"
fi

# Case 5: legacy /bb_service directory blocks install with zero side effects.
setup_world legacy_dir_blocks_install empty
legacy_dir="$out/legacy_dir_blocks_install/legacy_bb_service"
mkdir -p "$legacy_dir/data"
printf 'legacy-db\n' > "$legacy_dir/data/bb_service.db"
extra_cmd_prefix=""
run_installer legacy_dir_blocks_install '1\n' "--bind $legacy_dir /bb_service"
rc=$(cat "$out/legacy_dir_blocks_install/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_dir_blocks_install unexpectedly succeeded"
grep -q '/bb_service' "$out/legacy_dir_blocks_install/installer.log" || fail "legacy_dir_blocks_install missing /bb_service in error"
grep -qx 'legacy-db' "$legacy_dir/data/bb_service.db" || fail "legacy DB modified"
assert_no_side_effects legacy_dir_blocks_install

# Case 6: legacy /bb_service directory blocks update with zero side effects.
setup_world legacy_dir_blocks_update existing
legacy_dir_u="$out/legacy_dir_blocks_update/legacy_bb_service"
mkdir -p "$legacy_dir_u"
run_update legacy_dir_blocks_update "--bind $legacy_dir_u /bb_service"
rc=$(cat "$out/legacy_dir_blocks_update/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_dir_blocks_update unexpectedly succeeded"
cmp "$out/legacy_dir_blocks_update/state/old-binary" "$(cat "$out/legacy_dir_blocks_update/binds/app_root")/bioBox" || fail "bioBox changed despite legacy dir"
assert_no_side_effects legacy_dir_blocks_update

# Case 7: legacy /bb_service dangling symlink blocks install with zero side effects.
setup_world legacy_dir_symlink_blocks empty
extra_cmd_prefix='ln -s /nonexistent/old_bb_service /bb_service;'
run_installer legacy_dir_symlink_blocks '1\n'
rc=$(cat "$out/legacy_dir_symlink_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_dir_symlink_blocks unexpectedly succeeded"
grep -q '/bb_service' "$out/legacy_dir_symlink_blocks/installer.log" || fail "legacy_dir_symlink_blocks missing /bb_service"
assert_no_side_effects legacy_dir_symlink_blocks

# Case 8: legacy bb_service.service active blocks update with zero side effects.
setup_world legacy_unit_active_blocks existing
printf 'LoadState=loaded\nActiveState=active\nUnitFileState=enabled\n' > "$out/legacy_unit_active_blocks/state/bb_service.show.out"
touch "$out/legacy_unit_active_blocks/state/bb_service.active"
run_update legacy_unit_active_blocks
rc=$(cat "$out/legacy_unit_active_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_unit_active_blocks unexpectedly succeeded"
assert_no_side_effects legacy_unit_active_blocks

# Case 9: legacy bb_service.service inactive leftover unit file blocks install.
setup_world legacy_unit_inactive_file_blocks empty
printf 'legacy-unit\n' > "$out/legacy_unit_inactive_file_blocks/root/etc/systemd/system/bb_service.service"
printf 'LoadState=loaded\nActiveState=inactive\nUnitFileState=disabled\n' > "$out/legacy_unit_inactive_file_blocks/state/bb_service.show.out"
run_install legacy_unit_inactive_file_blocks
rc=$(cat "$out/legacy_unit_inactive_file_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_unit_inactive_file_blocks unexpectedly succeeded"
grep -q 'bb_service.service' "$out/legacy_unit_inactive_file_blocks/installer.log" || fail "missing bb_service.service in error"
assert_no_side_effects legacy_unit_inactive_file_blocks

# Case 10: legacy bb_service.service dangling symlink (even if systemctl show says not-found) blocks install.
setup_world legacy_unit_symlink_blocks empty
ln -s /bb_service/bb_service.service "$out/legacy_unit_symlink_blocks/root/etc/systemd/system/bb_service.service"
run_install legacy_unit_symlink_blocks
rc=$(cat "$out/legacy_unit_symlink_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_unit_symlink_blocks unexpectedly succeeded"
grep -q 'bb_service.service' "$out/legacy_unit_symlink_blocks/installer.log" || fail "missing bb_service.service symlink error"
assert_no_side_effects legacy_unit_symlink_blocks

# Case 11: legacy bb_service.service masked in systemd (no /etc unit file) blocks update.
setup_world legacy_unit_masked_systemctl_blocks existing
printf 'LoadState=masked\nActiveState=inactive\nUnitFileState=masked\n' > "$out/legacy_unit_masked_systemctl_blocks/state/bb_service.show.out"
run_update legacy_unit_masked_systemctl_blocks
rc=$(cat "$out/legacy_unit_masked_systemctl_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_unit_masked_systemctl_blocks unexpectedly succeeded"
grep -q 'bb_service.service' "$out/legacy_unit_masked_systemctl_blocks/installer.log" || fail "missing masked unit error"
assert_no_side_effects legacy_unit_masked_systemctl_blocks

# Case 12: known legacy DB under the user prefix blocks update without touching DB.
setup_world legacy_known_db_biobox_dir_blocks existing
app12=$(cat "$out/legacy_known_db_biobox_dir_blocks/binds/app_root")
printf 'legacy-sqlite-bytes\n' > "$app12/data/bb_service.db"
run_update legacy_known_db_biobox_dir_blocks
rc=$(cat "$out/legacy_known_db_biobox_dir_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_known_db_biobox_dir_blocks unexpectedly succeeded"
grep -q 'bb_service.db' "$out/legacy_known_db_biobox_dir_blocks/installer.log" || fail "missing bb_service.db in error"
grep -qx 'legacy-sqlite-bytes' "$app12/data/bb_service.db" || fail "legacy DB modified"
assert_no_side_effects legacy_known_db_biobox_dir_blocks

# Case 13: existing config pointing to legacy protenix_service.db blocks install.
setup_world legacy_known_db_config_ref_blocks existing
app13=$(cat "$out/legacy_known_db_config_ref_blocks/binds/app_root")
printf 'storage_cfg:\n  storage_sqlite:\n    path: "./data/protenix_service.db"\n' > "$app13/conf/config.yaml"
run_install legacy_known_db_config_ref_blocks
rc=$(cat "$out/legacy_known_db_config_ref_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "legacy_known_db_config_ref_blocks unexpectedly succeeded"
grep -q 'config.yaml' "$out/legacy_known_db_config_ref_blocks/installer.log" || fail "missing legacy config.yaml ref in error"
assert_no_side_effects legacy_known_db_config_ref_blocks

# Case 14: missing systemctl binary must fail closed (cannot assume bb_service absent).
setup_world missing_systemctl_blocks empty
rm -f "$out/missing_systemctl_blocks/bin/systemctl"
run_install missing_systemctl_blocks
rc=$(cat "$out/missing_systemctl_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "missing_systemctl_blocks unexpectedly succeeded"
grep -qi 'systemctl' "$out/missing_systemctl_blocks/installer.log" || fail "missing systemctl failure explanation"
assert_no_side_effects missing_systemctl_blocks

# Case 15: unreadable/non-zero systemctl show must fail closed (cannot assume absent).
setup_world unknown_systemctl_state_blocks existing
printf '1\n' > "$out/unknown_systemctl_state_blocks/state/bb_service.show.rc"
printf 'System has not been booted with systemd as init system\n' > "$out/unknown_systemctl_state_blocks/state/bb_service.show.out"
run_update unknown_systemctl_state_blocks
rc=$(cat "$out/unknown_systemctl_state_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "unknown_systemctl_state_blocks unexpectedly succeeded"
grep -qi 'systemctl' "$out/unknown_systemctl_state_blocks/installer.log" || fail "missing systemctl show error explanation"
assert_no_side_effects unknown_systemctl_state_blocks

# Case 16: systemctl show exits 0 with empty output must fail closed (cannot assume absent).
setup_world empty_systemctl_output_blocks empty
: > "$out/empty_systemctl_output_blocks/state/bb_service.show.out"
run_install empty_systemctl_output_blocks
rc=$(cat "$out/empty_systemctl_output_blocks/installer.rc")
[[ "$rc" -ne 0 ]] || fail "empty_systemctl_output_blocks unexpectedly succeeded"
grep -qi 'systemctl' "$out/empty_systemctl_output_blocks/installer.log" || fail "missing empty systemctl show explanation"
assert_no_side_effects empty_systemctl_output_blocks

# Case 17: pure root without SUDO_USER is refused.
setup_world refuse_pure_root empty
extra_cmd_prefix=""
run_installer refuse_pure_root '1\n' "" root
rc=$(cat "$out/refuse_pure_root/installer.rc")
[[ "$rc" -ne 0 ]] || fail "refuse_pure_root unexpectedly succeeded"
grep -qi 'refusing to run as root' "$out/refuse_pure_root/installer.log" || fail "missing root refusal message"
app17=$(cat "$out/refuse_pure_root/binds/app_root")
[[ ! -e "$app17/bioBox" ]] || fail "pure root install wrote a binary"
if grep -q enable-linger "$out/refuse_pure_root/state/loginctl.log" 2>/dev/null; then
  fail "pure root must not enable linger"
fi

# Case 18: install on a stopped instance takes the update path after a single confirmation.
setup_world install_to_update existing
run_installer install_to_update '1\nyes\n' "" sudo
rc=$(cat "$out/install_to_update/installer.rc")
[[ "$rc" -eq 0 ]] || fail "install_to_update exit $rc: $(cat "$out/install_to_update/installer.log")"
app18=$(cat "$out/install_to_update/binds/app_root")
grep -qx new-binary "$app18/bioBox" || fail "install did not switch to update"
grep -qx keep-config-sentinel "$app18/conf/config.yaml" || fail "update overwrote config.yaml"
grep -qx keep-protenix-env "$app18/runtime/protenix/conf/protenix.env" || fail "update overwrote protenix.env"
grep -qx keep-pxdesign-env "$app18/runtime/pxdesign/conf/pxdesign.env" || fail "update overwrote pxdesign.env"
ls "$app18/conf"/config.yaml.bak_* >/dev/null 2>&1 && fail "update must not backup-and-replace config.yaml"
grep -q 'v0.0.13' "$out/install_to_update/installer.log" || fail "current version missing"
grep -qx -- '--user restart bioBox.service' "$out/install_to_update/state/systemctl.log" || fail "not an update"
[[ ! -e "$out/install_to_update/state/linger" ]] || fail "install to update enabled linger"
bb_test_install_cleanup install_to_update success

# Case 19: sudo install with SUDO_USER enables linger, writes user unit under that user, not /etc/systemd/system, not User=root.
setup_world sudo_install_linger empty
run_install sudo_install_linger "" sudo
rc=$(cat "$out/sudo_install_linger/installer.rc")
[[ "$rc" -eq 0 ]] || fail "sudo_install_linger exit $rc: $(cat "$out/sudo_install_linger/installer.log")"
app19=$(cat "$out/sudo_install_linger/binds/app_root")
grep -qx new-binary "$app19/bioBox" || fail "sudo install did not write binary to user prefix"
[[ -O "$app19/bioBox" && -G "$app19/bioBox" ]] || fail "installed binary owner is not the fixture user"
assert_user_unit "$(cat "$out/sudo_install_linger/binds/systemd_dir")/bioBox.service" "/home/fixture/.bioBox"
[[ "$app19" == *"/home/.bioBox" ]] || fail "sudo install must use the regular user's ~/.bioBox, got $app19"
[[ ! -f "$(cat "$out/sudo_install_linger/binds/sys_systemd")/bioBox.service" ]] || fail "sudo install must not write /etc/systemd/system/bioBox.service"
# bwrap tmpfs / means a mistaken /root prefix would not appear under the bound fixture home.
[[ "$app19" != *"/root/"* ]] || fail "sudo install must not place the app under /root: $app19"
grep -Eq 'enable-linger([[:space:]]+fixture)?$' "$out/sudo_install_linger/state/loginctl.log" || fail "sudo install should enable-linger fixture: $(cat "$out/sudo_install_linger/state/loginctl.log")"
grep -q '开启 lingering' "$out/sudo_install_linger/installer.log" || fail "sudo install should report linger enabled"
grep -qx 'as_user=fixture' "$out/sudo_install_linger/state/runuser.log" || fail "runtime/venv must be run as the regular user, not root"
[[ ! -f "$app19/conf/config.yaml" ]] || fail "sudo install must not copy config.yaml"

# Case 20: update under sudo still does not change linger or config.
setup_world sudo_update_no_linger existing
run_update sudo_update_no_linger "" sudo
rc=$(cat "$out/sudo_update_no_linger/installer.rc")
[[ "$rc" -eq 0 ]] || fail "sudo_update_no_linger exit $rc: $(cat "$out/sudo_update_no_linger/installer.log")"
app20=$(cat "$out/sudo_update_no_linger/binds/app_root")
grep -qx keep-config-sentinel "$app20/conf/config.yaml" || fail "sudo update touched config"
if grep -Eq 'enable-linger|disable-linger' "$out/sudo_update_no_linger/state/loginctl.log" 2>/dev/null; then
  fail "update must not sudo-change linger"
fi
grep -q '不需要 root' "$out/sudo_update_no_linger/installer.log" || fail "sudo update should say root is not required"

# Case 21: uninstall without boot auth leaves linger and says it is not fully cleared.
setup_world uninstall_leaves_linger existing
touch "$out/uninstall_leaves_linger/state/linger"
run_uninstall uninstall_leaves_linger
rc=$(cat "$out/uninstall_leaves_linger/installer.rc")
[[ "$rc" -eq 0 ]] || fail "uninstall_leaves_linger exit $rc: $(cat "$out/uninstall_leaves_linger/installer.log")"
app21=$(cat "$out/uninstall_leaves_linger/binds/app_root")
[[ ! -e "$app21" ]] || fail "uninstall did not remove APP_DIR"
bb_test_install_cleanup uninstall_leaves_linger success
[[ ! -f "$(cat "$out/uninstall_leaves_linger/binds/systemd_dir")/bioBox.service" ]] || fail "uninstall did not remove user unit"
[[ -f "$out/uninstall_leaves_linger/state/linger" ]] || fail "uninstall without auth must not disable linger"
grep -q '说成开机自启已完全清除' "$out/uninstall_leaves_linger/installer.log" || fail "uninstall should warn that leftover linger is not a full autostart clear"
if grep -qE '开机自启已完全清除' "$out/uninstall_leaves_linger/installer.log" && ! grep -q '说成开机自启已完全清除' "$out/uninstall_leaves_linger/installer.log"; then
  fail "must not claim boot autostart was fully cleared"
fi
if grep -q disable-linger "$out/uninstall_leaves_linger/state/loginctl.log" 2>/dev/null; then
  fail "uninstall without auth must not disable-linger"
fi

# Case 22: uninstall with sudo/SUDO_USER may disable-linger (explicit auth).
setup_world uninstall_clears_linger existing
touch "$out/uninstall_clears_linger/state/linger"
run_uninstall uninstall_clears_linger "" sudo
rc=$(cat "$out/uninstall_clears_linger/installer.rc")
[[ "$rc" -eq 0 ]] || fail "uninstall_clears_linger exit $rc: $(cat "$out/uninstall_clears_linger/installer.log")"
[[ ! -f "$out/uninstall_clears_linger/state/linger" ]] || fail "authorized uninstall should disable linger"
grep -q 'disable-linger' "$out/uninstall_clears_linger/state/loginctl.log" || fail "authorized uninstall should call disable-linger"
grep -q '关闭 lingering' "$out/uninstall_clears_linger/installer.log" || fail "authorized uninstall should report linger disabled"

# Case 23: pack writer emits relative-path list and notes; configs are not listed.
gen_root="$out/write_update_materials"
rm -rf "$gen_root"
mkdir -p "$gen_root/example_datas" "$gen_root/conf" "$gen_root/data"
printf 'bin\n' > "$gen_root/bioBox"
chmod a+x "$gen_root/bioBox"
printf '[Unit]\nDescription=fixture\n' > "$gen_root/bioBox.service"
printf 'readme\n' > "$gen_root/example_datas/README.md"
printf 'index\n' > "$gen_root/example_datas/INDEX.md"
printf 'call\n' > "$gen_root/example_datas/bbcall.sh"
printf 'version=0\ncommit=abc\n' > "$gen_root/BUILD_INFO.txt"
printf 'DO-NOT-LIST\n' > "$gen_root/conf/config.yaml"
printf 'weight\n' > "$gen_root/data/weights.bin"
cp -f example_files/install_bioBox.sh "$gen_root/install_bioBox.sh"
cp -f scripts/check_host_env.sh scripts/prepare_runtime_tools.sh "$gen_root/"
bash "$repo/scripts/write_update_materials.sh" "$gen_root"
[[ -s "$gen_root/UPDATE_LIST.txt" ]] || fail "writer did not create UPDATE_LIST.txt"
[[ -s "$gen_root/UPDATE_NOTES.txt" ]] || fail "writer did not create UPDATE_NOTES.txt"
grep -qx 'bioBox' "$gen_root/UPDATE_LIST.txt" || fail "list missing binary path bioBox"
grep -qx 'BUILD_INFO.txt' "$gen_root/UPDATE_LIST.txt" || fail "list missing BUILD_INFO.txt"
grep -qx 'bioBox.service' "$gen_root/UPDATE_LIST.txt" || fail "list missing bioBox.service"
grep -qx 'example_datas/' "$gen_root/UPDATE_LIST.txt" || fail "list missing example_datas/ directory"
grep -qx 'example_datas/INDEX.md' "$gen_root/UPDATE_LIST.txt" || fail "list missing example index"
grep -qx 'example_datas/README.md' "$gen_root/UPDATE_LIST.txt" || fail "list missing example_datas/README.md"
grep -qx 'example_datas/bbcall.sh' "$gen_root/UPDATE_LIST.txt" || fail "list missing example_datas/bbcall.sh"
if grep -E 'conf/|config.yaml|data/|install_bioBox.sh|check_host_env.sh|prepare_runtime_tools.sh' "$gen_root/UPDATE_LIST.txt" | grep -v '^#'; then
  fail "list must not include config, data, or installer scripts"
fi
grep -q '相对本目录' "$gen_root/UPDATE_LIST.txt" || fail "list must state paths are relative"
grep -q 'conf/config.yaml' "$gen_root/UPDATE_NOTES.txt" || fail "notes must mention conf/config.yaml"
grep -q '绝不覆盖现网配置' "$gen_root/UPDATE_NOTES.txt" || fail "notes must say production config is not overwritten"
grep -q '必定更新' "$gen_root/UPDATE_NOTES.txt" || fail "notes must say the binary is always updated"
grep -q 'install_bioBox.sh' "$gen_root/UPDATE_NOTES.txt" || fail "notes must name install_bioBox.sh as the upgrade entry"
grep -q '手动' "$gen_root/UPDATE_NOTES.txt" || fail "notes must say config changes are manual"

# Case 24: update follows the list; unlisted package files are not installed; extra prefix files stay.
setup_world update_follows_list existing
app_list=$(cat "$out/update_follows_list/binds/app_root")
pkg_list=$(cat "$out/update_follows_list/binds/pkg")
printf 'keep-extra-sentinel\n' > "$app_list/keep-extra.txt"
mkdir -p "$app_list/example_datas" "$app_list/example_test" "$pkg_list/conf"
printf 'legacy\n' > "$app_list/example_test/owner-note"
printf 'example_test/\n' >> "$pkg_list/UPDATE_LIST.txt"
printf 'old-example\n' > "$app_list/example_datas/README.md"
printf 'local\n' > "$app_list/example_datas/owner-note"
printf 'not-in-list\n' > "$pkg_list/not_in_list.txt"
printf 'package-config-should-not-apply\n' > "$pkg_list/conf/config.yaml"
# leftover listed-but-protected path must be skipped
printf 'conf/config.yaml\n' >> "$pkg_list/UPDATE_LIST.txt"
run_update update_follows_list
rc=$(cat "$out/update_follows_list/installer.rc")
[[ "$rc" -eq 0 ]] || fail "update_follows_list exit $rc: $(cat "$out/update_follows_list/installer.log")"
grep -qx new-binary "$app_list/bioBox" || fail "update_follows_list did not update bioBox"
grep -qx keep-config-sentinel "$app_list/conf/config.yaml" || fail "update must not overwrite config.yaml even if listed"
grep -qx keep-protenix-env "$app_list/runtime/protenix/conf/protenix.env" || fail "update must not overwrite protenix.env"
grep -qx keep-extra-sentinel "$app_list/keep-extra.txt" || fail "update must not delete unlisted prefix files"
[[ ! -e "$app_list/not_in_list.txt" ]] || fail "update installed a file that was not in the list"
grep -qx example-asset "$app_list/example_datas/README.md" || fail "update_follows_list did not refresh example_datas"
[[ -x "$app_list/example_datas/bbcall.sh" ]] || fail "update removed bbcall executable bit"
grep -qx legacy "$app_list/example_test/owner-note" || fail "update removed legacy example_test file"
grep -qx example-index "$app_list/example_datas/INDEX.md" || fail "update did not deliver example index"
grep -qx local "$app_list/example_datas/owner-note" || fail "update removed unlisted local file"
grep -qx 'version=fixture' "$app_list/BUILD_INFO.txt" || fail "update_follows_list did not install BUILD_INFO.txt"
grep -q 'skip protected config path' "$out/update_follows_list/installer.log" || fail "update should skip a listed config path"
grep -q '已按 UPDATE_LIST.txt 更新必要文件' "$out/update_follows_list/installer.log" || fail "update should report list-based apply"

# Case 25: missing list is rejected before stopping the old service.
setup_world update_missing_list_restores existing
app_miss=$(cat "$out/update_missing_list_restores/binds/app_root")
pkg_miss=$(cat "$out/update_missing_list_restores/binds/pkg")
rm -f "$pkg_miss/UPDATE_LIST.txt"
run_update update_missing_list_restores
rc=$(cat "$out/update_missing_list_restores/installer.rc")
[[ "$rc" -ne 0 ]] || fail "update_missing_list_restores unexpectedly succeeded"
cmp "$out/update_missing_list_restores/state/old-binary" "$app_miss/bioBox" || fail "missing list must restore previous binary"
grep -qx keep-config-sentinel "$app_miss/conf/config.yaml" || fail "missing list path must not touch config"
grep -q 'UPDATE_LIST.txt' "$out/update_missing_list_restores/installer.log" || fail "missing list should be reported"
assert_no_side_effects update_missing_list_restores
bb_test_install_cleanup update_missing_list_restores failed

# A declined confirmation or a read-only query must leave the complete package intact.
for world in install_no update_no uninstall_no update_empty install_eof status_stopped status_sudo; do
  setup_world "$world" existing
  role=user
  case "$world" in
    install_no) input='1\nno\n' ;;
    update_no) input='2\nno\n' ;;
    uninstall_no) input='3\nno\n' ;;
    update_empty) input='2\n\n' ;;
    install_eof) input='1\n' ;;
    status_stopped) input='5\n' ;;
    status_sudo) input='5\n'; role=sudo ;;
  esac
  run_installer "$world" "$input" "" "$role"
  if [[ $world != status_* ]]; then
    grep -q '已取消' "$out/$world/installer.log" || fail "$world did not confirm cancellation"
  fi
  cmp "$out/$world/state/old-binary" "$out/$world/home/.bioBox/bioBox" || fail "$world changed binary"
  assert_no_side_effects "$world"
  bb_test_install_cleanup "$world" retained
done
grep -q '已安装' "$out/status_stopped/installer.log" || fail "stopped service was not recognized"
grep -q 'systemctl --user status bioBox' "$out/status_stopped/installer.log" || fail "user status command missing"
grep -q 'systemctl --machine=fixture@.host --user status bioBox' "$out/status_sudo/installer.log" || fail "cross-user status missing"

for world in update_absent missing_binary missing_unit wrong_prefix; do
  input='2\nyes\n'
  if [[ "$world" == update_absent ]]; then
    setup_world "$world" empty
  else
    setup_world "$world" existing
    case "$world" in
      missing_binary) rm "$out/$world/home/.bioBox/bioBox" ;;
      missing_unit) rm "$out/$world/home/.config/systemd/user/bioBox.service"; input='1\nyes\n' ;;
      wrong_prefix) echo 'ExecStart=/elsewhere/bioBox' > "$out/$world/home/.config/systemd/user/bioBox.service" ;;
    esac
  fi
  run_installer "$world" "$input"
  [[ $(cat "$out/$world/installer.rc") != 0 ]] || fail "$world was accepted"
  assert_no_side_effects "$world"
  bb_test_install_cleanup "$world" retained
done

for world in fail-restart fail-reload-once fail-copy; do
  setup_world "$world" existing
  root="$out/$world"
  if [[ $world == fail-copy ]]; then
    rm "$root/pkg/bioBox/example_datas/README.md"
  else
    touch "$root/state/$world"
  fi
  run_installer "$world" '1\nyes\n'
  [[ $(cat "$root/installer.rc") == 1 ]] || fail "$world not reported"
  cmp "$root/state/old-binary" "$root/home/.bioBox/bioBox" || fail "old binary not restored"
  cmp "$root/state/old-unit" "$root/home/.config/systemd/user/bioBox.service" || fail "old unit not restored"
  grep -qx 'version=v0.0.13' "$root/home/.bioBox/BUILD_INFO.txt" || fail "$world did not restore BUILD_INFO.txt"
  for suite in protenix pxdesign; do
    [[ $(current_of "$root/home/.bioBox/runtime/$suite/current") == old ]] || fail "$world left $suite updated"
  done
  grep -qx -- '--user start bioBox.service' "$root/state/systemctl.log" || fail "$world did not restart previous service"
  bb_test_install_cleanup "$world" failed
done

setup_world resource_pending empty
app="$out/resource_pending/home/.bioBox"
mkdir -p "$app/runtime/protenix" "$app/conf"
touch "$app/runtime/protenix/not-ready"
echo preset > "$app/conf/config.yaml"
run_install resource_pending
[[ $(cat "$out/resource_pending/installer.rc") == 10 ]] || fail "pending resources not reported"
log="$out/resource_pending/installer.log"
[[ ! -L "$app/runtime/protenix/current" ]] || fail "legacy interruption switched the environment"
grep -Fq '用户级服务 bioBox.service 正在运行' "$log" || fail "legacy interruption hid the service state"
grep -Fq 'protenix 运行环境未安装完成（旧套件退出码 10）' "$log" || fail "legacy interruption not identified"
[[ $(grep -c ' status protenix\.v1$' "$log") == 1 ]] || fail "expected one status command for the pending suite"
if grep -Eq ' prepare protenix|download_enabled' "$log"; then fail "legacy status guessed preparation policy"; fi
grep -Fq '仅在允许准备时由管理员确认' "$log" || fail "legacy status omitted confirmation requirement"
grep -q '选择 2 更新' "$log" || fail "pending resources did not explain the runtime continuation"
if grep -Eq ' status pxdesign\.preview|PXDesign 补丁|无需再次安装或更新|--confirm|confirmation_token' "$log"; then
  fail "pending summary included another suite or download confirmation"
fi
grep -qx preset "$app/conf/config.yaml" || fail "preconfigured file changed"
bb_test_install_cleanup resource_pending retained

for world in resource_missing resource_check_error; do
  setup_world "$world" existing
  app="$out/$world/home/.bioBox"
  case "$world" in
    resource_missing) touch "$app/protenix.v1.missing" ;;
    resource_check_error) touch "$app/protenix.v1.check-error" ;;
  esac
  run_update "$world"
  log="$out/$world/installer.log"
  [[ $(cat "$out/$world/installer.rc") == 0 ]] || fail "$world broke the update"
  grep -Fq '用户级服务 bioBox.service 正在运行' "$log" || fail "$world lost service state"
  grep -Fq 'systemctl --user status bioBox --no-pager' "$log" || fail "missing stand-alone service check"
  grep -Fq 'pxdesign 运行环境已安装' "$log" || fail "unaffected environment missing"
  grep -Fq 'pxdesign.preview  资源校验通过' "$log" || fail "unaffected suite not checked"
  [[ $(grep -c ' status protenix\.v1$' "$log") == 1 ]] || fail "$world missing status command"
  if [[ "$world" == resource_missing ]]; then
    grep -Fq 'protenix.v1  暂不可用' "$log" || fail "missing resource impact absent"
    grep -Fq '无需再次安装或更新' "$log" || fail "missing files should only require a status refresh"
    grep -Fq '仅资源文件变化时刷新复查' "$log" || fail "local file recheck not explained"
    grep -Fq '重启对应的用户服务后再复查' "$log" || fail "missing config reload guidance"
    if grep -Fq '资源检查失败' "$log"; then fail "missing files reported as failed check"; fi
  else
    grep -Fq 'protenix.v1 资源检查失败（退出码 1）' "$log" || fail "check failure not identified"
    if grep -Fq '无需再次安装或更新' "$log"; then fail "check failure reported as missing files"; fi
  fi
  if grep -Eq '选择 2 更新|请用菜单 5| status pxdesign\.preview|--confirm|confirmation_token' "$log"; then
    fail "$world gave misleading follow-up instructions"
  fi
  grep -qx keep-config-sentinel "$app/conf/config.yaml" || fail "$world changed the config"
  [[ "$(current_of "$app/runtime/protenix/current")" == new ]] || fail "environment discarded"
  bb_test_install_cleanup "$world" success
done

total_cases=$((42 + ${#bb_rollback_cases[@]} + ${#bb_update_history_cases[@]}))
{
  echo "fixture_only=true"
  echo "host_root_install=false"
  echo "cases_passed=$total_cases"
} > "$out/result.txt"

echo "instance install/update legacy-preflight, config, linger, resource guidance, and restore fixtures PASS ($total_cases cases)"
cat "$out/result.txt"
