# 非 root 运行声明（V1 复审，1.104.5-9）

本包的所有 systemd 服务都以**专用非 root 用户 `tailscale`** 运行，不存在以 root
身份启动的服务进程。本文件供审核方静态核对，内容与包内实际 unit 一致。

## 1. 账号声明（三处一致）

| 位置 | 值 |
|---|---|
| `config.ini` | `"user": "tailscale"` |
| `init.d/tailscale.service` | `User=tailscale` / `Group=tailscale` |
| `/etc/systemd/system/tailscale.service` | `User=tailscale` / `Group=tailscale` |
| `/etc/systemd/system/tailscale-web.service` | `User=tailscale` / `Group=tailscale` |
| `/etc/systemd/system/tailscale-guard.service` | `User=tailscale` / `Group=tailscale` |

- 平台安装时自动创建 `<appid>` 对应的非 root 账号；本包的 `preinst`/`postinst`
  只做手动 dpkg/apt 安装路径的幂等兜底，且**仅在账号不存在时**创建，不迁移、
  不修改平台已建账号。
- 1.104.5-9 起兜底建号不再使用 `--system`，让新账号落普通 UID 区间（TOS 审核要求
  UID ≥ 1000）；既有安装的账号 UID 保持不动。
- unit 内 `User=tailscale` / `Group=tailscale` 紧接 `[Service]` 段开头，任何按行/
  按段读取 service 文件的检查都能直接看到；不存在 `User=root`。

## 2. unit 内没有任何 root 执行入口

- 主单元、web 单元、guard 单元均无 `User=root`、无 `ExecStartPre=+`、无
  `ExecStartPost=+`、无 `ExecStopPost=+`（systemd 的 `+` 前缀表示以 root 执行）。
- 1.104.5-9（V1 复审）**删除了**原来主单元的
  `ExecStartPre=-+/bin/sh -c '... modprobe tun ... mknod /dev/net/tun ...'`。
  `/dev/net/tun` 与 tun 模块的创建已由 `preinst`、`postinst` 和
  `/etc/tmpfiles.d/tailscale.conf` 负责；这些是安装期/开机 tmpfiles 的一次性动作，
  不是常驻服务进程。
- 主服务 `tailscaled`、web 控制台 `tailscale web`、guard 脚本
  `tailscale-dns-guard.sh` 以及停止清理 `tailscaled --cleanup` 全部以
  `User=tailscale` 执行。

## 3. 最小权限面

| 项 | 值 | 说明 |
|---|---|---|
| `AmbientCapabilities` | `CAP_NET_ADMIN CAP_NET_RAW` | tailscaled 建 TUN、写路由表/neighbor、创建 AF_PACKET socket 所需的最小能力 |
| `CapabilityBoundingSet` | `CAP_NET_ADMIN CAP_NET_RAW` | 仅保留上述两项，不含 `CAP_SYS_ADMIN`、`CAP_SYS_MODULE`、`CAP_DAC_OVERRIDE` 等 |
| `NoNewPrivileges` | `true` | 禁止通过 setuid/fscaps 提权 |
| `ProtectSystem` | `strict` | `/usr`、`/boot`、`/etc` 只读 |
| `ProtectHome` | `true` | 隐藏 `/home` |
| `PrivateTmp` | `true` | 独立 `/tmp` |
| `ReadWritePaths` | `/var/lib/tailscale`、`/run/tailscale` | 仅状态与运行时目录 |
| `LimitNOFILE` | `65536` | 文件描述符上限 |

`CAP_NET_ADMIN`/`CAP_NET_RAW` 属于平台 V2（特权能力）事项，按平台 V2.4 规则不再
需要豁免；本包不申请 V1 root 豁免，因为服务并不以 root 运行。

## 4. 可复核命令

```bash
# 三个 unit 的 User/Group
grep -H '^\(User\|Group\)=' /etc/systemd/system/tailscale*.service

# 服务实际 uid
systemctl show tailscale -p User -p Group -p MainPID
ps -o uid=,gid=,comm= -p "$(systemctl show -p MainPID --value tailscale)"

# 无 root `+` 前缀命令
grep -nE '^Exec(Start|StartPre|StartPost|StopPost)=.*\+' \
  /etc/systemd/system/tailscale*.service || echo "no root-prefixed commands"

# 有效能力
systemctl show tailscale -p AmbientCapabilities -p CapabilityBoundingSet -p NoNewPrivileges
```

## 5. 1.104.5-8 复审说明

1.104.5-8 的两个 `tailscale.service`（`init.d/` 与 `/etc/systemd/system/`）在提交时
已经包含 `User=tailscale` / `Group=tailscale`；本次复审的静态检查没有读到该声明。
1.104.5-9 为避免再次误判，除保留 `User=`/`Group=` 外，还把声明移到 `[Service]`
段首、移除了 unit 内唯一以 root 执行的 `+` 前缀 `ExecStartPre`，并随包提供本文件。
