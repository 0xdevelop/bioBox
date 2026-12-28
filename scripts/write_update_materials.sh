#!/bin/bash

set -euo pipefail

TAG="[write-update-materials]"
APP_NAME="bioBox"
LIST_NAME="UPDATE_LIST.txt"
NOTES_NAME="UPDATE_NOTES.txt"

bundle=${1:-}
[[ -n "${bundle}" && -d "${bundle}" ]] || { echo "${TAG} usage: $0 <bundle_dir>" >&2; exit 2; }
bundle=$(cd "${bundle}" && pwd)

[[ -f "${bundle}/${APP_NAME}" ]] || { echo "${TAG} missing binary: ${bundle}/${APP_NAME}" >&2; exit 1; }
[[ -f "${bundle}/${APP_NAME}.service" ]] || { echo "${TAG} missing unit template: ${bundle}/${APP_NAME}.service" >&2; exit 1; }
[[ -s "$bundle/BUILD_INFO.txt" ]] || { echo "$TAG missing BUILD_INFO.txt" >&2; exit 1; }
[[ -s "$bundle/example_datas/INDEX.md" ]] || { echo "$TAG missing example_datas/INDEX.md" >&2; exit 1; }

is_protected() {
  local rel=$1
  case "${rel}" in
    conf|conf/*|*/conf|*/conf/*) return 0 ;;
    config.yaml|*/config.yaml) return 0 ;;
    *.env) return 0 ;;
    data|data/*|logs|logs/*|runtime|runtime/*|example_test|example_test/*) return 0 ;;
    "${LIST_NAME}"|"${NOTES_NAME}") return 0 ;;
    install_"${APP_NAME}".sh|check_host_env.sh|prepare_runtime_tools.sh) return 0 ;;
  esac
  return 1
}

paths=()
add_path() {
  local rel=$1
  local p
  for p in "${paths[@]+"${paths[@]}"}"; do
    [[ "${p}" == "${rel}" ]] && return 0
  done
  if is_protected "${rel}"; then
    echo "${TAG} refusing to list protected path: ${rel}" >&2
    exit 1
  fi
  paths+=("${rel}")
}

add_path "${APP_NAME}"
add_path "BUILD_INFO.txt"
add_path "${APP_NAME}.service"
add_path "example_datas/"

example_files="$(cd "$bundle" && find example_datas -type f | LC_ALL=C sort)"
while IFS= read -r rel; do
  [[ -n "$rel" ]] || continue
  add_path "$rel"
done <<< "$example_files"

list_file="${bundle}/${LIST_NAME}"
{
  echo "# ${APP_NAME} 自动更新清单（打包时生成）"
  echo "# 路径相对本目录（发布包解压后的 ${APP_NAME}/）。"
  echo "# 空行与 # 开头的行是注释。"
  echo "# example_datas/ 只确保目录存在，其中的文件按清单逐项更新。"
  echo "# ${APP_NAME}.service 是用户级 systemd 单元模板，更新到用户单元目录，不写入安装前缀。"
  echo "# 本清单不含配置、权重、日志和 runtime 源码树。"
  printf '%s\n' "${paths[@]}"
} > "${list_file}"

notes_file="${bundle}/${NOTES_NAME}"
{
  echo "${APP_NAME} 更新说明（打包时与更新清单一并生成）"
  echo
  echo "升级入口：在新发布包解压目录执行 ./install_${APP_NAME}.sh，选择 update。"
  echo "不要另造升级脚本。update 只按本目录 ${LIST_NAME} 更新必要文件。"
  echo
  echo "一、自动更新（按 ${LIST_NAME}）"
  echo "- 服务二进制 ${APP_NAME}：必定更新。"
  echo "- BUILD_INFO.txt 记录主程序版本、主程序摘要、uv 和 Python 的精确版本、运行时名单和各套件的资源检查项。"
  echo "- 主程序或清单校验失败时，请把同一份新版整合包完整解压到空目录，指定原安装前缀重试。"
  echo "- ${APP_NAME}.service 是用户级单元模板。默认安装用原名，新自定义前缀按完整路径区分单元，旧安装沿用归属匹配的原单元。用菜单 5 核对实际路径。"
  echo "- 配置不同的监听端口后再并行运行。升级不改 linger。各套件的 uv、托管 Python 与安装缓存位于 runtime/<app>/releases/<版本>/runtime/uv/。"
  echo "- 回退到旧整合版本仍需原来的 runtime/uv/。请勿手动移动或删除。"
  echo "- 默认安装前缀是该普通用户家目录下的 .bioBox（BIOBOX_PREFIX 可覆盖），不再是 ~/.local/share/bioBox。"
  echo "- example_datas/ 按清单更新示例、索引和调用脚本。未列出的文件和旧版 example_test/ 保留。"
  echo "- 运行时按本包 BUILD_INFO.txt 的 runtimes 顺序逐项安装或更新。已有 conf/<app>.env 会保留。"
  echo "- 主程序换版时，套件运行环境一致且自检通过就沿用原目录。需重建时只复制本套件可核验的工具和缓存，uv 依新锁补齐依赖。旧版没有缓存摘要时可能重新下载。"
  echo "- 菜单 2 确认整包重启且服务正在运行后，才清理已淘汰的运行时。更新失败会尝试恢复原回退点和入口。恢复不完整时请保留提示的暂存目录，用菜单 5 核对。"
  echo "- 首装、更新、卸载和回退使用 flock 目录锁。维护同一安装目录时请等待上一个操作结束。"
  echo "- 套件准备失败时保留的工具与下载缓存只供同一构建在原位置重试，校验通过后复用。未完成的虚拟环境会重建。"
  echo "- 菜单 4 只回退上次实际换版的运行时。成功后重复执行保持当前版本。失败时请用菜单 5 核对各套件和服务状态，确认恢复后再重试。"
  echo "- 主程序用安装目录内的 ${APP_NAME} rollback 回退。默认只选 ${APP_NAME}.bak_*，有同后缀的配置备份时一并恢复。${APP_NAME}.rollback_* 是保护副本。"
  echo
  echo "本包自动更新路径："
  for p in "${paths[@]}"; do
    echo "  ${p}"
  done
  echo
  echo "二、不自动覆盖，生产环境需手动处理"
  echo "- 安装前缀下的 conf/config.yaml：首次安装若没有，由程序启动时生成；update 绝不覆盖现网配置。"
  echo "- runtime/<app>/conf/<app>.env：update 保留已有文件。"
  echo "- data/（权重、数据库等）与 logs/：不进更新清单，不覆盖。"
  echo "若新版本配置项有增减，请对照程序默认项，手工合并到现网配置后再重启。"
  echo
  echo "三、留在发布包内、不按本清单写入安装前缀的文件"
  echo "- install_${APP_NAME}.sh、check_host_env.sh 从新包执行。"
  echo "- runtime/ 源码与安装材料：交给 install_<app>.sh。"
} > "${notes_file}"

echo "${TAG} wrote ${LIST_NAME} and ${NOTES_NAME} in ${bundle}"
