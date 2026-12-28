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

# 只有已启用的环境允许忽略主程序发版字段。新候选仍必须来自本次整包。
bb_runtime_matches_package() {
  local rel=$1 info="$1/BUILD_INFO.txt" pkg="$PKG/BUILD_INFO.txt" have want
  [[ -f "$info" && ! -L "$info" && -f "$rel/dependency.lock" && ! -L "$rel/dependency.lock" ]] &&
    cmp -s "$PKG/deps/$APP.txt" "$rel/dependency.lock" || return 1
  cmp -s "$pkg" "$info" && return 0
  [[ "$rel" -ef "$PREFIX/current" && "$(info_get "$pkg" product)" == "$APP" &&
     "$(info_get "$pkg" dirty)" == 0 && "$(info_get "$pkg" uv_scope)" == release ]] || return 1
  # 保留架构、套件源码、策略、工具、依赖摘要及以后新增的字段。锁本身也覆盖补丁输入。
  local normalize='s/^(version|commit|commit_head|build_time)=.+$/\1=/'
  have=$(sed -E "$normalize" "$info") && want=$(sed -E "$normalize" "$pkg") && [[ "$have" == "$want" ]]
}

# 绑定安装位置、套件及其原始构建记录。失败重试还须匹配整个暂存目录。
bb_runtime_cache_digest() {
  local rel=$1 dir=${2:-} info="$1/BUILD_INFO.txt" lock="$1/dependency.lock"
  if [[ -n "$dir" ]]; then info="$PKG/BUILD_INFO.txt"; lock="$PKG/deps/$APP.txt"; fi
  {
    printf '%s\0' "$APP" "$rel"
    sha256sum < "$info" || return 1
    sha256sum < "$lock" || return 1
    if [[ -n "$dir" ]]; then env -u TAR_OPTIONS COPYFILE_DISABLE=1 tar -cf - -C "$dir" uv; fi
  } | sha256sum
}

# uv 可能只保留解包内容。分别记录工具和缓存条目的本地快照，原始发行包仍由 uv 按锁验算。
# 核验只在未启用的私有副本中进行。待丢弃的路径取自实际目录，绝不从清单读入路径。
bb_runtime_cache_index() (
  local rel=$1 index=${2:-} part group digest special count=0
  local -a parts=()
  [[ ! -L "$rel/runtime" && ! -L "$rel/runtime/uv" ]] || return 1
  cd "$rel/runtime/uv" || return 1
  export LC_ALL=C COPYFILE_DISABLE=1
  unset TAR_OPTIONS
  [[ -d cache && ! -L cache ]] || return 1
  special=$(find . ! -type f ! -type d ! -type l -print -quit) && [[ -z "$special" ]] || return 1
  shopt -s nullglob dotglob
  for part in *; do
    if [[ "$part" != cache ]]; then parts+=("$part"); continue; fi
    # 不解析 uv 的内部索引，按缓存分类下的实际条目校验。
    for group in cache/*; do
      if [[ -d "$group" && ! -L "$group" ]]; then parts+=("$group"/*); else parts+=("$group"); fi
    done
  done
  for part in "${parts[@]}"; do
    [[ "$part" != *$'\n'* ]] || return 1
    digest=$(find "./$part" -print0 | sort -z | tar -cf - --no-recursion --null -T - | sha256sum) || return 1
    if [[ -z "$index" ]]; then
      printf '%s  %s\n' "${digest%% *}" "$part" || return 1
    elif ! grep -Fxq "${digest%% *}  $part" "$index"; then
      rm -rf -- "./$part" || return 1
      count=$((count + 1))
    fi
  done
  # 清掉失去目标的缓存链接，避免一个缺项使其余已校验的条目一起失效。
  if [[ -n "$index" ]]; then
    find cache -type l -exec bash -c 'for link; do
      [[ -e "$link" ]] || unlink "$link" || exit 1
    done' _ {} + || return 1
  fi
  # 候选目录必须可独立使用，不能通过绝对链接或相对链接借用别的版本。
  find . -type l -exec realpath {} + | awk -v root="$(pwd -P)/" 'index($0,root)!=1 {exit 1}' || return 1
  if (( count )); then say "已丢弃 $count 项校验不符的本地缓存，由 uv 按需补齐。"; fi
)

bb_runtime_seed_downloads() (
  local rel=$1 cur index digest
  cur=$(readlink -f "$PREFIX/current") || return 1
  index="$cur/runtime/uv.sha256"
  [[ -L "$PREFIX/current" && "${cur%/*}" -ef "$PREFIX/releases" && -f "$index" && ! -L "$index" &&
     -O "$index" && -d "$cur/runtime/uv/cache" && ! -L "$rel/runtime" && ! -L "$rel/runtime/uv" &&
     ! -e "$rel/runtime/uv" && "$(info_get "$PKG/BUILD_INFO.txt" product)" == "$APP" ]] || return 1
  source "$PKG/scripts/check_host_env.sh" || return 1
  bb_host_check_tool_paths "$cur" && bb_host_check_lock "$cur/dependency.lock" "$cur/BUILD_INFO.txt" || return 1
  local key
  for key in product goos goarch uv_scope; do
    [[ "$(info_get "$cur/BUILD_INFO.txt" "$key")" == "$(info_get "$PKG/BUILD_INFO.txt" "$key")" ]] || return 1
  done
  digest=$(bb_runtime_cache_digest "$cur") || return 1
  [[ "$digest" == "$(head -n 1 "$index")" ]] || return 1
  say "正在复制并校验本套件当前版本的工具和依赖缓存。"
  mkdir -p "$rel/runtime" || return 1
  cp -a "$cur/runtime/uv" "$rel/runtime/" || return 2
  bb_host_check_tool_paths "$rel" && bb_runtime_cache_index "$rel" "$index" || return 1
  if [[ "$(info_get "$cur/BUILD_INFO.txt" uv_version)" != "$(info_get "$PKG/BUILD_INFO.txt" uv_version)" ]]; then
    rm -rf -- "$rel/runtime/uv/"{uv,uvx,bin} || return 1
  fi
  if [[ "$(info_get "$cur/BUILD_INFO.txt" python_version)" != "$(info_get "$PKG/BUILD_INFO.txt" python_version)" ]]; then
    rm -rf -- "$rel/runtime/uv/python" || return 1
  fi
  say "已核对本套件的私有副本，重新创建虚拟环境，uv 按新清单补齐依赖。"
)

# 每套件只暂存一次未启用版本的私有工具。保留原有路径布局，排除 venv 和配置。
bb_runtime_save_downloads() (
  local rel=$1 saved="$PREFIX/releases/.uv-retry" digest
  [[ -d "$rel/runtime/uv/cache" ]] || return 0
  [[ ! -L "$PREFIX" && ! -L "$PREFIX/releases" && ! -L "$rel" && ! "$rel" -ef "$PREFIX/current" &&
     ! "$rel" -ef "$PREFIX/previous" && ! -e "$saved" && ! -L "$saved" ]] || return 1
  source "$PKG/scripts/check_host_env.sh" || return 1
  bb_host_check_tool_paths "$rel" || return 1
  say "正在校验本次下载缓存，仅供同一构建重试。"
  digest=$(bb_runtime_cache_digest "$rel" "$rel/runtime") || return 1
  mkdir -m 700 "$saved" || return 1
  printf '%s\n' "${digest%% *}" > "$saved/biobox.sha256" || return 1
  mv "$rel/runtime/uv" "$saved/uv" || return 1
  say "已保留本次工具和下载缓存，重试时将核对内容。"
)

bb_runtime_restore_downloads() {
  local rel=$1 saved="$PREFIX/releases/.uv-retry" digest
  [[ -d "$saved" && -O "$saved" && ! -L "$saved" && -f "$saved/biobox.sha256" && ! -L "$saved/biobox.sha256" &&
     ! "$saved" -ef "$PREFIX/current" && ! "$saved" -ef "$PREFIX/previous" ]] || return 0
  say "正在核对上次的构建记录、依赖清单和缓存内容。"
  if [[ -d "$saved/uv" && ! -L "$saved/uv" ]] &&
     digest=$(bb_runtime_cache_digest "$rel" "$saved") &&
     [[ "${digest%% *}" == "$(<"$saved/biobox.sha256")" ]]; then
    mkdir -m 700 "$rel/runtime" || return 1
    mv "$saved/uv" "$rel/runtime/uv" || return 1
    say "复用本版本已核对的工具和缓存，重新创建虚拟环境，缺失依赖仍需下载。"
  else
    say "上次的构建或缓存校验不符，清理本套暂存缓存并重新准备。"
    rm -rf -- "$saved/uv" || return 1
  fi
  rm -f -- "$saved/biobox.sha256" || return 1
  rmdir "$saved" 2>/dev/null || say "暂存目录无法移除，已保留其他文件。"
}

# 在 releases/<id> 里准备 venv；失败时删掉这个半成品目录，不碰 current
bb_prepare_runtime_release() {
  local id="$1" rel="${PREFIX}/releases/$1" copied=0
  # 和开发环境入口共用环境自检。安装时不启动传输，执行前仍须通过完整资源校验。
  local -x SKIP_WEIGHTS=1
  [[ ! -L "$PREFIX/releases" && ! -L "$rel" ]] || die "版本目录不能是符号链接"
  if [[ -d "${rel}" ]]; then
    [[ ! "$rel" -ef "$PREFIX/current" && ! "$rel" -ef "$PREFIX/previous" ]] ||
      die "拒绝重建正在使用或归属未确认的版本 ${id}"
    say "清理旧的同名版本目录 ${rel}"
    rm -rf "${rel}"
  fi
  mkdir -p "${rel}"
  bb_runtime_restore_downloads "$rel" || die "无法恢复本套缓存，当前版本未改动"
  if [[ -L "$PREFIX/current" && ! -e "$rel/runtime/uv" ]]; then
    bb_runtime_seed_downloads "$rel" || copied=$?
    if (( copied == 2 )); then
      rm -rf -- "$rel"
      die "复制本套缓存失败，请检查磁盘空间和权限。当前版本未改动。"
    elif (( copied )); then
      rm -rf -- "$rel/runtime/uv"
      say "没有可核验的本套私有副本，不复用旧版本的缓存。"
    fi
  fi
  say "准备运行环境 ${id} -> ${rel}"
  local rc=0
  # 从 ZIP 安装时，源码和提交只取包内快照。仓内准备仍可显式选择开发目录。
  local -a runtime_env=(-u SRC_SHA -u SRC_SHA_FILE -u "${APP_UPPER}_SRC" -u "${APP_UPPER}_SRC_MODE"
    -u "REPO_${APP_UPPER}_SRC" PREFIX_ROOT= "${PREFIX_VAR}=${rel}" "${APP_UPPER}_ENV_FILE=${PREFIX}/conf/${APP}.env")
  if [[ "$APP" == pxdesign ]]; then
    runtime_env+=("PXDESIGN_DATA=${PREFIX}/data")
  fi
  env "${runtime_env[@]}" bash "${PKG}/scripts/prepare_runtime_${APP}.sh" || rc=$?
  if [[ $rc == 0 ]]; then
    cp -f "${PKG}/BUILD_INFO.txt" "${rel}/BUILD_INFO.txt" || rc=1
    cp "$PKG/deps/$APP.txt" "$rel/dependency.lock" || rc=1
    if [[ -d "${PKG}/examples" ]]; then cp -a "${PKG}/examples" "${rel}/examples" || rc=1; fi
    if [[ $rc == 0 ]]; then verify_release "$rel" || rc=$?; fi
    if [[ $rc == 0 && -d "$rel/runtime/uv/cache" ]]; then
      say "正在记录本套件工具和依赖缓存的 SHA-256，供后续升级核验。"
      if ! { bb_runtime_cache_digest "$rel" && bb_runtime_cache_index "$rel"; } > "$rel/runtime/uv.sha256"; then
        rm -f -- "$rel/runtime/uv.sha256"
        say "缓存校验记录未生成，本套件下次重建将重新准备依赖。" >&2
      fi
    fi
  fi
  if [[ ${rc} -ne 0 ]]; then
    # 日志与半成品分开，失败后仍可查本套件最近一次失败的同名步骤。
    local step="" kind="" detail=""
    local -a logs=("$rel/logs"/install_*.log)
    if [[ ! -L "$rel/logs" && -f "${logs[0]}" ]]; then
      if [[ -f "$rel/logs/.failed-step" && ! -L "$rel/logs/.failed-step" ]]; then
        read -r step kind < "$rel/logs/.failed-step" || step=""
        if [[ "$step" =~ ^[a-zA-Z0-9_]+$ && -f "$rel/logs/install_$step.log" ]]; then
          detail="install_$step.log"
        fi
      fi
      if [[ ! -L "$PREFIX/logs" ]] && mkdir -p -m 700 "$PREFIX/logs" && mv -f "${logs[@]}" "$PREFIX/logs/"; then
        say "失败步骤的日志已保留到 $PREFIX/logs/$detail"
      else
        say "未能保留失败日志，请检查 $PREFIX/logs/ 的权限及剩余空间。"
      fi
    fi
    if [[ -n "$detail" && "$kind" != hash ]]; then
      bb_runtime_save_downloads "$rel" || say "本次下载缓存未能保留，重试时需重新准备。" >&2
    fi
    rm -rf "${rel}"
    die "版本 ${id} 运行环境准备失败（rc=${rc}），已删除半成品；当前版本未改动"
  fi
}

# 新建和复用只接受版本私有工具。仅核验已安装的旧整合版本时识别历史共享目录。
verify_release() {
  local rel tool_root legacy=""
  rel="$(readlink -f "$1")" || return 1
  [[ ! -L "$PREFIX/releases" && "${rel%/*}" -ef "$PREFIX/releases" ]] ||
    { echo "$TAG 版本目录不属于本套安装。" >&2; return 1; }
  [[ -x "$rel/venv/bin/$CLI" ]] || { echo "$TAG 缺少 $rel/venv/bin/$CLI" >&2; return 1; }
  if [[ "${2:-}" == installed && -n "${BIOBOX_PREFIX:-}" && "$PREFIX" == "$BIOBOX_PREFIX/runtime/$APP" ]]; then
    legacy="$BIOBOX_PREFIX"
  fi
  source "$PKG/scripts/check_host_env.sh" || return 1
  tool_root=$(bb_host_release_tool_root "$rel" "$legacy") || return 1
  [[ "$tool_root" == "$rel" ]] || say "历史版本 ${rel##*/} 使用旧整合包的共享工具。"
  if [[ "${2:-}" == reuse ]]; then
    # 沿用准备步骤的工具选择和版本检查，隔离其环境变量。回退不套用新包的工具版本。
    (
      local HOST_ENV_PREFIX="$rel" PREFIX INSTALL_USER
      bb_host_load_versions && bb_host_init_tools && pick_uv && bb_host_check_venv "$rel" "$rel/venv" "$BB_RUNTIME_PYTHON"
    ) || { say "当前 uv 或 Python 与安装包要求不符。" >&2; return 1; }
  fi
  # 旧版没有锁文件，回退时沿用旧版自检。新版按目标自己的清单核验。
  if [[ -e "$rel/dependency.lock" || -L "$rel/dependency.lock" ]] ||
     grep -q '^dependency_lock_sha256=' "$rel/BUILD_INFO.txt" 2>/dev/null; then
    bb_host_check_lock "$rel/dependency.lock" "$rel/BUILD_INFO.txt" ||
      { say "运行环境缺少依赖清单或摘要不符" >&2; return 1; }
    bb_host_check_dependencies "$APP" "$tool_root" "$rel/venv/bin/python" "$rel/dependency.lock" || return 1
  fi
  # 上游 import 时可能触发自定义内核，需与运行期一致的环境
  local help_args=(--help)
  [[ "${CLI}" == "pxdesign" ]] && help_args=(pipeline --help)
  env LAYERNORM_TYPE="${LAYERNORM_TYPE:-torch}" CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}"     "${rel}/venv/bin/${CLI}" "${help_args[@]}" >/dev/null 2>&1     || { echo "${TAG} ${CLI} ${help_args[*]} 失败" >&2; return 1; }
}

install_entry() {
  # 配置读取函数随入口安装，先就位再切换调用它的启动脚本。
  [[ ! -L "$PREFIX/bin" ]] || die "命令入口目录不能是符号链接"
  mkdir -p "${PREFIX}/bin"
  install -m 0644 "$PKG/scripts/runtime_env.sh" "$PREFIX/bin/runtime_env.sh.new"
  mv -f "$PREFIX/bin/runtime_env.sh.new" "$PREFIX/bin/runtime_env.sh"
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
  [[ "$PREFIX" == /* && "$PREFIX" != / && ! -L "$PREFIX" ]] || die "套件安装目录必须是绝对路径且不能是符号链接"
  bb_host_init_system
  [[ "$(sed -n '/^uv_scope=/p' "$PKG/BUILD_INFO.txt")" == uv_scope=release ]] || die "安装包缺少或重复声明套件版本工具归属"
  bb_host_check_lock "$PKG/deps/$APP.txt" "$PKG/BUILD_INFO.txt" || die "安装包依赖清单缺失或摘要不符"
  bb_host_check_system
)

# 在最终目录建好虚拟环境，准备期间不改入口和版本链接。
bb_runtime_prepare_change() {
  local action=$1 cur=$2 extra
  if [[ -L "$MARKER" || ( -f "$MARKER" && "$(<"$MARKER")" != "$APP" ) ]]; then
    die "安装标记与套件不符，取消准备"
  fi
  if [[ "$action" == install ]]; then
    [[ -z "$cur" ]] || die "已安装在 ${PREFIX}，升级请用 update"
    if [[ -d "$PREFIX" && ! -f "$MARKER" ]]; then
      extra="$(find "$PREFIX" -mindepth 1 -maxdepth 1 ! -name conf ! -name data -print -quit)"
      [[ -z "$extra" ]] || die "$PREFIX 已存在且不是本工具安装的（发现 ${extra}），换一个目录或先清空"
    fi
  elif [[ "$action" == update ]]; then
    [[ -f "$MARKER" && -n "$cur" ]] || die "$PREFIX 下没有安装，请先 install"
  else
    die "未知的运行环境操作"
  fi
  BB_RUNTIME_TARGET="$(pkg_release_id)"
  [[ "$BB_RUNTIME_TARGET" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || die "版本目录名无效"
  bb_runtime_check_host
  if [[ "$action" == install ]]; then
    mkdir -p "$PREFIX/releases"
    echo "$APP" > "$MARKER"
  fi
  write_conf_if_missing
  # 主程序换版不改变已安装套件的构建来源。
  if [[ -n "$cur" ]]; then
    bb_runtime_verify_current
    if ! bb_runtime_matches_package "$PREFIX/releases/$cur"; then
      say "当前版本 $cur 的运行环境与目标包不同，将在独立目录准备依赖。"
    elif verify_release "$PREFIX/current" reuse; then
      BB_RUNTIME_TARGET=$cur
      say "复用已自检的运行环境 ${cur}，跳过依赖下载和构建。"
      return 0
    else
      say "当前版本 $cur 自检未通过，将在新目录重新准备依赖。"
    fi
  fi
  if [[ "$BB_RUNTIME_TARGET" == "$cur" || "$BB_RUNTIME_TARGET" == "$(link_target_name "$PREFIX/previous")" ]]; then
    BB_RUNTIME_TARGET="$BB_RUNTIME_TARGET-$(date +%Y%m%d%H%M%S)-$$"
  fi
  bb_prepare_runtime_release "$BB_RUNTIME_TARGET"
}

bb_runtime_activate() {
  local id=$1 cur=$2
  [[ -f "$MARKER" && ! -L "$MARKER" && "$(<"$MARKER")" == "$APP" && "$(link_target_name "$PREFIX/current")" == "$cur" ]] ||
    die "准备期间安装归属或当前版本已变化，取消切换"
  bb_runtime_check_target "releases/$id" "准备好的运行环境"
  if ! bb_runtime_matches_package "$PREFIX/releases/$id"; then
    die "准备好的版本与安装包不符，取消切换"
  fi
  # 整合包准备与启用分开执行，切换前复查解释器归属。
  source "$PKG/scripts/check_host_env.sh"
  bb_host_check_lock "$PREFIX/releases/$id/dependency.lock" "$PREFIX/releases/$id/BUILD_INFO.txt" || die "依赖清单已变化"
  bb_host_check_venv "$PREFIX/releases/$id" "$PREFIX/releases/$id/venv" || die "准备好的运行环境已变化"
  install_entry
  if [[ "$id" == "$cur" ]]; then return 0; fi
  if [[ -n "$cur" ]]; then switch_link previous "releases/$cur"; fi
  switch_link current "releases/$id"
  if [[ -n "$cur" ]]; then
    say "运行环境已切换：$cur -> ${id}"
  else
    say "运行环境安装完成：$APP ${id}，资源状态单独检查。"
    say "命令入口：$PREFIX/bin/$APP-run"
  fi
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
  verify_release "$PREFIX/previous" installed || die "上一版本 $(link_target_name "$PREFIX/previous") 自检失败，不回退"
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
    verify_release "$PREFIX/releases/$2" installed || die "操作前的版本 $2 自检失败"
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
  if verify_release "${PREFIX}/current" installed; then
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
  local BB_RUNTIME_TARGET cur
  case "${1:-}" in
    install|update)
      cur="$(link_target_name "$PREFIX/current")"
      bb_runtime_prepare_change "$1" "$cur"
      bb_runtime_activate "$BB_RUNTIME_TARGET" "$cur"
      if [[ -n "$cur" && "$cur" != "$BB_RUNTIME_TARGET" ]]; then prune_releases; fi
      ;;
    --prepare|--activate|--prune|--keep-downloads)
      # 整合包重启成功前仍可能恢复到旧版本，不能在单个套件切换时清理。
      [[ -n "${BIOBOX_PREFIX:-}" && "$PREFIX" == "$BIOBOX_PREFIX/runtime/$APP" ]] || die "安装目录与整合包不符"
      if [[ "$1" == --prepare ]]; then
        bb_runtime_prepare_change "$2" "$(link_target_name "$PREFIX/current")" >&2
        printf '%s\n' "$BB_RUNTIME_TARGET"
      elif [[ "$1" == --activate ]]; then
        bb_runtime_activate "$2" "$3"
      elif [[ "$1" == --keep-downloads ]]; then
        bb_runtime_check_target "releases/$2" "待清理的候选版本"
        cmp -s "$PKG/BUILD_INFO.txt" "$PREFIX/releases/$2/BUILD_INFO.txt" || return 1
        bb_runtime_save_downloads "$PREFIX/releases/$2"
      else
        bb_runtime_verify_current
        [[ $# == 3 && "$2" != "$3" && "$(readlink "$PREFIX/current")" == "releases/$2" &&
           "$(link_target_name "$PREFIX/previous")" == "$3" ]] || die "运行环境已变化，保留旧版本"
        if [[ -n "$3" ]]; then
          bb_runtime_check_target "$(readlink "$PREFIX/previous")" previous
        else
          [[ ! -e "$PREFIX/previous" && ! -L "$PREFIX/previous" ]] || die "回退目标已变化，保留旧版本"
        fi
        prune_releases
      fi
      ;;
    rollback)  shift; cmd_rollback "$@" ;;
    uninstall) shift; cmd_uninstall "${1:-}" ;;
    status)    cmd_status "${2:-}" ;;
    -h|--help|help) usage ;;
    *) usage >&2; exit 2 ;;
  esac
}
