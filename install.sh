#!/usr/bin/env bash

# ==============================================================================
#  XrayR-AutoInstall
#  XrayR 智能安装与管理脚本 (官方直连优先 · 多源加速 · 断点续传高容错版)
#  版本: V1.1
#  支持: Ubuntu / Debian / CentOS / Rocky / Alma / Fedora / Arch / openSUSE / Alpine
# ==============================================================================

set -Eeuo pipefail

# ==============================================================================
# 01. 基础配置与常量
# ==============================================================================
readonly SCRIPT_VERSION="V1.1"

readonly GITHUB_USER="Deeye"
readonly REPO_NAME="XrayR-AutoInstall"
readonly RELEASE_VERSION="v1.0.0"

readonly CONFIG_DIR="/etc/XrayR"
readonly BINARY_PATH="${CONFIG_DIR}/XrayR"
readonly SYSTEM_CMD_PATH="/usr/local/bin/xrayr"
readonly SERVICE_FILE="/etc/systemd/system/xrayr.service"
readonly OPENRC_FILE="/etc/init.d/xrayr"
readonly OPENRC_LOG="/var/log/xrayr.log"

readonly BACKUP_CONFIG="${CONFIG_DIR}/xrayr_config_bak.yml"
readonly TEMP_DIR="${CONFIG_DIR}/.xrayr_install_tmp"

# 下载源列表: 第 1 位为官方源直连，其余为高可用多节点镜像 (按顺序自动故障转移)
# 亦可通过环境变量 XRAYR_PROXY="https://your-proxy/" 指定额外优先加速源
GH_PROXIES=(
    ""                                 # 1. GitHub 官方源直连 (首选)
    "https://gh-proxy.com/"            # 2. GH-Proxy 主力加速节点
    "https://ghfast.top/"              # 3. GHFast 多国 CDN 节点
    "https://ghproxy.net/"             # 4. GHProxy 断点续传友好节点
    "https://edgeone.gh-proxy.org/"    # 5. EdgeOne 边缘加速节点
    "https://wget.la/"                 # 6. 亚太高速兜底节点
)

if [[ -n "${XRAYR_PROXY:-}" ]]; then
    GH_PROXIES=("${XRAYR_PROXY}" "${GH_PROXIES[@]}")
fi

# 运行时状态变量
IS_NAT=false
INIT_SYSTEM=""
RESTORE_PENDING=false

# ==============================================================================
# 02. 终端样式与 UI 组件
# ==============================================================================
readonly C_RESET='\033[0m'
readonly C_BOLD='\033[1m'
readonly C_DIM='\033[2m'
readonly C_RED='\033[31m'
readonly C_GREEN='\033[32m'
readonly C_YELLOW='\033[33m'
readonly C_BLUE='\033[34m'
readonly C_MAGENTA='\033[35m'
readonly C_CYAN='\033[36m'
readonly C_WHITE='\033[37m'

ui_line() {
    printf '%b\n' "${C_DIM}${C_BLUE}──────────────────────────────────────────────────────────────────────${C_RESET}"
}

ui_header() {
    printf '%b\n' "${C_CYAN}╭────────────────────────────────────────────────────────────────────╮${C_RESET}"
    printf '%b\n' "${C_CYAN}│${C_RESET} ${C_BOLD}${C_WHITE}XrayR${C_RESET} ${C_DIM}·${C_RESET} ${C_GREEN}智能安装与管理面板${C_RESET} (${C_BOLD}${C_CYAN}${SCRIPT_VERSION}${C_RESET} · 官方直连 / 多源容错版)          ${C_CYAN}│${C_RESET}"
    printf '%b\n' "${C_CYAN}│${C_RESET} ${C_DIM}支持持久化断点续传 · 自动切换加速源 · 无损覆盖重装${C_RESET}                 ${C_CYAN}│${C_RESET}"
    printf '%b\n' "${C_CYAN}╰────────────────────────────────────────────────────────────────────╯${C_RESET}"
}

ui_banner() {
    clear 2>/dev/null || true
    printf '%b\n' "${C_MAGENTA}██╗  ██╗██████╗  █████╗ ██╗   ██╗██████╗${C_RESET}"
    printf '%b\n' "${C_MAGENTA}╚██╗██╔╝██╔══██╗██╔══██╗╚██╗ ██╔╝██╔══██╗${C_RESET}"
    printf '%b\n' "${C_BLUE} ╚███╔╝ ██████╔╝███████║ ╚████╔╝ ██████╔╝${C_RESET}"
    printf '%b\n' "${C_CYAN} ██╔██╗ ██╔══██╗██╔══██║  ╚██╔╝  ██╔══██╗${C_RESET}"
    printf '%b\n' "${C_GREEN}██╔╝ ██╗██║  ██║██║  ██║   ██║   ██║  ██║${C_RESET}"
    printf '%b\n' "${C_GREEN}╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═╝   ╚═╝   ╚═╝  ╚═╝${C_RESET}"
    echo
    ui_header
    printf '%b\n' " ${C_DIM}版本: ${SCRIPT_VERSION}  │  仓库: https://github.com/${GITHUB_USER}/${REPO_NAME}${C_RESET}"
    ui_line
}

ui_section() {
    local title="$1"
    local subtitle="${2:-}"
    echo
    printf '%b\n' "${C_BOLD}${C_CYAN}◆ ${title}${C_RESET}"
    [[ -n "${subtitle}" ]] && printf '%b\n' "  ${C_DIM}${subtitle}${C_RESET}"
    ui_line
}

ui_step() {
    local step_tag="$1"
    local step_title="$2"
    echo
    printf '%b\n' " ${C_BOLD}${C_CYAN}[${step_tag}]${C_RESET} ${C_BOLD}${C_WHITE}${step_title}${C_RESET}"
    ui_line
}

ui_kv() {
    local branch="$1"
    local label="$2"
    local value="$3"
    printf '%b\n' "  ${C_DIM}${branch}${C_RESET} ${label}  ${value}"
}

log_info() {
    printf '%b\n' "  ${C_BLUE}▸${C_RESET} $1"
}

log_ok() {
    printf '%b\n' "  ${C_GREEN}✔${C_RESET} $1"
}

log_warn() {
    printf '%b\n' "  ${C_YELLOW}⚠${C_RESET} $1"
}

log_err() {
    printf '%b\n' "  ${C_RED}✖${C_RESET} $1"
}

pause_screen() {
    echo
    read -r -p "  按 Enter 返回..." _ || true
}

# ==============================================================================
# 03. 异常处理与资源清理
# ==============================================================================
cleanup() {
    rm -rf "${TEMP_DIR}" 2>/dev/null || true

    # 若安装或重装中途异常中断且备份尚未恢复，自动还原原有 config.yml
    if [[ "${RESTORE_PENDING}" == "true" && -f "${BACKUP_CONFIG}" ]]; then
        mv -f "${BACKUP_CONFIG}" "${CONFIG_DIR}/config.yml" 2>/dev/null || true
        chmod 600 "${CONFIG_DIR}/config.yml" 2>/dev/null || true
    fi
}

on_error() {
    local exit_code=$?
    local line_no="${1:-?}"
    local failed_cmd="${2:-?}"
    echo
    log_err "脚本执行失败 (行号: ${line_no}, 退出码: ${exit_code})"
    printf '%b\n' "  ${C_DIM}失败命令: ${failed_cmd}${C_RESET}"
    exit "${exit_code}"
}

trap cleanup EXIT
trap 'on_error "${LINENO}" "${BASH_COMMAND}"' ERR
trap 'echo; exit 130' INT TERM

# ==============================================================================
# 04. 系统与环境探测
# ==============================================================================
require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        log_err "本脚本必须以 root 用户运行。"
        printf '%b\n' "  ${C_DIM}请执行: sudo -i${C_RESET}"
        exit 1
    fi
}

check_init_system() {
    if [[ -d /run/systemd/system ]] ||
       { [[ -L /sbin/init ]] && [[ "$(readlink -f /sbin/init 2>/dev/null || true)" == *systemd* ]]; }; then
        INIT_SYSTEM="systemd"
    elif command -v rc-service >/dev/null 2>&1 ||
         command -v openrc >/dev/null 2>&1 ||
         [[ -f /etc/alpine-release ]]; then
        INIT_SYSTEM="openrc"
    else
        log_err "无法识别当前系统的初始化系统 (仅支持 systemd / OpenRC)。"
        exit 1
    fi
}

get_architecture() {
    case "$(uname -m)" in
        x86_64|amd64)   echo "64" ;;
        aarch64|arm64)  echo "arm64" ;;
        armv7l|armv6l)  echo "arm" ;;
        *)
            log_err "不支持的 CPU 架构: $(uname -m)"
            exit 1
            ;;
    esac
}

get_xrayr_version() {
    if [[ ! -x "${BINARY_PATH}" ]]; then
        echo "未安装"
        return 0
    fi

    local ver=""
    ver="$("${BINARY_PATH}" version 2>/dev/null | head -n 1 || \
           "${BINARY_PATH}" -version 2>/dev/null | head -n 1 || \
           "${BINARY_PATH}" --version 2>/dev/null | head -n 1 || true)"
    ver="$(printf '%s' "${ver}" | tr -d '\r' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    echo "${ver:-未知版本}"
}

calc_gomemlimit() {
    local mem_kb=""
    if [[ -r /proc/meminfo ]]; then
        mem_kb="$(awk '/^MemTotal:/ {print $2; exit}' /proc/meminfo 2>/dev/null || true)"
    fi

    if [[ -z "${mem_kb}" || ! "${mem_kb}" =~ ^[0-9]+$ ]]; then
        echo "128MiB"
        return 0
    fi

    local mem_mb=$((mem_kb / 1024))
    if (( mem_mb <= 256 )); then
        echo "128MiB"
    elif (( mem_mb <= 512 )); then
        echo "256MiB"
    elif (( mem_mb <= 1024 )); then
        echo "512MiB"
    else
        echo "1024MiB"
    fi
}

detect_environment() {
    ui_section "环境检测" "识别网络环境与部署参数"

    local local_ip=""
    local public_ip=""
    local ip_stack="IPv4"

    if command -v ip >/dev/null 2>&1; then
        local_ip="$(ip route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
        if [[ -z "${local_ip}" ]]; then
            local_ip="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}' || true)"
            [[ -n "${local_ip}" ]] && ip_stack="IPv6"
        fi
    fi

    if [[ -z "${local_ip}" ]]; then
        local_ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
    fi

    IS_NAT=false
    if [[ "${local_ip}" =~ ^10\. ]] ||
       [[ "${local_ip}" =~ ^192\.168\. ]] ||
       [[ "${local_ip}" =~ ^172\.(1[6-9]|2[0-9]|3[0-1])\. ]] ||
       [[ "${local_ip}" =~ ^100\.(6[4-9]|[7-9][0-9]|1[0-1][0-9]|12[0-7])\. ]] ||
       [[ "${local_ip}" =~ ^[fF][cCdD] ]]; then
        IS_NAT=true
    elif [[ -n "${local_ip}" ]] && command -v curl >/dev/null 2>&1; then
        public_ip="$(curl -fsS --max-time 2 https://api.ipify.org 2>/dev/null || \
                     curl -fsS --max-time 2 https://icanhazip.com 2>/dev/null || \
                     curl -fsS --max-time 2 https://ip.sb 2>/dev/null || true)"
        public_ip="$(printf '%s' "${public_ip}" | tr -d '[:space:]')"
        if [[ -n "${public_ip}" && "${local_ip}" != "${public_ip}" ]]; then
            IS_NAT=true
        fi
    fi

    if [[ "${IS_NAT}" == "true" ]]; then
        printf '%b\n' "  ${C_YELLOW}●${C_RESET} 网络环境    ${C_BOLD}NAT / 内网环境${C_RESET} ${C_DIM}(${ip_stack})${C_RESET}"
    else
        printf '%b\n' "  ${C_GREEN}●${C_RESET} 网络环境    ${C_BOLD}独立公网服务器${C_RESET} ${C_DIM}(${ip_stack})${C_RESET}"
    fi

    ui_kv "├─" "安装路径  " "${CONFIG_DIR}"
    ui_kv "├─" "初始化系统" "${INIT_SYSTEM}"
    ui_kv "└─" "内存限制  " "GOMEMLIMIT=$(calc_gomemlimit)"
    ui_line
}

install_dependencies() {
    log_info "检查基础依赖 ${C_DIM}(curl / unzip / ca-certificates)${C_RESET}"

    if command -v curl >/dev/null 2>&1 && command -v unzip >/dev/null 2>&1; then
        log_ok "基础依赖已全部就绪"
        return 0
    fi

    if command -v apt-get >/dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq curl unzip ca-certificates
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y -q curl unzip ca-certificates
    elif command -v yum >/dev/null 2>&1; then
        yum install -y -q curl unzip ca-certificates
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm --needed curl unzip ca-certificates
    elif command -v zypper >/dev/null 2>&1; then
        zypper --non-interactive install -y curl unzip ca-certificates
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache curl unzip ca-certificates bash openrc
    else
        log_err "未找到支持的系统包管理器 (支持 apt/dnf/yum/pacman/zypper/apk)。"
        exit 1
    fi

    log_ok "依赖组件安装完成"
}

drop_caches_safe() {
    sync 2>/dev/null || true
    if [[ -w /proc/sys/vm/drop_caches ]]; then
        { echo 3 > /proc/sys/vm/drop_caches; } 2>/dev/null || true
    fi
}

# ==============================================================================
# 05. 服务生命周期管理
# ==============================================================================
srv_start() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl start xrayr
    else
        rc-service xrayr start
    fi
}

srv_stop() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl stop xrayr >/dev/null 2>&1 || true
    else
        rc-service xrayr stop >/dev/null 2>&1 || true
    fi
}

srv_restart() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl restart xrayr
    else
        rc-service xrayr restart
    fi
}

srv_enable() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl enable xrayr >/dev/null 2>&1
    else
        rc-update add xrayr default >/dev/null 2>&1
    fi
}

srv_disable() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl disable xrayr >/dev/null 2>&1 || true
    else
        rc-update del xrayr default >/dev/null 2>&1 || true
    fi
}

srv_is_active() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl is-active --quiet xrayr
    else
        rc-service xrayr status >/dev/null 2>&1
    fi
}

srv_status_detail() {
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        systemctl status xrayr --no-pager -l || true
    else
        rc-service xrayr status || true
    fi
}

srv_logs() {
    printf '%b\n' "  ${C_DIM}正在查看实时日志，按 Ctrl+C 返回管理面板...${C_RESET}"
    echo
    # 临时放行 SIGINT 给日志进程，并屏蔽非零返回触发 ERR，确保按 Ctrl+C 平滑返回菜单
    trap ':' INT
    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        journalctl -u xrayr -f -n 50 --no-pager || true
    else
        mkdir -p "$(dirname "${OPENRC_LOG}")"
        touch "${OPENRC_LOG}"
        tail -f -n 50 "${OPENRC_LOG}" || true
    fi
    trap 'echo; exit 130' INT
}

# ==============================================================================
# 06. 高可用下载与流式部署
# ==============================================================================
build_proxy_url() {
    local proxy="$1"
    local raw_url="$2"
    if [[ -n "${proxy}" ]]; then
        printf '%s/%s' "${proxy%/}" "${raw_url}"
    else
        printf '%s' "${raw_url}"
    fi
}

download_file_resilient() {
    local target_path="$1"
    local raw_url="$2"
    local part_file="${target_path}.part"
    local download_success=false
    local total_sources="${#GH_PROXIES[@]}"
    local idx=0

    for proxy in "${GH_PROXIES[@]}"; do
        idx=$((idx + 1))
        local current_url
        current_url="$(build_proxy_url "${proxy}" "${raw_url}")"
        local proxy_tag="${proxy:-GitHub 官方源直连}"

        log_info "尝试源 (${idx}/${total_sources}): ${C_CYAN}${proxy_tag}${C_RESET}"

        local attempt=1
        local zero_byte_fails=0
        local max_attempts=5

        while (( attempt <= max_attempts )); do
            local current_bytes=0
            if [[ -f "${part_file}" && -s "${part_file}" ]]; then
                current_bytes="$(wc -c < "${part_file}" 2>/dev/null | tr -d '[:space:]' || echo 0)"
                printf '%b\n' "    ${C_DIM}↳ 正在从第 ${current_bytes} 字节续传 (重试 ${attempt}/${max_attempts})...${C_RESET}"
            fi

            local curl_rc=0
            curl -fL -# -C - \
                --connect-timeout 6 \
                --speed-limit 20480 \
                --speed-time 12 \
                --max-time 180 \
                -o "${part_file}" "${current_url}" || curl_rc=$?

            if (( curl_rc == 0 )); then
                if [[ -s "${part_file}" ]] && unzip -tq "${part_file}" >/dev/null 2>&1; then
                    mv -f "${part_file}" "${target_path}"
                    download_success=true
                    log_ok "核心文件下载并校验通过 [${proxy_tag}]"
                    break 2
                else
                    log_warn "文件完整性校验未通过，清理异常分片后重试 (${attempt}/${max_attempts})..."
                    rm -f "${part_file}" 2>/dev/null || true
                fi
            else
                # 33: 源站不支持 Range 续传; 22: HTTP 4xx/5xx (含 416)
                if (( curl_rc == 33 || curl_rc == 22 )) && [[ -f "${part_file}" ]]; then
                    rm -f "${part_file}" 2>/dev/null || true
                fi

                # 零字节快速熔断: 连续 2 次连不上或无数据回传时直接切换下一源，避免久等
                if [[ ! -s "${part_file}" ]]; then
                    zero_byte_fails=$((zero_byte_fails + 1))
                    if (( zero_byte_fails >= 2 )); then
                        break
                    fi
                fi
            fi

            attempt=$((attempt + 1))
            sleep 1
        done

        if (( idx < total_sources )); then
            log_warn "当前源连接失败或校验未通过，自动切换下一个加速源..."
        fi
        # 换源前清理分片，防止不同代理节点 ETag/内容不一致导致拼接损坏
        rm -f "${part_file}" 2>/dev/null || true
    done

    if [[ "${download_success}" != "true" ]]; then
        log_err "所有下载源均失败，请检查服务器网络或防火墙设置。"
        exit 1
    fi
}

download_and_extract() {
    local arch="$1"
    local raw_url="https://github.com/${GITHUB_USER}/${REPO_NAME}/releases/download/${RELEASE_VERSION}/XrayR-linux-${arch}.zip"
    local zip_file="${CONFIG_DIR}/XrayR_download.zip"

    mkdir -p "${CONFIG_DIR}"
    log_info "下载核心资源包 ${C_DIM}(架构: ${arch} · Release: ${RELEASE_VERSION})${C_RESET}"

    drop_caches_safe
    download_file_resilient "${zip_file}" "${raw_url}"
    drop_caches_safe

    log_info "执行序列化流式解压 ${C_DIM}(单文件流控，防止小内存机 OOM)${C_RESET}"

    # 1. 备份已有配置文件
    if [[ -f "${CONFIG_DIR}/config.yml" ]]; then
        cp -f "${CONFIG_DIR}/config.yml" "${BACKUP_CONFIG}"
        RESTORE_PENDING=true
    fi

    # 2. 逐行安全解压 ZIP 包内文件
    local file_list
    file_list="$(unzip -Z1 "${zip_file}" 2>/dev/null || true)"

    if [[ -n "${file_list}" ]]; then
        while IFS= read -r entry; do
            [[ -z "${entry}" || "${entry}" == */ ]] && continue
            unzip -o -q "${zip_file}" -- "${entry}" -d "${CONFIG_DIR}" 2>/dev/null || \
                unzip -o -q "${zip_file}" "${entry}" -d "${CONFIG_DIR}" 2>/dev/null || true
            sync 2>/dev/null || true
            sleep 0.05
        done <<< "${file_list}"
    else
        unzip -o -q "${zip_file}" -d "${CONFIG_DIR}"
        sync 2>/dev/null || true
    fi

    # 3. 兼容嵌套子目录打包格式 (保留隐藏文件)
    local subfolder
    subfolder="$(find "${CONFIG_DIR}" -maxdepth 1 -type d -name "XrayR-linux-*" -print -quit 2>/dev/null || true)"
    if [[ -n "${subfolder}" && -d "${subfolder}" ]]; then
        cp -rf "${subfolder}/." "${CONFIG_DIR}/" 2>/dev/null || true
        rm -rf "${subfolder}"
        sync 2>/dev/null || true
    fi

    # 4. 兼容二进制文件大小写命名
    if [[ ! -f "${BINARY_PATH}" && -f "${CONFIG_DIR}/xrayr" ]]; then
        mv -f "${CONFIG_DIR}/xrayr" "${BINARY_PATH}"
    fi

    # 5. 还原已有配置或从模板初始化
    if [[ -f "${BACKUP_CONFIG}" ]]; then
        mv -f "${BACKUP_CONFIG}" "${CONFIG_DIR}/config.yml"
        chmod 600 "${CONFIG_DIR}/config.yml"
        RESTORE_PENDING=false
    elif [[ ! -f "${CONFIG_DIR}/config.yml" && -f "${CONFIG_DIR}/config.yml.example" ]]; then
        cp -f "${CONFIG_DIR}/config.yml.example" "${CONFIG_DIR}/config.yml"
        chmod 600 "${CONFIG_DIR}/config.yml"
    elif [[ -f "${CONFIG_DIR}/config.yml" ]]; then
        chmod 600 "${CONFIG_DIR}/config.yml"
    fi

    # 6. 补齐规范目录结构与文件权限
    mkdir -p "${CONFIG_DIR}/cert"
    touch "${CONFIG_DIR}/debug.log"

    [[ -f "${BINARY_PATH}" ]] && chmod 755 "${BINARY_PATH}"
    chmod 700 "${CONFIG_DIR}/cert"
    chmod 644 "${CONFIG_DIR}/debug.log"

    local f
    for f in "${CONFIG_DIR}"/*.json "${CONFIG_DIR}"/*.dat; do
        [[ -f "${f}" ]] && chmod 644 "${f}"
    done

    # 7. 清理临时压缩包与系统缓存
    rm -f "${zip_file}" "${zip_file}.part"
    drop_caches_safe

    log_ok "完整目录结构部署完成 (cert/, *.json, *.dat, debug.log)"
}

check_binary() {
    log_info "执行核心程序自检"

    if [[ ! -f "${BINARY_PATH}" ]]; then
        log_err "未找到核心二进制文件: ${BINARY_PATH}"
        exit 1
    fi
    chmod 755 "${BINARY_PATH}"

    if "${BINARY_PATH}" version >/dev/null 2>&1 || \
       "${BINARY_PATH}" --version >/dev/null 2>&1 || \
       "${BINARY_PATH}" -version >/dev/null 2>&1; then
        log_ok "核心程序自检通过 ${C_DIM}($(get_xrayr_version))${C_RESET}"
    else
        log_err "核心程序无法正常执行 (请检查 CPU 架构或系统 libc 兼容性)"
        exit 1
    fi
}

# ==============================================================================
# 07. 服务注册与全局命令
# ==============================================================================
register_service() {
    local mem_limit
    mem_limit="$(calc_gomemlimit)"

    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=XrayR Backend Service
After=network-online.target nss-lookup.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${CONFIG_DIR}
Environment=GOMEMLIMIT=${mem_limit}
ExecStart=${BINARY_PATH} --config ${CONFIG_DIR}/config.yml
Restart=on-failure
RestartSec=5s
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

        systemctl daemon-reload
        log_ok "systemd 服务已注册 (工作目录: ${CONFIG_DIR}, GOMEMLIMIT=${mem_limit})"
    else
        cat > "${OPENRC_FILE}" <<EOF
#!/sbin/openrc-run

name="xrayr"
description="XrayR Backend Service"
directory="${CONFIG_DIR}"
command="${BINARY_PATH}"
command_args="--config ${CONFIG_DIR}/config.yml"
command_background="yes"
pidfile="/run/\${RC_SVCNAME}.pid"
output_log="${OPENRC_LOG}"
error_log="${OPENRC_LOG}"
rc_ulimit="-n 65535"

depend() {
    need net
    after firewall
}

start_pre() {
    export GOMEMLIMIT="${mem_limit}"
    mkdir -p "$(dirname "${OPENRC_LOG}")"
}
EOF

        chmod 755 "${OPENRC_FILE}"
        log_ok "OpenRC 服务已注册 (工作目录: ${CONFIG_DIR}, GOMEMLIMIT=${mem_limit})"
    fi

    srv_enable
    log_ok "已配置开机自动启动"
}

install_management_command() {
    log_info "配置全局管理命令 ${C_BOLD}xrayr${C_RESET}"

    mkdir -p "${TEMP_DIR}"
    local temp_script="${TEMP_DIR}/xrayr_mgmt.sh"
    local self_path="${BASH_SOURCE[0]:-}"

    # 从本地脚本文件运行时优先同步本地版本，避免被远端旧脚本覆盖
    if [[ -n "${self_path}" && -f "${self_path}" && -r "${self_path}" ]]; then
        local self_real cmd_real
        self_real="$(readlink -f "${self_path}" 2>/dev/null || echo "${self_path}")"
        cmd_real="$(readlink -f "${SYSTEM_CMD_PATH}" 2>/dev/null || echo "${SYSTEM_CMD_PATH}")"

        if [[ "${self_real}" != "${cmd_real}" ]]; then
            sed 's/\r$//' "${self_path}" > "${temp_script}"
            if [[ -s "${temp_script}" ]] && head -n 1 "${temp_script}" | grep -q '^#!/'; then
                install -m 0755 "${temp_script}" "${SYSTEM_CMD_PATH}"
                ln -sfn "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR
                rm -f "${temp_script}"
                log_ok "全局管理命令已配置 (本地同步 ${SCRIPT_VERSION})"
                return 0
            fi
        fi
    fi

    local raw_script_url="https://raw.githubusercontent.com/${GITHUB_USER}/${REPO_NAME}/main/install.sh"
    local script_synced=false

    for proxy in "${GH_PROXIES[@]}"; do
        local current_url
        current_url="$(build_proxy_url "${proxy}" "${raw_script_url}")"
        if curl -fsSL --connect-timeout 5 --max-time 15 "${current_url}" | sed 's/\r$//' > "${temp_script}"; then
            if [[ -s "${temp_script}" ]] && head -n 1 "${temp_script}" | grep -q '^#!/'; then
                install -m 0755 "${temp_script}" "${SYSTEM_CMD_PATH}"
                ln -sfn "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR
                rm -f "${temp_script}"
                script_synced=true
                log_ok "全局管理命令已配置 (远端同步)"
                break
            fi
        fi
    done

    if [[ "${script_synced}" != "true" ]]; then
        rm -f "${temp_script}"
        if [[ -x "${SYSTEM_CMD_PATH}" ]]; then
            ln -sfn "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR
            log_warn "远程管理脚本同步受阻，继续保留现有全局管理命令"
        else
            log_warn "远程管理脚本同步受阻，跳过全局快捷命令安装"
        fi
    fi
}

# ==============================================================================
# 08. 安装 / 配置编辑 / 卸载流程
# ==============================================================================
show_install_process() {
    local is_reinstall="${1:-false}"
    ui_banner

    if [[ "${is_reinstall}" == "true" ]]; then
        ui_section "重新安装 XrayR" "停止当前服务并无损覆盖核心程序"
    else
        ui_section "安装 XrayR" "开始执行全自动部署流程"
    fi

    detect_environment

    ui_step "1/4" "初始化系统运行环境"
    install_dependencies

    ui_step "2/4" "准备配置目录与服务状态"
    log_info "创建配置目录 ${C_DIM}${CONFIG_DIR}${C_RESET}"
    mkdir -p "${CONFIG_DIR}"
    srv_stop
    log_ok "配置目录与服务状态准备完成"

    ui_step "3/4" "部署完整程序包与资源文件"
    local arch
    arch="$(get_architecture)"
    download_and_extract "${arch}"
    check_binary

    ui_step "4/4" "注册系统服务与全局命令"
    register_service
    install_management_command

    echo
    printf '%b\n' "${C_GREEN}${C_BOLD}╭────────────────────────────────────────────────────────────────────╮${C_RESET}"
    if [[ "${is_reinstall}" == "true" ]]; then
        printf '%b\n' "${C_GREEN}${C_BOLD}│${C_RESET}  ✔ XrayR 重新安装完成！原配置文件已自动保留并恢复。                ${C_GREEN}${C_BOLD}│${C_RESET}"
    else
        printf '%b\n' "${C_GREEN}${C_BOLD}│${C_RESET}  ✔ XrayR 安装与部署已成功完成！                                    ${C_GREEN}${C_BOLD}│${C_RESET}"
    fi
    printf '%b\n' "${C_GREEN}${C_BOLD}╰────────────────────────────────────────────────────────────────────╯${C_RESET}"
    echo
    printf '%b\n' "  ${C_DIM}输入${C_RESET} ${C_BOLD}${C_CYAN}xrayr${C_RESET} ${C_DIM}打开管理面板，或输入${C_RESET} ${C_CYAN}xrayr help${C_RESET} ${C_DIM}查看快捷子命令${C_RESET}"

    if [[ "${is_reinstall}" == "true" ]]; then
        if srv_restart; then
            log_ok "服务已自动重启并运行正常"
        else
            log_warn "服务自动重启失败，请检查 config.yml 配置或查看实时日志"
        fi
        pause_screen
    else
        sleep 2
        show_manage_menu
    fi
}

edit_config_file() {
    local cfg="${CONFIG_DIR}/config.yml"
    if [[ ! -f "${cfg}" ]]; then
        log_err "配置文件不存在: ${cfg}"
        return 0
    fi

    local editor_cmd=""
    if [[ -n "${EDITOR:-}" ]] && command -v "${EDITOR}" >/dev/null 2>&1; then
        editor_cmd="${EDITOR}"
    elif command -v nano >/dev/null 2>&1; then
        editor_cmd="nano"
    elif command -v vim >/dev/null 2>&1; then
        editor_cmd="vim"
    elif command -v vi >/dev/null 2>&1; then
        editor_cmd="vi"
    else
        log_err "系统中没有找到可用的文本编辑器 (nano / vim / vi)"
        return 0
    fi

    local hash_before hash_after
    hash_before="$(cksum "${cfg}" 2>/dev/null || true)"

    "${editor_cmd}" "${cfg}" || true

    if [[ ! -f "${cfg}" ]]; then
        log_warn "配置文件已被移除"
        return 0
    fi

    chmod 600 "${cfg}"
    hash_after="$(cksum "${cfg}" 2>/dev/null || true)"

    if [[ "${hash_before}" == "${hash_after}" ]]; then
        log_ok "配置文件未发生变更，跳过服务重启"
    else
        if srv_restart; then
            log_ok "配置已保存并成功重启 XrayR 服务"
        else
            log_warn "配置已保存，但服务重启失败，请查看实时日志排查"
        fi
    fi
}

uninstall_xrayr() {
    echo
    local confirm=""
    read -r -p "  确定要完全卸载 XrayR 吗？(将删除配置与程序) [y/N]: " confirm || return 0
    [[ "${confirm}" =~ ^[Yy]$ ]] || return 0

    srv_stop
    srv_disable

    rm -rf "${CONFIG_DIR}"
    rm -f "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR /usr/local/bin/xrayr-core

    if [[ "${INIT_SYSTEM}" == "systemd" ]]; then
        rm -f "${SERVICE_FILE}"
        systemctl daemon-reload >/dev/null 2>&1 || true
    else
        rm -f "${OPENRC_FILE}" "${OPENRC_LOG}"
    fi

    log_ok "XrayR 已完全卸载"
    exit 0
}

# ==============================================================================
# 09. 交互管理面板与 CLI 入口
# ==============================================================================
show_manage_menu() {
    while true; do
        ui_banner

        if srv_is_active; then
            printf '%b\n' "  ${C_GREEN}●${C_RESET} 服务状态    ${C_GREEN}${C_BOLD}运行中${C_RESET}"
        else
            printf '%b\n' "  ${C_RED}●${C_RESET} 服务状态    ${C_RED}${C_BOLD}已停止${C_RESET}"
        fi
        ui_kv "├─" "核心版本  " "$(get_xrayr_version)"
        ui_kv "├─" "初始化系统" "${INIT_SYSTEM} ${C_DIM}(GOMEMLIMIT=$(calc_gomemlimit))${C_RESET}"
        ui_kv "└─" "配置路径  " "${CONFIG_DIR}/config.yml"

        echo
        printf '%b\n' "  ${C_BOLD}${C_WHITE}服务操作${C_RESET}"
        printf '%b\n' "    ${C_GREEN}1${C_RESET}   启动服务"
        printf '%b\n' "    ${C_GREEN}2${C_RESET}   停止服务"
        printf '%b\n' "    ${C_GREEN}3${C_RESET}   重启服务"
        printf '%b\n' "    ${C_GREEN}4${C_RESET}   查看实时日志"

        echo
        printf '%b\n' "  ${C_BOLD}${C_WHITE}配置与维护${C_RESET}"
        printf '%b\n' "    ${C_GREEN}5${C_RESET}   重新安装 / 覆盖更新 ${C_DIM}(保留原有 config.yml)${C_RESET}"
        printf '%b\n' "    ${C_GREEN}6${C_RESET}   编辑配置文件"
        printf '%b\n' "    ${C_GREEN}7${C_RESET}   查看服务详细状态"

        echo
        printf '%b\n' "  ${C_BOLD}${C_WHITE}系统管理${C_RESET}"
        printf '%b\n' "    ${C_RED}10${C_RESET}  卸载 XrayR"
        printf '%b\n' "    ${C_RED}0${C_RESET}   退出面板"

        ui_line
        local menu_num=""
        read -r -p "  请输入选项 [0 / 1-7 / 10]: " menu_num || { echo; exit 0; }
        echo

        case "${menu_num}" in
            1)
                if srv_start; then
                    log_ok "服务已成功启动"
                else
                    log_err "服务启动失败，请检查配置或查看日志 (选项 4)"
                fi
                pause_screen
                ;;
            2)
                srv_stop
                log_ok "服务已停止"
                pause_screen
                ;;
            3)
                if srv_restart; then
                    log_ok "服务已成功重启"
                else
                    log_err "服务重启失败，请检查配置或查看日志 (选项 4)"
                fi
                pause_screen
                ;;
            4)
                srv_logs
                ;;
            5)
                echo
                local confirm_reinstall=""
                read -r -p "  确定要重新安装 XrayR 吗？(原有配置会自动保留) [y/N]: " confirm_reinstall || true
                if [[ "${confirm_reinstall}" =~ ^[Yy]$ ]]; then
                    show_install_process true
                fi
                ;;
            6)
                edit_config_file
                pause_screen
                ;;
            7)
                srv_status_detail
                pause_screen
                ;;
            10)
                uninstall_xrayr
                ;;
            0)
                clear 2>/dev/null || true
                exit 0
                ;;
            *)
                log_warn "无效选项，请重新输入"
                sleep 1
                ;;
        esac
    done
}

show_help() {
    printf '%b\n' "${C_BOLD}XrayR-AutoInstall ${SCRIPT_VERSION}${C_RESET} 命令行用法:"
    printf '%b\n' "  ${C_CYAN}xrayr${C_RESET}             打开交互式管理面板"
    printf '%b\n' "  ${C_CYAN}xrayr start${C_RESET}       启动 XrayR 服务"
    printf '%b\n' "  ${C_CYAN}xrayr stop${C_RESET}        停止 XrayR 服务"
    printf '%b\n' "  ${C_CYAN}xrayr restart${C_RESET}     重启 XrayR 服务"
    printf '%b\n' "  ${C_CYAN}xrayr status${C_RESET}      查看服务详细状态"
    printf '%b\n' "  ${C_CYAN}xrayr log${C_RESET}         查看实时日志"
    printf '%b\n' "  ${C_CYAN}xrayr reinstall${C_RESET}   无损覆盖重装 (保留 config.yml)"
    printf '%b\n' "  ${C_CYAN}xrayr uninstall${C_RESET}   完全卸载 XrayR"
    printf '%b\n' "  ${C_CYAN}xrayr version${C_RESET}     显示脚本与核心版本"
    echo
    printf '%b\n' "${C_DIM}环境变量: 可通过 XRAYR_PROXY=\"https://mirror/\" 指定自定义优先下载源${C_RESET}"
}

main() {
    local subcmd="${1:-}"

    case "${subcmd}" in
        -h|--help|help)
            show_help
            return 0
            ;;
        -v|--version|version)
            printf '%b\n' "脚本版本: ${SCRIPT_VERSION}"
            printf '%b\n' "核心版本: $(get_xrayr_version)"
            return 0
            ;;
    esac

    require_root
    check_init_system

    case "${subcmd}" in
        start)
            if srv_start; then log_ok "服务已启动"; else log_err "服务启动失败"; exit 1; fi
            return 0
            ;;
        stop)
            srv_stop
            log_ok "服务已停止"
            return 0
            ;;
        restart)
            if srv_restart; then log_ok "服务已重启"; else log_err "服务重启失败"; exit 1; fi
            return 0
            ;;
        status)
            srv_status_detail
            return 0
            ;;
        log|logs)
            srv_logs
            return 0
            ;;
        reinstall|update)
            show_install_process true
            return 0
            ;;
        uninstall)
            uninstall_xrayr
            return 0
            ;;
        menu)
            show_manage_menu
            return 0
            ;;
        "")
            ;;
        *)
            log_err "未知参数: ${subcmd}"
            show_help
            exit 1
            ;;
    esac

    local script_name
    script_name="$(basename "$0")"

    if [[ "${script_name}" == "xrayr" || "${script_name}" == "XrayR" ]]; then
        show_manage_menu
        return 0
    fi

    if [[ -x "${BINARY_PATH}" && -d "${CONFIG_DIR}" ]]; then
        show_manage_menu
    else
        show_install_process false
    fi
}

main "$@"
