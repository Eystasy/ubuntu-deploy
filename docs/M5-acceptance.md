# M5 验收清单

M5 包含 Typecho 多实例站点、服务器级备份与恢复、SSH 密钥登录加固、Bark 通知，以及 status / doctor / update / uninstall 运维命令。

## 1. Typecho 多实例

```bash
okk site add --type typecho --name web --domain web.example.com --title 'My Typecho' --email admin@example.com
okk site list
```

- [ ] DNS A 记录指向 VPS，Caddy 自动签发 HTTPS 证书。
- [ ] `https://web.example.com/` 可进入 Typecho 安装向导。
- [ ] 使用凭据文件中的独立数据库名、用户名和密码完成安装。
- [ ] 后台可登录，永久链接重写正常。
- [ ] `config.inc.php` 权限收紧为 644，确认 `install.php` 不可访问。
- [ ] 再创建第二个 Typecho 实例，确认目录、数据库、域名互相隔离。
- [ ] `okk site remove web` 下线但保留文件和数据库。
- [ ] `okk site remove web --purge` 前输入实例名确认；先导出 SQL 和站点文件再删除。

Typecho 的数据库向导由用户在浏览器完成；工具只负责下载文件、准备数据库、Caddy 站点和凭据。

## 2. 备份与恢复

先安装并配置 rclone（例如 Cloudflare R2 / Backblaze B2），远端密钥只在 `rclone config` 中输入：

```bash
rclone config
```

在 `/etc/okkk-deploy/config.env` 设置：

```bash
BACKUP_REMOTE=remote
BACKUP_REMOTE_PATH=okkk-backup
```

安装并执行：

```bash
okk install backup
okk backup run
```

- [ ] 本地 `/var/lib/okkk-deploy/backups/<时间戳>/` 有数据库压缩备份、文件系统归档和 manifest。
- [ ] 远端对象存储出现对应时间戳目录。
- [ ] root crontab 每天 03:30 执行备份。
- [ ] 本地超过 7 天的备份自动清理；远端超过 30 天的对象清理。
- [ ] 备份 Docker Compose 项目时容器短暂停止，结束后恢复运行。
- [ ] 在测试机或隔离环境验证恢复：`okk backup restore <备份目录>`，输入 `RESTORE`；恢复前会先保存当前数据库快照。
- [ ] 恢复后检查数据库、站点文件、Caddy、Docker 应用数据和服务状态。

注意：备份恢复会覆盖备份包含的系统路径及数据库，必须在维护窗口执行。rclone 未配置时只产生本地备份，不会伪称异地备份成功。

## 3. SSH 加固与回滚

```bash
install -d -m 700 /root/.ssh
# 确认 /root/.ssh/authorized_keys 已含可用公钥
okk install ssh-hardening
```

- [ ] 先在一个新的终端窗口成功使用 SSH 密钥登录。
- [ ] 当前 SSH 会话保持打开，输入 `SSH-KEY-LOGIN-TESTED` 才允许继续。
- [ ] 工具备份原有 drop-in，写入 `PasswordAuthentication no` 与 `PermitRootLogin prohibit-password`。
- [ ] `sshd -t` 成功后才 reload SSH。
- [ ] 新窗口再次验证密钥登录。
- [ ] 测试回滚：`okk ssh-hardening rollback`，原配置恢复，`sshd -t` 成功。

不修改 SSH 端口。不要关闭当前管理会话，直到新会话验证通过。

## 4. Bark 通知

- [ ] iPhone Bark App 获取设备 Key。
- [ ] `okk install bark` 保存 Key 到权限 600 的配置/凭据文件，并发送测试通知。
- [ ] `okk notify "测试消息"` 手机收到通知。
- [ ] `okk doctor` 发现异常时可发送通知；备份失败会发送失败通知。
- [ ] 通知正文不得包含密码、令牌或数据库凭据。

## 5. 运维命令

```bash
okk status
okk status backup
okk doctor
okk update
okk update kuma
okk uninstall backup
okk uninstall ssh-hardening
okk uninstall bark
```

- [ ] status 列出模块状态与站点登记。
- [ ] doctor 检查服务、磁盘、内存、端口、防火墙及 M4/M5 模块状态。
- [ ] update 可更新已安装 Docker 应用；Docker Engine 由 apt 维护。
- [ ] uninstall 默认保留备份档案、站点数据和应用数据；SSH 模块卸载会恢复加固前配置。

## 6. 自动化检查与限制

- [ ] `bash -n` 所有 shell 文件通过。
- [ ] ShellCheck 与 Bats 在 GitHub Actions 通过。
- [ ] M0–M5 dry-run 全部通过。
- [ ] 真机验收必须另行执行：Typecho 浏览器安装、远端备份上传、真实恢复、SSH 新窗口验证与回滚、Bark 实际推送。
