# Changelog

## Unreleased

- 新增可选应用 magpie AI 网关（`okk 56`，ai 子域名），可接管其自带脚本装过的实例。
- 修复 IPv6 不通的服务器上 Cloudflare 解析检查长时间无响应：3 秒连不上即改用 IPv4（`CF_IPV6_TIMEOUT` 可调），并显示每个域名的处理进度。
- 默认子域名调整：3x-ui 面板由 xui 改为 ui，Hysteria2 节点由 hy 改为 hs。已按旧默认值部署的机器，请在 config.env 中显式填写 XUI_DOMAIN、HY2_DOMAIN。

## [1.4.0] - 2026-12-28

- 新增 OKKK 大字横幅。
- 新增可选的环境检测页（`okk 46`，check 子域名）。
- 修复 Swap 因取整多建 1G（出现 3G、5G）；默认总量改为偶数，并保证原有 Swap 开机启用。
## [1.3.0] - 2026-12-28

- 新增可选应用 New API（`okk 68`，api 子域名）和 Notes（`okk 69`，ns 子域名），可接管上游脚本装过的实例。
- 原 67/68 两个 Vaultwarden 注册开关合并为 67。
- 本机备份与恢复包含 Notes 数据；Caddy 模块不覆盖被锁定版本的 Caddy。
- 首次运行引导配置；安装方式可选完整 / 不含 Docker / 自定义
- 确认提示统一为 y/n 并标明回车默认值，危险操作需完整输入 yes
- 查看凭据显示 Hysteria2 分享链接
- WARP 内存守护
- 3x-ui 自动创建 VMess 等节点

## [1.2.0] - 2026-12-26

- 一键部署：`okk init` 向导 / `okk check` 预检 / `okk deploy` 按序执行，可重复运行，结束给出耗时与结果。
- 账号密码可预设（`ADMIN_USER` / `ADMIN_PASSWORD` 及各服务单独项），留空随机生成。
- 自动化：3x-ui 非交互安装并创建 Reality 入站、Typecho 命令行安装、哪吒改默认密码、Memos 建管理员、WARP 模块与 Hysteria2 分流、可选 Cloudflare DNS、镜像并行预拉取。
- 菜单全部编号，支持 `okk 14`、`okk 8 8`；新增 `okkk` 别名。
- 新增“系统维护”菜单，内置 `modules/tools/vps.sh`。
- 修复：模块中途出错仍继续执行并可能记为 installed（Bash 在 `||` 中忽略子 shell 的 `set -e`）。
- 修复：Hysteria2 重跑覆盖手动添加的 `outbounds` / `acl`。
- 修复：vps.sh 在装过 okk 的新机器上误判“已有部署”，以及用备份里的旧版 okk 覆盖当前版本。
- 配置文件改为按字面读取（不再 `source`），支持 Windows 换行。

## [1.0.1] - 2026-12-21

对照开发文档对 M0–M6 全面复查后的修复版（整合 M3-fixed 与 M2/M1-fixed 参考修复）。

- 配置：环境变量/`--set KEY=VAL` 优先于 config.env，空模板项不再覆盖；未知全局参数报错。
- 菜单与模块隔离执行：模块失败只记 `failed` 并返回菜单，不再带走整个进程；`&&` 串联不再吞掉 set -e。
- Swap：达标重跑不新建、扩容只补差额、fstab 保留全部条目、创建失败清理半成品。
- Base：识别全部 SSH 端口（配置/监听/当前会话）、启用 UFW 前补放行已装模块、fail2ban 写端口并 restart、补 nftables。
- Caddy：校验/重载失败显式返回并回滚片段；包默认 Caddyfile 可识别替换；主文件可更新 ACME 邮箱。
- 站点：子 shell + EXIT trap 回滚（die/return/set -e 三种失败）、`site enable` 重新上线、`--redirect-root` 根域名跳转、WP-CLI SHA512 校验、多 A 记录 DNS 预检、Typecho 安装向导可访问、凭据一次一区块且仅终端显示一次。
- Docker：daemon.json 强制 json-file 10m×3 且保留未知字段；达标重跑不重启；应用 data 不再递归 chown；域名变更同步 .env。
- 3x-ui/Hysteria2：端口十进制校验、多 A 记录、Basic Auth 密码经 stdin 不进 argv、NAT 规则文件可覆盖（测试）。
- 备份：无 Docker 项目不报错、单 EXIT trap 恢复容器并通知、保留清理只删时间戳目录；Bark Key 不进 argv；SSH 加固重跑保留首次备份并检查 Include。
- 质量门：ShellCheck -x 全绿、shfmt 格式化、CI 恢复 shfmt/Compose 回环/gitleaks 检查；Bats 62 项（含 20 项回归）。

## [1.0.0] - 2026-12-21

首个完整版本，覆盖 M0–M6。

- 模块化 Bash CLI、菜单、状态与健康检查。
- Swap、服务器精简、基础环境、Caddy、PHP-FPM 与 MariaDB。
- WordPress / Typecho 多实例站点管理。
- Docker Engine、3x-ui、Hysteria2。
- Nezha、Uptime Kuma、Vaultwarden、Memos、linkding 独立部署。
- 服务器备份/恢复、SSH 密钥登录加固/回滚、Bark 通知。
- 增加版本标识、发布校验说明和 M6 运维验收清单。

> 说明：v1.0.0 的静态与模拟测试不代表已完成所有 VPS 实机验收。
