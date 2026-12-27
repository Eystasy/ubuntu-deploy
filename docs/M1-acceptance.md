# M1 主线服务器侧验收

适用基准：Ubuntu 24.04、Bash 5、systemd、root。建议先给测试 VPS 做快照。

## 开发机检查

```bash
find . -type f \( -name '*.sh' -o -name okk \) -print0 | xargs -0 -n1 bash -n
shellcheck install.sh okk lib/*.sh modules/core/*.sh
bats tests
```

## 先干跑，不会修改系统

```bash
okk --dry-run --yes install swap
okk --dry-run --yes install trim
okk --dry-run --yes install base
okk --dry-run --yes install caddy
```

## 测试 VPS 实机验收

1. **Swap**：执行 `okk install swap`；检查 `swapon --show`、`free -h`；重启后再次检查 Swap 仍存在。若已有 Swap 不足，确认追加时不得覆盖现有 Swap。
2. **Trim**：执行 `okk install trim`，检查 `/var/lib/okkk-deploy/state/trim.list`；确认 `unattended-upgrades`、`qemu-guest-agent`、SSH、`polkit`、`cron` 未被屏蔽；执行 `okk uninstall trim` 只恢复清单内服务。
3. **Base**：执行 `okk install base`；检查 BBR/fq：`sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc`；检查 `fail2ban-client status sshd`；检查 `ufw status verbose` 中包含实际 SSH 端口。重跑模块，确认无错误。
4. **Caddy**：先确保云防火墙允许 80/tcp、443/tcp、443/udp；执行 `okk install caddy`；检查 `systemctl status caddy`；确认 `/etc/caddy/Caddyfile` 导入 `/etc/caddy/conf.d/*.caddy`，且空目录时不会申请证书。运行 `okk ports` 查看云防火墙端口清单。
5. **幂等**：依次再次运行四个模块，确认不覆盖用户已有配置、不重复添加防火墙规则、不破坏现有 Swap 或手工 Caddyfile。

## 风险说明

- `base` 的 `full-upgrade` 默认不执行；只有明确选择才执行。
- UFW 启用前先放行 `sshd -T` 检测到的 SSH 端口。仍建议保留 VPS 控制台会话。
- `base` 的卸载不会自动反向卸载系统包或恢复 UFW 默认策略，避免误删依赖或造成远程失联。
- Caddy 已存在的主配置文件不会被覆盖；需人工确认其包含 conf.d import。
- 本地容器环境无法验证真实 systemd、UFW、内核 BBR、APT 仓库和公网证书；必须在快照后的 Ubuntu 24.04 VPS 验收。

## 回归项（v1.0.1 修复）

- [ ] Swap 已达标时重跑，不新建文件；扩容时只补差额，`/etc/fstab` 保留全部条目，重启后仍在。
- [ ] 非默认或多个 SSH 端口均出现在 `ufw status` 和 fail2ban jail。
- [ ] 先装 Caddy 再装 base，80/443 仍放行。
