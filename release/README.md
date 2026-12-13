# 发布产物（Release 附件）

本目录用于集中存放每次发版的构建产物，**二进制不入库**（见根目录 `.gitignore`），
只在发版时打包上传到 Gitee/GitHub 的 Releases 页面。

当前版本：**1.0.1 (build 7)**

| 平台 | 文件 | 说明 |
|---|---|---|
| Android | `android/WFLanChat-1.0.1-android-arm64-v8a-release.apk` | 签名 APK，arm64-v8a（推荐，现代手机） |
| Android | `android/WFLanChat-1.0.1-android-armeabi-v7a-release.apk` | 签名 APK，armeabi-v7a（老 32 位设备） |
| Android | `android/WFLanChat-1.0.1-android-x86_64-release.apk` | 签名 APK，x86_64（模拟器等） |
| Android | `android/WFLanChat-1.0.1-android-universal-release.apk` | 全架构兜底包（体积大，仅新装用） |
| Linux arm64 | `linux-arm64/cn.wildfirechat.lanchat_1.0.1-7_arm64.deb` | 标准 deb（`/opt/apps/...` 布局，`dpkg -i` 安装） |
| Linux arm64 | `linux-arm64/WFLanChat-1.0.1-7-linux-arm64.tar.gz` | 免安装，解压即用 |
| Linux arm64 | `linux-arm64/WFLanChat-1.0.1-linux-arm64.AppImage` | AppImage（`chmod +x` 后直接运行） |
| Linux amd64 | `linux-amd64/cn.wildfirechat.lanchat_1.0.1-7_amd64.deb` | 标准 deb（x86_64） |
| Linux amd64 | `linux-amd64/WFLanChat-1.0.1-7-linux-amd64.tar.gz` | 免安装（x86_64） |
| Linux amd64 | `linux-amd64/WFLanChat-1.0.1-linux-amd64.AppImage` | AppImage（x86_64） |
| Windows | `WFLanChat-Setup-1.0.1.exe` | Inno Setup 安装程序（11 种语言，含 flameshot 与 VC 运行时检测） |
| 校验 | `SHA256SUMS.txt`、`android/android-SHA256SUMS.txt`、`linux-arm64/linux-arm64-SHA256SUMS.txt`、`linux-amd64/linux-amd64-SHA256SUMS.txt` | SHA-256 校验和 |

## 构建命令

```bash
# Android（分架构签名 APK，证书需自备：android/key.properties + .jks）
flutter build apk --release --split-per-abi
flutter build apk --release            # universal 兜底

# Linux arm64/x86_64：Docker 原生构建（标准 deb + tar.gz + AppImage）
tool/docker/build_generic.sh
```

网络受限时用环境变量指定代理/镜像（脚本/文档中不写死地址）：
`GITHUB_PROXY`、`FLUTTER_STORAGE_BASE_URL`、`PUB_HOSTED_URL`、`DART_SDK_BASE_URL`、
`HTTP_PROXY` / `HTTPS_PROXY` / `NO_PROXY`。

- `tool/docker/build_generic.sh` 默认构建宿主机架构；跨架构构建：
  `tool/docker/build_generic.sh --arch amd64`（arm64 宿主机上需要 QEMU：
  `docker run --privileged --rm tonistiigi/binfmt --install amd64`）；
- 已知限制：AppImage 的运行时在文件头 e_ident 里带 `AI` 标记，会让 QEMU binfmt
  的匹配规则失效（`Exec format error`），所以在 arm64 宿主机上构建 **amd64 AppImage**
  时是「arm64 容器里跑 aarch64 版 appimagetool + x86_64 runtime」交叉打包的
  （产物本身在真实 x86_64 Linux 上运行没有问题）。

## 注意

- Android 分架构 APK 的 versionCode 由 Flutter 按 `基础号×1000+ABI 码` 生成
  （arm64-v8a=2007、armeabi-v7a=1007、x86_64=4007），后续发版建议统一发分架构包；
- Linux deb 未做 GPG 签名（直装/内部分发没问题，自建 apt 源需另行签名）；
- 包内 `flameshot` 截图工具来自构建机的 `native_tools/linux/`（不随仓库分发）。
