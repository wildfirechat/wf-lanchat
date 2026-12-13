#!/usr/bin/env bash
# 在 Debian 10 arm64 的 chroot 里构建 arm64 deb（glibc 2.28 基线），
# 目的是让同一个包既能装银河麒麟 V10（glibc 2.31）也能装统信 UOS 20 ARM（glibc 2.28）。
#
# 为什么需要：Flutter Linux 产物直接链接构建机的 glibc。在麒麟 V10 上本机构建得到
# 的是 "libc6 (>= 2.29)"，统信 UOS 20 ARM（2.28）装不上，所以要落到 Debian 10 里构建。
#
# 用法（在 arm64 机器上，需要 sudo）：
#   sudo tool/linux_build_arm64_chroot.sh                # 首次：debootstrap + 依赖 + 构建
#   sudo tool/linux_build_arm64_chroot.sh --rebuild       # 只重跑构建（复用根文件系统）
#   sudo tool/linux_build_arm64_chroot.sh --shell         # 进 chroot 手动排查
#
# 环境变量：
#   CHROOT=/opt/buster-arm64        根文件系统位置
#   MIRROR=http://mirrors.aliyun.com/debian-archive/debian
#   HTTPS_PROXY / HTTP_PROXY        构建期代理（flutter_webrtc 要访问 GitHub）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHROOT="${CHROOT:-/opt/buster-arm64}"
MIRROR="${MIRROR:-http://mirrors.aliyun.com/debian-archive/debian}"
SEC_MIRROR="${SEC_MIRROR:-http://mirrors.aliyun.com/debian-archive/debian-security}"
SUITE="${SUITE:-buster}"

DO_BOOTSTRAP=1
DO_BUILD=1
SHELL_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --rebuild) DO_BOOTSTRAP=0 ;;
    --shell) DO_BUILD=0; SHELL_ONLY=1 ;;
    -h|--help) sed -n '2,20p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

log() { printf '\033[1;34m[arm64-chroot]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[arm64-chroot]\033[0m %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "需要 root（chroot/bind mount）：sudo $0 $*"
[[ "$(uname -m)" == "aarch64" || "$(uname -m)" == "arm64" ]] || \
  die "本脚本要在 arm64 机器上跑（当前 $(uname -m)）"

# ---------------------------------------------------------------- 1. 根文件系统
if [[ "$DO_BOOTSTRAP" == "1" && ! -x "${CHROOT}/bin/bash" ]]; then
  command -v debootstrap >/dev/null 2>&1 || die "缺少 debootstrap：apt-get install debootstrap"
  log "debootstrap ${SUITE}/arm64 -> ${CHROOT}"
  rm -rf "$CHROOT"
  debootstrap --arch=arm64 --variant=minbase --include=ca-certificates \
    "$SUITE" "$CHROOT" "$MIRROR"
fi
[[ -x "${CHROOT}/bin/bash" ]] || die "根文件系统不完整：${CHROOT}"

# ---------------------------------------------------------------- 2. 挂载点
for m in proc dev sys; do
  mkdir -p "${CHROOT}/${m}"
  mountpoint -q "${CHROOT}/${m}" || mount --bind "/${m}" "${CHROOT}/${m}"
done
# Flutter SDK 与 cmake 从宿主机借（同架构，直接用）
mkdir -p "${CHROOT}/opt/flutter" "${CHROOT}/opt/cmake" "${CHROOT}/src"
for d in /opt/flutter /opt/cmake; do
  [[ -d "$d" ]] || die "宿主机缺少 ${d}（Flutter SDK / CMake>=3.18）"
  mountpoint -q "${CHROOT}${d}" || mount --bind "$d" "${CHROOT}${d}"
done
mountpoint -q "${CHROOT}/src" || mount --bind "$ROOT" "${CHROOT}/src"

cleanup() {
  for d in src opt/cmake opt/flutter sys dev proc; do
    mountpoint -q "${CHROOT}/${d}" && umount "${CHROOT}/${d}" || true
  done
}
[[ "$SHELL_ONLY" == "1" ]] && { log "进入 chroot：退出后自动卸载"; chroot "$CHROOT" /bin/bash -l; cleanup; exit 0; }
trap cleanup EXIT

# ---------------------------------------------------------------- 3. chroot 内依赖
cat > "${CHROOT}/etc/apt/sources.list" <<EOF
deb ${MIRROR} ${SUITE} main contrib non-free
deb ${SEC_MIRROR} ${SUITE}/updates main contrib non-free
EOF
cp -f /etc/resolv.conf "${CHROOT}/etc/resolv.conf" 2>/dev/null || true

if [[ "$DO_BOOTSTRAP" == "1" ]]; then
  log "chroot 内安装构建依赖"
  chroot "$CHROOT" /bin/bash -c 'export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y --no-install-recommends \
      clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-8-dev \
      libpulse-dev libasound2-dev libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
      libsqlite3-dev libsecret-1-dev dpkg-dev git curl xz-utils file libappindicator3-dev'
fi

# ---------------------------------------------------------------- 4. 构建
[[ "$DO_BUILD" == "1" ]] || exit 0
log "chroot 内构建 arm64 deb（glibc 2.28 基线）"
chroot "$CHROOT" /bin/bash -lc "
  git config --global --add safe.directory /opt/flutter
  rm -rf /src/build/linux            # 避免宿主机 CMakeCache 路径污染
  export PATH=/opt/cmake/bin:/opt/flutter/bin:\$PATH
  export HTTPS_PROXY='${HTTPS_PROXY:-}' HTTP_PROXY='${HTTP_PROXY:-}'
  cd /src && bash tool/linux_build_deb.sh ${BUILD_ARGS:-}
"
log "产物在 ${ROOT}/dist/"
