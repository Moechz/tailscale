# Tailscale for TOS 7

把 [Tailscale](https://tailscale.com/) 官方静态二进制封装成 **TerraMaster TOS 7**
应用中心的 deb 安装包：装上就能让 NAS 加入你的 tailnet，用固定的 `100.x` 地址从任何
地方访问，**不需要公网 IP、不需要端口映射**。

> 非官方移植包，由 Moechz 打包；与 TerraMaster、Tailscale Inc. 均无隶属关系。

## 特性

- **开箱即用**：桌面图标 → 浏览器登录 → NAS 上线，全程不需要命令行。
- **官方组件**：`tailscaled` / `tailscale` 直接取自上游官方静态包（sha256 钉死，逐字节一致）。
- **最小权限**：以专用非 root 用户 `tailscale` 运行，仅保留 `CAP_NET_ADMIN`、`CAP_NET_RAW`；
  不在 root 下跑守护进程。三个 unit 均显式设置 `User=tailscale` / `Group=tailscale`，
  unit 内没有任何 root `+` 前缀命令；详细声明与复核方法见随包 `ROOT-PRIVILEGE.md`。
- **标准命令入口**：安装后在 `/usr/local/bin` 提供 `tailscale` / `tailscaled` 软链，
  `sudo tailscale ...` 和普通用户都能直接调用；卸载只清理指向本包的软链。
- **不额外开端口**：控制台只监听 `127.0.0.1:8088`，经 TOS 网页服务反代到 `/tailscale/`。
- **双架构**：`x86_64`（amd64）与 `aarch64`（arm64）。
- **数据可控**：节点身份保存在 `/var/lib/tailscale`；`apt remove` 保留，`apt purge` 清除。

## 安装

从 [Releases](https://github.com/Moechz/tailscale/releases) 下载对应架构的包：

| 架构 | 资产 |
|---|---|
| x86_64 | `tailscale_x86_64.deb` |
| aarch64 | `tailscale_aarch64.deb` |

然后二选一：

1. **应用中心** → 设置 → 应用 → 手动安装，选择 deb；
2. 命令行：`sudo apt install ./tailscale_x86_64.deb`

装完打开 TOS 桌面上的 **Tailscale** 图标，或在浏览器访问：

```
https://<NAS 的 IP>:5443/tailscale/
```

点「Log in」按提示在 Tailscale 授权页登录，回到控制台即可看到本机上线。

## 使用

- 控制台：状态、登录/登出、Tailscale SSH、子网路由、出口节点、更新。
- **命令行入口**：安装时会在 `/usr/local/bin` 建立软链，指向包内二进制：

  ```text
  /usr/local/bin/tailscale  -> /usr/local/tailscale/bin/tailscale
  /usr/local/bin/tailscaled -> /usr/local/tailscale/bin/tailscaled
  ```

  所以下面三种写法等价（`/usr/local/bin` 在 sudo 的 secure_path 里）：

  ```bash
  tailscale status
  sudo tailscale status
  /usr/local/tailscale/bin/tailscale status
  ```

  `tailscaled` 的入口只用于排查（`tailscaled --help` / 版本核对）；不要手动再起一个
  daemon，会和 `tailscale.service` 抢 socket 与 TUN。软链只在目标不存在、或目标本来
  就指向本包路径时才创建/更新；`apt remove` / `apt purge` 也只删除指向本包路径的软链，
  不会动你自己放在 `/usr/local/bin` 的同名文件。

- 从其它设备访问：`ssh <用户名>@<本机 Tailscale IP>`，或直接访问
  `http://<本机 Tailscale IP>:8181/`。

### 为什么有时需要 `--operator`

`tailscaled` 以专用非 root 用户 `tailscale` 运行。上游 localapi 对 unix socket
连接做 peer 校验：只有 **root（uid 0）**、**与 daemon 相同的 uid**、或 prefs 里的
**operator 用户**能修改配置；其它本机用户只能读。

因此出现下面两种现象时不是包坏了：

1. `sudo: tailscale: command not found` —— 旧版本没有 PATH 入口；本版已修（见上）。
2. `Access denied: checkprefs access denied` —— 调用者不是 root、不是 `tailscale`
   用户、也不是 operator。常见原因是某些 TOS 终端里的 `sudo` 并没有真正把进程提权到
   uid 0（CLI 自己会打印 “Use 'sudo tailscale ...'” 提示；该提示只在
   `os.Getuid() != 0` 时出现，可据此判断）。root 本身在 peercred 正常时是被允许的。

为了让 NAS 管理员不必依赖 sudo，本版在服务首次成功启动后由独立的
`tailscale-guard.service`（`tailscale-dns-guard.sh`，**以服务自身 uid 运行**）
自动把 `admin` 组里第一个 uid>=1000 的普通账号设为 operator（通常就是 TOS 的
初始管理员）。已有 operator 不会被覆盖。手动指定或查看：

```bash
# 需要 root 或已经是 operator
sudo tailscale set --operator=$USER
# 兼容写法：直接以服务用户执行（不经过 sudo 的 peer 校验）
sudo -u tailscale /usr/local/tailscale/bin/tailscale set --operator=$USER
tailscale debug prefs | grep -i OperatorUser
```

设置后该用户可以不走 sudo 直接 `tailscale set ...`。operator 只授予本机 Tailscale
控制面权限，不是 root 权限。若不想自动设置，在
`/usr/local/tailscale/tailscale.env` 写 `TS_OPERATOR_USER=none` 后
`systemctl restart tailscale`。

### 如何手动重开 MagicDNS

默认关闭 `accept-dns`（原因见下）。确认你的 TOS 上 systemd-resolved 能解析
MagicDNS（`tailscale dns status` 正常、`resolvectl query <设备名>` 有结果）后，可以
显式开启：

```bash
# 推荐：以服务自身身份执行，避开 sudo / peer 校验差异
sudo -u tailscale /usr/local/tailscale/bin/tailscale set --accept-dns=true
# 如果当前用户已经是 operator，也可以直接：
tailscale set --accept-dns=true
```

关闭回去：

```bash
sudo -u tailscale /usr/local/tailscale/bin/tailscale set --accept-dns=false
# 或 operator 用户：
tailscale set --accept-dns=false
```

开启后若整机 DNS 再次异常，执行上面的关闭命令，或升级/重装本包让 `postinst`
检测 `/etc/resolv.conf` 并自动校正。升级/重装时，若 `resolv.conf` 没被
`100.100.100.100` 接管，会保留你的显式开启（`.defaults-applied` 标记）；被接管
才会强制关回 `false`。

## 配置

- `/usr/local/tailscale/tailscale.env` —— 传给 tailscaled 的 `TS_*` 环境变量（可选）。
- `/etc/systemd/system/tailscale.service` —— 服务单元；改端口/网卡名时复制到
  `/etc/systemd/system/` 再改，`systemctl daemon-reload && systemctl restart tailscale`。
- 状态目录：`/var/lib/tailscale`（`tailscaled.state` 含节点密钥，注意备份与权限）。

### 服务生命周期与崩溃恢复

1.104.5-9 起按平台审核意见（S05），`tailscale.service` 与 `tailscale-web.service`
都**不再配置** `Restart=` / `RestartSec=`，服务生命周期完全交给 App Center：

- 正常停止：应用中心「停用」或 `systemctl stop`，不会自动拉起。
- **崩溃/被杀**：daemon 或 web 控制台**不会自动重启**，需要到应用中心重新启用/启动
  （或手动 `systemctl start tailscale tailscale-web`）。这是移除 `Restart=` 的代价；
  它避免了 systemd 与 App Center 双重管理造成的状态不一致。
- 反复启动失败不会被 systemd 限流：`StartLimitIntervalSec=0` 保留，下一次手动启动
  仍会真正尝试，并把失败原因写进 journal。
- 开机自启仍由 `WantedBy=multi-user.target` + `systemctl enable` 负责；`tailscale-guard`
  仍是独立 oneshot（`BindsTo=tailscale.service`），不参与主服务启动事务。

### 已知限制

- **MagicDNS 默认关闭，这是有意的安全默认值**（`--accept-dns=false`）。
  原因：TOS 的 systemd-resolved 是 uplink 模式，非 root 的 tailscaled 无法可靠接管
  DNS；一旦 tailscaled 把 `/etc/resolv.conf` 指向 `100.100.100.100`，MagicDNS 又解析
  不了，整台 NAS（包括应用中心和系统更新）会**失去 DNS、表现为「上不了网」**。
  安装/升级时 `postinst` 会检测 `/etc/resolv.conf`（含 `/run/systemd/resolve` 链路）：
  只要出现 `100.100.100.100` 就强制关闭并重启服务；daemon 首次成功启动时也会兜底
  关闭一次。**升级/重装本包会重新校正**，不会沿用被 MagicDNS 接管的状态。
  确实需要在本机使用 MagicDNS 时，按上面「如何手动重开 MagicDNS」执行
  `sudo -u tailscale /usr/local/tailscale/bin/tailscale set --accept-dns=true` 即可。
  从**其它设备**访问本机名称不受影响。
- TOS 自带的 `tnas0` 占用 `100.82.124.0/22`（与 Tailscale 的 `100.64.0.0/10` 重叠）。
  若本机被分配的 Tailscale IP 恰好落在该 /22，会出现不可达；重新登录换一个 IP 即可。

## 起不来时先看什么（issue #3 / TOS 7.0.1652）

1.104.5-8 起，guard 不再挂在主服务的 `ExecStartPost`，**主服务启动时间不会因为
guard 的 DNS/operator 探测而超时**；同时关闭了 `StartLimit`，反复失败后仍然可以
在应用中心点「启动」重试，不会卡在 `start request repeated too quickly`。
1.104.5-9 起按 S05 移除了 `Restart=`：服务崩溃后不会自愈，需要回到应用中心
重新启用/启动。`/dev/net/tun` 由 `preinst`/`postinst`/`tmpfiles` 负责，主单元里
不再有以 root 执行的 `ExecStartPre`。

如果点启动后仍然没有控制台（`/tailscale/ui/` 502），按顺序执行：

```bash
# 1) 三个单元各自的状态（tailscaled / web 控制台 / guard）
systemctl status tailscale tailscale-web tailscale-guard --no-pager -l
systemctl is-failed tailscale tailscale-web tailscale-guard

# 2) 最直接的失败原因（含 systemd 的 Result / 重启次数）
systemctl show tailscale -p Result -p ExecMainStatus -p NRestarts
journalctl -u tailscale -u tailscale-web -u tailscale-guard -n 100 --no-pager

# 3) 安装/升级期间留下的诊断快照（含 resolv.conf、socket、TUN、PATH 链接）
tail -n 120 /var/log/tailscale-maint.log

# 4) 手动确认二进制本身能不能起来（前台跑，Ctrl-C 结束；不要和 service 同时跑）
sudo -u tailscale /usr/local/tailscale/bin/tailscaled \
  --state=/var/lib/tailscale/tailscaled.state \
  --socket=/run/tailscale/tailscaled.sock --port=41641 --tun=tailscale0
```

判读要点：

- `tailscale.service` 是 `failed` 且 `Result=timeout`：tailscaled 自己没能在 30s 内
  READY（TUN、网络、状态文件、权限），与 guard 无关。
- `tailscale.service` active、`tailscale-web` failed：看 `journalctl -u tailscale-web`；
  web 在 daemon socket 不可用时约 5s 退出。1.104.5-9 起它不会自动重启，需在
  应用中心重新启用/启动（或手动 `systemctl start tailscale-web`）。
- `tailscale-guard` failed 但主服务 active：只影响 operator/MagicDNS 默认值，
  不影响连线；`journalctl -u tailscale-guard` 会说明是哪一步失败。
- 如果 `/usr/local/tailscale/bin/tailscaled` 前台也起不来，把上面 1)–4) 的完整输出
  贴到 issue，尤其是 `Result=`、`journalctl` 里 `tailscaled` 的第一条错误、以及
  `ls -l /dev/net/tun`。

## 卸载

```bash
sudo apt remove tailscale    # 保留 /var/lib/tailscale（重装免重新登录）
sudo apt purge tailscale     # 连节点身份一起删除
```

两种卸载都会删除 `/usr/local/bin/tailscale`、`/usr/local/bin/tailscaled` 中
**指向本包路径**的软链；如果你自己创建了同名文件/链接，卸载不会动它。

## 从源码构建

```bash
./build.sh info          # 版本 / 架构 / 端口 / 校验值
./build.sh all           # fetch → stage → verify → deb（默认 amd64）
TARGET_ARCH=arm64 ./build.sh all
```

构建只依赖 `bash`、`python3`、`ar`、`xz`、`curl`；**不需要 dpkg/docker**。
二进制来源与校验值见 `config.env` 与 `assets/PROVENANCE.md`；非 root 运行声明见
随包 `ROOT-PRIVILEGE.md`。

## 许可

- 打包脚本与本仓库内容：MIT
- 随包二进制：[Tailscale](https://github.com/tailscale/tailscale)，BSD-3-Clause
- 图标：Tailscale 官方标识，仅用于标识本软件（商标归 Tailscale Inc. 所有）

## 隐私

本应用不收集任何用户数据；网络行为与上游一致（协调服务器、DERP 中继）。
详见随包 `privacy-policy.html`。

## Privacy

This application runs entirely on your NAS. **The developer does not collect, receive or
have access to any data processed by the application.** No telemetry, no analytics, no
account.

| Topic | Detail |
|---|---|
| Data processed | Configuration, database, caches, logs and the files you create with the app. |
| Where it is stored | the directory configured at install time. |
| Retention period | Until **you** delete it; logs are rotated or size-limited by the application. |
| Your rights | Access/export by copying the data location; correct in the app; delete with `apt purge` / “delete data”. |
| Deletion channel | Remove the data yourself, or email **moechz@163.com** (answered within 30 days). |
| Security measures | Dedicated unprivileged system user, only the required ports, rebuilt on upstream fixes. |
| Children | Not directed at children. |

**Full privacy policy:** [PRIVACY.md](PRIVACY.md) — <https://github.com/Moechz/tailscale/blob/main/PRIVACY.md>

## Third-party services (API disclosure)

The developer operates no server in this path. The app contacts only the services you
configure. Full table in [PRIVACY.md](PRIVACY.md) §6.

## Licence and attributions

| Component | Licence | Notes |
|---|---|---|
| tailscale | see upstream | upstream application |
| This packaging | GPL-3.0 (see `LICENSE`) | TOS metadata, units, scripts, translations, icon |

“tailscale”, “TerraMaster” and “TOS” are trademarks of their respective owners. This is an
independent community package by Moechz. Full details: [NOTICE.md](NOTICE.md).

## Support

- Email: moechz@163.com
- Privacy: [PRIVACY.md](PRIVACY.md) · Licence: [NOTICE.md](NOTICE.md)
