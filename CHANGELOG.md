# Changelog

## 1.104.5-7 — 2026-12-07

issue #2 暴露的两个可用性缺陷：

- **PATH 入口**：`postinst` 新增 `/usr/local/bin/tailscale`、`/usr/local/bin/tailscaled`
  软链（指向 `/usr/local/tailscale/bin/*`），解决 `sudo tailscale ...` 报
  `sudo: tailscale: command not found`。只在目标不存在、或目标本来是指向本包路径的
  符号链接时创建/更新；用户自建的同名文件/链接不覆盖。`postrm` 在 remove/purge 时
  只删除指向本包路径的软链，升级不删。
- **`checkprefs access denied` 根因与兜底**：
  - 上游 v1.104.5 的 localapi 权限模型（`ipn/ipnauth/ipnauth.go:IsReadonlyConn`）：
    uid 0、与 daemon 同 uid、或 operator 可写，其它本机用户只读。root 在 peercred
    正常时是被允许的——在本机真实 daemon 上实测：root 执行 `set` 通过权限检查
    （返回业务校验错误），普通用户返回 `checkprefs access denied`。
  - issue 里的 CLI 提示 `Use 'sudo tailscale ...'` 只在 `os.Getuid() != 0` 时打印
    （`cmd/tailscale/cli/cli.go`）。这说明那次 `sudo` 实际没有把 CLI 提权到 root；
    某些 TOS 终端/`sudo` 配置会这样。因此只修 PATH 不够，还要给管理员一个不依赖
    sudo 的写路径。
  - `tailscaled` **没有** `--operator` 命令行参数；operator 是 prefs。改由
    `tailscale-dns-guard.sh`（systemd `User=tailscale`，与服务同 uid，脚本内没有
    `sudo`/`runuser`/`su`）在首次成功启动时把 `admin` 组第一个 uid>=1000 的普通
    账号设为 operator；可用 `/usr/local/tailscale/tailscale.env` 的
    `TS_OPERATOR_USER` 覆盖，设为 `none` 关闭自动设置。已有 operator 不覆盖。
  - `postinst` 的 `ts_cli` 改为 `setpriv --reuid/--regid`（优先）→ `runuser` → `su`，
    始终以 tailscale uid 调用；关闭 accept-dns 不再依赖 root 的 localapi 写权限。
- **文档**：README 新增「命令行入口」「为什么有时需要 `--operator`」「如何手动重开
  MagicDNS」；`tailscale.env.example` 增加 `TS_OPERATOR_USER`。
- **诊断快照**：新增 `/run/tailscale/tailscaled.sock` 权限、`id tailscale`、
  `/usr/local/bin` 软链状态。
- 官方自测 `TOSAppSelfTestingTool -c` 两个架构均通过（S05 提示不阻断）。

### D-023（1.104.5-7）

- **背景**：issue #2 用户用 `sudo /usr/local/tailscale/bin/tailscale set` 得到
  `checkprefs access denied`；同一份输出里的 sudo 提示证明 CLI 当时不是 root。
- **决定**：
  1. `/usr/local/bin` 软链作为稳定入口；`postinst` 幂等建、`postrm` 白名单删。
  2. 不把 daemon 改回 root，继续最小权限；operator 由同 uid 的 guard 自动设置，
     给管理员一个不依赖 sudo 的写路径。
  3. `tailscale.env` 的 `TS_OPERATOR_USER` 是显式覆盖/关闭开关。
- **代价**：operator 用户获得本机 Tailscale 控制面权限（不是 root）；多管理员时只
  自动选第一个，其他管理员仍可用 `sudo -u tailscale ...` 或自行
  `set --operator=$USER`。

## 1.104.5-6 — 2026-12-05

DNS 安全加固（issue #2：启用应用后 NAS 上不了网，关掉应用就恢复）：

- **MagicDNS 默认关闭从「首装只做一次」改为「检测并修复」**。旧逻辑在首装时
  daemon 没起来（issue #1 的场景）会跳过 `tailscale set --accept-dns=false`，
  之后用户启用应用/登录就吃到 MagicDNS，`/etc/resolv.conf` 被指向
  `100.100.100.100`，整机 DNS 失效。现在 `postinst` 每次安装/升级都检查：
  - `/etc/resolv.conf` 或 `/run/systemd/resolve` 链路里出现 `100.100.100.100`
    → 判定 MagicDNS 已接管，强制 `tailscale set --accept-dns=false` 并重启服务，
    重启后再次确认，仍被接管则再修一次并写日志；
  - `CorpDNS=true` 且 resolv.conf 正常、且存在 `.defaults-applied`（说明是我们
    关闭过、用户后来自己打开的）→ 视为用户显式选择，**不改动**；
  - 没有 `.defaults-applied` 的 `CorpDNS=true` 是上游默认值（不是用户选择）
    → 按默认策略关闭；
  - daemon 尚未就绪（无法读 prefs）→ 由服务单元首次成功启动时的
    `ExecStartPost` 兜底关闭并落标记，覆盖 issue #1 的「首装 daemon 没起来」窗口。
- **诊断快照扩展**（`/var/log/tailscale-maint.log`）：新增
  `cat /etc/resolv.conf`、`resolvectl status --no-pager | head -30`、
  `tailscale dns status`、`ip route show default`、`tailscale status`，
  下次用户报「上不了网」时可直接看到 DNS 现场。
- **升级会重新校正**：已经被 MagicDNS 接管的机器，升级/重装本包后会自动恢复系统 DNS。
- 手动开启 MagicDNS：`/usr/local/tailscale/bin/tailscale set --accept-dns=true`；
  恢复默认：`... set --accept-dns=false`（见 README「已知限制」）。
- 官方自测 `TOSAppSelfTestingTool -c` 两个架构均「检测通过」。

### D-022（`docs/DESIGN_DECISIONS.md` 草案，1.104.5-6）

> 私有 `docs/` 目录在当前工作副本中不存在，按约定先同步于此；私有副本恢复后
> 请把本节追加到 `docs/DESIGN_DECISIONS.md`。

- **背景**：issue #2。`accept-dns=true` 时 tailscaled 可能把 `/etc/resolv.conf`
  指向 `100.100.100.100`；TOS 的 systemd-resolved 是 uplink 模式，MagicDNS 实际
  不可用 → 整机 DNS 失效。D-016 的「首装执行一次」在 daemon 未起来时被跳过。
- **决定**（D-016 的增量修订，不推翻 D-016 的「默认关闭」结论）：
  1. `postinst` 每次安装/升级检测 `resolv.conf`（含 `/run/systemd/resolve` 链路）；
     命中 `100.100.100.100` → 强制 `--accept-dns=false` + 重启服务 + 复查。
  2. `CorpDNS=true` + `resolv.conf` 正常 + 存在 `.defaults-applied` → 用户显式
     开启，尊重不动；无标记的 `CorpDNS=true` 视为上游默认值，仍关闭。
  3. daemon 未就绪 → `tailscale.service` 的 `ExecStartPost` 在首次成功启动且
     无标记时执行一次 `--accept-dns=false`，补 D-016 漏掉的窗口。
  4. 快照加入 DNS 证据（resolv.conf / resolvectl / tailscale dns status /
     默认路由 / tailscale status）。
- **代价/风险**：MagicDNS 在 TOS 上默认不可用；用户显式开启后若 DNS 再次被
  接管，升级/重装会重新校正（有意的安全行为）。若 daemon 崩溃后残留静态
  `resolv.conf`，重启服务通常能恢复；仍失败时以快照证据人工处理。

## 1.104.5-5 — 2026-12-03

运行时健壮性加固（针对安装/启用后访问 `/tailscale/` 返回 502 的情形）：

- 两个 systemd 单元启用 `Restart=on-failure` + `RestartSec=5`（`StartLimitBurst=5` /
  `StartLimitIntervalSec=60`）：只在异常退出（崩溃/被杀/启动超时）时重启，
  `systemctl stop` 不触发，应用中心仍可随时停止。
- `tailscaled` 启动前以 root 兜底 TUN：尝试 `modprobe tun`，缺失时创建
  `/dev/net/tun`（失败不阻断）。preinst/postinst/tmpfiles 已有同样兜底，本项补的是
  「开机早期 tmpfiles 尚未执行」的窗口。
- `postinst` 末尾把诊断快照写入 `/var/log/tailscale-maint.log`：两个单元的
  `systemctl is-active`、`systemctl status --no-pager -l`、各 30 行 `journalctl`、
  `ss -ltnp | grep 8088`、`ls -l /dev/net/tun`、`ip -d link show tailscale0`。
- 控制台与 daemon 的依赖保持 `Requires=` + `After=`：实测 `tailscale web` 在
  daemon socket 不存在时约 5s 后以 1 退出，不会无限等待；daemon 恢复/被拉起时由
  `WantedBy=tailscale.service` 与控制台的 `Restart=` 负责把控制台带回来。

## 1.104.5-4

- 安装脚本容错：`preinst`/`postinst` 任何一步失败都不阻断安装；去掉 `control` 里
  不必要的 `Depends`/`Conflicts`，避免评审环境 `dpkg -i` 直接拒绝。

## 1.104.5-3

- `official` 指向上游 wiki；`all_user_display` 固定为 `false`。
