#!/bin/bash

set -euo pipefail

APP_UPPER="$(echo "${APP}" | tr 'a-z' 'A-Z')"
PREFIX_VAR="${APP_UPPER}_PREFIX"
PREFIX="${!PREFIX_VAR:-${HOME}/.local/share/${APP}}"
MARKER="${PREFIX}/.installed_by"
TAG="[install_${APP}]"

die() { echo "${TAG} 失败：$*" >&2; exit 1; }
say() { echo "${TAG} $*"; }

info_get() { sed -n "s/^$2=//p" "$1" 2>/dev/null | head -n1; }

pkg_release_id() {
  local bi="${PKG}/BUILD_INFO.txt" v c
  [[ -f "${bi}" ]] || die "发布包缺少 BUILD_INFO.txt：${bi}"
  v="$(info_get "${bi}" version)"
  c="$(info_get "${bi}" commit)"
  [[ -n "${v}" && -n "${c}" ]] || die "BUILD_INFO.txt 缺少 version 或 commit"
  echo "${v}-${c:0:12}${c#"${c%-dirty}"}"
}

link_target_name() { [[ -L "$1" ]] && basename "$(readlink "$1")" || true; }

# 原子切换符号链接
switch_link() {
  local name="$1" target="$2"
  ln -sfn "${target}" "${PREFIX}/.${name}.new"
  mv -T "${PREFIX}/.${name}.new" "${PREFIX}/${name}"
}

write_conf_if_missing() {
  local conf="${PREFIX}/conf/${APP}.env"
  mkdir -p "${PREFIX}/conf"
  if [[ -f "${conf}" ]]; then
    say "保留现有配置 ${conf}"
  else
    sed "s|@PREFIX@|${PREFIX}|g" "${PKG}/conf/${APP}.env" > "${conf}"
    say "写入配置 ${conf}"
  fi
}

# 在 releases/<id> 里准备 venv；失败时删掉这个半成品目录，不碰 current
bb_prepare_runtime_release() {
  local id="$1" rel="${PREFIX}/releases/$1"
  # 和开发环境入口共用环境自检。安装时不启动传输，执行前仍须通过完整资源校验。
  local -x SKIP_WEIGHTS=1
  if [[ -d "${rel}" ]]; then
    [[ "$(link_target_name "${PREFIX}/current")" != "${id}" ]] || die "内部错误：不应重建当前版本 ${id}"
    say "清理旧的同名版本目录 ${rel}"
    rm -rf "${rel}"
  fi
  mkdir -p "${rel}"
  say "准备运行环境 ${id} -> ${rel}"
  local rc=0
  local -a runtime_env=(PREFIX_ROOT= "${PREFIX_VAR}=${rel}" "${APP_UPPER}_ENV_FILE=${PREFIX}/conf/${APP}.env")
  if [[ "$APP" == pxdesign ]]; then
    runtime_env+=("PXDESIGN_DATA=${PREFIX}/data")
  fi
  env "${runtime_env[@]}" bash "${PKG}/scripts/prepare_runtime_${APP}.sh" || rc=$?
  if [[ ${rc} -ne 0 ]]; then
    rm -rf "${rel}"
    die "版本 ${id} 运行环境准备失败（rc=${rc}），已删除半成品；当前版本未改动"
  fi
  cp -f "${PKG}/BUILD_INFO.txt" "${rel}/BUILD_INFO.txt"
  [[ -d "${PKG}/examples" ]] && cp -a "${PKG}/examples" "${rel}/examples"
  verify_release "${rel}" || { rm -rf "${rel}"; die "版本 ${id} 自检失败，已删除；当前版本未改动"; }
}

verify_release() {
  local rel="$1"
  [[ -x "${rel}/venv/bin/${CLI}" ]] || { echo "${TAG} 缺少 ${rel}/venv/bin/${CLI}" >&2; return 1; }
  # 整合包同版本复用和回退也不能启动曾绑定其他安装的解释器。
  if [[ -n "${BIOBOX_PREFIX:-}" ]]; then
    source "$PKG/scripts/check_host_env.sh" || return 1
    if [[ -L "$rel/venv" ]] || ! bb_host_python_path "$BIOBOX_PREFIX" "$rel/venv/bin/python" >/dev/null; then
      echo "$TAG 虚拟环境未绑定本套托管的 Python。" >&2
      return 1
    fi
  fi
  # 上游 import 时可能触发自定义内核，需与运行期一致的环境
  local help_args=(--help)
  [[ "${CLI}" == "pxdesign" ]] && help_args=(pipeline --help)
  env LAYERNORM_TYPE="${LAYERNORM_TYPE:-torch}" CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"     "${rel}/venv/bin/${CLI}" "${help_args[@]}" >/dev/null 2>&1     || { echo "${TAG} ${CLI} ${help_args[*]} 失败" >&2; return 1; }
}

install_entry() {
  mkdir -p "${PREFIX}/bin"
  cp -f "${PKG}/bin/${APP}-run" "${PREFIX}/bin/${APP}-run.new"
  chmod a+x "${PREFIX}/bin/${APP}-run.new"
  mv -f "${PREFIX}/bin/${APP}-run.new" "${PREFIX}/bin/${APP}-run"
}

prune_releases() {
  local cur prev d
  cur="$(link_target_name "${PREFIX}/current")"
  prev="$(link_target_name "${PREFIX}/previous")"
  for d in "${PREFIX}/releases"/*; do
    [[ -d "${d}" ]] || continue
    case "$(basename "${d}")" in
      "${cur}"|"${prev}") ;;
      *) say "删除更早的版本 $(basename "${d}")"; rm -rf "${d}" ;;
    esac
  done
}

# 在新建版本目录、改写配置或切换链接前拒绝不满足条件的宿主。
bb_runtime_check_host() (
  source "$PKG/scripts/check_host_env.sh"
  HOST_ENV_PREFIX="$PREFIX"
  bb_host_init
  bb_host_check_system
)

cmd_install() {
  [[ ! -f "${MARKER}" || ! -L "${PREFIX}/current" ]] || die "已安装在 ${PREFIX}，升级请用 update"
  if [[ -d "${PREFIX}" && ! -f "${MARKER}" ]]; then
    local extra
    extra="$(find "${PREFIX}" -mindepth 1 -maxdepth 1 ! -name conf ! -name data | head -n1)"
    [[ -z "${extra}" ]] || die "${PREFIX} 已存在且不是本工具安装的（发现 ${extra}），换一个目录或先清空"
  fi
  local id
  id="$(pkg_release_id)"
  bb_runtime_check_host
  mkdir -p "${PREFIX}/releases"
  echo "${APP}" > "${MARKER}"
  write_conf_if_missing
  bb_prepare_runtime_release "${id}"
  install_entry
  switch_link current "releases/${id}"
  say "运行环境安装完成：${APP} ${id}，资源状态单独检查。"
  say "命令入口：${PREFIX}/bin/${APP}-run"
}

cmd_update() {
  [[ -f "${MARKER}" && -L "${PREFIX}/current" ]] || die "${PREFIX} 下没有安装，请先 install"
  local id cur
  id="$(pkg_release_id)"
  bb_runtime_check_host
  cur="$(link_target_name "${PREFIX}/current")"
  if [[ "${id}" == "${cur}" ]] && verify_release "${PREFIX}/current"; then
    write_conf_if_missing
    install_entry
    say "运行环境已是该版本 ${id}，资源状态单独检查。"
    return 0
  fi
  if [[ "${id}" == "${cur}" ]]; then
    # 同版本但当前目录已损坏：换个目录名重建，成功后再切换
    id="${id}-$(date +%Y%m%d%H%M%S)"
    say "当前版本不可运行，重建为 ${id}"
  fi
  write_conf_if_missing
  bb_prepare_runtime_release "${id}"
  install_entry
  switch_link previous "releases/${cur}"
  switch_link current "releases/${id}"
  prune_releases
  say "升级完成：${cur} -> ${id}（回退：$0 rollback）"
}

# 只允许本套件的真实版本目录，快照恢复也必须通过同样的路径检查。
bb_runtime_check_target() {
  local target=$1
  [[ "$target" =~ ^releases/[^./][^/]*$ && -d "$PREFIX/$target" && ! -L "$PREFIX/$target" && ! -L "$PREFIX/releases" ]] ||
    die "$2 的版本路径无效"
}

bb_runtime_verify_current() {
  [[ -f "$MARKER" && ! -L "$MARKER" && "$(<"$MARKER")" == "$APP" ]] || die "安装标记与 $APP 不符"
  [[ -L "$PREFIX/current" ]] || die "current 未指向有效版本目录"
  bb_runtime_check_target "$(readlink "$PREFIX/current")" current
}

bb_runtime_verify_previous() {
  bb_runtime_verify_current
  [[ -L "$PREFIX/previous" && -d "$PREFIX/previous" ]] || die "previous 未指向有效版本目录"
  bb_runtime_check_target "$(readlink "$PREFIX/previous")" previous
  [[ ! "$PREFIX/current" -ef "$PREFIX/previous" ]] || die "当前版本与上一版本相同"
  verify_release "$PREFIX/previous" || die "上一版本 $(link_target_name "$PREFIX/previous") 自检失败，不回退"
}

cmd_rollback() {
  local cur prev
  # 仅供整合安装失败时按操作前快照复原，不能覆盖新的升级目标。
  if [[ ${1:-} == --restore ]]; then
    bb_runtime_verify_current
    [[ $# == 3 && -n "${BIOBOX_PREFIX:-}" && "$PREFIX" == "$BIOBOX_PREFIX/runtime/$APP" &&
       ! -L "$PREFIX/previous" && ! -e "$PREFIX/previous" && "$2" != "$3" &&
       "$(readlink "$PREFIX/current")" == "releases/$3" ]] || die "运行时与回退快照不符"
    bb_runtime_check_target "releases/$2" current
    verify_release "$PREFIX/releases/$2" || die "操作前的版本 $2 自检失败"
    switch_link current "releases/$2"
    switch_link previous "releases/$3"
    say "已恢复操作前的版本 $2，保留回退目标 $3"
    return 0
  fi
  [[ $# == 0 ]] || die "rollback 不接受其他参数"
  if [[ ! -e "$PREFIX/previous" && ! -L "$PREFIX/previous" ]]; then
    bb_runtime_verify_current
    say "没有可回退的上一版本，当前版本不变。"
    return 0
  fi
  bb_runtime_verify_previous
  cur="$(link_target_name "${PREFIX}/current")"
  prev="$(link_target_name "${PREFIX}/previous")"
  # 一次重命名切换并消耗目标。保留原版本目录，下一次升级才产生新的 previous。
  mv -T "$PREFIX/previous" "$PREFIX/current" || die "未能切换到 $prev"
  say "已回退：${cur} -> ${prev}"
}

cmd_uninstall() {
  local purge=0
  [[ "${1:-}" == "--purge" ]] && purge=1
  [[ -f "${MARKER}" ]] || die "${PREFIX} 下没有本工具的安装标记，不做删除"
  [[ "$(cat "${MARKER}")" == "${APP}" ]] || die "${MARKER} 不属于 ${APP}，不做删除"
  case "$(cd "${PREFIX}" && pwd)" in
    /|"${HOME}") die "拒绝删除 ${PREFIX}" ;;
  esac
  if [[ ${purge} -eq 1 ]]; then
    rm -rf "${PREFIX}"
    say "已彻底删除 ${PREFIX}（含配置与权重）"
    return 0
  fi
  rm -rf "${PREFIX:?}/releases" "${PREFIX:?}/bin"
  rm -f "${PREFIX}/current" "${PREFIX}/previous"
  # 保留 ${MARKER}，以便之后仍可 uninstall --purge 清掉配置与权重
  say "已卸载程序。保留：${PREFIX}/conf（配置）和 ${PREFIX}/data（权重）"
  say "连同配置和权重一起删除：$0 uninstall --purge"
}

cmd_status() {
  if [[ "${1:-}" == --previous ]]; then
    bb_runtime_verify_previous
    say "上一版本 $(link_target_name "$PREFIX/previous") 自检通过。"
    return 0
  fi
  say "安装目录：${PREFIX}"
  if [[ ! -f "${MARKER}" || ! -L "${PREFIX}/current" ]]; then
    say "状态：未安装"
    return 1
  fi
  local bi="${PREFIX}/current/BUILD_INFO.txt"
  say "当前版本：$(link_target_name "${PREFIX}/current")"
  say "版本号：$(info_get "${bi}" version)  提交：$(info_get "${bi}" commit)  上游源码：$(info_get "${bi}" src_sha)"
  say "上一版本：$(link_target_name "${PREFIX}/previous" || true)"
  say "命令入口：${PREFIX}/bin/${APP}-run"
  say "配置：${PREFIX}/conf/${APP}.env"
  if [[ "${APP}" == "protenix" ]]; then
    say "模型：$(info_get "${PREFIX}/conf/${APP}.env" PROTENIX_MODEL)"
  fi
  if verify_release "${PREFIX}/current"; then
    say "运行环境自检通过，资源状态单独检查。"
  else
    say "状态：已安装但不可运行（重新执行 update 或 install）"
    return 2
  fi
}

usage() {
  cat <<USAGE
用法：./install_${APP}.sh <命令>
  install            首次安装到 \$${PREFIX_VAR}（默认 ~/.local/share/${APP}）
  update             用当前发布包升级已有安装；失败不影响原版本
  rollback           回到上次升级前的版本，重复执行不反向切换
  uninstall          卸载程序，保留配置和权重
  uninstall --purge  连同配置和权重一起删除
  status             查看安装状态
  status --previous  只读检查上一版本能否回退
安装、更新只准备并自检运行环境。资源由 bioBox 单独检查，缺少资源时对应功能暂不可用。
USAGE
}

main() {
  case "${1:-}" in
    install)   cmd_install ;;
    update)    cmd_update ;;
    rollback)  shift; cmd_rollback "$@" ;;
    uninstall) shift; cmd_uninstall "${1:-}" ;;
    status)    cmd_status "${2:-}" ;;
    -h|--help|help) usage ;;
    *) usage >&2; exit 2 ;;
  esac
}
