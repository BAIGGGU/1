#!/bin/sh
#===============================================================================
# 脚本名称：system_setup.sh
# 兼容性：POSIX sh（可直接用 sh 运行，兼容 Alpine/BusyBox ash、dash、bash）
#
# 功能描述：
#   1) 检测 Linux 系统信息（架构、发行版、内核、CPU、内存、磁盘等）
#   2) 自动检测服务器地域（国内/国外），后续下载按结果自动选择镜像源（可手动强制覆盖）
#   3) 交互式菜单（0=退出 / 1=安装 Docker / 2=系统重装 / 3=终端美化 / 4=实时监控 / 5=安装桌面+VNC / 6=设置中文 / 7=安装程序 / 8=自适应换源）
#   4) 按检测到的架构与发行版自适应安装 Docker + Docker Compose 并配置开机自启
#   5) 创建 Arch + LXQt + 中文环境 + VNC 容器，成功后回传容器信息与 VNC 连接地址
#   6) 系统重装：下载 bin456789/reinstall 脚本，全量复刻其支持的系统（20 种 Linux 发行版
#      多版本可选 + Windows ISO + DD 镜像 + netboot.xyz/Talos/Alpine Live 等特殊模式）
#   7) 终端一键美化：安装 zsh + oh-my-zsh + powerlevel10k 主题 + 自动补全/语法高亮插件
#   8) 实时系统监控：实时刷新 CPU/内存/磁盘/网络/负载等指标
#   9) 安装桌面环境 + VNC：可选 GNOME/KDE/XFCE/LXQt/LXDE/Cinnamon/MATE/Budgie/Deepin/
#      i3/awesome/openbox 等，安装后自动配置并运行 VNC，账户密码使用当前用户账户密码，
#      完成后自动为桌面用户设置中文环境
#      VNC 后端统一采用 Xvfb + x11vnc + Mesa llvmpipe（软件 GLX），兼容所有桌面、
#      彻底解决云服务器无 GPU 时 Xvnc 缺少 GLX 导致的黑屏；xstartup 自动补齐
#      dbus 会话总线、XDG/Qt 环境与系统 xinitrc.d（修复 Arch dbus 缺 DISPLAY 黑屏）
#  10) 设置中文：安装中文字体、生成 zh_CN.UTF-8 locale，可选当前用户/全部用户/自选用户
#  11) 安装程序：可选 Telegram Desktop / Firefox 等，按发行版与架构自适应安装；
#      安装后自动探测真实启动命令（如 Arch 的 Telegram 为大写 T 的 Telegram，而非包名 telegram-desktop）
#  12) 自适应换源：自动识别系统与地域，切换国内镜像（TUNA/USTC/阿里/腾讯）或官方源，
#      覆盖 Debian/Ubuntu/Kali、Arch/Manjaro(含 ARM)、Alpine、Fedora、RHEL 系、openSUSE
#
# 使用方法：
#   sudo sh system_setup.sh        # Alpine 等无 bash 环境
#   sudo bash system_setup.sh      # 有 bash 的环境同样可用
#===============================================================================

set -u
umask 022

# 组合错误输出 + 退出：便于多处写 error; exit 1 → die "msg"
die() { error "$*"; exit 1; }

#------------------------ 可配置参数（按需修改）------------------------
USE_CN_MIRROR=2                 # 2=自动检测(默认) 1=强制国内源 0=强制国外源
CONTAINER_NAME="arch-lxqt-vnc"  # VNC 容器名称
IMAGE_NAME="arch-lxqt-vnc"      # 镜像名称
VNC_PORT=5901                   # 宿主机映射端口（VNC 连接地址使用此端口）
VNC_PASSWORD="vnc123456"        # VNC 连接密码（建议修改）
VNC_RESOLUTION="1920x1080"      # VNC 分辨率
VNC_DEPTH=24                    # 色深
#----------------------------------------------------------------------

#------------------------ 颜色输出辅助 --------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
BOLD='\033[1m'
DIM='\033[2m'
NC='\033[0m'

# 终端宽度（尽可能自动探测，失败回退 80）
TERM_W=${TERM_W:-}
if [ -z "$TERM_W" ]; then
    TERM_W=$(stty size 2>/dev/null | awk '{print $2}')
    [ -z "$TERM_W" ] || [ "$TERM_W" -lt 40 ] 2>/dev/null && TERM_W=80
fi

# 图标前缀：默认启用 Unicode 图标；老旧/纯 ASCII 终端可 `export USE_ICONS=0` 禁用
USE_ICONS=${USE_ICONS:-1}
if [ "$USE_ICONS" = "1" ]; then
    I_INFO='ℹ ';  I_OK='✓ ';   I_WARN='⚠ ';  I_ERR='✗ '
    I_TASK='→ ';  I_GEAR='⚡ ';  I_DISK='💾 '
else
    I_INFO='[I] '; I_OK='[OK] '; I_WARN='[!] '; I_ERR='[X] '
    I_TASK='> ';   I_GEAR='* ';   I_DISK='D '
fi

# 核心原则：
#   %b ← 只放 ANSI escape 变量（$BLUE $BOLD $NC ...）
#   %s ← 只放纯文本（title/subtitle/空格/_repeat 输出）
info()  { printf '%b%s %b\n' "$BLUE${BOLD}${I_INFO}[信息]${NC}${NC}"    "$*" "$NC"; }
ok()    { printf '%b%s %b\n' "$GREEN${BOLD}${I_OK}[成功]${NC}${NC}"    "$*" "$NC"; }
warn()  { printf '%b%s %b\n' "$YELLOW${BOLD}${I_WARN}[警告]${NC}${NC}" "$*" "$NC"; }
error() { printf '%b%s %b\n' "$RED${BOLD}${I_ERR}[错误]${NC}${NC}"    "$*" "$NC"; }
step()  { printf '%b%s %b\n' "$CYAN${BOLD}${I_TASK}[执行]${NC}${BOLD}" "$*" "$NC"; }

# 从 /etc/os-release 安全取值（awk 直接读，不用 source/eval，值里有空格也不会被当命令）
_osget() { awk -F= -v k="$1" '$1==k{gsub(/^"|"$/, "", $2); print $2; exit}' /etc/os-release 2>/dev/null; }

# 用 awk 生成 N 个指定字符（纯文本，不用 ANSI，走 %s）
_repeat() { awk -v n="${1:-40}" -v c="${2:-═}" 'BEGIN{s="";for(i=0;i<n;i++)s=s c;print s}'; }

# $1=标题  $2=可选副标题  $3=可选颜色(默认蓝)
section() {
    local title="$1" sub="${2:-}" c="${3:-$BLUE}"
    local width=$((TERM_W - 4))
    local text="$title"
    [ -n "$sub" ] && text="$title  ·  $sub"
    local pad=$(( (width - ${#text}) / 2 ))
    [ "$pad" -lt 2 ] && pad=2
    local top bottom body_inner
    top=$(_repeat "$width" "═")
    body_inner=$(_repeat "$((width - ${#text} - 2))" " ")
    bottom=$top
    printf '\n  %b╔%s╗%b\n'           "$c" "$top"          "$NC"
    printf '  %b║%b %s %s%b║%b\n'    "$c" "$BOLD" "$text" "$body_inner" "$c" "$NC"
    printf '  %b╚%s╝%b\n'           "$c" "$bottom"       "$NC"
}

# $1=颜色  $2=可选中心标签
hr() {
    local c="${1:-$CYAN}" label="${2:-}"
    local width=$((TERM_W - 4))
    if [ -n "$label" ]; then
        local side=$(( (width - ${#label} - 4) / 2 ))
        [ "$side" -lt 1 ] && side=1
        local left_tag right_tag
        left_tag=$(_repeat "$side" "─")
        right_tag=$(_repeat "$side" "─")
        printf '  %b%s  %b%s%b  %s%b\n' "$c" "$left_tag" "$BOLD" "$label" "$c" "$right_tag" "$NC"
    else
        printf '  %b%s%b\n' "$c" "$(_repeat "$width" "─")" "$NC"
    fi
}

# 启动横幅：动态宽度 + 居中
banner() {
    local w=$((TERM_W - 4))
    local title="Linux 系统配置工具箱  v1.0"
    local subtitle="一键检测 · 换源 · 桌面+VNC · 终端美化 · 程序 · 监控"
    local tpad=$(( (w - ${#title}) / 2 ))
    local spad=$(( (w - ${#subtitle}) / 2 ))
    [ "$tpad" -lt 0 ] && tpad=0
    [ "$spad" -lt 0 ] && spad=0
    local top bottom row
    top=$(_repeat "$w" "═")
    bottom=$top
    row=$(_repeat "$w" " ")
    printf '%b\n' "$CYAN"
    printf '  ╔%s╗\n'         "$top"
    printf '  ║%s║\n'         "$row"
    printf '  ║%s%b%s%b%s%b%s║%b\n' \
        "$(_repeat "$tpad" " ")" \
        "$BOLD$CYAN" "$title" "$CYAN" \
        "$(_repeat "$((w - tpad - ${#title}))" " ")" "$NC"
    printf '  ║%s%b%s%b%s%b%s║%b\n' \
        "$(_repeat "$spad" " ")" \
        "$DIM$CYAN" "$subtitle" "$CYAN" \
        "$(_repeat "$((w - spad - ${#subtitle}))" " ")" "$NC"
    printf '  ║%s║\n'         "$row"
    printf '  ╚%s╝%b\n'       "$bottom" "$NC"
}

#------------------------ Spinner（长任务动画） -----------------------
_spinner_pid=""
spinner_start() { # $1=任务描述
    local frames='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    (
        local idx=0 frame
        while :; do
            idx=$(( (idx + 1) % 10 ))
            frame=$(printf '%s' "$frames" | awk -v i="$idx" '{print substr($0, i, 1)}')
            printf '\r\033[K  %b%b%s%b  %s%b' "$CYAN" "$BOLD" "$frame" "$CYAN" "$1" "$NC"
            sleep 0.12
        done
    ) &
    _spinner_pid=$!
}
spinner_stop() { # $1=成功消息（默认"完成"）；传空字符串则静默清除
    [ -n "$_spinner_pid" ] && kill "$_spinner_pid" 2>/dev/null
    _spinner_pid=""
    local msg="${1:-完成}"
    # 清掉当前 spinner 行
    printf '\r\033[K'
    if [ -n "$msg" ]; then
        ok "$msg"
    fi
}
#----------------------------------------------------------------------

#------------------------ 全局变量 ------------------------------------
HOSTNAME_N=""; KERNEL=""; RAW_ARCH=""; ARCH=""; ARCH_DESC=""
DISTRO_ID=""; DISTRO_NAME=""; DISTRO_VERSION=""; DISTRO_FAMILY=""; DISTRO_CODENAME=""
CPU_CORES=""; CPU_MODEL=""
MEM_TOTAL=""; MEM_USED=""; MEM_AVAIL=""; SWAP_TOTAL=""
ROOT_FS=""; ROOT_SIZE=""; ROOT_USED=""; ROOT_AVAIL=""; ROOT_USE_PCT=""
# 终端美化相关全局变量
P_OHMY=""; P_P10K=""; P_AS=""; P_SH=""
THEME_STYLE=""; BEAUTIFY_USERS=""
# 服务器地域检测（1=国内 0=国外 空=未知）
REGION_CN=""
# 函数回传变量（避免 set -u 下未定义；集中声明可一眼看出哪些函数会写全局）
DE_PKGS=""; DE_SESSION_CMD=""; DE_SESSION_ENV=""
PROG_PKGS=""; PROG_LAUNCH_CMD=""
CN_FONT_PKGS=""
VNC_BACKEND=""; XVNC_BIN=""; XTIGHT_BIN=""; X11VNC_BIN=""; XVFB_BIN=""; VNCPASSWD_BIN=""
#----------------------------------------------------------------------

check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        error "请使用 root 权限运行本脚本：sudo sh $0"
        exit 1
    fi
}

#============================ 系统信息检测 ============================
detect_system() {
    info "正在检测系统信息..."

    # 主机名
    HOSTNAME_N=$(hostname 2>/dev/null)
    [ -z "$HOSTNAME_N" ] && HOSTNAME_N="unknown"

    # 内核
    KERNEL=$(uname -r)

    # 架构
    RAW_ARCH=$(uname -m)
    case "$RAW_ARCH" in
        x86_64|amd64)            ARCH="amd64";   ARCH_DESC="x86_64 (AMD64)" ;;
        aarch64|arm64)           ARCH="arm64";   ARCH_DESC="ARM64 (AArch64)" ;;
        armv7l|armhf|armv6l)     ARCH="armhf";   ARCH_DESC="ARM 32-bit" ;;
        i386|i486|i586|i686)     ARCH="i386";    ARCH_DESC="x86 (32-bit)" ;;
        ppc64le)                 ARCH="ppc64le"; ARCH_DESC="PowerPC64LE" ;;
        s390x)                   ARCH="s390x";   ARCH_DESC="IBM Z (s390x)" ;;
        riscv64)                 ARCH="riscv64"; ARCH_DESC="RISC-V 64" ;;
        *)                       ARCH="$RAW_ARCH"; ARCH_DESC="$RAW_ARCH" ;;
    esac

    # 发行版：用 awk 直接读 /etc/os-release，彻底避开 eval（避免 DISTRO_NAME="Arch Linux ARM" 被拆成命令）
    DISTRO_ID="unknown"; DISTRO_NAME="Unknown"; DISTRO_VERSION="unknown"; DISTRO_CODENAME=""; ID_LIKE=""
    if [ -f /etc/os-release ]; then
        DISTRO_ID=$(_osget ID)
        DISTRO_NAME=$(_osget PRETTY_NAME)
        DISTRO_VERSION=$(_osget VERSION_ID)
        DISTRO_CODENAME=$(_osget UBUNTU_CODENAME)
        [ -z "$DISTRO_CODENAME" ] && DISTRO_CODENAME=$(_osget VERSION_CODENAME)
        ID_LIKE=$(_osget ID_LIKE)
        DISTRO_NAME="${DISTRO_NAME:-$DISTRO_ID}"
    elif [ -f /etc/redhat-release ]; then
        DISTRO_NAME=$(cat /etc/redhat-release)
        DISTRO_ID="rhel"
    fi

    # 发行版家族
    case "$DISTRO_ID" in
        ubuntu|debian|linuxmint|pop|neon|zorin|elementary|kali|raspbian|devuan|mx)
            DISTRO_FAMILY="debian" ;;
        centos|rhel|rocky|almalinux|ol|oracle|cloudlinux|eurolinux)
            DISTRO_FAMILY="rhel" ;;
        fedora|nobara)
            DISTRO_FAMILY="fedora" ;;
        arch|manjaro|endeavouros|garuda|artix)
            DISTRO_FAMILY="arch" ;;
        opensuse*|sles|suse)
            DISTRO_FAMILY="suse" ;;
        alpine)
            DISTRO_FAMILY="alpine" ;;
        *)
            case "${ID_LIKE:-}" in
                *debian*)                      DISTRO_FAMILY="debian" ;;
                *rhel*|*fedora*|*centos*)      DISTRO_FAMILY="rhel" ;;
                *arch*)                        DISTRO_FAMILY="arch" ;;
                *suse*)                        DISTRO_FAMILY="suse" ;;
                *)                             DISTRO_FAMILY="unknown" ;;
            esac
            ;;
    esac

    # CPU 核心数（busybox 也提供 nproc）
    CPU_CORES=$(nproc 2>/dev/null)
    [ -z "$CPU_CORES" ] && CPU_CORES=$(grep -c '^processor' /proc/cpuinfo 2>/dev/null)
    [ -z "$CPU_CORES" ] && CPU_CORES="unknown"

    # CPU 型号（x86 读 model name，ARM 读 Hardware，避免依赖 lscpu）
    CPU_MODEL=$(sed -n 's/^[Mm]odel name[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    if [ -z "$CPU_MODEL" ]; then
        CPU_MODEL=$(sed -n 's/^Hardware[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    fi

    # 内存（一次 awk 读完所有字段，避免 4 次独立进程）
    read -r MEM_TOTAL MEM_AVAIL MEM_USED SWAP_TOTAL <<EOF
$(awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} /^SwapTotal:/{s=$2} \
    END{printf "%.0f %.0f %.0f %.0f", t/1024, a/1024, (t-a)/1024, s/1024}' /proc/meminfo 2>/dev/null)
EOF
    [ -z "$MEM_TOTAL" ] && MEM_TOTAL="unknown"
    [ -z "$MEM_AVAIL" ] && MEM_AVAIL="unknown"
    [ -z "$MEM_USED" ] && MEM_USED="unknown"
    [ -z "$SWAP_TOTAL" ] && SWAP_TOTAL="unknown"
    MEM_TOTAL="${MEM_TOTAL} MiB"
    MEM_AVAIL="${MEM_AVAIL} MiB"
    MEM_USED="${MEM_USED} MiB"
    SWAP_TOTAL="${SWAP_TOTAL} MiB"

    # 磁盘（一次 df -h 读完整行，避免 5 次独立调用）
    read -r ROOT_FS ROOT_SIZE ROOT_USED ROOT_AVAIL ROOT_USE_PCT <<EOF
$(df -h / 2>/dev/null | awk 'NR==2{print $1, $2, $3, $4, $5}')
EOF
    [ -z "$ROOT_FS" ] && ROOT_FS="unknown"
    [ -z "$ROOT_SIZE" ] && ROOT_SIZE="unknown"
    [ -z "$ROOT_USED" ] && ROOT_USED="unknown"
    [ -z "$ROOT_AVAIL" ] && ROOT_AVAIL="unknown"
    [ -z "$ROOT_USE_PCT" ] && ROOT_USE_PCT="unknown"

    return 0
}

#=========================== 服务器地域检测 ============================
# 检测服务器位于国内还是国外，结果存入 REGION_CN（1=国内 0=国外 空=未知）
detect_region() {
    REGION_CN=""
    if ! command -v curl >/dev/null 2>&1; then
        return 0
    fi

    # 三个 API 并发请求（& + wait），取最先返回的非空结果；最坏延迟 = 单 API 超时 5s
    local country="" tmpdir pid1 pid2 pid3
    tmpdir=$(mktemp -d /tmp/syssetup-region.XXXXXX)
    curl -fsSL --max-time 5 "https://ipinfo.io/country" 2>/dev/null \
        | tr -d '[:space:]' > "$tmpdir/c1" & pid1=$!
    curl -fsSL --max-time 5 "https://api.country.is/" 2>/dev/null \
        | sed -n 's/.*"country"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' > "$tmpdir/c2" & pid2=$!
    curl -fsSL --max-time 5 "http://ip-api.com/json/?fields=countryCode" 2>/dev/null \
        | sed -n 's/.*"countryCode"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' > "$tmpdir/c3" & pid3=$!
    wait $pid1 $pid2 $pid3 2>/dev/null || true

    for f in "$tmpdir/c1" "$tmpdir/c2" "$tmpdir/c3"; do
        if [ -s "$f" ]; then
            country=$(cat "$f")
            break
        fi
    done
    rm -rf "$tmpdir" 2>/dev/null

    if [ -n "$country" ]; then
        case "$country" in
            CN|cn) REGION_CN="1" ;;
            *) REGION_CN="0" ;;
        esac
        return 0
    fi

    # 回退：连通性测速（清华源 vs GitHub）
    local t_cn t_gh
    t_cn=$(curl -s -o /dev/null -w '%{time_total}' --max-time 4 "https://mirrors.tuna.tsinghua.edu.cn/" 2>/dev/null)
    t_gh=$(curl -s -o /dev/null -w '%{time_total}' --max-time 4 "https://github.com" 2>/dev/null)
    if [ -n "$t_cn" ] && [ -z "$t_gh" ]; then
        REGION_CN="1"
    elif [ -n "$t_gh" ] && [ -z "$t_cn" ]; then
        REGION_CN="0"
    elif [ -n "$t_cn" ] && [ -n "$t_gh" ]; then
        if echo "$t_cn $t_gh" | awk '{exit !($1 < $2)}'; then
            REGION_CN="1"
        else
            REGION_CN="0"
        fi
    fi
    return 0
}

# 判断是否使用国内源：返回 0=用国内源，返回 1=用国外源
use_cn_mirror() {
    case "$USE_CN_MIRROR" in
        0) return 1 ;;   # 强制国外
        1) return 0 ;;   # 强制国内
        *) [ "$REGION_CN" = "1" ] ;;  # 自动检测
    esac
}

print_system_info() {
    section "系统信息汇总" "$DISTRO_NAME · $ARCH_DESC" "$GREEN"
    # 基本信息
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "主机名:"     "$NC" "$DIM" "$HOSTNAME_N"   "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "内核版本:"   "$NC" "$DIM" "$KERNEL"       "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "发行版:"     "$NC" "$DIM" "$DISTRO_NAME"  "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "发行版家族:" "$NC" "$DIM" "${DISTRO_FAMILY:-unknown}" "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "架构:"       "$NC" "$DIM" "$ARCH_DESC"    "$NC"
    hr "$GREEN" "CPU"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "CPU 核心数:" "$NC" "$DIM" "${CPU_CORES:-?}"  "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "CPU 型号:"   "$NC" "$DIM" "${CPU_MODEL:-unknown}" "$NC"
    hr "$GREEN" "内存"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "内存总量:"   "$NC" "$DIM" "${MEM_TOTAL:-?}"  "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "内存已用:"   "$NC" "$DIM" "${MEM_USED:-?}"    "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "内存可用:"   "$NC" "$DIM" "${MEM_AVAIL:-?}"   "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "Swap 总量:"  "$NC" "$DIM" "${SWAP_TOTAL:-?}"  "$NC"
    hr "$GREEN" "磁盘 /"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "文件系统:"   "$NC" "$DIM" "${ROOT_FS:-?}"     "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "总大小:"     "$NC" "$DIM" "${ROOT_SIZE:-?}"    "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "已用:"       "$NC" "$DIM" "${ROOT_USED:-?} (${ROOT_USE_PCT:-?})" "$NC"
    printf '  %b%-14s%b %b%s%b\n' "$CYAN" "可用:"       "$NC" "$DIM" "${ROOT_AVAIL:-?}"   "$NC"
    echo ""
}

#======================== 可扩展交互式菜单 ============================
# 用法: choose_menu "菜单标题" "选项1说明" "选项2说明" ...
# 返回: 0=退出, 1~N=对应选项；扩展时在调用处加参数、在主流程加分支即可
choose_menu() {
    local title="$1"; shift
    local count=0 i=0 opt choice

    echo "" >&2
    section "$title" "" "$BLUE" >&2
    for opt in "$@"; do
        i=$((i + 1))
        printf '  %b[%b%s%b]%b %s\n' "$DIM" "$BOLD$GREEN" "$i" "$DIM" "$NC" "$opt" >&2
    done
    count=$i
    hr "$BLUE" >&2
    printf '  %b[%b0%b]%b %s\n' "$DIM" "$BOLD$RED" "0" "$DIM" "$NC" "退出" >&2
    printf '\n' >&2

    while :; do
        printf '%b  %s  %b请输入选择 (0-%s): %b' "$CYAN" "❓" "$NC" "$count" "$NC" >&2
        read choice || { echo "" >&2; return 0; }
        case "$choice" in
            0) return 0 ;;
            [0-9]*)
                if [ "$choice" -ge 1 ] 2>/dev/null && [ "$choice" -le "$count" ] 2>/dev/null; then
                    return "$choice"
                fi
                ;;
        esac
        printf '\r  %b%b⚠ 输入无效，请重新输入%b\n' "$BOLD" "$YELLOW" "$NC" >&2
    done
}

#========================== Docker Compose ============================
ensure_docker_compose() {
    if docker compose version >/dev/null 2>&1; then
        ok "Docker Compose (v2) 已可用：$(docker compose version --short 2>/dev/null)"
        return 0
    fi
    warn "未检测到 docker compose 插件，正在安装独立版本..."
    local compose_arch="$ARCH"
    case "$ARCH" in
        amd64) compose_arch="x86_64" ;;
        arm64) compose_arch="aarch64" ;;
    esac
    local ver
    ver=$(curl -fsSL https://api.github.com/repos/docker/compose/releases/latest 2>/dev/null \
        | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -n 1)
    : "${ver:=v2.29.7}"
    local dir="/usr/local/lib/docker/cli-plugins"
    mkdir -p "$dir"
    curl -fsSL "https://github.com/docker/compose/releases/download/${ver}/docker-compose-linux-${compose_arch}" \
        -o "$dir/docker-compose"
    chmod +x "$dir/docker-compose"
    docker compose version
}

#=================== 各发行版 Docker 安装实现 ========================
install_docker_debian() {
    info "检测到 Debian/Ubuntu 系发行版，使用 apt 安装 Docker（官方源）"
    apt-get update -y
    apt-get install -y ca-certificates curl gnupg lsb-release
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${DISTRO_ID}/gpg" \
        | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
    chmod a+r /etc/apt/keyrings/docker.gpg
    local codename
    codename=$( _osget VERSION_CODENAME )
    [ -z "$codename" ] && codename=$( _osget UBUNTU_CODENAME )
    [ -z "$codename" ] && codename=$(lsb_release -cs 2>/dev/null)
    echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${DISTRO_ID} ${codename} stable" \
        > /etc/apt/sources.list.d/docker.list
    apt-get update -y
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

install_docker_rhel() {
    info "检测到 RHEL/CentOS/Rocky/Alma 系发行版，使用 yum/dnf 安装 Docker"
    local pm="dnf"; command -v dnf >/dev/null 2>&1 || pm="yum"
    local repo="centos"; [ "$DISTRO_ID" = "rhel" ] && repo="rhel"
    $pm -y install yum-utils dnf-plugins-core 2>/dev/null || true
    $pm config-manager --add-repo "https://download.docker.com/linux/${repo}/docker-ce.repo"
    $pm -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

install_docker_fedora() {
    info "检测到 Fedora，使用 dnf 安装 Docker"
    dnf -y install dnf-plugins-core
    dnf config-manager --add-repo https://download.docker.com/linux/fedora/docker-ce.repo
    dnf -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

install_docker_arch() {
    info "检测到 Arch 系发行版，使用 pacman 安装 Docker"
    pacman -Syu --noconfirm
    pacman -S --noconfirm docker docker-compose docker-buildx
}

install_docker_suse() {
    info "检测到 openSUSE/SLES，使用 zypper 安装 Docker"
    zypper --non-interactive install docker docker-compose
}

install_docker_alpine() {
    info "检测到 Alpine，使用 apk 安装 Docker"
    apk add --no-cache docker docker-cli-compose docker-cli-buildx
}

install_docker_fallback() {
    warn "未识别的发行版，尝试使用常见包管理器安装"
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -y && apt-get install -y docker.io docker-compose
    elif command -v dnf >/dev/null 2>&1; then
        dnf -y install docker docker-compose
    elif command -v yum >/dev/null 2>&1; then
        yum -y install docker docker-compose
    elif command -v pacman >/dev/null 2>&1; then
        pacman -S --noconfirm docker docker-compose
    elif command -v zypper >/dev/null 2>&1; then
        zypper --non-interactive install docker docker-compose
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache docker docker-cli-compose
    else
        error "无法确定包管理器，请手动安装 Docker"
        return 1
    fi
}

install_docker() {
    if command -v docker >/dev/null 2>&1; then
        info "检测到 Docker 已安装，跳过安装"
    else
        case "$DISTRO_FAMILY" in
            debian) install_docker_debian ;;
            rhel)   install_docker_rhel ;;
            fedora) install_docker_fedora ;;
            arch)   install_docker_arch ;;
            suse)   install_docker_suse ;;
            alpine) install_docker_alpine ;;
            *)      install_docker_fallback ;;
        esac
    fi
    enable_docker
    ensure_docker_compose
}

enable_docker() {
    info "配置 Docker 开机自启并启动"
    if command -v systemctl >/dev/null 2>&1; then
        systemctl daemon-reload
        systemctl enable --now docker 2>/dev/null || systemctl start docker
        systemctl enable --now containerd 2>/dev/null || true
    elif command -v rc-update >/dev/null 2>&1; then
        # Alpine / openrc
        rc-update add docker boot 2>/dev/null || true
        service docker start 2>/dev/null || true
    else
        service docker start 2>/dev/null || true
        warn "未检测到 systemd/openrc，请手动配置开机自启"
    fi
    if docker info >/dev/null 2>&1; then
        ok "Docker 守护进程运行正常"
    else
        warn "Docker 守护进程可能未运行，请检查"
    fi
}

#========================== 获取宿主机 IP ============================
get_host_ip() {
    local ip
    ip=$(ip -4 addr show scope global 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -n 1)
    [ -z "$ip" ] && ip=$(hostname -i 2>/dev/null | awk '{print $1}')
    [ -z "$ip" ] && ip="127.0.0.1"
    printf '%s' "$ip"
}

#=================== 创建 Arch + LXQt + 中文 + VNC 容器 ===============
create_vnc_container() {
    # 根据架构选择基础镜像：Arch 官方镜像仅 amd64；arm64 使用 Arch 家族的 Manjaro 官方多架构镜像
    local BASE_IMAGE="archlinux:base-devel"
    local IMG_TYPE="arch"
    case "$ARCH" in
        amd64) BASE_IMAGE="archlinux:base-devel";    IMG_TYPE="arch" ;;
        arm64) BASE_IMAGE="manjarolinux/base:latest"; IMG_TYPE="manjaro" ;;
        *)     warn "当前架构 ${ARCH_DESC} 无官方 Arch/Manjaro 镜像，回退使用 archlinux 镜像（可能失败）" ;;
    esac
    info "当前架构 ${ARCH_DESC}，使用基础镜像：${BASE_IMAGE}"

    info "开始创建 Arch + LXQt + 中文环境 + VNC 容器"
    local BUILD_DIR
    BUILD_DIR=$(mktemp -d /tmp/arch-lxqt-vnc.XXXXXX)

    # 生成容器入口脚本
    cat > "$BUILD_DIR/entrypoint.sh" <<'ENTRY'
#!/bin/sh
set -e

VNC_PASSWORD="${VNC_PASSWORD:-vnc123456}"
VNC_RESOLUTION="${VNC_RESOLUTION:-1920x1080}"
VNC_DEPTH="${VNC_DEPTH:-24}"
DISPLAY_NUM="${DISPLAY_NUM:-1}"

mkdir -p "$HOME/.vnc" "$HOME/.config"

# 生成 VNC 密码文件
echo "$VNC_PASSWORD" | vncpasswd -f > "$HOME/.vnc/passwd"
chmod 600 "$HOME/.vnc/passwd"

# 桌面启动脚本：中文输入法 + LXQt
cat > "$HOME/.vnc/xstartup" <<'XSTART'
#!/bin/sh
export LANG=zh_CN.UTF-8
export LC_ALL=zh_CN.UTF-8
export LANGUAGE=zh_CN:en
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx
fcitx5 -d >/dev/null 2>&1 &
exec dbus-launch --exit-with-session startlxqt
XSTART
chmod +x "$HOME/.vnc/xstartup"

# 清理残留锁文件
rm -f /tmp/.X*-lock /tmp/.X11-unix/X* 2>/dev/null || true

VNC_PORT=$((5900 + DISPLAY_NUM))

echo "==================================================================="
echo "  Arch + LXQt + 中文环境 VNC 启动中"
echo "  分辨率: ${VNC_RESOLUTION}   端口: ${VNC_PORT} (显示号 :${DISPLAY_NUM})"
echo "  连接密码: ${VNC_PASSWORD}"
echo "==================================================================="

# 直接启动 Xvnc（VNC + X server 一体），不加 -localhost 即监听所有网络接口
Xvnc ":${DISPLAY_NUM}" \
    -geometry "${VNC_RESOLUTION}" \
    -depth "${VNC_DEPTH}" \
    -rfbauth "$HOME/.vnc/passwd" \
    -SecurityTypes VncAuth \
    -desktop "Arch-LXQt-VNC" \
    -ac \
    >/tmp/xvnc.log 2>&1 &
XVNC_PID=$!

# 等待 Xvnc 就绪
sleep 2

# 启动 LXQt 桌面会话
DISPLAY=":${DISPLAY_NUM}" "$HOME/.vnc/xstartup" >/tmp/xstartup.log 2>&1 &

echo "VNC 服务已就绪（端口 ${VNC_PORT}）"

# 保持容器运行；Xvnc 退出则容器随之退出
wait "$XVNC_PID"
ENTRY
    chmod +x "$BUILD_DIR/entrypoint.sh"

    # 生成 Dockerfile（按架构区分基础镜像与仓库，公共部分通用）
    {
        echo "FROM ${BASE_IMAGE}"
        echo ""
        if [ "$IMG_TYPE" = "manjaro" ]; then
            # Manjaro（arm64）：Manjaro 仓库与 keyring
            if use_cn_mirror; then
                cat <<'MIRROR'
RUN printf 'Server = https://mirrors.tuna.tsinghua.edu.cn/manjaro/arm-stable/$repo/$arch\nServer = https://mirrors.aliyun.com/manjaro/arm-stable/$repo/$arch\n' > /etc/pacman.d/mirrorlist \
    && pacman -Syy --noconfirm
MIRROR
                echo ""
            fi
            cat <<'DOCKERFILE'
RUN pacman-key --init && pacman-key --populate archlinux manjaro && pacman -Syu --noconfirm
DOCKERFILE
        else
            # Arch（amd64）：Arch 官方仓库与 keyring
            if use_cn_mirror; then
                cat <<'MIRROR'
RUN echo 'Server = https://mirrors.tuna.tsinghua.edu.cn/archlinux/$repo/os/$arch' > /etc/pacman.d/mirrorlist \
    && pacman -Syy --noconfirm
MIRROR
                echo ""
            fi
            cat <<'DOCKERFILE'
RUN pacman-key --init && pacman-key --populate archlinux && pacman -Syu --noconfirm
DOCKERFILE
        fi
        # 以下公共部分（中文环境、LXQt、VNC、用户）对 Arch 与 Manjaro 通用
        cat <<'DOCKERFILE'

RUN sed -i 's/^#zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen \
    && sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen \
    && locale-gen

RUN pacman -S --noconfirm \
        lxqt \
        openbox \
        tigervnc \
        xorg-server \
        xorg-xinit \
        xf86-video-dummy \
        dbus \
        sudo \
        noto-fonts-cjk \
        fcitx5 \
        fcitx5-chinese-addons \
        fcitx5-configtool

RUN pacman -S --noconfirm wqy-microhei xterm which vim || true

RUN ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime

RUN useradd -m -G wheel -s /bin/bash vnc \
    && echo "vnc:vnc" | chpasswd \
    && echo "vnc ALL=(ALL) NOPASSWD: ALL" >> /etc/sudoers

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENV LANG=zh_CN.UTF-8 \
    LC_ALL=zh_CN.UTF-8 \
    LANGUAGE=zh_CN:en \
    DISPLAY=:1

EXPOSE 5901
USER vnc
WORKDIR /home/vnc
ENTRYPOINT ["/entrypoint.sh"]
DOCKERFILE
    } > "$BUILD_DIR/Dockerfile"

    info "开始构建镜像 ${IMAGE_NAME}:latest（首次构建耗时较长，请耐心等待）"
    if ! docker build -t "${IMAGE_NAME}:latest" "$BUILD_DIR"; then
        error "镜像构建失败，已终止（未继续启动容器）。请检查上方构建日志。"
        return 1
    fi

    # 若存在同名容器则先移除
    if docker ps -a --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
        warn "已存在同名容器 ${CONTAINER_NAME}，移除旧容器"
        docker rm -f "$CONTAINER_NAME" >/dev/null
    fi

    info "启动容器 ${CONTAINER_NAME}，映射端口 ${VNC_PORT} -> 5901"
    docker run -d \
        --name "$CONTAINER_NAME" \
        -p "${VNC_PORT}:5901" \
        -e VNC_PASSWORD="$VNC_PASSWORD" \
        -e VNC_RESOLUTION="$VNC_RESOLUTION" \
        -e VNC_DEPTH="$VNC_DEPTH" \
        --restart unless-stopped \
        "${IMAGE_NAME}:latest"

    sleep 3

    if ! docker ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
        error "容器未能正常运行，日志如下："
        docker logs "$CONTAINER_NAME" 2>&1 | tail -n 30 || true
        return 1
    fi

    rm -rf "$BUILD_DIR"

    # 回传容器信息与 VNC 连接地址
    local host_ip
    host_ip=$(get_host_ip)
    echo ""
    printf '%b════════════════════ 容器创建成功 ════════════════════%b\n' "$GREEN" "$NC"
    info "VNC 连接地址: ${host_ip}:${VNC_PORT}"
    info "VNC 连接密码: ${VNC_PASSWORD}"
    info "容器名称: ${CONTAINER_NAME}   镜像: ${IMAGE_NAME}:latest"
    echo ""
    info "容器内系统信息："
    docker exec "$CONTAINER_NAME" uname -a 2>/dev/null || true
    docker exec "$CONTAINER_NAME" sh -c 'grep PRETTY_NAME /etc/os-release' 2>/dev/null || true
    docker exec "$CONTAINER_NAME" sh -c 'free -h | head -n 2' 2>/dev/null || true
    echo ""
    warn "使用 VNC 客户端连接后，中文输入法快捷键：Ctrl+Space"
    printf '%b══════════════════════════════════════════════════════%b\n' "$GREEN" "$NC"
}

#=========================== 终端一键美化 ============================
# 通用包安装：按可用包管理器自适应安装指定包
install_pkg() {
    if command -v apk >/dev/null 2>&1; then
        apk add --no-cache "$@"
    elif command -v apt-get >/dev/null 2>&1; then
        apt-get update -y >/dev/null 2>&1
        apt-get install -y "$@"
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y "$@"
    elif command -v yum >/dev/null 2>&1; then
        yum install -y "$@"
    elif command -v pacman >/dev/null 2>&1; then
        # 常规同步（-Sy）：仅当本地数据库过期时才下载，避免每次安装都全量刷新浪费时间。
        # 桌面环境安装等对数据库一致性要求高的场景，会单独用 pacman -Syyu 强制刷新
        info "正在同步 pacman 软件包数据库..."
        pacman -Sy --noconfirm || { error "pacman 数据库同步失败，请检查 /etc/pacman.d/mirrorlist 镜像源与网络后重试"; return 1; }
        pacman -S --noconfirm "$@"
    elif command -v zypper >/dev/null 2>&1; then
        zypper install -y "$@"
    else
        error "未找到可用的包管理器"
        return 1
    fi
}

#=========================== 桌面环境 + VNC ============================
# 返回所选桌面的安装包列表（空格分隔）到 DE_PKGS；当前发行版不支持时返回空
de_packages() {
    local de="$1"
    DE_PKGS=""
    case "$DISTRO_FAMILY" in
        debian)
            case "$de" in
                gnome)    DE_PKGS="task-gnome-desktop" ;;
                kde)      DE_PKGS="kde-plasma-desktop plasma-nm" ;;
                xfce)     DE_PKGS="xfce4 xfce4-goodies" ;;
                # LXQt 元包默认不含窗口管理器，必须显式加 openbox，否则 VNC 连上黑屏
                lxqt)     DE_PKGS="lxqt openbox" ;;
                lxde)     DE_PKGS="lxde" ;;
                cinnamon) DE_PKGS="cinnamon-desktop-environment" ;;
                mate)     DE_PKGS="mate-desktop-environment" ;;
                budgie)   DE_PKGS="budgie-desktop budgie-desktop-view gnome-settings-daemon" ;;
                i3)       DE_PKGS="i3 dmenu" ;;
                awesome)  DE_PKGS="awesome" ;;
                openbox)  DE_PKGS="openbox obconf" ;;
            esac
            ;;
        rhel)
            case "$de" in
                gnome)    DE_PKGS="gnome-session gnome-shell gnome-terminal" ;;
                kde)      DE_PKGS="plasma-desktop plasma-workspace" ;;
                xfce)     DE_PKGS="xfce4-session xfce4-panel xfce4-terminal" ;;
                lxqt)     DE_PKGS="lxqt-session lxqt-panel" ;;
                mate)     DE_PKGS="mate-desktop mate-session-manager" ;;
                cinnamon) DE_PKGS="cinnamon" ;;
                i3)       DE_PKGS="i3 dmenu" ;;
                awesome)  DE_PKGS="awesome" ;;
                openbox)  DE_PKGS="openbox" ;;
            esac
            ;;
        fedora)
            # Fedora 用 dnf，包名与 RHEL 相近但部分不同；这里用 Fedora 仓库实际存在的包名，
            # 保证各桌面会话核心组件齐全（VNC 场景不依赖完整 Spin 组）。
            case "$de" in
                gnome)    DE_PKGS="gnome-shell gnome-session gnome-terminal nautilus gnome-control-center" ;;
                kde)      DE_PKGS="plasma-desktop plasma-workspace" ;;
                xfce)     DE_PKGS="xfce4-session xfce4-panel xfce4-terminal xfce4-settings" ;;
                lxqt)     DE_PKGS="lxqt-session lxqt-panel lxqt-config openbox" ;;
                lxde)     DE_PKGS="lxde-common openbox" ;;
                cinnamon) DE_PKGS="cinnamon" ;;
                mate)     DE_PKGS="mate-desktop mate-session-manager mate-panel" ;;
                budgie)   DE_PKGS="budgie-desktop budgie-desktop-view gnome-settings-daemon mutter" ;;
                deepin)   DE_PKGS="deepin-desktop" ;;
                i3)       DE_PKGS="i3 dmenu" ;;
                awesome)  DE_PKGS="awesome" ;;
                openbox)  DE_PKGS="openbox" ;;
            esac
            ;;
        arch)
            case "$de" in
                # 不使用 gnome 整组（组内含 gnome-books/gnome-boxes/vino 等依赖已下架
                # libsoup2/webkit2gtk4.0 的失效包），改为精选核心包，避免依赖无法解析
                gnome)    DE_PKGS="gnome-session gnome-shell gnome-shell-extensions gnome-settings-daemon gnome-control-center gnome-keyring gnome-menus xdg-user-dirs-gtk nautilus gnome-terminal gnome-text-editor gnome-tweaks gnome-system-monitor gnome-disk-utility gnome-calculator gnome-calendar gnome-weather gnome-clocks gnome-font-viewer gnome-characters file-roller gnome-software networkmanager" ;;
                kde)      DE_PKGS="plasma" ;;
                xfce)     DE_PKGS="xfce4 xfce4-goodies" ;;
                # Arch 的 lxqt 组已含 openbox，这里显式列出确保窗口管理器一定存在
                lxqt)     DE_PKGS="lxqt openbox" ;;
                lxde)     DE_PKGS="lxde" ;;
                cinnamon) DE_PKGS="cinnamon" ;;
                mate)     DE_PKGS="mate mate-extra" ;;
                budgie)   DE_PKGS="budgie-desktop budgie-desktop-view gnome-settings-daemon" ;;
                deepin)   DE_PKGS="deepin deepin-extra" ;;
                i3)       DE_PKGS="i3-wm i3status dmenu" ;;
                awesome)  DE_PKGS="awesome" ;;
                openbox)  DE_PKGS="openbox" ;;
            esac
            ;;
        alpine)
            case "$de" in
                xfce)     DE_PKGS="xfce4 xfce4-terminal" ;;
                lxqt)     DE_PKGS="lxqt-desktop" ;;
                mate)     DE_PKGS="mate-desktop-environment" ;;
                i3)       DE_PKGS="i3wm i3status dmenu" ;;
                awesome)  DE_PKGS="awesome" ;;
                openbox)  DE_PKGS="openbox" ;;
            esac
            ;;
        suse)
            case "$de" in
                gnome)    DE_PKGS="patterns-gnome-gnome" ;;
                kde)      DE_PKGS="patterns-kde-kde_plasma" ;;
                xfce)     DE_PKGS="patterns-xfce-xfce" ;;
                lxqt)     DE_PKGS="patterns-lxqt-lxqt" ;;
                mate)     DE_PKGS="patterns-mate-mate" ;;
                i3)       DE_PKGS="i3" ;;
                awesome)  DE_PKGS="awesome" ;;
                openbox)  DE_PKGS="openbox" ;;
            esac
            ;;
    esac
}

# 安装 VNC 组件：一次性把「两套后端」都装齐（Xvnc 轻量后端 + Xvfb/x11vnc GL 后端）。
# 依据桌面环境在运行时自动选择最合适的后端，避免因"装错后端"导致黑屏。
#   - Xvnc（TigerVNC 自带 X server）：启动快、占用低，适合 LXQt/LXDE/XFCE/MATE/i3 等轻量桌面
#   - Xvfb + x11vnc + Mesa llvmpipe：提供软件 GLX，适合 GNOME/KDE/Cinnamon/Budgie/Deepin 等合成器桌面
# dbus-x11/dbus 提供 dbus-launch 与 dbus-run-session，headless VNC 下桌面会话必须靠它拉起会话总线。
install_vnc() {
    case "$DISTRO_FAMILY" in
        debian)
            # xauth 供 Xvfb/x11vnc 授权；dbus-x11 提供 dbus-launch；mesa 提供软件 GLX
            install_pkg tigervnc-standalone-server tigervnc-common x11vnc xvfb \
                dbus-x11 xauth xinit xterm libgl1-mesa-dri libglx-mesa0 && return 0
            # 退化方案：分开装，尽量装齐
            install_pkg tigervnc-standalone-server x11vnc xvfb dbus-x11 xterm && return 0
            install_pkg tightvncserver x11vnc xvfb xterm && return 0
            ;;
        rhel|fedora)
            # Fedora/RHEL 系：dbus-run-session/dbus-launch 由 dbus-daemon 包提供
            # （没有 dbus-x11 这个包名，早期写成 dbus-x11 会导致整批安装失败）
            install_pkg tigervnc-server tigervnc-server-minimal x11vnc xorg-x11-server-Xvfb \
                dbus-daemon xorg-x11-xauth xorg-x11-xinit xterm mesa-dri-drivers && return 0
            install_pkg tigervnc-server-minimal x11vnc xorg-x11-server-Xvfb xterm dbus-daemon && return 0
            ;;
        arch)
            install_pkg tigervnc x11vnc xorg-server-xvfb dbus xorg-xauth xorg-xinit xterm mesa && return 0
            install_pkg tigervnc x11vnc xorg-server-xvfb xterm && return 0
            ;;
        alpine)
            install_pkg tigervnc x11vnc xvfb dbus xauth xinit xterm mesa-dri-gallium && return 0
            install_pkg tigervnc x11vnc xvfb xterm && return 0
            ;;
        suse)
            install_pkg tigervnc x11vnc xvfb dbus-1 xauth xinit xterm Mesa-dri && return 0
            install_pkg tigervnc x11vnc xvfb xterm && return 0
            ;;
        *)
            install_pkg tigervnc x11vnc xvfb xterm && return 0
            ;;
    esac
    return 1
}

#==================== Wayland 桌面（Budgie 10.10+）VNC 后端 ====================
# Budgie 从 10.10 起改为 Wayland-only（官方明确"does not support X11"），
# 不再提供 /usr/share/xsessions/budgie.desktop，只提供 wayland-sessions。
# 因此 Xvfb+x11vnc（纯 X11）无法渲染，必须改用 wlroots 合成器(labwc) + wayvnc。
# 检测当前 Budgie 是否为 Wayland-only（无 X11 会话文件即视为 Wayland-only）。
budgie_is_wayland() {
    # 已有 X11 会话文件 => 老版 Budgie 10.9-，走 X11 后端
    if [ -f /usr/share/xsessions/budgie.desktop ] || [ -f /usr/share/xsessions/budgie-desktop.desktop ]; then
        return 1
    fi
    # 只有 Wayland 会话文件、或有 startbudgielabwc => Wayland-only
    if [ -f /usr/share/wayland-sessions/budgie-desktop.desktop ] \
       || command -v startbudgielabwc >/dev/null 2>&1; then
        return 0
    fi
    # 版本号 >= 10.10 也视为 Wayland-only
    local bv=""
    if command -v dnf >/dev/null 2>&1; then
        bv=$(rpm -q --qf '%{VERSION}' budgie-desktop 2>/dev/null | head -1)
    elif command -v pacman >/dev/null 2>&1; then
        bv=$(pacman -Qi budgie-desktop 2>/dev/null | sed -n 's/^Version *: *//p' | head -1)
    fi
    if [ -n "$bv" ]; then
        local major minor
        major=$(printf '%s' "$bv" | cut -d. -f1)
        minor=$(printf '%s' "$bv" | cut -d. -f2)
        if [ "$major" -gt 10 ] 2>/dev/null || { [ "$major" -eq 10 ] 2>/dev/null && [ "$minor" -ge 10 ] 2>/dev/null; }; then
            return 0
        fi
    fi
    return 1
}

# 安装 Wayland VNC 组件：labwc(合成器) + wayvnc(VNC server) + seatd + xwayland
install_wayland_vnc() {
    case "$DISTRO_FAMILY" in
        debian)
            install_pkg labwc wayvnc seatd xwayland xdg-desktop-portal-wlr >/dev/null 2>&1 \
                || install_pkg wayvnc seatd >/dev/null 2>&1
            ;;
        rhel|fedora)
            # dbus-daemon 提供 dbus-run-session（Fedora Cloud 默认只装 dbus-broker，缺它会导致
            # Wayland 会话启动脚本报 "dbus-run-session: command not found" → 无桌面/黑屏）
            install_pkg dbus-daemon >/dev/null 2>&1
            install_pkg labwc wayvnc seatd xorg-x11-server-Xwayland xdg-desktop-portal-wlr >/dev/null 2>&1 \
                || install_pkg wayvnc seatd >/dev/null 2>&1
            ;;
        arch)
            install_pkg labwc wayvnc seatd xwayland xdg-desktop-portal-wlr >/dev/null 2>&1 \
                || install_pkg wayvnc seatd >/dev/null 2>&1
            ;;
        alpine)
            install_pkg labwc wayvnc seatd xwayland >/dev/null 2>&1 \
                || install_pkg wayvnc >/dev/null 2>&1
            ;;
        suse)
            install_pkg labwc wayvnc seatd xwayland xdg-desktop-portal-wlr >/dev/null 2>&1 \
                || install_pkg wayvnc >/dev/null 2>&1
            ;;
        *)
            install_pkg wayvnc labwc >/dev/null 2>&1
            ;;
    esac
    if command -v wayvnc >/dev/null 2>&1 && command -v labwc >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# 判断桌面是否依赖 OpenGL/3D 合成（mutter/muffin/kwin 等），返回 0 表示需要 GL。
# 这类桌面在 Xvnc/Xtightvnc（不提供 GLX）下会黑屏，必须走 Xvfb + x11vnc 后端。
de_needs_gl() {
    case "$1" in
        gnome|budgie|cinnamon|kde|deepin) return 0 ;;
        *) return 1 ;;
    esac
}

# 兼容旧调用：install_vnc 已统一装齐两套后端，这里直接复用。
install_vnc_gl() {
    install_vnc
}

# 检测实际可用的 VNC 后端，设置 VNC_BACKEND 与相关命令路径。
# 注意：这里只负责把各后端二进制路径填好并把 VNC_BACKEND 设为"默认偏好"；
# 真正的按桌面选择（GL 桌面强制 x11vnc）在 install_desktop 里做。
detect_vnc_backend() {
    VNC_BACKEND=""
    XVNC_BIN=""; XTIGHT_BIN=""; X11VNC_BIN=""; XVFB_BIN=""; VNCPASSWD_BIN=""
    XVNC_BIN=$(command -v Xvnc 2>/dev/null || true)
    XTIGHT_BIN=$(command -v Xtightvnc 2>/dev/null || true)
    X11VNC_BIN=$(command -v x11vnc 2>/dev/null || true)
    XVFB_BIN=$(command -v Xvfb 2>/dev/null || true)
    VNCPASSWD_BIN=$(command -v vncpasswd 2>/dev/null || true)
    # 默认偏好：有 Xvnc 用 Xvnc（轻量、启动快）；GL 桌面会在 install_desktop 里强制切 x11vnc
    if [ -n "$XVNC_BIN" ]; then
        VNC_BACKEND="xvnc"
    elif [ -n "$XTIGHT_BIN" ]; then
        VNC_BACKEND="tightvnc"
    elif [ -n "$X11VNC_BIN" ]; then
        VNC_BACKEND="x11vnc"
    fi
}

# 生成 VNC 密码文件（优先 vncpasswd，回退 x11vnc -storepasswd）
gen_vnc_passwd() {
    # Wayland 分支不会调用 detect_vnc_backend，这些变量在 set -u 下可能未定义，
    # 因此用 ${VAR:-} 容错读取，并在缺失时现场探测工具路径。
    local vnpwd="${VNCPASSWD_BIN:-}"
    local x11v="${X11VNC_BIN:-}"
    [ -z "$vnpwd" ] && vnpwd=$(command -v vncpasswd 2>/dev/null || true)
    [ -z "$x11v" ] && x11v=$(command -v x11vnc 2>/dev/null || true)
    if [ -n "$vnpwd" ]; then
        printf '%s' "$VNC_PASS" | "$vnpwd" -f > "$VNC_HOME/.vnc/passwd" 2>/dev/null
    elif [ -n "$x11v" ]; then
        "$x11v" -storepasswd "$VNC_PASS" "$VNC_HOME/.vnc/passwd" 2>/dev/null
    else
        error "未找到可用的 VNC 密码生成工具"
        return 1
    fi
    chmod 600 "$VNC_HOME/.vnc/passwd" 2>/dev/null
    return 0
}

# 返回桌面会话启动命令到 DE_SESSION_CMD；需要额外环境变量时写入 DE_SESSION_ENV
#
# 桌面环境按“是否需要 GLX/OpenGL”分成两类，VNC 后端与启动方式不同：
#   - 轻量桌面（xfce/lxqt/lxde/mate/i3/awesome/openbox）：不需要 GLX，用 Xvnc 后端
#   - GL 桌面（gnome/cinnamon/budgie/kde/deepin）：合成器(mutter/muffin/kwin)需要 GLX，
#     用 Xvfb+x11vnc 后端（Xvfb 由 Mesa llvmpipe 提供软件 GLX）+ 软件渲染环境变量
# 需要 dbus 会话总线的桌面统一用 dbus-launch --exit-with-session 包裹，避免黑屏
de_session_cmd() {
    local de="$1"
    DE_SESSION_CMD=""
    DE_SESSION_ENV=""
    case "$de" in
        gnome)
            # GNOME Shell(mutter) 需要 GPU/3D，headless 下改用 Flashback(Metacity) 会话 + 软件渲染，
            # 失败再回退 gnome-shell（软件渲染）
            DE_SESSION_ENV="export LIBGL_ALWAYS_SOFTWARE=1; export GDK_BACKEND=x11; export CLUTTER_BACKEND=software; export XDG_CURRENT_DESKTOP=GNOME-Flashback:GNOME; export XDG_MENU_PREFIX=gnome-flashback-"
            DE_SESSION_CMD="gnome-session --session=gnome-flashback-metacity --disable-acceleration-check 2>/dev/null || gnome-session --disable-acceleration-check"
            ;;
        kde)
            # kwin 合成器需 GLX；KWIN_COMPOSE=X 强制 XRender 软件合成，避免 GL 合成黑屏
            DE_SESSION_ENV="export LIBGL_ALWAYS_SOFTWARE=1; export QT_QUICK_BACKEND=software; export GDK_BACKEND=x11; export XDG_CURRENT_DESKTOP=KDE; export KWIN_COMPOSE=X"
            DE_SESSION_CMD="startplasma-x11"
            ;;
        xfce)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=XFCE"
            DE_SESSION_CMD="startxfce4"
            ;;
        lxqt)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=LXQt"
            DE_SESSION_CMD="startlxqt"
            ;;
        lxde)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=LXDE"
            DE_SESSION_CMD="startlxde"
            ;;
        cinnamon)
            # muffin 合成器需 GLX，走 Xvfb+x11vnc 后端 + 软件渲染
            DE_SESSION_ENV="export LIBGL_ALWAYS_SOFTWARE=1; export GDK_BACKEND=x11; export CLUTTER_BACKEND=software; export XDG_CURRENT_DESKTOP=X-Cinnamon"
            DE_SESSION_CMD="cinnamon-session"
            ;;
        mate)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=MATE"
            DE_SESSION_CMD="mate-session"
            ;;
        budgie)
            # budgie-desktop 基于 mutter，需 GLX，走 Xvfb+x11vnc 后端 + 软件渲染。
            # 关键：Budgie 的 X11 会话必须由 GNOME_SHELL_SESSION_MODE=Budgie:GNOME 触发，
            # 才会加载 budgie 的窗口管理器/面板（经 gnome-session 会话文件）。
            # 只设 XDG_CURRENT_DESKTOP 而缺 GNOME_SHELL_SESSION_MODE 时，裸跑 budgie-desktop
            # 只启动 daemon、不拉起 wm/panel → VNC 黑屏有鼠标。此为 Fedora/Arch 官方启动法。
            DE_SESSION_ENV="export LIBGL_ALWAYS_SOFTWARE=1; export GDK_BACKEND=x11; export CLUTTER_BACKEND=software; export XDG_CURRENT_DESKTOP=Budgie:GNOME; export GNOME_SHELL_SESSION_MODE=Budgie:GNOME"
            # 优先用 budgie-session（继承 gnome-session，会话最完整），回退直接 budgie-desktop
            if command -v budgie-session >/dev/null 2>&1; then
                DE_SESSION_CMD="budgie-session --session=budgie 2>/dev/null || budgie-session 2>/dev/null || budgie-desktop"
            else
                DE_SESSION_CMD="budgie-desktop"
            fi
            ;;
        deepin)
            DE_SESSION_ENV="export LIBGL_ALWAYS_SOFTWARE=1; export GDK_BACKEND=x11; export QT_QUICK_BACKEND=software; export XDG_CURRENT_DESKTOP=Deepin"
            DE_SESSION_CMD="startdde"
            ;;
        i3)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=i3"
            DE_SESSION_CMD="i3"
            ;;
        awesome)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=awesome"
            DE_SESSION_CMD="awesome"
            ;;
        openbox)
            DE_SESSION_ENV="export XDG_CURRENT_DESKTOP=Openbox"
            DE_SESSION_CMD="openbox-session"
            ;;
    esac
}

# 隐藏回显读取输入，通过 stdout 返回
read_secret() {
    # 提示文本走 stderr（避免被命令替换 $(...) 捕获），密码值走 stdout 返回
    local prompt="$1" val=""
    printf '%s' "$prompt" >&2
    stty -echo 2>/dev/null
    read val || val=""
    stty echo 2>/dev/null
    echo "" >&2
    printf '%s' "$val"
}

# 安装桌面环境 + 配置并运行 VNC
install_desktop() {
    echo ""
    printf '%b════════════ 安装桌面环境 + VNC ════════════%b\n' "$BLUE" "$NC"
    info "将在当前系统安装桌面环境，并自动配置、运行 VNC 远程桌面"

    # 1. 确定 VNC 目标用户（sudo 运行则用发起 sudo 的普通用户，否则用当前用户）
    local VNC_USER="${SUDO_USER:-}"
    if [ -z "$VNC_USER" ] || [ "$VNC_USER" = "root" ]; then
        VNC_USER="$(id -un)"
    fi
    local VNC_HOME
    VNC_HOME=$(get_user_home "$VNC_USER")
    if [ -z "$VNC_HOME" ] || [ "$VNC_HOME" = "/" ]; then
        VNC_USER="root"; VNC_HOME="/root"
    fi
    info "VNC 账户：${VNC_USER}（主目录 ${VNC_HOME}）"

    # 2. 选择桌面环境（不支持则回到菜单重选）
    local de="" rc=0
    while [ -z "$de" ]; do
        choose_menu "请选择要安装的桌面环境" \
            "GNOME（现代完整桌面）" \
            "KDE Plasma（功能强大）" \
            "XFCE（轻量经典）" \
            "LXQt（轻量）" \
            "LXDE（超轻量）" \
            "Cinnamon（类 Windows 传统）" \
            "MATE（经典 GNOME2 风格）" \
            "Budgie（现代简洁）" \
            "Deepin DDE（部分发行版支持）" \
            "i3（平铺窗口管理器）" \
            "awesome（平铺窗口管理器）" \
            "openbox（极简窗口管理器）"
        rc=$?
        case "$rc" in
            0) info "已取消安装桌面环境。"; return 0 ;;
            1) de="gnome" ;;
            2) de="kde" ;;
            3) de="xfce" ;;
            4) de="lxqt" ;;
            5) de="lxde" ;;
            6) de="cinnamon" ;;
            7) de="mate" ;;
            8) de="budgie" ;;
            9) de="deepin" ;;
            10) de="i3" ;;
            11) de="awesome" ;;
            12) de="openbox" ;;
        esac
        de_packages "$de"
        if [ -z "$DE_PKGS" ]; then
            error "当前发行版（${DISTRO_NAME}）不支持 ${de} 桌面环境，请重新选择"
            de=""
        fi
    done
    info "已选择桌面环境：${de}"

    # 3. 读取 VNC 密码（使用当前用户账户密码）
    local VNC_PASS=""
    while [ -z "$VNC_PASS" ]; do
        VNC_PASS=$(read_secret "请输入用户 ${VNC_USER} 的账户密码（将作为 VNC 登录密码，至少 6 位）：")
        if [ -z "$VNC_PASS" ]; then
            warn "密码不能为空，请重新输入"
        elif [ "${#VNC_PASS}" -lt 6 ]; then
            warn "密码长度至少 6 位，请重新输入"
            VNC_PASS=""
        fi
    done

    # 4. 安装桌面环境（先装桌面，再据实际安装结果判断 VNC 后端）
    # Arch 系先做一次完整系统同步升级（pacman -Syyu，-Syy 强制刷新数据库），避免
    # "仅 -Sy 后装包" 造成的部分升级/依赖不匹配，以及本地 db 损坏导致目标包"未找到"
    if [ "$DISTRO_FAMILY" = "arch" ]; then
        info "检测到 Arch 系系统，先执行完整系统同步升级（pacman -Syyu，耗时较长请耐心等待）..."
        pacman -Syyu --noconfirm || warn "完整升级未完全成功，将继续尝试安装；若仍失败请手动执行 pacman -Syyu 后重试"
    fi
    info "正在安装桌面环境 ${de}（首次安装耗时较长，请耐心等待）..."
    if ! install_pkg $DE_PKGS; then
        error "桌面环境 ${de} 安装失败"
        if [ "$DISTRO_FAMILY" = "arch" ]; then
            warn "请依次排查：1) uname -m 确认架构与镜像一致；2) 执行 pacman -Syy 后 pacman -Ss gnome-shell 确认目标包是否在仓库中；3) 检查 /etc/pacman.conf 的 [extra] 段与 /etc/pacman.d/mirrorlist 镜像是否可用（Arch Linux ARM 需确保 extra 仓库源正常）"
        else
            warn "请检查软件源配置与网络后重试"
        fi
        return 1
    fi
    ok "桌面环境 ${de} 安装完成"

    # 5. 安装 VNC 组件
    # 大多数桌面统一用 Xvfb + x11vnc + Mesa llvmpipe：
    #   Xvfb 提供完整 X11 扩展（GLX/Composite/RANDR），Mesa 提供软件 OpenGL，
    #   x11vnc 只转发已运行的 X display，稳定通用。
    # 例外：Budgie 10.10+ 是 Wayland-only（无 X11 会话），Xvfb 无法渲染，
    #   必须改用 labwc(Wayland 合成器) + wayvnc(Wayland VNC server) 后端。
    local USE_WAYLAND=0
    if [ "$de" = "budgie" ] && budgie_is_wayland; then
        USE_WAYLAND=1
    fi
    if [ "$USE_WAYLAND" -eq 1 ]; then
        info "检测到 Wayland-only 桌面（Budgie 10.10+），使用 Wayland VNC 后端（labwc + wayvnc）..."
        if ! install_wayland_vnc; then
            error "Wayland VNC 组件安装失败（需要 labwc + wayvnc），请检查软件源后重试"
            return 1
        fi
        VNC_BACKEND="wayland"
        ok "Wayland VNC 组件安装完成（labwc + wayvnc）"
    else
        info "正在安装 VNC 组件（Xvfb + x11vnc + Mesa 软件渲染，统一后端）..."
        if ! install_vnc; then
            error "VNC 组件安装失败，请检查包管理器/镜像源/网络后重试"
            return 1
        fi
        detect_vnc_backend
        if [ -z "$VNC_BACKEND" ]; then
            error "未检测到可用的 VNC 服务程序（Xvnc/Xtightvnc/x11vnc），请检查安装结果"
            return 1
        fi
        # 统一强制使用 Xvfb + x11vnc：必须同时有 x11vnc 与 Xvfb 才算可用
        if [ -n "$X11VNC_BIN" ] && [ -n "$XVFB_BIN" ]; then
            VNC_BACKEND="x11vnc"
        else
            warn "Xvfb/x11vnc 未装齐（x11vnc=${X11VNC_BIN:-无} Xvfb=${XVFB_BIN:-无}），回退到 ${VNC_BACKEND} 后端；部分合成器桌面可能黑屏"
        fi
        ok "VNC 组件安装完成（后端：${VNC_BACKEND}）"
    fi

    # GNOME 在无 GPU 的 VNC（Xvnc/Xvfb）下 gnome-shell 无法渲染会黑屏，
    # 追加 Flashback(Metacity) 会话作为可用方案（失败不影响整体流程）
    if [ "$de" = "gnome" ]; then
        case "$DISTRO_FAMILY" in
            debian)
                install_pkg gnome-session-flashback >/dev/null 2>&1 \
                    || warn "gnome-session-flashback 未安装成功（可能未启用 universe 软件源），将回退到 gnome-shell 软件渲染" ;;
            arch)
                install_pkg gnome-flashback >/dev/null 2>&1 \
                    || warn "gnome-flashback 未安装成功，将回退到 gnome-shell 软件渲染" ;;
            rhel|fedora)
                install_pkg gnome-session-flashback >/dev/null 2>&1 \
                    || warn "gnome-session-flashback 未安装成功，将回退到 gnome-shell 软件渲染" ;;
        esac
    fi

    # 6. 查找空闲 VNC 显示号（对应端口 5900+N）
    local d=1 PORT
    while [ -e "/tmp/.X${d}-lock" ] || (ss -tln 2>/dev/null | grep -q ":$((5900+d)) "); do
        d=$((d+1))
        [ "$d" -gt 20 ] && { error "未找到可用的 VNC 显示号"; return 1; }
    done
    PORT=$((5900+d))

    # 7. 生成 VNC 密码文件与启动配置
    mkdir -p "$VNC_HOME/.vnc"
    # Wayland 后端（Budgie 10.10+）用 ~/.config/wayvnc/config 做认证，不需要 X11 的
    # passwd 文件；且该后端未必安装 vncpasswd/x11vnc，强行生成会报错中断。
    if [ "$VNC_BACKEND" = "wayland" ]; then
        : # 认证配置在第 8.5 步单独生成
    else
        gen_vnc_passwd || return 1
    fi

    de_session_cmd "$de"
    cat > "$VNC_HOME/.vnc/xstartup" <<XSTART
#!/bin/sh
# 由 system_setup.sh 生成：VNC 桌面会话启动脚本
export HOME="$VNC_HOME"
export DISPLAY=":$d"

# ---- 0. 中文环境（关键：VNC 桌面由 systemd 服务拉起，不会读取 ~/.profile，
#         必须在这里显式设置，否则桌面菜单/应用全是英文）----
export LANG=zh_CN.UTF-8
export LC_ALL=zh_CN.UTF-8
export LANGUAGE=zh_CN:en
export LC_CTYPE=zh_CN.UTF-8

# ---- 1. 会话环境准备（headless VNC 无 systemd 用户会话，必须手动补齐）----
unset SESSION_MANAGER
export XDG_SESSION_TYPE=x11
export XDG_SESSION_CLASS=user
export XDG_VTNR=1
export XDG_DATA_DIRS="/usr/local/share:/usr/share"
# Qt 程序强制走 X11 平台插件（避免误选 wayland/offscreen 导致黑屏）
export QT_QPA_PLATFORM=xcb
# 防止部分虚拟环境下键盘按键错乱
export XKL_XMODMAP_DISABLE=1

# XDG_RUNTIME_DIR：优先用系统真实的 /run/user/UID（dbus-broker/user scope bus 所在），
# 不存在时才自建 /tmp/runtime-UID。切勿在 /run/user/UID 存在时覆盖它，
# 否则 dbus 会报 "Failed to connect to user scope bus" 导致桌面会话崩溃黑屏。
if [ -d "/run/user/\$(id -u)" ] && [ -w "/run/user/\$(id -u)" ]; then
    XDG_RUNTIME_DIR="/run/user/\$(id -u)"
elif [ -z "\$XDG_RUNTIME_DIR" ] || [ ! -d "\$XDG_RUNTIME_DIR" ]; then
    XDG_RUNTIME_DIR="/tmp/runtime-\$(id -u)"
    mkdir -p "\$XDG_RUNTIME_DIR" 2>/dev/null
    chmod 0700 "\$XDG_RUNTIME_DIR" 2>/dev/null
fi
export XDG_RUNTIME_DIR

# ---- 2. 加载系统 xinit 环境脚本（提供 DBUS_SESSION_BUS_ADDRESS 等会话变量）----
if [ -d /etc/X11/xinit/xinitrc.d ]; then
    for f in /etc/X11/xinit/xinitrc.d/?*.sh; do
        [ -x "\$f" ] && . "\$f" 2>/dev/null
    done
    unset f
fi

# ---- 3. 加载用户资源文件（可选，让主题/键位生效）----
[ -r "\$HOME/.Xresources" ] && xrdb -merge "\$HOME/.Xresources" 2>/dev/null
[ -r "\$HOME/.Xmodmap" ] && xmodmap "\$HOME/.Xmodmap" 2>/dev/null

# ---- 4. 软件渲染兜底：云服务器无 GPU，统一强制 Mesa llvmpipe ----
export LIBGL_ALWAYS_SOFTWARE=1
export GDK_BACKEND=x11

# ---- 5. 桌面专属环境变量 + 会话命令写入独立脚本（避免引号嵌套被 shell 吃掉）----
cat > "\$HOME/.vnc/session-run.sh" <<'SESSRUN'
#!/bin/sh
$DE_SESSION_ENV
$DE_SESSION_CMD
SESSRUN
chmod +x "\$HOME/.vnc/session-run.sh"

# ---- 6. 用 dbus-run-session 拉起独立会话总线 ----
# 关键：Arch 用 dbus-broker 时，dbus-launch --exit-with-session 会试图连接
# /run/user/UID/bus 的 user scope bus，headless VNC 下往往不存在 →
# "Failed to connect to user scope bus" → 桌面会话崩溃 → 黑屏有鼠标。
# dbus-run-session 会自己 spawn 一个独立的 dbus-daemon，不依赖 user scope bus，
# 是目前唯一在 systemd/dbus-broker/openrc 各种环境都稳定的方式。
if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- sh "\$HOME/.vnc/session-run.sh"
elif command -v dbus-launch >/dev/null 2>&1; then
    exec dbus-launch --exit-with-session sh "\$HOME/.vnc/session-run.sh"
else
    exec sh "\$HOME/.vnc/session-run.sh"
fi
XSTART
    chmod +x "$VNC_HOME/.vnc/xstartup"

    # 根据后端生成不同的启动脚本
    case "$VNC_BACKEND" in
        xvnc)
            cat > "$VNC_HOME/.vnc/start-vnc.sh" <<STARTVNC
#!/bin/sh
# 由 system_setup.sh 生成：启动 VNC 服务与桌面会话（Xvnc 后端，回退方案）
export HOME="$VNC_HOME"
export DISPLAY=":$d"
rm -f /tmp/.X${d}-lock /tmp/.X11-unix/X${d} 2>/dev/null
"$XVNC_BIN" ":$d" -geometry "$VNC_RESOLUTION" -depth "$VNC_DEPTH" \\
    -rfbauth "$VNC_HOME/.vnc/passwd" -SecurityTypes VncAuth \\
    -desktop "${de}-desktop" -ac -noreset \\
    >"$VNC_HOME/.vnc/vnc.log" 2>&1 &
VNCSRV_PID=\$!
sleep 2
sh "$VNC_HOME/.vnc/xstartup" >"$VNC_HOME/.vnc/session.log" 2>&1 &
wait \$VNCSRV_PID
STARTVNC
            ;;
        tightvnc)
            cat > "$VNC_HOME/.vnc/start-vnc.sh" <<STARTVNC
#!/bin/sh
# 由 system_setup.sh 生成：启动 VNC 服务与桌面会话（TightVNC 后端）
export HOME="$VNC_HOME"
export DISPLAY=":$d"
"$XTIGHT_BIN" ":$d" -geometry "$VNC_RESOLUTION" -depth "$VNC_DEPTH" \\
    -rfbauth "$VNC_HOME/.vnc/passwd" -desktop "${de}-desktop" >"$VNC_HOME/.vnc/vnc.log" 2>&1 &
VNCSRV_PID=\$!
sleep 1
sh "$VNC_HOME/.vnc/xstartup" >"$VNC_HOME/.vnc/session.log" 2>&1 &
wait \$VNCSRV_PID
STARTVNC
            ;;
        x11vnc)
            cat > "$VNC_HOME/.vnc/start-vnc.sh" <<STARTVNC
#!/bin/sh
# 由 system_setup.sh 生成：启动 VNC 服务与桌面会话（Xvfb + x11vnc 统一后端）
export HOME="$VNC_HOME"
export DISPLAY=":$d"

# 1) 启动 Xvfb：+extension GLX/Composite/RANDR 提供软件渲染与合成能力（Mesa llvmpipe）
#    -noreset 保证所有客户端断开后桌面会话不被销毁（否则断开 VNC 会黑屏）
rm -f /tmp/.X${d}-lock /tmp/.X11-unix/X${d} 2>/dev/null
"$XVFB_BIN" ":$d" -screen 0 "${VNC_RESOLUTION}x${VNC_DEPTH}" -ac \\
    +extension GLX +extension Composite +extension RANDR -noreset \\
    >"$VNC_HOME/.vnc/xvfb.log" 2>&1 &
XVFB_PID=\$!
sleep 2

# 2) 启动桌面会话（dbus-launch 拉起会话总线，xstartup 内含软件渲染与桌面专属环境）
sh "$VNC_HOME/.vnc/xstartup" >"$VNC_HOME/.vnc/session.log" 2>&1 &

# 3) 启动 x11vnc 转发 display
#    -noxdamage/-noxcomposite：合成器桌面（GNOME/KDE/Cinnamon）下 X DAMAGE 会失效导致
#       客户端看不到画面更新（表现为"能连上但黑屏/不刷新"），关闭后改为定时轮询帧缓冲
#    -xkb -repeat：修正键盘映射与长按重复
#    -rfbport：显式指定端口，必须与对外报告的 5900+N 一致
"$X11VNC_BIN" -display ":$d" -rfbauth "$VNC_HOME/.vnc/passwd" \\
    -forever -shared -bg -rfbport "$PORT" -noxdamage -noxcomposite \\
    -xkb -repeat -o "$VNC_HOME/.vnc/vnc.log"

wait \$XVFB_PID
STARTVNC
            ;;
        wayland)
            # Wayland 后端（Budgie 10.10+）：labwc(headless wlroots 合成器) + wayvnc。
            # Budgie 10.10 是 Wayland-only，没有 X11 会话，Xvfb+x11vnc 无法渲染。
            # 用 WLR_BACKENDS=headless 让 labwc 无物理显示器运行，wayvnc 抓取 Wayland 输出。
            cat > "$VNC_HOME/.vnc/start-vnc.sh" <<STARTVNC
#!/bin/sh
# 由 system_setup.sh 生成：Wayland VNC 启动脚本（labwc + wayvnc，用于 Budgie 10.10+）
export HOME="$VNC_HOME"
export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=Budgie:GNOME
export GNOME_SHELL_SESSION_MODE=Budgie:GNOME
export LIBGL_ALWAYS_SOFTWARE=1
# 无 GPU 的 headless 环境必须允许软件渲染，否则 labwc 的 EGL/GLES2/Vulkan 渲染器全部
# 初始化失败（日志报 "Software rendering detected, please use WLR_RENDERER_ALLOW_SOFTWARE"），
# 桌面无法合成 → VNC 黑屏。pixman 是纯 CPU 渲染，兼容无显卡的云服务器。
export WLR_RENDERER_ALLOW_SOFTWARE=1
export WLR_RENDERER=pixman
# XDG_RUNTIME_DIR：Wayland 的 socket 必须放在用户 runtime 目录
if [ -d "/run/user/\$(id -u)" ] && [ -w "/run/user/\$(id -u)" ]; then
    export XDG_RUNTIME_DIR="/run/user/\$(id -u)"
else
    export XDG_RUNTIME_DIR="/tmp/runtime-\$(id -u)"
    mkdir -p "\$XDG_RUNTIME_DIR" 2>/dev/null && chmod 0700 "\$XDG_RUNTIME_DIR" 2>/dev/null
fi

# 1) 启动 Budgie 的 Wayland 会话（startbudgielabwc 会拉起 labwc 合成器 + Budgie shell）；
#    headless 后端保证无物理显示器也能运行，pixman 软件渲染兼容无 GPU 环境。
#    wayvnc 的认证配置由安装脚本以 600 权限单独生成在 ~/.config/wayvnc/config。
export WLR_BACKENDS=headless
export WLR_LIBINPUT_NO_DEVICES=1
# dbus-run-session 由 dbus-daemon 包提供；若系统缺失则直接启动（有兜底，不至于完全起不来）
if command -v dbus-run-session >/dev/null 2>&1; then
    DBUS_WRAP="dbus-run-session --"
else
    DBUS_WRAP=""
fi
if command -v startbudgielabwc >/dev/null 2>&1; then
    \$DBUS_WRAP startbudgielabwc >"\$HOME/.vnc/session.log" 2>&1 &
elif command -v labwc >/dev/null 2>&1; then
    \$DBUS_WRAP labwc >"\$HOME/.vnc/session.log" 2>&1 &
fi

# 2) 等待 Wayland socket 就绪（最多 20 秒）
i=0
while [ ! -S "\$XDG_RUNTIME_DIR/wayland-0" ] && [ \$i -lt 20 ]; do
    sleep 1; i=\$((i+1))
done

# 3) 启动 wayvnc（VNC server，抓 Wayland 输出）
#    wayvnc 默认读取 ~/.config/wayvnc/config（含 port/认证），无需额外参数。
wayvnc >"\$HOME/.vnc/vnc.log" 2>&1 &
WAYVNC_PID=\$!
wait \$WAYVNC_PID
STARTVNC
            ;;
    esac
    chmod +x "$VNC_HOME/.vnc/start-vnc.sh"

    # 8.5 Wayland 后端：以 600 权限生成 wayvnc 认证配置（含密码，绝不写入 755 的启动脚本）
    if [ "$VNC_BACKEND" = "wayland" ]; then
        mkdir -p "$VNC_HOME/.config/wayvnc"
        cat > "$VNC_HOME/.config/wayvnc/config" <<WAYCFGEOF
address=0.0.0.0
port=$PORT
enable_auth=true
username=$VNC_USER
password=$VNC_PASS
WAYCFGEOF
        chmod 600 "$VNC_HOME/.config/wayvnc/config"
    fi

    # 9. root 为普通用户生成时修正属主
    #    注意 Wayland 后端的 ~/.config/wayvnc/config 也必须归目标用户，
    #    否则服务以该用户运行时读不到 600 权限的配置 → wayvnc 报 "Failed to load config. Permission denied"
    if [ "$(id -un)" = "root" ] && [ "$VNC_USER" != "root" ]; then
        chown -R "$VNC_USER" "$VNC_HOME/.vnc" 2>/dev/null
        [ -d "$VNC_HOME/.config/wayvnc" ] && chown -R "$VNC_USER" "$VNC_HOME/.config/wayvnc" 2>/dev/null
    fi

    # 10. 配置并启动 VNC 服务（systemd 优先，确保以目标用户身份运行，避免 root 运行桌面会话）
    local STARTED=0
    if command -v systemctl >/dev/null 2>&1; then
        cat > /etc/systemd/system/desktop-vnc.service <<UNIT
[Unit]
Description=VNC Desktop (${de}, user ${VNC_USER})
After=network.target

[Service]
Type=simple
User=${VNC_USER}
Environment=HOME=${VNC_HOME}
Environment=LANG=zh_CN.UTF-8
Environment=LC_ALL=zh_CN.UTF-8
Environment=LANGUAGE=zh_CN:en
ExecStart=/bin/sh ${VNC_HOME}/.vnc/start-vnc.sh
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT
        systemctl daemon-reload 2>/dev/null
        rm -f "/tmp/.X${d}-lock" "/tmp/.X11-unix/X${d}" 2>/dev/null
        if systemctl enable --now desktop-vnc.service 2>/dev/null; then
            ok "VNC 服务已通过 systemd 启动并配置开机自启（用户 ${VNC_USER}）"
            STARTED=1
        else
            warn "systemd 启动失败，改用直接启动方式"
        fi
    fi

    if [ "$STARTED" -ne 1 ]; then
        info "正在直接启动 VNC 服务..."
        rm -f "/tmp/.X${d}-lock" "/tmp/.X11-unix/X${d}" 2>/dev/null
        if [ "$(id -un)" = "root" ] && [ "$VNC_USER" != "root" ]; then
            if command -v runuser >/dev/null 2>&1; then
                runuser -u "$VNC_USER" -- sh "$VNC_HOME/.vnc/start-vnc.sh" >/dev/null 2>&1 &
            else
                su - "$VNC_USER" -s /bin/sh -c "nohup sh '$VNC_HOME/.vnc/start-vnc.sh' >/dev/null 2>&1 &"
            fi
        else
            nohup sh "$VNC_HOME/.vnc/start-vnc.sh" >/dev/null 2>&1 &
        fi
        warn "未检测到 systemd 或 systemd 启动失败，已直接启动；开机自启请手动配置（rc.local / cron @reboot）"
    fi

    sleep 3
    if ss -tln 2>/dev/null | grep -q ":$PORT "; then
        ok "VNC 服务已启动，监听端口 ${PORT}"
    else
        warn "VNC 端口 ${PORT} 暂未检测到监听，请查看日志：${VNC_HOME}/.vnc/vnc.log"
    fi

    # 12. 自动设置中文环境（中文字体 + locale + 桌面用户环境变量）
    info "正在为桌面用户 ${VNC_USER} 自动设置中文环境..."
    chinese_font_packages
    if [ -n "$CN_FONT_PKGS" ]; then
        install_pkg $CN_FONT_PKGS 2>/dev/null || warn "中文字体安装部分失败（可能已有字体或个别包名不存在，不影响继续）"
    fi
    generate_zh_locale
    setup_chinese_for_user "$VNC_USER" || warn "桌面用户中文环境设置失败，可稍后通过主菜单选项 6 重试"

    # 13. 输出连接信息
    echo ""
    printf '%b══════════════════════════════════════════════%b\n' "$GREEN" "$NC"
    ok "桌面环境 ${de} + VNC 安装配置完成！"
    info "VNC 后端：${VNC_BACKEND}"
    if [ "$VNC_BACKEND" = "wayland" ]; then
        info "VNC 连接地址：$(get_host_ip):${PORT}（Wayland 会话，无 X11 显示号）"
        warn "客户端提示：Wayland/wayvnc 使用 VeNCrypt/RA2 加密认证，请用 TigerVNC Viewer、"
        warn "   RealVNC Viewer 官方版或 gnulinux vncviewer；部分(noVNC/精简版)客户端不支持会报"
        warn "   'Unsupported security types'，换用上述客户端即可。"
    else
        info "VNC 连接地址：$(get_host_ip):${PORT}（显示号 :${d}）"
    fi
    info "登录账户：${VNC_USER}"
    info "登录密码：你输入的账户密码（已写入 VNC 密码文件，请妥善保管）"
    info "中文环境：已配置（字体 + zh_CN.UTF-8 + 桌面会话 LANG/LANGUAGE，菜单/app 将显示中文）"
    info "若进入桌面后菜单仍是英文，执行 locale -a | grep zh_CN 确认 locale 已生成；"
    info "   若无输出说明系统 glibc 未带中文 locale，重跑主菜单选项 6 或手动 locale-gen 后重启 VNC 服务。"
    info "用 VNC 客户端连接上述地址即可进入 ${de} 桌面"
    return 0
}

#=========================== 设置中文环境 ============================
# 返回中文字体包列表到 CN_FONT_PKGS
chinese_font_packages() {
    case "$DISTRO_FAMILY" in
        debian)        CN_FONT_PKGS="fonts-noto-cjk fonts-wqy-microhei fonts-wqy-zenhei" ;;
        rhel|fedora)   CN_FONT_PKGS="google-noto-sans-cjk-fonts google-noto-serif-cjk-fonts wqy-microhei-fonts" ;;
        arch)          CN_FONT_PKGS="noto-fonts-cjk wqy-microhei wqy-zenhei" ;;
        alpine)        CN_FONT_PKGS="font-noto-cjk wqy-zenhei" ;;
        suse)          CN_FONT_PKGS="noto-sans-cjk-fonts wqy-microhei-fonts" ;;
        *)             CN_FONT_PKGS="fonts-noto-cjk" ;;
    esac
}

# 生成 zh_CN.UTF-8 locale 并设置系统默认中文
generate_zh_locale() {
    case "$DISTRO_FAMILY" in
        debian)
            if command -v locale-gen >/dev/null 2>&1; then
                sed -i 's/^# *zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen 2>/dev/null
                sed -i 's/^# *zh_CN.UTF-8/zh_CN.UTF-8/' /etc/locale.gen 2>/dev/null
                if ! grep -q '^zh_CN.UTF-8' /etc/locale.gen 2>/dev/null; then
                    echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen 2>/dev/null
                fi
                locale-gen zh_CN.UTF-8 2>/dev/null || locale-gen 2>/dev/null || true
            fi
            printf 'LANG=zh_CN.UTF-8\nLC_ALL=zh_CN.UTF-8\nLANGUAGE=zh_CN:en\n' > /etc/default/locale 2>/dev/null || true
            ;;
        arch)
            sed -i 's/^# *zh_CN.UTF-8/zh_CN.UTF-8/' /etc/locale.gen 2>/dev/null
            if ! grep -q '^zh_CN.UTF-8' /etc/locale.gen 2>/dev/null; then
                echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen 2>/dev/null
            fi
            locale-gen 2>/dev/null || true
            printf 'LANG=zh_CN.UTF-8\n' > /etc/locale.conf 2>/dev/null || true
            ;;
        rhel|fedora)
            localedef -i zh_CN -f UTF-8 zh_CN.UTF-8 2>/dev/null || true
            printf 'LANG=zh_CN.UTF-8\n' > /etc/locale.conf 2>/dev/null || true
            ;;
        suse)
            printf 'LANG=zh_CN.UTF-8\n' > /etc/locale.conf 2>/dev/null || true
            ;;
        alpine)
            # musl 环境：安装 musl-locales 后支持 locale，否则仅设环境变量
            install_pkg musl-locales >/dev/null 2>&1 || true
            mkdir -p /etc/profile.d 2>/dev/null
            printf 'export LANG=zh_CN.UTF-8\nexport LC_ALL=zh_CN.UTF-8\n' > /etc/profile.d/zh-cn.sh 2>/dev/null || true
            ;;
        *) ;;
    esac

    # 通用：systemd 发行版用 localectl 设置
    if command -v localectl >/dev/null 2>&1; then
        localectl set-locale LANG=zh_CN.UTF-8 2>/dev/null || true
    fi

    # 通用：写入 /etc/environment
    if [ -w /etc/environment ]; then
        if grep -q '^LANG=' /etc/environment 2>/dev/null; then
            sed -i 's/^LANG=.*/LANG=zh_CN.UTF-8/' /etc/environment 2>/dev/null
        else
            echo 'LANG=zh_CN.UTF-8' >> /etc/environment 2>/dev/null
        fi
    fi

    ok "已生成 zh_CN.UTF-8 locale 并设置系统默认中文"
    return 0
}

# 对单个用户写入中文环境变量：$1=用户名
setup_chinese_for_user() {
    local target_user="$1"
    local uh
    uh=$(get_user_home "$target_user")
    if [ -z "$uh" ] || [ "$uh" = "/" ]; then
        error "无法获取用户 ${target_user} 的主目录，跳过"
        return 1
    fi
    info "== 正在为 ${target_user}（主目录 ${uh}）设置中文环境 =="

    local env_block='# 中文环境（由 system_setup.sh 生成）
export LANG=zh_CN.UTF-8
export LC_ALL=zh_CN.UTF-8
export LANGUAGE=zh_CN:en
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export XMODIFIERS=@im=fcitx'

    # 追加到 .profile（各类登录 shell 均会读取）
    if [ -f "$uh/.profile" ]; then
        if ! grep -q 'system_setup.sh' "$uh/.profile" 2>/dev/null; then
            printf '\n%s\n' "$env_block" >> "$uh/.profile"
        fi
    else
        printf '%s\n' "$env_block" > "$uh/.profile"
    fi

    # 追加到 .bashrc（若存在）
    if [ -f "$uh/.bashrc" ] && ! grep -q 'system_setup.sh' "$uh/.bashrc" 2>/dev/null; then
        printf '\n%s\n' "$env_block" >> "$uh/.bashrc"
    fi

    # 追加到 .zshrc（若存在）
    if [ -f "$uh/.zshrc" ] && ! grep -q 'system_setup.sh' "$uh/.zshrc" 2>/dev/null; then
        printf '\n%s\n' "$env_block" >> "$uh/.zshrc"
    fi

    # 以 root 写入普通用户目录时修正属主
    if [ "$(id -un)" = "root" ] && [ "$target_user" != "root" ]; then
        chown "$target_user" "$uh/.profile" 2>/dev/null
        [ -f "$uh/.bashrc" ] && chown "$target_user" "$uh/.bashrc" 2>/dev/null
        [ -f "$uh/.zshrc" ] && chown "$target_user" "$uh/.zshrc" 2>/dev/null
    fi

    ok "已为 ${target_user} 写入中文环境变量"
    return 0
}

# 设置中文主流程：选择目标用户 → 装字体 → 生成 locale → 逐用户配置
setup_chinese() {
    echo ""
    printf '%b════════════ 设置中文环境 ════════════%b\n' "$BLUE" "$NC"
    info "将安装中文字体、生成 zh_CN.UTF-8 locale，并为目标用户配置中文环境变量"

    # 1. 确定当前用户（sudo 运行则用发起 sudo 的普通用户）
    local cur_user="${SUDO_USER:-}"
    if [ -z "$cur_user" ] || [ "$cur_user" = "root" ]; then
        cur_user="$(id -un)"
    fi

    # 2. 选择目标用户范围
    local rc=0 CN_USERS=""
    choose_menu "请选择为哪些用户设置中文环境" \
        "当前用户（${cur_user}）" \
        "全部用户（root + 所有普通用户）" \
        "自选用户（手动输入用户名，可多个）"
    rc=$?
    case "$rc" in
        0) info "已取消设置中文。"; return 0 ;;
        1) CN_USERS="$cur_user" ;;
        2) CN_USERS="__all__" ;;
        3)
            printf '请输入用户名（多个用空格分隔，留空取消）：'
            read CN_USERS || CN_USERS=""
            [ -z "$CN_USERS" ] && { info "已取消设置中文。"; return 0; }
            ;;
    esac

    # 3. 安装中文字体（容错）
    chinese_font_packages
    if [ -n "$CN_FONT_PKGS" ]; then
        info "正在安装中文字体..."
        install_pkg $CN_FONT_PKGS 2>/dev/null || warn "中文字体安装部分失败（可能已有字体或个别包名不存在，不影响继续）"
        ok "中文字体处理完成"
    fi

    # 4. 生成 zh_CN.UTF-8 locale + 系统默认中文
    generate_zh_locale

    # 5. 确定最终用户列表
    if [ "$CN_USERS" = "__all__" ]; then
        CN_USERS="root"
        local u
        for u in $(awk -F: '$3>=1000 && $3<60000 && $7!~/nologin|false/ {print $1}' /etc/passwd 2>/dev/null); do
            CN_USERS="$CN_USERS $u"
        done
    fi

    # 6. 逐用户写入中文环境变量
    local ok_count=0 fail_count=0
    for u in $CN_USERS; do
        if setup_chinese_for_user "$u"; then
            ok_count=$((ok_count+1))
        else
            fail_count=$((fail_count+1))
        fi
    done

    echo ""
    printf '%b══════════════════════════════════════════════%b\n' "$GREEN" "$NC"
    ok "中文环境设置完成！成功 ${ok_count} 个用户${fail_count:+，失败 ${fail_count} 个}"
    info "重新登录后生效（当前会话可执行：source ~/.profile 或 export LANG=zh_CN.UTF-8）"
    return 0
}

#=========================== 安装程序 ============================
# 返回指定程序的候选包名列表（空格分隔，按优先级降序）到 PROG_PKGS
# 集中管理「程序名 → 各发行版包名」映射，新增程序只需在此加一个 case 分支
prog_packages() {
    local prog="$1"
    PROG_PKGS=""
    case "$prog" in
        telegram-desktop)
            # 各主流发行版包名一致（Alpine 需 community 仓库）
            PROG_PKGS="telegram-desktop"
            ;;
        firefox)
            case "$DISTRO_FAMILY" in
                debian) PROG_PKGS="firefox-esr firefox" ;;   # Debian 为 ESR；Ubuntu 亦可用 firefox-esr
                suse)   PROG_PKGS="MozillaFirefox firefox" ;; # openSUSE 包名前缀 Mozilla
                *)      PROG_PKGS="firefox firefox-esr" ;;
            esac
            ;;
        *) PROG_PKGS="" ;;
    esac
}

# Telegram 兜底安装：通过 Flatpak 从 Flathub 安装（官方 tar.xz 静态包仅有 x86_64，
# Debian/Ubuntu 官方源不收录 telegram-desktop，Flathub 则提供 aarch64 构建）。
# 成功时返回 0，并创建 /usr/local/bin/telegram-desktop 启动包装脚本，
# 使后续 prog_launch_cmd 探测到统一的命令名。
install_telegram_flatpak() {
    info "尝试使用 Flatpak（Flathub）安装 Telegram Desktop（支持 x86_64/aarch64）..."
    # 1. 确保 flatpak 已安装
    if ! command -v flatpak >/dev/null 2>&1; then
        info "正在安装 flatpak..."
        if ! install_pkg flatpak; then
            warn "flatpak 安装失败，无法使用 Flatpak 兜底方案"
            return 1
        fi
    fi
    # 2. 添加 flathub 源
    if ! flatpak remote-list 2>/dev/null | grep -q '^flathub'; then
        info "正在添加 Flathub 软件源..."
        flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo \
            || { warn "添加 Flathub 源失败"; return 1; }
    fi
    # 3. 安装 Telegram（Flatpak 会自动按本机架构选择 aarch64/x86_64 构建）
    info "正在从 Flathub 安装 org.telegram.desktop（首次下载约 110MB，请耐心等待）..."
    if ! flatpak install -y flathub org.telegram.desktop; then
        warn "Flatpak 安装 Telegram 失败"
        return 1
    fi
    # 4. 创建统一启动命令包装脚本，供桌面菜单/命令行直接调用
    local wrapper="/usr/local/bin/telegram-desktop"
    if [ "$(id -u)" -eq 0 ]; then
        cat > "$wrapper" <<'WRAP'
#!/bin/sh
# 由 system_setup.sh 生成：Flatpak 版 Telegram Desktop 启动包装
exec flatpak run org.telegram.desktop "$@"
WRAP
        chmod 755 "$wrapper" 2>/dev/null
    fi
    # 5. 生成 .desktop 启动项（若 flatpak 未自动提供）
    ok "Telegram Desktop 已通过 Flathub 安装完成"
    return 0
}

# 返回程序的实际启动命令到 PROG_LAUNCH_CMD
# 关键：包名 ≠ 可执行文件名。Arch 的 telegram-desktop 包提供的是 /usr/bin/Telegram（大写 T），
# Debian/Ubuntu 提供的才是 /usr/bin/telegram-desktop。以"安装后实际探测"为准，
# 各发行版/架构都能给出正确命令；新增程序只需在此加一个 case 分支。
prog_launch_cmd() {
    local prog="$1" cmd
    PROG_LAUNCH_CMD=""
    case "$prog" in
        telegram-desktop)
            for cmd in Telegram telegram-desktop telegram; do
                if command -v "$cmd" >/dev/null 2>&1; then
                    PROG_LAUNCH_CMD="$cmd"
                    return 0
                fi
            done
            PROG_LAUNCH_CMD="telegram-desktop"
            ;;
        firefox)
            for cmd in firefox firefox-esr MozillaFirefox; do
                if command -v "$cmd" >/dev/null 2>&1; then
                    PROG_LAUNCH_CMD="$cmd"
                    return 0
                fi
            done
            PROG_LAUNCH_CMD="firefox"
            ;;
        *)
            PROG_LAUNCH_CMD="$prog"
            ;;
    esac
    return 0
}

# 自动修复 soname 版本错配：缺失 libXXX.so.N 时，若系统已装同名更高版本 .so，
# 建立兼容软链（workaround，非根治；上游仓库重建对应包后可删除软链）。
# libjxl 等项目每个小版本都 bump soname 但实际 API 向后兼容，软链是社区通行做法。
auto_fix_missing_so() {
    local missing="$1" lib base candidate found target
    [ "$(id -u)" -eq 0 ] || return 0
    for lib in $missing; do
        case "$lib" in
            *.so.[0-9]*) ;;
            *) continue ;;
        esac
        [ -e "/usr/lib/$lib" ] && continue
        base="${lib%.*}"
        found=""
        for candidate in /usr/lib/"$base".* /lib/"$base".* /usr/lib/"$base"; do
            [ -e "$candidate" ] || continue
            [ "$candidate" = "/usr/lib/$lib" ] && continue
            found="$candidate"
        done
        if [ -n "$found" ]; then
            target="/usr/lib/$lib"
            if ln -sf "$found" "$target" 2>/dev/null; then
                ok "已为 ${lib} 建立兼容软链 -> ${found}"
                info "此为临时 workaround；上游仓库修复后可回退：sudo rm -f ${target}"
            fi
        fi
    done
    ldconfig 2>/dev/null || true
    return 0
}

# 安装后运行库自检：用 ldd 检测可执行文件是否缺 .so，给出明确诊断，
# 并尝试自动修复 soname 版本错配，避免"安装成功但启动报 cannot open shared object file"。
verify_program_runtime() {
    local prog="$1" bin="" missing="" still=""
    prog_launch_cmd "$prog"
    bin=$(command -v "$PROG_LAUNCH_CMD" 2>/dev/null || true)
    [ -z "$bin" ] && return 0
    missing=$(ldd "$bin" 2>/dev/null | sed -n 's/^\([^ ]*\) => not found$/\1/p' | tr '\n' ' ')
    if [ -n "$missing" ]; then
        warn "检测到运行库缺失：${missing}"
        # 先尝试自动软链修复（仅 root 运行且系统存在兼容版本时生效）
        auto_fix_missing_so "$missing"
        still=$(ldd "$bin" 2>/dev/null | sed -n 's/^\([^ ]*\) => not found$/\1/p' | tr '\n' ' ')
        if [ -z "$still" ]; then
            ok "兼容软链已修复运行库问题，程序应可正常启动"
            return 0
        fi
        warn "仍有运行库缺失：${still}"
        if [ "$DISTRO_FAMILY" = "arch" ]; then
            info "这通常是发行版仓库版本错配（库已升级，程序仍链接旧版 .so）。"
            info "处理：1) 先 sudo pacman -Syu 更新到仓库最新构建；"
            info "     2) 若仍缺（如 libjxl.so.0.12），从 archive.archlinuxarm.org 降级对应库包。"
        else
            info "请执行包管理器完整升级（如 sudo apt update && sudo apt full-upgrade）或安装对应库包。"
        fi
    fi
    return 0
}

# 安装 Docker 后的可选流程：创建 Arch + LXQt + 中文 + VNC 容器
install_docker_flow() {
    install_docker || return 1
    echo ""
    local rc2=0
    choose_menu "Docker 安装完成，请选择下一步" \
        "创建 Arch + LXQt + 中文环境 + VNC 容器"
    rc2=$?
    if [ "$rc2" -eq 0 ]; then
        info "已退出容器创建，返回主流程。"
        return 0
    fi
    if [ "$rc2" -eq 1 ]; then
        create_vnc_container
    fi
}

# 安装程序主流程：选择程序 → 按发行版/架构自适应安装
install_program() {
    echo ""
    section "安装程序"
    info "按当前发行版（${DISTRO_NAME}）与架构（${ARCH_DESC}）自适应安装"

    # 非主流架构提示
    case "$ARCH" in
        amd64|arm64) ;;
        *) warn "当前架构 ${ARCH_DESC} 为非主流架构，部分程序可能无对应安装包" ;;
    esac

    # 选择要安装的程序（Docker 由一级菜单下沉至此）
    local rc=0 prog=""
    choose_menu "请选择要安装的程序" \
        "Docker + Docker Compose（含开机自启，可选创建 VNC 容器）" \
        "Telegram Desktop（即时通讯）" \
        "Firefox（网页浏览器）"
    rc=$?
    case "$rc" in
        0) info "已取消安装程序。"; return 0 ;;
        1) install_docker_flow; return $? ;;
        2) prog="telegram-desktop" ;;
        3) prog="firefox" ;;
    esac

    # 获取候选包名
    prog_packages "$prog"
    if [ -z "$PROG_PKGS" ]; then
        error "当前发行版（${DISTRO_NAME}）暂不支持 ${prog}"
        return 1
    fi

    # 逐个候选包名尝试安装（第一个成功即停）
    local p installed
    installed=0
    for p in $PROG_PKGS; do
        info "尝试安装：${p}"
        if install_pkg "$p"; then
            ok "已成功安装 ${p}"
            installed=1
            break
        fi
        warn "安装 ${p} 失败，尝试下一个候选..."
    done

    if [ "$installed" -eq 0 ]; then
        # Debian/Ubuntu 官方源不收录 Telegram Desktop，官方 tar.xz 静态包仅有 x86_64；
        # 这里对 Telegram 走 Flatpak(Flathub) 兜底，它是 x86_64/aarch64 通吃的可靠方案。
        if [ "$prog" = "telegram-desktop" ]; then
            warn "原生包安装失败，Telegram 将尝试 Flatpak 兜底方案..."
            if install_telegram_flatpak; then
                installed=1
            else
                error "原生包与 Flatpak 方案均安装失败，请检查网络或软件源后重试"
                return 1
            fi
        else
            error "所有候选方案均安装失败，请检查网络或软件源后重试"
            return 1
        fi
    fi

    echo ""
    printf '%b══════════════════════════════════════════════%b\n' "$GREEN" "$NC"
    ok "程序 ${prog} 安装完成！"

    # 包名不等于启动命令：按实际安装结果探测（Arch 是 Telegram，Debian 是 telegram-desktop）
    prog_launch_cmd "$prog"
    ok "启动命令：${PROG_LAUNCH_CMD}"
    verify_program_runtime "$prog"
    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
        info "当前终端没有图形环境，直接启动会失败。"
        info "请在 VNC 桌面里打开终端运行：${PROG_LAUNCH_CMD}"
        info "或在 SSH 中先执行：export DISPLAY=:1 QT_QPA_PLATFORM=xcb 再运行 ${PROG_LAUNCH_CMD}"
    else
        info "可执行 ${PROG_LAUNCH_CMD} 启动，也可从桌面应用菜单点击图标"
    fi
    return 0
}

# 若目录非 git 仓库则克隆（已存在则跳过）
clone_if_missing() {
    local dir="$1" url="$2"
    if [ -d "$dir/.git" ]; then
        warn "已存在：$dir（跳过）"
        return 0
    fi
    info "克隆：$url"
    rm -rf "$dir" 2>/dev/null
    git clone --depth=1 "$url" "$dir" || { error "克隆失败：$url"; return 1; }
}

# 终端一键美化：zsh + oh-my-zsh + powerlevel10k + 自动补全/语法高亮插件
# 获取指定用户的 home 目录
get_user_home() {
    awk -F: -v u="$1" '$1==u{print $6; exit}' /etc/passwd 2>/dev/null
}

# 对指定用户执行终端美化：$1=用户名
beautify_for_user() {
    local target_user="$1"
    local uh
    uh=$(get_user_home "$target_user")
    if [ -z "$uh" ] || [ "$uh" = "/" ]; then
        error "无法获取用户 ${target_user} 的主目录，跳过"
        return 1
    fi
    info "== 正在为 ${target_user}（主目录 ${uh}）美化终端 =="

    local ZSH_DIR="$uh/.oh-my-zsh"
    local CUSTOM="$ZSH_DIR/custom"

    # 判断是否为 powerlevel10k 风格主题（其余均为 oh-my-zsh 内置主题）
    local is_p10k=0
    case "$THEME_STYLE" in
        lean|classic|rainbow|pure) is_p10k=1 ;;
    esac

    # 克隆 oh-my-zsh / powerlevel10k / 插件
    clone_if_missing "$ZSH_DIR" "$P_OHMY" || return 1
    if [ "$is_p10k" -eq 1 ]; then
        clone_if_missing "$CUSTOM/themes/powerlevel10k" "$P_P10K" || return 1
    fi
    clone_if_missing "$CUSTOM/plugins/zsh-autosuggestions" "$P_AS" || return 1
    clone_if_missing "$CUSTOM/plugins/zsh-syntax-highlighting" "$P_SH" || return 1

    # 主题配置行
    local theme_line
    if [ "$is_p10k" -eq 1 ]; then
        theme_line='ZSH_THEME="powerlevel10k/powerlevel10k"'
    else
        theme_line="ZSH_THEME=\"$THEME_STYLE\""
    fi

    # 写入 .zshrc（先备份旧文件）
    if [ -f "$uh/.zshrc" ]; then
        cp "$uh/.zshrc" "$uh/.zshrc.bak.$(date +%s)" 2>/dev/null
    fi
    cat > "$uh/.zshrc" <<ZSHRC
# ~/.zshrc —— 由 system_setup.sh 终端美化生成（用户 ${target_user}）
export ZSH="\$HOME/.oh-my-zsh"
${theme_line}
plugins=(git zsh-autosuggestions zsh-syntax-highlighting)
source "\$ZSH/oh-my-zsh.sh"

# powerlevel10k：禁用首启配置向导，使用 ~/.p10k.zsh 预设
POWERLEVEL9K_DISABLE_CONFIGURATION_WIZARD=true
[[ -f ~/.p10k.zsh ]] && source ~/.p10k.zsh

# 常用别名
alias ll='ls -alF'
alias la='ls -A'
alias l='ls -CF'
alias ..='cd ..'
ZSHRC
    ok "已写入 ${uh}/.zshrc"

    # 写入 powerlevel10k 预设配置（仅 p10k 主题）
    if [ "$is_p10k" -eq 1 ]; then
        if [ -f "$CUSTOM/themes/powerlevel10k/config/p10k-${THEME_STYLE}.zsh" ]; then
            cp "$CUSTOM/themes/powerlevel10k/config/p10k-${THEME_STYLE}.zsh" "$uh/.p10k.zsh"
            ok "已写入 ${uh}/.p10k.zsh（${THEME_STYLE} 风格）"
        else
            warn "未找到 p10k-${THEME_STYLE} 预设，将使用 powerlevel10k 默认外观"
        fi
    else
        rm -f "$uh/.p10k.zsh" 2>/dev/null
    fi

    # 切换默认 shell 为 zsh
    local ZSHPATH
    ZSHPATH=$(command -v zsh)
    if [ -n "$ZSHPATH" ]; then
        if command -v chsh >/dev/null 2>&1 && chsh -s "$ZSHPATH" "$target_user" 2>/dev/null; then
            ok "已将 ${target_user} 的默认 shell 切换为 zsh"
        elif command -v usermod >/dev/null 2>&1 && usermod -s "$ZSHPATH" "$target_user" 2>/dev/null; then
            ok "已将 ${target_user} 的默认 shell 切换为 zsh"
        else
            warn "未能切换 ${target_user} 的默认 shell，可手动执行：chsh -s $ZSHPATH $target_user"
        fi
    fi

    # 以 root 写入普通用户目录时，修正文件属主
    if [ "$(id -un)" = "root" ] && [ "$target_user" != "root" ]; then
        if ! chown -R "$target_user" "$ZSH_DIR" "$uh/.zshrc" 2>/dev/null; then
            warn "chown 失败，请手动执行：chown -R $target_user $ZSH_DIR $uh/.zshrc"
        fi
        [ -f "$uh/.p10k.zsh" ] && chown "$target_user" "$uh/.p10k.zsh" 2>/dev/null
    fi

    ok "用户 ${target_user} 终端美化完成"
    return 0
}

terminal_beautify() {
    echo ""
    printf '%b════════════ 终端一键美化 ════════════%b\n' "$BLUE" "$NC"
    info "安装内容：zsh + oh-my-zsh + powerlevel10k 主题 + 命令自动补全/语法高亮插件"

    # 1. 安装依赖 zsh 与 git（系统级，一次即可）
    info "正在安装 zsh 与 git..."
    install_pkg zsh git || { error "zsh/git 安装失败，请检查网络后重试"; return 1; }
    ok "zsh 路径：$(command -v zsh)    git 路径：$(command -v git)"

    # 2. 源选择（国内优先 gitee，国外用 github）
    if use_cn_mirror; then
        P_OHMY="https://gitee.com/mirrors/oh-my-zsh.git"
        P_P10K="https://gitee.com/romkatv/powerlevel10k.git"
        P_AS="https://gitee.com/mirrors/zsh-autosuggestions.git"
        P_SH="https://gitee.com/mirrors/zsh-syntax-highlighting.git"
    else
        P_OHMY="https://github.com/ohmyzsh/ohmyzsh.git"
        P_P10K="https://github.com/romkatv/powerlevel10k.git"
        P_AS="https://github.com/zsh-users/zsh-autosuggestions.git"
        P_SH="https://github.com/zsh-users/zsh-syntax-highlighting.git"
    fi

    # 3. 选择美化目标用户
    local real_user="${SUDO_USER:-}"
    local rc=0 u=""
    BEAUTIFY_USERS=""
    if [ -n "$real_user" ] && [ "$real_user" != "root" ]; then
        choose_menu "请选择要美化的用户（检测到普通用户：$real_user）" \
            "普通用户：$real_user（当前登录用户）" \
            "root 用户" \
            "两个用户都美化" \
            "指定其他用户"
        rc=$?
        case "$rc" in
            0) info "已取消终端美化。"; return 0 ;;
            1) BEAUTIFY_USERS="$real_user" ;;
            2) BEAUTIFY_USERS="root" ;;
            3) BEAUTIFY_USERS="$real_user root" ;;
            4)
                printf '请输入要美化的用户名（留空取消）：'
                read u || u=""
                [ -z "$u" ] && { info "已取消终端美化。"; return 0; }
                BEAUTIFY_USERS="$u"
                ;;
        esac
    else
        choose_menu "请选择要美化的用户" \
            "root 用户" \
            "指定其他用户"
        rc=$?
        case "$rc" in
            0) info "已取消终端美化。"; return 0 ;;
            1) BEAUTIFY_USERS="root" ;;
            2)
                printf '请输入要美化的用户名（留空取消）：'
                read u || u=""
                [ -z "$u" ] && { info "已取消终端美化。"; return 0; }
                BEAUTIFY_USERS="$u"
                ;;
        esac
    fi

    # 4. 选择美化方案（主题风格）
    choose_menu "请选择美化方案（主题风格）" \
        "powerlevel10k · lean 极简单行（推荐）" \
        "powerlevel10k · classic 经典双行" \
        "powerlevel10k · rainbow 多彩" \
        "powerlevel10k · pure 纯净" \
        "robbyrussell · oh-my-zsh 默认轻量" \
        "agnoster · 炫酷 Powerline 风格" \
        "af-magic · 清爽信息栏" \
        "bira · 简洁明快" \
        "gnzh · 经典深色" \
        "ys · 极简单行" \
        "refined · 精致提示符" \
        "amuse · 多彩趣味" \
        "half-life · 赛博科技感" \
        "jonathan · 简约现代"
    rc=$?
    case "$rc" in
        0) info "已取消终端美化。"; return 0 ;;
        1) THEME_STYLE="lean" ;;
        2) THEME_STYLE="classic" ;;
        3) THEME_STYLE="rainbow" ;;
        4) THEME_STYLE="pure" ;;
        5) THEME_STYLE="robbyrussell" ;;
        6) THEME_STYLE="agnoster" ;;
        7) THEME_STYLE="af-magic" ;;
        8) THEME_STYLE="bira" ;;
        9) THEME_STYLE="gnzh" ;;
        10) THEME_STYLE="ys" ;;
        11) THEME_STYLE="refined" ;;
        12) THEME_STYLE="amuse" ;;
        13) THEME_STYLE="half-life" ;;
        14) THEME_STYLE="jonathan" ;;
    esac
    info "已选择主题风格：${THEME_STYLE}"

    # 5. 对每个目标用户执行美化
    local ok_count=0 fail_count=0
    for u in $BEAUTIFY_USERS; do
        # 校验用户存在
        if [ -z "$(get_user_home "$u")" ]; then
            error "用户 ${u} 不存在，跳过"
            fail_count=$((fail_count + 1))
            continue
        fi
        if beautify_for_user "$u"; then
            ok_count=$((ok_count + 1))
        else
            fail_count=$((fail_count + 1))
        fi
    done

    echo ""
    printf '%b══════════════════════════════════════════════════════%b\n' "$GREEN" "$NC"
    ok "终端美化完成！成功 ${ok_count} 个用户"
    if [ "$fail_count" -gt 0 ]; then
        warn "有 ${fail_count} 个用户美化失败，请检查上方错误信息"
    fi
    info "重新登录（或直接执行 zsh）即可体验所选主题 + 命令补全 + 语法高亮"
    info "若终端显示乱码/图标异常，请将 SSH 客户端字体设为 Nerd Font（如 MesloLGS NF）"
    return 0
}

#=========================== 实时系统监控 ============================
# 每秒采集 CPU/内存/磁盘/网络/负载等，实时刷新；Ctrl+C 退出
system_monitor() {
    echo ""
    info "进入实时系统监控（每秒刷新，按 Ctrl+C 退出）"
    sleep 1

    MONITOR_STOP=0
    trap 'MONITOR_STOP=1' INT 2>/dev/null

    local interval=1
    local now up load1 load5 load15 sample t1 i1 t2 i2 cpu_usage
    local mt ma mu mp st sf su disk rx tx rxh txh procs
    local prev_rx=0 prev_tx=0 prev_ts=0 cur_ts rx_rate tx_rate rrate trate dt

    while [ "$MONITOR_STOP" -eq 0 ]; do
        # ---- 采集数据 ----
        now=$(date '+%Y-%m-%d %H:%M:%S')
        up=$(awk '{s=$1; d=int(s/86400); h=int((s%86400)/3600); m=int((s%3600)/60); printf "%d天%02d时%02d分", d, h, m}' /proc/uptime 2>/dev/null)
        load1=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)
        load5=$(cut -d' ' -f2 /proc/loadavg 2>/dev/null)
        load15=$(cut -d' ' -f3 /proc/loadavg 2>/dev/null)

        # CPU 使用率（两次采样）
        sample=$(awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8+$9, $5+$6}' /proc/stat 2>/dev/null)
        t1=${sample%% *}; i1=${sample##* }
        sleep 0.3
        sample=$(awk '/^cpu /{print $2+$3+$4+$5+$6+$7+$8+$9, $5+$6}' /proc/stat 2>/dev/null)
        t2=${sample%% *}; i2=${sample##* }
        cpu_usage=0
        if [ -n "$t2" ] && [ "$t2" != "$t1" ]; then
            cpu_usage=$((100 - (i2 - i1) * 100 / (t2 - t1)))
        fi

        # 内存（/proc/meminfo 单位为 kB）
        mt=$(awk '/^MemTotal/{print $2}' /proc/meminfo 2>/dev/null)
        ma=$(awk '/^MemAvailable/{print $2}' /proc/meminfo 2>/dev/null)
        [ -z "$ma" ] && ma=$(awk '/^MemFree/{print $2}' /proc/meminfo 2>/dev/null)
        [ -z "$mt" ] && mt=1
        mu=$((mt - ma)); mp=$((mu * 100 / mt))
        st=$(awk '/^SwapTotal/{print $2}' /proc/meminfo 2>/dev/null)
        sf=$(awk '/^SwapFree/{print $2}' /proc/meminfo 2>/dev/null)
        su=$((st - sf))

        # 磁盘（根分区）
        disk=$(df -k / 2>/dev/null | awk 'NR==2{printf "%.1fG / %.1fG (%.0f%%)", $3/1048576, $2/1048576, ($3/$2)*100}')

        # 网络累计流量与实时速率（字节）
        cur_ts=$(awk '{printf "%.3f", $1}' /proc/uptime 2>/dev/null)
        rx=$(awk '/eth|enp|ens|eno|wlan/{rx+=$2} END{print rx+0}' /proc/net/dev 2>/dev/null)
        tx=$(awk '/eth|enp|ens|eno|wlan/{tx+=$10} END{print tx+0}' /proc/net/dev 2>/dev/null)
        rxh=$(fmt_bytes "$rx"); txh=$(fmt_bytes "$tx")

        # 实时速率 = 两次采样的流量差 / 时间差
        rx_rate=0; tx_rate=0
        if [ -n "$prev_ts" ] && [ "$prev_ts" != "0" ] && [ -n "$cur_ts" ]; then
            dt=$(awk -v c="$cur_ts" -v p="$prev_ts" 'BEGIN{d=c-p; printf "%.3f", (d>0?d:0)}')
            rx_rate=$(awk -v r="$rx" -v p="$prev_rx" -v d="$dt" 'BEGIN{v=(d>0?(r-p)/d:0); if(v<0)v=0; printf "%.0f", v}')
            tx_rate=$(awk -v t="$tx" -v p="$prev_tx" -v d="$dt" 'BEGIN{v=(d>0?(t-p)/d:0); if(v<0)v=0; printf "%.0f", v}')
        fi
        prev_rx=$rx; prev_tx=$tx; prev_ts=$cur_ts
        rrate=$(fmt_bytes "$rx_rate"); trate=$(fmt_bytes "$tx_rate")

        # 进程数
        procs=$(ls /proc 2>/dev/null | grep -c '^[0-9]')

        # ---- 渲染面板 ----
        clear 2>/dev/null || printf '\033[2J\033[H'
        printf '%b════════════════════ 实时系统监控 ════════════════════%b\n' "$BLUE" "$NC"
        printf '  %-8s %s\n' "时间" "$now"
        printf '  %-8s %s\n' "运行时长" "$up"
        printf '  %-8s %s / %s / %s\n' "负载" "$load1" "$load5" "$load15"
        printf '  %-8s %s%%\n' "CPU使用率" "$cpu_usage"
        printf '  %-8s %sM / %sM (%s%%)    Swap: %sM / %sM\n' \
            "内存" "$((mu / 1024))" "$((mt / 1024))" "$mp" "$((su / 1024))" "$((st / 1024))"
        printf '  %-8s %s\n' "根分区/" "$disk"
        printf '  %-8s ↓ %s/s    ↑ %s/s\n' "网络实时" "$rrate" "$trate"
        printf '  %-8s ↓ %s    ↑ %s\n' "网络累计" "$rxh" "$txh"
        printf '  %-8s %s\n' "进程数" "$procs"
        printf '%b══════════════════════════════════════════════════════%b\n' "$BLUE" "$NC"
        printf '%b  [按 Ctrl+C 退出]%b\n' "$YELLOW" "$NC"

        sleep "$interval"
    done

    trap - INT 2>/dev/null
    echo ""
    info "已退出实时监控。"
    return 0
}

# 字节数格式化为人类可读（供监控面板使用）
fmt_bytes() {
    awk -v b="$1" 'BEGIN{
        if (b >= 1073741824) printf "%.2f GB", b/1073741824;
        else if (b >= 1048576) printf "%.2f MB", b/1048576;
        else if (b >= 1024) printf "%.1f KB", b/1024;
        else printf "%d B", b
    }'
}

#=========================== 通用下载辅助 ============================
download_file() {
    # $1=目标文件路径  $2=下载 URL；成功返回 0，失败返回 1
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL "$2" -o "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$1" "$2"
    else
        error "未找到 curl 或 wget，无法下载文件"
        return 1
    fi
}

#=========================== 系统重装（reinstall） ============================
# 参考 https://github.com/bin456789/reinstall
# 会清空整块硬盘全部数据，务必二次确认

# 版本选择：$1=系统名(标题用)，其余参数为版本列表
# 成功：输出所选版本并返回 0；取消：返回 1
reinstall_choose_ver() {
    local title="$1"; shift
    if [ "$#" -eq 1 ]; then
        echo "$1"
        return 0
    fi
    local rc=0 i=1
    choose_menu "${title} 版本选择" "$@"
    rc=$?
    if [ "$rc" -eq 0 ]; then
        return 1
    fi
    while [ "$i" -lt "$rc" ]; do
        shift
        i=$((i + 1))
    done
    echo "$1"
    return 0
}

# 选择目标系统：结果写入全局变量 R_OS；取消则 R_OS 为空
reinstall_pick_os() {
    R_OS=""
    local rc=0
    choose_menu "请选择要重装的目标系统（复刻 reinstall 全量）" \
        "Debian" \
        "Ubuntu" \
        "Alpine Linux" \
        "Kali Linux" \
        "Arch Linux / Arch Linux ARM" \
        "Gentoo" \
        "AOSC OS（安同）" \
        "NixOS" \
        "CentOS Stream" \
        "Fedora" \
        "AlmaLinux" \
        "Rocky Linux" \
        "Oracle Linux" \
        "Anolis OS（龙蜥）" \
        "OpenCloudOS" \
        "openEuler" \
        "openSUSE" \
        "Red Hat（自定义 qcow2 镜像）" \
        "fnOS 飞牛" \
        "FygoOS" \
        "Windows（ISO 自动查找安装）" \
        "DD 镜像（自定义 RAW/VHD 链接）" \
        "Alpine Live OS（内存系统，不删数据）" \
        "netboot.xyz（手动装更多系统）" \
        "Talos 维护模式" \
        "取消已发起的重装（reset）"
    rc=$?
    case "$rc" in
        0) R_OS="" ;;
        1) R_OS="debian" ;;
        2) R_OS="ubuntu" ;;
        3) R_OS="alpine" ;;
        4) R_OS="kali" ;;
        5) R_OS="arch" ;;
        6) R_OS="gentoo" ;;
        7) R_OS="aosc" ;;
        8) R_OS="nixos" ;;
        9) R_OS="centos" ;;
        10) R_OS="fedora" ;;
        11) R_OS="almalinux" ;;
        12) R_OS="rocky" ;;
        13) R_OS="oracle" ;;
        14) R_OS="anolis" ;;
        15) R_OS="opencloudos" ;;
        16) R_OS="openeuler" ;;
        17) R_OS="opensuse" ;;
        18) R_OS="redhat" ;;
        19) R_OS="fnos" ;;
        20) R_OS="fygoos" ;;
        21) R_OS="windows" ;;
        22) R_OS="dd" ;;
        23) R_OS="alpine-live" ;;
        24) R_OS="netboot" ;;
        25) R_OS="talos" ;;
        26) R_OS="reset" ;;
    esac
}

# Windows 参数选择：设置位置参数 windows --image-name ... --lang ...
reinstall_pick_windows() {
    W_NAME=""; W_LANG=""
    local rc=0 name="" lang=""
    choose_menu "选择 Windows 版本" \
        "Windows 11 Enterprise LTSC 2024" \
        "Windows 10 Enterprise LTSC 2021" \
        "Windows Server 2025" \
        "Windows Server 2022" \
        "自定义（手动输入 image-name）"
    rc=$?
    case "$rc" in
        0) return 1 ;;
        1) name="Windows 11 Enterprise LTSC 2024" ;;
        2) name="Windows 10 Enterprise LTSC 2021" ;;
        3) name="Windows Server 2025" ;;
        4) name="Windows Server 2022" ;;
        5)
            printf '请输入 Windows 镜像名（image-name，如 "Windows 11 Enterprise LTSC 2024"，留空取消）：'
            read name || name=""
            [ -z "$name" ] && { info "已取消系统重装。"; return 1; }
            ;;
    esac
    printf '请输入安装语言（如 zh-cn / en-us，回车默认 zh-cn）：'
    read lang || lang=""
    [ -z "$lang" ] && lang="zh-cn"
    W_NAME="$name"; W_LANG="$lang"
    return 0
}

system_reinstall() {
    echo ""
    printf '%b════════════ 系统重装（危险操作）════════════%b\n' "$RED" "$NC"
    warn "系统重装将【清空整块硬盘的全部数据】（含所有分区），且不可恢复！"
    warn "请务必提前备份重要数据。"
    info "当前主机：${HOSTNAME_N}（${DISTRO_NAME} / ${ARCH_DESC}）"
    printf '输入 YES 继续，其他任意键取消：'
    read confirm || { echo ""; return 1; }
    if [ "$confirm" != "YES" ]; then
        info "已取消系统重装。"
        return 0
    fi

    # reinstall.sh 是 bash 脚本，需确保 bash 可用（Alpine 默认无 bash）
    if ! command -v bash >/dev/null 2>&1; then
        info "reinstall 脚本需要 bash，正在自动安装..."
        install_pkg bash || { error "bash 安装失败，请手动安装后重试"; return 1; }
        ok "bash 已安装"
    fi

    # 下载 reinstall.sh（按镜像偏好优先国内/国外源，失败自动切换备用源）
    local script="/tmp/reinstall.sh"
    local url_gh="https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh"
    local url_cn="https://cnb.cool/bin456789/reinstall/-/git/raw/main/reinstall.sh"
    local first="$url_gh" second="$url_cn"

    if use_cn_mirror; then
        first="$url_cn"; second="$url_gh"
    fi

    info "正在下载 reinstall 脚本：${first}"
    if ! download_file "$script" "$first"; then
        warn "首选源下载失败，尝试备用源：${second}"
        download_file "$script" "$second" || { error "reinstall 脚本下载失败，请检查网络后重试"; return 1; }
    fi
    ok "reinstall 脚本已下载到 ${script}"

    # 选择目标系统（复刻 reinstall 全量支持）
    R_OS=""
    reinstall_pick_os
    if [ -z "$R_OS" ]; then
        info "已取消系统重装。"
        return 0
    fi

    # 根据所选系统构建最终参数（set -- 直接作用于本函数的位置参数）
    local v=""
    case "$R_OS" in
        debian)      v=$(reinstall_choose_ver "Debian" 9 10 11 12 13) || { info "已取消系统重装。"; return 0; }; set -- debian "$v" ;;
        ubuntu)      v=$(reinstall_choose_ver "Ubuntu" 18.04 20.04 22.04 24.04 26.04 26.10) || { info "已取消系统重装。"; return 0; }; set -- ubuntu "$v" ;;
        alpine)      v=$(reinstall_choose_ver "Alpine" 3.21 3.22 3.23 3.24) || { info "已取消系统重装。"; return 0; }; set -- alpine "$v" ;;
        kali)        v=$(reinstall_choose_ver "Kali" last-snapshot rolling) || { info "已取消系统重装。"; return 0; }; set -- kali "$v" ;;
        arch)        set -- arch ;;
        gentoo)      set -- gentoo ;;
        aosc)        set -- aosc ;;
        nixos)       set -- nixos 26.05 ;;
        centos)      v=$(reinstall_choose_ver "CentOS Stream" 9 10) || { info "已取消系统重装。"; return 0; }; set -- centos "$v" ;;
        fedora)      v=$(reinstall_choose_ver "Fedora" 44 45) || { info "已取消系统重装。"; return 0; }; set -- fedora "$v" ;;
        almalinux)   v=$(reinstall_choose_ver "AlmaLinux" 8 9 10) || { info "已取消系统重装。"; return 0; }; set -- almalinux "$v" ;;
        rocky)       v=$(reinstall_choose_ver "Rocky Linux" 8 9 10) || { info "已取消系统重装。"; return 0; }; set -- rocky "$v" ;;
        oracle)      v=$(reinstall_choose_ver "Oracle Linux" 8 9 10) || { info "已取消系统重装。"; return 0; }; set -- oracle "$v" ;;
        anolis)      v=$(reinstall_choose_ver "Anolis OS" 7 8 23) || { info "已取消系统重装。"; return 0; }; set -- anolis "$v" ;;
        opencloudos) v=$(reinstall_choose_ver "OpenCloudOS" 8 9 23) || { info "已取消系统重装。"; return 0; }; set -- opencloudos "$v" ;;
        openeuler)   v=$(reinstall_choose_ver "openEuler" 20.03 22.03 24.03 26.09) || { info "已取消系统重装。"; return 0; }; set -- openeuler "$v" ;;
        opensuse)    v=$(reinstall_choose_ver "openSUSE" 16.0 16.1 tumbleweed) || { info "已取消系统重装。"; return 0; }; set -- opensuse "$v" ;;
        fnos)        set -- fnos 1 ;;
        fygoos)      set -- fygoos 1 ;;
        alpine-live) set -- alpine --hold 1 ;;
        netboot)     set -- netboot.xyz ;;
        talos)       set -- talos ;;
        reset)       set -- reset ;;
        redhat)
            printf '请输入 Red Hat qcow2 镜像直链（留空取消）：'
            read v || v=""
            [ -z "$v" ] && { info "已取消系统重装。"; return 0; }
            set -- redhat --img="$v"
            ;;
        dd)
            printf '请输入 DD 镜像直链（支持 .gz/.xz/.zst/.tar 等压缩，留空取消）：'
            read v || v=""
            [ -z "$v" ] && { info "已取消系统重装。"; return 0; }
            set -- dd --img "$v"
            ;;
        windows)
            reinstall_pick_windows || { info "已取消系统重装。"; return 0; }
            set -- windows --image-name "$W_NAME" --lang "$W_LANG"
            ;;
    esac

    # 最终确认并执行
    echo ""
    warn "即将执行：bash ${script} $*"
    warn "执行后系统会重启进入重装流程，SSH 连接将立即断开。"
    printf '再次确认执行？输入 YES 继续：'
    read confirm2 || confirm2=""
    if [ "$confirm2" != "YES" ]; then
        info "已取消系统重装。"
        return 0
    fi

    info "开始执行系统重装..."
    bash "$script" "$@"
    info "reinstall 脚本已执行完毕（若未自动重启，可手动执行 reboot）。"
    return 0
}

#============================== 自适应换源 ===============================
# 创建换源备份目录并返回其路径
mirror_backup() {
    local bak="/etc/.mirror-backup-$(date +%Y%m%d%H%M%S)"
    mkdir -p "$bak" 2>/dev/null
    echo "$bak"
}

# Debian / Ubuntu / Kali 等 apt 系
switch_apt_mirror() {
    local use_cn="$1" host="$2" label="$3"
    local codename="$DISTRO_CODENAME"
    [ -z "$codename" ] && codename=$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release 2>/dev/null | tr -d '"')
    [ -z "$codename" ] && codename=$(lsb_release -cs 2>/dev/null)
    if [ -z "$codename" ]; then
        error "无法确定发行版代号（codename），无法自动换源"
        return 1
    fi

    local is_ubuntu=0 is_kali=0
    case "$DISTRO_ID" in
        ubuntu|linuxmint|pop|neon|zorin|elementary) is_ubuntu=1 ;;
        kali) is_kali=1 ;;
    esac

    local proto="https" base="" sec=""
    if [ "$use_cn" = "1" ]; then
        if [ "$is_kali" = "1" ]; then
            base="$proto://$host/kali/"; sec="$base"
        elif [ "$is_ubuntu" = "1" ]; then
            local branch="ubuntu"
            case "$ARCH" in arm64|armhf|riscv64|ppc64le|s390x) branch="ubuntu-ports" ;; esac
            base="$proto://$host/$branch/"; sec="$base"
        else
            base="$proto://$host/debian/"; sec="$proto://$host/debian-security/"
        fi
    else
        if [ "$is_kali" = "1" ]; then
            base="http://http.kali.org/kali/"; sec="$base"
        elif [ "$is_ubuntu" = "1" ]; then
            base="http://archive.ubuntu.com/ubuntu/"; sec="http://security.ubuntu.com/ubuntu/"
            case "$ARCH" in arm64|armhf|riscv64|ppc64le|s390x) base="http://ports.ubuntu.com/ubuntu-ports/"; sec="http://ports.ubuntu.com/ubuntu-ports/" ;; esac
        else
            base="http://deb.debian.org/debian/"; sec="http://deb.debian.org/debian-security/"
        fi
    fi

    local bak; bak=$(mirror_backup)
    [ -f /etc/apt/sources.list ] && cp /etc/apt/sources.list "$bak/" 2>/dev/null
    if [ -d /etc/apt/sources.list.d ]; then
        for f in /etc/apt/sources.list.d/*; do [ -f "$f" ] && mv "$f" "$bak/" 2>/dev/null; done
    fi

    if [ "$is_kali" = "1" ]; then
        cat > /etc/apt/sources.list <<EOF
deb $base kali-rolling main contrib non-free non-free-firmware
EOF
    elif [ "$is_ubuntu" = "1" ]; then
        cat > /etc/apt/sources.list <<EOF
deb $base $codename main restricted universe multiverse
deb $base $codename-updates main restricted universe multiverse
deb $base $codename-backports main restricted universe multiverse
deb $sec $codename-security main restricted universe multiverse
EOF
    else
        cat > /etc/apt/sources.list <<EOF
deb $base $codename main contrib non-free non-free-firmware
deb $base $codename-updates main contrib non-free non-free-firmware
deb $base $codename-backports main contrib non-free non-free-firmware
deb $sec $codename-security main contrib non-free non-free-firmware
EOF
    fi
    info "已备份原源文件到 $bak"
    apt-get update -y >/dev/null 2>&1 || warn "apt update 未完成，请手动执行 apt update"
    return 0
}

# Arch / Manjaro（含 Arch Linux ARM）pacman 系
switch_pacman_mirror() {
    local use_cn="$1" host="$2" label="$3"
    local line=""
    local is_arm=0
    case "$RAW_ARCH" in aarch64|armv7l|armv6l) is_arm=1 ;; esac

    if [ "$use_cn" = "1" ]; then
        case "$DISTRO_ID" in
            manjaro)
                if [ "$is_arm" = "1" ]; then line="Server = https://$host/manjaro/arm-stable/\$repo/\$arch"; else line="Server = https://$host/manjaro/stable/\$repo/\$arch"; fi ;;
            *)
                if [ "$is_arm" = "1" ]; then line="Server = https://$host/archlinuxarm/\$arch/\$repo"; else line="Server = https://$host/archlinux/\$repo/os/\$arch"; fi ;;
        esac
    else
        case "$DISTRO_ID" in
            manjaro)
                if [ "$is_arm" = "1" ]; then line="Server = https://manjaro.moson.eu/arm-stable/\$repo/\$arch"; else line="Server = https://mirrors.manjaro.org/stable/\$repo/\$arch"; fi ;;
            *)
                if [ "$is_arm" = "1" ]; then line="Server = http://mirror.archlinuxarm.org/\$arch/\$repo"; else line="Server = https://geo.mirror.pkgbuild.com/\$repo/os/\$arch"; fi ;;
        esac
    fi

    local bak; bak=$(mirror_backup)
    cp /etc/pacman.d/mirrorlist "$bak/" 2>/dev/null
    printf '##\n## 由 system_setup.sh 自动生成（%s）\n##\n%s\n' "$label" "$line" > /etc/pacman.d/mirrorlist
    info "已备份原 mirrorlist 到 $bak"
    pacman -Syy --noconfirm >/dev/null 2>&1 || warn "pacman -Syy 未完成，请手动执行"
    return 0
}

# Alpine apk 系
switch_apk_mirror() {
    local use_cn="$1" host="$2" label="$3"
    local ver=""
    ver=$(sed -n 's/^\([0-9]*\.[0-9]*\).*/\1/p' /etc/alpine-release 2>/dev/null)
    [ -z "$ver" ] && ver=$(printf '%s' "$DISTRO_VERSION" | sed -n 's/^\([0-9]*\.[0-9]*\).*/\1/p')
    [ -z "$ver" ] && { error "无法确定 Alpine 版本"; return 1; }
    local url=""
    if [ "$use_cn" = "1" ]; then url="https://$host/alpine/v$ver"; else url="https://dl-cdn.alpinelinux.org/alpine/v$ver"; fi
    local bak; bak=$(mirror_backup)
    cp /etc/apk/repositories "$bak/" 2>/dev/null
    printf '%s\n%s\n' "$url/main" "$url/community" > /etc/apk/repositories
    info "已备份原 repositories 到 $bak"
    apk update >/dev/null 2>&1 || warn "apk update 未完成，请手动执行"
    return 0
}

# Fedora dnf 系
switch_fedora_mirror() {
    local use_cn="$1" host="$2" label="$3"
    local ver="$DISTRO_VERSION"
    [ -z "$ver" ] && ver=$(rpm -E %fedora 2>/dev/null)
    [ -z "$ver" ] && { error "无法确定 Fedora 版本"; return 1; }
    local base=""
    if [ "$use_cn" = "1" ]; then base="https://$host/fedora"; else base="https://dl.fedoraproject.org/pub/fedora"; fi
    local bak; bak=$(mirror_backup)
    for f in /etc/yum.repos.d/fedora*.repo; do [ -f "$f" ] && cp "$f" "$bak/" 2>/dev/null; done
    cat > /etc/yum.repos.d/fedora-mirrors.repo <<EOF
[fedora]
name=Fedora \$releasever - \$basearch
baseurl=$base/releases/$ver/Everything/\$basearch/os/
enabled=1
gpgcheck=1

[fedora-updates]
name=Fedora \$releasever - \$basearch - Updates
baseurl=$base/updates/$ver/Everything/\$basearch/
enabled=1
gpgcheck=1
EOF
    for f in /etc/yum.repos.d/fedora.repo /etc/yum.repos.d/fedora-updates.repo /etc/yum.repos.d/fedora-modular.repo /etc/yum.repos.d/fedora-updates-modular.repo; do
        [ -f "$f" ] && sed -i 's/^enabled=1/enabled=0/' "$f" 2>/dev/null
    done
    info "已备份原 repo 到 $bak"
    dnf makecache >/dev/null 2>&1 || warn "dnf makecache 未完成，请手动执行"
    return 0
}

# RHEL 系（Rocky / AlmaLinux / CentOS Stream 等）
switch_rhel_mirror() {
    local use_cn="$1" host="$2" label="$3"
    local ver="$DISTRO_VERSION" major="" repo="" base_ver="" official=""
    major=$(printf '%s' "$ver" | sed -n 's/^\([0-9][0-9]*\).*/\1/p')
    case "$DISTRO_ID" in
        rocky)     repo="rocky"; base_ver="$ver"; official="https://dl.rockylinux.org/pub/rocky" ;;
        almalinux) repo="almalinux"; base_ver="$ver"; official="https://repo.almalinux.org/almalinux" ;;
        centos)
            if [ "$major" = "7" ] || [ "$major" = "8" ]; then
                error "CentOS ${major} 已停止维护（EOL），建议重装后再换源；如仍要使用 vault 源请手动配置"
                return 1
            fi
            repo="centos-stream"; base_ver="${major}-stream"; official="https://mirror.stream.centos.org" ;;
        *)
            error "当前 RHEL 系发行版（${DISTRO_NAME}）暂不支持自动换源，请手动配置"
            return 1 ;;
    esac
    [ -z "$base_ver" ] && base_ver="$major"
    local prefix=""
    if [ "$use_cn" = "1" ]; then prefix="https://$host/$repo"; else prefix="$official"; fi
    local bak; bak=$(mirror_backup)
    for f in /etc/yum.repos.d/*.repo; do [ -f "$f" ] && cp "$f" "$bak/" 2>/dev/null; done
    cat > /etc/yum.repos.d/mirrors.repo <<EOF
[baseos]
name=BaseOS
baseurl=$prefix/$base_ver/BaseOS/\$basearch/os/
enabled=1
gpgcheck=1

[appstream]
name=AppStream
baseurl=$prefix/$base_ver/AppStream/\$basearch/os/
enabled=1
gpgcheck=1
EOF
    for f in /etc/yum.repos.d/CentOS-*.repo /etc/yum.repos.d/Rocky-*.repo /etc/yum.repos.d/almalinux-*.repo; do
        [ -f "$f" ] && sed -i 's/^enabled=1/enabled=0/' "$f" 2>/dev/null
    done
    info "已备份原 repo 到 $bak"
    (dnf makecache >/dev/null 2>&1 || yum makecache >/dev/null 2>&1) || warn "缓存更新未完成，请手动执行"
    return 0
}

# Fedora + RHEL 统一入口
switch_dnf_mirror() {
    if [ "$DISTRO_FAMILY" = "fedora" ]; then
        switch_fedora_mirror "$@"
    else
        switch_rhel_mirror "$@"
    fi
}

# openSUSE zypper 系
switch_zypper_mirror() {
    local use_cn="$1" host="$2" label="$3"
    if ! command -v zypper >/dev/null 2>&1; then
        error "未找到 zypper，无法换源"
        return 1
    fi
    local bak; bak=$(mirror_backup)
    for f in /etc/zypp/repos.d/*.repo; do [ -f "$f" ] && cp "$f" "$bak/" 2>/dev/null; done
    if [ "$use_cn" = "1" ]; then
        sed -i "s#https\?://download.opensuse.org/#https://$host/opensuse/#g" /etc/zypp/repos.d/*.repo 2>/dev/null
    else
        for h in mirrors.tuna.tsinghua.edu.cn mirrors.ustc.edu.cn mirrors.aliyun.com mirrors.tencent.com; do
            sed -i "s#https://$h/opensuse/#https://download.opensuse.org/#g" /etc/zypp/repos.d/*.repo 2>/dev/null
        done
    fi
    info "已备份原 repo 到 $bak"
    zypper ref >/dev/null 2>&1 || warn "zypper ref 未完成，请手动执行"
    return 0
}

# 自适应换源主流程
switch_mirror() {
    echo ""
    printf '%b════════════ 自适应换源 ════════════%b\n' "$BLUE" "$NC"
    if [ -z "$REGION_CN" ]; then
        info "正在重新检测服务器地域..."
        detect_region
    fi

    local use_cn=""
    if use_cn_mirror; then use_cn="1"; else use_cn="0"; fi
    case "$USE_CN_MIRROR" in
        0) use_cn="0" ;;
        1) use_cn="1" ;;
    esac

    local MIRROR_HOST="" MIRROR_LABEL=""
    if [ "$use_cn" = "1" ]; then
        info "检测结果：国内服务器，将切换到国内镜像源"
        choose_menu "请选择要使用的国内镜像源" \
            "清华大学 TUNA（推荐，覆盖最全）" \
            "中国科学技术大学 USTC" \
            "阿里云 Aliyun" \
            "腾讯云 Tencent"
        local rc=$?
        case "$rc" in
            0) info "已取消换源。"; return 0 ;;
            1) MIRROR_HOST="mirrors.tuna.tsinghua.edu.cn"; MIRROR_LABEL="清华 TUNA" ;;
            2) MIRROR_HOST="mirrors.ustc.edu.cn"; MIRROR_LABEL="中科大 USTC" ;;
            3) MIRROR_HOST="mirrors.aliyun.com"; MIRROR_LABEL="阿里云" ;;
            4) MIRROR_HOST="mirrors.tencent.com"; MIRROR_LABEL="腾讯云" ;;
        esac
    else
        info "检测结果：国外服务器，将恢复/使用官方源"
        MIRROR_LABEL="官方源"
    fi
    info "目标软件源：${MIRROR_LABEL}"

    case "$DISTRO_FAMILY" in
        debian) switch_apt_mirror "$use_cn" "$MIRROR_HOST" "$MIRROR_LABEL" ;;
        arch)   switch_pacman_mirror "$use_cn" "$MIRROR_HOST" "$MIRROR_LABEL" ;;
        alpine) switch_apk_mirror "$use_cn" "$MIRROR_HOST" "$MIRROR_LABEL" ;;
        fedora|rhel) switch_dnf_mirror "$use_cn" "$MIRROR_HOST" "$MIRROR_LABEL" ;;
        suse)   switch_zypper_mirror "$use_cn" "$MIRROR_HOST" "$MIRROR_LABEL" ;;
        *)
            error "当前发行版（${DISTRO_NAME}）暂不支持自动换源"
            return 1 ;;
    esac
    local ret=$?
    if [ "$ret" -eq 0 ]; then
        ok "软件源已切换到 ${MIRROR_LABEL}"
    fi
    return "$ret"
}

#============================== 主流程 ===============================
main() {
    check_root
    banner

    # ─── 阶段 1：系统检测 ───
    section "阶段 1 / 4" "系统信息检测" "$CYAN"
    detect_system
    spinner_start "地域检测中..."
    detect_region
    spinner_stop "地域检测完成"
    print_system_info

    # 提示地域检测结果（决定后续下载源）
    case "$REGION_CN" in
        1) info "地域检测：国内服务器，后续将优先使用国内镜像源（gitee/清华等）" ;;
        0) info "地域检测：国外服务器，后续将直连 GitHub 等国外源" ;;
        *) warn "地域检测失败，将按默认策略选择下载源" ;;
    esac
    if [ "$USE_CN_MIRROR" -eq 0 ]; then info "已手动强制使用国外源"; fi
    if [ "$USE_CN_MIRROR" -eq 1 ]; then info "已手动强制使用国内源"; fi

    # ─── 阶段 2：主菜单选择 ───
    section "阶段 2 / 4" "功能选择" "$CYAN"
    rc=0
    choose_menu "请选择要执行的功能" \
        "系统重装（下载 reinstall 脚本，清空硬盘重装系统）" \
        "自适应换源（自动识别系统与地域，切换国内/官方软件源）" \
        "安装桌面环境并配置 VNC 远程桌面" \
        "设置中文环境（字体 + zh_CN.UTF-8 + 用户环境变量）" \
        "终端一键美化（zsh + oh-my-zsh + powerlevel10k）" \
        "安装程序（Docker / Telegram / Firefox，按发行版架构自适应）" \
        "实时监控系统信息（CPU/内存/磁盘/网络，每秒刷新）"
    rc=$?
    if [ "$rc" -eq 0 ]; then
        info "已退出，再见！👋"
        exit 0
    fi

    # ─── 阶段 3：执行选定功能 ───
    echo ""
    section "阶段 3 / 4" "执行任务中" "$CYAN"
    case "$rc" in
        1) system_reinstall ;;
        2) switch_mirror ;;
        3) install_desktop ;;
        4) setup_chinese ;;
        5) terminal_beautify ;;
        6) install_program ;;
        7) system_monitor ;;
    esac

    # ─── 阶段 4：收尾 ───
    echo ""
    section "阶段 4 / 4" "执行完毕" "$GREEN"
    ok "全部任务完成 🎉"
}

# main guard：仅当脚本被直接执行时才跑 main；被 source 时只加载函数，方便调试
# shellcheck disable=SC2317
if [ "${0##*/}" = "system_setup.sh" ] || [ "$0" = "./system_setup.sh" ] || [ "$0" = "/workspace/system_setup.sh" ]; then
    main "$@"
fi
