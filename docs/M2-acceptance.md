# M2 验收清单

## PHP-FPM + MariaDB

- [ ] Ubuntu 24.04 上安装 PHP-FPM、MariaDB 及要求的 PHP 扩展。
- [ ] MariaDB root 通过 unix_socket 登录；匿名用户、远程 root、test 库已清理。
- [ ] `/etc/mysql/mariadb.conf.d/99-okkk-low-mem.cnf` 含 64M buffer pool、30 max connections、performance_schema=OFF。
- [ ] 默认 PHP-FPM www 池被保留为 `www.conf.okkk-disabled`，未直接修改发行版文件。
- [ ] `okkk` 池使用 `/run/php/okkk-fpm.sock`、ondemand、max_children=6、idle_timeout=20s、max_requests=300。
- [ ] PHP 限额 192M，上传 32M，OPcache 已启用。
- [ ] 重跑安装无重复配置或服务异常。

## WordPress 多实例

- [ ] DNS A 记录指向 VPS；若为代理 DNS，需按提示使用 DNS only 或显式跳过 DNS 检查。
- [ ] 添加两个不同实例名与域名的 WordPress，分别可访问且后台可登录。
- [ ] 两站使用独立数据库、独立数据库用户、随机密码、目录及 Caddy 片段。
- [ ] 站点目录 `/var/www/<name>`；数据库名 `wp_<name>`（短横线转下划线）。
- [ ] 默认 `okk site remove <name>` 只移除站点 Caddy 片段，数据保留。
- [ ] `--purge` 先导出 SQL、打包站点文件并备份站点登记，再删除数据库、目录和登记。
- [ ] Caddy validate 失败时新片段回滚，现有站点保持可用。

## 自动化检查

```bash
bash -n okk lib/*.sh modules/runtime/*.sh modules/sites/*.sh
okk --dry-run site add --type wordpress --name blog --domain blog.example.com --skip-dns-check
```

真实服务行为、ACME 证书签发及双站点隔离必须在快照测试 VPS 上验证。

## v1.0.1 修复后需在快照 VPS 复验

- [ ] 故意让建站中途失败（如断网），确认无残留目录、数据库、用户、片段。
- [ ] `okk site remove <name>` 后 `okk site enable <name>` 可恢复访问。
- [ ] `--redirect-root`：根域名 301 到 www。
- [ ] `okk creds site-<name>` 可按站点查看。
- [ ] ACME 证书签发、真实 `dig` DNS 预检、Caddy 经 www-data 组访问 PHP socket。
