#!/bin/bash

set -e

APP_NAME=bioBox
BB_INSTALL_UNIT="$APP_NAME.service"
BB_INSTALL_UNIT_BINARY_SHA256=""
BB_INSTALL_LIST_HASHES=""
BB_INSTALL_RUNTIME_INFO=""
BB_INSTALL_HAS_PEER=0
configFIleName=config.yaml

SCRIPT_DIR=$( cd -- "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )

RUNTIME_APPS=()
BB_INSTALL_CHECK_SETS=()
RESOURCE_NOT_READY_RC=10

function owner_home() {
    local user=$1 home=""
    home=$(getent passwd "${user}" 2>/dev/null | cut -d: -f6 || true)
    if [[ -z "${home}" ]]; then
        home=$(eval "echo ~${user}")
    fi
    if [[ -z "${home}" || "${home}" == "~${user}" ]]; then
        echo "cannot resolve home directory for user ${user}" >&2
        return 1
    fi
    printf '%s\n' "${home}"
}

function resolve_install_identity() {
    HAVE_BOOT_AUTH=0
    if [[ "$(id -u)" -eq 0 ]]; then
        if [[ -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ]]; then
            echo "refusing to run as root (uid=0) without SUDO_USER."
            echo "bioBox 的进程、文件和 Python/uv/venv 必须属于普通用户，不能用纯 root 登录来安装或启动。"
            echo "请用即将运行服务的普通用户执行本脚本；若要安排开机未登录自启，用该用户加一次明确授权："
            echo "  sudo -u <普通用户> 不可行；请由该用户执行 sudo ${SCRIPT_DIR}/install_${APP_NAME}.sh"
            echo "这样 SUDO_USER 指向该普通用户。默认安装到该用户家目录下的 .${APP_NAME}（可用 BIOBOX_PREFIX 覆盖）。不要用纯 root，也不要把文件写到 /root。"
            exit 1
        fi
        if ! id -u "${SUDO_USER}" >/dev/null 2>&1; then
            echo "refusing to run: SUDO_USER=${SUDO_USER} is not a valid user."
            exit 1
        fi
        if [[ "$(id -u "${SUDO_USER}")" -eq 0 ]]; then
            echo "refusing to run as root (uid=0): SUDO_USER must be a regular user, not root."
            exit 1
        fi
        INSTALL_USER="${SUDO_USER}"
        INSTALL_GROUP=$(id -gn "${SUDO_USER}")
        HAVE_BOOT_AUTH=1
    else
        INSTALL_USER=$(id -un)
        INSTALL_GROUP=$(id -gn)
        HAVE_BOOT_AUTH=0
    fi
    INSTALL_HOME=$(owner_home "${INSTALL_USER}")
    APP_DIR="${BIOBOX_PREFIX:-${INSTALL_HOME}/.${APP_NAME}}"
    if [[ "$(id -u)" -ne 0 && -n "${XDG_CONFIG_HOME:-}" ]]; then
        SYSTEMD_PATH="${XDG_CONFIG_HOME}/systemd/user"
    else
        SYSTEMD_PATH="${INSTALL_HOME}/.config/systemd/user"
    fi
    bb_install_select_unit || return 1
    RUNTIME_DIR="${APP_DIR}/runtime"
    export APP_DIR
}

# 只认安装器写入的唯一一对启动路径，拒绝链接、重置或重复指令。
function bb_install_unit_matches() {
    [[ -f "$1" && ! -L "$1" ]] && awk -v dir="$APP_DIR" -v exe="$APP_DIR/$APP_NAME" '
        /^[[:space:]]*ExecStart[[:space:]]*=/ { starts++; start = ($0 == "ExecStart=" exe) }
        /^[[:space:]]*WorkingDirectory[[:space:]]*=/ { dirs++; work = ($0 == "WorkingDirectory=" dir) }
        END { exit !(starts == 1 && dirs == 1 && start && work) }
    ' "$1"
}

function bb_install_select_unit() {
    local legacy="$APP_NAME.service" digest peer dir
    APP_DIR="${APP_DIR%/}"
    if [[ "$APP_DIR" != /* || "$APP_DIR" == / || "$APP_DIR" =~ [[:space:]%\\\|\&] ||
          "$SYSTEMD_PATH" != /* ||
          "$INSTALL_HOME/" == "$APP_DIR/"* || "$SYSTEMD_PATH/" == "$APP_DIR/"* ||
          "$(realpath "$APP_DIR" 2>/dev/null || realpath -m "$APP_DIR")" != "$APP_DIR" ]]; then
        echo "拒绝不安全的安装目录，请指定独立、无链接的绝对路径。" >&2
        return 1
    fi
    BB_INSTALL_UNIT="$legacy"
    if [[ "$APP_DIR" != "$INSTALL_HOME/.$APP_NAME" ]] && ! bb_install_unit_matches "$SYSTEMD_PATH/$legacy"; then
        digest=$(printf '%s' "$APP_DIR" | sha256sum) || return 1
        BB_INSTALL_UNIT="$APP_NAME-${digest:0:16}.service"
    fi
    # 卸载父目录会连带删除子安装。linger 影响该用户的所有服务。
    BB_INSTALL_HAS_PEER=0
    for peer in "$SYSTEMD_PATH/$legacy" "$SYSTEMD_PATH/$APP_NAME-"*.service; do
        [[ "$peer" != "$SYSTEMD_PATH/$BB_INSTALL_UNIT" && -f "$peer" ]] || continue
        BB_INSTALL_HAS_PEER=1
        dir=$(sed -n 's/^WorkingDirectory=//p' "$peer") || return 1
        if [[ "$dir" == /* && ( "$dir/" == "$APP_DIR/"* || "$APP_DIR/" == "$dir/"* ) ]]; then
            echo "安装路径冲突：$APP_DIR 与 $peer 的目录重叠。" >&2
            return 1
        fi
    done
}

# XDG 配置目录和用户管理器实际载入的单元可能不同。
function bb_install_unit_loaded() {
    local state load="" active="" file="" dir="" start="" reload="" key value
    state=$(systemctl_user show -p LoadState,ActiveState,FragmentPath,WorkingDirectory,ExecStart,NeedDaemonReload "$BB_INSTALL_UNIT") || return 1
    while IFS='=' read -r key value; do
        case "$key" in
            LoadState) load="$value" ;;
            ActiveState) active="$value" ;;
            FragmentPath) file="$value" ;;
            WorkingDirectory) dir="$value" ;;
            ExecStart) start="$value" ;;
            NeedDaemonReload) reload="$value" ;;
        esac
    done <<< "$state"
    if [[ "$1" == absent ]]; then
        [[ "$load" == not-found && "$active" == inactive && -z "$file" ]]
    else
        if [[ "$1" == stable && "$active" != active && "$active" != inactive && "$active" != failed ]]; then
            echo "用户单元状态不明确或正在切换，取消本次操作。" >&2
            return 1
        fi
        [[ "$load" == loaded && "$file" == "$SYSTEMD_PATH/$BB_INSTALL_UNIT" && "$dir" == "$APP_DIR" &&
           "$start" == "{ path=$APP_DIR/$APP_NAME ; "* && "$reload" == no ]]
    fi
}

function bb_install_require_unit() {
    local unit="$SYSTEMD_PATH/$BB_INSTALL_UNIT"
    if ! bb_install_unit_matches "$unit" || ! bb_install_unit_loaded "${1:-installed}"; then
        echo "安装路径冲突或服务归属未确认：请核对 $unit、用户管理器与 BIOBOX_PREFIX=$APP_DIR" >&2
        return 1
    fi
}

# 与主程序 update、rollback 使用同一目录锁。菜单 5 仍可只读查询。
function bb_install_lock() {
    if ! exec 9< "$APP_DIR" || ! flock -n 9; then
        echo "无法锁定安装目录 $APP_DIR，请检查 flock 和其他维护操作。" >&2
        return 1
    fi
}

# 与在线更新使用相同的文件名规则。同一秒的旧备份或配置不能被本次更新误用。
function bb_install_backup_timestamp() {
    local base path retry
    base=$(date +%Y-%m-%d_%H-%M-%S) || return 1
    TIMESTAMP="$base"
    for retry in 0 1; do
        if [[ "$retry" == 1 ]]; then
            TIMESTAMP="${base}_$(date +%s%3N)" || return 1
        fi
        for path in "$APP_DIR/$APP_NAME" "$APP_DIR/conf/$configFIleName" "$SYSTEMD_PATH/$BB_INSTALL_UNIT"; do
            if [[ -e "$path.bak_$TIMESTAMP" || -L "$path.bak_$TIMESTAMP" ]]; then
                continue 2
            fi
        done
        return 0
    done
    echo "备份名已存在，请稍后重试更新。" >&2
    return 1
}

function as_owner() {
    if [[ "$(id -u)" -eq 0 ]]; then
        if command -v runuser >/dev/null 2>&1; then
            runuser -u "${INSTALL_USER}" -- "$@"
        else
            su -s /bin/bash "${INSTALL_USER}" -c 'exec "$@"' -- "$@"
        fi
    else
        "$@"
    fi
}

function systemctl_user() {
    local unit_file="${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
    case "${1:-}" in
        stop)
            echo "停止用户级单元 ${BB_INSTALL_UNIT}（${unit_file}）"
            ;;
        start)
            echo "启动用户级单元 ${BB_INSTALL_UNIT}（${unit_file}）"
            ;;
        enable)
            echo "启用用户级单元 ${BB_INSTALL_UNIT}（${unit_file}）"
            ;;
        disable)
            if [[ "${2:-}" == "--now" ]]; then
                echo "停止并禁用用户级单元 ${BB_INSTALL_UNIT}（${unit_file}）"
            else
                echo "禁用用户级单元 ${BB_INSTALL_UNIT}（${unit_file}）"
            fi
            ;;
        restart)
            echo "重启用户级单元 ${BB_INSTALL_UNIT}（${unit_file}）"
            ;;
        daemon-reload)
            echo "重新加载用户级 systemd（daemon-reload），单元目录：${SYSTEMD_PATH}"
            ;;
    esac
    if [[ "$(id -u)" -eq 0 ]]; then
        local uid
        uid=$(id -u "${INSTALL_USER}")
        # Do not inherit root's XDG_RUNTIME_DIR; systemctl --user must talk to this regular user.
        as_owner env "XDG_RUNTIME_DIR=/run/user/${uid}" systemctl --user "$@"
    else
        systemctl --user "$@"
    fi
}

function owner_mkdir() {
    local d
    for d in "$@"; do
        echo "创建目录：${d}"
        if [[ "$(id -u)" -eq 0 ]]; then
            command install -d -o "${INSTALL_USER}" -g "${INSTALL_GROUP}" -m 0755 "${d}" || return 1
        else
            mkdir -p "${d}" || return 1
        fi
    done
}

function write_user_unit() {
    local src="${SCRIPT_DIR}/${APP_NAME}.service"
    local dest="${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
    local tmp rc=0
    [[ -f "${src}" ]] || { echo "missing unit template: ${src}"; return 1; }
    echo "写入用户单元文件：${dest}（模板：${src}，ExecStart/WorkingDirectory=${APP_DIR}）"
    tmp=$(mktemp "${TMPDIR:-/tmp}/${APP_NAME}.unit.XXXXXX") || return 1
    if sed -e "s|__APP_DIR__|${APP_DIR}|g" -e '/^[[:space:]]*User=/d' "${src}" > "${tmp}" && bb_install_unit_matches "$tmp"; then
        copy_file_as_owner "$tmp" "$dest" 0644 || rc=1
    else
        echo "用户单元模板无法绑定到本次安装目录。" >&2
        rc=1
    fi
    rm -f "${tmp}"
    return "$rc"
}

function copy_tree_as_owner() {
    local src=$1 dest=$2
    echo "将删除并重建目录：${dest}（来源：${src}）"
    rm -rf "${dest}"
    cp -a "${src}" "${dest}"
    if [[ "$(id -u)" -eq 0 ]]; then
        chown -R "${INSTALL_USER}:${INSTALL_GROUP}" "${dest}"
    fi
}

function linger_state() {
    local value=""
    if command -v loginctl >/dev/null 2>&1; then
        value=$(loginctl show-user "${INSTALL_USER}" -p Linger --value 2>/dev/null || true)
    fi
    printf '%s\n' "${value}"
}

function print_boot_autostart_note() {
    local linger
    linger=$(linger_state)
    echo
    echo "已安装用户级 systemd 单元：${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
    echo "单元里的 ExecStart / WorkingDirectory 已写成该普通用户下的绝对路径：${APP_DIR}"
    if [[ "${linger}" == "yes" ]]; then
        echo "当前已对该用户开启 lingering。这次授权只需一次：之后机器断电再开机，用户级单元也会在未登录时拉起服务，不必再授权。"
        echo "bioBox 固定使用用户级单元，不装系统级服务，不会改成写 /etc/systemd/system。"
    else
        echo "用户级单元默认只在 ${INSTALL_USER} 登录后启动，会话结束会停止。开机未登录自启不是用户级单元的默认能力，当前也尚未安排。"
        echo "若要开机（包括断电再开机）未登录即可用，需要一次明确授权（本脚本不会在没有授权时自行 sudo）："
        echo "  sudo loginctl enable-linger ${INSTALL_USER}"
        echo "授权一次即可，以后断电再开机也能自启；同等安排是 lingering + 用户级单元，不要改成写 /etc/systemd/system。"
        echo "不要把「已安装用户单元」理解成已经能开机未登录自启。"
    fi
}

function print_uninstall_linger_note() {
    local linger
    linger=$(linger_state)
    if [[ "${linger}" == "yes" ]]; then
        echo "用户单元已删除，但 lingering 仍开启。不能把「留下 linger、单元已删」说成开机自启已完全清除。"
        echo "若要撤掉开机自启，需要再一次明确授权（本脚本未代为执行）："
        echo "  sudo loginctl disable-linger ${INSTALL_USER}"
    fi
}

# 只静态读取链接时写入的摘要，不执行候选程序。主程序自身的摘要是唯一的链接后字段。
function bb_install_verify_build_info() {
    local binary=$1 info=$2 scope=$3 marker="" digest
    if [[ -f "$binary" && ! -L "$binary" ]]; then
        marker=$(LC_ALL=C grep -aEom1 'bioBox\.build-info\.sha256=[0-9a-f]{64}' "$binary") || [[ $? == 1 ]] || return 1
    fi
    if [[ -z "$marker" ]]; then
        # 老包没有内置记录；新包不能靠删掉外部字段降级成老包。
        if [[ -f "$info" ]] && grep -q '^runtime_info_sha256\.' "$info"; then return 1; fi
        return 0
    fi
    [[ -f "$info" && ! -L "$info" ]] || return 1
    digest=$(set -o pipefail; sed '/^user_unit_by_prefix_binary_sha256=/d' "$info" | sha256sum) || return 1
    [[ "$marker" == "bioBox.build-info.sha256=${digest%% *}" ]] || return 1
    if [[ "$scope" == package ]]; then
        BB_INSTALL_RUNTIME_INFO=$(grep '^runtime_info_sha256\.' "$info") || return 1
    fi
}

function bb_install_verify_runtime_info() {
    local app=$1 info="$SCRIPT_DIR/runtime/$1/BUILD_INFO.txt" digest
    [[ -n "$BB_INSTALL_RUNTIME_INFO" ]] || return 0
    if [[ -f "$info" && ! -L "$info" ]] && digest=$(sha256sum < "$info") &&
       grep -Fxq "runtime_info_sha256.$app=${digest%% *}" <<< "$BB_INSTALL_RUNTIME_INFO"; then
        return 0
    fi
    echo "${app} 的 BUILD_INFO.txt 与主程序内置构建记录不符，停止安装或更新。" >&2
    return 1
}

# 安装与更新看解压包。状态与运行时回退看已安装主程序，不能套用另一个包的资源映射。
function bb_install_load_runtimes() {
    local scope=$1 info rows="" app set_id marker
    RUNTIME_APPS=()
    BB_INSTALL_CHECK_SETS=()
    BB_INSTALL_RUNTIME_INFO=""
    case "$scope" in
        package) info="$SCRIPT_DIR/BUILD_INFO.txt" ;;
        installed) info="$APP_DIR/BUILD_INFO.txt" ;;
        *) return 1 ;;
    esac
    if [[ -L "$info" || ( -e "$info" && ! -f "$info" ) ]]; then
        echo "套件清单不是普通文件：$info" >&2
        return 1
    fi
    if ! bb_install_verify_build_info "${info%/*}/$APP_NAME" "$info" "$scope"; then
        if [[ "$scope" == package ]]; then
            echo "BUILD_INFO.txt 与主程序内置构建记录不符，请重新解压同一份整合包。" >&2
            return 1
        fi
        # 在线更新只替换主程序。不能拿另一版的检查项套用到留存的运行时上。
        echo "安装清单与当前主程序不匹配，按本实例的套件安装标记检查，跳过资源映射。" >&2
        info=""
    fi
    if [[ -f "$info" ]]; then
        # BUILD_INFO 是数据，不能 source。先核实归属，再按 runtimes 顺序输出。
        rows=$(LC_ALL=C awk -F= -v scope="$scope" '
            { sub(/\r$/, "") }
            $1 == "runtimes" {
                if (++lists != 1 || NF != 2) bad = 1
                n = split($2, names, " ")
                if (!n) bad = 1
            }
            $1 ~ /^check_set\./ {
                name = substr($1, 11)
                if (NF != 2 || name in sets) bad = 1
                sets[name] = $2
                count++
            }
            END {
                if (bad || (scope == "package" && !n)) exit 1
                legacy = scope == "installed" && !count
                if (!legacy && count != n) exit 1
                for (i = 1; i <= n; i++) {
                    name = names[i]
                    if (name !~ /^[a-z][a-z0-9_]*$/ || name ~ /^(uv$|biobox$|bb_sdk_)/ || seen[name]++) exit 1
                    if (!legacy && !(name in sets)) exit 1
                    id = sets[name]
                    if (id != "" && id !~ ("^" name "[.][a-zA-Z0-9_.-]+$")) exit 1
                    if (legacy) print name
                    else print name "=" id
                }
            }
        ' "$info") || { echo "套件名单或资源映射无效：$info" >&2; return 1; }
    fi
    if [[ -n "$rows" ]]; then
        while IFS='=' read -r app set_id; do
            RUNTIME_APPS+=("$app")
            BB_INSTALL_CHECK_SETS+=("$set_id")
        done <<< "$rows"
    elif [[ "$scope" == package ]]; then
        echo "安装包缺少套件清单：$info" >&2
        return 1
    else
        # 更早的安装没有 runtimes，只认本实例中名称和安装标记相符的套件。
        for marker in "$RUNTIME_DIR"/*/.installed_by; do
            [[ -f "$marker" && ! -L "$marker" ]] || continue
            app=${marker%/*}
            app=${app##*/}
            [[ "$app" =~ ^[a-z][a-z0-9_]*$ && "$(<"$marker")" == "$app" ]] || continue
            case "$app" in uv|biobox|bb_sdk_*) continue ;; esac
            RUNTIME_APPS+=("$app")
            BB_INSTALL_CHECK_SETS+=("")
        done
    fi
    if [[ "$scope" == installed && -n "$info" && "$rows" != *=* ]]; then
        echo "旧安装未记录资源检查项，本次仅报告服务和运行环境。"
    fi
}

function bb_install_runtime_dirs_ok() {
    local app
    for app in "$@"; do
        if [[ -L "$RUNTIME_DIR" || -L "$RUNTIME_DIR/$app" || -L "$RUNTIME_DIR/$app/releases" ]]; then
            echo "运行时目录含符号链接，无法确认 $app 归属。" >&2
            return 1
        fi
    done
}

function runtime_pkg_ok() {
    local app file
    for app in "$@"; do
        file="$SCRIPT_DIR/runtime/$app/install_$app.sh"
        if [[ ! -f "$file" || ! -s "$file" || -L "$file" || -L "$SCRIPT_DIR/runtime/$app" || -L "$SCRIPT_DIR/runtime" ]]; then
            echo "套件安装脚本缺失或不可用：runtime/${app}/install_${app}.sh" >&2
            return 1
        fi
        bb_install_verify_runtime_info "$app" || return 1
    done
}

function bb_install_check_host() {
    # 整合包只检查宿主。工具由各套件在自己的实际版本目录准备。
    as_owner env -u HOST_ENV_PREFIX CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}" \
        bash "$SCRIPT_DIR/check_host_env.sh" check
}

# 整合模式：显式把运行时目录传给 install_<app>.sh（<APP>_PREFIX），覆盖调用者环境里的同名变量，
# 不使用独立模式的默认目录 ~/.local/share/<app>
function runtime_cmd() {
    local app=$1
    shift
    local prefix_var
    case "$1" in
        install|update|--prepare|--activate|--keep-downloads) bb_install_verify_runtime_info "$app" || return 1 ;;
    esac
    prefix_var="$(echo "${app}" | tr 'a-z' 'A-Z')_PREFIX"
    as_owner env "${prefix_var}=${RUNTIME_DIR}/${app}" BIOBOX_PREFIX="${APP_DIR}" bash "${SCRIPT_DIR}/runtime/${app}/install_${app}.sh" "$@"
}

function runtime_installed() {
    [[ -f "${RUNTIME_DIR}/$1/.installed_by" && -L "${RUNTIME_DIR}/$1/current" ]]
}

function bb_install_runtime_version() {
    local link="${RUNTIME_DIR}/$1/${2:-current}"
    if [[ -L "${link}" ]]; then
        basename "$(readlink "${link}")"
    fi
}

function bb_install_snapshot_runtime_links() {
    local app
    RUNTIME_SNAPSHOT_APPS=("$@")
    RUNTIME_SNAPSHOT_CURRENTS=()
    RUNTIME_SNAPSHOT_PREVIOUS=()
    BB_INSTALL_BACKUPS=()
    for app in "$@"; do
        RUNTIME_SNAPSHOT_CURRENTS+=("$(bb_install_runtime_version "$app")")
        RUNTIME_SNAPSHOT_PREVIOUS+=("$(bb_install_runtime_version "$app" previous)")
    done
}

# 只保存切换会覆盖的两个入口和回退链接。旧包可能缺文件或以相对链接作为入口。
function bb_install_backup_runtime() {
    local app=$1 dest=$2 dir="$RUNTIME_DIR/$1" file
    [[ ! -L "$dir/bin" ]] || return 1
    mkdir -p "$dest/bin" || return 1
    for file in previous bin/runtime_env.sh "bin/$app-run"; do
        if [[ -L "$dir/$file" || -e "$dir/$file" ]]; then
            [[ -L "$dir/$file" || -f "$dir/$file" ]] || return 1
            cp -a "$dir/$file" "$dest/$file" || return 1
        fi
    done
}

# 切换可能停在 install_entry 中途，即使 current 没变也要恢复入口。
function bb_install_restore_runtime() {
    local app=$1 src=$2 before=$3 prev=$4 dir="$RUNTIME_DIR/$1" file
    bb_install_runtime_dirs_ok "$app" || return 1
    [[ -d "$src/bin" && ! -L "$dir/bin" && "$(readlink "$dir/current")" == "releases/$before" ]] || return 1
    if [[ -L "$dir/previous" || -e "$dir/previous" ]]; then
        [[ "$(readlink "$dir/previous")" == "releases/$before" ||
           "$(readlink "$dir/previous")" == "releases/$prev" ]] || return 1
    fi
    for file in previous bin/runtime_env.sh "bin/$app-run"; do
        if [[ -L "$src/$file" || -f "$src/$file" ]]; then
            mv -T "$src/$file" "$dir/$file" || return 1
        else
            rm -f -- "$dir/$file" || return 1
        fi
    done
    bb_install_runtime_links_match "$app" "$before" "$prev"
}

function restore_updated_runtimes() {
    local i app before now rc=0
    for i in "${!RUNTIME_SNAPSHOT_APPS[@]}"; do
        app="${RUNTIME_SNAPSHOT_APPS[$i]}"
        before="${RUNTIME_SNAPSHOT_CURRENTS[$i]}"
        now="$(bb_install_runtime_version "$app")"
        if [[ "$now" == "$before" ]]; then
            [[ -n "${BB_INSTALL_BACKUPS[i]:-}" ]] || continue
        elif [[ "${1:-}" == rollback ]]; then
            # 菜单 4 已消耗 previous，只能按本次快照恢复，不能再做一次默认回退。
            if [[ "$now" != "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" ]] || ! runtime_cmd "$app" rollback --restore "$before" "$now"; then
                echo "$app 恢复到操作前的版本 $before 失败。" >&2
                rc=1
            fi
        elif [[ -n "${BB_INSTALL_PREPARED[i]:-}" && "$now" != "${BB_INSTALL_PREPARED[i]}" ]]; then
            echo "$app 当前版本与本次切换目标不符，取消恢复。" >&2
            rc=1
        elif [[ -n "$before" && -L "$RUNTIME_DIR/$app/previous" && "$(readlink "$RUNTIME_DIR/$app/previous")" == "releases/$before" ]]; then
            if ! runtime_cmd "${app}" rollback; then
                echo "$app 恢复到操作前的版本 $before 失败。" >&2
                rc=1
            fi
        elif [[ -z "${before}" ]] && runtime_installed "${app}"; then
            if ! runtime_cmd "${app}" uninstall; then
                echo "${app}: uninstall after failed install did not succeed"
                rc=1
            fi
        else
            echo "$app 当前版本已变化，无法恢复到操作前的版本 ${before:-无}。" >&2
            rc=1
        fi
        now="$(bb_install_runtime_version "$app")"
        if [[ "${now}" != "${before}" ]]; then
            echo "${app}: current is ${now:-none}, wanted ${before:-none}"
            rc=1
        elif [[ -n "${BB_INSTALL_BACKUPS[i]:-}" ]] &&
             ! bb_install_restore_runtime "$app" "${BB_INSTALL_BACKUPS[i]}" "$before" "${RUNTIME_SNAPSHOT_PREVIOUS[i]}"; then
            echo "$app 的回退链接或命令入口恢复失败。" >&2
            rc=1
        fi
    done
    return ${rc}
}

function restore_previous_update() {
    local restore_rc=0
    restore_updated_runtimes || restore_rc=1
    if [[ -n "$BB_INSTALL_INFO_BAK" ]]; then
        mv -f "$BB_INSTALL_INFO_BAK" "$APP_DIR/BUILD_INFO.txt" || restore_rc=1
    elif [[ "$BB_INSTALL_INFO_NEW" == 1 ]]; then
        rm -f -- "$APP_DIR/BUILD_INFO.txt" || restore_rc=1
    fi
    if [[ -n "${BINARY_BAK:-}" ]]; then
        echo "恢复备份二进制 ${BINARY_BAK} → ${APP_DIR}/${APP_NAME}"
        mv -f "${BINARY_BAK}" "${APP_DIR}/${APP_NAME}" || restore_rc=1
        if [[ "$(id -u)" -eq 0 ]]; then
            chown "${INSTALL_USER}:${INSTALL_GROUP}" "${APP_DIR}/${APP_NAME}" || restore_rc=1
        fi
        BINARY_BAK=""
    fi
    if [[ -n "${UNIT_BAK:-}" ]]; then
        echo "恢复备份用户单元 ${UNIT_BAK} → ${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
        mv -f "${UNIT_BAK}" "${SYSTEMD_PATH}/${BB_INSTALL_UNIT}" || restore_rc=1
        if [[ "$(id -u)" -eq 0 ]]; then
            chown "${INSTALL_USER}:${INSTALL_GROUP}" "${SYSTEMD_PATH}/${BB_INSTALL_UNIT}" || restore_rc=1
        fi
        UNIT_BAK=""
        systemctl_user daemon-reload || restore_rc=1
    fi
    if [[ $restore_rc -ne 0 ]]; then
        echo "runtime restore incomplete; not starting ${APP_NAME} with a mixed runtime, binary or BUILD_INFO.txt" >&2
        return 1
    fi
    echo "runtimes restored; restarting previous service"
    if ! bb_install_start_checked; then
        echo "已恢复更新前的文件，但原服务启动失败，请用菜单 5 检查。" >&2
        return 1
    fi
    BB_INSTALL_KEEP_BACKUP=0
}

# 首装和更新都先准备所有套件，避免后一个失败时卸载前一个。
# 兼容仍会在环境安装前返回 10 的旧套件，不能把这种情况报告为已安装。
function bb_install_prepare_runtimes() {
    local app action id i rc=0
    BB_INSTALL_PENDING_APPS=()
    BB_INSTALL_PREPARE_FAILED=1
    bb_install_snapshot_runtime_links "${RUNTIME_APPS[@]}"
    owner_mkdir "${RUNTIME_DIR}" || return 1
    for i in "${!RUNTIME_APPS[@]}"; do
        app=${RUNTIME_APPS[i]}
        rc=0
        if runtime_installed "$app"; then action=update; else action=install; fi
        id=$(runtime_cmd "$app" --prepare "$action") || rc=$?
        if [[ ${rc} -eq ${RESOURCE_NOT_READY_RC} ]]; then
            BB_INSTALL_PENDING_APPS+=("$app")
        elif [[ ${rc} -ne 0 ]]; then
            return ${rc}
        elif [[ ! "$id" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ || ! -d "$RUNTIME_DIR/$app/releases/$id" ||
                -L "$RUNTIME_DIR/$app/releases/$id" ]]; then
            echo "$app 未返回有效的运行环境目录。" >&2
            return 1
        else
            BB_INSTALL_PREPARED[i]="$id"
        fi
    done
    BB_INSTALL_PREPARE_FAILED=0
    if (( ${#BB_INSTALL_PENDING_APPS[@]} )); then
        return ${RESOURCE_NOT_READY_RC}
    fi
    return 0
}

# 中止准备或恢复完成后，只清理本次候选目录，保留仍被引用的版本。
function bb_install_discard_prepared() {
    local i app id dir
    for i in "${!BB_INSTALL_PREPARED[@]}"; do
        app=${RUNTIME_APPS[i]}
        id=${BB_INSTALL_PREPARED[i]}
        dir="$RUNTIME_DIR/$app/releases/$id"
        [[ "$id" != "${RUNTIME_SNAPSHOT_CURRENTS[i]}" && -d "$dir" && ! -L "$dir" ]] || continue
        bb_install_runtime_dirs_ok "$app" || continue
        [[ ! "$dir" -ef "$RUNTIME_DIR/$app/current" && ! "$dir" -ef "$RUNTIME_DIR/$app/previous" ]] || continue
        if [[ ${BB_INSTALL_PREPARE_FAILED:-0} == 1 && -d "$dir/runtime/uv/cache" ]]; then
            runtime_cmd "$app" --keep-downloads "$id" ||
                echo "$app 的下载缓存未能保留，重试时需重新准备。" >&2
        fi
        as_owner rm -rf -- "$dir" || echo "未能清理 $app 的候选目录 $dir" >&2
    done
}

function bb_install_activate_prepared() {
    local i app changed=${2:-0}
    for i in "${!BB_INSTALL_PREPARED[@]}"; do
        app=${RUNTIME_APPS[i]}
        if [[ -n "${RUNTIME_SNAPSHOT_CURRENTS[i]}" ]]; then
            BB_INSTALL_BACKUPS[i]="$1/runtime/$app"
        fi
        runtime_cmd "$app" --activate "${BB_INSTALL_PREPARED[i]}" "${RUNTIME_SNAPSHOT_CURRENTS[i]}" || return 1
        # 部分套件换版时，未换版套件的 previous 属于更早一次更新，不能被菜单 4 一起回退。
        # 链接已备份，失败时由 restore_updated_runtimes 还原，目录等重启成功后再清理。
        if [[ "$changed" == 1 && "${BB_INSTALL_PREPARED[i]}" == "${RUNTIME_SNAPSHOT_CURRENTS[i]}" &&
              -n "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" ]]; then
            bb_install_runtime_links_match "$app" "${BB_INSTALL_PREPARED[i]}" "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" || return 1
            as_owner unlink "$RUNTIME_DIR/$app/previous" || return 1
        fi
    done
}

# 只回收本次更新淘汰的旧工具。核对磁盘上所有套件，包含新包未列出的旧套件。
function bb_install_prune_legacy_uv() (
    local tools="$RUNTIME_DIR/uv" dir release entry
    [[ -d "$tools" && ! -L "$tools" && ! -L "$RUNTIME_DIR" && -x "$tools/uv" && -d "$tools/python" &&
       -r "$tools" && -r "$RUNTIME_DIR" ]] || return 0
    shopt -s dotglob nullglob
    for entry in "$tools"/*; do
        [[ ! -L "$entry" ]] || return 0
        case "${entry##*/}" in
            uv|uvx) [[ -f "$entry" ]] || return 0 ;;
            python|cache) [[ -d "$entry" ]] || return 0 ;;
            *) return 0 ;;
        esac
    done
    source "$SCRIPT_DIR/check_host_env.sh" || return 0
    for dir in "$RUNTIME_DIR"/*; do
        [[ "$dir" != "$tools" ]] || continue
        [[ ! -L "$dir" && -f "$dir/.installed_by" && ! -L "$dir/.installed_by" && -L "$dir/current" &&
           "$(<"$dir/.installed_by")" == "${dir##*/}" && -r "$dir/releases" && -d "$dir/releases" && ! -L "$dir/releases" ]] || return 0
        for entry in "$dir/current" "$dir/previous"; do
            [[ -e "$entry" || -L "$entry" ]] || continue
            [[ -L "$entry" && -d "$entry" && "$(readlink "$entry")" =~ ^releases/[^./][^/]*$ ]] || return 0
        done
        for release in "$dir/releases"/*; do
            [[ -d "$release" && ! -L "$release" && -f "$release/BUILD_INFO.txt" && ! -L "$release/BUILD_INFO.txt" ]] || return 0
            grep -Fxq 'uv_scope=release' "$release/BUILD_INFO.txt" || return 0
            bb_host_check_venv "$release" "$release/venv" || return 0
        done
    done
    as_owner rm -rf -- "$tools" || { echo "旧工具未能清理，已保留现有运行环境。" >&2; return 0; }
    echo "已清理不再被保留版本使用的旧 runtime/uv。"
)

function bb_install_service_status_hint() {
    if [[ "$(id -u)" -eq 0 ]]; then
        echo "service status: systemctl --machine=${INSTALL_USER}@.host --user status ${BB_INSTALL_UNIT%.service} --no-pager"
    else
        echo "service status: systemctl --user status ${BB_INSTALL_UNIT%.service} --no-pager"
    fi
}

# 菜单只读核对当前版本和解释器归属，不运行套件入口或全量依赖检查。
function bb_install_runtime_ready() (
    local app=$1 dir="$RUNTIME_DIR/$1" target rel
    runtime_installed "$app" && bb_install_runtime_dirs_ok "$app" || return 1
    [[ ! -L "$dir/.installed_by" && "$(<"$dir/.installed_by")" == "$app" && -x "$dir/bin/$app-run" ]] || return 1
    target=$(readlink "$dir/current") || return 1
    [[ "$target" =~ ^releases/[^./][^/]*$ && ! -L "$dir/$target" && -x "$dir/$target/venv/bin/$app" ]] || return 1
    rel=$(readlink -f "$dir/$target") || return 1
    source "$SCRIPT_DIR/check_host_env.sh" || return 1
    bb_host_release_tool_root "$rel" "$APP_DIR" >/dev/null
)

function bb_install_report() {
    local i app set_id attempt runtime_ok summary_rc env_key needs_recheck=0
    echo
    if service_active; then
        echo "用户级服务 ${BB_INSTALL_UNIT} 正在运行。"
        # 首次启动由服务生成配置。状态查询不与服务抢写默认配置。
        for attempt in {1..20}; do
            [[ -s "$APP_DIR/conf/config.yaml" ]] && break
            sleep 0.1
        done
    else
        echo "未确认 ${BB_INSTALL_UNIT} 正在运行。"
    fi
    bb_install_service_status_hint
    for i in "${!RUNTIME_APPS[@]}"; do
        app=${RUNTIME_APPS[i]}
        set_id=${BB_INSTALL_CHECK_SETS[i]}
        if [[ " ${BB_INSTALL_PENDING_APPS[*]-} " == *" $app "* ]]; then
            echo "$app 运行环境未安装完成（旧套件退出码 ${RESOURCE_NOT_READY_RC}）。"
            if [[ -z "$set_id" ]]; then
                echo "  $app 未声明资源检查项，请保留解压目录并核对该套件的安装日志。"
                continue
            fi
            printf '  查看缺项  %q resource --root %q status %q\n' "${APP_DIR}/${APP_NAME}" "${APP_DIR}" "$set_id"
            echo "  请按该集合的实际检查结果处理。仅在允许准备时由管理员确认。"
            printf '  请保留解压目录。确认资源状态为 ready 后，重新运行 %q，选择 2 更新，补完运行环境。\n' "${SCRIPT_DIR}/install_${APP_NAME}.sh"
            continue
        fi
        runtime_ok=0
        if bb_install_runtime_ready "$app"; then
            runtime_ok=1
            echo "$app 运行环境已安装，当前版本 $(bb_install_runtime_version "$app")。"
        else
            echo "$app 运行环境未就绪，对应功能暂不可用。"
        fi
        [[ -n "$set_id" ]] || continue
        if [[ -x "$APP_DIR/$APP_NAME" && -s "$APP_DIR/conf/config.yaml" ]]; then
            summary_rc=0
            env_key="$(echo "$app" | tr 'a-z' 'A-Z')_ENV_FILE"
            as_owner env -u "$env_key" "$APP_DIR/$APP_NAME" resource --root "$APP_DIR" status "$set_id" --summary </dev/null || summary_rc=$?
            case "$summary_rc" in
                0) continue ;;
                3)
                    if [[ $runtime_ok -eq 1 ]]; then
                        needs_recheck=1
                    fi
                    ;;
                1) echo "  $set_id 资源检查失败（退出码 1），请核对配置和文件校验结果。" ;;
                *) echo "  $set_id 资源状态命令异常退出（退出码 ${summary_rc}），状态尚未确认。" ;;
            esac
            printf '  查看详情  %q resource --root %q status %q\n' "$APP_DIR/$APP_NAME" "$APP_DIR" "$set_id"
        else
            echo "$app 资源状态尚未确认。"
        fi
    done
    if [[ $needs_recheck -eq 1 ]]; then
        echo "运行环境已安装的套件仅缺资源时，无需再次安装或更新。管理员可在管理页的「资源管理」查看详情。"
        echo "本机命令读取磁盘配置。仅资源文件变化时刷新复查。若修改了服务配置，请重启对应的用户服务后再复查。"
    fi
}

function check_legacy_path() {
    local path=$1 desc=$2 target=""
    if [[ -L "${path}" ]]; then
        target=$(readlink "${path}" 2>/dev/null || true)
        if [[ -e "${path}" ]]; then
            echo "[legacy-preflight] detected ${desc} symlink (identity: bb_service): ${path} -> ${target}" >&2
        else
            echo "[legacy-preflight] detected dangling ${desc} symlink (identity: bb_service): ${path} -> ${target}" >&2
        fi
        return 0
    elif [[ -e "${path}" ]]; then
        echo "[legacy-preflight] detected ${desc} (identity: bb_service): ${path}" >&2
        return 0
    fi
    return 1
}

# 只读检查历史 bb_service 系统安装，不把「用户级单元目录尚不存在」当成失败。
function legacy_identity_preflight() {
    local legacy_app="bb_service"
    local legacy_dir="/${legacy_app}"
    local legacy_unit="${legacy_app}.service"
    local blocked=0
    local had_nullglob=0
    local p show_out show_rc load_state="" active_state="" unit_file_state="" line cfg_text=""
    local system_unit_dirs=("/etc/systemd/system" "/lib/systemd/system" "/usr/lib/systemd/system")

    if [[ ! -r / ]]; then
        echo "[legacy-preflight] cannot read /; unable to verify whether legacy ${legacy_dir} exists" >&2
        blocked=1
    fi

    if ! command -v systemctl >/dev/null 2>&1; then
        echo "[legacy-preflight] systemctl not found; cannot verify whether legacy ${legacy_unit} exists or is active" >&2
        blocked=1
    fi

    if check_legacy_path "${legacy_dir}" "legacy directory"; then
        blocked=1
        if [[ -d "${legacy_dir}" && ! -r "${legacy_dir}" ]]; then
            echo "[legacy-preflight] legacy directory is unreadable: ${legacy_dir}" >&2
        fi
    fi

    for p in "${legacy_dir}/data/bb_service.db" "${legacy_dir}/data/protenix_service.db" "${APP_DIR}/data/bb_service.db" "${APP_DIR}/data/protenix_service.db"; do
        if check_legacy_path "${p}" "legacy database"; then
            blocked=1
        fi
    done

    if [[ -e "${APP_DIR}/data" && ! -r "${APP_DIR}/data" ]]; then
        echo "[legacy-preflight] data directory unreadable (${APP_DIR}/data); cannot verify absence of legacy database" >&2
        blocked=1
    fi

    if [[ -L "${APP_DIR}/conf/${configFIleName}" || -e "${APP_DIR}/conf/${configFIleName}" ]]; then
        if [[ ! -r "${APP_DIR}/conf/${configFIleName}" ]]; then
            echo "[legacy-preflight] existing config unreadable (${APP_DIR}/conf/${configFIleName}); cannot verify legacy DB/path references" >&2
            blocked=1
        else
            cfg_text=$(<"${APP_DIR}/conf/${configFIleName}")
            if [[ "${cfg_text}" == *"bb_service.db"* || "${cfg_text}" == *"protenix_service.db"* || "${cfg_text}" == *"/bb_service"* ]]; then
                echo "[legacy-preflight] existing config references legacy identity bb_service/protenix_service.db: ${APP_DIR}/conf/${configFIleName}" >&2
                blocked=1
            fi
        fi
    fi

    shopt -q nullglob && had_nullglob=1 || true
    shopt -s nullglob
    for p in \
        "${system_unit_dirs[0]}/${legacy_unit}" \
        "${system_unit_dirs[0]}/${legacy_unit}.d" \
        "${system_unit_dirs[0]}"/*.wants/"${legacy_unit}" \
        "${system_unit_dirs[0]}"/*.requires/"${legacy_unit}" \
        "${system_unit_dirs[1]}/${legacy_unit}" \
        "${system_unit_dirs[1]}/${legacy_unit}.d" \
        "${system_unit_dirs[2]}/${legacy_unit}" \
        "${system_unit_dirs[2]}/${legacy_unit}.d"; do
        if check_legacy_path "${p}" "legacy systemd unit artifact"; then
            blocked=1
        fi
    done
    if [[ ${had_nullglob} -eq 0 ]]; then
        shopt -u nullglob
    fi

    if command -v systemctl >/dev/null 2>&1; then
        set +e
        show_out=$(systemctl show -p LoadState,ActiveState,UnitFileState -- "${legacy_unit}" 2>&1)
        show_rc=$?
        set -e
        if [[ ${show_rc} -ne 0 ]]; then
            echo "[legacy-preflight] systemctl show failed for ${legacy_unit} (exit=${show_rc}): ${show_out}" >&2
            blocked=1
        else
            while IFS= read -r line; do
                case "${line}" in
                    LoadState=*) load_state="${line#LoadState=}" ;;
                    ActiveState=*) active_state="${line#ActiveState=}" ;;
                    UnitFileState=*) unit_file_state="${line#UnitFileState=}" ;;
                esac
            done <<< "${show_out}"
            if [[ -z "${load_state}" || -z "${active_state}" ]]; then
                echo "[legacy-preflight] systemctl show returned incomplete state for ${legacy_unit} (LoadState='${load_state}', ActiveState='${active_state}'); refusing to assume absent" >&2
                blocked=1
            elif [[ "${load_state}" != "not-found" || "${active_state}" != "inactive" || ( -n "${unit_file_state}" && "${unit_file_state}" != "not-found" ) ]]; then
                echo "[legacy-preflight] detected legacy systemd unit ${legacy_unit} (LoadState=${load_state}, ActiveState=${active_state}, UnitFileState=${unit_file_state:-none})" >&2
                blocked=1
            fi
        fi
    fi

    if [[ ${blocked} -ne 0 ]]; then
        echo "[legacy-preflight] refusing ${APP_NAME} install/update: legacy bb_service installation/unit/database detected or state undetermined." >&2
        echo "[legacy-preflight] no legacy service, directory, or database was stopped, deleted, or migrated automatically." >&2
        echo "[legacy-preflight] stop/disable bb_service.service and explicitly migrate or archive legacy /bb_service data before installing or updating ${APP_NAME}." >&2
        return 1
    fi
    return 0
}

function service_active() {
    systemctl_user is-active --quiet "${BB_INSTALL_UNIT}" 2>/dev/null
}

function bb_install_detect() {
    local binary="${APP_DIR}/${APP_NAME}" unit="${SYSTEMD_PATH}/${BB_INSTALL_UNIT}" app
    BB_INSTALL_STATE=incomplete
    if [[ -e "$binary" || -L "$binary" || -e "$unit" || -L "$unit" ]]; then
        if [[ ! -f "$binary" || ! -s "$binary" || ! -x "$binary" || -L "$binary" ]]; then
            echo "安装不完整：主程序缺失或不可用 $binary" >&2
        elif [[ ! -f "$unit" || -L "$unit" ]]; then
            echo "安装不完整：用户单元缺失或不可用 $unit" >&2
        elif bb_install_require_unit; then
            BB_INSTALL_STATE=installed
            echo "已安装 ${APP_NAME}，目录 $APP_DIR"
            as_owner "$binary" version </dev/null || echo "无法读取当前主程序版本" >&2
        fi
        return 0
    fi
    if ! bb_install_unit_loaded absent; then
        echo "无法确认 $BB_INSTALL_UNIT 未被占用，请核对用户管理器和 $unit" >&2
        return
    fi
    # 当前包可能增减套件，残留安装按本地标记判断。
    for app in "$RUNTIME_DIR"/*; do
        app=${app##*/}
        if runtime_installed "$app"; then
            echo "安装不完整：仅发现 $app 运行时，请核对 $APP_DIR" >&2
            return
        fi
    done
    BB_INSTALL_STATE=absent
    echo "未安装 ${APP_NAME}，目录 $APP_DIR"
    if [[ "$BB_INSTALL_HAS_PEER" == 1 ]]; then
        echo "该用户还有其他 bioBox 单元。并行运行前请在本套 conf/config.yaml 配置独立端口。"
    fi
}

function bb_install_confirm() {
    local answer
    printf '%s [y/N] ' "$1"
    if IFS= read -r answer; then
        case "$answer" in
            y|Y|ye|[yY][eE][sS]) return 0 ;;
        esac
    fi
    echo "已取消，安装脚本已保留。"
    return 1
}

UPDATE_LIST_NAME=UPDATE_LIST.txt
UPDATE_NOTES_NAME=UPDATE_NOTES.txt

# 固定单元兼容未记录主程序摘要的旧包。新包在打包时核验声明并记录主程序 SHA-256。
function bb_install_verify_unit_binary() {
    local binary=$1 actual
    if [[ ! -f "$binary" || ! -s "$binary" || -L "$binary" ]]; then
        echo "安装包主程序缺失、为空或是链接，停止安装或更新。" >&2
        return 1
    fi
    if [[ -z "$BB_INSTALL_UNIT_BINARY_SHA256" ]]; then
        [[ -z "$BB_INSTALL_RUNTIME_INFO" && "$BB_INSTALL_UNIT" == "$APP_NAME.service" ]] && return 0
        echo "BUILD_INFO.txt 缺少主程序摘要，无法确认包内主程序支持 ${BB_INSTALL_UNIT}。请完整解压支持按目录命名单元的新版整合包后重试。" >&2
        return 1
    fi
    actual=$(sha256sum < "$binary") || return 1
    if [[ "${actual%% *}" != "$BB_INSTALL_UNIT_BINARY_SHA256" ]]; then
        echo "主程序与 BUILD_INFO.txt 中的 SHA-256 摘要不符。请重新解压同一份整合包，勿混用文件。" >&2
        return 1
    fi
}

function bb_install_check_package() {
    local file
    for file in "$APP_NAME" "$APP_NAME.service" "$UPDATE_LIST_NAME" "$UPDATE_NOTES_NAME" BUILD_INFO.txt; do
        if [[ ! -f "$SCRIPT_DIR/$file" || ! -s "$SCRIPT_DIR/$file" ]]; then
            echo "安装包文件缺失或为空：$SCRIPT_DIR/$file" >&2
            return 1
        fi
    done
    BB_INSTALL_LIST_HASHES=$(cd "$SCRIPT_DIR" && sha256sum BUILD_INFO.txt "$UPDATE_LIST_NAME") || return 1
    bb_install_load_runtimes package || return 1
    runtime_pkg_ok "${RUNTIME_APPS[@]}" || return 1
    if ! awk '{ sub(/\r$/, "") } $0 == "BUILD_INFO.txt" { n++ } END { exit n != 1 }' "$SCRIPT_DIR/$UPDATE_LIST_NAME"; then
        echo "$UPDATE_LIST_NAME 必须包含且只包含一条 BUILD_INFO.txt。" >&2
        return 1
    fi
    BB_INSTALL_UNIT_BINARY_SHA256=$(LC_ALL=C awk -F= '
        $1 == "user_unit_by_prefix_binary_sha256" {
            sub(/\r$/, "")
            if (++count != 1 || NF != 2 || length($2) != 64 || $2 ~ /[^0-9a-f]/) exit 1
            print $2
        }
    ' "$SCRIPT_DIR/BUILD_INFO.txt") || {
        echo "BUILD_INFO.txt 的主程序摘要重复或无效，停止安装或更新。" >&2
        return 1
    }
    bb_install_verify_unit_binary "$SCRIPT_DIR/$APP_NAME"
}

function copy_file_as_owner() {
    local src=$1 dest=$2 mode=${3:-0644}
    owner_mkdir "$(dirname "${dest}")" || return 1
    if [[ "$(id -u)" -eq 0 ]]; then
        command install -o "${INSTALL_USER}" -g "${INSTALL_GROUP}" -m "${mode}" "${src}" "${dest}"
    else
        cp -f "${src}" "${dest}" || return 1
        chmod "${mode}" "${dest}"
    fi
}

function bb_install_cleanup_staged() {
    local staged=$1
    if (( BB_INSTALL_KEEP_BACKUP )); then
        echo "更新未完整结束，已保留本次暂存目录 $staged，请核对服务与版本后处理。" >&2
        return
    fi
    bb_install_discard_prepared
    rm -f -- "$staged/$APP_NAME" "$staged/BUILD_INFO.txt" "$staged/$UPDATE_LIST_NAME"
    rm -rf -- "$staged/runtime"
    rmdir -- "$staged"
}

# 停服、安装套件前固定主程序及其清单。子 shell 只清理本次副本，保留安装或更新的退出码。
function bb_install_apply_package() (
    local staged BB_INSTALL_KEEP_BACKUP=0 BB_INSTALL_PREPARE_FAILED=0
    local -a BB_INSTALL_PREPARED=() BB_INSTALL_BACKUPS=()
    bb_install_check_package || return 1
    bb_install_runtime_dirs_ok "${RUNTIME_APPS[@]}" || return 1
    bb_install_check_host || return
    [[ -d "$APP_DIR" ]] || owner_mkdir "$APP_DIR" || return 1
    if [[ "$BB_INSTALL_STATE" == absent ]]; then
        bb_install_lock || return 1
        bb_install_detect >/dev/null || return 1
        [[ "$BB_INSTALL_STATE" == absent ]] || { echo "安装目录状态已变化，已取消本次安装。" >&2; return 1; }
    fi
    staged=$(mktemp -d "$APP_DIR/.$APP_NAME.XXXXXXXX") || return 1
    trap 'bb_install_cleanup_staged "$staged"' EXIT
    copy_file_as_owner "$SCRIPT_DIR/$APP_NAME" "$staged/$APP_NAME" 0755 || return 1
    copy_file_as_owner "$SCRIPT_DIR/BUILD_INFO.txt" "$staged/BUILD_INFO.txt" || return 1
    cp "$SCRIPT_DIR/$UPDATE_LIST_NAME" "$staged/$UPDATE_LIST_NAME" || return 1
    bb_install_verify_unit_binary "$staged/$APP_NAME" || return 1
    if ! (cd "$staged" && sha256sum --quiet -c - <<< "$BB_INSTALL_LIST_HASHES"); then
        echo "准备期间 BUILD_INFO.txt 或 $UPDATE_LIST_NAME 已变化，请完整解压同一份整合包后重试。" >&2
        return 1
    fi
    case "$BB_INSTALL_STATE" in
        installed) updateBinary "$staged" ;;
        absent) install "$staged" ;;
        *) return 1 ;;
    esac
)

function update_rel_protected() {
    local rel=$1
    case "${rel}" in
        conf|conf/*|*/conf|*/conf/*) return 0 ;;
        config.yaml|*/config.yaml) return 0 ;;
        *.env) return 0 ;;
        data|data/*|logs|logs/*|runtime|runtime/*|example_test|example_test/*) return 0 ;;
        install_"${APP_NAME}".sh|check_host_env.sh|prepare_runtime_tools.sh) return 0 ;;
    esac
    return 1
}

function update_rel_safe() {
    local rel=$1
    if [[ -z "${rel}" || "${rel}" == /* || "${rel}" == *..* ]]; then
        echo "unsafe update path: ${rel}" >&2
        return 1
    fi
    return 0
}

# 按发布包 UPDATE_LIST.txt 更新必要文件。配置类即使被误写入清单也不覆盖。
# $1=1 时备份用户单元和主程序清单，失败时随二进制恢复。$2 是经复核的暂存目录。
function apply_update_list() {
    local backup_unit=${1:-0} staged=$2
    local list="$staged/$UPDATE_LIST_NAME"
    local notes="${SCRIPT_DIR}/${UPDATE_NOTES_NAME}"
    local line rel mode backup
    local saw_binary=0
    [[ -s "${list}" ]] || { echo "missing or empty update list: ${list}"; return 1; }
    [[ -s "${notes}" ]] || { echo "missing or empty update notes: ${notes}"; return 1; }
    while IFS= read -r line || [[ -n "${line}" ]]; do
        line="${line%$'\r'}"
        [[ -n "${line}" ]] || continue
        [[ "${line}" == \#* ]] && continue
        rel="${line}"
        update_rel_safe "${rel}" || return 1
        if update_rel_protected "${rel}"; then
            echo "skip protected config path listed in ${UPDATE_LIST_NAME}: ${rel}（不覆盖 ${APP_DIR}/${rel}）"
            continue
        fi
        if [[ "$rel" == BUILD_INFO.txt && "$backup_unit" == 1 ]]; then
            if [[ -f "$APP_DIR/$rel" ]]; then
                backup=$(mktemp "$APP_DIR/.BUILD_INFO.XXXXXXXX") || return 1
                if ! mv -f "$APP_DIR/$rel" "$backup"; then
                    rm -f -- "$backup"
                    return 1
                fi
                BB_INSTALL_INFO_BAK="$backup"
            else
                BB_INSTALL_INFO_NEW=1
            fi
        fi
        if [[ "${rel}" == "${APP_NAME}.service" ]]; then
            if [[ "${backup_unit}" -eq 1 && -f "${SYSTEMD_PATH}/${BB_INSTALL_UNIT}" && -z "${UNIT_BAK:-}" ]]; then
                backup="${SYSTEMD_PATH}/${BB_INSTALL_UNIT}.bak_${TIMESTAMP}"
                echo "备份用户单元 ${SYSTEMD_PATH}/${BB_INSTALL_UNIT} → ${backup}"
                cp -f "${SYSTEMD_PATH}/${BB_INSTALL_UNIT}" "$backup" || return 1
                UNIT_BAK="$backup"
            fi
            write_user_unit || return 1
            continue
        fi
        if [[ "$rel" == example_datas/ ]]; then
            # 清单逐个列出示例文件，保留运维人员另外放入的文件。
            owner_mkdir "$APP_DIR/example_datas" || return 1
            continue
        fi
        if [[ "${rel}" == */ ]]; then
            rel="${rel%/}"
            [[ -d "${SCRIPT_DIR}/${rel}" ]] || { echo "update list directory missing in package: ${rel}"; return 1; }
            echo "按清单替换目录 ${rel}：${SCRIPT_DIR}/${rel} → ${APP_DIR}/${rel}"
            copy_tree_as_owner "${SCRIPT_DIR}/${rel}" "${APP_DIR}/${rel}"
            continue
        fi
        if [[ "$rel" == "$APP_NAME" || "$rel" == BUILD_INFO.txt ]]; then
            if [[ "$rel" == "$APP_NAME" ]]; then
                [[ "$saw_binary" == 0 ]] || continue
                saw_binary=1
            fi
            echo "更新文件 ${SCRIPT_DIR}/${rel} → ${APP_DIR}/${rel}"
            mv -f "$staged/$rel" "$APP_DIR/$rel" || return 1
            continue
        fi
        [[ -f "${SCRIPT_DIR}/${rel}" ]] || { echo "update list file missing in package: ${rel}"; return 1; }
        mode=0644
        if [[ "$rel" == example_datas/bbcall.sh ]]; then mode=0755; fi
        echo "更新文件 ${SCRIPT_DIR}/${rel} → ${APP_DIR}/${rel}"
        copy_file_as_owner "${SCRIPT_DIR}/${rel}" "${APP_DIR}/${rel}" "${mode}" || return 1
    done < "${list}"
    if [[ "${saw_binary}" -ne 1 ]]; then
        echo "${UPDATE_LIST_NAME} 未列出二进制 ${APP_NAME}，仍更新二进制。"
        echo "更新文件 ${SCRIPT_DIR}/${APP_NAME} → ${APP_DIR}/${APP_NAME}"
        mv -f "$staged/$APP_NAME" "$APP_DIR/$APP_NAME" || return 1
    fi
    echo "已按 ${UPDATE_LIST_NAME} 更新必要文件。配置不自动覆盖，说明见 ${notes}"
}

function install() {
    local runtime_rc=0
    echo "开始安装 ${APP_NAME}：安装目录 ${APP_DIR}，用户单元 ${SYSTEMD_PATH}/${BB_INSTALL_UNIT}，用户 ${INSTALL_USER}"
    owner_mkdir "${APP_DIR}" "${APP_DIR}/logs" "${APP_DIR}/conf" "${APP_DIR}/data"
    bb_install_prepare_runtimes || runtime_rc=$?
    if [[ $runtime_rc -ne 0 && $runtime_rc -ne $RESOURCE_NOT_READY_RC ]]; then
        echo "运行环境准备失败，未启用套件或写入主程序。" >&2
        return 1
    fi

    # 环境准备可能耗时，写入前确认仍无同名单元。
    if [[ -e "$SYSTEMD_PATH/$BB_INSTALL_UNIT" || -L "$SYSTEMD_PATH/$BB_INSTALL_UNIT" ]] || ! bb_install_unit_loaded absent; then
        echo "准备期间用户单元状态发生变化，停止安装。" >&2
        return 1
    fi
    if ! bb_install_activate_prepared "$1"; then
        echo "运行环境切换失败，主程序未写入。" >&2
        restore_updated_runtimes || echo "runtime restore incomplete" >&2
        return 1
    fi
    apply_update_list 0 "$1" || return 1
    if [[ "${HAVE_BOOT_AUTH}" -eq 1 ]]; then
        echo "enable-linger ${INSTALL_USER}（授权开机未登录自启）"
        loginctl enable-linger "${INSTALL_USER}"
    fi
    systemctl_user daemon-reload
    bb_install_require_unit
    systemctl_user enable "${BB_INSTALL_UNIT}"
    systemctl_user start "${BB_INSTALL_UNIT}"
    print_boot_autostart_note
    bb_install_report
    return "$runtime_rc"
}

function updateBinary() {
    if [[ "${HAVE_BOOT_AUTH}" -eq 1 ]]; then
        echo "update 不需要 root，也不会为升级去 sudo 或改动 lingering。继续以 ${INSTALL_USER} 更新用户前缀中的二进制和运行时。"
    fi
    echo "开始更新 ${APP_NAME}：安装目录 ${APP_DIR}，用户单元 ${SYSTEMD_PATH}/${BB_INSTALL_UNIT}，用户 ${INSTALL_USER}"
    local i app runtime_rc=0 BB_INSTALL_INFO_BAK="" BB_INSTALL_INFO_NEW=0 previous_uv=0 changed=0 previous
    if [[ -L "$APP_DIR/BUILD_INFO.txt" || ( -e "$APP_DIR/BUILD_INFO.txt" && ! -f "$APP_DIR/BUILD_INFO.txt" ) ]]; then
        echo "已安装的 BUILD_INFO.txt 不是普通文件，停止更新。" >&2
        return 1
    fi
    BINARY_BAK=""
    UNIT_BAK=""
    bb_install_require_unit || return 1
    echo "准备各套件运行环境，准备完成后再停止服务并切换版本。"
    bb_install_prepare_runtimes || runtime_rc=$?
    if [[ $runtime_rc -ne 0 && $runtime_rc -ne $RESOURCE_NOT_READY_RC ]]; then
        echo "运行环境准备失败，未停止服务或切换版本。" >&2
        return 1
    fi
    bb_install_runtime_dirs_ok "${RUNTIME_APPS[@]}" || return 1
    for i in "${!BB_INSTALL_PREPARED[@]}"; do
        app=${RUNTIME_APPS[i]}
        bb_install_verify_runtime_info "$app" || return 1
        if [[ "$(bb_install_runtime_version "$app")" != "${RUNTIME_SNAPSHOT_CURRENTS[i]}" ||
              ! -d "$RUNTIME_DIR/$app/releases/${BB_INSTALL_PREPARED[i]}" ||
              -L "$RUNTIME_DIR/$app/releases/${BB_INSTALL_PREPARED[i]}" ]]; then
            echo "$app 运行环境在准备期间已变化，取消更新，未停止服务。" >&2
            return 1
        fi
        if [[ -n "${RUNTIME_SNAPSHOT_CURRENTS[i]}" ]]; then
            if [[ "${BB_INSTALL_PREPARED[i]}" != "${RUNTIME_SNAPSHOT_CURRENTS[i]}" ]]; then changed=1; fi
            bb_install_runtime_links_match "$app" "${RUNTIME_SNAPSHOT_CURRENTS[i]}" "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" || return 1
            if ! bb_install_backup_runtime "$app" "$1/runtime/$app"; then
                echo "$app 入口或回退链接备份失败，未停止服务。" >&2
                return 1
            fi
        fi
        if [[ -L "$RUNTIME_DIR/$app/previous" && -x "$RUNTIME_DIR/$app/previous/venv/bin/python" &&
              "$(readlink -f "$RUNTIME_DIR/$app/previous/venv/bin/python" 2>/dev/null)" == "$RUNTIME_DIR/uv/python/"* ]]; then
            previous_uv=1
        fi
    done
    bb_install_require_unit stable || return 1
    bb_install_backup_timestamp || return 1
    systemctl_user stop "${BB_INSTALL_UNIT}" || return 1
    BB_INSTALL_KEEP_BACKUP=1
    if ! bb_install_activate_prepared "$1" "$changed"; then
        echo "运行环境切换失败，主程序未替换。" >&2
        restore_previous_update
        return 1
    fi

    BINARY_BAK="${APP_DIR}/${APP_NAME}.bak_${TIMESTAMP}"
    echo "备份旧二进制 ${APP_DIR}/${APP_NAME} → ${BINARY_BAK}"
    if ! bb_install_require_unit; then
        restore_updated_runtimes || echo "runtime restore incomplete" >&2
        return 1
    elif ! mv "${APP_DIR}/${APP_NAME}" "$BINARY_BAK"; then
        BINARY_BAK=""
        echo "主程序备份失败。" >&2
    elif ! apply_update_list 1 "$1"; then
        echo "更新清单执行失败。" >&2
    elif ! systemctl_user daemon-reload || ! bb_install_require_unit; then
        echo "用户单元重载或归属检查失败。" >&2
    elif ! systemctl_user restart "${BB_INSTALL_UNIT}" || ! service_active; then
        echo "用户单元重启失败或未确认运行。" >&2
        # restart 失败或未确认 active 时，服务仍可能在自动重试。
        if ! bb_install_require_unit || ! systemctl_user stop "$BB_INSTALL_UNIT"; then
            echo "无法确认服务已停止，暂停恢复。请用菜单 5 核对版本和服务。" >&2
            return 1
        fi
    else
        BB_INSTALL_KEEP_BACKUP=0
        if [[ -n "$BB_INSTALL_INFO_BAK" ]]; then
            rm -f -- "$BB_INSTALL_INFO_BAK"
        fi
        for i in "${!BB_INSTALL_PREPARED[@]}"; do
            app=${RUNTIME_APPS[i]}
            previous=${RUNTIME_SNAPSHOT_CURRENTS[i]}
            [[ "$changed" == 1 && -n "$previous" ]] || continue
            if [[ "${BB_INSTALL_PREPARED[i]}" == "$previous" ]]; then
                [[ -n "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" ]] || continue
                previous=""
            fi
            runtime_cmd "$app" --prune "${BB_INSTALL_PREPARED[i]}" "$previous" ||
                echo "$app 已更新，旧版本清理未完成。" >&2
        done
        BB_INSTALL_PREPARED=()
        if (( previous_uv && runtime_rc == 0 )); then bb_install_prune_legacy_uv; fi
        bb_install_report
        return "$runtime_rc"
    fi
    restore_previous_update
    return 1
}

function uninstall() {
    bb_install_require_unit || return 1
    echo "开始卸载 ${APP_NAME}：将停止并禁用用户级单元 ${SYSTEMD_PATH}/${BB_INSTALL_UNIT}，并删除安装目录 ${APP_DIR}"
    systemctl_user disable --now "${BB_INSTALL_UNIT}" || return 1
    echo "删除用户单元文件：${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
    rm -f "${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
    systemctl_user daemon-reload
    echo "删除安装目录：${APP_DIR}（程序、数据、日志、runtime 和权重）"
    rm -rf "${APP_DIR}"
    echo "uninstall ${APP_NAME} success (program, data, and user unit removed from ${APP_DIR})"
    if [[ "$BB_INSTALL_HAS_PEER" == 1 ]]; then
        echo "同一用户还有其他 bioBox 单元，保留该用户的 linger 设置。"
    elif [[ "${HAVE_BOOT_AUTH}" -eq 1 ]]; then
        echo "disable-linger ${INSTALL_USER}（撤掉开机未登录自启）"
        loginctl disable-linger "${INSTALL_USER}"
        echo "已用这次明确授权关闭 lingering（disable-linger ${INSTALL_USER}）。"
    else
        print_uninstall_linger_note
    fi
}

function bb_install_runtime_links_match() {
    local dir="$RUNTIME_DIR/$1"
    if [[ "$2" =~ ^[^./][^/]*$ && ! -L "$dir/releases/$2" && -d "$dir/current" && "$(readlink "$dir/current")" == "releases/$2" ]]; then
        if [[ -z "$3" && ! -e "$dir/previous" && ! -L "$dir/previous" ]]; then
            return 0
        elif [[ "$3" =~ ^[^./][^/]*$ && ! -L "$dir/releases/$3" && -d "$dir/previous" && "$(readlink "$dir/previous")" == "releases/$3" ]]; then
            return 0
        fi
    fi
    echo "$1 运行时链接与预期不符，应为 current=$2、previous=$3。" >&2
    return 1
}

function bb_install_start_checked() {
    bb_install_require_unit && systemctl_user start "$BB_INSTALL_UNIT" && service_active
}

function rollbackRuntime() {
    local i app was_active=0 rc=0 restore_rc=0
    local -a targets=()
    bb_install_load_runtimes installed || return 1
    for i in "${!RUNTIME_APPS[@]}"; do
        app=${RUNTIME_APPS[i]}
        if [[ -L "$RUNTIME_DIR/$app/previous" || -e "$RUNTIME_DIR/$app/previous" ]]; then
            targets+=("$app")
        fi
    done
    if [[ ${#targets[@]} -eq 0 ]]; then
        echo "当前安装没有可回退的运行时。"
        return 0
    fi
    runtime_pkg_ok "${targets[@]}" || return 1
    bb_install_runtime_dirs_ok "${targets[@]}" || return 1
    bb_install_snapshot_runtime_links "${targets[@]}"
    for i in "${!targets[@]}"; do
        app=${targets[i]}
        printf '%s 运行时 %s -> %s\n' "$app" "${RUNTIME_SNAPSHOT_CURRENTS[i]:-未知}" "${RUNTIME_SNAPSHOT_PREVIOUS[i]:-未知}"
    done
    bb_install_confirm "确认回退以上运行时？" || return 0
    for i in "${!targets[@]}"; do
        app=${targets[i]}
        if ! runtime_cmd "$app" status --previous </dev/null ||
           ! bb_install_runtime_links_match "$app" "${RUNTIME_SNAPSHOT_CURRENTS[i]}" "${RUNTIME_SNAPSHOT_PREVIOUS[i]}"; then
            echo "$app 无法回退，服务和运行时保持原状。" >&2
            return 1
        fi
    done
    bb_install_require_unit stable || return 1
    if service_active; then
        was_active=1
        if ! systemctl_user stop "${BB_INSTALL_UNIT}"; then
            echo "停止用户服务失败，未切换运行时。" >&2
            return 1
        fi
    elif [[ $? -ne 3 ]]; then
        # is-active 返回 3 表示服务未运行。查询失败时不能当作已停服。
        echo "无法确认用户服务状态，取消回退。" >&2
        return 1
    fi
    for i in "${!targets[@]}"; do
        app=${targets[i]}
        if ! runtime_cmd "$app" rollback ||
           ! bb_install_runtime_links_match "$app" "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" ""; then
            echo "$app 回退失败，正在恢复操作前的运行时。" >&2
            rc=1
            break
        fi
    done
    if [[ $rc -eq 0 && $was_active -eq 1 ]] && ! bb_install_start_checked; then
        echo "启动用户服务失败，正在恢复操作前的运行时。" >&2
        if ! bb_install_require_unit || ! systemctl_user stop "$BB_INSTALL_UNIT"; then
            echo "无法确认服务已停止，不再切换运行时。请用菜单 5 核对版本和服务。" >&2
            return 1
        fi
        rc=1
    fi
    if [[ $rc -ne 0 ]]; then
        restore_updated_runtimes rollback || restore_rc=1
        for i in "${!targets[@]}"; do
            bb_install_runtime_links_match "${targets[i]}" "${RUNTIME_SNAPSHOT_CURRENTS[i]}" "${RUNTIME_SNAPSHOT_PREVIOUS[i]}" || restore_rc=1
        done
        if [[ $restore_rc -ne 0 ]]; then
            echo "运行时恢复不完整，保持停服。请核对各套件的 current 和 previous 后再启动 $APP_NAME。" >&2
            return 1
        fi
        if [[ $was_active -eq 1 ]] && ! bb_install_start_checked; then
            echo "已恢复操作前的运行时，但启动用户服务失败。请用菜单 5 检查并恢复服务后再重试。" >&2
            return 1
        fi
        echo "已恢复操作前的运行时，本次回退未完成。排除故障后可重试菜单 4。" >&2
    fi
    BB_INSTALL_PENDING_APPS=()
    bb_install_report
    return "$rc"
}

function status() {
    bb_install_detect
    echo "install user: ${INSTALL_USER}"
    echo "install dir: ${APP_DIR}"
    echo "user unit: ${SYSTEMD_PATH}/${BB_INSTALL_UNIT}"
    [[ "$BB_INSTALL_STATE" != incomplete ]] || return 1
    [[ "$BB_INSTALL_STATE" == installed ]] || return 0
    systemctl_user is-active "${BB_INSTALL_UNIT}" || true
    local linger
    linger=$(linger_state)
    if [[ "${linger}" == "yes" ]]; then
        echo "linger: yes (one-time authorization; user units start at boot without login, including after power loss)"
    elif [[ "${linger}" == "no" ]]; then
        echo "linger: no (service is not set up to start at boot without login)"
    else
        echo "linger: unknown (could not query loginctl; not assuming boot autostart is enabled)"
    fi
    BB_INSTALL_PENDING_APPS=()
    bb_install_load_runtimes installed || return 1
    bb_install_report
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0
resolve_install_identity
echo "============================ ${APP_NAME} ============================"
echo "  1、install ${APP_NAME}"
echo "  2、update ${APP_NAME}"
echo "  3、uninstall ${APP_NAME}"
echo "  4、rollback ${APP_NAME} runtime"
echo "  5、status ${APP_NAME}"
echo "======================================================================"
read -r -p "请选择 [1-5] " choose
case "$choose" in
1|2)
    legacy_identity_preflight
    bb_install_detect
    case "$BB_INSTALL_STATE" in
        installed)
            bb_install_lock
            if [[ "$choose" == 1 ]]; then
                echo "已检测到现有安装，将转入菜单 2 更新。"
            fi
            bb_install_confirm "确认使用当前包更新 ${APP_NAME} 主程序和运行时并重启服务？" || exit 0
            ;;
        absent)
            if [[ "$choose" == 2 ]]; then
                echo "请先选择菜单 1 安装 ${APP_NAME}。" >&2
                exit 1
            fi
            ;;
        *) exit 1 ;;
    esac
    bb_install_apply_package
    ;;
3|4)
    bb_install_detect
    [[ "$BB_INSTALL_STATE" == installed ]] || exit 1
    bb_install_lock
    if [[ "$choose" == 4 ]]; then
        rollbackRuntime
        exit $?
    fi
    bb_install_confirm "确认卸载 ${APP_NAME} 并删除整个 ${APP_DIR}（含配置、数据和权重）？" || exit 0
    uninstall
    ;;
5)
    status
    exit $?
    ;;
*)
    echo "Input error, please try again!"
    exit 1
    ;;
esac

# 只有安装、更新或卸载成功才清理本次执行的脚本。
rm -f -- "${BASH_SOURCE[0]}"
