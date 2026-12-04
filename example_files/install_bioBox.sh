#!/bin/bash

set -e

APP_NAME=bioBox
configFIleName=config.yaml

SCRIPT_DIR=$( cd -- "$( dirname "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
PARENT_DIR=$(dirname "${SCRIPT_DIR}")

RUNTIME_APPS=(protenix pxdesign)
RESOURCE_NOT_READY_RC=10

echo "parent dir is:${PARENT_DIR}"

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
    RUNTIME_DIR="${APP_DIR}/runtime"
    export APP_DIR
    export UV_PYTHON_INSTALL_DIR="${RUNTIME_DIR}/uv/python"
    export UV_CACHE_DIR="${RUNTIME_DIR}/uv/cache"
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
    local unit_file="${SYSTEMD_PATH}/${APP_NAME}.service"
    case "${1:-}" in
        stop)
            echo "停止用户级单元 ${APP_NAME}.service（${unit_file}）"
            ;;
        start)
            echo "启动用户级单元 ${APP_NAME}.service（${unit_file}）"
            ;;
        enable)
            echo "启用用户级单元 ${APP_NAME}.service（${unit_file}）"
            ;;
        disable)
            if [[ "${2:-}" == "--now" ]]; then
                echo "停止并禁用用户级单元 ${APP_NAME}.service（${unit_file}）"
            else
                echo "禁用用户级单元 ${APP_NAME}.service（${unit_file}）"
            fi
            ;;
        restart)
            echo "重启用户级单元 ${APP_NAME}.service（${unit_file}）"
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
            command install -d -o "${INSTALL_USER}" -g "${INSTALL_GROUP}" -m 0755 "${d}"
        else
            mkdir -p "${d}"
        fi
    done
}

function write_user_unit() {
    local src="${SCRIPT_DIR}/${APP_NAME}.service"
    local dest="${SYSTEMD_PATH}/${APP_NAME}.service"
    local tmp
    [[ -f "${src}" ]] || { echo "missing unit template: ${src}"; return 1; }
    owner_mkdir "${SYSTEMD_PATH}"
    echo "写入用户单元文件：${dest}（模板：${src}，ExecStart/WorkingDirectory=${APP_DIR}）"
    tmp=$(mktemp "${TMPDIR:-/tmp}/${APP_NAME}.unit.XXXXXX") || return 1
    sed -e "s|__APP_DIR__|${APP_DIR}|g" "${src}" | grep -v -E '^[[:space:]]*User=' > "${tmp}"
    if [[ "$(id -u)" -eq 0 ]]; then
        command install -o "${INSTALL_USER}" -g "${INSTALL_GROUP}" -m 0644 "${tmp}" "${dest}"
    else
        cp -f "${tmp}" "${dest}"
        chmod 0644 "${dest}"
    fi
    rm -f "${tmp}"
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
    echo "已安装用户级 systemd 单元：${SYSTEMD_PATH}/${APP_NAME}.service"
    echo "单元里的 ExecStart / WorkingDirectory 已写成该普通用户下的绝对路径：${APP_DIR}"
    if [[ "${linger}" == "yes" ]]; then
        echo "当前已对该用户开启 lingering。这次授权只需一次：之后机器断电再开机，用户级单元也会在未登录时拉起服务，不必再授权。"
        echo "默认仍然只使用用户级单元，不会改成写 /etc/systemd/system。"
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

resolve_install_identity

function clear_install_files() {
    if [ -d "${PARENT_DIR}" ]; then
        echo "清理发布包：删除 ${PARENT_DIR} 下名为 ${APP_NAME}* 的文件和空目录，并删除发布包目录 ${SCRIPT_DIR}"
        find "${PARENT_DIR}" -type f -name "${APP_NAME}*" -print -exec rm -f {} \;
        find "${PARENT_DIR}" -type d -name "${APP_NAME}*" -empty -print -delete
        echo "删除发布包目录：${SCRIPT_DIR}"
        rm -rf "${SCRIPT_DIR}"
    fi
}

function runtime_pkg_ok() {
    local app
    for app in "${RUNTIME_APPS[@]}"; do
        if [[ ! -f "${SCRIPT_DIR}/runtime/${app}/install_${app}.sh" ]]; then
            echo "installation file error: missing runtime/${app}/install_${app}.sh"
            return 1
        fi
    done
}

function host_env_script() {
    if [[ -f "${SCRIPT_DIR}/check_host_env.sh" ]]; then
        printf '%s\n' "${SCRIPT_DIR}/check_host_env.sh"
    elif [[ -f "${SCRIPT_DIR}/scripts/check_host_env.sh" ]]; then
        printf '%s\n' "${SCRIPT_DIR}/scripts/check_host_env.sh"
    else
        echo "missing check_host_env.sh (expected next to install_${APP_NAME}.sh or in scripts/)" >&2
        return 1
    fi
}

# Option 1 / update: shared host-env check. System-level gaps only print official
# instructions and fail; uv / Python 3.14 are installed into the user prefix.
function host_env_ok() {
    local sh mode="${1:-install}"
    sh="$(host_env_script)" || return 1
    if [[ -n "${UV:-}" ]]; then
        as_owner env HOST_ENV_PREFIX="${APP_DIR}" BIOBOX_PREFIX="${APP_DIR}" \
            CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}" UV="${UV}" \
            bash "${sh}" "${mode}"
    else
        as_owner env HOST_ENV_PREFIX="${APP_DIR}" BIOBOX_PREFIX="${APP_DIR}" \
            CUDA_HOME="${CUDA_HOME:-/usr/local/cuda-13.0}" \
            bash "${sh}" "${mode}"
    fi
}

# 整合模式：显式把运行时目录传给 install_<app>.sh（<APP>_PREFIX），覆盖调用者环境里的同名变量，
# 不使用独立模式的默认目录 ~/.local/share/<app>
function runtime_cmd() {
    local app=$1
    shift
    local prefix_var
    prefix_var="$(echo "${app}" | tr 'a-z' 'A-Z')_PREFIX"
    as_owner env "${prefix_var}=${RUNTIME_DIR}/${app}" BIOBOX_PREFIX="${APP_DIR}" bash "${SCRIPT_DIR}/runtime/${app}/install_${app}.sh" "$@"
}

function runtime_installed() {
    [[ -f "${RUNTIME_DIR}/$1/.installed_by" && -L "${RUNTIME_DIR}/$1/current" ]]
}

function runtime_current() {
    local link="${RUNTIME_DIR}/$1/current"
    if [[ -L "${link}" ]]; then
        basename "$(readlink "${link}")"
    fi
}

function snapshot_runtime_currents() {
    local app
    RUNTIME_SNAPSHOT_APPS=()
    RUNTIME_SNAPSHOT_CURRENTS=()
    for app in "${RUNTIME_APPS[@]}"; do
        RUNTIME_SNAPSHOT_APPS+=("${app}")
        RUNTIME_SNAPSHOT_CURRENTS+=("$(runtime_current "${app}")")
    done
}

function restore_updated_runtimes() {
    local i app before now rc=0
    for i in "${!RUNTIME_SNAPSHOT_APPS[@]}"; do
        app="${RUNTIME_SNAPSHOT_APPS[$i]}"
        before="${RUNTIME_SNAPSHOT_CURRENTS[$i]}"
        now="$(runtime_current "${app}")"
        if [[ "${now}" == "${before}" ]]; then
            continue
        fi
        if [[ -n "${before}" && -L "${RUNTIME_DIR}/${app}/previous" ]]; then
            if ! runtime_cmd "${app}" rollback; then
                echo "${app}: rollback after failed update did not succeed"
                rc=1
            fi
        elif [[ -z "${before}" ]] && runtime_installed "${app}"; then
            if ! runtime_cmd "${app}" uninstall; then
                echo "${app}: uninstall after failed install did not succeed"
                rc=1
            fi
        else
            echo "${app}: current changed during a failed service update and cannot be restored"
            rc=1
        fi
        now="$(runtime_current "${app}")"
        if [[ "${now}" != "${before}" ]]; then
            echo "${app}: current is ${now:-none}, wanted ${before:-none}"
            rc=1
        fi
    done
    return ${rc}
}

function restore_previous_update() {
    local restart_old=$1
    if [[ -n "${BINARY_BAK:-}" && -f "${BINARY_BAK}" ]]; then
        echo "恢复备份二进制 ${BINARY_BAK} → ${APP_DIR}/${APP_NAME}"
        mv -f "${BINARY_BAK}" "${APP_DIR}/${APP_NAME}"
        if [[ "$(id -u)" -eq 0 ]]; then
            chown "${INSTALL_USER}:${INSTALL_GROUP}" "${APP_DIR}/${APP_NAME}"
        fi
        BINARY_BAK=""
    fi
    if [[ -n "${UNIT_BAK:-}" && -f "${UNIT_BAK}" ]]; then
        echo "恢复备份用户单元 ${UNIT_BAK} → ${SYSTEMD_PATH}/${APP_NAME}.service"
        mv -f "${UNIT_BAK}" "${SYSTEMD_PATH}/${APP_NAME}.service"
        if [[ "$(id -u)" -eq 0 ]]; then
            chown "${INSTALL_USER}:${INSTALL_GROUP}" "${SYSTEMD_PATH}/${APP_NAME}.service"
        fi
        UNIT_BAK=""
        systemctl_user daemon-reload
    fi
    if [[ "${restart_old}" == "start" ]]; then
        systemctl_user start "${APP_NAME}.service"
    fi
}

function restart_previous_if_restored() {
    local restore_rc=$1
    shift
    if [[ ${restore_rc} -eq 0 ]]; then
        echo "$*; restarting previous service"
        systemctl_user start "${APP_NAME}.service"
    else
        echo "$*; not starting ${APP_NAME} with a mixed runtime or binary"
    fi
}

# 安装或升级运行时。已有 conf/<app>.env 一律保留，不备份后覆盖。
# 推理资源未就绪（退出码 10）不中止另一套件，也不阻止后续写入 API 二进制与用户单元。
function install_runtimes() {
    local app rc=0 pending=0
    owner_mkdir "${RUNTIME_DIR}"
    for app in "${RUNTIME_APPS[@]}"; do
        rc=0
        if runtime_installed "${app}"; then
            runtime_cmd "${app}" update || rc=$?
        else
            runtime_cmd "${app}" install || rc=$?
        fi
        if [[ ${rc} -eq ${RESOURCE_NOT_READY_RC} ]]; then
            echo "${app}: 推理资源未就绪（rc=${RESOURCE_NOT_READY_RC}），继续安装其余运行时与 API 服务"
            pending=1
        elif [[ ${rc} -ne 0 ]]; then
            return ${rc}
        fi
    done
    if [[ ${pending} -eq 1 ]]; then
        return ${RESOURCE_NOT_READY_RC}
    fi
    return 0
}

function print_resources_not_ready() {
    local native="${APP_DIR}/${APP_NAME}"
    [[ -x "${native}" ]] || native="${SCRIPT_DIR}/${APP_NAME}"
    echo
    echo "日常 API 服务已写入：二进制 ${APP_DIR}/${APP_NAME}，用户单元 ${SYSTEMD_PATH}/${APP_NAME}.service"
    echo "推理资源未就绪，不能当作下载即用或可推理。默认仍关闭自动下载。"
    echo "资源准备仍是同一入口，失败后可原样重跑；或将已 pin 的文件放到 status 列出的路径："
    local app envf set_id
    for app in "${RUNTIME_APPS[@]}"; do
        envf="${RUNTIME_DIR}/${app}/conf/${app}.env"
        if [[ "${app}" == "protenix" ]]; then
            set_id="protenix.v1"
        else
            set_id="pxdesign.preview"
        fi
        echo "  ${native} resource --root ${APP_DIR} --env-file ${envf} status ${set_id}"
        echo "  ${native} resource --root ${APP_DIR} --env-file ${envf} prepare ${set_id} --confirm <status 返回的 token>"
        if [[ -x "${native}" && -f "${envf}" ]]; then
            as_owner "${native}" resource --root "${APP_DIR}" --env-file "${envf}" status "${set_id}" || true
        fi
    done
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
    systemctl_user is-active --quiet "${APP_NAME}.service" 2>/dev/null
}


UPDATE_LIST_NAME=UPDATE_LIST.txt
UPDATE_NOTES_NAME=UPDATE_NOTES.txt

function copy_file_as_owner() {
    local src=$1 dest=$2 mode=${3:-0644}
    owner_mkdir "$(dirname "${dest}")"
    if [[ "$(id -u)" -eq 0 ]]; then
        command install -o "${INSTALL_USER}" -g "${INSTALL_GROUP}" -m "${mode}" "${src}" "${dest}"
    else
        cp -f "${src}" "${dest}"
        chmod "${mode}" "${dest}"
    fi
}

function update_rel_protected() {
    local rel=$1
    case "${rel}" in
        conf|conf/*|*/conf|*/conf/*) return 0 ;;
        config.yaml|*/config.yaml) return 0 ;;
        *.env) return 0 ;;
        data|data/*|logs|logs/*) return 0 ;;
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
# $1=1 时，若已有用户单元则先备份到 UNIT_BAK。
function apply_update_list() {
    local backup_unit=${1:-0}
    local list="${SCRIPT_DIR}/${UPDATE_LIST_NAME}"
    local notes="${SCRIPT_DIR}/${UPDATE_NOTES_NAME}"
    local line rel mode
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
        if [[ "${rel}" == "${APP_NAME}.service" ]]; then
            if [[ "${backup_unit}" -eq 1 && -f "${SYSTEMD_PATH}/${APP_NAME}.service" && -z "${UNIT_BAK:-}" ]]; then
                UNIT_BAK="${SYSTEMD_PATH}/${APP_NAME}.service.bak_${TIMESTAMP}"
                echo "备份用户单元 ${SYSTEMD_PATH}/${APP_NAME}.service → ${UNIT_BAK}"
                cp -f "${SYSTEMD_PATH}/${APP_NAME}.service" "${UNIT_BAK}"
            fi
            write_user_unit || return 1
            continue
        fi
        if [[ "${rel}" == */ ]]; then
            rel="${rel%/}"
            [[ -d "${SCRIPT_DIR}/${rel}" ]] || { echo "update list directory missing in package: ${rel}"; return 1; }
            echo "按清单替换目录 ${rel}：${SCRIPT_DIR}/${rel} → ${APP_DIR}/${rel}"
            copy_tree_as_owner "${SCRIPT_DIR}/${rel}" "${APP_DIR}/${rel}"
            continue
        fi
        [[ -f "${SCRIPT_DIR}/${rel}" ]] || { echo "update list file missing in package: ${rel}"; return 1; }
        mode=0644
        if [[ "${rel}" == "${APP_NAME}" ]]; then
            mode=0755
            saw_binary=1
        fi
        echo "更新文件 ${SCRIPT_DIR}/${rel} → ${APP_DIR}/${rel}"
        copy_file_as_owner "${SCRIPT_DIR}/${rel}" "${APP_DIR}/${rel}" "${mode}"
    done < "${list}"
    if [[ "${saw_binary}" -ne 1 ]]; then
        echo "${UPDATE_LIST_NAME} 未列出二进制 ${APP_NAME}，仍更新二进制。"
        echo "更新文件 ${SCRIPT_DIR}/${APP_NAME} → ${APP_DIR}/${APP_NAME}"
        copy_file_as_owner "${SCRIPT_DIR}/${APP_NAME}" "${APP_DIR}/${APP_NAME}" 0755
    fi
    echo "已按 ${UPDATE_LIST_NAME} 更新必要文件。配置不自动覆盖，说明见 ${notes}"
}

function install_example_test() {
    if [[ -d "${SCRIPT_DIR}/example_test" ]]; then
        copy_tree_as_owner "${SCRIPT_DIR}/example_test" "${APP_DIR}/example_test"
    fi
}

function install() {
    if [[ -f ${SCRIPT_DIR}/${APP_NAME} ]] && [[ -f ${SCRIPT_DIR}/${APP_NAME}.service ]] && runtime_pkg_ok; then
        legacy_identity_preflight || exit 1
        host_env_ok install || exit 1
        echo "开始安装 ${APP_NAME}：安装目录 ${APP_DIR}，用户单元 ${SYSTEMD_PATH}/${APP_NAME}.service，用户 ${INSTALL_USER}"
        owner_mkdir "${APP_DIR}" "${APP_DIR}/logs" "${APP_DIR}/conf" "${APP_DIR}/data"

        TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")

        was_active=0
        if service_active; then
            was_active=1
            systemctl_user stop "${APP_NAME}.service"
        fi
        snapshot_runtime_currents
        runtime_rc=0
        install_runtimes || runtime_rc=$?
        if [[ ${runtime_rc} -ne 0 && ${runtime_rc} -ne ${RESOURCE_NOT_READY_RC} ]]; then
            echo "runtime installation failed; ${APP_NAME} binary/config unchanged"
            if restore_updated_runtimes && [[ ${was_active} -eq 1 ]]; then
                echo "runtimes restored to the pre-install current; restarting previous service"
                systemctl_user start "${APP_NAME}.service"
            elif [[ ${was_active} -eq 1 ]]; then
                echo "runtime restore incomplete; not starting ${APP_NAME} with mixed runtimes"
            fi
            exit 1
        fi

        if [[ -f "${APP_DIR}/${APP_NAME}" ]]; then
            echo "备份旧二进制 ${APP_DIR}/${APP_NAME} → ${APP_DIR}/${APP_NAME}.bak_${TIMESTAMP}"
            mv "${APP_DIR}/${APP_NAME}" "${APP_DIR}/${APP_NAME}.bak_${TIMESTAMP}"
        fi
        # 已有 conf/config.yaml 一律保留；没有则不拷贝，留给程序启动时生成。
        apply_update_list 0 || exit 1
        if [[ "${HAVE_BOOT_AUTH}" -eq 1 ]]; then
            echo "enable-linger ${INSTALL_USER}（授权开机未登录自启）"
            loginctl enable-linger "${INSTALL_USER}"
        fi
        systemctl_user daemon-reload
        systemctl_user enable "${APP_NAME}.service"
        systemctl_user start "${APP_NAME}.service"
        print_boot_autostart_note
        if [[ ${runtime_rc} -eq ${RESOURCE_NOT_READY_RC} ]]; then
            print_resources_not_ready
            return ${RESOURCE_NOT_READY_RC}
        fi
    else
        echo "installation file error"
        exit 1
    fi
}

function updateBinary() {
    if [[ "${HAVE_BOOT_AUTH}" -eq 1 ]]; then
        echo "update 不需要 root，也不会为升级去 sudo 或改动 lingering。继续以 ${INSTALL_USER} 更新用户前缀中的二进制和运行时。"
    fi
    read -p "sure want to update ${APP_NAME} (binary + runtime) [yes/no]：" flag
    if [ -z $flag ]; then
        echo "input error" && exit 1
    elif [ "$flag" = "yes" -o "$flag" = "ye" -o "$flag" = "y" ]; then
        echo "开始更新 ${APP_NAME}：安装目录 ${APP_DIR}，用户单元 ${SYSTEMD_PATH}/${APP_NAME}.service，用户 ${INSTALL_USER}"
        runtime_pkg_ok || exit 1
        legacy_identity_preflight || exit 1
        host_env_ok install || exit 1
        TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
        BINARY_BAK=""
        UNIT_BAK=""
        systemctl_user stop "${APP_NAME}.service"

        snapshot_runtime_currents
        runtime_rc=0
        install_runtimes || runtime_rc=$?
        if [[ ${runtime_rc} -ne 0 && ${runtime_rc} -ne ${RESOURCE_NOT_READY_RC} ]]; then
            if restore_updated_runtimes; then
                restart_previous_if_restored 0 "runtime update failed; runtimes restored, ${APP_NAME} binary unchanged"
            else
                restart_previous_if_restored 1 "runtime update failed; runtime restore incomplete, ${APP_NAME} binary unchanged"
            fi
            exit 1
        fi

        if [[ -f "${APP_DIR}/${APP_NAME}" ]]; then
            BINARY_BAK="${APP_DIR}/${APP_NAME}.bak_${TIMESTAMP}"
            echo "备份旧二进制 ${APP_DIR}/${APP_NAME} → ${BINARY_BAK}"
            mv "${APP_DIR}/${APP_NAME}" "${BINARY_BAK}"
        fi
        # update 按清单更新必要文件，不动 conf/config.yaml，也不覆盖 runtime/<app>.env。
        if ! apply_update_list 1; then
            echo "update list apply failed; restoring previous ${APP_NAME} binary and unit"
            restore_previous_update ""
            if restore_updated_runtimes; then
                restart_previous_if_restored 0 "update list apply failed; previous binary, unit, and runtimes restored"
            else
                restart_previous_if_restored 1 "update list apply failed; binary/unit may be restored but runtime restore incomplete"
            fi
            exit 1
        fi
        if [[ -f "${SCRIPT_DIR}/${APP_NAME}.service" ]]; then
            systemctl_user daemon-reload
            if ! systemctl_user restart "${APP_NAME}.service"; then
                echo "update start failed; restoring previous ${APP_NAME} binary and unit"
                restore_previous_update ""
                if restore_updated_runtimes; then
                    restart_previous_if_restored 0 "previous binary, unit, and runtimes restored"
                else
                    restart_previous_if_restored 1 "binary/unit may be restored but runtime restore incomplete"
                fi
                exit 1
            fi
        fi
        if [[ ${runtime_rc} -eq ${RESOURCE_NOT_READY_RC} ]]; then
            print_resources_not_ready
            return ${RESOURCE_NOT_READY_RC}
        fi
    fi
}

function uninstall() {
    read -p "sure want to uninstall ${APP_NAME} (including ${RUNTIME_DIR}: venvs and weights) [yes/no]：" flag
    if [ -z "$flag" ]; then
        echo "input error" && exit 1
    elif [ "$flag" = "yes" ] || [ "$flag" = "ye" ] || [ "$flag" = "y" ]; then
        echo "开始卸载 ${APP_NAME}：将停止并禁用用户级单元 ${SYSTEMD_PATH}/${APP_NAME}.service，并删除安装目录 ${APP_DIR}"
        if systemctl_user is-active --quiet "${APP_NAME}.service" 2>/dev/null || systemctl_user is-enabled --quiet "${APP_NAME}.service" 2>/dev/null; then
            systemctl_user disable --now "${APP_NAME}.service" || true
        fi
        echo "删除用户单元文件：${SYSTEMD_PATH}/${APP_NAME}.service"
        rm -f "${SYSTEMD_PATH}/${APP_NAME}.service"
        systemctl_user daemon-reload || true
        echo "删除安装目录：${APP_DIR}（程序、数据、日志、runtime 和权重）"
        rm -rf "${APP_DIR}"
        echo "uninstall ${APP_NAME} success (program, data, and user unit removed from ${APP_DIR})"
        if [[ "${HAVE_BOOT_AUTH}" -eq 1 ]]; then
            echo "disable-linger ${INSTALL_USER}（撤掉开机未登录自启）"
            loginctl disable-linger "${INSTALL_USER}"
            echo "已用这次明确授权关闭 lingering（disable-linger ${INSTALL_USER}）。"
        else
            print_uninstall_linger_note
        fi
    fi
}

function rollbackRuntime() {
    read -p "sure want to rollback runtime (protenix/pxdesign) to previous release [yes/no]：" flag
    if [ -z "$flag" ]; then
        echo "input error" && exit 1
    elif [ "$flag" = "yes" ] || [ "$flag" = "ye" ] || [ "$flag" = "y" ]; then
        runtime_pkg_ok || exit 1
        was_active=0
        if service_active; then
            was_active=1
            systemctl_user stop "${APP_NAME}.service"
        fi
        rc=0
        for app in "${RUNTIME_APPS[@]}"; do
            if [[ -L "${RUNTIME_DIR}/${app}/previous" ]]; then
                runtime_cmd "${app}" rollback || rc=1
            else
                echo "${app}: no previous release, skip"
            fi
        done
        [[ ${was_active} -eq 1 ]] && systemctl_user start "${APP_NAME}.service"
        return ${rc}
    fi
}

function status() {
    echo "install user: ${INSTALL_USER}"
    echo "install dir: ${APP_DIR}"
    echo "user unit: ${SYSTEMD_PATH}/${APP_NAME}.service"
    systemctl_user is-active "${APP_NAME}.service" || true
    local linger
    linger=$(linger_state)
    if [[ "${linger}" == "yes" ]]; then
        echo "linger: yes (one-time authorization; user units start at boot without login, including after power loss)"
    elif [[ "${linger}" == "no" ]]; then
        echo "linger: no (service is not set up to start at boot without login)"
    else
        echo "linger: unknown (could not query loginctl; not assuming boot autostart is enabled)"
    fi
    runtime_pkg_ok || return 1
    for app in "${RUNTIME_APPS[@]}"; do
        runtime_cmd "${app}" status || true
    done
}

echo "============================ ${APP_NAME} ============================"
echo "  1、install ${APP_NAME}"
echo "  2、update ${APP_NAME}"
echo "  3、uninstall ${APP_NAME}"
echo "  4、rollback ${APP_NAME} runtime"
echo "  5、status ${APP_NAME}"
echo "======================================================================"
read -p "$(echo -e "place choose [1-5]：")" choose
case $choose in
1)
    rc=0
    install || rc=$?
    if [[ ${rc} -eq 0 || ${rc} -eq ${RESOURCE_NOT_READY_RC} ]]; then
        wait
        clear_install_files
    fi
    exit ${rc}
    ;;
2)
    rc=0
    updateBinary || rc=$?
    if [[ ${rc} -eq 0 || ${rc} -eq ${RESOURCE_NOT_READY_RC} ]]; then
        wait
        clear_install_files
    fi
    exit ${rc}
    ;;
3)
    uninstall && wait && clear_install_files
    ;;
4)
    rollbackRuntime
    ;;
5)
    status
    ;;
*)
    echo "Input error, please try again!"
    ;;
esac
