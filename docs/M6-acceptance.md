# M6 发布、卸载与回滚验收

M6 收尾包含文档、卸载边界审查、回滚演练计划、版本标识和可校验源码归档。

## 1. 发布前检查

```bash
bash -n install.sh okk
okk version
okk --help
```

- [ ] `okk version` 输出 `okkk-deploy 1.0.1`。
- [ ] README 与 CHANGELOG 描述当前版本范围及真实 VPS 验收限制。
- [ ] `.gitignore` 排除 config.env、`.env`、凭据、运行状态、备份归档和私钥。
- [ ] `git status --ignored` 审查没有真实配置或凭据进入暂存区。
- [ ] `shellcheck`、Bats、全部 dry-run 在 CI 通过。

## 2. 卸载演练（测试 VPS）

先做 VPS 快照，并执行一次完整备份。不要在生产机直接演练 purge 或删除基础服务。

```bash
okk status
okk uninstall memos
okk status memos
```

- [ ] Docker 应用容器停止/移除，应用数据目录、`.env`、Compose 文件和凭据保留。
- [ ] Caddy 只移除该应用的管理片段，不影响其他域名。
- [ ] `okk uninstall backup` 只移除 cron，历史备份仍存在。
- [ ] `okk uninstall ssh-hardening` 执行回滚；原配置恢复且 `sshd -t` 成功。
- [ ] Caddy、Docker Engine、PHP/MariaDB、base 的卸载命令不会盲目删除共享依赖。
- [ ] 站点默认 remove 仅下线保留；purge 仅在已有导出、确认名称后测试。

## 3. SSH 回滚演练

必须保留当前管理会话，并确认云厂商控制台可用。先在独立新窗口验证密钥登录，再加固；随后测试：

```bash
okk ssh-hardening rollback
sshd -t
sshd -T | grep -E '^(passwordauthentication|permitrootlogin) '
```

- [ ] 原 drop-in 文件恢复（或原先不存在时被移除）。
- [ ] `sshd -t` 成功。
- [ ] SSH reload 成功。
- [ ] 新窗口仍可登录；确认之前不要关闭旧会话。

## 4. 备份恢复演练

```bash
okk backup run
okk backup restore /var/lib/okkk-deploy/backups/<timestamp>
```

- [ ] 备份目录包含 manifest 与数据库/文件归档。
- [ ] 配置远端后 rclone 上传成功；没有配置时工具只报告本地备份。
- [ ] 恢复前输入 `RESTORE`，并生成当前状态保护快照。
- [ ] 在隔离 VPS 或维护窗口执行恢复，验证数据库、站点、Caddy 与 Docker 应用。

## 5. 版本标签与校验

```bash
git show --no-patch --decorate v1.0.1
scripts/build-release.sh v1.0.1
cd ../release && sha256sum -c okkk-deploy-v1.0.1.zip.sha256
```

- [ ] 标签 `v1.0.1` 指向最终发布提交。
- [ ] ZIP 归档通过 `unzip -t`。
- [ ] SHA-256 校验成功。
- [ ] GitHub Release 上传 ZIP、SHA-256 文件及 CHANGELOG；发布 URL 在仓库远端配置后填写。

## 6. 不可由本地测试替代的项目

- [ ] Ubuntu 24.04 真机安装、重启持久性和服务健康。
- [ ] WordPress / Typecho 浏览器初始化及 HTTPS。
- [ ] 代理节点客户端真实连通。
- [ ] 五个 Docker 应用登录、数据持久性和重启。
- [ ] 远端备份、隔离恢复、SSH 新窗口和 Bark 手机推送。
