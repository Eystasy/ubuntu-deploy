# M4 Docker 应用验收清单

适用环境：快照后的 Ubuntu 24.04 VPS，root，systemd；先完成 M1 的 Caddy 和 M3 的 Docker。

## 1. 域名与配置

在 `/etc/okkk-deploy/config.env` 设置 `BASE_DOMAIN=example.com`，或分别设置：

- `NEZHA_DOMAIN=up.example.com`
- `KUMA_DOMAIN=kuma.example.com`
- `VAULTWARDEN_DOMAIN=vault.example.com`
- `MEMOS_DOMAIN=memo.example.com`
- `LINKDING_DOMAIN=link.example.com`

为每个域名配置 A 记录。模块检查域名存在 A 记录；Caddy 证书签发还要求 80/443 可达。若使用 Cloudflare 橙云，证书验证和反代需在真实环境验证。

## 2. 独立安装

```bash
okk install nezha
okk install vaultwarden
okk install memos
# 观察内存后再装较重的两个
okk install kuma
okk install linkding
```

每个应用单独位于 `/opt/okkk/apps/<应用>/`，拥有独立 `compose.yaml`、`.env` 和 `data/`；各自独立 Compose project。所有发布端口必须是 `127.0.0.1`，不得绑定 `0.0.0.0`。

## 3. 首次初始化

- 哪吒：打开 `https://up.example.com/dashboard`，按部署指南首次账号初始化并立即修改默认凭据；设置 Agent 对接地址 `up.example.com:443` 并启用 TLS；复制面板生成的 Linux Agent 安装命令，在需要监控的主机上执行。
- Vaultwarden：打开 `https://vault.example.com`，先注册自己的账户并启用 TOTP，然后执行 `okk vaultwarden signups off`。确认注册入口关闭。
- Memos：打开 `https://memo.example.com`，第一个账号成为管理员；在系统/成员设置中关闭公开注册。
- Uptime Kuma：打开 `https://kuma.example.com`，创建管理员账号，添加 HTTP(s) 监控并启用证书到期通知。Kuma 与被监控网站同机，整机宕机时它也无法告警，另配外部监控。
- linkding：打开 `https://link.example.com`，用户名默认为 `admin`；运行 `okk creds linkding` 查看随机初始密码。使用普通 `sissbruecker/linkding` 镜像，不使用耗内存的 `-plus`。

## 4. 验收

```bash
okk status
okk doctor
okk ports
docker compose --project-name okkk-nezha -f /opt/okkk/apps/nezha/compose.yaml ps
ss -lntp | grep -E '8008|3001|8081|5230|9090'
```

- 五个应用可独立安装、独立运行、独立下线。
- 通过各自 HTTPS 域名访问成功。
- `ss` 显示的应用监听端口均为 `127.0.0.1`，公网无法直接访问这些端口。
- `docker stats --no-stream` 中各容器内存受 `mem_limit` 限制；2C2G 机器优先装哪吒、Vaultwarden、Memos，Kuma 和 linkding 最后安装，安装前 available memory 低于 500 MiB 会警告并要求确认。
- `okk uninstall <模块>` 后该应用容器和 Caddy 入口被移除，但 `/opt/okkk/apps/<模块>/data` 与配置仍保留。
- 再次 `okk install <模块>` 能复用原数据目录；不要手工删除数据目录，除非已经另行备份。

## 5. 回滚

`okk uninstall <模块>` 执行 Compose `down`（不带 `-v`），移除该应用的 Caddy 片段和登记文件，保留 Compose 文件、`.env`、数据与凭据。Docker Engine 本身不会随应用卸载而删除。
