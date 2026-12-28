#!/usr/bin/env bash
set -Eeuo pipefail

VERSION="${1:-v1.3.0}"
ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${2:-$ROOT_DIR/../release}"

[[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "版本标签格式必须为 vX.Y.Z" >&2
  exit 2
}
git -C "$ROOT_DIR" rev-parse --verify "refs/tags/$VERSION^{commit}" >/dev/null
git -C "$ROOT_DIR" diff --quiet || {
  echo "工作区有未提交改动，拒绝构建发布包。" >&2
  exit 1
}
git -C "$ROOT_DIR" diff --cached --quiet || {
  echo "暂存区有未提交改动，拒绝构建发布包。" >&2
  exit 1
}

mkdir -p "$OUT_DIR"
ARCHIVE="$OUT_DIR/okkk-deploy-$VERSION.zip"
CHECKSUM="$ARCHIVE.sha256"
rm -f "$ARCHIVE" "$CHECKSUM"
git -C "$ROOT_DIR" archive --format=zip --prefix="okkk-deploy-$VERSION/" "$VERSION" >"$ARCHIVE"
(
  cd "$OUT_DIR"
  sha256sum "$(basename "$ARCHIVE")" >"$(basename "$CHECKSUM")"
)
unzip -t "$ARCHIVE" >/dev/null
printf 'Release archive: %s\n' "$ARCHIVE"
cat "$CHECKSUM"
