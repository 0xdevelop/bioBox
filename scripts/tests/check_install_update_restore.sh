#!/bin/bash

set -euo pipefail
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
out="${TEST_OUT:-${repo}/tmp/install-update-restore-fixture}"
rm -rf "$out"
mkdir -p "$out"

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
case "$cmd" in
  install)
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
    cur=$(current_of)
    ln -sfn "releases/${prev}" "$prefix/current"
    if [[ -n "$cur" ]]; then
      ln -sfn "releases/${cur}" "$prefix/previous"
    fi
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
STUB
  chmod a+x "$dest"
}

write_systemctl_stub() {
  local dest=$1
  cat > "$dest" <<'CTL'
#!/bin/bash
set -euo pipefail
printf '%s\n' "$*" >> /fixture-state/systemctl.log
args=("$@")
if [[ "${1:-}" == "--user" ]]; then
  shift
fi
if [[ "${1:-}" == "show" ]]; then
  unit="${@: -1}"
  if [[ "$unit" == "bb_service.service" ]]; then
    if [[ -f /fixture-state/bb_service.show.rc ]]; then
      rc=$(cat /fixture-state/bb_service.show.rc)
      if [[ -f /fixture-state/bb_service.show.out ]]; then
        cat /fixture-state/bb_service.show.out
      fi
      exit "$rc"
    fi
    if [[ -f /fixture-state/bb_service.show.out ]]; then
      cat /fixture-state/bb_service.show.out
      exit 0
    fi
    printf 'LoadState=not-found\nActiveState=inactive\nUnitFileState=\n'
    exit 0
  fi
  printf 'LoadState=loaded\nActiveState=active\nUnitFileState=enabled\n'
  exit 0
fi
if [[ "${1:-}" == "restart" && -f /fixture-state/fail-restart ]]; then
  exit 1
fi
if [[ "${1:-}" == "is-active" ]]; then
  unit="${@: -1}"
  if [[ "$unit" == "bb_service.service" ]]; then
    if [[ -f /fixture-state/bb_service.active ]]; then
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
printf '%s\n' "$*" >> /fixture-state/loginctl.log
if [[ "${1:-}" == "show-user" ]]; then
  if [[ -f /fixture-state/linger ]]; then
    echo "yes"
  else
    echo "no"
  fi
  exit 0
fi
if [[ "${1:-}" == "enable-linger" ]]; then
  echo "${2:-}" > /fixture-state/linger
  exit 0
fi
if [[ "${1:-}" == "disable-linger" ]]; then
  rm -f /fixture-state/linger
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
printf '%s\n' "$*" >> /fixture-state/runuser.log
# runuser -u user -- cmd...
if [[ "${1:-}" == "-u" ]]; then
  shift
  user=$1
  shift
  if [[ "${1:-}" == "--" ]]; then
    shift
  fi
  echo "as_user=$user" >> /fixture-state/runuser.log
  exec "$@"
fi
exec "$@"
CTL
  chmod a+x "$dest"
}

setup_world() {
  local world=$1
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
    printf 'old-binary\n' > "$app_root/bioBox"
    chmod a+x "$app_root/bioBox"
    printf 'old-unit\n' > "$systemd_user/bioBox.service"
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
  printf 'new-binary\n' > "$pkg/bioBox"
  chmod a+x "$pkg/bioBox"
  cp -f example_files/bioBox.service "$pkg/bioBox.service"
  mkdir -p "$pkg/example_datas"
  printf 'example-asset\n' > "$pkg/example_datas/README.md"
  printf 'example-index\n' > "$pkg/example_datas/INDEX.md"
  printf 'example-call\n' > "$pkg/example_datas/bbcall.sh"
  chmod a+x "$pkg/example_datas/bbcall.sh"
  printf 'version=fixture\ncommit=testdummy00\n' > "$pkg/BUILD_INFO.txt"
  cp -f example_files/install_bioBox.sh "$pkg/install_bioBox.sh"
  cp -f scripts/check_host_env.sh scripts/prepare_runtime_tools.sh "$pkg/"
  chmod a+x "$pkg/install_bioBox.sh" "$pkg/check_host_env.sh"
  bash "$repo/scripts/write_update_materials.sh" "$pkg"
  write_runtime_stub "$pkg/runtime/protenix/install_protenix.sh"
  write_runtime_stub "$pkg/runtime/pxdesign/install_pxdesign.sh"
  write_systemctl_stub "$bindir/systemctl"
  write_loginctl_stub "$bindir/loginctl"
  write_runuser_stub "$bindir/runuser"
  cat > "$bindir/uv" <<'UVSTUB'
#!/bin/bash
if [[ "${1:-}" == "--version" ]]; then echo "uv 0.0.0-fixture"; exit 0; fi
if [[ "${1:-}" == "python" && "${2:-}" == "find" && "${3:-}" == "3.14" ]]; then
  echo "/fixture-bin/python3.14"
  exit 0
fi
exit 0
UVSTUB
  chmod a+x "$bindir/uv"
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
  local as_root=${4:-0}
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
    --setenv UV /fixture-bin/uv
    --setenv CUDA_HOME /opt/cuda-13.0
    --setenv TMPDIR /tmp
    --unsetenv TEMP
    --unsetenv TMP
    --ro-bind "$(cat "$out/$world/binds/cuda_home")" /opt/cuda-13.0
  )
  if [[ -d /lib64 ]]; then binds+=(--ro-bind /lib64 /lib64); fi
  if [[ -d /sbin ]]; then binds+=(--ro-bind /sbin /sbin); fi
  if [[ "$as_root" == "1" ]]; then
    binds+=(--uid 0 --gid 0 --setenv SUDO_USER fixture)
  else
    binds+=(--uid 1000 --gid 1000)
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
  run_installer "$world" '2\nyes\n' "${2:-}" "${3:-0}"
}

run_install() {
  local world=$1
  extra_cmd_prefix=""
  run_installer "$world" '1\n' "${2:-}" "${3:-0}"
}

run_uninstall() {
  local world=$1
  extra_cmd_prefix=""
  run_installer "$world" '3\nyes\n' "${2:-}" "${3:-0}"
}

current_of() { basename "$(readlink "$1")"; }

fail() { echo "instance update restore fixture FAILED: $*" >&2; exit 1; }

assert_no_side_effects() {
  local world=$1
  local statedir="$out/$world/state"
  if [[ -f "$statedir/systemctl.log" ]] && grep -Eq '(^|[[:space:]])(--user )?(stop|start|enable|disable|restart|daemon-reload)\b' "$statedir/systemctl.log"; then
    # allow only "show" and "is-active" during blocked preflight; flag mutating commands
    if grep -E '(^|[[:space:]])(--user )?(stop|start|enable|disable|restart|daemon-reload)\b' "$statedir/systemctl.log" >/dev/null; then
      fail "$world unexpectedly mutated systemd: $(cat "$statedir/systemctl.log")"
    fi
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
grep -qx old-binary "$app/bioBox" || fail "binary changed"
grep -qx old-unit "$systemd/bioBox.service" || fail "unit changed"
grep -qx keep-config-sentinel "$app/conf/config.yaml" || fail "config changed during failed update"
if ! grep -Eq '(^|[[:space:]])--user start bioBox.service$' "$out/complete_restore/state/systemctl.log"; then
  fail "old service not started: $(cat "$out/complete_restore/state/systemctl.log")"
fi
grep -q 'runtimes restored' "$out/complete_restore/installer.log" || fail "missing restore message"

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
grep -qx old-binary "$app/bioBox" || fail "binary changed in mixed case"
if grep -Eq '(^|[[:space:]])--user start bioBox.service$' "$out/mixed_no_start/state/systemctl.log"; then
  fail "mixed state started the service"
fi
grep -q 'not starting bioBox with a mixed runtime or binary' "$out/mixed_no_start/installer.log" || fail "missing mixed-state message"

# Case 3: clean new install as the regular user (no linger auth).
setup_world clean_install_ok empty
run_install clean_install_ok
rc=$(cat "$out/clean_install_ok/installer.rc")
[[ "$rc" -eq 0 ]] || fail "clean_install_ok exit $rc: $(cat "$out/clean_install_ok/installer.log")"
app_clean=$(cat "$out/clean_install_ok/binds/app_root")
[[ "$app_clean" == *"/home/.bioBox" ]] || fail "expected default user prefix, got $app_clean"
grep -qx new-binary "$app_clean/bioBox" || fail "clean_install_ok did not install bioBox"
assert_user_unit "$(cat "$out/clean_install_ok/binds/systemd_dir")/bioBox.service" "/home/fixture/.bioBox"
[[ ! -f "$app_clean/conf/config.yaml" ]] || fail "clean install must not copy config.yaml; program should generate it"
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
grep -qx old-binary "$(cat "$out/legacy_dir_blocks_update/binds/app_root")/bioBox" || fail "bioBox changed despite legacy dir"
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
# as_root=1 but we will unset SUDO_USER via a wrapper
extra_cmd_prefix='unset SUDO_USER;'
run_installer refuse_pure_root '1\n' "" 1
rc=$(cat "$out/refuse_pure_root/installer.rc")
[[ "$rc" -ne 0 ]] || fail "refuse_pure_root unexpectedly succeeded"
grep -qi 'refusing to run as root' "$out/refuse_pure_root/installer.log" || fail "missing root refusal message"
app17=$(cat "$out/refuse_pure_root/binds/app_root")
[[ ! -e "$app17/bioBox" ]] || fail "pure root install wrote a binary"
if grep -q enable-linger "$out/refuse_pure_root/state/loginctl.log" 2>/dev/null; then
  fail "pure root must not enable linger"
fi

# Case 18: reinstall preserves existing config and runtime env.
setup_world reinstall_keeps_config existing
run_install reinstall_keeps_config
rc=$(cat "$out/reinstall_keeps_config/installer.rc")
[[ "$rc" -eq 0 ]] || fail "reinstall_keeps_config exit $rc: $(cat "$out/reinstall_keeps_config/installer.log")"
app18=$(cat "$out/reinstall_keeps_config/binds/app_root")
grep -qx new-binary "$app18/bioBox" || fail "reinstall did not replace binary"
grep -qx keep-config-sentinel "$app18/conf/config.yaml" || fail "reinstall overwrote config.yaml"
grep -qx keep-protenix-env "$app18/runtime/protenix/conf/protenix.env" || fail "reinstall overwrote protenix.env"
grep -qx keep-pxdesign-env "$app18/runtime/pxdesign/conf/pxdesign.env" || fail "reinstall overwrote pxdesign.env"
ls "$app18/conf"/config.yaml.bak_* >/dev/null 2>&1 && fail "reinstall must not backup-and-replace config.yaml"

# Case 19: sudo install with SUDO_USER enables linger, writes user unit under that user, not /etc/systemd/system, not User=root.
setup_world sudo_install_linger empty
run_install sudo_install_linger "" 1
rc=$(cat "$out/sudo_install_linger/installer.rc")
[[ "$rc" -eq 0 ]] || fail "sudo_install_linger exit $rc: $(cat "$out/sudo_install_linger/installer.log")"
app19=$(cat "$out/sudo_install_linger/binds/app_root")
grep -qx new-binary "$app19/bioBox" || fail "sudo install did not write binary to user prefix"
assert_user_unit "$(cat "$out/sudo_install_linger/binds/systemd_dir")/bioBox.service" "/home/fixture/.bioBox"
[[ "$app19" == *"/home/.bioBox" ]] || fail "sudo install must use the regular user's ~/.bioBox, got $app19"
[[ ! -f "$(cat "$out/sudo_install_linger/binds/sys_systemd")/bioBox.service" ]] || fail "sudo install must not write /etc/systemd/system/bioBox.service"
# bwrap tmpfs / means a mistaken /root prefix would not appear under the bound fixture home.
[[ "$app19" != *"/root/"* ]] || fail "sudo install must not place the app under /root: $app19"
grep -Eq 'enable-linger([[:space:]]+fixture)?$' "$out/sudo_install_linger/state/loginctl.log" || fail "sudo install should enable-linger fixture: $(cat "$out/sudo_install_linger/state/loginctl.log")"
grep -q '开启 lingering' "$out/sudo_install_linger/installer.log" || fail "sudo install should report linger enabled"
if grep -q 'runuser' "$out/sudo_install_linger/state/runuser.log" 2>/dev/null; then
  grep -q 'as_user=fixture' "$out/sudo_install_linger/state/runuser.log" || fail "runtime/venv must be run as the regular user, not root"
fi
[[ ! -f "$app19/conf/config.yaml" ]] || fail "sudo install must not copy config.yaml"

# Case 20: update under sudo still does not change linger or config.
setup_world sudo_update_no_linger existing
run_update sudo_update_no_linger "" 1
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
run_uninstall uninstall_clears_linger "" 1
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

# Case 25: missing list fails update and restores the previous binary.
setup_world update_missing_list_restores existing
app_miss=$(cat "$out/update_missing_list_restores/binds/app_root")
pkg_miss=$(cat "$out/update_missing_list_restores/binds/pkg")
rm -f "$pkg_miss/UPDATE_LIST.txt"
run_update update_missing_list_restores
rc=$(cat "$out/update_missing_list_restores/installer.rc")
[[ "$rc" -ne 0 ]] || fail "update_missing_list_restores unexpectedly succeeded"
grep -qx old-binary "$app_miss/bioBox" || fail "missing list must restore previous binary"
grep -qx keep-config-sentinel "$app_miss/conf/config.yaml" || fail "missing list path must not touch config"
grep -q 'missing or empty update list' "$out/update_missing_list_restores/installer.log" || fail "missing list should be reported"

{
  echo "fixture_only=true"
  echo "host_root_install=false"
  echo "cases_passed=25"
} > "$out/result.txt"

echo "instance install/update legacy-preflight, config, linger, and restore fixtures PASS (25 cases)"
cat "$out/result.txt"
