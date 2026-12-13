# HarmonyOS NEXT 构建指南

本项目一套代码同时支持 Android / iOS / Windows / macOS / Linux / HarmonyOS NEXT。
鸿蒙版不能直接用 pub.dev 依赖构建：部分插件需要换成 openharmony 适配 fork，
并且要求使用鸿蒙版 Flutter SDK。本文档描述完整的环境、切换与构建方法。

> 2026-11-15 在本机（Apple Silicon / DevEco Studio 26 / HarmonyOS SDK 26）实测：
> `flutter build hap --debug` 构建成功，产物
> `build/ohos/hap/entry-default-signed.hap`（约 200 MB）。
> `--release` / `--profile` 因 AOT 工具链限制暂不可用，见第 5 节。

## 1. 工具链版本（重要）

| 组件 | 版本 / 路径 |
|------|-------------|
| 鸿蒙 Flutter SDK | `/opt/flutter_flutter`，tag `3.41.10-ohos-1.0.1`（Dart 3.11.5） |
| DevEco Studio | 26.0.0（`/Applications/DevEco-Studio.app`） |
| HarmonyOS SDK | 26.0.0（`/Applications/DevEco-Studio.app/Contents/sdk`） |
| OpenHarmony SDK（hdc） | 26.0.0（`~/Library/OpenHarmony/Sdk`） |
| ohpm / node / hvigorw | DevEco 自带（`tools/ohpm`、`tools/node`、`tools/hvigor`） |

**为什么必须是 3.41.x 而不是 3.35.x**：主工程已升级到
`flutter_local_notifications ^22.3.2`，其依赖链要求 Dart >= 3.10；而
3.35.x 的鸿蒙 SDK 只有 Dart 3.9.2，`flutter pub get` 会直接解析失败
（`flutter_local_notifications >=21.0.0-dev.1 which requires SDK version >=3.10.0`）。

如果本机 `/opt/flutter_flutter` 还在 3.35 分支，先切换：

```bash
cd /opt/flutter_flutter
git fetch origin --tags
git checkout 3.41.10-ohos-1.0.1
bin/flutter --version   # 首次会重新下载 Dart SDK 与 ohos 引擎产物
```

## 2. 一条命令切换 / 构建

```bash
tool/ohos_build.sh doctor          # 检查鸿蒙工具链（flutter doctor -v）
tool/ohos_build.sh enable          # 启用鸿蒙依赖并 flutter pub get
tool/ohos_build.sh build debug     # 构建带签名的 debug HAP
tool/ohos_build.sh run             # 连接鸿蒙真机/模拟器后运行
tool/ohos_build.sh disable         # 构建其它平台前恢复依赖
```

脚本内部会设置好以下环境变量（手工执行 flutter 命令时也需要）：

```bash
export PATH=/opt/flutter_flutter/bin:/Applications/DevEco-Studio.app/Contents/tools/node/bin:/Applications/DevEco-Studio.app/Contents/tools/ohpm/bin:/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:$PATH
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export HOS_SDK_HOME=$DEVECO_SDK_HOME
export OHOS_SDK_HOME=$HOME/Library/OpenHarmony/Sdk
export NODE_HOME=/Applications/DevEco-Studio.app/Contents/tools/node
export GIT_LFS_SKIP_SMUDGE=1
```

几个容易踩的坑：

- **`DEVECO_SDK_HOME` 必须设置**。hvigor 在 `runtimeOS: HarmonyOS` 的产品下
  会忽略 `ohos/local.properties`，只从环境变量读 SDK 路径；漏掉会报
  `00303217 Invalid value of 'DEVECO_SDK_HOME'`。
- **`GIT_LFS_SKIP_SMUDGE=1` 必须设置**。`flutter_sound` 的 gitcode 仓库在
  `example/` 里带 Git LFS 大文件，服务端缺对象，不跳过会导致 `pub get` 失败。
- 构建子命令是 `flutter build hap`，不是 `flutter build ohos`。

## 3. 依赖切换（pubspec_overrides.yaml）

鸿蒙 fork **不再**写在 `pubspec.yaml` 的注释块里，而是放在
[`tool/ohos/pubspec_overrides.yaml`](tool/ohos/pubspec_overrides.yaml)。
`tool/ohos_build.sh enable` 会把它复制成根目录的 `pubspec_overrides.yaml`
（该文件已加入 `.gitignore`），`disable` 时删除。
`disable` 后的 `pub get` 可能把若干包解析到比仓库 lock 更新的版本；
要让 `pubspec.lock` 与提交版本完全一致，再执行
`git checkout -- pubspec.lock && flutter pub get`。

这样做的原因：鸿蒙 fork 的版本需要跟随鸿蒙 SDK 调整，且不能污染
Android / iOS / 桌面端的依赖解析。

当前覆盖项与实测解析版本：

| 包 | 覆盖来源 | 版本 |
|----|----------|------|
| path_provider | gitcode `openharmony-sig/flutter_packages` | 2.1.0 |
| shared_preferences | gitcode `openharmony-tpc/flutter_packages` | 2.2.0 |
| image_picker | 同上，`br_image_picker-v1.1.2_ohos` | 1.1.2 |
| url_launcher | 同上，`br_url_launcher-v6.3.0_ohos` | 6.3.0 |
| flutter_sound | `openharmony-sig/flutter_sound`，`br_v9.28.0_ohos` | 9.28.0 |
| flutter_webrtc | `openharmony-sig/fluttertpc_flutter_webrtc`，`br_3.41_dev` | 1.6.3 |
| permission_handler | `openharmony-sig/flutter_permission_handler` | 10.4.3 |
| flutter_local_notifications | `openharmony-sig/fluttertpc_flutter_local_notifications`，`22.0.1-ohos-1.0.0-beta.1` | 22.0.1 |
| open_filex | `openharmony-sig/fluttertpc_open_filex` | 4.7.0 |
| sqlite3_flutter_libs | `CPF-Flutter/fluttertpc_sqlite3_flutter_libs`，`0.5.41-ohos-1.0.0` | 0.5.41 |
| sqlite3 | 本地补丁副本 `tool/ohos/sqlite3`（2.9.4） | 2.9.4 |

不切换的插件：

- `device_info_plus` / `package_info_plus`：继续用 pub.dev 主包，
  另加 `device_info_plus_ohos` / `package_info_plus_ohos` 实现包（已在
  `pubspec.yaml` 的 dependencies 里）。
- `file_picker` / `record` / `audioplayers`：没有可用的 ohos override，
  代码侧已按平台降级（鸿蒙端文件/图片选择暂未实现）。

## 4. 构建产物与签名

```bash
tool/ohos_build.sh build debug
# ✓ Built build/ohos/hap/entry-default-signed.hap
```

- 包名：`cn.wildfirechat.lanchat`（`ohos/AppScope/app.json5`）
- **签名需自行配置**：仓库不包含签名材料。用 DevEco Studio 打开 `ohos/`，
  在 File → Project Structure → Signing Configs 勾选自动签名（需登录华为开发者账号），
  生成的 `ohos/signature/` 已被 `.gitignore` 忽略，请勿提交。
- **debug profile 带设备 UDID 白名单**：只能安装到 profile 里已登记的设备；
  换设备时重新自动签名，或在 AppGallery Connect 把新 UDID 加进调试 Profile。
  设备 UDID 可用 `hdc shell bm get -u` 获取。
- 安装（设备已连接、`hdc` 在 PATH 中）：

```bash
hdc install build/ohos/hap/entry-default-signed.hap
```

## 5. debug / profile / release 的差别

| 模式 | 是否可用 | 说明 |
|------|----------|------|
| debug | ✅ | JIT，HAP 内含 `kernel_blob.bin`，约 200 MB |
| profile | ❌ | 需要 AOT `gen_snapshot` |
| release | ❌ | 同上 |

鸿蒙引擎只提供 **x64 版** AOT 工具（`ohos-arm64-release/darwin-x64/gen_snapshot`），
Apple Silicon 上必须依赖 Rosetta 才能运行。本机 Rosetta 不可用
（`arch -x86_64 /usr/bin/true` 报 `Bad CPU type`），因此 profile/release 构建会在
`Target ohos_aot_release_ohos-arm64 failed` 处失败。

解决方式（任选其一）：

1. 安装 Rosetta 后重试：
   `sudo softwareupdate --install-rosetta --agree-to-license`
2. 在 Intel Mac 或 x64 Linux 构建机上构建 release；
3. 等鸿蒙 Flutter SDK 提供 `darwin-arm64` 版 AOT 工具（目前 3.41 / 3.47 分支
   均只有 `darwin-x64`）。

debug 包可以直接装到白名单设备上做功能验证。

## 6. sqlite3 / drift 的鸿蒙适配

`drift` 依赖 `package:sqlite3` 的 FFI 实现。pub.dev 版 `sqlite3` 不认识
`ohos` 平台，打开数据库时会抛 `UnsupportedError`。本项目用两层处理：

1. `sqlite3_flutter_libs` 换成 CPF-Flutter 的鸿蒙分支。它的 ohos 插件通过
   ohpm 依赖 `sqlite3-native-library`，构建时把 `libsqlite3.so`
   （arm64 + x86_64）打进 HAP 的 `libs/<abi>/`。
2. `sqlite3` 换成本地补丁副本 [`tool/ohos/sqlite3`](tool/ohos/sqlite3/PATCHED.md)
   （pub.dev 2.9.4 + `load_library.dart` 的 ohos 分支，从
   `libsqlite3.so` 加载）。2.9.4 满足 drift 2.31 的 `sqlite3 ^2.6.0` 约束，
   且带 drift 需要的 `sqlite3.jsonb` API。

补丁只影响鸿蒙构建；其它平台仍解析到 pub.dev 的 sqlite3 3.x。

## 7. 已知运行时风险（需真机验证）

以下能力只在编译层面验证通过，尚未在鸿蒙真机上跑过：

- drift / sqlite3：`libsqlite3.so` 的 dlopen 与数据库读写
- `flutter_sound` 录音、`open_filex` 打开文件
- `flutter_webrtc` 音视频通话（HAP 内已包含 `libohos_webrtc.so`）
- `flutter_local_notifications` 本地通知（fork 版本 22.0.1，主工程用 22.3.x，
  API 可能有细微差异，代码已按 22.x 写法保留）
- 鸿蒙权限：`ohos/entry/src/main/module.json5` 已声明 INTERNET / 网络状态 /
  MICROPHONE / CAMERA / READ_MEDIA / WRITE_MEDIA

## 8. 常见问题

| 现象 | 原因 / 处理 |
|------|-------------|
| `00303217 Invalid value of 'DEVECO_SDK_HOME'` | 没设 `DEVECO_SDK_HOME`，见第 2 节 |
| `smudge filter lfs failed` | 没设 `GIT_LFS_SKIP_SMUDGE=1` |
| `requires SDK version >=3.10.0` | 还在用 3.35 的鸿蒙 SDK，切到 3.41.10 |
| `Bad CPU type in executable`（release） | 缺 Rosetta，见第 5 节 |
| `hvigor ... 00306046` | `ohos/build-profile.json5` 的 `useNormalizedOHMUrl` 必须为 `true`（已配置） |
| `flutter pub get` 后其它平台编译异常 | 忘了 `tool/ohos_build.sh disable`，根目录还留着 `pubspec_overrides.yaml` |
