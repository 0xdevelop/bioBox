#!/bin/bash
# 在已组装的整合包目录里生成 UPDATE_LIST.txt 与 UPDATE_NOTES.txt。
# 用法：bash scripts/write_update_materials.sh <bundle_dir>
# 清单中的路径都相对 bundle_dir（发布包里的 bioBox/）。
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
[[ -d "${bundle}/example_test" ]] || { echo "${TAG} missing example_test in ${bundle}" >&2; exit 1; }

is_protected() {
  local rel=$1
  case "${rel}" in
    conf|conf/*|*/conf|*/conf/*) return 0 ;;
    config.yaml|*/config.yaml) return 0 ;;
    *.env) return 0 ;;
    data|data/*|logs|logs/*|runtime|runtime/*) return 0 ;;
    "${LIST_NAME}"|"${NOTES_NAME}") return 0 ;;
    install_"${APP_NAME}".sh|check_host_env.sh) return 0 ;;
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
[[ -f "${bundle}/BUILD_INFO.txt" ]] && add_path "BUILD_INFO.txt"
add_path "${APP_NAME}.service"
add_path "example_test/"

while IFS= read -r rel; do
  [[ -n "${rel}" ]] || continue
  add_path "${rel}"
done < <(find "${bundle}/example_test" -type f -printf '%P\n' | LC_ALL=C sort | sed 's|^|example_test/|')

list_file="${bundle}/${LIST_NAME}"
{
  echo "# ${APP_NAME} 自动更新清单（打包时生成）"
  echo "# 路径相对本目录（发布包解压后的 ${APP_NAME}/）。"
  echo "# 空行与 # 开头的行是注释。"
  echo "# 以 / 结尾的是相对目录，更新时同步该目录。"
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
  echo "- BUILD_INFO.txt：版本信息（若清单收录）。"
  echo "- 用户级 systemd 单元模板 ${APP_NAME}.service：写入 \$HOME/.config/systemd/user/（不随应用目录改到 .bioBox），安装时把 ExecStart/WorkingDirectory 写成已解析的绝对路径；升级不改 lingering。"
  echo "- 默认安装前缀是该普通用户家目录下的 .bioBox（BIOBOX_PREFIX 可覆盖），不再是 ~/.local/share/bioBox。"
  echo "- example_test/ 及其清单中的文件：示例与调用脚本。"
  echo "- 运行时（protenix、pxdesign）：由本脚本调用各自 install_<app>.sh update，不按本清单一律覆盖安装目录；已有 conf/<app>.env 会保留。"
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
  echo "- install_${APP_NAME}.sh、check_host_env.sh：从新包执行。"
  echo "- runtime/ 源码与安装材料：交给 install_<app>.sh。"
} > "${notes_file}"

echo "${TAG} wrote ${LIST_NAME} and ${NOTES_NAME} in ${bundle}"
