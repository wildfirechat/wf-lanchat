#!/bin/bash
# 把当前 bundle 的图标和 .desktop 文件安装到用户目录，
# 让 GNOME/KDE 等桌面环境的任务栏/启动器能显示正确的应用图标。
#
# 支持两种运行方式：
#   1. 在 release bundle 目录运行：./install_desktop_entry.sh
#   2. 在源码 linux/packaging 目录运行：./install_desktop_entry.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ID="cn.wildfirechat.lanchat"
DESKTOP_FILE="${APP_ID}.desktop"

# 自动识别图标目录：bundle 里是 share/icons/hicolor，源码里是 icons/hicolor
if [[ -d "${SCRIPT_DIR}/share/icons/hicolor" ]]; then
  ICONS_SRC="${SCRIPT_DIR}/share/icons/hicolor"
  # bundle 模式：二进制就在脚本同级目录
  EXEC_BIN="${SCRIPT_DIR}/wflanchat"
elif [[ -d "${SCRIPT_DIR}/icons/hicolor" ]]; then
  ICONS_SRC="${SCRIPT_DIR}/icons/hicolor"
  # 源码模式：尝试定位构建产物
  EXEC_BIN="$(cd "${SCRIPT_DIR}/../../build/linux/x64/release/bundle" && pwd)/wflanchat"
else
  echo "错误：找不到 hicolor 图标目录。请在 release bundle 目录或 linux/packaging 目录运行本脚本。" >&2
  exit 1
fi

if [[ ! -x "${EXEC_BIN}" ]]; then
  echo "错误：找不到可执行文件：${EXEC_BIN}。请先 flutter build linux --release。" >&2
  exit 1
fi

echo "安装 WFLanChat 桌面入口..."

# 复制图标到用户图标主题目录
mkdir -p "${HOME}/.local/share/icons/hicolor"
cp -a "${ICONS_SRC}/." "${HOME}/.local/share/icons/hicolor/"

# 生成带绝对路径 Exec 的 .desktop 文件
mkdir -p "${HOME}/.local/share/applications"
cat > "${HOME}/.local/share/applications/${DESKTOP_FILE}" <<EOF
[Desktop Entry]
Name=WFLanChat
Comment=无中心服务器局域网聊天工具
Exec=${EXEC_BIN}
Icon=${APP_ID}
Type=Application
Categories=Network;InstantMessaging;
Terminal=false
StartupWMClass=${APP_ID}
EOF

# 刷新桌面数据库
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "${HOME}/.local/share/applications"
fi

# 刷新图标主题缓存
if command -v gtk-update-icon-cache >/dev/null 2>&1; then
  gtk-update-icon-cache -f -t "${HOME}/.local/share/icons/hicolor" 2>/dev/null || true
fi

echo "完成。可通过启动器或 ~/.local/share/applications/${DESKTOP_FILE} 启动。"
