# ubuntu-deploy

面向小内存 VPS 的模块化 Bash 部署工具。当前版本 **v1.4.0**：包含服务器初始化、WordPress/Typecho 多站点、代理服务、五个独立 Docker 应用、可选的 New API 与 Notes，以及备份、恢复、SSH 加固和 Bark 运维工具。

## 一键启动

以 root 运行（普通用户先执行 `sudo -i`）：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/Eystasy/ubuntu-deploy/main/install.sh)
```

首次进入先创建环境配置（引导式：域名、邮箱、Cloudflare API Token；或手动），再选择：完整安装 / 不含 Docker / 完全自定义 / 退出。

节点默认创建 Reality 与 VMess+WS+TLS，`okk 55` 可添加 VLESS+WS+TLS、Trojan、Shadowsocks 2022。
WARP 自带内存守护（`WARP_MEM_LIMIT_MB`，默认 300）；已安装 WARP 的机器执行 `okk update warp` 补装。

## 快速部署（v1.4.0）

1. 电脑上复制 `config.env.example` 为 `okkk.env`，至少填 `BASE_DOMAIN`、`ACME_EMAIL`，按需填 `ADMIN_USER`、`ADMIN_PASSWORD`、`CF_API_TOKEN`。
2. 域名 A 记录指向新服务器（填了 `CF_API_TOKEN` 可自动添加）。
3. 上传并执行（新装 Ubuntu 24.04，root）：

```bash
scp okkk.env root@服务器IP:/root/
curl -fsSL https://raw.githubusercontent.com/Eystasy/ubuntu-deploy/main/install.sh -o install.sh
bash install.sh --env /root/okkk.env --deploy
```

4. 查看账号 `okk 93`，节点链接 `okk 54`。失败后修复问题，再运行 `okk 14`，已成功的步骤会跳过。WARP 若在 Hysteria2 之后才装成功，再运行一次 `okk 52`。

旧服务器迁移：在旧机 `okk 82` 打包，上传到新机 `/root/vps-backups/`，新机安装本项目后执行 `okk 88`。先不要跑一键部署。

菜单编号：1 一键部署、2 服务器优化、3 运行环境、4 网站、5 代理、6 应用、7 运维、8 系统维护、9 状态。`okk 82` 等价于 `okk 8 2`。

## 环境基准

- Ubuntu 24.04、systemd、Bash 5、root
- 参考配置：2 vCPU / 2 GiB RAM / 30 GB 磁盘
- v1 暂不支持 Docker 容器内运行或非 systemd 系统

## 安装

先下载并审阅，再执行：

```bash
git clone https://github.com/Eystasy/ubuntu-deploy.git
cd ubuntu-deploy
sudo bash install.sh --ref main --repo https://github.com/Eystasy/ubuntu-deploy.git
```

也可运行 `sudo bash install.sh --dry-run` 查看安装器计划。实际安装前必须提供真实仓库 URL；默认占位地址会被主动拒绝。发布后建议使用固定版本标签。

## CLI

```bash
okk
okk version
okk status
okk doctor
okk install php-mariadb
okk install nezha
okk install vaultwarden
okk install memos
okk install kuma
okk install linkding
okk vaultwarden signups off
okk uninstall memos
okk site add --type wordpress --name blog --domain blog.example.com --title "我的网站" --email admin@example.com
okk site list
okk site remove blog
okk site enable blog          # 重新上线
okk site add --type wordpress --name www --domain www.example.com --redirect-root
okk creds site-blog
```

`okk site add` 默认检查 DNS A 记录是否指向本机公网 IPv4；DNS 尚未生效或使用代理 DNS 时，可显式添加 `--skip-dns-check`，但证书签发仍可能失败。默认语言为 `zh_CN`。`--manual` 只准备 WordPress 文件、配置与数据库，之后需在浏览器完成安装。

全局参数支持 `--dry-run`、`--yes`、`--verbose`。站点删除默认只移除 Caddy 片段并保留文件、数据库和登记。永久删除必须执行 `okk site remove <名称> --purge`，并手动输入实例名确认；程序先把 SQL 和站点文件备份到 `/var/lib/okkk-deploy/trash/`，再删除原数据。

## M2 运行环境与多站点

- MariaDB root 保持 unix_socket 认证；删除匿名用户、远程 root 与 test 数据库。
- MariaDB 低内存配置独立写入 `99-okkk-low-mem.cnf`：buffer pool 64M、max_connections 30、关闭 performance_schema。
- PHP-FPM 自动识别版本；停用发行版默认 www 池（保留为 `.okkk-disabled`），建立共用 `okkk` 池，socket 为 `/run/php/okkk-fpm.sock`，ondemand、最多 6 个 worker。
- 每个 WordPress 实例独立 `/var/www/<name>` 目录、数据库、数据库用户、随机密码、Caddy 片段和登记文件；所有站点共用一套 PHP-FPM 与 MariaDB 服务。WordPress 核心按语言缓存在 `/var/cache/okkk-deploy/wordpress/`，后续实例复用。
- 自动模式通过 WP-CLI 安装 WordPress、随机生成非 admin 用户名与强密码、设置固定链接和基础安全常量；凭据写入 root 专属文件，权限 0600。数据库密码通过标准输入传给 MariaDB，WordPress 密码通过短暂的私有 PHP 文件设置，不放入命令行参数。
- 当前 M2 交付 WordPress 多实例；Typecho 多实例已在 M5 补齐。

详细测试步骤见 [M2 验收清单](docs/M2-acceptance.md)。请在快照后的 Ubuntu 24.04 VPS 上至少创建两个 WordPress 站点，分别验证访问、后台登录、数据库隔离、下线保留和 purge 备份。

## M3 可选模块

```bash
okk install docker
XUI_DOMAIN=ui.example.com okk install xui
HY2_DOMAIN=hs.example.com okk install hysteria2
okk status docker
okk status xui
okk status hysteria2
okk ports
```

- Docker 使用官方 APT 仓库，合并日志轮转设置时保留现有 daemon.json 字段；全局卸载默认禁用。后续 Docker 应用必须仅绑定 `127.0.0.1`，避免 Docker 绕过 UFW。
- 3x-ui 使用上游安装器，随后随机重设面板账号、密码、Web 路径和端口，并要求面板监听 `127.0.0.1`。通过 Caddy HTTPS + Basic Auth 暴露面板；用户仍需登录面板启用 2FA，并手动创建 Reality 入站（TCP/RAW、Reality、uTLS chrome、Dest/SNI 按部署指南填写、客户端 Flow `xtls-rprx-vision`）。
- Hysteria2 使用官方安装器、自签证书与指纹、随机认证密码；UDP 8443 为真实监听端口，UDP 20000–40000 通过 UFW before.rules 标记块持久化跳跃到 8443。卸载仅停服务并回收规则，保留配置与证书。
- 安装 3x-ui 前先设置 `XUI_DOMAIN`，并确认 A 记录已解析到 VPS；3x-ui 安装器本身为上游交互流程；`XUI_PANEL_PORT`、`XUI_REALITY_PORT` 可自定义，`XUI_INSTALL_REF` 可固定到已审核的 tag/commit。Hysteria2 的 `HY2_PORT`、`HY2_HOP_START`、`HY2_HOP_END` 可自定义；需设置 `HY2_DOMAIN`，节点域名应为 DNS only 并解析到本机公网 IPv4。

实机步骤见 [M3 验收清单](docs/M3-acceptance.md)。端口跳跃、Reality 节点连通、Docker daemon 与重启持久性必须在快照后的 Ubuntu 24.04 VPS 验证。

## magpie AI 网关（可选）

```bash
okk 56      # 默认 ai.<主域名>（等价于 okk install magpie）
```

随一键部署安装：交互菜单里回答 y，或在 `/etc/okkk-deploy/config.env` 设置 `DEPLOY_MAGPIE=1`。

- 访问链接、接口地址和网关密钥：`okk creds magpie`（不要发给别人）。
- 接口地址 `https://ai.<主域名>/v1`，以网关密钥作为 API Key。
- 数据在 `/opt/okkk/apps/magpie/data`，随每日备份打包（备份时容器短暂停止）。
- 更新 `okk update magpie`（失败换回旧镜像）；卸载 `okk uninstall magpie`（保留数据）。
- 用过 magpie 仓库 `deploy/install.sh` 的机器：直接执行 `okk 56` 接管，数据复制过来，原目录保留。单独安装时沿用旧域名；随一键部署安装时，请在配置里填 `MAGPIE_DOMAIN=旧域名`。
- 内存上限 512m；1G 机器不建议和全部应用同时安装。

## New API 与 Notes（可选）

```bash
okk 68      # New API，默认 api.<主域名>（等价于 okk install newapi）
okk 69      # Notes，默认 ns.<主域名>（等价于 okk install notes）
```

还没有配置过时，会询问域名和 Cloudflare API Token（控制台 → My Profile → API Tokens → 模板 “Edit zone DNS”，不是 Global API Key），随后自动添加解析、安装并申请证书。账号用 `okk creds newapi` / `okk creds notes` 查看。

随一键部署安装：在交互菜单里回答 y，或在 `/etc/okkk-deploy/config.env` 设置 `DEPLOY_NEWAPI=1`、`DEPLOY_NOTES=1`。

| 项目 | New API | Notes |
| --- | --- | --- |
| 运行方式 | Docker（镜像取自 Eystasy/new-api 的 Release，仅 x86_64） | systemd `notes`，Node.js 22+，本机构建 |
| 监听 | 127.0.0.1:3000 | 127.0.0.1:1234 |
| 数据 | `/opt/okkk/apps/newapi/data` | `/var/lib/notes/db.sqlite` |
| 更新 | `okk update newapi` | `okk update notes` |
| 卸载 | `okk uninstall newapi`（保留数据） | `okk uninstall notes`（保留数据） |

已经用两个仓库自带脚本装过的机器：直接执行 `okk 68` / `okk 69` 即可接管。Notes 沿用原数据库和账号；New API 从 `/opt/new-api` 复制数据（原目录保留，确认无误后自行删除）。原 Caddy 片段改名为 `*.pre-okkk`，旧的 `newapi` / `notes` 快捷命令停用。手动用官方 docker-compose（PostgreSQL）部署的实例不会自动迁移。

构建 Notes 网页端较吃内存，小内存机器请先配置 Swap（`okk 21`）。

## 环境检测页（可选）

```bash
okk 46      # 或 okk install checkpage
```

确认或改写域名（默认 `check.<主域名>`），之后自动添加解析、配置 Caddy 并申请证书。页面在 `web/check/index.html`，改完执行 `okk update checkpage`。接口 `/api/info` 由 `okkk-check` 服务提供（127.0.0.1:8790），向 ip-api.com 查询访问者 IP，失败时改用 db-ip.com；不记录访问日志。一键部署时设置 `DEPLOY_CHECKPAGE=1`。

## Swap 大小

默认总量为内存（向上取整到整 G）的 2 倍，最大 8G，受磁盘剩余空间限制，结果总是偶数：1G 内存为 2G，2G 内存为 4G。已有的 Swap 计入总量，只补差额，并写入 `/etc/fstab` 开机启用。设置 `SWAP_SIZE_GB` 可指定其他值。

## M4 Docker 应用

```bash
# 可只设置 BASE_DOMAIN，自动生成 up/kuma/vault/memo/link 子域名；也可分别配置各应用域名。
okk install nezha
okk install vaultwarden
okk install memos
okk install kuma
okk install linkding
okk status nezha
okk uninstall memos
```

- 哪吒、Uptime Kuma、Vaultwarden、Memos、linkding 均为独立模块、独立 Compose project，数据分别保存在 `/opt/okkk/apps/<模块>/data`。
- 每个应用有独立 Compose 文件和 `.env`，容器内存上限分别为 192m（Nezha）、384m（Kuma）、192m（Vaultwarden）、192m（Memos）、256m（linkding）。Kuma 与 linkding 较占内存，建议最后安装；available memory 低于 500 MiB 时会警告并要求确认。
- 应用端口只绑定 `127.0.0.1`，公网通过 Caddy HTTPS 域名访问。Docker 应用不需要额外开放公网容器端口。
- linkding 初始管理员用户名 `admin`，随机密码写入 root 凭据文件，可用 `okk creds linkding` 查看。使用普通 linkding 镜像，不使用 `-plus`。
- Vaultwarden 首次安装允许注册；注册自己的账号并启用 TOTP 后，执行 `okk vaultwarden signups off` 关闭公开注册。Memos 第一个账号成为管理员，之后需在应用设置里手动关闭公开注册。
- 哪吒初次登录后立即更改凭据，并配置 Agent 地址及 TLS；Memos 第一个账号成为管理员，公开注册需要在应用设置里手动关闭；Uptime Kuma 初次访问创建管理员，并配置监控和证书到期通知。
- `okk uninstall <模块>` 只移除对应容器和 Caddy 片段，保留 Compose 文件、`.env`、数据和凭据；Docker Engine 不会因卸载单个应用而删除。

详细步骤见 [M4 验收清单](docs/M4-acceptance.md)。M4 的真实镜像拉取、Caddy 证书、各应用登录、端口监听和数据保留仍需在测试 VPS 验收。

## 目录

- `install.sh`：仓库安装引导
- `okk`：命令入口和菜单
- `lib/`：公共函数、数据库与站点登记
- `modules/core/`：Swap、trim、base、Caddy
- `modules/runtime/`：PHP-FPM + MariaDB、Docker Engine
- `templates/compose/`：五个独立 Docker 应用模板
- `modules/sites/`：WordPress 多实例
- `modules/apps/`：3x-ui、Hysteria2、哪吒、Uptime Kuma、Vaultwarden、Memos、linkding
- `tests/`：Bats 测试
- `CHANGELOG.md` / `LICENSE`：版本变更记录与 MIT 许可证
- `.github/workflows/ci.yml`：CI 静态检查与测试

## 安全说明

- 真实配置放在 `/etc/okkk-deploy/config.env`，不提交仓库。
- 站点登记文件位于 `/etc/okkk-deploy/sites.d/`，目录 0700、文件 0600。
- 凭据默认写入 `/root/okkk-credentials.txt`，权限 0600。
- 修改系统配置前备份；遇到非 okkk 管理的同名配置时拒绝覆盖。
- WordPress 下载通过 HTTPS；WP-CLI 的 `core download` 会校验 WordPress 核心文件校验和。WP-CLI PHAR 本身目前仅做 HTTPS 下载及 PHP 可执行性检查，尚未完成独立签名校验。
- 真实 PHP-FPM、MariaDB、ACME 证书、双站点隔离、Docker 服务、3x-ui 面板、Reality 入站、Hysteria2 端口跳跃、五个 Docker 应用和重启持久性必须在快照后的 Ubuntu 24.04 VPS 验收。


## M5：Typecho 与运维工具

M5 增加 Typecho 多实例、服务器级备份/恢复、SSH 密钥登录加固、Bark 通知，并完善运维命令。

### Typecho

```bash
okk site add --type typecho --name web --domain web.example.com --title "My Blog" --email admin@example.com
okk site list
okk site remove web
```

Typecho 文件、独立 MariaDB 数据库、Caddy 片段和凭据由工具准备；浏览器安装向导由用户完成。默认 `site remove` 只下线并保留数据；`--purge` 会先导出数据库和站点文件。

### 备份与恢复

配置 rclone（远端桶密钥只通过 `rclone config` 输入），然后在 `/etc/okkk-deploy/config.env` 设置 `BACKUP_REMOTE` 与 `BACKUP_REMOTE_PATH`：

```bash
okk install backup
okk backup run
okk backup restore /var/lib/okkk-deploy/backups/<timestamp>
```

备份包括 MariaDB 全库、站点文件、Caddy 证书/配置、PHP/MariaDB/Docker 配置、面板/SSH 配置、Docker 应用数据和 manifest；Docker Compose 项目备份时短暂停止对应容器。每天 03:30 执行，本地保留 7 天，配置远端后保留 30 天。恢复前必须输入 `RESTORE`，并先生成当前数据库保护快照。恢复操作会覆盖备份内的系统路径，请在维护窗口并优先在测试机演练。

### SSH 加固

```bash
okk install ssh-hardening
okk ssh-hardening rollback
```

仅在 `/root/.ssh/authorized_keys` 非空、并且用户已在新 SSH 窗口验证密钥登录后才允许加固。需完整输入 `yes`；工具先备份原 drop-in、执行 `sshd -t`，再 reload。当前 SSH 会话必须保持打开。回滚命令恢复原配置。

### Bark

```bash
okk install bark
okk notify "服务器通知测试"
```

设备 Key 保存在权限 600 的全局配置与 root 凭据文件中。doctor 与备份失败可触发通知；通知不得携带密码或令牌。Bark 使用外部服务，服务器整体离线时无法发送通知。

### 运维命令

```bash
okk status [模块]
okk doctor
okk update [模块]
okk uninstall <模块>
```

`okk update` 默认更新已安装 Docker 应用；Docker Engine 由系统包管理器维护。卸载运维模块不会删除历史备份档案。

详细真机验收见 [docs/M5-acceptance.md](docs/M5-acceptance.md)。


## M6：发布收尾

M6 完成 README 与运维文档收口、卸载/回滚边界梳理、版本命令、发布归档与 SHA-256 校验。

### 版本与支持范围

```bash
okk version
okk --help
```

- 当前版本：`1.4.0`。
- 官方基准：Ubuntu 24.04、systemd、Bash 5、root；其他系统不属于 v1 的已验证支持范围。
- 不提供“一键卸载整台服务器”。基础依赖可能被多个模块共享，相关卸载命令会拒绝执行或提示人工处理。
- 本项目不会自动改 SSH 端口；SSH 加固必须先验证独立密钥会话。

### 卸载与回滚原则

| 对象 | 默认行为 | 数据/回滚边界 |
| --- | --- | --- |
| WordPress / Typecho 站点 | `okk site remove NAME` 只下线 | 文件与数据库保留；`--purge` 前导出到 trash 并要求输入实例名确认 |
| Nezha / Kuma / Vaultwarden / Memos / linkding | 卸载单个应用 | 停止并移除该应用容器与代理片段；Compose、环境文件、数据与凭据保留 |
| 3x-ui / Hysteria2 | 停止服务并回收管理的入口规则 | 面板/节点配置与证书保留；按模块手册重新安装或恢复 |
| 备份 | 移除每日 cron | 本地备份、rclone 配置保留 |
| SSH 加固 | 卸载即回滚 | 恢复加固前 drop-in；`sshd -t` 通过后 reload |
| Bark | 移除设备 Key 配置 | 不影响其他模块；重新安装需重新配置设备 Key |
| Docker Engine / PHP-MariaDB / Caddy / base | 不自动卸载 | 可能被站点和应用共享，拒绝自动删除以保护数据与远程访问 |

### 发布包校验

发布 ZIP 与 SHA-256 文件应来自同一源码提交。下载后执行：

```bash
sha256sum -c okkk-deploy-v1.4.0.zip.sha256
```

仓库维护者在最终提交并创建标签后，可运行 `scripts/build-release.sh v1.4.0` 生成干净源码 ZIP 和校验文件；脚本要求 Git 工作区干净，并从标签内容构建。

Git 标签 `v1.4.0` 应指向发布提交；不要把 `/etc/okkk-deploy/config.env`、`.env`、凭据、备份、SSH 私钥或运行状态文件提交到仓库。

### 验收文档

- [M0 验收](docs/M0-acceptance.md)
- [M1 验收](docs/M1-acceptance.md)
- [M2 验收](docs/M2-acceptance.md)
- [M3 验收](docs/M3-acceptance.md)
- [M4 验收](docs/M4-acceptance.md)
- [M5 验收](docs/M5-acceptance.md)
- [M6 发布与回滚验收](docs/M6-acceptance.md)

M0–M6 的静态检查和模拟测试不等同于真实 VPS 验收。真实证书签发、站点登录、代理连通、备份异地上传/恢复、SSH 新窗口验证与 Bark 推送，仍须按各清单在快照后的测试 VPS 上执行。
