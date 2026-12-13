#!/usr/bin/env bash
# 从 macOS 开发机远程驱动 Linux 打包机构建 deb（银河麒麟 / 统信 UOS，amd64 或 arm64）。
#
# 用法：
#   tool/linux_remote.sh <ssh主机>              # 同步代码 -> 构建 -> 拉回产物
#   tool/linux_remote.sh <构建机> --setup        # 首次：先装系统依赖和 Flutter
#   tool/linux_remote.sh <构建机> --no-build     # 只重新打 deb（复用远端 bundle）
#   tool/linux_remote.sh <构建机> --variant=kylin # 指定商店变体（uos / kylin / generic）
#   tool/linux_remote.sh <构建机> --mirror        # 远端跑构建脚本时也走国内镜像
#
# 约定：远端工程目录为 ~/Workspace/wflan-chat（可用 REMOTE_DIR 覆盖）。
# 产物拉回本机 dist/ 目录。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

HOST="${1:-}"
[[ -n "$HOST" ]] || { sed -n '2,14p' "${BASH_SOURCE[0]}"; exit 2; }
shift || true

REMOTE_DIR="${REMOTE_DIR:-\$HOME/Workspace/wflan-chat}"
DO_SETUP=0
BUILD_ARGS=""
DELETE=0
for arg in "$@"; do
  case "$arg" in
    --setup) DO_SETUP=1 ;;
    --no-build) BUILD_ARGS="--no-build" ;;
    --variant=*) BUILD_ARGS="$BUILD_ARGS --variant ${arg#*=}" ;;
    --mirror) export USE_CN_MIRROR=1 ;;
    --delete) DELETE=1 ;;
    -h|--help) sed -n '2,14p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;34m[remote]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[remote]\033[0m %s\n' "$*" >&2; exit 1; }

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=15)
ssh "${SSH_OPTS[@]}" "$HOST" true 2>/dev/null || \
  die "无法连接 ${HOST}（先在终端确认 ssh $HOST 能通）"

log "远端信息"
ssh "${SSH_OPTS[@]}" "$HOST" 'printf "  host=%s arch=%s os=%s\n" "$(hostname)" "$(uname -m)" "$(. /etc/os-release; echo "$PRETTY_NAME")"'

# ---------------------------------------------------------------- 1. 同步源码
RSYNC_EXCLUDES=(
  --exclude 'build/' --exclude '.git/' --exclude '.dart_tool/'
  --exclude '.idea/' --exclude '.DS_Store' --exclude 'dist/'
  --exclude 'ios/' --exclude 'macos/' --exclude 'ohos/' --exclude 'android/'
  --exclude 'windows/' --exclude '.hvigor/' --exclude 'pubspec_overrides.yaml'
  # 插件软链是每台机器 flutter pub get 生成的，且指向本机 pub-cache 绝对路径，
  # 绝不能从 macOS 同步过去（远端通常是 root 建的，同步还会 permission denied）
  --exclude 'linux/flutter/ephemeral/'
)
[[ "$DELETE" == "1" ]] && log "（--delete：远端多余文件会被删除）"
log "rsync 源码 -> $HOST:$REMOTE_DIR"
rsync -az --info=stats1 "${RSYNC_EXCLUDES[@]}" $([[ "$DELETE" == "1" ]] && echo --delete) \
  ./ "$HOST:$REMOTE_DIR/" | tail -3

# ---------------------------------------------------------------- 2. 远端构建
REMOTE_CMD="cd $REMOTE_DIR && chmod +x tool/*.sh"
if [[ "$DO_SETUP" == "1" ]]; then
  REMOTE_CMD+=" && USE_CN_MIRROR=${USE_CN_MIRROR:-1} tool/linux_setup_env.sh --no-apt"
fi
REMOTE_CMD+=" && USE_CN_MIRROR=${USE_CN_MIRROR:-1} tool/linux_build_deb.sh ${BUILD_ARGS}"

log "远端执行构建"
ssh "${SSH_OPTS[@]}" -o ServerAliveInterval=30 "$HOST" "bash -lc '$REMOTE_CMD'"

# ---------------------------------------------------------------- 3. 拉回产物
mkdir -p dist
log "拉回产物 -> ./dist/"
rsync -az "$HOST:$REMOTE_DIR/dist/" ./dist/
ls -lh dist/*.deb dist/*.tar.gz 2>/dev/null | sed 's/^/    /' || true
