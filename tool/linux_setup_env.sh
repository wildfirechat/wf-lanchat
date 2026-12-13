#!/usr/bin/env bash
# 在一台干净的 Linux（银河麒麟 V10 / 统信 UOS，amd64 或 arm64）上准备
# Flutter 桌面构建环境：系统依赖 + Flutter SDK。
#
# 用法：
#   tool/linux_setup_env.sh              # 安装系统依赖（需要 sudo）+ Flutter
#   tool/linux_setup_env.sh --no-apt     # 只装 Flutter（无 sudo 权限时）
#   tool/linux_setup_env.sh --check      # 只检查环境，不做修改
#
# 可用环境变量：
#   FLUTTER_VERSION=3.47.9         期望的 Flutter 版本（amd64 下载官方 tarball；
#                                  arm64 走 git 源码方式，用同一 tag 保证一致）
#   FLUTTER_HOME=$HOME/flutter     Flutter 安装目录
#   USE_CN_MIRROR=1                使用国内镜像（storage.flutter-io.cn / pub.flutter-io.cn）
#   HTTP_PROXY / HTTPS_PROXY       走代理（例如 http://<proxy-host>:<port>）
#
# arm64 说明：Flutter 官方只发布 linux-x64 的 SDK 压缩包，aarch64 平台
# 需要 clone flutter 源码仓库后由 flutter 工具自己拉取 arm64 的 Dart SDK
# 与 linux-arm64 engine 产物（storage 上这些产物是齐的）。首次 flutter
# 启动会编译 flutter_tools，比较慢（10~20 分钟），属正常现象。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FLUTTER_VERSION="${FLUTTER_VERSION:-3.47.9}"
FLUTTER_HOME="${FLUTTER_HOME:-$HOME/flutter}"
USE_CN_MIRROR="${USE_CN_MIRROR:-1}"
DO_APT=1
CHECK_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --no-apt) DO_APT=0 ;;
    --check) CHECK_ONLY=1 ;;
    -h|--help) sed -n '2,24p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;34m[env]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[env]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[env]\033[0m %s\n' "$*" >&2; exit 1; }

SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    SUDO="sudo -n"
  else
    SUDO="sudo"
  fi
fi

DISTRO="$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' /etc/os-release | head -1)"
ARCH_RAW="$(uname -m)"
case "$ARCH_RAW" in
  x86_64|amd64) ARCH=amd64 ;;
  aarch64|arm64) ARCH=arm64 ;;
  *) ARCH="$ARCH_RAW" ;;
esac
GLIBC="$(ldd --version 2>/dev/null | head -1 | awk '{print $NF}')"
log "系统：${DISTRO:-unknown}  架构：${ARCH_RAW}/${ARCH}  glibc：${GLIBC:-?}"

# ---------------------------------------------------------------- 镜像 / 代理
if [[ "$USE_CN_MIRROR" == "1" ]]; then
  export PUB_HOSTED_URL="${PUB_HOSTED_URL:-https://pub.flutter-io.cn}"
  export FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL:-https://storage.flutter-io.cn}"
  log "使用国内镜像：PUB_HOSTED_URL=$PUB_HOSTED_URL"
fi
if [[ -n "${HTTP_PROXY:-}" ]]; then
  export http_proxy="$HTTP_PROXY" https_proxy="$HTTPS_PROXY:-${HTTP_PROXY}"
  log "使用代理：$HTTP_PROXY"
fi

have_gtk=0
command -v pkg-config >/dev/null 2>&1 && pkg-config --exists gtk+-3.0 2>/dev/null && have_gtk=1

if [[ "$CHECK_ONLY" == "1" ]]; then
  log "检查项："
  for c in clang cmake ninja pkg-config git curl xz dpkg-deb; do
    printf '  %-12s %s\n' "$c" "$(command -v "$c" || echo '缺失')"
  done
  printf '  %-12s %s\n' "gtk+-3.0" "$([[ $have_gtk == 1 ]] && echo 已安装 || echo 缺失)"
  printf '  %-12s %s\n' "flutter" "$(command -v flutter || echo 未安装)"
  exit 0
fi

# ---------------------------------------------------------------- 1. 系统依赖
APT_PKGS=(
  curl git unzip xz-utils zip ca-certificates
  clang cmake ninja-build pkg-config
  libgtk-3-dev liblzma-dev
  # 托盘图标（tray_manager 必需）：麒麟/UOS 用 ayatana 版，Debian 旧版用 appindicator3
  libayatana-appindicator3-dev
  libpulse-dev libasound2-dev
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
  libsqlite3-dev libsecret-1-dev
  dpkg-dev
)
# libstdc++ 开发包名字随 gcc 版本变化（-9-dev / -12-dev / 无后缀）
for p in libstdc++-12-dev libstdc++-9-dev libstdc++-dev; do
  if apt-cache show "$p" >/dev/null 2>&1; then APT_PKGS+=("$p"); break; fi
done
if [[ "$DO_APT" == "1" ]]; then
  log "安装系统依赖（${#APT_PKGS[@]} 个包）"
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO apt-get update -y || warn "apt-get update 失败，继续尝试安装"
    # 逐个装，某个包在当前发行版不存在时不至于整批失败
    for p in "${APT_PKGS[@]}"; do
      $SUDO apt-get install -y --no-install-recommends "$p" >/dev/null 2>&1 || \
        warn "跳过：${p}（当前源中不存在或无权限）"
    done
  else
    warn "未找到 apt-get，请手动安装 GTK3/clang/cmake/ninja 等构建依赖"
  fi
else
  warn "按参数跳过系统依赖安装（--no-apt）"
fi
[[ $have_gtk == 1 ]] || pkg-config --exists gtk+-3.0 2>/dev/null || \
  die "缺少 GTK3 开发包（libgtk-3-dev / libgtk-3.0-dev），Flutter Linux 构建必须要有"

# ---------------------------------------------------------------- 2. Flutter SDK
install_flutter_x64() {
  local tarball="flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"
  local url="${FLUTTER_STORAGE_BASE_URL:-https://storage.googleapis.com}/flutter_infra_release/releases/stable/linux/${tarball}"
  local tmp; tmp="$(mktemp -d)"
  log "下载 Flutter ${FLUTTER_VERSION}（x64）：$url"
  if ! curl -fL --retry 3 --connect-timeout 20 -o "$tmp/$tarball" "$url"; then
    warn "镜像下载失败，改用官方源重试"
    curl -fL --retry 3 --connect-timeout 20 \
      -o "$tmp/$tarball" \
      "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/${tarball}"
  fi
  log "解压到 $(dirname "$FLUTTER_HOME")"
  mkdir -p "$(dirname "$FLUTTER_HOME")"
  rm -rf "$FLUTTER_HOME"
  tar -xf "$tmp/$tarball" -C "$(dirname "$FLUTTER_HOME")"
  mv "$(dirname "$FLUTTER_HOME")/flutter" "$FLUTTER_HOME"
  rm -rf "$tmp"
}

install_flutter_arm64() {
  # 官方不提供 linux-arm64 的 SDK 压缩包：clone 源码，让 flutter 工具
  # 自行拉取 arm64 的 dart-sdk 与 linux-arm64 engine 产物。
  if [[ -d "$FLUTTER_HOME/.git" ]]; then
    log "已存在 Flutter 源码目录，切换到 tag ${FLUTTER_VERSION}"
    git -C "$FLUTTER_HOME" fetch --depth 1 origin "refs/tags/${FLUTTER_VERSION}:refs/tags/${FLUTTER_VERSION}" || true
    git -C "$FLUTTER_HOME" checkout -f "$FLUTTER_VERSION"
  else
    log "clone Flutter 源码（tag ${FLUTTER_VERSION}，arm64 需要自举 Dart/engine）"
    rm -rf "$FLUTTER_HOME"
    git clone --depth 1 --branch "$FLUTTER_VERSION" \
      https://github.com/flutter/flutter.git "$FLUTTER_HOME"
  fi
  log "首次启动 flutter（会下载 arm64 Dart SDK 并编译 flutter_tools，10~20 分钟）"
  ( cd "$FLUTTER_HOME" && ./bin/flutter --version )
}

if [[ -x "$FLUTTER_HOME/bin/flutter" ]]; then
  log "已存在 Flutter：$("$FLUTTER_HOME/bin/flutter" --version 2>/dev/null | head -1)"
else
  case "$ARCH" in
    amd64) install_flutter_x64 ;;
    arm64) install_flutter_arm64 ;;
    *) die "暂不支持自动安装 $ARCH 架构的 Flutter SDK" ;;
  esac
fi

# ---------------------------------------------------------------- 3. PATH & 校验
PROFILE_LINE="export PATH=\"${FLUTTER_HOME}/bin:\$PATH\""
for f in "$HOME/.bashrc" "$HOME/.profile"; do
  [[ -f "$f" ]] || continue
  grep -qF "$FLUTTER_HOME/bin" "$f" || echo "$PROFILE_LINE" >> "$f"
done
export PATH="$FLUTTER_HOME/bin:$PATH"

log "flutter 版本："
"$FLUTTER_HOME/bin/flutter" --version | sed 's/^/    /'
log "预取 linux 引擎产物"
"$FLUTTER_HOME/bin/flutter" precache --linux || warn "precache 失败，构建时会自动重试"

# ---------------------------------------------------------------- 4. 冒烟检查
log "flutter doctor（只看 Linux 桌面相关）"
"$FLUTTER_HOME/bin/flutter" doctor -v 2>/dev/null | grep -A6 -i "linux toolchain" || true

cat <<EOF

下一步：
  source ~/.bashrc
  cd ${ROOT}
  flutter pub get
  tool/linux_build_deb.sh
EOF
