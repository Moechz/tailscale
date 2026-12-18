# PROVENANCE —— 构建溯源与可复现说明

本包是 **Tailscale 官方静态二进制的原样重打包**（repackaging），不修改上游代码，
不做 UPX 加壳，不嵌入任何第三方二进制。

## 1. 上游

| 项 | 值 |
|---|---|
| 项目 | Tailscale（BSD-3-Clause） |
| 版本 | 1.104.5（commit `78838476328d1a97dc05400ad23086a9dbe616da`） |
| 官方分发 | `https://pkgs.tailscale.com/stable/tailscale_1.104.5_<arch>.tgz` |
| 源码 | `https://github.com/tailscale/tailscale/tree/v1.104.5` |
| 上游 Release 说明 | `https://github.com/tailscale/tailscale/releases/tag/v1.104.5` |

> 说明：Tailscale 的 GitHub Release **不附二进制资产**，官方唯一分发渠道是
> `pkgs.tailscale.com`。因此本包直接取官方静态包，并以 sha256 双重钉死
> （见 `config.env` 的 `SHA256_TARBALL_AMD64/ARM64`），构建脚本拒绝任何不匹配的下载。

## 2. 二进制清单（与上游逐字节一致）

| 架构 | 资产 | sha256 |
|---|---|---|
| x86_64 | `tailscale_1.104.5_amd64.tgz` | `720cbbccbfc03d8b55df72afc19e5a72e31b0f65934700aa6fa38074d4ad7bf7` |
| aarch64 | `tailscale_1.104.5_arm64.tgz` | `e900b0e6e25023a1e504b2c237ce2a32ea0535e006f8c1a1097a490886493b6c` |

包内 `/usr/local/tailscale/bin/tailscaled` 与 `bin/tailscale` 直接从上述 tar 包解出，
**未做 strip / 未重编译 / 未加壳**。校验方式：

```bash
# 与上游 tarball 内的文件逐字节比对
tar xzOf tailscale_1.104.5_amd64.tgz tailscale_1.104.5_amd64/tailscaled | sha256sum
sha256sum /usr/local/tailscale/bin/tailscaled
```

## 3. 我们改动了什么（仅打包层）

- 新增 TOS 规范文件：`config.ini`、`tailscale.lang`（23 语）、`images/icons/tailscale.svg`、
  `init.d/tailscale.service`、`nginx/tailscale.conf`、`webui.bz2`（入口页）。
- 自写 systemd 单元，替代上游 `tailscaled.service`：改为**专用非 root 用户 + 最小能力**
  （`AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW`）。1.104.5-5 至 -8 曾启用
  `Restart=on-failure` + `RestartSec=5` 并在主单元以 root `+` 兜底加载 `tun`/创建
  `/dev/net/tun`；1.104.5-9 按平台复审 S05/V1 两项一起移除（见下）。
- 1.104.5-6 起 MagicDNS 默认关闭改为**检测并修复**：`postinst` 每次安装/升级检查
  `/etc/resolv.conf`（含 `/run/systemd/resolve` 链路），出现 `100.100.100.100` 就
  强制 `tailscale set --accept-dns=false` 并重启；新增
  `bin/tailscale-dns-guard.sh` 作为守护进程首次成功启动的兜底（无
  `.defaults-applied` 标记时关闭一次）。
- 1.104.5-7 起（issue #2）：
  - `postinst` 在 `/usr/local/bin` 建 `tailscale` / `tailscaled` 软链（仅在目标
    不存在或指向本包路径时），`postrm` 只删指向本包路径的软链。
  - `postinst` 的 `ts_cli` 固定以 `tailscale` uid 调用（`setpriv` → `runuser` → `su`），
    不依赖 root 的 localapi 写权限。
  - `tailscale-dns-guard.sh` 继续以服务自身 uid 运行，并在首次成功启动时把
    `admin` 组第一个 uid>=1000 的普通账号设为 operator；`TS_OPERATOR_USER`
    可覆盖/关闭。`tailscaled` 没有 `--operator` 命令行参数，operator 是 prefs。
  - 诊断快照增加 socket 权限、`id tailscale`、`/usr/local/bin` 软链状态。
  - 该版把 guard 放在 `tailscale.service` 的 `ExecStartPost`；-8 已拆出（见下）。
- 1.104.5-8 起（issue #3，TOS 7.0.1652「起了又死 / 点启动没反应」）：
  - **guard 独立成 `tailscale-guard.service`**：`Type=oneshot`、`User=tailscale`、
    `After/Wants/BindsTo=tailscale.service`、`RemainAfterExit=yes`、
    `TimeoutStartSec=20`、`WantedBy=multi-user.target tailscale.service`。
    主单元删除 `ExecStartPost`，`TimeoutStartSec=30` 只覆盖 tailscaled 自身启动。
  - guard 脚本改 `#!/bin/bash`、每次 CLI `timeout 5`、调用前检查 socket 存在
    （socket 不在时不再让 CLI 空等 5.07s）。
  - `tailscale.service` / `tailscale-web.service` 均 `StartLimitIntervalSec=0`，
    避免 5 次失败后被 systemd 拒绝后续 start。
  - `postinst` 先 `reset-failed` 再 enable/restart；`prerm/postrm` 同步
    `enable/disable tailscale-guard`；诊断快照增加 `is-failed`、`Result`、
    `NRestarts` 与 guard 的 journal。
- 1.104.5-9 起（aarch64 复审 S05 + V1）：
  - **S05**：`tailscale.service` / `tailscale-web.service` 删除 `Restart=on-failure`
    与 `RestartSec=5`，生命周期交给 App Center。代价是 daemon/web 崩溃后不再自愈，
    需在应用中心重新启用；`StartLimitIntervalSec=0` 与独立 guard 保留。
  - **V1**：主单元删除唯一以 root 执行的 `ExecStartPre=-+...`（TUN 由
    preinst/postinst/tmpfiles 负责）；三个 unit 都把 `User=tailscale` /
    `Group=tailscale` 放到 `[Service]` 段首，`[Unit]` 段不再堆叠长注释，便于
    静态检查直接读到账号声明。`preinst`/`postinst` 的手动安装兜底建号不再用
    `--system`，新账号落普通 UID 区间（≥1000）。
  - 新增随包 `ROOT-PRIVILEGE.md`，列明三处账号声明、无 root 前缀命令、最小能力
    与复核命令。
- 新增 `tailscale-web.service`：以同一用户运行上游 `tailscale web`，仅监听 `127.0.0.1:8088`。
- `preinst/postinst`：幂等建用户（仅手动安装兜底）、创建 TOS 缺失的 `/dev/net/tun`
  设备节点、nginx 校验回滚；
  `postinst` 末尾把服务状态/日志/端口/TUN 及 DNS 诊断快照写入
  `/var/log/tailscale-maint.log`（1.104.5-6 增加 `resolv.conf`、`resolvectl`、
  `tailscale dns status`、默认路由、`tailscale status`）。
- 未修改 `tailscaled` / `tailscale` 二进制的任何行为参数（除命令行 flag 外）。

## 4. 可复现构建

```bash
./build.sh all     # fetch（下载 + sha256 双校验）→ stage → verify → deb
```

构建只需 `bash`、`python3`（tarfile，GNU_FORMAT）、`ar`、`xz`；**不需要 dpkg/docker**。
同版本重复构建产物字节一致（脚本对 tar 成员 uid/gid=0、mtime=0、排序固定）。

## 5. 已知与上游的差异

1. 运行身份：上游默认 root；本包用 `tailscale` 用户 + `CAP_NET_ADMIN/CAP_NET_RAW`。
2. 状态目录：同为 `/var/lib/tailscale`（systemd `StateDirectory=`）。
3. MagicDNS 默认关闭（`accept-dns=false`，D-016/D-022）。TOS 的 systemd-resolved 是
   uplink 模式时，tailscaled 直接改 `/etc/resolv.conf` 会让整机 DNS 失效；本包在
   安装/升级时检测并修复，daemon 首次启动时兜底关闭。随包提供最小 polkit 规则
   （`/etc/polkit-1/rules.d/49-tailscale-resolved.rules`），仅放行 DNS 相关 action；
   用户显式开启 MagicDNS 时仍受 TOS 的 resolved 权限模型约束。
4. 控制台入口：上游 `tailscale web` 默认 `localhost:8088`，本包经 TOS nginx 反代到
   `/tailscale/ui/`，并在 `/tailscale/` 提供入口页。
5. 命令行入口：上游把二进制放在 `/usr/local/tailscale/bin` 时没有 PATH 入口；本包在
   `/usr/local/bin` 建软链，并默认把 `admin` 组管理员设为 localapi operator
   （1.104.5-7，均可通过 `TS_OPERATOR_USER`/手动软链调整）。
