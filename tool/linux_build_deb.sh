#!/usr/bin/env bash
# 在 Linux 上构建 Flutter release，并按目标商店的规范打出 deb。
#
# 三种变体：
#   --variant kylin     银河麒麟 V10 DEB 规范（/opt/apps/<pkg>/ 全套 + /usr/share 启动器与图标）
#   --variant uos       统信 UOS 应用商店规范（/opt/apps/<appid>/{entries,files,info,doc}，不写 /usr/share）
#   --variant generic   两家规范的公共子集（默认，用于直接 dpkg 安装/自测）
#
# 用法：
#   tool/linux_build_deb.sh --variant kylin
#   tool/linux_build_deb.sh --variant uos
#   tool/linux_build_deb.sh --variant uos --no-build      # 复用已有 bundle
#   SIGNING_KEY=<keyid> tool/linux_build_deb.sh --variant kylin   # 顺带签名（需 dpkg-sig）
#
# 产物：dist/<pkg>_<version>_<arch>.deb + dist/WFLanChat-<version>-linux-<arch>.tar.gz
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_ID="${APP_ID:-cn.wildfirechat.lanchat}"
APP_NAME_EN="WFLanChat"
APP_NAME_ZH="野火邻信"
APP_COMMENT="无中心服务器局域网聊天工具"
MAINTAINER="${MAINTAINER:-Wildfire Chat <support@wildfirechat.cn>}"
BINARY_NAME="wflanchat"

DO_BUILD=1
KEEP_WORK=0
ASSEMBLE_ONLY=0
VARIANT="${VARIANT:-generic}"
SIGNING_KEY="${SIGNING_KEY:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --variant) VARIANT="${2:-}"; shift 2 ;;
    --variant=*) VARIANT="${1#*=}"; shift ;;
    --no-build) DO_BUILD=0; shift ;;
    --keep-work) KEEP_WORK=1; shift ;;
    --assemble-only) DO_BUILD=0; ASSEMBLE_ONLY=1; KEEP_WORK=1; shift ;;
    --sign) SIGNING_KEY="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,26p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "未知参数：$1" >&2; exit 2 ;;
  esac
done

log()  { printf '\033[1;34m[deb]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[deb]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[deb]\033[0m %s\n' "$*" >&2; exit 1; }

case "$VARIANT" in
  generic|uos|kylin) ;;
  *) die "未知变体：${VARIANT}（可选 generic/uos/kylin）" ;;
esac

# ---------------------------------------------------------------- 环境检查
if [[ "$(uname -s)" != "Linux" ]]; then
  if [[ "${SKIP_OS_CHECK:-0}" == "1" ]]; then
    warn "非 Linux 环境，跳过系统检查（仅用于本地校验安装树）"
  else
    die "本脚本必须在 Linux 上运行（当前：$(uname -s)）"
  fi
fi
need=(find md5sum)
command -v flutter >/dev/null 2>&1 || [[ "$DO_BUILD" == "0" ]] || \
  die "找不到 flutter，请先运行 tool/linux_setup_env.sh 或使用 tool/docker/build.sh"
[[ "$ASSEMBLE_ONLY" == "1" ]] || need+=(dpkg-deb)
for c in "${need[@]}"; do command -v "$c" >/dev/null 2>&1 || die "缺少命令：$c"; done

# flutter_webrtc 的 third_party/CMakeLists.txt 用了 file(ARCHIVE_EXTRACT)，
# 要求 CMake >= 3.18（麒麟 V10 自带 3.16、Debian 10 自带 3.13 都不够）。
if [[ "$DO_BUILD" == "1" ]]; then
  CMAKE_VER="$(cmake --version 2>/dev/null | head -1 | awk '{print $3}')"
  if [[ -z "$CMAKE_VER" || "$(printf '%s\n3.18\n' "$CMAKE_VER" | sort -V | head -1)" != "3.18" ]]; then
    for d in /opt/cmake/bin /usr/local/cmake/bin "$HOME/cmake/bin" "$HOME/wflan-build/cmake/bin"; do
      if [[ -x "$d/cmake" ]]; then
        export PATH="$d:$PATH"
        warn "系统 CMake ${CMAKE_VER:-缺失} 过旧，改用 ${d}/cmake ($("$d/cmake" --version | head -1 | awk '{print $3}'))"
        break
      fi
    done
    cmake --version >/dev/null 2>&1 || die "CMake >= 3.18 是必需的（flutter_webrtc 依赖 ARCHIVE_EXTRACT）"
  fi
fi

# ---------------------------------------------------------------- 架构与版本
case "$(uname -m)" in
  x86_64|amd64)    UNAME_ARCH=amd64; FLUTTER_ARCH_DIR=x64 ;;
  aarch64|arm64)   UNAME_ARCH=arm64; FLUTTER_ARCH_DIR=arm64 ;;
  loongarch64)     UNAME_ARCH=loongarch64; FLUTTER_ARCH_DIR=arm64 ;;
  mips64|mips64el) UNAME_ARCH=mips64el; FLUTTER_ARCH_DIR=mips64el ;;
  sw_64|sw64)      UNAME_ARCH=sw64; FLUTTER_ARCH_DIR=sw64 ;;
  *) die "未识别的 CPU 架构：$(uname -m)" ;;
esac
ARCH="${ARCH:-$UNAME_ARCH}"

FULL_VERSION="$(awk '/^version:/{print $2; exit}' pubspec.yaml)"
[[ -n "$FULL_VERSION" ]] || die "无法从 pubspec.yaml 读出 version"
APP_VERSION="${FULL_VERSION%%+*}"
BUILD_NUMBER="${FULL_VERSION##*+}"
[[ "$BUILD_NUMBER" == "$FULL_VERSION" ]] && BUILD_NUMBER=0
STORE_VERSION="${APP_VERSION}.${BUILD_NUMBER}"   # 1.0.1.7（UOS 要求 4 段纯数字）

# ---------------------------------------------------------------- 变体差异
# APP_SUBDIR：bundle 放在 /opt/apps/<pkg>/ 下的哪一层
#   uos/generic → files/（UOS 规范要求 files 目录）
#   kylin       → 根目录（麒麟规范：动态库放 /opt/apps/<pkg>/lib/）
# EXEC_SUBPATH：desktop 里 Exec 的相对路径
case "$VARIANT" in
  uos)
    DEB_VERSION="${VERSION:-$STORE_VERSION}"
    APP_SUBDIR="files"
    EXEC_SUBPATH="files/bin/${APP_ID}"
    WITH_USR_SHARE=0        # 商店包由商店服务建立 /usr/share 链接
    WITH_ENTRIES=1
    WITH_INFO=1
    ;;
  kylin)
    DEB_VERSION="${VERSION:-${APP_VERSION}-${BUILD_NUMBER}}"
    APP_SUBDIR=""
    EXEC_SUBPATH="${BINARY_NAME}"
    WITH_USR_SHARE=1        # 麒麟规范：/usr/share/applications + /usr/share/icons
    WITH_ENTRIES=0
    WITH_INFO=0
    ;;
  generic)
    DEB_VERSION="${VERSION:-${APP_VERSION}-${BUILD_NUMBER}}"
    APP_SUBDIR="files"
    EXEC_SUBPATH="files/${BINARY_NAME}"
    WITH_USR_SHARE=1
    WITH_ENTRIES=1
    WITH_INFO=1
    ;;
esac

log "变体：${VARIANT}  应用：${APP_NAME_ZH} (${APP_ID})"
log "版本：deb=${DEB_VERSION}  UOS info=${STORE_VERSION}  架构：${ARCH}  Flutter 构建目录：${FLUTTER_ARCH_DIR}"

# ---------------------------------------------------------------- 1. Flutter 构建
BUNDLE_DIR="build/linux/${FLUTTER_ARCH_DIR}/release/bundle"
if [[ "$DO_BUILD" == "1" ]]; then
  log "flutter pub get"
  flutter pub get
  log "flutter build linux --release"
  flutter build linux --release \
    --build-name="$APP_VERSION" --build-number="$BUILD_NUMBER"
else
  warn "跳过构建，复用现有 bundle"
fi
[[ -x "${BUNDLE_DIR}/${BINARY_NAME}" ]] || die "找不到构建产物：${BUNDLE_DIR}/${BINARY_NAME}"
log "bundle 大小：$(du -sh "$BUNDLE_DIR" | cut -f1)"

# ---------------------------------------------------------------- 1.5 随包中文字体
# Flutter 在 Linux 上不会把缺失的 CJK 字形回退到系统字体（麒麟/统信下中文变方块），
# 所以把思源黑体随包带上：应用启动时用 FontLoader 从 <安装目录>/data/fonts 加载，
# 见 lib/theme/cjk_font.dart。字体是 SIL OFL 授权，许可证一并放进 doc/。
FONT_SRC="linux/packaging/fonts"
if [[ -d "$FONT_SRC" ]]; then
  install -d "${BUNDLE_DIR}/data/fonts"
  cp -f "${FONT_SRC}"/*.otf "${FONT_SRC}"/*.ttf "${BUNDLE_DIR}/data/fonts/" 2>/dev/null || true
  log "随包字体：$(ls "${BUNDLE_DIR}/data/fonts" 2>/dev/null | tr '\n' ' ')"
fi

# ---------------------------------------------------------------- 2. 组装安装树
WORK="build/deb/${VARIANT}/${APP_ID}"
APPDIR="${WORK}/opt/apps/${APP_ID}"
rm -rf "$WORK"
install -d "$WORK/DEBIAN" "${APPDIR}/doc"

BUNDLE_DEST="${APPDIR}"
[[ -n "$APP_SUBDIR" ]] && BUNDLE_DEST="${APPDIR}/${APP_SUBDIR}"
install -d "$BUNDLE_DEST"
# bundle 原样铺开：wflanchat + lib/ + data/ 的相对布局必须保持
cp -a "${BUNDLE_DIR}/." "${BUNDLE_DEST}/"
chmod 755 "${BUNDLE_DEST}/${BINARY_NAME}"
if [[ -d "${BUNDLE_DEST}/flameshot" ]]; then
  find "${BUNDLE_DEST}/flameshot" -type f -name 'flameshot' -exec chmod 755 {} + || true
fi

# UOS 规范目录树里程序入口在 files/bin/<appid>，这里做一个软链过去：
# Flutter 用 /proc/self/exe 解析真实路径，软链不影响 data/lib 的定位。
if [[ "$VARIANT" == "uos" ]]; then
  install -d "${APPDIR}/files/bin"
  ln -sfn "../${BINARY_NAME}" "${APPDIR}/files/bin/${APP_ID}"
fi

# 图标
ICON_SRC="linux/packaging/icons/hicolor"
if [[ "$WITH_USR_SHARE" == "1" ]]; then
  install -d "$WORK/usr/share/applications" "$WORK/usr/share/icons"
  cp -a "${ICON_SRC}/." "$WORK/usr/share/icons/hicolor/"
  find "$WORK/usr/share/icons/hicolor" \( -name '*.png' -o -name '*.svg' \) -exec chmod 644 {} +
fi
if [[ "$WITH_ENTRIES" == "1" ]]; then
  install -d "${APPDIR}/entries/applications" "${APPDIR}/entries/icons"
  cp -a "${ICON_SRC}/." "${APPDIR}/entries/icons/hicolor/"
  find "${APPDIR}/entries/icons/hicolor" \( -name '*.png' -o -name '*.svg' \) -exec chmod 644 {} +
fi

# desktop
EXEC_PATH="/opt/apps/${APP_ID}/${EXEC_SUBPATH}"
render_desktop() {
  sed -e "s|@APP_ID@|${APP_ID}|g" \
      -e "s|@APP_NAME_EN@|${APP_NAME_EN}|g" \
      -e "s|@APP_NAME_ZH@|${APP_NAME_ZH}|g" \
      -e "s|@APP_COMMENT@|${APP_COMMENT}|g" \
      -e "s|@EXEC_PATH@|${EXEC_PATH}|g" \
      linux/packaging/deb/app.desktop.in
}
if [[ "$WITH_USR_SHARE" == "1" ]]; then
  render_desktop > "$WORK/usr/share/applications/${APP_ID}.desktop"
  chmod 644 "$WORK/usr/share/applications/${APP_ID}.desktop"
fi
if [[ "$WITH_ENTRIES" == "1" ]]; then
  render_desktop > "${APPDIR}/entries/applications/${APP_ID}.desktop"
  chmod 644 "${APPDIR}/entries/applications/${APP_ID}.desktop"
fi

# UOS info.json
if [[ "$WITH_INFO" == "1" ]]; then
  sed -e "s|@APP_ID@|${APP_ID}|g" \
      -e "s|@APP_NAME_ZH@|${APP_NAME_ZH}|g" \
      -e "s|@STORE_VERSION@|${STORE_VERSION}|g" \
      -e "s|@ARCH@|${ARCH}|g" \
      linux/packaging/deb/info.json.in > "${APPDIR}/info"
  chmod 644 "${APPDIR}/info"
fi

# 文档 / 许可证
for f in LICENSE LICENSE.md COPYING native_tools/LICENSE.flameshot native_tools/NOTICE.md linux/packaging/fonts/LICENSE-OFL.txt; do
  [[ -f "$f" ]] && cp -f "$f" "${APPDIR}/doc/" 2>/dev/null || true
done
{
  echo "${APP_NAME_ZH} (${APP_NAME_EN}) ${DEB_VERSION}"
  echo "Copyright (c) Wildfire Chat"
  echo
  echo "本程序为局域网即时通信客户端，详细许可见 /opt/apps/${APP_ID}/doc/。"
} > "${APPDIR}/doc/copyright"
chmod 644 "${APPDIR}/doc/copyright"
{ echo "${APP_ID} (${DEB_VERSION}) unstable; urgency=medium"; echo;
  echo "  * 发布 ${DEB_VERSION}。"; echo;
  echo " -- ${MAINTAINER}  $(date -R)"; } | gzip -9n > "${APPDIR}/doc/changelog.gz"
chmod 644 "${APPDIR}/doc/changelog.gz"

# /usr/share/doc 只给需要它的变体（麒麟规范要求有文档目录）
if [[ "$WITH_USR_SHARE" == "1" ]]; then
  install -d "$WORK/usr/share/doc/${APP_ID}"
  cp -f "${APPDIR}/doc/copyright" "$WORK/usr/share/doc/${APP_ID}/copyright"
  cp -f "${APPDIR}/doc/changelog.gz" "$WORK/usr/share/doc/${APP_ID}/changelog.gz"
  chmod 644 "$WORK/usr/share/doc/${APP_ID}"/*
fi

# ---------------------------------------------------------------- 3. control
compute_depends() {
  # 必须在绝对路径下算：dpkg-shlibdeps 会 cd 到临时目录，相对路径会失效。
  local appdir_abs="$ROOT/build/deb/${VARIANT}/${APP_ID}/opt/apps/${APP_ID}"
  local libdir="${appdir_abs}/${APP_SUBDIR:+${APP_SUBDIR}/}lib"
  local bins=() so=""
  bins+=("${appdir_abs}/${APP_SUBDIR:+${APP_SUBDIR}/}${BINARY_NAME}")
  while IFS= read -r -d '' so; do bins+=("$so"); done \
    < <(find "$libdir" -maxdepth 1 -name '*.so*' -type f -print0 2>/dev/null)

  if command -v dpkg-shlibdeps >/dev/null 2>&1; then
    local tmp="$ROOT/build/deb/.shlibdeps"
    rm -rf "$tmp"; mkdir -p "$tmp/debian"
    printf 'Source: %s\n\nPackage: %s\nArchitecture: %s\n' "$APP_ID" "$APP_ID" "$ARCH" > "$tmp/debian/control"
    local out
    # 注意 -l 必须紧跟目录（-l<dir>），写成 "-l <dir>" 会把目录当成输入文件。
    if out=$(cd "$tmp" && dpkg-shlibdeps -O -l"$libdir" \
              --ignore-missing-info "${bins[@]}" 2>/dev/null); then
      out="${out#shlibs:Depends=}"
      rm -rf "$tmp"
      # 去重、去空、保留顺序；不同发行版对同一个库的包名不同，给备选：
      #   libgcc1（Debian 10）/ libgcc-s1（Ubuntu 20.04+、麒麟 V10）
      #   libappindicator3-1 / libayatana-appindicator3-1
      #   libgdk-pixbuf2.0-0 / libgdk-pixbuf-2.0-0（Ubuntu 24.04 改名）
      out=$(printf '%s' "$out" | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$' \
            | sed 's/^libgcc1\(.*\)$/libgcc1\1 | libgcc-s1/' \
            | sed 's/^libappindicator3-1\(.*\)$/libappindicator3-1\1 | libayatana-appindicator3-1/' \
            | sed 's/^libayatana-appindicator3-1\(.*\)$/libayatana-appindicator3-1\1 | libappindicator3-1/' \
            | sed 's/^libgdk-pixbuf2\.0-0\(.*\)$/libgdk-pixbuf2.0-0\1 | libgdk-pixbuf-2.0-0/' \
            | awk '!seen[$0]++' \
            | paste -sd, - | sed 's/,/, /g')
      if [[ -n "$out" ]]; then printf '%s' "$out"; return 0; fi
    fi
    rm -rf "$tmp"
  fi

  # 兜底清单：GTK3 embedder + 本项目插件的常见运行库。
  cat <<'EOF'
libgtk-3-0 | libgtk-3-0t64, libglib2.0-0 | libglib2.0-0t64, libstdc++6, libc6 (>= 2.28), libx11-6, libxext6, libxfixes3, libxi6, libxcursor1, libxinerama1, libxrandr2, libxrender1, libxkbcommon0, libpulse0, libasound2 | libasound2t64, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, libsqlite3-0
EOF
}

DEPENDS="$(compute_depends)"
[[ -n "$DEPENDS" ]] || DEPENDS="libgtk-3-0, libstdc++6, libc6"
log "Depends: ${DEPENDS}"

INSTALLED_SIZE=$(( $(du -sk "$WORK" | cut -f1) - $(du -sk "$WORK/DEBIAN" | cut -f1) ))
# 用 # 作分隔符：Depends 里含 |（备选包），不能用 | 当分隔符
sed -e "s#@APP_ID@#${APP_ID}#g" \
    -e "s#@DEB_VERSION@#${DEB_VERSION}#g" \
    -e "s#@ARCH@#${ARCH}#g" \
    -e "s#@MAINTAINER@#${MAINTAINER}#g" \
    -e "s#@INSTALLED_SIZE@#${INSTALLED_SIZE}#g" \
    -e "s#@DEPENDS@#${DEPENDS}#g" \
    -e "s#@APP_NAME_ZH@#${APP_NAME_ZH}#g" \
    -e "s#@APP_COMMENT@#${APP_COMMENT}#g" \
    linux/packaging/deb/control.in > "$WORK/DEBIAN/control"
chmod 644 "$WORK/DEBIAN/control"

# ---------------------------------------------------------------- 4. 权限与 md5
find "$WORK" -type d -exec chmod 755 {} +
find "$WORK" -type f -exec chmod 644 {} +
chmod 755 "${BUNDLE_DEST}/${BINARY_NAME}"
if [[ -d "${BUNDLE_DEST}/flameshot" ]]; then
  ( cd "${BUNDLE_DIR}" && find flameshot -type f -perm -u+x -print0 2>/dev/null ) |
    while IFS= read -r -d '' f; do chmod 755 "${BUNDLE_DEST}/${f}"; done
  find "${BUNDLE_DEST}/flameshot" -type f -name 'flameshot' -exec chmod 755 {} + || true
fi

( cd "$WORK" && find . -type f ! -path './DEBIAN/*' -print0 | sort -z |
    xargs -0 md5sum | sed 's| \./|  |' ) > "$WORK/DEBIAN/md5sums"
chmod 644 "$WORK/DEBIAN/md5sums"

# ---------------------------------------------------------------- 5. 打 deb
mkdir -p dist
OUT="dist/${APP_ID}_${DEB_VERSION}_${ARCH}.deb"
TARBALL="dist/${APP_NAME_EN}-${DEB_VERSION}-linux-${ARCH}.tar.gz"
if [[ "$ASSEMBLE_ONLY" == "1" ]]; then
  warn "仅组装安装树（--assemble-only），未生成 deb"
  log "安装树：${WORK}"
  find "$WORK" -maxdepth 4 -type d | sed 's/^/    /' | head -30
  log "control 预览："
  sed 's/^/    /' "$WORK/DEBIAN/control"
  exit 0
fi

rm -f "$OUT"
log "dpkg-deb 打包 -> ${OUT}"
# --root-owner-group：root:root 属主；-Zxz：兼容麒麟 V10 的 dpkg 1.19
dpkg-deb --build --root-owner-group -Zxz "$WORK" "$OUT" >/dev/null

if [[ -n "$SIGNING_KEY" ]]; then
  if command -v dpkg-sig >/dev/null 2>&1; then
    log "签名（dpkg-sig，key=${SIGNING_KEY}）"
    dpkg-sig --sign builder -k "$SIGNING_KEY" "$OUT" >/dev/null
    gpg --armor --export "$SIGNING_KEY" > "${OUT}.asc" 2>/dev/null || true
    log "公钥：${OUT}.asc（目标机导入后 dpkg 校验可通过）"
  else
    warn "设置了 SIGNING_KEY 但没有 dpkg-sig，跳过签名（apt-get install dpkg-sig）"
  fi
fi

# 免安装压缩包（便于排查/绿色运行）
rm -f "$TARBALL"
tar -C "$BUNDLE_DIR" -czf "$TARBALL" .

[[ "$KEEP_WORK" == "1" ]] || rm -rf "$WORK"

log "完成（variant=${VARIANT}）："
ls -lh "$OUT" "$TARBALL" 2>/dev/null | sed 's/^/    /'
[[ -f "${OUT}.asc" ]] && ls -lh "${OUT}.asc" | sed 's/^/    /'
log "安装：sudo dpkg -i ${OUT}"
log "卸载：sudo dpkg -r ${APP_ID}"
