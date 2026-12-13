#!/bin/bash
# 从 Flutter Linux release bundle 构建 AppImage（支持 x86_64 / arm64 原生构建）。
#
# 用法：./tool/build_appimage.sh
#   - 架构默认取宿主机（x86_64 / aarch64），也可显式指定：ARCH=arm64 ./tool/build_appimage.sh
#   - 首次运行会自动下载对应架构的 appimagetool（AppImageKit continuous release）
#   - 在容器里（无 FUSE）也能跑：内部用 APPIMAGE_EXTRACT_AND_RUN=1
#   - 产物：dist/WFLanChat-<version>-linux-<amd64|arm64>.AppImage
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# 架构映射：宿主机 uname → Flutter 构建目录 / AppImageKit 工具架构 / Debian 式产物命名
HOST_ARCH="${ARCH:-$(uname -m)}"
case "$HOST_ARCH" in
  x86_64|amd64)  FLUTTER_ARCH_DIR=x64;   TOOL_ARCH=x86_64;  APPIMAGE_ARCH=x86_64;  APP_ARCH=amd64 ;;
  aarch64|arm64) FLUTTER_ARCH_DIR=arm64; TOOL_ARCH=aarch64; APPIMAGE_ARCH=aarch64; APP_ARCH=arm64 ;;
  *) echo "错误：不支持的架构 ${HOST_ARCH}（支持 x86_64 / arm64）" >&2; exit 1 ;;
esac

VERSION="$(grep -m1 '^version:' "${PROJECT_ROOT}/pubspec.yaml" | sed 's/.*: *//; s/+.*//')"
BUNDLE_DIR="${PROJECT_ROOT}/build/linux/${FLUTTER_ARCH_DIR}/release/bundle"
APPDIR="${PROJECT_ROOT}/dist/AppDir-${APP_ARCH}"
TOOL_DIR="${PROJECT_ROOT}/tool/appimage"
APPIMAGE_TOOL="${TOOL_DIR}/appimagetool-${TOOL_ARCH}.AppImage"
OUTPUT="${PROJECT_ROOT}/dist/WFLanChat-${VERSION}-linux-${APP_ARCH}.AppImage"

if [[ ! -d "${BUNDLE_DIR}" ]]; then
  echo "错误：找不到 release bundle，请先运行 flutter build linux --release" >&2
  exit 1
fi

mkdir -p "${TOOL_DIR}"

# GitHub Releases 在部分网络不可直连：设置 GITHUB_PROXY 走镜像，例如
#   GITHUB_PROXY=https://ghfast.top ./tool/build_appimage.sh
download_github() {
  local url="$1" out="$2"
  if curl -fL --retry 2 --connect-timeout 15 -o "${out}" "${url}"; then
    return 0
  fi
  if [[ -n "${GITHUB_PROXY:-}" ]]; then
    echo "直连失败，改用镜像：${GITHUB_PROXY}"
    curl -fL --retry 3 --connect-timeout 15 -o "${out}" "${GITHUB_PROXY%/}/${url}"
    return $?
  fi
  echo "错误：下载失败 ${url}（可用 GITHUB_PROXY=https://ghfast.top 走镜像）" >&2
  return 1
}

if [[ ! -x "${APPIMAGE_TOOL}" ]]; then
  echo "下载 appimagetool（${TOOL_ARCH}）..."
  download_github \
    "https://github.com/AppImage/AppImageKit/releases/download/continuous/appimagetool-${TOOL_ARCH}.AppImage" \
    "${APPIMAGE_TOOL}"
  chmod +x "${APPIMAGE_TOOL}"
fi

# AppImage runtime 预下载（appimagetool 默认会自己去 GitHub 下载，直连可能失败）
RUNTIME_FILE="${TOOL_DIR}/runtime-${TOOL_ARCH}"
if [[ ! -f "${RUNTIME_FILE}" ]]; then
  echo "下载 AppImage runtime（${TOOL_ARCH}）..."
  if ! download_github \
    "https://github.com/AppImage/AppImageKit/releases/download/continuous/runtime-${TOOL_ARCH}" \
    "${RUNTIME_FILE}"; then
    rm -f "${RUNTIME_FILE}"
  fi
fi

# 清理并重建 AppDir
rm -rf "${APPDIR}"
mkdir -p "${APPDIR}"

# 复制 bundle 内容
cp -a "${BUNDLE_DIR}/." "${APPDIR}/"

# 应用 ID 必须与 my_application.cc 里的 APPLICATION_ID 一致，
# 这样 GNOME Shell 才能通过 StartupWMClass 匹配到正确的应用栏图标。
APP_ID="cn.wildfirechat.lanchat"

# AppImage 要求在 AppDir 根目录有一个 .desktop 文件和一个同名图标。
# 这里的 .desktop 文件负责文件管理器中的图标展示，
# 并带 StartupWMClass 让运行中的窗口在顶栏/概览显示正确图标。
cat > "${APPDIR}/${APP_ID}.desktop" <<EOF
[Desktop Entry]
Name=WFLanChat
Comment=无中心服务器局域网聊天工具
Exec=wflanchat
Icon=${APP_ID}
Type=Application
Categories=Network;InstantMessaging;
Terminal=false
StartupWMClass=${APP_ID}
EOF

# 复制一份最大尺寸图标到 AppDir 根目录，作为 AppImage 自身的图标。
cp "${APPDIR}/share/icons/hicolor/512x512/apps/${APP_ID}.png" \
   "${APPDIR}/${APP_ID}.png"

# AppImage 运行时需要 AppDir 根目录有一个 AppRun 入口。
# appimagetool 新版理论上会根据 .desktop 的 Exec 自动生成，但实测未生成，
# 这里显式创建 wrapper 脚本：
#   - 无参数或普通参数时启动 wflanchat
#   - 传入 --install-desktop-entry 时把 .desktop 和图标安装到用户目录，
#     让 GNOME/KDE 任务栏显示正确图标
cat > "${APPDIR}/AppRun" <<'EOF'
#!/bin/bash
# AppImage 入口 wrapper
set -euo pipefail

# AppImage 运行时会注入 APPIMAGE（原始 AppImage 路径）和 APPDIR（挂载点）
APPIMAGE_PATH="${APPIMAGE:-}"
APPDIR_PATH="${APPDIR:-$(cd "$(dirname "$0")" && pwd)}"
APP_ID="cn.wildfirechat.lanchat"

if [[ "${1:-}" == "--install-desktop-entry" ]]; then
  echo "安装 WFLanChat 桌面入口..."
  mkdir -p "${HOME}/.local/share/icons/hicolor"
  cp -a "${APPDIR_PATH}/share/icons/hicolor/." "${HOME}/.local/share/icons/hicolor/"
  mkdir -p "${HOME}/.local/share/applications"
  cat > "${HOME}/.local/share/applications/${APP_ID}.desktop" <<DESKTOP_EOF
[Desktop Entry]
Name=WFLanChat
Comment=无中心服务器局域网聊天工具
Exec=${APPIMAGE_PATH}
Icon=${APP_ID}
Type=Application
Categories=Network;InstantMessaging;
Terminal=false
StartupWMClass=${APP_ID}
DESKTOP_EOF
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "${HOME}/.local/share/applications" 2>/dev/null || true
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -f -t "${HOME}/.local/share/icons/hicolor" 2>/dev/null || true
  fi
  echo "完成。可通过启动器或 ~/.local/share/applications/${APP_ID}.desktop 启动。"
  exit 0
fi

exec "${APPDIR_PATH}/wflanchat" "$@"
EOF
chmod +x "${APPDIR}/AppRun"

# 构建 AppImage
rm -f "${OUTPUT}"

# 容器/Docker 里通常没有 FUSE：让 appimagetool 自己解压后再执行
export APPIMAGE_EXTRACT_AND_RUN=1
# appimagetool 没有 --arch 选项：用 ARCH 环境变量指定目标架构（x86_64 / aarch64）；
# --no-appstream 跳过 appstream 校验（容器里没有 appstreamcli）
export ARCH="${APPIMAGE_ARCH}"
APPIMAGE_ARGS=(--no-appstream)

# 如果本地缓存了 type2-runtime，优先使用，避免网络抖动导致构建失败。
# 缓存路径与 appimagetool 同级；没有缓存时让 appimagetool 自行下载。
if [[ -f "${RUNTIME_FILE}" ]]; then
  echo "使用本地缓存 runtime：${RUNTIME_FILE}"
  "${APPIMAGE_TOOL}" "${APPIMAGE_ARGS[@]}" --runtime-file "${RUNTIME_FILE}" "${APPDIR}" "${OUTPUT}"
else
  "${APPIMAGE_TOOL}" "${APPIMAGE_ARGS[@]}" "${APPDIR}" "${OUTPUT}"
fi

echo "AppImage 已生成：${OUTPUT}"
