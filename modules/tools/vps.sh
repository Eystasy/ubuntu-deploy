#!/usr/bin/env bash
# VPS 维护面板：检测 / 备份 / 清理 / 还原。用法：bash vps.sh [detect|backup|clean|restore]
# 由 okk 的“系统维护”菜单调用，也可单独复制到服务器使用。
# shellcheck disable=SC2010,SC2013,SC2015,SC2028,SC2155,SC2317,SC2329
[[ $EUID -eq 0 ]] || {
  echo "请用 root 运行：sudo bash $0"
  exit 1
}
umask 077
BASE=/root/vps-backups
has() { command -v "$1" >/dev/null 2>&1; }
sec() { printf '\n========== %s ==========\n' "$1"; }

report() {
  sec "系统"
  grep PRETTY_NAME /etc/os-release
  uname -rm
  free -h
  df -h -x tmpfs -x devtmpfs -x overlay

  sec "okkk-deploy 模块状态"
  for f in /var/lib/okkk-deploy/state/*.state; do
    [[ -f $f ]] && printf '%-18s %s\n' "$(basename "$f" .state)" "$(cat "$f")"
  done
  sec "okkk 登记的网站 / 应用域名"
  grep -HE '^(SITE_TYPE|SITE_DOMAIN|SITE_DIRECTORY|APP_DOMAIN|APP_DIRECTORY)=' \
    /etc/okkk-deploy/sites.d/*.env /etc/okkk-deploy/apps.d/*.env 2>/dev/null

  sec "代理与网络组件"
  for b in hysteria xray sing-box warp-cli warp-go wireproxy wg caddy nginx docker mariadb psql redis-server php node python3 rclone tailscale; do
    has "$b" && printf '%-14s %s\n' "$b" "$(command -v "$b")"
  done
  [[ -x /usr/local/x-ui/x-ui ]] && echo "3x-ui          /usr/local/x-ui"
  has warp-cli && warp-cli status 2>/dev/null
  ip -br link | grep -Ei 'warp|wg|tun' || true

  sec "正在运行的服务"
  systemctl list-units --type=service --state=running --no-legend --plain | awk '{print $1}'
  sec "开机自启的服务"
  systemctl list-unit-files --type=service --state=enabled --no-legend | awk '{print $1}'
  sec "手动添加的 systemd 单元和覆盖文件"
  find /etc/systemd/system -type f 2>/dev/null

  sec "监听端口"
  ss -tulpnH | awk '{print $1, $5, $NF}'
  sec "防火墙"
  has ufw && ufw status

  if has docker; then
    sec "Docker 容器"
    docker ps -a --format '{{.Names}} | {{.Image}} | {{.Status}}'
    sec "Docker 数据挂载"
    docker ps -aq | xargs -r docker inspect -f '{{.Name}}{{range .Mounts}} [{{.Type}}: {{.Source}} -> {{.Destination}}]{{end}}'
  fi
  if has mariadb; then
    sec "数据库"
    mariadb -Nse 'SHOW DATABASES' 2>/dev/null
  fi

  sec "手动安装的 apt 软件包"
  apt-mark showmanual
  sec "第三方软件源"
  ls /etc/apt/sources.list.d/
  sec "apt 之外安装的东西"
  ls -l /usr/local/bin /usr/local/sbin /opt 2>/dev/null
  has snap && snap list 2>/dev/null
  has npm && npm ls -g --depth=0 2>/dev/null
  has pipx && pipx list --short 2>/dev/null

  sec "网站和用户目录"
  du -sh /var/www/* /home/* /root /opt/* /srv/* 2>/dev/null
  sec "定时任务（贴给别人前检查里面有没有 token）"
  for u in $(cut -d: -f1 /etc/passwd); do
    c=$(crontab -l -u "$u" 2>/dev/null | grep -v '^#') && printf -- '--- %s ---\n%s\n' "$u" "$c"
  done
  ls /etc/cron.d
  systemctl list-timers --no-pager --no-legend
}

do_detect() {
  local out="/root/vps-report-$(date +%Y%m%d-%H%M%S).txt"
  report 2>&1 | tee "$out"
  echo
  echo "报告已保存：$out"
}

sqlite_copy() {
  [[ -f $1 ]] || return 0
  python3 -c 'import sqlite3,sys
a,b=sqlite3.connect(sys.argv[1]),sqlite3.connect(sys.argv[2])
a.backup(b); b.close(); a.close()' "$1" "$2"
}

# 整个函数在子 shell 里运行：出错即退出，并恢复停掉的服务
do_backup() (
  set -Eeuo pipefail
  ts=$(date +%Y%m%d-%H%M%S)
  dir="$BASE/$ts"
  mkdir -p "$dir"
  running=()
  services=()
  ok=0
  finish() {
    ((${#running[@]})) && docker start "${running[@]}" >/dev/null
    ((${#services[@]})) && systemctl start "${services[@]}"
    rm -rf "$dir"
    ((ok)) || echo "!!! 备份失败，请把上面的错误发出来。" >&2
  }
  trap finish EXIT

  echo "[1/5] 生成清单"
  report >"$dir/report.txt" 2>&1 || true
  apt-mark showmanual >"$dir/apt-manual.txt"

  echo "[2/5] 导出数据库"
  if has mariadb-dump && systemctl is-active --quiet mariadb; then
    mariadb-dump --all-databases --single-transaction --routines --events --triggers | gzip >"$dir/mariadb-all.sql.gz"
  fi
  sqlite_copy /etc/x-ui/x-ui.db "$dir/x-ui.db"
  sqlite_copy /var/lib/notes/db.sqlite "$dir/notes.db"

  echo "[3/5] 暂停容器和服务"
  paths=()
  for p in etc root home opt srv usr/local usr/share/keyrings var/www var/lib/caddy var/lib/okkk-deploy \
    var/lib/docker/volumes var/lib/cloudflare-warp var/spool/cron \
    var/lib/envcheck var/lib/notes var/lib/fcc var/backups/notes; do
    [[ -e /$p ]] && paths+=("$p")
  done
  if has docker; then
    mapfile -t running < <(docker ps -q)
    ((${#running[@]})) && docker stop "${running[@]}" >/dev/null
  fi
  for s in notes fcc; do
    if systemctl is-active --quiet "$s" 2>/dev/null; then services+=("$s"); fi
  done
  ((${#services[@]})) && systemctl stop "${services[@]}"

  echo "[4/5] 打包文件"
  rc=0
  tar --numeric-owner -czpf "$dir/files.tar.gz" \
    --exclude=root/vps-backups --exclude='root/vps-restore.*' --exclude=root/.cache \
    --exclude='home/*/.cache' --exclude=var/lib/fcc/.cache --exclude=var/lib/okkk-deploy/backups \
    -C / "${paths[@]}" || rc=$?
  ((rc <= 1))

  echo "[5/5] 校验并合并"
  gzip -t "$dir"/*.gz
  name="vps-backup-$ts.tar"
  tar -cf "$BASE/$name" -C "$BASE" "$ts"
  (cd "$BASE" && sha256sum "$name" >"$name.sha256")
  ok=1
  ip=$(hostname -I 2>/dev/null | awk '{print $1}' || true)
  echo
  ls -lh "$BASE/$name"
  cat "$BASE/$name.sha256"
  echo
  echo "现在到电脑的 PowerShell 里下载："
  echo "  mkdir D:\\vps-backup"
  echo "  scp \"root@${ip:-服务器IP}:$BASE/$name*\" D:\\vps-backup\\"
)

do_clean() (
  set -u
  R="${CLEAN_ROOT:-/root}"
  T="${CLEAN_TMP:-/tmp}"
  cd "$R" || exit 1
  shopt -s nullglob

  items=(
    notes-web.bak notes-web.bak-* notes-web.v42.bak notes-build notes-server.mjs.bak
    envcheck envcheck-v2 envcheck-v3 envcheck-*.zip
    notes.caddy.bak fcc.caddy.bak
    curl 'done'
    vps-detect.sh vps-backup.sh vps-backup-v2.sh vps-clean*.sh vps-report-*.txt
    .cache .npm .wp-cli/cache
  )
  if [[ -e openlist || -e openlist.tar.gz ]]; then
    read -r -p "是否连 openlist 一起删除？[y=是 / n=否，回车=否] " o
    [[ $o == [yY] || $o == yes ]] && items+=(openlist openlist.tar.gz)
  fi

  # /tmp 里只删这些，系统目录（systemd-private-*、snap-private-tmp、.X11-unix 等）不动
  for f in "$T"/notes-app-*.zip "$T"/notes-v4.2.zip "$T"/notes-server.mjs "$T"/server.mjs \
    "$T"/notes-web-dist.tar.gz "$T"/web-dist.tar.gz "$T"/notes-deploy "$T"/notes-src \
    "$T"/node-compile-cache "$T"/tmp.4WtU6LzPJ0; do
    items+=("$f")
  done

  list=()
  for i in "${items[@]}"; do
    [[ -e $i ]] || continue
    if [[ $i == /* ]]; then p=$i; else p="$R/$i"; fi
    # curl 和 done 只删空文件
    if [[ $i == curl || $i == 'done' ]] && [[ -s $i ]]; then
      echo "跳过（非空文件）：$p"
      continue
    fi
    # 被服务、定时任务、Caddy 引用，或正在被程序使用的，不删
    if grep -rqE -- "${p//./\\.}([^A-Za-z0-9._-]|\$)" /etc/systemd/system /etc/cron* /etc/caddy 2>/dev/null; then
      echo "跳过（配置里有引用）：$p"
      continue
    fi
    if [[ ${i##*/} != .* ]] && ls -l /proc/[0-9]*/cwd /proc/[0-9]*/exe 2>/dev/null | grep -qE -- "-> ${p//./\\.}(/|\$)"; then
      echo "跳过（正在运行）：$p"
      continue
    fi
    list+=("$i")
  done

  ((${#list[@]})) || {
    echo "没有可清理的内容。"
    exit 0
  }
  echo
  echo "将删除以下内容（不带路径的位于 $R）："
  du -shc -- "${list[@]}"
  read -r -p "确认删除请完整输入 yes（回车=取消）：" a
  [[ $a == yes ]] || {
    echo "已取消，什么都没删。"
    exit 0
  }
  latest=$(printf '%s\n' "$T"/notes-app-source-*.zip | sort -V | tail -n1)
  if [[ -f $latest ]]; then
    cp -- "$latest" "$R/" || {
      echo "复制最新源码包失败，停止清理。"
      exit 1
    }
    echo "已把 ${latest##*/} 复制到 $R"
  fi
  rm -rf -- "${list[@]}"
  echo "清理完成。"
  df -h /
)

# 只还原下面这些内容。网络、SSH、磁盘挂载、系统账号文件一律保留新机器自己的。
RESTORE_PATHS=(
  etc/okkk-deploy etc/caddy etc/php etc/mysql/mariadb.conf.d etc/docker etc/fail2ban/jail.d
  etc/x-ui etc/hysteria etc/notes etc/envcheck etc/fcc etc/default/x-ui etc/ufw etc/cron.d
  etc/sysctl.d/99-okkk-hysteria.conf etc/sysctl.d/99-okkk-network.conf
  opt/okkk-deploy opt/okkk opt/notes opt/envcheck opt/nezha usr/local/bin usr/local/x-ui
  var/www var/lib/caddy var/lib/okkk-deploy var/lib/cloudflare-warp var/lib/notes var/lib/fcc
  var/lib/envcheck var/backups/notes var/spool/cron/crontabs
  root/okkk-credentials.txt root/cert root/.acme.sh
)
SERVICES=(mariadb php8.3-fpm docker caddy hysteria-server x-ui warp-svc notes envcheck fcc
  nezha-agent nezha-agent-03d98bb okkk-check fail2ban cron okkk-warp-guard.timer)

do_restore() (
  set -Eeuo pipefail
  D="${VPS_TARGET:-}" # 仅测试用，正常为空
  shopt -s nullglob
  files=("$BASE"/vps-backup-*.tar)
  ((${#files[@]})) || {
    echo "没找到备份。请先把 .tar 和 .sha256 上传到 $BASE/"
    exit 1
  }
  for i in "${!files[@]}"; do echo "  $((i + 1))) ${files[i]##*/}"; done
  read -r -p "还原哪一个？输入序号：" n
  [[ $n =~ ^[1-9][0-9]*$ ]] && ((n <= ${#files[@]})) || {
    echo "序号无效"
    exit 1
  }
  f=${files[n - 1]}
  [[ -f $f.sha256 ]] || {
    echo "缺少 ${f##*/}.sha256，请一起上传。"
    exit 1
  }
  (cd "$BASE" && sha256sum -c "${f##*/}.sha256") || {
    echo "校验失败，请重新上传。"
    exit 1
  }

  echo
  echo "还原会覆盖网站、数据库、节点和服务配置，只应在【新装的 Ubuntu 24.04】上做。"
  local_states=("$D"/var/lib/okkk-deploy/state/*.state)
  if ((${#local_states[@]})); then
    echo "!!! 这台机器上已经有部署，还原会覆盖现有数据 !!!"
    read -r -p "确实要覆盖现有数据，请完整输入 yes（回车=取消）：" a
    [[ $a == yes ]] || {
      echo "已取消"
      exit 1
    }
    do_backup || {
      echo "现状备份失败，停止还原。"
      exit 1
    }
  fi
  read -r -p "开始还原请完整输入 yes（回车=取消）：" a
  [[ $a == yes ]] || {
    echo "已取消"
    exit 1
  }

  work=$(mktemp -d "$BASE/../vps-restore.XXXXXX" 2>/dev/null || mktemp -d)
  trap 'rc=$?; rm -rf "$work"; ((rc)) && echo "!!! 还原中断，请把上面的错误发出来。修好后可重新运行。" >&2' EXIT

  echo "[1/7] 解包"
  tar -xf "$f" -C "$work"
  src=$(echo "$work"/*/)
  s="$work/files"
  mkdir "$s"
  tar --numeric-owner -xzpf "$src/files.tar.gz" -C "$s"

  echo "[2/7] 添加软件源并安装软件"
  mkdir -p "$D/etc/apt/sources.list.d" "$D/etc/apt/keyrings" "$D/usr/share/keyrings"
  for k in "$s"/usr/share/keyrings/* "$s"/etc/apt/keyrings/*; do
    t="$D/${k#"$s"/}"
    [[ -e $t ]] || cp -a "$k" "$t"
  done
  for l in caddy-stable.list cloudflare-client.list docker.list nodesource.sources; do
    [[ -f $s/etc/apt/sources.list.d/$l ]] || continue
    for key in $(grep -ohE '/(usr/share|etc/apt)/keyrings/[A-Za-z0-9._-]+' "$s/etc/apt/sources.list.d/$l" || true); do
      [[ -e $D$key ]] || {
        echo "备份里缺少软件源密钥 $key。请在旧服务器用本面板重新备份。"
        exit 1
      }
    done
    cp -a "$s/etc/apt/sources.list.d/$l" "$D/etc/apt/sources.list.d/"
  done
  apt-get update
  mapfile -t pkgs < <(grep -Ev '^(linux-|grub|ubuntu-|init$|base-files|bash$|dash$|login$|hostname$|ncurses|bsdutils|diffutils|findutils|grep$|gzip$|tar$|util-linux)' "$src/apt-manual.txt")
  DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}" sqlite3 ufw

  echo "[3/7] 停止服务"
  for x in "${SERVICES[@]}"; do [[ $x == docker ]] || systemctl stop "$x" 2>/dev/null || true; done

  echo "[4/7] 创建服务账号并对应文件属主"
  for u in hysteria caddy notes fcc envcheck; do
    line=$(grep "^$u:" "$s/etc/passwd" || true)
    [[ -n $line ]] || continue
    id "$u" >/dev/null 2>&1 && continue
    useradd --system --user-group --no-create-home --home-dir "$(cut -d: -f6 <<<"$line")" --shell /usr/sbin/nologin "$u"
  done
  # 备份里只有数字 UID/GID，按旧系统的用户名换成新系统的编号
  python3 - "$s" "${RESTORE_PATHS[@]}" <<'PY'
import os, sys, pwd, grp
s = sys.argv[1]
def table(name, get):
    m = {}
    for line in open(os.path.join(s, 'etc', name)):
        p = line.split(':')
        try: m[int(p[2])] = get(p[0])
        except (KeyError, IndexError, ValueError): pass
    return m
um = table('passwd', lambda n: pwd.getpwnam(n).pw_uid)
gm = table('group', lambda n: grp.getgrnam(n).gr_gid)
def fix(path):
    st = os.lstat(path)
    u, g = um.get(st.st_uid, st.st_uid), gm.get(st.st_gid, st.st_gid)
    if (u, g) != (st.st_uid, st.st_gid):
        os.lchown(path, u, g)
        if not os.path.islink(path): os.chmod(path, st.st_mode & 0o7777)
for rel in sys.argv[2:]:
    top = os.path.join(s, rel)
    if not os.path.lexists(top): continue
    fix(top)
    if os.path.isdir(top) and not os.path.islink(top):
        for d, ds, fs in os.walk(top):
            for n in ds + fs: fix(os.path.join(d, n))
PY

  echo "[5/7] 复制文件"
  put() {
    [[ -e $s/$1 || -L $s/$1 ]] || return 0
    mkdir -p "$D/$(dirname "$1")"
    if [[ -d $s/$1 && ! -L $s/$1 ]]; then
      mkdir -p "$D/$1"
      cp -a --remove-destination "$s/$1/." "$D/$1/"
    else cp -a --remove-destination "$s/$1" "$D/$1"; fi
  }
  for p in "${RESTORE_PATHS[@]}"; do
    # 本机已装 okkk-deploy 时保留当前版本，不用备份里的旧程序覆盖。
    [[ $p == opt/okkk-deploy && -f $D/opt/okkk-deploy/okk ]] && continue
    put "$p"
  done
  for u in "$s"/etc/systemd/system/{x-ui,envcheck,hysteria-server,hysteria-server@,notes,fcc,nezha-agent*}.service "$s"/etc/systemd/system/x-ui.service.d "$s"/etc/systemd/system/warp-svc.service.d "$s"/etc/systemd/system/okkk-warp-guard.{service,timer} "$s"/etc/systemd/system/okkk-check.service; do
    put "${u#"$s"/}"
  done
  for pair in notes.db:var/lib/notes/db.sqlite x-ui.db:etc/x-ui/x-ui.db; do
    from="$src/${pair%%:*}"
    to="$D/${pair#*:}"
    if [[ -f $from && -f $to ]]; then
      cat "$from" >"$to"
      rm -f "$to-wal" "$to-shm"
    fi
  done

  echo "[6/7] 数据库、防火墙、服务"
  if [[ -f $src/mariadb-all.sql.gz ]]; then
    systemctl start mariadb
    gzip -dc "$src/mariadb-all.sql.gz" | mariadb
    mariadb -e 'FLUSH PRIVILEGES'
  fi
  port=$(sshd -T 2>/dev/null | awk '$1=="port"{print $2; exit}' || true)
  ufw allow "${port:-22}/tcp"
  ufw --force enable
  sysctl --system >/dev/null || true
  systemctl daemon-reload
  failed=()
  for x in "${SERVICES[@]}"; do
    systemctl cat "$x" >/dev/null 2>&1 || continue
    systemctl enable "$x" >/dev/null 2>&1 || true
    systemctl restart "$x" || failed+=("$x")
  done

  echo "[7/7] 启动 Docker 应用（会重新下载镜像）"
  # New API 的镜像不在镜像仓库里，需由 okk 从 Release 下载。
  if [[ -f $D/opt/okkk/apps/newapi/compose.yaml ]] && ! docker image inspect okkk-newapi:latest >/dev/null 2>&1; then
    "$D/usr/local/bin/okk" update newapi || failed+=(newapi-image)
  fi
  if [[ -f $D/opt/okkk/apps/magpie/compose.yaml ]] && ! docker image inspect okkk-magpie:latest >/dev/null 2>&1; then
    "$D/usr/local/bin/okk" update magpie || failed+=(magpie-image)
  fi
  for c in "$D"/opt/okkk/apps/*/compose.yaml; do
    d=$(dirname "$c")
    docker compose --project-name "okkk-${d##*/}" --project-directory "$d" -f "$c" up -d || failed+=("${d##*/}")
  done
  echo
  if ((${#failed[@]})); then echo "还原完成，但这些没启动成功：${failed[*]}"; else echo "还原完成，服务都已启动。"; fi
  echo "接下来：把域名解析改到本机 IP，云防火墙放行端口，再逐个打开网站、连接节点确认。"
)

case "${1:-}" in
  detect)
    do_detect
    exit
    ;;
  backup)
    do_backup
    exit
    ;;
  clean)
    do_clean
    exit
    ;;
  restore)
    do_restore
    exit
    ;;
  '') ;;
  *)
    echo "用法: bash $0 [detect|backup|clean|restore]"
    exit 2
    ;;
esac

while true; do
  echo
  echo "===== VPS 维护面板 ====="
  echo "  1) 一键检测"
  echo "  2) 一键备份"
  echo "  3) 一键清理"
  echo "  8) 一键还原"
  echo "  0) 退出"
  read -r -p "请选择：" c || break
  case "$c" in
    1) do_detect ;;
    2) do_backup ;;
    3) do_clean ;;
    8) do_restore ;;
    0) break ;;
    *) echo "没有这个选项" ;;
  esac
done
