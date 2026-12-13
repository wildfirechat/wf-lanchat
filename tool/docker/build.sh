#!/usr/bin/env bash
# 用 Docker 编译「统信 UOS 商店包」和「银河麒麟商店包」。
#
# 每个目标系统用各自的基础镜像，保证 glibc/GTK 基线与被安装系统一致：
#   uos     debian:10    （UOS 20 基线 glibc 2.28）
#   kylin   ubuntu:20.04 （麒麟 V10 基线 glibc 2.31）
#
# 用法（参数都可省略）：
#   tool/docker/build.sh                       # 打包 uos + kylin，架构=宿主机
#   tool/docker/build.sh --arch arm64          # 指定架构（跨架构需 QEMU，见 LINUX_PACKAGING.md）
#   tool/docker/build.sh --target uos          # 只打 UOS 包
#   tool/docker/build.sh --target uos,kylin    # 也可以逗号分隔；--target 可重复
#   tool/docker/build.sh --target kylin --rebuild   # 强制重建镜像
#   tool/docker/build.sh --target uos --shell       # 进容器手动排查
#
# 环境变量：
#   PROXY=<proxy-url>                 构建期与容器内都走这个代理（访问 GitHub/sqlite 时需要）
#   SIGNING_KEY=<gpg keyid>           打包后用 dpkg-sig 签名并导出 .asc 公钥
#   FLUTTER_VERSION / CMAKE_VERSION   覆盖镜像里的版本
#   USE_BUILDKIT=1                    强制用 buildkit（默认同架构走 legacy builder，不碰 registry）
#
# 产物：dist/ 下（宿主直接可见）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

TARGETS=()
ARCH="$(dpkg --print-architecture 2>/dev/null || true)"
case "${ARCH:-}" in
  amd64|arm64) ;;
  *)
    case "$(uname -m)" in
      x86_64|amd64)  ARCH=amd64 ;;
      aarch64|arm64) ARCH=arm64 ;;
      *) ARCH="" ;;
    esac
    ;;
esac
PROXY="${PROXY:-${HTTPS_PROXY:-}}"
REBUILD=0
SHELL_ONLY=0
NO_CLEAN=0
BUILD_ARGS=()
SIGNING_KEY="${SIGNING_KEY:-}"

usage() { sed -n '2,26p' "${BASH_SOURCE[0]}"; }

add_targets() {
  local raw="$1" t
  IFS=',' read -ra _list <<< "$raw"
  for t in "${_list[@]}"; do
    [[ -n "$t" ]] && TARGETS+=("$t")
  done
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target) add_targets "${2:-}"; shift 2 ;;
    --target=*) add_targets "${1#*=}"; shift ;;
    --arch) ARCH="${2:-}"; shift 2 ;;
    --arch=*) ARCH="${1#*=}"; shift ;;
    --proxy) PROXY="${2:-}"; shift 2 ;;
    --rebuild) REBUILD=1; shift ;;
    --shell) SHELL_ONLY=1; shift ;;
    --sign) SIGNING_KEY="${2:-}"; shift 2 ;;
    --no-build) BUILD_ARGS+=(--no-build); NO_CLEAN=1; shift ;;
    --no-clean) NO_CLEAN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1" >&2; usage; exit 2 ;;
  esac
done

# 不传 --target 就两家都打
[[ ${#TARGETS[@]} -eq 0 ]] && TARGETS=(uos kylin)

log()  { printf '\033[1;34m[docker]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[docker]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[docker]\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null 2>&1 || die "找不到 docker（本机未安装或不在 PATH）"

case "$ARCH" in
  amd64|arm64) ;;
  *) die "未知 --arch：${ARCH}（可选 amd64 / arm64）" ;;
esac
for t in "${TARGETS[@]}"; do
  case "$t" in
    uos|kylin) ;;
    *) die "未知 --target：${t}（可选 uos / kylin）" ;;
  esac
done

HOST_ARCH="$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')"
if [[ "$HOST_ARCH" != "$ARCH" ]]; then
  warn "目标架构 ${ARCH} 与宿主 ${HOST_ARCH} 不同，需要 QEMU binfmt，速度会慢很多"
  USE_BUILDKIT="${USE_BUILDKIT:-1}"
fi
# buildkit 即使基础镜像在本地，也会向 registry 解析 manifest，内网/国内镜像源经常 403；
# 同架构构建用 legacy builder 直接吃本地镜像，最稳。
if [[ "${USE_BUILDKIT:-0}" == "1" ]]; then
  export DOCKER_BUILDKIT=1
else
  export DOCKER_BUILDKIT=0
fi

distro_of() { [[ "$1" == "uos" ]] && echo debian || echo ubuntu; }
base_image_of() { [[ "$1" == "uos" ]] && echo "debian:10" || echo "ubuntu:20.04"; }

# 基础镜像在本地落成固定 tag：内网/国内镜像源对 docker build 的元数据请求常返回 403，
# 用本地 tag 可以完全不碰 registry。
ensure_base() {
  local target="$1" image base_ref base_arch
  image="$(base_image_of "$target")"
  base_ref="wflan-base:${target}-${ARCH}"
  if ! docker image inspect "$base_ref" >/dev/null 2>&1; then
    if ! docker image inspect "$image" >/dev/null 2>&1; then
      log "本地没有 ${image}，尝试拉取"
      docker pull --platform "linux/${ARCH}" "$image" \
        || die "拉取 ${image} 失败；可先在能上网的机器 pull 后 docker save/load 过来"
    fi
    docker tag "$image" "$base_ref"
    log "基础镜像固定为本地 tag：${base_ref}"
  fi
  base_arch="$(docker image inspect "$base_ref" --format '{{.Architecture}}' 2>/dev/null || true)"
  if [[ -n "$base_arch" && "$base_arch" != "$ARCH" ]]; then
    die "本地基础镜像 ${base_ref} 架构是 ${base_arch}，与目标 ${ARCH} 不一致；
     先清理或重新打 tag：docker tag <正确架构的镜像ID> ${base_ref}"
  fi
}

ensure_image() {
  local target="$1" image="$2" base_ref="$3" need=0
  docker image inspect "$image" >/dev/null 2>&1 || need=1
  [[ "$REBUILD" == "1" ]] && need=1
  if [[ "$need" == "0" ]]; then
    log "复用已有镜像 ${image}（--rebuild 可强制重建）"
    return 0
  fi
  local opts=(
    -f tool/docker/Dockerfile
    -t "$image"
    --build-arg "BASE_IMAGE=${base_ref}"
    --build-arg "DISTRO=$(distro_of "$target")"
    --build-arg "FLUTTER_VERSION=${FLUTTER_VERSION:-3.47.9}"
    --build-arg "CMAKE_VERSION=${CMAKE_VERSION:-3.29.6}"
  )
  # legacy builder 不支持 --platform，只在 buildkit 下加
  [[ "$DOCKER_BUILDKIT" == "1" ]] && opts=(--platform "linux/${ARCH}" "${opts[@]}")
  if [[ -n "$PROXY" ]]; then
    # CMake 的 FetchContent（sqlite3_flutter_libs 下 sqlite 源码）走 libcurl，只认小写变量
    opts+=(
      --build-arg "HTTP_PROXY=${PROXY}" --build-arg "HTTPS_PROXY=${PROXY}"
      --build-arg "http_proxy=${PROXY}" --build-arg "https_proxy=${PROXY}"
    )
  fi
  log "docker build（约 5~10 分钟：apt 依赖 + CMake 3.29 + Flutter 3.47.9）"
  docker build "${opts[@]}" tool/docker
}

build_one() {
  local target="$1" image base_ref stamp found=0 other
  image="wflan-builder:${target}-${ARCH}"
  base_ref="wflan-base:${target}-${ARCH}"

  log "=========== ${target} / ${ARCH}（$(base_image_of "$target")）==========="
  ensure_base "$target"
  ensure_image "$target" "$image" "$base_ref"

  local run_opts=(
    --rm
    --platform "linux/${ARCH}"
    -v "${ROOT}:/src"
    -w /src
    -e "SIGNING_KEY=${SIGNING_KEY}"
    -e "VARIANT=${target}"
  )
  if [[ -n "$PROXY" ]]; then
    run_opts+=(
      -e "HTTP_PROXY=${PROXY}" -e "HTTPS_PROXY=${PROXY}"
      -e "http_proxy=${PROXY}" -e "https_proxy=${PROXY}"
      -e "NO_PROXY=localhost,127.0.0.1" -e "no_proxy=localhost,127.0.0.1"
    )
  fi
  if [[ -n "$SIGNING_KEY" && -d "${HOME}/.gnupg" ]]; then
    run_opts+=(-v "${HOME}/.gnupg:/root/.gnupg:ro")
  fi

  if [[ "$SHELL_ONLY" == "1" ]]; then
    log "进入容器（exit 退出，/src 已挂载为工程目录）"
    docker run -it "${run_opts[@]}" "$image" bash
    return 0
  fi

  stamp="$(mktemp)"; touch "$stamp"
  local clean_cmd=""
  # 不同商店用不同基础镜像（cmake/ninja 版本不同），复用同一个 build/linux 会踩到
  # "ninja: bad deps log signature" 与 CMakeCache 路径不一致；容器是 root，清理放容器里做。
  [[ "$NO_CLEAN" == "0" ]] && clean_cmd="rm -rf build/linux &&"

  log "容器内执行：${clean_cmd} tool/linux_build_deb.sh --variant ${target} ${BUILD_ARGS[*]:-}"
  docker run "${run_opts[@]}" "$image" \
    bash -c "${clean_cmd} bash tool/linux_build_deb.sh --variant ${target} ${BUILD_ARGS[*]:-}"

  # 只列本次构建产出的文件：dist/ 里还会并存另一个商店变体（1.0.1-7 / 1.0.1.7）
  log "本次产物（variant=${target}, arch=${ARCH}）："
  while IFS= read -r -d '' f; do
    ls -lh "$f" | awk '{printf "    %s  %s\n", $5, $9}'
    found=1
  done < <(find "${ROOT}/dist" -maxdepth 1 -type f -newer "$stamp" \
             \( -name '*.deb' -o -name '*.tar.gz' -o -name '*.asc' \) -print0 2>/dev/null | sort -z)
  [[ "$found" == "1" ]] || warn "没有找到新产物，检查上面的构建日志"

  other="$(find "${ROOT}/dist" -maxdepth 1 -type f -name '*.deb' ! -newer "$stamp" 2>/dev/null | wc -l)"
  [[ "$other" -gt 0 ]] && log "提示：dist/ 里还有 ${other} 个其它变体/历史版本的 deb（未删除）"
  rm -f "$stamp"
}

for t in "${TARGETS[@]}"; do
  build_one "$t"
done

log "全部完成，dist/ 内容："
ls -lh dist/*.deb 2>/dev/null | awk '{printf "    %s  %s\n", $5, $9}' || true
