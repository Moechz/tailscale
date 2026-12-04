#!/bin/sh
# tailscale-dns-guard.sh —— 首次成功启动时把 MagicDNS 默认关闭（D-016 / D-022）
#
# 为什么需要它：postinst 在「首装 daemon 没起来」（issue #1）时无法写 prefs，
# 之后应用中心启动服务、用户登录，上游默认 CorpDNS=true 会让 tailscaled 接管
# /etc/resolv.conf（100.100.100.100），TOS 的 systemd-resolved 又解析不了 MagicDNS
# → 整机 DNS 失效。本脚本由 tailscale.service 的 ExecStartPost 以 tailscale 用户
# 调用，只在「从未成功应用过默认值」（无 .defaults-applied 标记）时执行一次。
#
# 语义：
#   - 无标记  → tailscale set --accept-dns=false，成功后落标记；
#   - 有标记  → 直接退出，尊重用户在控制台里的显式选择（升级时 postinst 会检测
#               resolv.conf 是否被 MagicDNS 接管，接管才强制修复）；
#   - 任何失败 → 以 0 退出（ExecStartPost 前也有 `-`），不阻断 daemon 启动；
#               标记不落，下次启动再试。
set -u

MARKER=/var/lib/tailscale/.defaults-applied
BIN=/usr/local/tailscale/bin/tailscale
SOCK=/run/tailscale/tailscaled.sock

[ -e "$MARKER" ] && exit 0

if command -v timeout >/dev/null 2>&1; then
  timeout 10 "$BIN" --socket="$SOCK" set --accept-dns=false || exit 0
else
  "$BIN" --socket="$SOCK" set --accept-dns=false || exit 0
fi

mkdir -p /var/lib/tailscale 2>/dev/null || true
: > "$MARKER" 2>/dev/null || true
echo "tailscale-dns-guard: MagicDNS default applied (accept-dns=false)"
exit 0
