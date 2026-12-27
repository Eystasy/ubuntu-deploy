# M0 骨架验收

## 范围

M0 交付仓库骨架、安装引导、`okk` 菜单/命令分发、公共库基础 API、模块接口占位、CI 与测试框架。M0 不安装软件包、不修改防火墙/SSH/systemd/Caddy，也不部署站点或应用。

## 本地检查

```bash
find . -type f \( -name '*.sh' -o -name okk \) -print0 | xargs -0 -r -n1 bash -n
shellcheck install.sh okk lib/*.sh modules/core/*.sh
bats tests
sudo bash install.sh --dry-run
printf '0\n' | bash okk --dry-run
```

## 测试 VPS 验收

在 Ubuntu 24.04 测试 VPS 快照后，以 root 执行：

1. `bash install.sh --dry-run`：只显示计划，不创建目录、不下载仓库、不改系统。
2. `bash install.sh --repo <真实 Git URL> --ref <分支或标签>`：下载到 `/opt/okkk-deploy`，创建配置与状态目录及 `/usr/local/bin/okk`，然后进入菜单。
3. 菜单显示 M0 主菜单，输入 `0` 正常退出。
4. `okk status`、`okk doctor`、`okk creds` 可执行。
5. `okk install swap --dry-run` 只显示当前阶段提示，不执行 swap 操作。
6. 重复运行安装器不会覆盖已有 `/etc/okkk-deploy/config.env`。

## 验收边界

CI 可验证 Bash 语法、ShellCheck、Bats 单元测试和干跑。M0 不代表 swap、UFW、Caddy、PHP/MariaDB 等真实系统模块已经实现；这些属于 M1/M2。
