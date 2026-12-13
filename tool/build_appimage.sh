#!/bin/bash
# 从 Flutter Linux release bundle 构建 AppImage。
# 用法：./tool/build_appimage.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUNDLE_DIR="${PROJECT_ROOT}/build/linux/x64/release/bundle"
APPDIR="${PROJECT_ROOT}/dist/AppDir"
APPIMAGE_TOOL="${PROJECT_ROOT}/tool/appimage/appimagetool-x86_64.AppImage"
OUTPUT="${PROJECT_ROOT}/dist/wflanchat-x86_64.AppImage"

if [[ ! -d "${BUNDLE_DIR}" ]]; then
  echo "错误：找不到 release bundle，请先运行 flutter build linux --release" >&2
  exit 1
fi

if [[ ! -x "${APPIMAGE_TOOL}" ]]; then
  echo "错误：找不到 appimagetool：${APPIMAGE_TOOL}" >&2
  exit 1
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

# 如果本地缓存了 type2-runtime，优先使用，避免网络抖动导致构建失败。
# 缓存路径与 appimagetool 同级；没有缓存时让 appimagetool 自行下载。
RUNTIME_FILE="${PROJECT_ROOT}/tool/appimage/runtime-x86_64"
if [[ -f "${RUNTIME_FILE}" ]]; then
  echo "使用本地缓存 runtime：${RUNTIME_FILE}"
  "${APPIMAGE_TOOL}" --runtime-file "${RUNTIME_FILE}" "${APPDIR}" "${OUTPUT}"
else
  "${APPIMAGE_TOOL}" "${APPDIR}" "${OUTPUT}"
fi

echo "AppImage 已生成：${OUTPUT}"
