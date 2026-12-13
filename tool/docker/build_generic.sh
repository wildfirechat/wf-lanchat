#!/usr/bin/env bash
# 用 Docker 构建「通用 Linux」分发包：标准 deb + tar.gz + AppImage。
#
# 与商店包（tool/docker/build.sh 的 uos/kylin 变体）不同，这里产出的是
# 通用布局（FHS 公共子集），适合官网/内网/自建源直接分发。
#
# 全部构建都在容器里完成，本机不需要 Flutter / GTK / CMake / dpkg。
# Apple Silicon（arm64）与 x86_64 都是**原生构建**（同架构镜像，无需 QEMU）。
#
# 基础镜像用 debian:10（glibc 2.28），产物可在 Ubuntu 20.04+ / Debian 11+ /
# 银河麒麟 V10 / 统信 UOS 20 等 arm64 / amd64 系统上运行。
#
# 用法：
#   tool/docker/build_generic.sh                  # 架构=宿主机（Apple Silicon → arm64）
#   tool/docker/build_generic.sh --arch arm64
#   tool/docker/build_generic.sh --rebuild        # 强制重建构建镜像
#   tool/docker/build_generic.sh --deb-only       # 只出 deb + tar.gz
#   tool/docker/build_generic.sh --appimage-only  # 只出 AppImage（复用已构建 bundle）
#   tool/docker/build_generic.sh --shell          # 进容器手动排查
#
# 产物（dist/）：
#   cn.wildfirechat.lanchat_<ver>-<build>_<arch>.deb
#   WFLanChat-<ver>-linux-<arch>.tar.gz
#   WFLanChat-<ver>-linux-<arch>.AppImage
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

# 宿主机架构：优先 dpkg（Linux），否则按 uname 映射。
# 注意 macOS 上可能装了 brew 的 dpkg，其输出是 darwin-arm64 之类，不能用。
ARCH="$(dpkg --print-architecture 2>/dev/null || true)"
case "${ARCH:-}" in
  amd64|arm64) ;;
  *)
    case "$(uname -m)" in
      x86_64|amd64)  ARCH=amd64 ;;
      aarch64|arm64) ARCH=arm64 ;;
      *) echo "无法识别的宿主机架构：$(uname -m)" >&2; exit 2 ;;
    esac
    ;;
esac
REBUILD=0
DEB_ONLY=0
APPIMAGE_ONLY=0
SHELL_ONLY=0
# GitHub 不可直连时的镜像前缀（如 https://ghfast.top）；CMake 也可单独指定镜像
GITHUB_PROXY="${GITHUB_PROXY:-}"
CMAKE_BASE_URL="${CMAKE_BASE_URL:-}"
# Flutter SDK / pub 镜像（中国大陆建议：
#   FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
#   PUB_HOSTED_URL=https://pub.flutter-io.cn ）
FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL:-}"
PUB_HOSTED_URL="${PUB_HOSTED_URL:-}"
DART_SDK_BASE_URL="${DART_SDK_BASE_URL:-}"
# 代理：从环境变量读取，脚本/文档里不要写死任何代理地址
HTTP_PROXY="${HTTP_PROXY:-${http_proxy:-}}"
HTTPS_PROXY="${HTTPS_PROXY:-${https_proxy:-}}"
NO_PROXY="${NO_PROXY:-${no_proxy:-}}"
# 只给了 GITHUB_PROXY 时，自动把 Dockerfile 里固定版本的 CMake GitHub 地址拼上镜像前缀
if [[ -z "$CMAKE_BASE_URL" && -n "$GITHUB_PROXY" ]]; then
  CMAKE_VERSION_IN_DOCKERFILE="$(sed -n 's/^ARG CMAKE_VERSION=\(.*\)$/\1/p' tool/docker/Dockerfile | head -1)"
  CMAKE_VERSION_IN_DOCKERFILE="${CMAKE_VERSION_IN_DOCKERFILE:-3.29.6}"
  CMAKE_BASE_URL="${GITHUB_PROXY%/}/https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION_IN_DOCKERFILE}"
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --arch) ARCH="${2:-}"; shift 2 ;;
    --arch=*) ARCH="${1#*=}"; shift ;;
    --rebuild) REBUILD=1; shift ;;
    --deb-only) APPIMAGE_ONLY=0; DEB_ONLY=1; shift ;;
    --appimage-only) DEB_ONLY=0; APPIMAGE_ONLY=1; shift ;;
    --shell) SHELL_ONLY=1; shift ;;
    -h|--help) sed -n '2,30p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done

case "$ARCH" in
  amd64|arm64) ;;
  *) echo "未知架构：${ARCH}（可选 amd64 / arm64）" >&2; exit 2 ;;
esac
command -v docker >/dev/null 2>&1 || { echo "找不到 docker" >&2; exit 1; }

# 目标平台与跨架构判定（arm64 Mac 上构建 amd64 包时走 QEMU/Rosetta 模拟）
HOST_ARCH=""
case "$(uname -m)" in
  x86_64|amd64) HOST_ARCH=amd64 ;;
  aarch64|arm64) HOST_ARCH=arm64 ;;
esac
DOCKER_PLATFORM="linux/${ARCH}"
CROSS_ARCH=0
[[ -n "$HOST_ARCH" && "$HOST_ARCH" != "$ARCH" ]] && CROSS_ARCH=1

if [[ "$CROSS_ARCH" == "1" ]]; then
  # 用本地已有的 alpine 镜像做一次快速探测；没有模拟支持时给出明确指引
  if ! docker run --rm --platform "${DOCKER_PLATFORM}" alpine:3.20 true >/dev/null 2>&1; then
    cat >&2 <<'HINT'
[!] 跨架构构建需要 QEMU 模拟支持，当前 Docker 里未就绪。二选一：
    1) QEMU（通用，慢 3~5 倍）：
         docker run --privileged --rm tonistiigi/binfmt --install amd64
    2) Rosetta（仅 macOS，快很多；需重启 colima）：
         colima stop && colima start --vz-rosetta
HINT
    exit 1
  fi
fi

IMAGE="wflan-linux-builder:${ARCH}"
# debian:10 = glibc 2.28 基线；Dockerfile 会自动为 arm64 换 Dart SDK / precache 引擎
BASE_IMAGE="debian:10"
DISTRO="debian"

log() { printf '\033[1;34m[linux-docker]\033[0m %s\n' "$*"; }

# ---------------------------------------------------------------- 构建镜像
if [[ "$REBUILD" == "1" ]] || ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  log "构建构建镜像 ${IMAGE}（首次约 5~10 分钟：apt 依赖 + Flutter SDK + CMake）"
  BUILD_ARGS=(--platform "${DOCKER_PLATFORM}" --build-arg BASE_IMAGE="$BASE_IMAGE" --build-arg DISTRO="$DISTRO")
  [[ -n "$CMAKE_BASE_URL" ]] && BUILD_ARGS+=(--build-arg CMAKE_BASE_URL="$CMAKE_BASE_URL")
  [[ -n "$FLUTTER_STORAGE_BASE_URL" ]] && BUILD_ARGS+=(--build-arg FLUTTER_STORAGE_BASE_URL="$FLUTTER_STORAGE_BASE_URL")
  [[ -n "$PUB_HOSTED_URL" ]] && BUILD_ARGS+=(--build-arg PUB_HOSTED_URL="$PUB_HOSTED_URL")
  [[ -n "$DART_SDK_BASE_URL" ]] && BUILD_ARGS+=(--build-arg DART_SDK_BASE_URL="$DART_SDK_BASE_URL")
  # 代理通过 build-arg 注入（Docker 会作为 RUN 的环境变量），地址只来自环境变量
  [[ -n "$HTTP_PROXY" ]] && BUILD_ARGS+=(--build-arg HTTP_PROXY="$HTTP_PROXY")
  [[ -n "$HTTPS_PROXY" ]] && BUILD_ARGS+=(--build-arg HTTPS_PROXY="$HTTPS_PROXY")
  [[ -n "$NO_PROXY" ]] && BUILD_ARGS+=(--build-arg NO_PROXY="$NO_PROXY")
  docker build -t "$IMAGE" "${BUILD_ARGS[@]}" tool/docker
else
  log "复用已有构建镜像 ${IMAGE}（--rebuild 可强制重建）"
fi

# ---------------------------------------------------------------- 构建命令
# 具体构建步骤放在 tool/docker/build_container.sh（容器内执行），避免在宿主脚本里拼长脚本
CONTAINER_ARGS=()
[[ "$DEB_ONLY" == "1" ]] && CONTAINER_ARGS+=(--deb-only)
[[ "$APPIMAGE_ONLY" == "1" ]] && CONTAINER_ARGS+=(--appimage-only)

if [[ "$SHELL_ONLY" == "1" ]]; then
  log "进入容器调试（源码挂载在 /src）"
  exec docker run --rm -it -v "$ROOT":/src -w /src "$IMAGE" bash
fi

log "架构：${ARCH}  基础镜像：${BASE_IMAGE}（原生构建，无 QEMU）"
[[ -n "$GITHUB_PROXY" ]] && log "GitHub 镜像：${GITHUB_PROXY}"
[[ -n "$CMAKE_BASE_URL" ]] && log "CMake 镜像：${CMAKE_BASE_URL}"
[[ -n "$FLUTTER_STORAGE_BASE_URL" ]] && log "Flutter SDK 镜像：${FLUTTER_STORAGE_BASE_URL}"
[[ -n "$PUB_HOSTED_URL" ]] && log "pub 镜像：${PUB_HOSTED_URL}"
[[ -n "$HTTPS_PROXY$HTTP_PROXY" ]] && log "使用 HTTP(S) 代理（地址取自环境变量，不写入仓库）"
if [[ "$CROSS_ARCH" == "1" ]]; then
  log "跨架构构建：${HOST_ARCH} 宿主机 → ${ARCH} 目标（QEMU/Rosetta 模拟，编译约慢 3~5 倍）"
fi

RUN_ENV=(-e FLUTTER_SUPPRESS_ANALYTICS=true -e GITHUB_PROXY="${GITHUB_PROXY}")
[[ -n "$PUB_HOSTED_URL" ]] && RUN_ENV+=(-e PUB_HOSTED_URL="$PUB_HOSTED_URL")
[[ -n "$FLUTTER_STORAGE_BASE_URL" ]] && RUN_ENV+=(-e FLUTTER_STORAGE_BASE_URL="$FLUTTER_STORAGE_BASE_URL")
[[ -n "$HTTP_PROXY" ]] && RUN_ENV+=(-e HTTP_PROXY="$HTTP_PROXY" -e http_proxy="$HTTP_PROXY")
[[ -n "$HTTPS_PROXY" ]] && RUN_ENV+=(-e HTTPS_PROXY="$HTTPS_PROXY" -e https_proxy="$HTTPS_PROXY")
[[ -n "$NO_PROXY" ]] && RUN_ENV+=(-e NO_PROXY="$NO_PROXY" -e no_proxy="$NO_PROXY")

# Flutter 版本与宿主机不同时 pub get 可能改写 pubspec.lock，构建后恢复，保持仓库干净
LOCK_BACKUP="$(mktemp)"
cp pubspec.lock "$LOCK_BACKUP"

set +e
docker run --rm \
  --platform "${DOCKER_PLATFORM}" \
  -v "$ROOT":/src \
  -v "wflan-pub-cache-${ARCH}":/root/.pub-cache \
  "${RUN_ENV[@]}" \
  -w /src \
  "$IMAGE" bash /src/tool/docker/build_container.sh ${CONTAINER_ARGS[@]+"${CONTAINER_ARGS[@]}"}
RC=$?
set -e

if cmp -s pubspec.lock "$LOCK_BACKUP"; then
  rm -f "$LOCK_BACKUP"
else
  cp "$LOCK_BACKUP" pubspec.lock
  rm -f "$LOCK_BACKUP"
  log "pubspec.lock 被容器内 Flutter 改写，已恢复为构建前内容"
fi

# 容器以 root 写入挂载目录时（部分 Docker 后端会把文件属主映射成 root），修回当前用户
if [[ "$(uname -s)" == "Linux" ]] && command -v id >/dev/null 2>&1; then
  if find dist build -maxdepth 1 -user root 2>/dev/null | head -1 | grep -q .; then
    docker run --rm --platform "${DOCKER_PLATFORM}" -v "$ROOT":/src "$IMAGE" \
      chown -R "$(id -u):$(id -g)" /src/dist /src/build 2>/dev/null || true
  fi
fi

if [[ "$RC" -ne 0 ]]; then
  echo "构建失败（exit=${RC}）" >&2
  exit "$RC"
fi

log "完成，产物："
ls -lh dist/*.deb dist/*.tar.gz dist/*.AppImage 2>/dev/null | awk '{print "  " $9 "  " $5}' || true
