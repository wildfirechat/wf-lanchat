#!/usr/bin/env bash
# 在 Linux 构建容器内执行：编译 Flutter Linux 应用并打出通用 deb / tar.gz / AppImage。
#
# 由 tool/docker/build_generic.sh 自动调用（镜像里已装好 Flutter/CMake/GTK 等，
# 源码挂载在 /src）；也可以在容器里手动执行：
#
#   docker run --rm -v "$PWD":/src -w /src wflan-linux-builder:<arch> \
#     bash /src/tool/docker/build_container.sh
#
# 参数：
#   --deb-only       只出 deb + tar.gz
#   --appimage-only  只出 AppImage（复用已构建的 build/linux/<arch>/release/bundle）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

DEB_ONLY=0
APPIMAGE_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --deb-only) DEB_ONLY=1; APPIMAGE_ONLY=0; shift ;;
    --appimage-only) DEB_ONLY=0; APPIMAGE_ONLY=1; shift ;;
    -h|--help)
      sed -n '2,20p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      echo "未知参数：$1" >&2
      exit 2
      ;;
  esac
done

log() { printf '\033[1;34m[container]\033[0m %s\n' "$*"; }

log "架构：$(dpkg --print-architecture)  $(uname -m)"
flutter config --no-analytics >/dev/null 2>&1 || true
flutter --version
flutter pub get

# ---------------------------------------------------------------
# 预下载 flutter_webrtc 的 libwebrtc 预编译包。
# 插件 CMake 会从 GitHub Releases 下载；提前放到插件 third_party/downloads/ 下，
# CMake 检测到 zip 已存在就会跳过下载。直连失败时可用 GITHUB_PROXY 走镜像。
# ---------------------------------------------------------------
# 优先用构建实际使用的插件（flutter pub get 生成的 symlink 指向真实目录），
# 避免 pub cache 里存在多个 flutter_webrtc 版本时拿错
PLUGIN=""
_PLUGIN_LINK="${ROOT}/linux/flutter/ephemeral/.plugin_symlinks/flutter_webrtc"
if [[ -L "${_PLUGIN_LINK}" ]]; then
  PLUGIN="$(cd "${_PLUGIN_LINK}" && pwd -P)"
fi
if [[ -z "${PLUGIN}" ]]; then
  PLUGIN="$(ls -d /root/.pub-cache/hosted/*/flutter_webrtc-* 2>/dev/null | sort -V | tail -1 || true)"
fi
if [[ -n "${PLUGIN:-}" && -f "${PLUGIN}/third_party/libwebrtc_version.ini" ]]; then
  INI="${PLUGIN}/third_party/libwebrtc_version.ini"
  LVER="$(sed -n 's/^[[:space:]]*binary_version[[:space:]]*=[[:space:]]*//p' "$INI" | head -1)"
  LBASE="$(sed -n 's/^[[:space:]]*download_url[[:space:]]*=[[:space:]]*//p' "$INI" | head -1)"
  case "$(dpkg --print-architecture)" in
    arm64) LARCH=arm64 ;;
    *) LARCH=x64 ;;
  esac
  LZIP="${PLUGIN}/third_party/downloads/libwebrtc-linux-${LARCH}-release.zip"
  if [[ ! -f "$LZIP" ]]; then
    mkdir -p "$(dirname "$LZIP")"
    LURL="${LBASE}/${LVER}/libwebrtc-linux-${LARCH}-release.zip"
    log "预下载 libwebrtc：${LURL}"
    if ! curl -fL --retry 2 --connect-timeout 15 -o "$LZIP" "$LURL"; then
      rm -f "$LZIP"
      if [[ -n "${GITHUB_PROXY:-}" ]]; then
        log "直连失败，改用镜像：${GITHUB_PROXY}"
        curl -fL --retry 3 --connect-timeout 15 -o "$LZIP" "${GITHUB_PROXY%/}/${LURL}" || rm -f "$LZIP"
      fi
    fi
    # 校验：至少 1MB 且能列出 libwebrtc.so，否则视为下载失败
    if [[ ! -s "$LZIP" ]] || [[ "$(wc -c <"$LZIP")" -lt 1048576 ]] || ! unzip -l "$LZIP" 2>/dev/null | grep -q "libwebrtc.so"; then
      rm -f "$LZIP"
      echo "libwebrtc 预下载失败或内容损坏（可设置 GITHUB_PROXY=https://ghfast.top 走镜像）" >&2
      exit 1
    fi
  fi
  log "libwebrtc 预编译包就绪：${LZIP}"
fi

# ---------------------------------------------------------------
# 构建与打包
# ---------------------------------------------------------------
if [[ "$APPIMAGE_ONLY" == "0" ]]; then
  log "构建通用 deb + tar.gz（--variant generic）"
  bash tool/linux_build_deb.sh --variant generic
fi
if [[ "$DEB_ONLY" == "0" ]]; then
  log "构建 AppImage"
  bash tool/build_appimage.sh
fi
