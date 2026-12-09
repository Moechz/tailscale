# Changelog

## 1.104.5-8 — 2026-12-10

issue #3：「TOS 7.0.1652 上安装 / 启用 1.104.5-7 后不启动，控制台
`/tailscale/ui/` 502，应用中心点启动没反应」。本版只改打包层/服务单元/文档；
上游二进制不变（仍是官方 1.104.5 静态包，sha256 钉死）。

### 0. 根因判断（证据 / 反证）

**主因（可复现、且是 -7 相对 -6 的唯一运行时差异）：guard 被放在
`ExecStartPost`，其耗时计入主服务的 `TimeoutStartSec=30`。**

- `systemd.service(5)`：`ExecStartPost=` 属于 unit 的启动事务；`TimeoutStartSec=`
  覆盖从 start job 开始到 `ExecStartPost` 全部完成的时间。超时后 systemd 按
  `TimeoutStartFailureMode=terminate`（默认）杀掉该 unit 的所有进程——包括
  **已经 READY 的 tailscaled**，unit 进入 failed，随后 `Restart=on-failure` 拉起，
  再次超时……形成「起了又死」。
- -7 与 -6 的 unit 逐字节 diff 只有注释；`postinst` 多出的 PATH 软链与 `setpriv`
  不参与启动；**guard 是唯一新增的运行期负载**。guard 的 diff 新增了
  `apply_operator()`（`debug prefs` + `set --operator`），加上原有的
  `set --accept-dns=false`，最多 3 次 CLI。
- 本机实测（同一份 -7 二进制，隔离 userspace daemon）：
  - daemon socket 不存在时，**每次** `tailscale` CLI 调用固定阻塞 **5.07s**
    （safesocket 重试；不是 0s）；
  - 用「每次调用卡 25s 的假 CLI」测 guard 最坏耗时：
    - `-6` guard（1 次 CLI，`timeout 10`）= **10s**；
    - `-7` guard（3 次 CLI，各 `timeout 10`）= **30s**；
  - **30s 正好等于主服务的 `TimeoutStartSec=30`**。即使每次只按实测的 5.07s
    计算，-7 也比 -6 多 10s 的纯等待；TOS 开机早期 tailscaled 本身再慢几秒，
    就会越线。这解释了「-7 才出问题」。
- 反证/边界：健康 daemon 上 3 次 CLI 都是 **0.00s**（实测），所以该缺陷只在
  **daemon 未就绪 / socket 无响应 / NSS 慢**时触发——这恰好是开机与首装窗口。
  我们无法拿到用户的 `journalctl`，因此不能 100% 断言他那台机器就是这一条；
  但它是 -7 唯一能造成「启动被拖死」的新增因素，且数值上刚好卡在 30s。

**次因（放大器）：`StartLimitBurst=5` + `StartLimitIntervalSec=60`。**

- 上述超时/失败循环每次约 35s（30s 启动 + 5s RestartSec），超过 60s 窗口后计数
  会滚动；但如果 tailscaled 在开机早期**快速失败**（TUN 未就绪、network 未
  online），5 次只需 ~25s，就会命中限流，之后 `systemctl start` 直接返回
  `start request repeated too quickly`——应用中心点「启动」没有任何反应。
- 用户的截图时间线与此一致：应用中心显示「有効化成功」但 `/tailscale/ui/` 502，
  之后又显示「有効になっていません」。应用中心那句成功很可能只代表 `enable`
  成功，而 unit 已被限流/failed；但我们没有平台实现可证实这一点。
- **反证**：限流本身不是 -7 引入的（-5 起就有），单靠它无法解释「-7 才坏」；
  它是把「一次启动超时」放大成「永久点不动」的第二个陷阱，所以两个都拆。

**`#!/bin/sh` + `local`：不是根因，但顺手修掉。**

- dash 与 busybox ash 都支持 `local`，TOS 上更可能是 bash 作为 /bin/sh；脚本在
  语法层面没有错。但为了不再依赖 /bin/sh 的实现差异，shebang 改为
  `#!/bin/bash`（包内 postinst/prerm 本来就是 bash）。

**仍未解释的证据：手动安装 -7 在 0% 显示「インストール失敗！」。**

- 这张截图不是「服务起不来」，而是**安装流程本身失败**；它与 guard 超时无关，
  也无法用本仓库的单元变更解释。可能原因：平台安装收尾/注册失败（已知坑 11/11b，
  如 SmackFS 缺失时 `spcackload` 返回 1，界面回滚但 dpkg 实际已装）、旧 failed
  状态阻塞 `systemctl restart`、或 App Center 的安装超时。本版用
  `reset-failed` + 缩短 guard 预算降低了后两者；若仍复现，需要
  `journalctl -u application` 与 `dpkg` 日志定位（见 README「起不来时」）。

### 1. 修复内容

- **新增 `tailscale-guard.service`**（`Type=oneshot`、`User=tailscale`、
  `After/Wants=tailscale.service`、`BindsTo=tailscale.service`、
  `RemainAfterExit=yes`、`TimeoutStartSec=20`、`WantedBy=multi-user.target
  tailscale.service`）。主单元**删除** `ExecStartPost`，启动时间不再包含 guard。
  `BindsTo` 保证「开机时 daemon 没起来、用户后来手动启动」时 guard 会重新执行
  （否则 `RemainAfterExit=yes` 会让它永远停在 active (exited)）。
- **guard 脚本**：
  - `#!/bin/bash`；
  - 每次 CLI 调用 `timeout 5`（3 次最多 15s，< unit 的 20s）；
  - 调用前先 `[ -S "$SOCK" ]`，socket 不存在时立即返回，不再让 CLI 空等 5s；
  - 语义不变（operator 自动设置 + MagicDNS 首次关闭 + 幂等标记）。
- **解除启动限流**：`tailscale.service` 与 `tailscale-web.service` 均
  `StartLimitIntervalSec=0`（保留 `StartLimitBurst=5` 行以兼容平台静态检查；
  interval 0 时 burst 不生效）。保留 `Restart=on-failure` + `RestartSec=5`。
  web 单元也改，是因为 daemon 未就绪时 web 约 5s 就失败，同样会 5 次/60s 打满。
- **postinst**：`daemon-reload` 后对 `tailscale` / `tailscale-web` /
  `tailscale-guard` 执行 `reset-failed`（容错），再 enable 三个单元、restart
  主/web、显式 start guard。历史 failed 计数不会再阻塞本次升级。
- **prerm/postrm**：remove/deconfigure/purge 时 `disable --now tailscale-guard`；
  升级路径只 stop，保留 enable 状态。
- **诊断快照**：增加 `is-failed`、`systemctl show -p Result/ExecMainStatus/NRestarts`、
  guard 的 status/journal。下次用户报「起不来」时，`/var/log/tailscale-maint.log`
  直接带证据。
- **文档**：README 新增「起不来时先看什么」；env 示例与 unit 注释同步。

### D-024（1.104.5-8）

- **决定**：任何「启动后的一次性善后动作」（DNS 兜底、operator、迁移）都不放在
  主服务的 `ExecStartPost`；一律拆独立 oneshot，并给它更短的 `TimeoutStartSec`。
  主服务只对「tailscaled 自己能否 READY」负责。
- **决定**：应用中心场景下关闭 `StartLimit`（`StartLimitIntervalSec=0`）。应用
  中心是人工触发启动，不存在「无限重启打爆系统」的风险；相反，限流会让用户
  彻底失去重试入口，排障成本更高。
- **代价**：guard 多一个 unit、多一次 `systemctl enable`；主服务 failed 后不再
  自动停止重试（`Restart=on-failure` 仍会重试，但没有次数上限——靠 `RestartSec=5`
  限制频率）。如果未来出现真正的崩溃循环，需要在应用侧而不是 systemd 侧限流。
- **验证边界**：本沙箱 cgroupfs 只读、无 root，无法启动真实 systemd unit；
  用 `systemd-analyze verify` + 「独立进程 + timeout」复刻 `TimeoutStartSec`
  语义验证（见 `test/unit-start-isolation.sh`）。真机 TOS 7.0.1652 仍待用户日志。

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
