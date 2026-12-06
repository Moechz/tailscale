#!/bin/sh
# tailscale-dns-guard.sh —— 服务首次成功启动时的 MagicDNS 兜底 + operator 默认值
#
# 为什么需要它：postinst 在「首装 daemon 没起来」（issue #1）时无法写 prefs，
# 之后应用中心启动服务、用户登录，上游默认 CorpDNS=true 会让 tailscaled 接管
# /etc/resolv.conf（100.100.100.100），TOS 的 systemd-resolved 又解析不了 MagicDNS
# → 整机 DNS 失效。本脚本由 tailscale.service 的 ExecStartPost **以服务自身身份
# （User=tailscale，uid 与 daemon 相同）** 调用，不经过 sudo/runuser/su，因此
# localapi 的 peer 校验把调用者视为 daemon 同 uid，写 prefs 一定被允许。
#
# 语义：
#   - operator：若 prefs 里还没有 operator，自动选 `admin` 组里第一个 uid>=1000
#     的普通用户（通常就是 TOS 初始管理员）设为 operator，让该用户可以直接
#     `tailscale set ...` 而不依赖 sudo。可用 /usr/local/tailscale/tailscale.env
#     的 TS_OPERATOR_USER 覆盖；设为 none 关闭自动设置。已有 operator 不覆盖。
#   - MagicDNS：无 .defaults-applied 标记 → `set --accept-dns=false`，成功后落标记；
#     有标记 → 不动，尊重用户/升级后的显式选择（postinst 会检测 resolv.conf，
#     被 MagicDNS 接管时才强制修复）。
#   - 任何失败 → 以 0 退出（ExecStartPost 前也有 `-`），不阻断 daemon 启动；
#     标记不落，下次启动再试。
set -u

MARKER=/var/lib/tailscale/.defaults-applied
BIN=/usr/local/tailscale/bin/tailscale
SOCK=/run/tailscale/tailscaled.sock

ts_run() {  # 以当前（服务）uid 调用 CLI
  if command -v timeout >/dev/null 2>&1; then
    timeout 10 "$BIN" --socket="$SOCK" "$@"
  else
    "$BIN" --socket="$SOCK" "$@"
  fi
}

group_members() {  # 输出组内成员（逗号分隔转空格）
  if command -v getent >/dev/null 2>&1; then
    getent group "$1" 2>/dev/null | cut -d: -f4 | tr ',' ' '
  elif [ -r /etc/group ]; then
    awk -F: -v g="$1" '$1==g {print $4}' /etc/group 2>/dev/null | tr ',' ' '
  fi
}

user_shell() {
  if command -v getent >/dev/null 2>&1; then
    getent passwd "$1" 2>/dev/null | cut -d: -f7
  elif [ -r /etc/passwd ]; then
    awk -F: -v u="$1" '$1==u {print $7}' /etc/passwd 2>/dev/null
  fi
}

is_regular_user() {  # uid>=1000 且不是 nologin/false 的本地账号
  local u=$1 uid sh
  [ -n "$u" ] || return 1
  uid=$(id -u "$u" 2>/dev/null) || return 1
  [ "$uid" -ge 1000 ] 2>/dev/null || return 1
  [ "$uid" -lt 65000 ] 2>/dev/null || return 1
  sh=$(user_shell "$u")
  case "$sh" in
    ""|*/nologin|*/false) return 1 ;;
  esac
  return 0
}

detect_operator() {  # 优先 admin 组成员，其次 uid 1000
  local u
  for u in $(group_members admin); do
    if is_regular_user "$u"; then printf '%s' "$u"; return 0; fi
  done
  for u in $(awk -F: '$3==1000 {print $1}' /etc/passwd 2>/dev/null); do
    if is_regular_user "$u"; then printf '%s' "$u"; return 0; fi
  done
  return 1
}

current_operator() {
  local out
  out=$(ts_run debug prefs 2>/dev/null) || return 0
  printf '%s\n' "$out" \
    | sed -n 's/.*"OperatorUser"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    | head -n 1
}

apply_operator() {
  local want cur
  want="${TS_OPERATOR_USER:-}"
  if [ -z "$want" ]; then
    want=$(detect_operator 2>/dev/null) || want=""
  fi
  case "$want" in
    ""|none|no|off|NONE|NO|OFF) return 0 ;;
  esac
  if ! id -u "$want" >/dev/null 2>&1; then
    echo "tailscale-dns-guard: operator user '$want' not found; skip"
    return 0
  fi
  cur=$(current_operator)
  if [ -z "$cur" ]; then
    if ts_run set --operator="$want"; then
      echo "tailscale-dns-guard: operator set to '$want' (non-root CLI access)"
    else
      echo "tailscale-dns-guard: failed to set operator '$want'; continue"
    fi
  elif [ "$cur" != "$want" ]; then
    echo "tailscale-dns-guard: operator already '$cur'; keep it"
  fi
  return 0
}

# operator 默认值：即使 MagicDNS 标记已存在也要补（老版本升级上来没有 operator）
apply_operator

[ -e "$MARKER" ] && exit 0

if ts_run set --accept-dns=false; then
  mkdir -p /var/lib/tailscale 2>/dev/null || true
  : > "$MARKER" 2>/dev/null || true
  echo "tailscale-dns-guard: MagicDNS default applied (accept-dns=false)"
fi

exit 0
