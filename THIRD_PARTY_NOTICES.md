# 第三方组件与许可声明

本仓库自身的许可证见根目录 `LICENSE`。以下为随本应用分发或构建时使用的第三方组件。

## Dart / Flutter 依赖

依赖清单见 `pubspec.yaml` 与 `pubspec.lock`，均来自 pub.dev。Flutter 构建产物中会自动包含
完整许可文本（`NOTICES.Z`），应用内「设置 → 关于 → 开源许可」可查看。

## 随发行包分发的第三方二进制

### flameshot（GPL-3.0-or-later）

- 用途：桌面端（Windows / Linux）截图功能，通过独立进程 `flameshot gui` 调用，
  未链接进本应用的 Dart/Flutter 代码，不构成派生作品。
- 源码：
  - 本项目使用的 fork：https://github.com/heavyrain2012/flameshot
  - 上游项目：https://github.com/flameshot-org/flameshot
- 许可证全文：`native_tools/LICENSE.flameshot`
- 第三方声明：`native_tools/NOTICE.md`
- 二进制文件**不在本仓库中**（体积原因），需按 `native_tools/README.md` 自行获取后放入
  `native_tools/`（对应目录已被 `.gitignore` 忽略）。

### Qt 6（LGPL-3.0）

随 flameshot 二进制一并分发的 Qt 运行库。如需替换/重新链接，可从上述 flameshot 源码
用系统 Qt 重新构建；许可证文本与源码获取方式见 flameshot 的发布包与其站点。

## 字体与表情

- Noto Sans CJK SC：SIL Open Font License 1.1，见 `linux/packaging/fonts/LICENSE-OFL.txt`
- Noto Emoji：见 `assets/sticker/noto_emoji/NOTICE.txt`
