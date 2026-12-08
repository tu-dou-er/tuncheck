#!/usr/bin/env bash
# Argo Tunnel Manager - single-file interactive manager
# No credentials or Tunnel Token are stored in this project.
set -Eeuo pipefail

VERSION="1.0.1"
APP="Argo Tunnel Manager"
CONFIG_DIR="/etc/argo-tunnel-manager"
LOG_DIR="/var/log/argo-tunnel-manager"
LOG_FILE="$LOG_DIR/manager.log"
BACKUP_DIR="/var/backups/argo-tunnel-manager"
MODE="standard"
VERBOSE=0
DRY_RUN=0

STD_IFACE="cbonline"
STD_ADDR="169.254.1.1/32"
STD_ROUTES=("198.41.192.0/24" "198.41.200.0/24")
STD_ARGO_SERVICE="argo"
STD_REDSOCKS_SERVICE="redsocks"
STD_SOCKS_HOST="127.0.0.1"
STD_SOCKS_PORT="1080"
STD_REDSOCKS_PORT="12345"
STD_CHAIN="ARGO_REDSOCKS"

IFACE="$STD_IFACE"
ADDR="$STD_ADDR"
ROUTES=("${STD_ROUTES[@]}")
ARGO_SERVICE="$STD_ARGO_SERVICE"
REDSOCKS_SERVICE="$STD_REDSOCKS_SERVICE"
SOCKS_HOST="$STD_SOCKS_HOST"
SOCKS_PORT="$STD_SOCKS_PORT"
REDSOCKS_PORT="$STD_REDSOCKS_PORT"
CHAIN="$STD_CHAIN"
ARGO_UID=""
ERRORS=0
WARNINGS=0

if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'; C_BLUE=$'\033[1;34m'; C_CYAN=$'\033[1;36m'
  C_GREEN=$'\033[1;32m'; C_YELLOW=$'\033[1;33m'; C_RED=$'\033[1;31m'
  C_DIM=$'\033[2m'
else
  C_RESET=""; C_BLUE=""; C_CYAN=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_DIM=""
fi

log() {
  local line
  line="[$(date '+%F %T')] $*"
  mkdir -p "$LOG_DIR" 2>/dev/null || true
  printf '%s\n' "$line" >> "$LOG_FILE" 2>/dev/null || true
  if (( VERBOSE )); then printf '%s\n' "$line"; fi
}
info() { printf '%sℹ%s %s\n' "$C_CYAN" "$C_RESET" "$*"; log "INFO: $*"; }
ok()   { printf '%s✓%s %s\n' "$C_GREEN" "$C_RESET" "$*"; log "OK: $*"; }
warn() { printf '%s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*"; log "WARN: $*"; ((WARNINGS+=1)); }
fail() { printf '%s✗%s %s\n' "$C_RED" "$C_RESET" "$*"; log "ERROR: $*"; ((ERRORS+=1)); }
line() { printf '%s\n' "────────────────────────────────────────────"; }
pause() { echo; read -r -p "按回车键继续..." _ || true; }

need_root() {
  if (( EUID != 0 )); then
    echo "请使用 root 权限运行：sudo bash argo.sh"
    exit 1
  fi
}

have() { command -v "$1" >/dev/null 2>&1; }

# 首次通过 curl 临时运行时，自动安装为 /usr/local/bin/tc。
# 后续直接输入 tc 启动，不会重复安装。
SELF_URL="https://raw.githubusercontent.com/tu-dou-er/tuncheck/main/argo.sh"
INSTALL_PATH="/usr/local/bin/tc"
install_self() {
  if [[ "${BASH_SOURCE[0]}" == "$INSTALL_PATH" ]]; then
    return 0
  fi

  if ! have curl; then
    warn "未找到 curl，无法自动安装 tc；当前菜单仍可使用"
    return 0
  fi

  local tmp
  tmp="$(mktemp)" || {
    warn "无法创建临时文件，跳过自动安装"
    return 0
  }

  if ! curl -fsSL "$SELF_URL" -o "$tmp"; then
    rm -f "$tmp"
    warn "GitHub 下载失败，当前菜单仍可使用"
    return 0
  fi

  if ! bash -n "$tmp"; then
    rm -f "$tmp"
    fail "下载的脚本未通过 Bash 语法检查，取消自动安装"
    return 0
  fi

  if install -D -m 0755 "$tmp" "$INSTALL_PATH"; then
    ok "已自动安装启动命令：tc"
    info "以后重新登录 VPS，输入 tc 即可启动本工具"
  else
    warn "自动安装 tc 失败；当前菜单仍可使用"
  fi
  rm -f "$tmp"
}

run_cmd() {
  local description="$1"; shift
  if (( VERBOSE )); then
    printf '%s▶%s ' "$C_BLUE" "$C_RESET"; printf '%q ' "$@"; echo
  fi
  log "RUN: $*"
  if (( DRY_RUN )); then
    info "模拟执行：$description"
    return 0
  fi
  if "$@" >>"$LOG_FILE" 2>&1; then
    ok "$description"
    return 0
  else
    fail "$description（详细信息见 $LOG_FILE）"
    return 1
  fi
}

detect_service() {
  local candidate
  for candidate in argo cloudflared cloudflared-tunnel; do
    if systemctl list-unit-files "${candidate}.service" --no-legend 2>/dev/null | grep -q "${candidate}.service"; then
      ARGO_SERVICE="$candidate"; return 0
    fi
  done
  return 1
}

detect_profile() {
  if [[ "$MODE" == "standard" ]]; then
    IFACE="$STD_IFACE"; ADDR="$STD_ADDR"; ROUTES=("${STD_ROUTES[@]}")
    ARGO_SERVICE="$STD_ARGO_SERVICE"; REDSOCKS_SERVICE="$STD_REDSOCKS_SERVICE"
    SOCKS_HOST="$STD_SOCKS_HOST"; SOCKS_PORT="$STD_SOCKS_PORT"
    REDSOCKS_PORT="$STD_REDSOCKS_PORT"; CHAIN="$STD_CHAIN"
    return
  fi

  detect_service || true
  if ip link show "$IFACE" >/dev/null 2>&1; then
    :
  else
    local dummy
    dummy="$(ip -o link show type dummy 2>/dev/null | awk -F': ' 'NR==1{print $2}' | cut -d@ -f1)"
    [[ -n "$dummy" ]] && IFACE="$dummy"
  fi

  if [[ -r "$CONFIG_DIR/general.conf" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_DIR/general.conf"
    ARGO_SERVICE="${ARGO_SERVICE:-$STD_ARGO_SERVICE}"
    REDSOCKS_SERVICE="${REDSOCKS_SERVICE:-$STD_REDSOCKS_SERVICE}"
    IFACE="${ARGO_IFACE:-$IFACE}"
    ADDR="${ARGO_ADDR:-$ADDR}"
    if [[ -n "${ARGO_ROUTES:-}" ]]; then read -r -a ROUTES <<< "$ARGO_ROUTES"; fi
    CHAIN="${ARGO_CHAIN:-$CHAIN}"
    REDSOCKS_PORT="${ARGO_REDSOCKS_PORT:-$REDSOCKS_PORT}"
    SOCKS_HOST="${SOCKS_HOST:-$SOCKS_HOST}"
    SOCKS_PORT="${SOCKS_PORT:-$SOCKS_PORT}"
  fi
}

get_argo_uid() {
  local unit_user
  unit_user="$(systemctl show "$ARGO_SERVICE.service" -p User --value 2>/dev/null || true)"
  if [[ -z "$unit_user" ]]; then unit_user="root"; fi
  if [[ "$unit_user" == "root" ]]; then ARGO_UID="0"
  elif id "$unit_user" >/dev/null 2>&1; then ARGO_UID="$(id -u "$unit_user")"
  else ARGO_UID=""; fi
}

header() {
  clear 2>/dev/null || true
  echo
  printf '%s╔══════════════════════════════════════════╗%s\n' "$C_BLUE" "$C_RESET"
  printf '%s║          %s  v%s             ║%s\n' "$C_BLUE" "$APP" "$VERSION" "$C_RESET"
  printf '%s╚══════════════════════════════════════════╝%s\n' "$C_BLUE" "$C_RESET"
  echo
}

status_line() {
  local label="$1" state="$2" detail="${3:-}"
  case "$state" in
    ok) printf '  %s[正常]%s  %s' "$C_GREEN" "$C_RESET" "$label" ;;
    warn) printf '  %s[注意]%s  %s' "$C_YELLOW" "$C_RESET" "$label" ;;
    fail) printf '  %s[异常]%s  %s' "$C_RED" "$C_RESET" "$label" ;;
    *) printf '  [信息]  %s' "$label" ;;
  esac
  [[ -n "$detail" ]] && printf '：%s' "$detail"
  echo
}

check_system() {
  echo; echo "【系统与组件检测】"; line
  if [[ -r /etc/os-release ]]; then . /etc/os-release; status_line "系统版本" ok "${PRETTY_NAME:-Linux}"; else status_line "系统版本" warn "无法识别"; fi
  if have ip; then status_line "iproute2" ok "$(ip -V 2>/dev/null | head -1)"; else status_line "iproute2" fail "未安装"; fi
  if have iptables; then status_line "iptables" ok "$(iptables --version 2>/dev/null)"; else status_line "iptables" fail "未安装"; fi
  if have systemctl; then status_line "systemd" ok "可用"; else status_line "systemd" fail "不可用"; fi
  if systemctl is-active --quiet "$ARGO_SERVICE.service"; then status_line "Argo 服务" ok "$ARGO_SERVICE.service 正在运行"; else status_line "Argo 服务" fail "$ARGO_SERVICE.service 未运行"; fi
  if systemctl is-active --quiet "$REDSOCKS_SERVICE.service"; then status_line "redsocks 服务" ok "$REDSOCKS_SERVICE.service 正在运行"; else status_line "redsocks 服务" warn "$REDSOCKS_SERVICE.service 未运行"; fi
  if systemctl is-active --quiet sing-box.service; then status_line "sing-box 服务" ok "正在运行"; else status_line "sing-box 服务" warn "未运行或服务名不同"; fi
  get_argo_uid
  if [[ -n "$ARGO_UID" ]]; then status_line "Argo 运行 UID" ok "$ARGO_UID"; else status_line "Argo 运行 UID" fail "无法识别服务运行用户"; fi

  if ip link show "$IFACE" >/dev/null 2>&1; then
    status_line "虚拟网卡 $IFACE" ok "存在"
  else
    status_line "虚拟网卡 $IFACE" fail "不存在"
  fi
  if ip -o addr show dev "$IFACE" 2>/dev/null | grep -Fq "$ADDR"; then
    status_line "网卡地址" ok "$ADDR"
  else
    status_line "网卡地址" fail "$ADDR 未配置"
  fi

  local route
  for route in "${ROUTES[@]}"; do
    if ip route show "$route" 2>/dev/null | grep -q "dev $IFACE"; then
      status_line "路由 $route" ok "经 $IFACE"
    else
      status_line "路由 $route" fail "缺失或接口不正确"
    fi
  done

  if [[ -n "$ARGO_UID" ]] && iptables -t nat -C OUTPUT -p tcp -m owner --uid-owner "$ARGO_UID" -j "$CHAIN" >/dev/null 2>&1; then
    status_line "iptables OUTPUT 转发规则" ok "UID $ARGO_UID → $CHAIN"
  else
    status_line "iptables OUTPUT 转发规则" fail "未找到匹配规则"
  fi
  if iptables -t nat -S "$CHAIN" >/dev/null 2>&1; then
    status_line "iptables 链 $CHAIN" ok "存在"
  else
    status_line "iptables 链 $CHAIN" fail "不存在"
  fi

  if have curl; then
    if curl -fsSI --connect-timeout 5 --max-time 12 --socks5-hostname "$SOCKS_HOST:$SOCKS_PORT" https://www.cloudflare.com >/dev/null 2>&1; then
      status_line "SOCKS5 出口测试" ok "$SOCKS_HOST:$SOCKS_PORT 可访问 Cloudflare"
    else
      status_line "SOCKS5 出口测试" fail "$SOCKS_HOST:$SOCKS_PORT 连接失败"
    fi
  else
    status_line "SOCKS5 出口测试" warn "未安装 curl，跳过"
  fi

  if journalctl -u "$ARGO_SERVICE.service" --since "-10 min" --no-pager 2>/dev/null | grep -q "Registered tunnel connection"; then
    status_line "Argo 隧道连接" ok "最近 10 分钟有已注册连接"
  else
    status_line "Argo 隧道连接" warn "最近 10 分钟未发现注册记录；服务运行不代表隧道已连通"
  fi
  echo
  printf '检测结束：%s 项异常，%s 项提醒。\n' "$ERRORS" "$WARNINGS"
}

backup_file() {
  local file="$1"
  [[ -e "$file" ]] || return 0
  local backup_dir="$BACKUP_DIR/$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup_dir"
  cp -a "$file" "$backup_dir/" 2>/dev/null || true
}

apply_network() {
  echo; echo "【网络配置修复】"; line
  if ! have ip || ! have iptables; then
    fail "缺少 ip 或 iptables，无法修复"
    return 1
  fi
  get_argo_uid
  if [[ -z "$ARGO_UID" ]]; then
    fail "无法识别 $ARGO_SERVICE.service 的运行 UID，停止修改"
    return 1
  fi
  if ! ip link show "$IFACE" >/dev/null 2>&1; then
    run_cmd "创建 dummy 网卡 $IFACE" ip link add "$IFACE" type dummy || return 1
  fi
  run_cmd "启用网卡 $IFACE" ip link set "$IFACE" up || return 1
  run_cmd "配置网卡地址 $ADDR" ip addr replace "$ADDR" dev "$IFACE" || return 1

  local route
  for route in "${ROUTES[@]}"; do
    run_cmd "恢复路由 $route" ip route replace "$route" dev "$IFACE" || return 1
  done

  if ! iptables -t nat -S "$CHAIN" >/dev/null 2>&1; then
    run_cmd "创建 NAT 链 $CHAIN" iptables -t nat -N "$CHAIN" || return 1
  fi
  iptables -t nat -F "$CHAIN" >>"$LOG_FILE" 2>&1 || return 1
  run_cmd "设置回环地址豁免" iptables -t nat -A "$CHAIN" -d 127.0.0.0/8 -j RETURN || return 1
  run_cmd "设置 TCP 重定向到 redsocks" iptables -t nat -A "$CHAIN" -p tcp -j REDIRECT --to-ports "$REDSOCKS_PORT" || return 1

  if ! iptables -t nat -C OUTPUT -p tcp -m owner --uid-owner "$ARGO_UID" -j "$CHAIN" >/dev/null 2>&1; then
    run_cmd "添加 Argo UID 转发规则" iptables -t nat -I OUTPUT 1 -p tcp -m owner --uid-owner "$ARGO_UID" -j "$CHAIN" || return 1
  else
    ok "Argo UID 转发规则已存在，无需重复添加"
  fi
}

install_persistence() {
  echo; echo "【设置开机自动恢复】"; line
  local setup="/usr/local/sbin/argo-network-setup"
  local unit="/etc/systemd/system/argo-network-setup.service"
  local dropin="/etc/systemd/system/${ARGO_SERVICE}.service.d/manager.conf"
  local envfile="/etc/default/argo-network-setup"

  backup_file "$setup"; backup_file "$unit"; backup_file "$dropin"; backup_file "$envfile"
  mkdir -p "$(dirname "$setup")" "$(dirname "$dropin")" "$CONFIG_DIR"

  {
    printf 'ARGO_IFACE=%q\n' "$IFACE"
    printf 'ARGO_ADDR=%q\n' "$ADDR"
    printf 'ARGO_ROUTES=%q\n' "${ROUTES[*]}"
    printf 'ARGO_CHAIN=%q\n' "$CHAIN"
    printf 'ARGO_REDSOCKS_PORT=%q\n' "$REDSOCKS_PORT"
    printf 'ARGO_SERVICE=%q\n' "$ARGO_SERVICE"
  } > "$envfile"
  chmod 0600 "$envfile"

  cat > "$setup" <<'SETUP'
#!/usr/bin/env bash
set -Eeuo pipefail
IFACE="${ARGO_IFACE:-cbonline}"
ADDR="${ARGO_ADDR:-169.254.1.1/32}"
ROUTES="${ARGO_ROUTES:-198.41.192.0/24 198.41.200.0/24}"
CHAIN="${ARGO_CHAIN:-ARGO_REDSOCKS}"
REDIRECT_PORT="${ARGO_REDSOCKS_PORT:-12345}"
SERVICE="${ARGO_SERVICE:-argo}"
USER_NAME="$(systemctl show "$SERVICE.service" -p User --value 2>/dev/null || true)"
[[ -n "$USER_NAME" ]] || USER_NAME=root
if [[ "$USER_NAME" == root ]]; then UID_NUM=0; else UID_NUM="$(id -u "$USER_NAME")"; fi
command -v ip >/dev/null
command -v iptables >/dev/null
ip link show "$IFACE" >/dev/null 2>&1 || ip link add "$IFACE" type dummy
ip link set "$IFACE" up
ip addr replace "$ADDR" dev "$IFACE"
for r in $ROUTES; do ip route replace "$r" dev "$IFACE"; done
iptables -t nat -N "$CHAIN" 2>/dev/null || true
iptables -t nat -F "$CHAIN"
iptables -t nat -A "$CHAIN" -d 127.0.0.0/8 -j RETURN
iptables -t nat -A "$CHAIN" -p tcp -j REDIRECT --to-ports "$REDIRECT_PORT"
iptables -t nat -C OUTPUT -p tcp -m owner --uid-owner "$UID_NUM" -j "$CHAIN" 2>/dev/null || \
  iptables -t nat -I OUTPUT 1 -p tcp -m owner --uid-owner "$UID_NUM" -j "$CHAIN"
SETUP
  chmod 0755 "$setup"

  cat > "$unit" <<UNIT
[Unit]
Description=Argo Tunnel Network Setup
Wants=network-online.target
After=network-online.target
Before=${ARGO_SERVICE}.service

[Service]
Type=oneshot
EnvironmentFile=-/etc/default/argo-network-setup
ExecStart=/usr/local/sbin/argo-network-setup
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNIT

  cat > "$dropin" <<'DROPIN'
[Unit]
Requires=argo-network-setup.service
After=argo-network-setup.service
DROPIN

  if run_cmd "重新加载 systemd 配置" systemctl daemon-reload &&
     run_cmd "启用网络自动恢复服务" systemctl enable argo-network-setup.service; then
    ok "开机自动恢复已配置"
  else
    return 1
  fi
}

repair_all() {
  echo; echo "【一键修复】"; line
  echo "将修复本工具管理的虚拟网卡、Cloudflare 路由和专用 NAT 链。"
  echo "不会修改 sing-box 配置，也不会读取或上传 Tunnel Token。"
  read -r -p "确认继续？[y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]] || { info "已取消"; return; }

  apply_network || { fail "网络修复未完成"; return 1; }

  if systemctl list-unit-files "${ARGO_SERVICE}.service" --no-legend 2>/dev/null | grep -q "${ARGO_SERVICE}.service"; then
    install_persistence || warn "开机自动恢复配置可能未完成"
    if ! systemctl is-active --quiet "$ARGO_SERVICE.service"; then
      run_cmd "启动 Argo 服务" systemctl start "$ARGO_SERVICE.service" || true
    else
      info "Argo 服务当前正在运行，不主动重启，避免中断现有连接"
    fi
  else
    warn "未找到 Argo systemd 服务，已完成网络部分修复"
  fi

  echo
  info "修复步骤已执行，正在复检..."
  ERRORS=0; WARNINGS=0
  check_system
}

show_tunnel() {
  echo; echo "【Argo 隧道状态】"; line
  systemctl status "$ARGO_SERVICE.service" --no-pager -l 2>&1 \
    | sed -E 's/(--token[ =])[A-Za-z0-9._-]+/\1[已隐藏]/g' || true
  echo; echo "最近连接记录："
  journalctl -u "$ARGO_SERVICE.service" --since "-30 min" --no-pager 2>/dev/null \
    | grep -E "Registered tunnel connection|Connection .*registered|ERR|error" \
    | sed -E 's/(--token[ =])[A-Za-z0-9._-]+/\1[已隐藏]/g' | tail -n 25 || true
}

show_network() {
  echo; echo "【网络与代理状态】"; line
  echo "网卡："; ip -brief addr show "$IFACE" 2>/dev/null || true
  echo; echo "相关路由："
  local route
  for route in "${ROUTES[@]}"; do ip route show "$route" 2>/dev/null || true; done
  echo; echo "代理服务："
  systemctl is-active "$REDSOCKS_SERVICE.service" 2>/dev/null || true
  systemctl is-active sing-box.service 2>/dev/null || true
  echo; echo "NAT 规则计数："
  iptables -t nat -L OUTPUT -n -v --line-numbers 2>/dev/null | head -n 12 || true
  iptables -t nat -L "$CHAIN" -n -v --line-numbers 2>/dev/null || true
  echo; echo "SOCKS5 测试："
  if have curl; then
    curl -I -sS --connect-timeout 5 --max-time 12 --socks5-hostname "$SOCKS_HOST:$SOCKS_PORT" https://www.cloudflare.com 2>&1 | head -n 5 || true
  else
    echo "curl 未安装"
  fi
}

mode_menu() {
  while true; do
    header
    echo "请选择运行模式："; echo
    echo "  1. 标准版（当前 Ubuntu 24.04 配置）"
    echo "  2. 通用版（自动识别 Linux 环境）"
    echo "  0. 退出"
    echo
    read -r -p "请输入选项 [0-2]：" choice || exit 0
    case "$choice" in
      1) MODE="standard"; detect_profile; main_menu; return ;;
      2) MODE="general"; detect_profile; main_menu; return ;;
      0) exit 0 ;;
      *) warn "无效选项"; sleep 1 ;;
    esac
  done
}

main_menu() {
  while true; do
    header
    if [[ "$MODE" == "standard" ]]; then
      printf '当前模式：%s标准版%s\n' "$C_GREEN" "$C_RESET"
    else
      printf '当前模式：%s通用版%s\n' "$C_CYAN" "$C_RESET"
    fi
    printf 'Argo 服务：%s    网卡：%s\n' "$ARGO_SERVICE" "$IFACE"
    printf '详细代码输出：%s\n' "$([[ $VERBOSE == 1 ]] && echo 开启 || echo 关闭)"
    line
    echo "  1. 环境检测"
    echo "  2. 一键修复"
    echo "  3. 查看隧道连接状态"
    echo "  4. 查看网络及代理状态"
    echo "  5. 查看运行日志"
    echo "  6. 切换详细代码显示（默认关闭）"
    echo "  7. 返回模式选择"
    echo "  0. 退出"
    echo
    read -r -p "请输入选项 [0-7]：" choice || exit 0
    case "$choice" in
      1) ERRORS=0; WARNINGS=0; check_system; pause ;;
      2) repair_all; pause ;;
      3) show_tunnel; pause ;;
      4) show_network; pause ;;
      5) echo; tail -n 100 "$LOG_FILE" 2>/dev/null || echo "暂无日志"; pause ;;
      6) ((VERBOSE)) && VERBOSE=0 || VERBOSE=1; info "详细输出已切换"; sleep 1 ;;
      7) mode_menu; return ;;
      0) exit 0 ;;
      *) warn "无效选项"; sleep 1 ;;
    esac
  done
}

main() {
  need_root
  install_self
  mkdir -p "$LOG_DIR" "$CONFIG_DIR"
  if [[ "${1:-}" == "--check" ]]; then MODE="${2:-standard}"; detect_profile; ERRORS=0; WARNINGS=0; check_system; exit 0; fi
  if [[ "${1:-}" == "--repair" ]]; then MODE="${2:-standard}"; detect_profile; repair_all; exit $?; fi
  mode_menu
}

main "$@"
