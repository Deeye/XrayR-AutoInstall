#!/usr/bin/env bash

# ==========================================================
# XrayR-AutoInstall
# XrayR 智能安装与管理脚本 (断点续传与高容错版)
# 版本: V1.1
# 支持: Ubuntu / Debian / CentOS / Rocky / Alma / Fedora / Arch / openSUSE / Alpine
# ==========================================================

set -Eeuo pipefail

# -----------------------------
# 基础配置 (统一安装至 /etc/XrayR)
# -----------------------------
SCRIPT_VERSION="V1.1"

GITHUB_USER="Deeye"
REPO_NAME="XrayR-AutoInstall"
RELEASE_VERSION="v1.0.0"

CONFIG_DIR="/etc/XrayR"
BINARY_PATH="${CONFIG_DIR}/XrayR"
SYSTEM_CMD_PATH="/usr/local/bin/xrayr"
SERVICE_FILE="/etc/systemd/system/xrayr.service"
OPENRC_FILE="/etc/init.d/xrayr"
OPENRC_LOG="/var/log/xrayr.log"

BACKUP_CONFIG="${CONFIG_DIR}/xrayr_config_bak.yml"
TEMP_DIR="${CONFIG_DIR}/.xrayr_install_tmp"

IS_NAT=false
INIT_SYSTEM=""
RESTORE_PENDING=false

# 加速镜像源列表 (按顺序轮询并支持断点续传)
GH_PROXIES=(
    "https://ghproxy.net/"
    "https://mirror.ghproxy.com/"
    "https://gh-proxy.com/"
    "https://hub.gitmirror.com/"
    "" # 官方源直连兜底
)

# -----------------------------
# 终端颜色
# -----------------------------
RESET='\033[0m'
BOLD='\033[1m'
DIM='\033[2m'
RED='\033[31m'
GREEN='\033[32m'
YELLOW='\033[33m'
BLUE='\033[34m'
MAGENTA='\033[35m'
CYAN='\033[36m'
WHITE='\033[37m'

# -----------------------------
# 基础 UI
# -----------------------------
show_line() {
    printf '%b\n' "${DIM}${BLUE}────────────────────────────────────────────────────────────────────${RESET}"
}

show_header() {
    printf '%b\n' "${CYAN}╭────────────────────────────────────────────────────────────────────╮${RESET}"
    printf '%b\n' "${CYAN}│${RESET} ${BOLD}${WHITE}XrayR${RESET} ${DIM}·${RESET} ${GREEN}智能安装与管理面板${RESET} (${BOLD}${CYAN}${SCRIPT_VERSION}${RESET} · 多镜像加速 / 高容错版)          ${CYAN}│${RESET}"
    printf '%b\n' "${CYAN}│${RESET} ${DIM}支持持久化断点续传 · 自动故障转移 · 无损覆盖重装${RESET}                   ${CYAN}│${RESET}"
    printf '%b\n' "${CYAN}╰────────────────────────────────────────────────────────────────────╯${RESET}"
}

show_banner() {
    clear 2>/dev/null || true
    printf '%b\n' "${MAGENTA}██╗  ██╗██████╗  █████╗ ██╗   ██╗██████╗${RESET}"
    printf '%b\n' "${MAGENTA}╚██╗██╔╝██╔══██╗██╔══██╗╚██╗ ██╔╝██╔══██╗${RESET}"
    printf '%b\n' "${BLUE} ╚███╔╝ ██████╔╝███████║ ╚████╔╝ ██████╔╝${RESET}"
    printf '%b\n' "${CYAN} ██╔██╗ ██╔══██╗██╔══██║  ╚██╔╝  ██╔══██╗${RESET}"
    printf '%b\n' "${GREEN}██╔╝ ██╗██║  ██║██║  ██║   ██║   ██║  ██║${RESET}"
    printf '%b\n' "${GREEN}╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═╝   ╚═╝   ╚═╝  ╚═╝${RESET}"
    echo
    show_header
    printf '%b\n' " ${DIM}版本: ${SCRIPT_VERSION}  |  仓库: https://github.com/${GITHUB_USER}/${REPO_NAME}${RESET}"
    show_line
}

section_title() {
    local title="$1"
    local subtitle="${2:-}"
    echo
    printf '%b\n' "${BOLD}${CYAN}◆ ${title}${RESET}"
    [[ -n "${subtitle}" ]] && printf '%b\n' "  ${DIM}${subtitle}${RESET}"
    show_line
}

status_ok() {
    printf '%b\n' "  ${GREEN}✔${RESET} $1"
}

status_warn() {
    printf '%b\n' "  ${YELLOW}⚠${RESET} $1"
}

status_error() {
    printf '%b\n' "  ${RED}✖${RESET} $1"
}

pause_screen() {
    echo
    read -r -p "  按 Enter 返回..." _ || true
}

# -----------------------------
# 异常处理与自动清理
# -----------------------------
cleanup() {
    rm -rf "${TEMP_DIR}" 2>/dev/null || true
    # 若安装中途异常退出且备份尚未恢复，自动还原原配置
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
    status_error "脚本执行失败 (行号: ${line_no}, 退出码: ${exit_code})"
    printf '%b\n' "  ${DIM}失败命令: ${failed_cmd}${RESET}"
    exit "${exit_code}"
}

trap cleanup EXIT
trap 'on_error "${LINENO}" "${BASH_COMMAND}"' ERR
trap 'echo; exit 130' INT TERM

# -----------------------------
# 权限与系统检测
# -----------------------------
require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        status_error "本脚本必须以 root 用户运行。"
        printf '%b\n' "  ${DIM}请执行: sudo -i${RESET}"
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
        status_error "无法识别当前系统的初始化系统 (仅支持 systemd / OpenRC)。"
        exit 1
    fi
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

# -----------------------------
# 服务管理
# -----------------------------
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
    printf '%b\n' "  ${DIM}正在查看实时日志，按 Ctrl+C 返回菜单...${RESET}"
    echo
    # 临时放行 SIGINT 给子进程并屏蔽非零返回触发 ERR，确保按 Ctrl+C 后平滑返回菜单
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

# -----------------------------
# 环境检测
# -----------------------------
get_architecture() {
    case "$(uname -m)" in
        x86_64|amd64) echo "64" ;;
        aarch64|arm64) echo "arm64" ;;
        armv7l|armv6l) echo "arm" ;;
        *)
            status_error "不支持的 CPU 架构: $(uname -m)"
            exit 1
            ;;
    esac
}

detect_environment() {
    section_title "环境检测" "识别网络环境与部署位置"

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
        printf '%b\n' "  ${YELLOW}●${RESET} 网络环境    ${BOLD}NAT / 内网环境${RESET} ${DIM}(${ip_stack})${RESET}"
    else
        printf '%b\n' "  ${GREEN}●${RESET} 网络环境    ${BOLD}独立公网服务器${RESET} ${DIM}(${ip_stack})${RESET}"
    fi

    printf '%b\n' "  ${DIM}└─${RESET} 安装路径    ${CONFIG_DIR}"
    printf '%b\n' "  ${DIM}└─${RESET} 初始化系统  ${INIT_SYSTEM}"
    printf '%b\n' "  ${DIM}└─${RESET} 内存限制    GOMEMLIMIT=$(calc_gomemlimit)"
    show_line
}

# -----------------------------
# 依赖安装
# -----------------------------
install_dependencies() {
    printf '%b\n' "  ${BLUE}▸${RESET} 检查基础依赖 ${DIM}(curl / unzip / ca-certificates)${RESET}"

    if command -v curl >/dev/null 2>&1 &&
       command -v unzip >/dev/null 2>&1; then
        status_ok "基础依赖已全部就绪"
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
        status_error "未找到支持的系统包管理器 (支持 apt/dnf/yum/pacman/zypper/apk)。"
        exit 1
    fi

    status_ok "依赖组件安装完成"
}

# -----------------------------
# 强效内存缓存清理 (兼容容器/只读 proc)
# -----------------------------
drop_caches_safe() {
    sync 2>/dev/null || true
    if [[ -w /proc/sys/vm/drop_caches ]]; then
        { echo 3 > /proc/sys/vm/drop_caches; } 2>/dev/null || true
    fi
}

# -----------------------------
# 智能断点续传下载器 (支持 IPv4/IPv6 与损坏分片自愈)
# -----------------------------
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

    for proxy in "${GH_PROXIES[@]}"; do
        local current_url
        current_url="$(build_proxy_url "${proxy}" "${raw_url}")"
        local proxy_tag="${proxy:-官方源直连}"

        printf '%b\n' "  ${BLUE}▸${RESET} 尝试源: ${DIM}${proxy_tag}${RESET}"

        # 每个镜像源支持最多 5 次断点续传重试
        local attempt=1
        while (( attempt <= 5 )); do
            if [[ -f "${part_file}" && -s "${part_file}" ]]; then
                local current_bytes
                current_bytes="$(wc -c < "${part_file}" 2>/dev/null | tr -d '[:space:]' || echo 0)"
                printf '%b\n' "    ${DIM}↳ 正在从第 ${current_bytes} 字节续传 (重试 ${attempt}/5)...${RESET}"
            fi

            local curl_rc=0
            curl -fL -C - --connect-timeout 8 --max-time 180 \
                -o "${part_file}" "${current_url}" || curl_rc=$?

            if (( curl_rc == 0 )); then
                # 校验下载的 ZIP 包是否完整有效
                if [[ -s "${part_file}" ]] && unzip -tq "${part_file}" >/dev/null 2>&1; then
                    mv -f "${part_file}" "${target_path}"
                    download_success=true
                    status_ok "核心文件下载并校验通过 [${proxy_tag}]"
                    break 2
                else
                    # 下载返回 200 但文件非有效 ZIP (例如代理返回错误页或文件损坏)，清理后重下
                    status_warn "下载文件校验失败，清理异常分片后重试 (${attempt}/5)..."
                    rm -f "${part_file}" 2>/dev/null || true
                fi
            elif (( curl_rc == 33 || curl_rc == 22 )) && [[ -f "${part_file}" ]]; then
                # 33: 服务器不支持断点续传; 22: HTTP 4xx/5xx (含 416 Range Not Satisfiable)
                rm -f "${part_file}" 2>/dev/null || true
            fi

            attempt=$((attempt + 1))
            sleep 1
        done

        status_warn "当前镜像节点重试耗尽或校验未通过，切换下一个源..."
        # 换源前清理不兼容的 part 文件，避免因代理源差异导致拼接异常
        rm -f "${part_file}" 2>/dev/null || true
    done

    if [[ "${download_success}" != "true" ]]; then
        status_error "所有源均下载失败，请检查机器网络或防火墙连通性。"
        exit 1
    fi
}

# -----------------------------
# 下载与安装 (防 OOM 序列化解压)
# -----------------------------
download_and_extract() {
    local arch="$1"
    local raw_url="https://github.com/${GITHUB_USER}/${REPO_NAME}/releases/download/${RELEASE_VERSION}/XrayR-linux-${arch}.zip"
    local zip_file="${CONFIG_DIR}/XrayR_download.zip"

    mkdir -p "${CONFIG_DIR}"

    printf '%b\n' "  ${BLUE}▸${RESET} 下载核心资源包 ${DIM}架构: ${arch} / Release: ${RELEASE_VERSION}${RESET}"

    drop_caches_safe
    download_file_resilient "${zip_file}" "${raw_url}"
    drop_caches_safe

    printf '%b\n' "  ${BLUE}▸${RESET} 执行序列化流式解压 ${DIM}(单文件流控，防止内存暴涨重启)${RESET}"

    # 1. 备份已有 config.yml
    if [[ -f "${CONFIG_DIR}/config.yml" ]]; then
        cp -f "${CONFIG_DIR}/config.yml" "${BACKUP_CONFIG}"
        RESTORE_PENDING=true
    fi

    # 2. 逐行安全读取 ZIP 包内文件列表 (避免文件名含空格或通配符出错)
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

    # 3. 兼容嵌套子目录情况 (保留隐藏文件)
    local subfolder
    subfolder="$(find "${CONFIG_DIR}" -maxdepth 1 -type d -name "XrayR-linux-*" -print -quit 2>/dev/null || true)"
    if [[ -n "${subfolder}" && -d "${subfolder}" ]]; then
        cp -rf "${subfolder}/." "${CONFIG_DIR}/" 2>/dev/null || true
        rm -rf "${subfolder}"
        sync 2>/dev/null || true
    fi

    # 4. 兼容二进制大小写命名
    if [[ ! -f "${BINARY_PATH}" && -f "${CONFIG_DIR}/xrayr" ]]; then
        mv -f "${CONFIG_DIR}/xrayr" "${BINARY_PATH}"
    fi

    # 5. 还原原有配置文件，或从示例模板初始化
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

    # 6. 补充确保规范目录结构
    mkdir -p "${CONFIG_DIR}/cert"
    touch "${CONFIG_DIR}/debug.log"

    # 7. 设置权限 (兼容 BusyBox / GNU coreutils)
    [[ -f "${BINARY_PATH}" ]] && chmod 755 "${BINARY_PATH}"
    chmod 700 "${CONFIG_DIR}/cert"
    chmod 644 "${CONFIG_DIR}/debug.log"
    local f
    for f in "${CONFIG_DIR}"/*.json "${CONFIG_DIR}"/*.dat; do
        [[ -f "${f}" ]] && chmod 644 "${f}"
    done

    # 8. 清理压缩包与缓存
    rm -f "${zip_file}" "${zip_file}.part"
    drop_caches_safe

    status_ok "完整目录结构部署成功 (cert/, *.json, *.dat, debug.log)"
}

# -----------------------------
# 二进制自检
# -----------------------------
check_binary() {
    printf '%b\n' "  ${BLUE}▸${RESET} 执行核心程序自检"

    if [[ ! -f "${BINARY_PATH}" ]]; then
        status_error "未找到核心二进制文件: ${BINARY_PATH}"
        exit 1
    fi
    chmod 755 "${BINARY_PATH}"

    if "${BINARY_PATH}" version >/dev/null 2>&1 || \
       "${BINARY_PATH}" --version >/dev/null 2>&1 || \
       "${BINARY_PATH}" -version >/dev/null 2>&1; then
        status_ok "核心程序自检通过 (${DIM}$(get_xrayr_version)${RESET})"
    else
        status_error "核心程序无法正常执行 (请检查 CPU 架构或系统 libc 兼容性)"
        exit 1
    fi
}

# -----------------------------
# 服务注册
# -----------------------------
register_service() {
    section_title "注册系统服务" "配置开机启动与后台运行"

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
        status_ok "systemd 服务已注册 (运行目录: ${CONFIG_DIR}, GOMEMLIMIT=${mem_limit})"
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
        status_ok "OpenRC 服务已注册 (运行目录: ${CONFIG_DIR}, GOMEMLIMIT=${mem_limit})"
    fi

    srv_enable
    status_ok "已设置开机自动启动"
}

# -----------------------------
# 安装管理命令 (支持本地同步 + 远程防污染校验)
# -----------------------------
install_management_command() {
    printf '%b\n' "  ${BLUE}▸${RESET} 配置全局管理命令 ${BOLD}xrayr${RESET}"

    mkdir -p "${TEMP_DIR}"
    local temp_script="${TEMP_DIR}/xrayr_mgmt.sh"
    local self_path="${BASH_SOURCE[0]:-}"
    local self_real=""
    local cmd_real=""

    if [[ -n "${self_path}" && -f "${self_path}" && -r "${self_path}" ]]; then
        self_real="$(readlink -f "${self_path}" 2>/dev/null || echo "${self_path}")"
        cmd_real="$(readlink -f "${SYSTEM_CMD_PATH}" 2>/dev/null || echo "${SYSTEM_CMD_PATH}")"
        # 从本地脚本文件执行时，直接安装当前脚本，避免本地新版本被远端旧脚本覆盖
        if [[ "${self_real}" != "${cmd_real}" ]]; then
            sed 's/\r$//' "${self_path}" > "${temp_script}"
            if [[ -s "${temp_script}" ]] && head -n 1 "${temp_script}" | grep -q '^#!/'; then
                install -m 0755 "${temp_script}" "${SYSTEM_CMD_PATH}"
                ln -sfn "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR
                rm -f "${temp_script}"
                status_ok "全局管理命令已配置 (本地同步 ${SCRIPT_VERSION})"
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
            # 校验文件非空且首行为有效 Shebang，防止代理返回 HTML 错误页污染命令
            if [[ -s "${temp_script}" ]] && head -n 1 "${temp_script}" | grep -q '^#!/'; then
                install -m 0755 "${temp_script}" "${SYSTEM_CMD_PATH}"
                ln -sfn "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR
                rm -f "${temp_script}"
                script_synced=true
                status_ok "全局管理命令已配置 (远端同步)"
                break
            fi
        fi
    done

    if [[ "${script_synced}" != "true" ]]; then
        rm -f "${temp_script}"
        if [[ -x "${SYSTEM_CMD_PATH}" ]]; then
            ln -sfn "${SYSTEM_CMD_PATH}" /usr/local/bin/XrayR
            status_warn "远程管理脚本同步受阻，继续保留现有全局管理命令"
        else
            status_warn "远程管理脚本同步受阻，跳过全局快捷命令安装"
        fi
    fi
}

# -----------------------------
# 安装与重装流程
# -----------------------------
show_install_process() {
    local is_reinstall="${1:-false}"
    show_banner

    if [[ "${is_reinstall}" == "true" ]]; then
        section_title "重新安装 XrayR" "停止当前服务并覆盖核心文件"
    else
        section_title "安装 XrayR" "开始执行全自动部署流程"
    fi

    detect_environment

    printf '%b\n' " ${BOLD}${CYAN}[1/4]${RESET} ${WHITE}初始化系统运行环境${RESET}"
    show_line
    install_dependencies

    echo
    printf '%b\n' " ${BOLD}${CYAN}[2/4]${RESET} ${WHITE}准备配置目录与服务状态${RESET}"
    show_line

    printf '%b\n' "  ${BLUE}▸${RESET} 创建配置目录 ${DIM}${CONFIG_DIR}${RESET}"
    mkdir -p "${CONFIG_DIR}"

    srv_stop
    status_ok "配置目录与服务状态准备完成"

    echo
    printf '%b\n' " ${BOLD}${CYAN}[3/4]${RESET} ${WHITE}部署完整程序包与资源文件${RESET}"
    show_line

    local arch
    arch="$(get_architecture)"
    download_and_extract "${arch}"
    check_binary

    echo
    printf '%b\n' " ${BOLD}${CYAN}[4/4]${RESET} ${WHITE}注册系统服务与管理命令${RESET}"
    show_line

    register_service
    install_management_command

    echo
    printf '%b\n' "${GREEN}${BOLD}╭────────────────────────────────────────────────────────────────────╮${RESET}"
    if [[ "${is_reinstall}" == "true" ]]; then
        printf '%b\n' "${GREEN}${BOLD}│${RESET}  ✔ XrayR 重新安装完成！原配置文件已自动保留并恢复。                ${GREEN}${BOLD}│${RESET}"
    else
        printf '%b\n' "${GREEN}${BOLD}│${RESET}  ✔ XrayR 安装与部署已成功完成！                                    ${GREEN}${BOLD}│${RESET}"
    fi
    printf '%b\n' "${GREEN}${BOLD}╰────────────────────────────────────────────────────────────────────╯${RESET}"
    echo
    printf '%b\n' "  ${DIM}以后可直接输入${RESET} ${BOLD}${CYAN}xrayr${RESET} ${DIM}打开管理面板，或使用${RESET} ${CYAN}xrayr help${RESET} ${DIM}查看快捷命令${RESET}"

    if [[ "${is_reinstall}" == "true" ]]; then
        if srv_restart; then
            status_ok "服务已自动重启并运行正常"
        else
            status_warn "服务自动重启失败，请检查 config.yml 配置或查看实时日志"
        fi
        pause_screen
    else
        sleep 2
        show_manage_menu
    fi
}

# -----------------------------
# 配置文件编辑 (无改动跳过重启)
# -----------------------------
edit_config_file() {
    local cfg="${CONFIG_DIR}/config.yml"
    if [[ ! -f "${cfg}" ]]; then
        status_error "配置文件不存在: ${cfg}"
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
        status_error "系统中没有找到可用的文本编辑器 (nano / vim / vi)"
        return 0
    fi

    local hash_before hash_after
    hash_before="$(cksum "${cfg}" 2>/dev/null || true)"

    "${editor_cmd}" "${cfg}" || true

    if [[ ! -f "${cfg}" ]]; then
        status_warn "配置文件已被移除"
        return 0
    fi

    chmod 600 "${cfg}"
    hash_after="$(cksum "${cfg}" 2>/dev/null || true)"

    if [[ "${hash_before}" == "${hash_after}" ]]; then
        status_ok "配置文件未发生变更，跳过服务重启"
    else
        if srv_restart; then
            status_ok "配置已保存并成功重启 XrayR 服务"
        else
            status_warn "配置已保存，但服务重启失败，请查看实时日志排查"
        fi
    fi
}

# -----------------------------
# 卸载
# -----------------------------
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

    status_ok "XrayR 已完全卸载"
    exit 0
}

# -----------------------------
# 管理菜单
# -----------------------------
show_manage_menu() {
    while true; do
        show_banner

        if srv_is_active; then
            printf '%b\n' "  ${GREEN}●${RESET} 服务状态    ${GREEN}${BOLD}运行中${RESET}"
        else
            printf '%b\n' "  ${RED}●${RESET} 服务状态    ${RED}${BOLD}已停止${RESET}"
        fi
        printf '%b\n' "  ${DIM}├─${RESET} 核心版本    $(get_xrayr_version)"
        printf '%b\n' "  ${DIM}├─${RESET} 初始化系统  ${INIT_SYSTEM}"
        printf '%b\n' "  ${DIM}└─${RESET} 配置路径    ${CONFIG_DIR}/config.yml"

        echo
        printf '%b\n' "${BOLD}${WHITE}服务操作${RESET}"
        printf '%b\n' "  ${GREEN}1${RESET}  启动服务"
        printf '%b\n' "  ${GREEN}2${RESET}  停止服务"
        printf '%b\n' "  ${GREEN}3${RESET}  重启服务"
        printf '%b\n' "  ${GREEN}4${RESET}  查看实时日志"

        echo
        printf '%b\n' "${BOLD}${WHITE}配置与维护${RESET}"
        printf '%b\n' "  ${GREEN}5${RESET}  重新安装 / 覆盖更新 ${DIM}(保留原有 config.yml)${RESET}"
        printf '%b\n' "  ${GREEN}6${RESET}  编辑配置文件"
        printf '%b\n' "  ${GREEN}7${RESET}  查看服务详细状态"

        echo
        printf '%b\n' "${BOLD}${WHITE}系统管理${RESET}"
        printf '%b\n' "  ${RED}10${RESET} 卸载 XrayR"
        printf '%b\n' "  ${RED}0${RESET}  退出面板"

        show_line
        local menu_num=""
        read -r -p "  请输入选项 [0/1-7/10]: " menu_num || { echo; exit 0; }
        echo

        case "${menu_num}" in
            1)
                if srv_start; then
                    status_ok "服务已成功启动"
                else
                    status_error "服务启动失败，请检查配置或查看日志 (选项 4)"
                fi
                pause_screen
                ;;
            2)
                srv_stop
                status_ok "服务已停止"
                pause_screen
                ;;
            3)
                if srv_restart; then
                    status_ok "服务已成功重启"
                else
                    status_error "服务重启失败，请检查配置或查看日志 (选项 4)"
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
                status_warn "无效选项，请重新输入"
                sleep 1
                ;;
        esac
    done
}

# -----------------------------
# CLI 快捷帮助
# -----------------------------
show_help() {
    printf '%b\n' "${BOLD}XrayR-AutoInstall ${SCRIPT_VERSION}${RESET} 用法:"
    printf '%b\n' "  xrayr             打开交互式管理面板"
    printf '%b\n' "  xrayr start       启动 XrayR 服务"
    printf '%b\n' "  xrayr stop        停止 XrayR 服务"
    printf '%b\n' "  xrayr restart     重启 XrayR 服务"
    printf '%b\n' "  xrayr status      查看服务状态"
    printf '%b\n' "  xrayr log         查看实时日志"
    printf '%b\n' "  xrayr reinstall   覆盖重装 (保留 config.yml)"
    printf '%b\n' "  xrayr uninstall   卸载 XrayR"
    printf '%b\n' "  xrayr version     显示脚本与核心版本"
}

# -----------------------------
# 主程序
# -----------------------------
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
            if srv_start; then status_ok "服务已启动"; else status_error "服务启动失败"; exit 1; fi
            return 0
            ;;
        stop)
            srv_stop
            status_ok "服务已停止"
            return 0
            ;;
        restart)
            if srv_restart; then status_ok "服务已重启"; else status_error "服务重启失败"; exit 1; fi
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
            status_error "未知参数: ${subcmd}"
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
