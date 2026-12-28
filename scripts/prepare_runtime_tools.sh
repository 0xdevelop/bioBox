#!/bin/bash

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check_host_env.sh"

# uv 在管道里只报告整包事件。给它单独的终端，避免窄窗口截去字节数。
bb_runtime_uv_terminal() {
  # 令刷新帧以 LF 结束，普通文本以 CRLF 结束，便于逐行读取。
  local args setup='stty rows 80 cols 160 opost onlcr ocrnl'
  if [[ "$OSTYPE" == darwin* ]]; then
    NO_COLOR=1 script -qF /dev/null /bin/bash -c "$setup; exec \"\$@\"" _ "$@" </dev/null
  else
    printf -v args '%q ' "$@"
    NO_COLOR=1 SHELL=/bin/bash script -qefc "$setup; exec $args" /dev/null </dev/null
  fi
}

# 终端换行保留在私有日志，原地刷新的控制序列只提取包名和传输量。
bb_runtime_uv_capture() {
  local -a reader=(awk)
  # mawk 的默认管道输入会等缓冲区填满，单独刷新输出无效。
  if [[ "$(awk -W version </dev/null 2>&1)" == mawk* ]]; then reader+=(-W interactive); fi
  LC_ALL=C "${reader[@]}" '
    BEGIN {
      file=ARGV[1]; delete ARGV[1]
      unit["B"]=1; unit["KiB"]=1024; unit["MiB"]=1024^2; unit["GiB"]=1024^3
    }
    {
      control=gsub(/\033\[[0-9;?]*[A-Za-z]/, "")
      if (NR == 1) sub(/^\^D\010\010/, "")
      if (sub(/\r$/, "") || (!control && $0 ~ /^(error|warning):/)) {
        print >> file
        print
        fflush()
        next
      }
      # 同一帧可能有多个包。显示总量最大的一个，不把不同文件的字节相加。
      max=0
      while (match($0, /(^|[[:space:]])[a-zA-Z0-9][a-zA-Z0-9._-]* +---+ +[0-9.]+ ([KMG]i)?B\/ *[0-9.]+ ([KMG]i)?B/)) {
        item=substr($0, RSTART, RLENGTH)
        $0=substr($0, RSTART+RLENGTH)
        sub(/\//, " ", item)
        split(item, f, " ")
        if (!seen[f[1]]++) print "Downloading", f[1], "(" f[5] f[6] ")" >> file
        total=f[5]*unit[f[6]]
        if (total <= max) continue
        max=total
        bytes=f[3]*unit[f[4]]
        name=f[1]
        size=f[3] (f[4] == f[6] ? "" : " " f[4]) "/" f[5] " " f[6]
      }
      if (max > 0) {
        printf "Bytes %s %.0f %.0f %s\n", name, bytes, max, size
        fflush()
      }
    }
  ' "$1" -
}

# 仅按该文件实际报告的增量计算近期速度。总量经 uv 取整，100% 留给步骤成功。
bb_runtime_transfer() {
  local name=$1 bytes=$2 size=$3 now=$((SECONDS*1000)) stamp left
  # Bash 5 提供微秒时间戳，旧版 Bash 以秒为单位采样。
  if (( BASH_VERSINFO[0] >= 5 )); then
    stamp=${EPOCHREALTIME:-}
    if [[ "$stamp" =~ ^[0-9]{1,11}\.[0-9]{6}$ ]]; then now=$((10#${stamp/./} / 1000)); fi
  fi
  if [[ "$name" != "$transfer" ]] || (( bytes < sampled || now < sample_time )); then
    transfer=$name sampled=$bytes sample_time=$now rate=0 speed='-- MiB/s'
  elif (( now - sample_time >= 1000 )); then
    rate=$(((bytes-sampled)*1000/(now-sample_time)))
    sampled=$bytes sample_time=$now
    if (( rate >= 1048576 )); then
      printf -v speed '%d.%d MiB/s' "$((rate/1048576))" "$((rate*10/1048576%10))"
    elif (( rate >= 1024 )); then
      speed="$((rate/1024)) KiB/s"
    else
      speed="$rate B/s"
    fi
  fi
  percent=$((bytes >= size ? 99 : 100*bytes/size))
  amount=$4
  detail="$name $amount $speed"
  if (( rate > 0 && bytes < size )); then
    left=$(((size-bytes+rate-1)/rate))
    printf -v eta ' ETA %02d:%02d' "$((left/60))" "$((left%60))"
  fi
}

# 窄窗口优先显示文件名、传输量和速度，留出末列防止自动换行。
bb_runtime_progress_line() {
  local width=$1 done=$2 total=$3 elapsed=$4 action=$5 detail=$6 file_percent=$7 eta=$8
  local bar='##########' space='----------' prefix='' percent=$file_percent cells available name info
  if [[ -z "$percent" ]] && (( done > 0 && done < total )); then
    percent=$((100 * done / total))
    if (( width >= 52 )); then prefix="已确认 $done/$total 包 "; fi
  fi
  if [[ -n "$percent" ]]; then
    cells=$((percent / 10))
    prefix="[${bar:0:cells}${space:cells}] $percent% $prefix"
  fi
  if [[ -n "$file_percent" ]]; then
    if (( width < 52 || ${#prefix} + ${#detail} >= width )); then prefix="$percent% "; fi
    if (( ${#prefix} + ${#detail} >= width )); then
      name=${detail%% *}
      info=${detail#* }
      info=${info// MiB/MiB}
      info=${info// KiB/KiB}
      info=${info// GiB/GiB}
      available=$((width-${#prefix}-${#info}-3))
      if (( available > 0 && available < ${#name} )); then name="${name:0:available}~"; fi
      detail="$name $info"
    fi
    if (( ${#prefix} + ${#detail} + ${#eta} < width )); then detail+="$eta"; fi
    if (( width >= 52 && ${#prefix} + ${#detail} + ${#elapsed} + 2 < width )); then prefix+="${elapsed}s "; fi
    if (( width >= 52 && ${#prefix} + ${#detail} + ${#action} + 1 < width )); then prefix+="$action "; fi
  else
    if (( ${#prefix} + ${#elapsed} + 3 >= width )); then prefix=''; fi
    prefix+="${elapsed}s "
    if (( ${#prefix} + ${#action} + 1 < width )); then prefix+="$action "; fi
  fi
  if (( ${#prefix} >= width )); then return 0; fi
  printf '\r\033[2K%s%.*s' "$prefix" "$((width-${#prefix}-1))" "$detail"
}

# 下载通知只覆盖部分包。分母来自本步骤的 Resolved，不能用陆续出现的包名估算。
bb_runtime_progress() {
  local LC_ALL=C label=$1 interval=$2 started=$SECONDS last=$SECONDS
  local line before rc name action detail pending=' ' finished=' ' total=0 done=0 width=0 stats=''
  local transfer='' amount='' percent='' speed='' eta='' rate=0 sampled=0 sample_time=0
  local bytes_line='^Bytes ([a-zA-Z0-9][a-zA-Z0-9._-]*) ([0-9]{1,15}) ([1-9][0-9]{0,14}) ([0-9.]+( [KMGiB]+)?/[0-9.]+ [KMGiB]+)$'
  local download='^[[:space:]]*(Downloading|Downloaded) ([a-zA-Z0-9][a-zA-Z0-9._-]*)( \([0-9.]+[[:space:]]*([kKMGT]i?)?B\))?[[:space:]]*$'
  local summary='^(Resolved|Prepared|Installed|Checked|Audited) ([0-9]+) packages?([[:space:]]|$)'
  local build='^[[:space:]]*(Building|Built) ([a-zA-Z0-9][a-zA-Z0-9._-]*(==[a-zA-Z0-9.+_-]+)?)( @ .+)?$'
  local source='^[[:space:]]*(Updating|Updated) [^[:space:]]+ \(([0-9a-f]{40})\)$'
  if [[ -t 1 && "${TERM:-}" != dumb ]]; then
    width=$(stty size <&2 2>/dev/null) || width=''
    width=${width##* }
    [[ "$width" =~ ^[1-9][0-9]*$ ]] || width=80
  fi
  while :; do
    before=$SECONDS
    rc=0
    action='' detail='' percent='' eta=''
    IFS= read -r -t "$interval" line || rc=$?
    if (( rc != 0 )); then
      # Bash 3 的 read 超时和 EOF 都返回 1，Linux Bash 超时返回大于 128 的值。
      if (( rc == 1 && SECONDS - before < interval )); then break; fi
      if (( rc > 1 && rc <= 128 )); then return "$rc"; fi
    elif [[ "$line" =~ $bytes_line ]]; then
      action=下载
      bb_runtime_transfer "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"
    elif [[ "$line" =~ $download ]]; then
      name=${BASH_REMATCH[2]}
      if [[ "$finished" != *" $name "* ]]; then
        if [[ "${BASH_REMATCH[1]}" == Downloaded ]]; then
          pending=${pending/ $name / }
          finished+="$name "
          done=$((done+1))
          action=下载完成 detail=$name
        elif [[ "$pending" != *" $name "* ]]; then
          pending+="$name "
          action=正在下载 detail="$name${BASH_REMATCH[3]:-}"
        fi
      fi
    elif [[ "$line" =~ $build ]]; then
      if [[ "${BASH_REMATCH[1]}" == Building ]]; then action=正在构建; else action=构建完成; fi
      detail=${BASH_REMATCH[2]}
    elif [[ "$line" =~ $source ]]; then
      if [[ "${BASH_REMATCH[1]}" == Updating ]]; then action=正在获取; else action=已获取; fi
      detail="Git ${BASH_REMATCH[2]:0:12}"
    elif [[ "$line" =~ $summary ]]; then
      transfer=''
      detail=${BASH_REMATCH[2]}
      case "${BASH_REMATCH[1]}" in
        Resolved)
          action=已解析
          if [[ "$detail" =~ ^[1-9][0-9]{0,8}$ ]]; then total=$detail; fi
          ;;
        Prepared) action=已准备 total=0 ;;
        Installed) action=已安装 total=0 ;;
        Checked|Audited) action=已检查 total=0 ;;
      esac
      stats+=" $action $detail"
    fi
    if (( width == 0 )); then continue; fi
    if [[ -z "$action" ]] && (( SECONDS - last >= interval )); then
      action=等待进度
      detail=${pending# }
      if [[ -n "$transfer" ]]; then detail="$transfer $amount"; fi
    fi
    if [[ -n "$action" ]]; then
      bb_runtime_progress_line "$width" "$done" "$total" "$((SECONDS-started))" "$action" "$detail" "$percent" "$eta"
      last=$SECONDS
    fi
  done
  if (( width > 0 )); then
    printf '\r\033[2K'
  else
    if (( done )); then stats+=" 已报告下载完成 $done"; fi
    if [[ -n "$stats" ]]; then printf '%s%s\n' "$label" "$stats"; fi
  fi
}

# 日志可含凭证、地址和控制字符。只向终端返回已识别的类别和退出码。
bb_runtime_failure_kind() {
  LC_ALL=C awk '
    /^--- retry 1\/1 ---$/ {git=fetch=stream=denied=hash=0}
    /Git operation failed/ {git=1}
    /exit status: 128([^0-9]|$)/ {fetch=1}
    /curl 92 HTTP\/2 stream [0-9]+ was not closed cleanly/ {stream=1}
    /[Aa]uthentication failed|[Pp]ermission denied|[Cc]ertificate|returned error: (401|403)/ {denied=1}
    /[Hh]ash mismatch|[Hh]ash of .* does not match/ {hash=1}
    END {
      if (hash) print "hash 依赖摘要不匹配"
      else if (denied) print "denied 认证、权限或证书检查失败"
      else if (git && fetch && stream) print "stream Git 传输中断（退出码 128，curl 92，HTTP/2）"
      else if (git && fetch) print "git Git 操作失败（退出码 128）"
      else if (git) print "git Git 操作失败"
    }
  ' "$1"
}

# 保留步骤诊断，终端只读进度。只在确认 Git 传输中断时原样重试本步一次。
bb_runtime_run_step() {
  local label="$1 step=$3" log="$2/install_$3.log" started=$SECONDS dir=$2 step=$3 attempt kind reason
  local -a status
  shift 3
  echo "$label 开始，日志 $log" >&2
  if [[ -L "$log" || ( -e "$log" && ! -f "$log" ) ]] || ! command install -m 0600 /dev/null "$log"; then
    echo "$label 无法创建步骤日志，取消执行" >&2
    return 1
  fi
  local -a run=("$@") capture=(tee "$log")
  if [[ -t 2 && "${TERM:-}" != dumb && "$1" == "${UV_BIN:-}" && "${2:-}" == pip && "${3:-}" == install &&
        -w /dev/ptmx ]] && command -v script >/dev/null && command -v stty >/dev/null; then
    run=(bb_runtime_uv_terminal "$@")
    capture=(bb_runtime_uv_capture "$log")
  fi
  for attempt in 1 2; do
    if "${run[@]}" 2>&1 | "${capture[@]}" | bb_runtime_progress "$label" 15 >&2; then
      if [[ -t 2 && "${TERM:-}" != dumb ]]; then printf '[##########] 100%% ' >&2; fi
      echo "$label 完成，耗时 $((SECONDS-started)) 秒" >&2
      return 0
    else
      status=("${PIPESTATUS[@]}")
    fi
    read -r kind reason <<< "$(bb_runtime_failure_kind "$log")"
    if [[ "$step" == git && "$kind" == stream ]] &&
       (( status[0] == 1 && status[1] == 0 && status[2] == 0 && attempt == 1 )); then
      echo "$label ${reason}，重试本步骤一次，已完成的步骤不重跑。" >&2
      echo '--- retry 1/1 ---' >> "$log" || return 1
      capture=(tee -a "$log")
      continue
    fi
    echo "$label 失败，耗时 $((SECONDS-started)) 秒，命令 rc=${status[0]}${reason:+，$reason}" >&2
    if (( status[1] != 0 )); then echo "$label 写入日志失败" >&2; fi
    if (( status[2] != 0 )); then echo "$label 输出进度失败" >&2; fi
    if [[ ! -L "$dir/.failed-step" && ( ! -e "$dir/.failed-step" || -f "$dir/.failed-step" ) ]]; then
      printf '%s %s\n' "$step" "$kind" > "$dir/.failed-step" || :
    fi
    return 1
  done
}

bb_runtime_install_uv_python() {
  if [[ "$(id -u)" -eq 0 && ( -z "${SUDO_USER:-}" || "${SUDO_USER}" == "root" ) ]]; then
    log "refusing to install uv as root (uid=0) without SUDO_USER"
    return 1
  fi
  as_install_user mkdir -p "${UV_INSTALL_DIR}" "${UV_PYTHON_INSTALL_DIR}" "${UV_CACHE_DIR}" || return 1
  if [[ -z "${UV_BIN}" || ! -x "${UV_BIN}" ]]; then
    # Astral 安装器同时写入 uvx，bioBox 本身不调用它。
    [[ ! -L "$UV_INSTALL_DIR/uvx" ]] || { log "本套 uvx 是符号链接，取消写入。"; return 1; }
    log "安装本套目录内的 uv $BB_HOST_UV_PIN"
    as_install_user env UV_UNMANAGED_INSTALL="$UV_INSTALL_DIR" \
      bash -o pipefail -c 'curl -LsSf "https://astral.sh/uv/$1/install.sh" | sh' _ "$BB_HOST_UV_PIN" || {
        log "安装 uv $BB_HOST_UV_PIN 失败，请检查网络后重试。"
        return 1
      }
    log "若提示 uv、uvx 在 PATH 中重名，bioBox 将按下方绝对路径调用本套 uv。"
    pick_uv && return 0
    [[ -n "$UV_BIN" ]] || { log "未找到符合要求的本套 uv $BB_HOST_UV_PIN，取消准备。"; return 1; }
  fi
  log "使用本套 uv $BB_RUNTIME_UV_VERSION（$UV_BIN）安装 Python $BB_HOST_PYTHON_PIN"
  as_install_user "$UV_BIN" python install "$BB_HOST_PYTHON_PIN" --no-bin || {
    log "安装 Python $BB_HOST_PYTHON_PIN 失败，已保留本套 uv，可重试。"
    return 1
  }
}

# 检测系统条件通过后才允许写入用户工具目录，调用方复用选中的 uv。
bb_runtime_prepare_tools() {
  local PREFIX INSTALL_USER
  local HOST_ENV_PREFIX="$1" venv="${2:-}"
  bb_host_init || return 1
  bb_host_check_system || return 1
  if [[ -n "$venv" && ( -L "$venv" || -L "$venv/bin" || -e "$venv/bin/python" || -L "$venv/bin/python" ) ]]; then
    bb_host_check_venv "$PREFIX" "$venv" || return 1
  fi
  if ! check_uv; then
    bb_runtime_install_uv_python || return 1
    check_uv || return 1
  fi
  readonly UV_BIN BB_RUNTIME_PYTHON UV_INSTALL_DIR UV_PYTHON_INSTALL_DIR UV_CACHE_DIR UV_LINK_MODE UV_NO_CONFIG
  log "本套 uv $BB_RUNTIME_UV_VERSION 使用 $UV_BIN"
  log "本套 Python $BB_RUNTIME_PYTHON_VERSION 使用 $BB_RUNTIME_PYTHON"
  log "本版本 uv 依赖缓存 $UV_CACHE_DIR"
}

# 仓内和离仓共用同一份锁定结果。这里不解析版本范围，不读宿主的依赖覆盖文件。
bb_runtime_load_lock() {
  local app=$1 root=$2 source=$3 lock digest
  if [[ -f "$root/scripts/gen_pre_build_config.go" ]]; then
    lock="$root/bb_suites/$app/locks/$PRODUCT_ARCH.txt"
    digest=$(sed '1,4d' "$lock" | sha256sum) || return 1
    [[ "$(sed -n '4p' "$lock")" == "# packages_sha256=${digest%% *}" ]] || {
      log "$app 仓内依赖清单摘要不符，请核对生成结果。" >&2
      return 1
    }
  else
    lock="$root/deps/$app.txt"
    bb_host_check_lock "$lock" "$root/BUILD_INFO.txt" || {
      log "$app 依赖清单缺失或摘要不符，请核对安装包。" >&2
      return 1
    }
  fi
  if [[ ! -s "$lock" || -L "$lock" ||
        "$(sed -n '1p' "$lock")" != "# $app $PRODUCT_ARCH uv=$BB_HOST_UV_PIN python=$BB_HOST_PYTHON_PIN" ||
        "$(sed -n '2p' "$lock")" != "# src_sha=$source" ]]; then
    log "$app 依赖清单与平台、工具版本或源码不符，停止准备。" >&2
    return 1
  fi
  readonly BB_RUNTIME_LOCK="$lock"
}

# 先安装已核验的 wheel，再构建只有源码包的依赖。隔离构建有独立的哈希约束。
bb_runtime_install_dependencies() (
  local work step cuda
  work=$(mktemp -d "$LOG_DIR/.deps.XXXXXXXX") || return 1
  trap 'rm -rf -- "$work"' EXIT
  awk -v dir="$work" '
    /^# build / {sub(/^# build /,""); print > (dir "/build"); next}
    /^# git / {sub(/^# git /,""); print > (dir "/git"); next}
    /^#/ {next}
    / # sdist$/ {print > (dir "/sdist"); next}
    /^torch==/ {print > (dir "/torch"); next}
    {print > (dir "/wheels")}
  ' "$BB_RUNTIME_LOCK" || return 1
  [[ -s "$work/build" && -s "$work/wheels" ]] || { echo "$TAG 依赖清单不完整" >&2; return 1; }
  local -a install=("$UV_BIN" pip install --python "$VENV/bin/python" --no-deps)
  local -a index=(--index-url https://pypi.org/simple)
  if [[ -s "$work/torch" ]]; then
    cuda=$(sed -n 's/^torch==[^ ]*+\(cu[0-9]*\) .*/\1/p' "$work/torch")
    [[ "$cuda" =~ ^cu[0-9]+$ ]] || { echo "$TAG torch 缺少 CUDA 版本" >&2; return 1; }
    index+=(--extra-index-url "https://download.pytorch.org/whl/$cuda" --index-strategy unsafe-best-match)
  fi
  for step in torch wheels; do
    [[ -s "$work/$step" ]] || continue
    bb_runtime_run_step "$TAG" "$LOG_DIR" "$step" "${install[@]}" "${index[@]}" \
      --only-binary :all: --require-hashes -r "$work/$step" || return 1
  done
  if [[ -s "$work/sdist" ]]; then
    bb_runtime_run_step "$TAG" "$LOG_DIR" sdist env DS_BUILD_OPS=0 "${install[@]}" "${index[@]}" \
      --require-hashes --build-constraints "$work/build" --require-build-hashes \
      --no-build-isolation-package deepspeed -r "$work/sdist" || return 1
  fi
  if [[ -s "$work/git" ]]; then
    bb_runtime_run_step "$TAG" "$LOG_DIR" git env DS_BUILD_OPS=0 "${install[@]}" \
      --no-index --no-build-isolation -r "$work/git" || return 1
  fi
)

# prepare 会先查状态。只接收 stdout 的状态，确认提示和错误直接显示在终端。
bb_runtime_resource_command() {
  local native="$1" root="$2" env_file="$3" action="$4" set_id="$5"
  printf '%q resource' "$native"
  [[ -n "$root" ]] && printf ' --root %q' "$root"
  if [[ -n "$env_file" && -f "$env_file" ]]; then
    printf ' --env-file %q' "$env_file"
  fi
  printf ' %q %q' "$action" "$set_id"
}

bb_runtime_resource_guidance() {
  local native="$1" set_id="$2" root="$3" env_file="$4" state="$5"
  echo "资源准备未开始，集合 ${set_id} 当前状态为 ${state}。" >&2
  printf '  查看缺项：%s\n' "$(bb_runtime_resource_command "$native" "$root" "$env_file" status "$set_id")" >&2
  case "$state" in
    download_disabled|source_missing)
      echo "  当前整组无法下载，请按上述检查结果处理。" >&2
      ;;
    awaiting_confirmation)
      echo "  当前清单可以准备，但还没有下载确认。请在终端执行以下 prepare 命令并按提示确认。" >&2
      printf '  准备资源：%s\n' "$(bb_runtime_resource_command "$native" "$root" "$env_file" prepare "$set_id")" >&2
      ;;
    misconfigured)
      echo "  资源配置不可用。请先修正 runtime env、清单或路径占位符，再重新运行 status；配置未恢复前不要执行 prepare。" >&2
      return 0
      ;;
  esac
  echo "  确认资源状态为 ready 后，重新执行原来的运行环境准备命令。" >&2
}

bb_runtime_prepare_resources() {
  local native="$1" set_id="$2" root="$3" env_file="$4"
  local args=(resource) result rc=0 state="" pattern='"state":"([^"]+)"'
  if [[ ! -x "$native" ]]; then
    echo "缺少 bioBox 资源管理程序，无法检查 ${set_id}。" >&2
    return 1
  fi
  if [[ -n "$root" ]]; then args+=(--root "$root"); fi
  if [[ -n "$env_file" && -f "$env_file" ]]; then args+=(--env-file "$env_file"); fi
  result=$("$native" "${args[@]}" prepare "$set_id") || rc=$?
  if [[ "$result" =~ $pattern ]]; then state="${BASH_REMATCH[1]}"; fi
  case "$rc:$state" in
    0:ready) return 0 ;;
    3:download_disabled|3:awaiting_confirmation|3:source_missing|1:misconfigured)
      bb_runtime_resource_guidance "$native" "$set_id" "$root" "$env_file" "$state"
      return 10
      ;;
  esac
  echo "资源检查失败，集合 ${set_id}，状态 ${state:-unknown}，退出码 ${rc}。" >&2
  return 1
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  [[ $# == 1 && "$1" == prepare ]] || { echo 'Expected explicit prepare action' >&2; exit 2; }
  bb_runtime_prepare_tools "${HOST_ENV_PREFIX:-}"
fi
