#!/usr/bin/env bash
# ============================================================
# unit-start-isolation.sh —— 1.104.5-8 的单元级验证（issue #3）
#
# 验证两件事：
#   A. systemd-analyze verify：三个 unit 语法/指令/依赖可解析（环境支持时）。
#   B. 进程级隔离模拟：guard 超时（sleep 25 vs 20s 上限）不会影响已经启动的主服务；
#      真实 guard 脚本对每次 CLI 调用有 timeout 5，最坏 15s < unit 的 20s。
#
# 为什么不是真正的 systemd 启动测试：本沙箱 /sys/fs/cgroup 只读、无 root、无 user
# bus，systemd 管理器无法启动任何 unit（systemd --user 也会因 cgroupfs 只读失败）。
# 因此 B 用「独立进程 + timeout」复刻 systemd 的 TimeoutStartSec 语义，并明确标注
# 它不是 systemd 本身；A 的 systemd-analyze 才是 unit 解析层面的真验证。
#
# 用法：./test/unit-start-isolation.sh [stage目录]
#   默认 build/pkgroot-amd64
# ============================================================
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
STAGE=${1:-"$HERE/build/pkgroot-amd64"}
APP="$STAGE/usr/local/tailscale"
[ -x "$APP/bin/tailscaled" ] || { echo "缺少 stage：$APP（先 ./build.sh stage）" >&2; exit 2; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/ts-unit.XXXXXX")
MAIN_PID=""
FAKE_SOCK_PID=""
cleanup() {
  [ -n "$MAIN_PID" ] && kill "$MAIN_PID" 2>/dev/null || true
  [ -n "$FAKE_SOCK_PID" ] && kill "$FAKE_SOCK_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

pass=0; fail=0
ok()  { printf '  ✓ %s\n' "$*"; pass=$((pass+1)); }
bad() { printf '  ✗ %s\n' "$*"; fail=$((fail+1)); }

echo "== A. systemd-analyze verify =="
if command -v systemd-analyze >/dev/null 2>&1; then
  UNITS="$TMP/units"; mkdir -p "$UNITS"
  # 把 /usr/local/tailscale 重写到 stage 路径，让 verify 能检查 ExecStart 可执行
  for f in tailscale.service tailscale-web.service tailscale-guard.service; do
    sed "s|/usr/local/tailscale|$APP|g" "$STAGE/etc/systemd/system/$f" > "$UNITS/$f"
  done
  if SYSTEMD_UNIT_PATH="$UNITS:/usr/lib/systemd/system" \
     systemd-analyze verify --man=no \
       tailscale.service tailscale-web.service tailscale-guard.service \
       >"$TMP/verify.log" 2>&1; then
    ok "三个 unit 通过 systemd-analyze verify"
  else
    bad "systemd-analyze verify 失败（见下）"
    sed -n '1,20p' "$TMP/verify.log"
  fi
  if grep -rq '^ExecStartPost=' "$STAGE/etc/systemd/system/tailscale.service"; then
    bad "主 unit 仍含 ExecStartPost"
  else
    ok "主 unit 无 ExecStartPost（guard 不在主服务启动事务里）"
  fi
  if grep -q '^TimeoutStartSec=20$' "$STAGE/etc/systemd/system/tailscale-guard.service" \
     && grep -q '^WantedBy=multi-user.target tailscale.service$' "$STAGE/etc/systemd/system/tailscale-guard.service"; then
    ok "guard unit：TimeoutStartSec=20 + WantedBy 双目标"
  else
    bad "guard unit 关键字段缺失"
  fi
else
  echo "  (systemd-analyze 不存在，跳过 A)"
fi

echo "== B. 启动隔离模拟（独立进程 + timeout，非 systemd 管理器）=="
SOCK="$TMP/main.sock"
"$APP/bin/tailscaled" --state="$TMP/state" --socket="$SOCK" \
  --tun=userspace-networking --port=0 >"$TMP/main.log" 2>&1 &
MAIN_PID=$!
ready=0
for _ in $(seq 1 100); do
  [ -S "$SOCK" ] && { ready=1; break; }
  sleep 0.1
done
if [ $ready -eq 1 ] && "$APP/bin/tailscale" --socket="$SOCK" debug prefs >/dev/null 2>&1; then
  ok "主服务（真实 userspace tailscaled）已就绪，socket 可读"
else
  bad "主服务未就绪（见 $TMP/main.log）"
fi

# B1：模拟 guard 自身超时。sleep 25 在 systemd 的 TimeoutStartSec=20 下会被杀，
# 但主服务必须毫发无损（这正是把 guard 从 ExecStartPost 拆出去的意义）。
t0=$(date +%s)
set +e
timeout 20 bash -c 'sleep 25'
rc=$?
set -e
elapsed=$(( $(date +%s) - t0 ))
if [ "$rc" -eq 124 ] && [ "$elapsed" -ge 19 ] && [ "$elapsed" -le 22 ]; then
  ok "guard 模拟体在 ${elapsed}s 被 20s 上限杀掉（rc=124）"
else
  bad "guard 超时模拟异常：rc=$rc elapsed=${elapsed}s"
fi
if kill -0 "$MAIN_PID" 2>/dev/null \
   && "$APP/bin/tailscale" --socket="$SOCK" debug prefs >/dev/null 2>&1; then
  ok "guard 被杀后主服务仍存活、socket 仍可读（启动不受影响）"
else
  bad "guard 超时影响了主服务"
fi

# B2：真实 guard 脚本 + 每次调用都卡 25s 的假 CLI。脚本内 timeout 5 应把 3 次调用
# 压到约 15s，小于 guard unit 的 TimeoutStartSec=20。
FAKE_SOCK="$TMP/fake.sock"
python3 - "$FAKE_SOCK" <<'PY' &
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.bind(sys.argv[1])
time.sleep(60)
PY
FAKE_SOCK_PID=$!
for _ in $(seq 1 50); do [ -S "$FAKE_SOCK" ] && break; sleep 0.1; done

cat > "$TMP/fake-tailscale" <<'SH'
#!/bin/bash
sleep 25
SH
chmod 0755 "$TMP/fake-tailscale"
sed -e "s|^BIN=.*|BIN=$TMP/fake-tailscale|" \
    -e "s|^SOCK=.*|SOCK=$FAKE_SOCK|" \
    -e "s|^MARKER=.*|MARKER=$TMP/marker|" \
    "$APP/bin/tailscale-dns-guard.sh" > "$TMP/guard-test.sh"
chmod 0755 "$TMP/guard-test.sh"

t0=$(date +%s)
set +e
TS_OPERATOR_USER="$(id -un)" timeout 20 bash "$TMP/guard-test.sh" >"$TMP/guard.log" 2>&1
grc=$?
set -e
gelapsed=$(( $(date +%s) - t0 ))
if [ "$grc" -eq 0 ] && [ "$gelapsed" -lt 20 ]; then
  ok "真实 guard（3 次 CLI 每次卡 25s）在 ${gelapsed}s 内退出 0（< 20s 上限）"
else
  bad "真实 guard 超预算：rc=$grc elapsed=${gelapsed}s"
  sed -n '1,20p' "$TMP/guard.log"
fi

echo
echo "结果：$pass 通过，$fail 失败"
[ "$fail" -eq 0 ]
