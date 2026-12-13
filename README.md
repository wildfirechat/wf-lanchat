# 野火邻信（WFLanChat）

一款纯局域网、无中心服务器的即时通讯工具。同一局域网内的设备可自动发现、直接建立 TCP 连接，支持单聊与群聊、@提及、音视频通话，以及文本、图片、语音、文件等多种消息类型，聊天记录仅保存在本地。

---

## 下载

| 平台 | 下载方式                                                                                                      |
|------|---------------------------------------------------------------------------------------------------------------|
| iOS | [App Store](https://apps.apple.com/cn/app/id6797183182)（`itms-apps://itunes.apple.com/cn/app/id6797183182`） |
| macOS | [Mac App Store](https://apps.apple.com/app/id6797183182)（`macappstore://itunes.apple.com/app/id6797183182`） |
| Android | Releases                                                                                |
| Windows | Releases                                                           |
| Linux | Releases                                                                    |
| HarmonyOS NEXT | 源码编译                                                                                                      |

> iOS / macOS 通过 App Store 分发；其余平台的安装包在 Releases 页面发布。

---

## 特点

- **无中心服务器**：设备之间通过 UDP 广播发现 + TCP 直连通信，无需注册、登录或外部网络。
- **自动发现设备**：同一局域网内设备自动上线、离线检测（8 秒未收到广播视为离线），头像右下角在线状态点实时展示。
- **多种消息类型**：文本、图片、语音、文件消息；大文件（> 1 MB）自动分片传输；桌面端支持拖拽文件发送、截屏直发（集成 flameshot 截图工具）。
- **群聊（群主中心制）**：创建群聊、拉人/移出成员、修改群名；消息由群主统一编号扇出，成员离线后上线自动补拉历史；群事件（建群/加入/移出/退群）有系统消息；群主离线时禁止发送并明确提示。
- **@提及**：群内 @成员、@所有人；键入 `@` 弹出成员候选列表，也可长按成员头像快捷插入；被@的消息在气泡内高亮，会话列表显示红色「有人@我」标记（已读即消），且**突破群免打扰**弹系统通知。
- **一对一音视频通话**：支持语音/视频通话，PC 端独立通话窗口，聊天记录中保留通话记录消息。
- **身份信任与防冒充**：每台设备持有 Ed25519 身份密钥对，deviceId 与公钥绑定；连接握手时验签防冒名，设备详情页展示信任状态，身份异常时明确提示。
- **消息管理**：发送失败自动重试、消息撤回（含重新编辑）、转发、回复、复制、删除；单聊有「正在输入」提示。
- **消息搜索**：会话名/摘要过滤 + 消息内容全文搜索，命中可直接跳转到对应消息定位。
- **会话管理**：置顶、免打扰、清空消息、未读角标；群聊群头像按成员九宫格拼接。
- **本地通知**：新消息弹系统通知（Windows toast / macOS / Linux / Android / iOS）；窗口最小化、关闭到托盘或失焦时仍计未读；托盘未读数、任务栏角标/闪动、macOS Dock 角标同步更新。免打扰会话不弹通知、不闪任务栏（群 @ 我除外），但未读角标照常累计。
- **设备管理**：设备备注名、设备分组、黑名单（屏蔽后不再接收消息）、自定义头像（设置后自动同步给对端）。
- **聊天记录本地存储**：使用 drift 数据库存储会话与消息，接收文件保存在应用私有目录。
- **跨平台支持**：Android / iOS / HarmonyOS NEXT / Windows / macOS / Linux。
- **自适应界面**：移动端采用底部 Tab 布局，桌面端采用三栏布局。
- **设备信息展示**：设备详情页展示设备名（取自系统，不可修改）、平台版本、IP、最后在线时间、首次联系时间、信任状态。
- **个性化设置**：界面语言（中文/English）、主题模式（浅色/深色/跟随系统）、全局字体缩放（90%–145%）。
- **桌面端增强**：系统托盘（可配置关闭窗口时最小化到托盘）、登录后自动启动、独立图片预览窗口（多窗口引擎）、任务栏/Dock 未读提醒。
- **可配置端口**：UDP 发现端口与 TCP 服务端口可在设置中修改。
- **桌面端单实例**：同一台机器上同时只能运行一个桌面端实例，避免数据库/文件冲突。

---

## 适用场景

- 会议室、活动现场临时沟通
- 办公室无外部网络时的文件/消息传递
- 家庭或小团队局域网内聊天
- 对隐私敏感、不希望消息经过公网服务器的用户

---

## 技术栈

| 模块 | 选型 | 说明 |
|------|------|------|
| 跨平台框架 | Flutter | 同时覆盖移动端与桌面端 |
| 状态管理 | Riverpod | 异步状态管理 |
| 本地数据库 | drift | 类型安全，支持流式查询 |
| 自动发现 | UDP 广播 | 每台设备周期性广播自身信息 |
| 网络传输 | dart:io Socket/ServerSocket | 设备间直连 |
| 消息协议 | 自定义二进制帧 | 长度前缀解决粘包，支持二进制媒体 |
| 媒体能力 | 平台抽象层 | 便于适配 HarmonyOS NEXT |

---

## 运行与构建

### 环境要求

- Flutter SDK ≥ 3.41（当前使用 Flutter 3.47.5）
- Dart SDK ≥ 3.11（当前使用 Dart 3.13.4）
- Android Studio / Xcode / Visual Studio Code 等（按需）

### 安装依赖

```bash
flutter pub get
```

### 生成数据库代码

```bash
flutter pub run build_runner build --delete-conflicting-outputs
```

### 运行

```bash
# Android
flutter run

# iOS
flutter run -d ios

# macOS
flutter run -d macos

# Windows
flutter run -d windows

# Linux
flutter run -d linux

# HarmonyOS NEXT（需要 ohos 环境；构建子命令是 hap 而非 ohos）
flutter run -d ohos
```

### 构建 release

```bash
# Android APK（需自备签名，见下方「Android 签名」；仅 arm64 架构）
flutter build apk --release --target-platform android-arm64

# Android App Bundle
flutter build appbundle --release

# iOS
flutter build ios

# macOS
flutter build macos

# Windows
flutter build windows

# Linux
flutter build linux

# HarmonyOS NEXT（产物为带签名的 hap：build/ohos/hap/entry-default-signed.hap）
flutter build hap
```

#### Android 签名

仓库**不包含**任何签名密钥。发布版构建前先生成自己的密钥库并填写凭据：

```bash
keytool -genkeypair -v -keystore android/app/your-release.jks \
  -alias your-alias -keyalg RSA -keysize 2048 -validity 10000
cp android/key.properties.example android/key.properties   # 再填入口令与别名
```

`android/app/build.gradle.kts` 在存在签名配置时用其中的密钥为 release 包签名；
**配置缺失时会回退到 debug 签名并打印告警**，方便贡献者本地构建，但 debug 签名的包
不能用于发布（无法覆盖升级、部分系统会拦截）。

##### 把密钥库放在仓库外（推荐）

维护者可以把 `key.properties` + `.jks` 放在仓库外，彻底避免误提交：

```properties
# ~/.gradle/gradle.properties
wflanchat.keyProperties=/abs/path/to/signing/android/key.properties
```

此时该 key.properties 里的 `storeFile` 建议写绝对路径：

```properties
storePassword=…
keyPassword=…
keyAlias=…
storeFile=/abs/path/to/signing/android/app/your-release.jks
```

CI 也可以用环境变量：`export WFLANCHAT_KEY_PROPERTIES=/abs/path/android/key.properties`。

> 密钥务必离线备份：丢失后已安装用户将无法覆盖升级。


#### Windows 安装包（Inno Setup）

项目使用 Inno Setup 6 将 Windows Release 产物打包为可安装程序，打包配置位于 `windows/packaging/setup.iss`，简繁中文语言包位于 `windows/packaging/languages/`。

安装包支持英文、简体中文、繁体中文、日语、韩语、德语、法语、西班牙语、巴西葡萄牙语、俄语、阿拉伯语共 11 种语言，并包含 flameshot 截图工具及其 Qt 运行依赖、GPL 许可声明，以及 VC++ 运行时缺失检测和静默安装逻辑。

1. 安装 [Inno Setup 6](https://jrsoftware.org/isdl.php)，确保可以调用 `ISCC.exe`。
2. 构建 Windows Release：

   ```bash
   flutter build windows --release
   ```

3. 生成安装包：

   ```bash
   # ISCC.exe 已加入 PATH 时
   iscc windows\packaging\setup.iss

   # 本机便携版 Inno Setup（Git Bash）
   "$HOME/Tools/InnoSetup6/ISCC.exe" "windows/packaging/setup.iss"
   ```

4. 安装包输出到 `build/installer/WFLanChat-Setup-<版本>.exe`。默认安装到当前用户目录，无需管理员权限，用户也可在安装界面选择为所有用户安装。

修改应用版本时，需要同步更新 `pubspec.yaml` 的 `version` 和 `windows/packaging/setup.iss` 的 `#define MyAppVersion`，然后重新执行上述构建和打包命令。若 `build/windows/x64/runner/Release/` 已是最新构建产物，可以只重新执行第 3 步。

---

## 使用说明

1. **启动应用**：打开后自动生成本机 `deviceId` 并启动 UDP 发现和 TCP 服务。
2. **修改昵称**：在「我的 → 修改昵称」中设置昵称；设备名取自本机系统（不可修改），昵称未设置时回退显示设备名，获取不到则显示「用户」。
3. **开始聊天**：
   - 移动端：进入「设备」页，点击在线设备开始聊天；或进入「消息」页查看历史会话。
   - 桌面端：左侧边栏切到「通讯录」，点击设备；或点击历史会话。
4. **发送消息**：在聊天页可发送文本、图片（相册/拍照）、语音、文件；桌面端支持拖拽文件到聊天区发送、工具栏截屏发送。
5. **群聊**：会话列表右上角「+」发起群聊；群主可拉人/移出成员/改群名；输入 `@` 选择要提醒的成员（或长按成员头像插入），被@的成员会收到强提醒。
6. **音视频通话**：单聊聊天页工具栏可发起语音/视频通话（桌面端为独立通话窗口）。
   - 同一局域网内通话无需额外配置；**跨网络/跨 NAT 通话**需先在「设置 → 系统设置 → TURN 服务器」
     （移动端：「设置 → 系统设置」）中添加 TURN 服务地址（可添加多个，支持填用户名/密码）。
   - 填写的服务器会作为 WebRTC 的 `iceServers`，由 ICE 自动选择直连或中继路径。
7. **消息操作**：长按（移动端）或右键（桌面端）消息可复制、撤回（可重新编辑）、转发、回复、删除、保存文件。
8. **会话操作**：长按（移动端）或右键（桌面端）会话可置顶、免打扰、清空消息、删除会话。
9. **端口设置**：在「我的 → 端口设置」（移动端）或左侧边栏「设置 → 系统设置」（桌面端）中修改 UDP/TCP 端口，保存后自动重启服务。
   - UDP 发现端口默认 `9877`。
   - TCP 服务端口默认 `0`（系统随机分配），可指定固定端口。

---

## 权限说明

### Android

已在 `AndroidManifest.xml` 声明：

- `INTERNET`
- `ACCESS_NETWORK_STATE`
- `ACCESS_WIFI_STATE`
- `CHANGE_WIFI_MULTICAST_STATE`
- `READ_EXTERNAL_STORAGE` / `WRITE_EXTERNAL_STORAGE`
- `READ_MEDIA_IMAGES` / `READ_MEDIA_VIDEO` / `READ_MEDIA_AUDIO`（Android 13+）
- `RECORD_AUDIO`
- `CAMERA`

首次使用拍照、相册、录音、文件选择时，应用会动态申请对应权限。

### iOS / macOS

已配置 Info.plist 权限描述：

- `NSLocalNetworkUsageDescription`：本地网络发现与消息收发
- `NSCameraUsageDescription`：拍照发送
- `NSMicrophoneUsageDescription`：录制语音
- `NSPhotoLibraryUsageDescription`：选择相册图片

macOS 已启用 App Sandbox，并在 `Release.entitlements` 中配置了网络（客户端与服务端）、相机、麦克风、用户选定文件读写等必要 entitlement；截屏等能力通过系统 API 实现。

### HarmonyOS NEXT

已预留平台抽象层（`HarmonyOSChatMediaProvider`、`HarmonyOSChatPermissionProvider`），构建 HarmonyOS NEXT 时需要：

1. 在 `pubspec.yaml` 中将相关插件切换为 openharmony-tpc / openharmony-sig 的 ohos 适配版本：
   - `flutter_sound` → [openharmony-sig/flutter_sound](https://gitcode.com/openharmony-sig/flutter_sound.git)
   - `shared_preferences` / `image_picker` / `file_picker` / `path_provider` / `url_launcher` / `device_info_plus` / `package_info_plus` → [openharmony-tpc/flutter_packages](https://gitcode.com/openharmony-tpc/flutter_packages.git)
   - `permission_handler_ohos` → [openharmony-sig/flutter_permission_handler](https://gitcode.com/openharmony-sig/flutter_permission_handler.git)
   - `flutter_local_notifications` → [openharmony-sig/fluttertpc_flutter_local_notifications](https://gitcode.com/openharmony-sig/fluttertpc_flutter_local_notifications.git)（需与主依赖 22.x 的 API 对齐）
2. 在 `ohos/entry/src/main/module.json5` 中声明麦克风、读写媒体等权限。

---

## 已知限制

- **HarmonyOS NEXT 媒体/文件选择**：当前为占位实现，需接入鸿蒙版插件后完整实现。
- **跨子网**：默认仅支持同一子网/VLAN 内互通；跨局域网互通可以联系野火官开发中继服务。
- **后台保活**：移动端后台连接受系统限制，当前以亮屏使用为主。
- **消息内容未加密**：已实现设备身份信任与防冒充（握手验签），但消息内容本身不加密，局域网内传输可被嗅探；内容加密为可选增强方向。
- **群聊依赖群主在线**：群主中心制下，群主离线时该群禁止发送（v2 设计决策）；暂不支持群主迁移/转让。

---

## 项目结构

```
lib/
├── main.dart                      # 应用入口
├── models/                        # 数据模型（设备信息、在线设备）
├── l10n/                          # 多语言字符串（中/英）
├── theme/                         # 主题与配色
├── platform/                      # 平台抽象层（媒体、权限）
├── protocol/                      # 自定义二进制消息协议
├── providers/                     # Riverpod 状态提供者
├── services/                      # 核心服务（发现、TCP、数据库、群聊、通话、身份、托盘等）
├── pc/                            # PC 独立窗口引擎（图片预览窗、通话窗）
├── ui/                            # UI 页面
│   ├── desktop/                   # 桌面端三栏布局
│   ├── mobile/                    # 移动端底部 Tab 布局
│   └── widgets/                   # 共用组件（聊天面板、消息气泡、@候选列表等）
└── utils/                         # 工具类（日志、@提及、头像颜色等）
```

---


## 协议简介

设备间通信采用自定义二进制帧：

```
[4 bytes: 总长度] [1 byte: 消息类型] [4 bytes: JSON 元数据长度] [JSON 元数据] [二进制 Payload]
```

消息类型包括：心跳、身份握手（验签）、文本、图片、语音、文件、文件元数据、文件分片、文件确认、送达回执、撤回、音视频通话信令，以及群聊帧族（上行、扇出、回执、撤回扇出、补拉请求/响应、成员变更、踢出通知）。

---

## 许可证

本项目基于 [Apache License 2.0](LICENSE) 开源。

第三方组件（flameshot、Qt、Noto 字体与表情等）的许可证及源码获取方式见
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
