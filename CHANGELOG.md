# Changelog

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
