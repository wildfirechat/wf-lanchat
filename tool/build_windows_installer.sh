#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_VERSION=""
while IFS= read -r line; do
  line="${line%$'\r'}"
  if [[ "$line" =~ ^version:[[:space:]]*([^+[:space:]]+) ]]; then
    APP_VERSION="${BASH_REMATCH[1]}"
    break
  fi
done < pubspec.yaml

if [[ -z "$APP_VERSION" ]]; then
  printf '错误：无法从 pubspec.yaml 读取应用版本。\n' >&2
  exit 1
fi

ISCC_EXE=""
if [[ -n "${ISCC:-}" ]]; then
  ISCC_EXE="$ISCC"
elif command -v iscc >/dev/null 2>&1; then
  ISCC_EXE="$(command -v iscc)"
elif command -v ISCC.exe >/dev/null 2>&1; then
  ISCC_EXE="$(command -v ISCC.exe)"
else
  for candidate in \
    "$HOME/Tools/InnoSetup6/ISCC.exe" \
    "/c/Program Files (x86)/Inno Setup 6/ISCC.exe" \
    "/c/Program Files/Inno Setup 6/ISCC.exe"; do
    if [[ -f "$candidate" ]]; then
      ISCC_EXE="$candidate"
      break
    fi
  done
fi

if [[ -z "$ISCC_EXE" ]]; then
  printf '错误：未找到 Inno Setup 6，请安装后重试，或通过 ISCC 环境变量指定 ISCC.exe 路径。\n' >&2
  exit 1
fi

printf '构建 WFLanChat %s Windows Release...\n' "$APP_VERSION"
flutter build windows --release

printf '使用 Inno Setup 生成安装包...\n'
MSYS2_ARG_CONV_EXCL='*' "$ISCC_EXE" \
  "/DMyAppVersion=$APP_VERSION" \
  "windows/packaging/setup.iss"

INSTALLER="build/installer/WFLanChat-Setup-$APP_VERSION.exe"
if [[ ! -f "$INSTALLER" ]]; then
  printf '错误：Inno Setup 已完成，但未找到安装包：%s\n' "$INSTALLER" >&2
  exit 1
fi

printf '安装包已生成：%s\n' "$ROOT_DIR/$INSTALLER"
