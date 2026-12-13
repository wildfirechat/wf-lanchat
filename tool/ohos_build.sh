#!/usr/bin/env bash
# 野火邻信 HarmonyOS NEXT 构建入口。
#
# 用法：
#   tool/ohos_build.sh enable     启用鸿蒙依赖覆盖并 pub get
#   tool/ohos_build.sh disable    移除鸿蒙依赖覆盖，恢复其它平台依赖
#   tool/ohos_build.sh doctor     检查鸿蒙工具链
#   tool/ohos_build.sh build [debug|profile|release]
#   tool/ohos_build.sh run        在已连接的鸿蒙设备/模拟器上运行
#   tool/ohos_build.sh clean      flutter clean（鸿蒙 SDK）
#
# 可用环境变量覆盖默认路径：
#   FLUTTER_OHOS=/opt/flutter_flutter
#   DEVECO_TOOLS=/Applications/DevEco-Studio.app/Contents
#   DEVECO_SDK_HOME=$DEVECO_TOOLS/sdk
#   OHOS_SDK_HOME=$HOME/Library/OpenHarmony/Sdk
#   NODE_HOME=$DEVECO_TOOLS/tools/node
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FLUTTER_OHOS="${FLUTTER_OHOS:-/opt/flutter_flutter}"
DEVECO_TOOLS="${DEVECO_TOOLS:-/Applications/DevEco-Studio.app/Contents}"
DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$DEVECO_TOOLS/sdk}"
OHOS_SDK_HOME="${OHOS_SDK_HOME:-$HOME/Library/OpenHarmony/Sdk}"
NODE_HOME="${NODE_HOME:-$DEVECO_TOOLS/tools/node}"

OVERRIDES_TEMPLATE="$ROOT/tool/ohos/pubspec_overrides.yaml"
OVERRIDES_ACTIVE="$ROOT/pubspec_overrides.yaml"

log() { printf '\033[1;34m[ohos]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[ohos] %s\033[0m\n' "$*" >&2; exit 1; }

setup_env() {
  [[ -x "$FLUTTER_OHOS/bin/flutter" ]] || \
    die "找不到鸿蒙 Flutter SDK：${FLUTTER_OHOS}（可用 FLUTTER_OHOS 指定）"
  [[ -d "$DEVECO_SDK_HOME" ]] || \
    die "找不到 HarmonyOS SDK：${DEVECO_SDK_HOME}（可用 DEVECO_SDK_HOME 指定）"

  export PATH="$FLUTTER_OHOS/bin:$NODE_HOME/bin:$DEVECO_TOOLS/tools/ohpm/bin:$DEVECO_TOOLS/tools/hvigor/bin:$PATH"
  # hvigor 在 HarmonyOS 产品下会忽略 ohos/local.properties，只认环境变量
  export DEVECO_SDK_HOME
  export HOS_SDK_HOME="$DEVECO_SDK_HOME"
  export OHOS_SDK_HOME
  export NODE_HOME
  # flutter_sound 仓库 example 里有 gitcode 缺失的 Git LFS 对象，构建用不到
  export GIT_LFS_SKIP_SMUDGE=1
}

enable() {
  setup_env
  cp "$OVERRIDES_TEMPLATE" "$OVERRIDES_ACTIVE"
  log "已启用鸿蒙依赖覆盖：pubspec_overrides.yaml"
  flutter pub get
}

disable() {
  rm -f "$OVERRIDES_ACTIVE"
  log "已移除 pubspec_overrides.yaml"
  local flutter_bin
  flutter_bin="$(command -v flutter || true)"
  if [[ "$flutter_bin" == "$FLUTTER_OHOS/bin/flutter" ]]; then
    log "当前 PATH 中的 flutter 仍是鸿蒙 SDK，请切换回标准 Flutter 后执行 flutter pub get"
  else
    flutter pub get
    log "如需与仓库提交的 lock 完全一致：git checkout -- pubspec.lock && flutter pub get"
  fi
}

command="${1:-}"
case "$command" in
  enable)
    enable
    ;;
  disable)
    disable
    ;;
  doctor)
    setup_env
    flutter doctor -v
    ;;
  build)
    mode="${2:-debug}"
    case "$mode" in
      debug | profile | release) ;;
      *) die "build 模式只能是 debug / profile / release" ;;
    esac
    enable
    if [[ "$mode" != debug ]]; then
      log "提示：profile/release 的 AOT 使用 x64 版 gen_snapshot，Apple Silicon 需 Rosetta"
    fi
    flutter build hap "--$mode"
    log "产物：build/ohos/hap/entry-default-signed.hap"
    ;;
  run)
    enable
    flutter run -d ohos
    ;;
  clean)
    setup_env
    flutter clean
    ;;
  *)
    sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
