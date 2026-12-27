# M3 实机验收清单

基准：Ubuntu 24.04、systemd、root。先创建 VPS 快照；确认云防火墙 SSH 管理端口可用。

## Docker Engine

- [ ] `okk install docker` 使用 Docker 官方 APT 仓库安装 Engine、Compose、Buildx。
- [ ] 重跑安装无重复源、无服务中断或配置损坏。
- [ ] `/etc/docker/daemon.json` 保留原有未知字段，并设置 json-file 日志 `10m`、`3` 份。
- [ ] `docker info` 与 `docker compose version` 正常。
- [ ] 后续应用 Compose 的所有 published ports 均绑定 `127.0.0.1`，不得使用 `0.0.0.0`。
- [ ] Docker 不提供全局自动卸载，先逐应用移除并备份数据。

## 3x-ui + Xray

- [ ] 配置 `XUI_DOMAIN`，A 记录指向 VPS 公网 IPv4，80/443 可达。
- [ ] `okk install xui` 下载并运行官方安装器；完成交互安装后由 okk 重设随机面板账号、密码、Web 路径和端口。
- [ ] `x-ui setting -getListen` 显示 `127.0.0.1`；`ss -ltnp` 确认面板端口仅绑定 loopback。
- [ ] Caddy 通过 HTTPS 反代；访问前先通过 Basic Auth；凭据只写入 root 权限凭据文件。
- [ ] 登录面板后启用 2FA；手工创建 VLESS + Reality + TCP 入站，默认建议 4443/tcp（可通过 `XUI_REALITY_PORT` 调整）：传输 TCP/RAW、安全 Reality、uTLS chrome、Dest `www.microsoft.com:443`、SNI `www.microsoft.com`、Short IDs 自动生成、客户端 Flow `xtls-rprx-vision`。
- [ ] 客户端 Reality 节点可连通；云安全组放行 4443/tcp。

## Hysteria2

- [ ] 设置 `HY2_DOMAIN`，A 记录解析到本机；`okk install hysteria2` 安装官方服务，生成独立自签证书、随机密码与 SHA256 指纹。
- [ ] `/etc/hysteria/config.yaml` 与私钥权限正确，`hysteria-server` 为 active。
- [ ] UFW 放行默认 UDP 8443 与 UDP 20000–40000（分别由 `HY2_PORT`、`HY2_HOP_START`、`HY2_HOP_END` 控制）。
- [ ] `/etc/ufw/before.rules` 只存在一份 `okkk:hysteria2-nat` 标记块，规则把跳跃端口 REDIRECT 到 `HY2_PORT`。
- [ ] `ufw reload` 成功；重启 VPS 后 NAT 规则仍存在。
- [ ] 客户端分别用 UDP 8443 和端口跳跃范围连接成功；使用证书指纹校验。
- [ ] 重跑安装无重复规则；`okk uninstall hysteria2` 停服务、回收规则，但保留配置和证书。

## 端口摘要

| 服务 | 协议/端口 | 说明 |
|---|---|---|
| 3x-ui / Reality | TCP 4443 | 4443 是 Reality 入站建议端口；3x-ui 面板仅本机监听 |
| Hysteria2 | UDP 8443 | 默认实际监听端口（可配置） |
| Hysteria2 hopping | UDP 20000–40000 | UFW before.rules 持久化 DNAT/REDIRECT |
| Caddy | TCP 80/443、UDP 443 | 面板 HTTPS 入口与 ACME |

云厂商安全组需手动同步开放上述端口；`okk ports` 仅列出建议项，不会修改云厂商规则。
