#!/usr/bin/env bash
set -Eeuo pipefail

REPO_URL="${OKKK_REPO_URL:-https://github.com/Eystasy/ubuntu-deploy.git}"
INSTALL_DIR="/opt/okkk-deploy"
BIN_LINK="/usr/local/bin/okk"
REF="main"
DRY_RUN=0
NO_MENU=0
ENV_FILE=""
DEPLOY=0
LOCAL=0

usage() {
  cat <<'EOF'
用法: install.sh [--ref REF] [--repo URL] [--dry-run] [--no-menu] [--env 文件] [--deploy] [--local]
  --env FILE   使用事先编辑好的配置文件
  --deploy     安装后直接一键部署
  --local      从 install.sh 所在目录安装（无需 Git 仓库）
  --ref REF    安装指定分支、标签或提交
  --repo URL   Git 仓库地址（也可设置 OKKK_REPO_URL）
  --dry-run    只显示操作，不修改系统
  --no-menu    安装完成后不自动进入菜单
EOF
}

while (($#)); do
  case "$1" in
    --ref)
      [[ $# -ge 2 ]] || {
        echo "--ref 缺少参数" >&2
        exit 2
      }
      REF="$2"
      shift 2
      ;;
    --repo)
      [[ $# -ge 2 ]] || {
        echo "--repo 缺少参数" >&2
        exit 2
      }
      REPO_URL="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --env)
      [[ $# -ge 2 && -r "$2" ]] || {
        echo "--env 需要一个可读的配置文件" >&2
        exit 2
      }
      ENV_FILE="$2"
      shift 2
      ;;
    --deploy)
      DEPLOY=1
      shift
      ;;
    --local)
      LOCAL=1
      shift
      ;;
    --no-menu)
      NO_MENU=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "未知参数: $1" >&2
      usage
      exit 2
      ;;
  esac
done

if [[ "$REPO_URL" == *"USERNAME/okkk-deploy"* && "$DRY_RUN" -eq 0 ]]; then
  echo "请通过 --repo 或 OKKK_REPO_URL 指定真实 Git 仓库地址。" >&2
  exit 2
fi

if [[ "${EUID}" -ne 0 && "$DRY_RUN" -eq 0 ]]; then
  echo "请使用 root 运行: sudo bash install.sh" >&2
  exit 1
fi

if ((DRY_RUN)); then
  printf '[dry-run] 检查系统、下载 %s (%s) 到 %s，并创建 %s\n' "$REPO_URL" "$REF" "$INSTALL_DIR" "$BIN_LINK"
  exit 0
fi

if ((!LOCAL)) && ! command -v git >/dev/null 2>&1; then
  apt-get -o DPkg::Lock::Timeout=600 update
  DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y git ca-certificates
fi
[[ -r /etc/os-release ]] || {
  echo "无法识别操作系统" >&2
  exit 1
}
# 安装器仅部署仓库和 CLI；系统模块由 okk 菜单单独执行。
# shellcheck source=/dev/null
. /etc/os-release
if [[ "${ID:-}" != ubuntu || "${VERSION_ID:-}" != "24.04" ]]; then
  echo "警告：官方基准环境为 Ubuntu 24.04；当前为 ${PRETTY_NAME:-未知系统}。" >&2
  answer=""
  read -r -p "仍要继续吗？[y=是 / n=否，回车=否] " answer || true
  [[ "$answer" =~ ^([yY]|yes|YES)$ ]] || exit 1
fi

if ((LOCAL)); then
  SRC_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
  install -d -m 0755 "$INSTALL_DIR"
  [[ "$SRC_DIR" -ef "$INSTALL_DIR" ]] || cp -a "$SRC_DIR/." "$INSTALL_DIR/"
elif [[ -e "$INSTALL_DIR/.git" ]]; then
  if [[ -n "$(git -C "$INSTALL_DIR" status --porcelain)" ]]; then
    echo "$INSTALL_DIR 有未提交的本地改动；为避免覆盖，停止。请先提交或备份后重试。" >&2
    exit 1
  fi
  git -C "$INSTALL_DIR" fetch --tags origin
  git -C "$INSTALL_DIR" checkout "$REF"
  # 只有分支才需要 pull；标签/提交 checkout 后 pull 必然失败，静默跳过。
  if git -C "$INSTALL_DIR" show-ref --verify --quiet "refs/remotes/origin/$REF"; then
    git -C "$INSTALL_DIR" pull --ff-only origin "$REF"
  fi
elif [[ -e "$INSTALL_DIR" ]]; then
  echo "$INSTALL_DIR 已存在但不是 Git 仓库；为避免覆盖，停止。" >&2
  exit 1
else
  # --branch 只接受分支/标签；提交 SHA 需要先 clone 再 checkout。
  if [[ "$REF" =~ ^[0-9a-f]{7,40}$ ]]; then
    git clone "$REPO_URL" "$INSTALL_DIR"
    git -C "$INSTALL_DIR" checkout "$REF"
  else
    git clone --branch "$REF" --depth 1 "$REPO_URL" "$INSTALL_DIR"
  fi
fi

install -d -m 0755 /etc/okkk-deploy
install -d -m 0700 /var/lib/okkk-deploy/state /var/lib/okkk-deploy/backup \
  /var/lib/okkk-deploy/trash /var/log/okkk-deploy
if [[ -n "$ENV_FILE" ]]; then
  install -m 0600 "$ENV_FILE" /etc/okkk-deploy/config.env
elif [[ ! -e /etc/okkk-deploy/config.env ]]; then
  install -m 0600 "$INSTALL_DIR/config.env.example" /etc/okkk-deploy/config.env
fi
ln -sfn "$INSTALL_DIR/okk" "$BIN_LINK"
ln -sfn "$INSTALL_DIR/okk" /usr/local/bin/okkk
chmod 0755 "$INSTALL_DIR/okk"
echo "okkk-deploy v1.4.0 已安装。之后可随时运行: okk（或 okkk）"
if ((DEPLOY)); then
  exec "$BIN_LINK" deploy
fi
if [[ "$NO_MENU" -eq 0 && -t 0 && -t 1 ]]; then
  exec "$BIN_LINK"
fi
