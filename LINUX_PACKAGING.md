# 银河麒麟 V10 / 统信 UOS 安装包（deb）构建指南

产物（四个商店包 + 免安装压缩包）：

| 目标 | amd64 | arm64 |
|---|---|---|
| **统信 UOS 商店** | `cn.wildfirechat.lanchat_1.0.1.7_amd64.deb` | `cn.wildfirechat.lanchat_1.0.1.7_arm64.deb` |
| **银河麒麟商店** | `cn.wildfirechat.lanchat_1.0.1-7_amd64.deb` | `cn.wildfirechat.lanchat_1.0.1-7_arm64.deb` |

两家商店的规范不同，所以按 `--variant uos|kylin` 分别打包，见第 11 节。

## 1. 构建环境

| 架构 | 操作系统 | 用法 | 产物 |
|---|---|---|---|
| x86_64 | Ubuntu 24.04（glibc 2.39） | **Docker `debian:10` 容器内构建**（glibc 2.28） | `_amd64.deb` |
| arm64 | 银河麒麟 V10 SP1（glibc 2.31） | **debootstrap 的 Debian 10 arm64 chroot 内构建**（glibc 2.28） | `_arm64.deb` |

为什么不在宿主机直接建：Ubuntu 24.04 / 麒麟 V10 的 glibc 分别是 2.39 / 2.31，
编出来的二进制在更低版本系统上跑不了。两种架构都统一到 **Debian 10（glibc 2.28）**：
amd64 用 docker 容器，arm64 用 `debootstrap` 的 chroot，这样
**麒麟 V10 与统信 UOS 20 的 x86_64 / arm64 四种组合都能装同一份基线。**

## 2. 一次完整的构建命令

```bash
# ---- x86_64 构建机（Docker 容器内）----
docker exec wflan-build bash -lc \
  "export PATH=/opt/flutter/bin:\$PATH; cd /src && bash tool/linux_build_deb.sh"

# ---- arm64 构建机（银河麒麟 V10 SP1，本机构建）----
export PATH=/opt/flutter/bin:/opt/cmake/bin:$PATH
cd ~/Workspace/wflan-chat && bash tool/linux_build_deb.sh
```

macOS 侧的封装脚本 `tool/linux_remote.sh <主机>` 仍然可用（rsync 源码 + 远端构建 + 拉回 `dist/`）。

`tool/linux_build_deb.sh` 参数：`--no-build`（复用已有 bundle 只重打包）、
`--keep-work`（保留 `build/deb/<appid>/` 安装树）、`--assemble-only`（只组装，可在 macOS 上用
`SKIP_OS_CHECK=1` 校验目录结构）。

## 3. 环境准备（两种架构的构建机已就绪，重装时照此操作）

### 3.1 通用依赖
```bash
sudo apt-get install -y --no-install-recommends \
  clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev \
  libayatana-appindicator3-dev libpulse-dev libasound2-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  libsqlite3-dev libsecret-1-dev dpkg-dev
```
- `libayatana-appindicator3-dev`：`tray_manager` 的硬依赖（缺了 CMake 直接报错）。
- `dpkg-dev`：提供 `dpkg-shlibdeps`，用来生成准确的 `Depends`。

### 3.2 CMake 必须 ≥ 3.18
`flutter_webrtc` 的 `third_party/CMakeLists.txt` 用了 `file(ARCHIVE_EXTRACT)`：
- Debian 10 自带 3.13、麒麟 V10 自带 3.16 **都不够**；
- 已装 cmake 3.29.6 到 `/opt/cmake`（x64 的在容器 `/opt/cmake`，arm64 的在主机 `/opt/cmake`）；
- `tool/linux_build_deb.sh` 会自动检测并把 `/opt/cmake/bin` 加进 PATH。

### 3.3 Flutter SDK（3.47.9 stable）
- **x86_64**：官方 tarball
  `https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.47.9-stable.tar.xz`，
  解压到容器 `/opt/flutter`（需 `git config --global --add safe.directory /opt/flutter`）。
- **arm64**：**官方没有 linux-arm64 的 SDK 压缩包**（`releases/stable/linux/` 下只有 x64）。
  做法：拿同一个 x64 tarball 解压到 `/opt/flutter`，然后
  1) 删掉 `bin/cache/dart-sdk`、`bin/cache/artifacts`；
  2) 下载 arm64 的 Dart SDK：
     `https://storage.googleapis.com/flutter_infra_release/flutter/89c39edfdfae2949f6806e4a315c0c08522238b7/dart-sdk-linux-arm64.zip`
     解压到 `bin/cache/dart-sdk`（zip 内层就是 `dart-sdk/`），写 `bin/cache/dart-sdk.stamp`（内容为 engine hash）；
  3) `flutter precache --linux` → 自动拉 `linux-arm64{,-profile,-release}` 引擎产物；
  4) `flutter --version` 显示 `Flutter 3.47.9 / Dart 3.13.7` 即成功。

### 3.4 麒麟 V10 的 KYSEC 会拦住 `/opt` 下的程序
首次在银河麒麟上跑 `flutter` 会报 `KYSEC: 权限不够`（即使 `chmod +x` 也一样）。
`setstatus -f exectl warning` **不够**，需要：
```bash
sudo setstatus softmode        # 构建期间临时放开
# 构建完恢复：
sudo setstatus enable
```

### 3.5 flutter_webrtc 的预编译库要能下到
构建期会从 GitHub Releases 拉 `libwebrtc-linux-{x64,arm64}-release.zip`
（`webrtc-sdk/libwebrtc-wrapper`）。构建环境需能访问 GitHub；如需代理，请在构建机/容器内
自行设置 `HTTPS_PROXY` / `HTTP_PROXY`（CMake 的 `curl` 会读取这两个变量）。若下载中断，插件目录会留下 0 字节的 zip 和空的
`third_party/libwebrtc`，导致 `ninja: libwebrtc.so missing`——删掉
`linux/flutter/ephemeral/.plugin_symlinks/flutter_webrtc/third_party/{downloads,libwebrtc}` 重跑即可。

## 4. 包结构（麒麟 + 统信两家规范的交集）

```
/opt/apps/cn.wildfirechat.lanchat/          # 应用全部文件（麒麟规范）
├── files/                                  # Flutter bundle 原样：wflanchat + lib/ + data/
│   ├── wflanchat                           # 可执行文件（RPATH=$ORIGIN/lib）
│   ├── lib/*.so                            # libflutter_linux_gtk.so、libapp.so、插件库
│   ├── data/{icudtl.dat,flutter_assets/}
│   ├── share/icons/hicolor/…               # 运行时窗口图标
│   └── flameshot/<arch>/                   # 内置截图工具
├── entries/applications/<appid>.desktop    # 统信 UOS 商店规范
├── entries/icons/hicolor/…                 # 统信 UOS 商店规范
├── info                                    # 统信 UOS 商店 info.json（4 段纯数字版本）
└── doc/{copyright,changelog.gz,LICENSE…}
/usr/share/applications/cn.wildfirechat.lanchat.desktop
/usr/share/icons/hicolor/{16x16…512x512,scalable}/apps/cn.wildfirechat.lanchat.{png,svg}
/usr/share/doc/cn.wildfirechat.lanchat/{copyright,changelog.gz}
```

DEBIAN 目录下只有 `control` 和 `md5sums`——**没有任何 preinst/postinst/prerm/postrm**。

### 规范对照
| 规范要求 | 实现 |
|---|---|
| 全部文件在 `/opt/apps/<packagename>/` | ✅ `files/ entries/ doc/ info` |
| 包名 `a-z0-9.-+`、字母开头、≥2 字符 | ✅ `cn.wildfirechat.lanchat`（倒置域名，同时满足 UOS 商店 appid） |
| 版本号数字开头、可带 `-revision` | ✅ `1.0.1-7`（源自 `pubspec.yaml` 的 `1.0.1+7`） |
| control 必填 Package/Version/Architecture/Maintainer/Description | ✅ `linux/packaging/deb/control.in` |
| Section/Priority 取自 Debian 固定列表 | ✅ `net` / `optional` |
| `.desktop` 放 `/usr/share/applications/<name>.desktop`，必填 Name/Name[zh_CN]/Icon/Exec/Type | ✅ `linux/packaging/deb/app.desktop.in` |
| 图标按尺寸放 `hicolor/<size>/apps/<name>.png`，建议附 svg | ✅ 16/24/32/48/64/96/128/256/512 + scalable svg |
| 不用维护脚本 | ✅ |
| 依赖完整且跨版本可用 | ✅ `dpkg-shlibdeps` 实算，另加 `libgcc1\|libgcc-s1`、`libappindicator3-1\|libayatana-appindicator3-1` 备选 |
| 压缩格式兼容老 dpkg | ✅ `dpkg-deb -Zxz`（麒麟 V10 的 dpkg 1.19 不认 zstd） |

实测 `Depends`（amd64）：`libc6 (>= 2.28)`；arm64：`libc6 (>= 2.29)`。

## 5. 安装

```bash
sudo dpkg -i cn.wildfirechat.lanchat_1.0.1-7_amd64.deb    # 缺依赖时：sudo apt-get -f install
sudo dpkg -r cn.wildfirechat.lanchat                       # 卸载
```

**麒麟 V10 注意**：系统自带软件包校验（KYSEC + KID），命令行 `dpkg -i` 会报
`软件包 xxx 验证失败，拒绝安装！`，正常做法是**在图形界面里双击 deb、点“允许”安装**。
命令行临时绕过（仅调试机用，构建完记得 `sudo setstatus enable` 恢复）：
```bash
sudo setstatus softmode
sudo setstatus -f kid off
sudo setstatus -f eperm off
```

## 6. 验收清单（已实测）

```bash
dpkg-deb -I dist/xxx.deb            # control 字段、架构、无维护脚本
dpkg-deb -c dist/xxx.deb | head     # 路径都在 /opt/apps 与 /usr/share
dpkg -L cn.wildfirechat.lanchat     # 安装后 630 个文件
ldd /opt/apps/cn.wildfirechat.lanchat/files/wflanchat | grep "not found"   # 0
```
- Debian 10 容器（amd64）：安装、注册 desktop、图标触发脚本全部正常，`ldd` 无缺失。
- 麒麟 V10 SP1（arm64）：安装后 630 个文件落位、`/usr/share/applications` 与图标齐全，
  `ldd` 无缺失；SSH 无显示环境下启动只报 `cannot open display`（预期），说明可执行文件与依赖库加载正常。

## 7. 依赖名的跨发行版差异（脚本已加备选）

`Depends` 是 `dpkg-shlibdeps` 按**构建机**的包名生成的，同一份 `.so` 在不同发行版里
包名不一样，脚本统一加了 `A | B` 备选，避免换系统装不上：

| 库 | Debian 10 / UOS 20 | Ubuntu 20.04+ / 麒麟 V10 | Ubuntu 24.04 |
|---|---|---|---|
| libgcc | `libgcc1` | `libgcc-s1` | `libgcc-s1` |
| 托盘指示器 | `libappindicator3-1` | `libayatana-appindicator3-1` | `libayatana-appindicator3-1` |
| gdk-pixbuf | `libgdk-pixbuf2.0-0` | `libgdk-pixbuf2.0-0` | `libgdk-pixbuf-2.0-0` |

## 8. 运行时冒烟（无桌面环境下）

在 Ubuntu 24.04（x86_64）上用 `Xvfb + dbus-run-session` 跑过安装后的可执行文件：
进程能常驻、D-Bus 上能看到 `wflanchat` 申请 `org.gtk.vfs.Daemon`、`org.freedesktop.portal.*`
等 GTK 依赖的服务，说明 GTK/GLib/DBus/插件库链路正常。
窗口没有在 Xvfb 里映射出来（日志里 `FlBinaryMessengerResponseHandle was not responded to`），
属于没有合成器/桌面会话的环境限制，真实麒麟桌面下不受影响——建议在银河麒麟 V10
的图形界面里双击 deb 装一次，确认主窗口、托盘图标、截图（内置 flameshot）都正常。

另外注意：Ubuntu 24.04 上安装时 `gtk-update-icon-cache` 会报
`The generated cache was invalid`。已确认与我们的包无关（把本包的 svg 移走再跑同样报错），
麒麟 V10 / Debian 10 上均无此告警。

## 9. arm64 低基线包：Debian 10 arm64 chroot（统信 ARM 版需要）

麒麟 V10 的 glibc 是 2.31，直接在本机构建出的 arm64 包要求 `libc6 (>= 2.29)`，
装不进统信 UOS 20 ARM 版（glibc 2.28）。做法是在 arm64 构建机（银河麒麟 V10 SP1）上用
debootstrap 造一个 Debian 10 arm64 根文件系统，在里面构建：

```bash
sudo setstatus softmode                         # 麒麟 KYSEC 会拦 chroot 里的程序
sudo debootstrap --arch=arm64 --variant=minbase --include=ca-certificates   buster /opt/buster-arm64 http://mirrors.aliyun.com/debian-archive/debian
sudo tool/linux_build_arm64_chroot.sh           # 首次：debootstrap + 依赖 + 构建
sudo tool/linux_build_arm64_chroot.sh --rebuild # 之后：只重跑构建
sudo setstatus enable                           # 构建完恢复
```

脚本 `tool/linux_build_arm64_chroot.sh` 的要点：
1. `mkdir -p $R/{proc,dev,sys,src,opt/flutter,opt/cmake}` 后 bind mount
   `/proc /dev /sys /opt/flutter /opt/cmake ~/Workspace/wflan-chat`；
2. chroot 内 sources.list 指向 `mirrors.aliyun.com/debian-archive`，装 clang/cmake/
   ninja/pkg-config/libgtk-3-dev/libappindicator3-dev/…；
3. chroot 内 `PATH=/opt/cmake/bin:/opt/flutter/bin:$PATH`，走代理后
   `bash tool/linux_build_deb.sh`（脚本会 `rm -rf build/linux` 重建，避免宿主机
   CMakeCache 路径污染）。

产物实测：在 Debian 10 arm64 根文件系统里 `dpkg -i` 成功，630 个文件、`ldd` 零缺失；
基线 `libc6 (>= 2.28)`，麒麟 V10（2.31）与统信 UOS 20 ARM（2.28）都能装。

## 10. 中文字体显示成方块的问题（已修）

**现象**：在麒麟 V10 上安装后，界面里所有中文都是方块（tofu），英文正常。

**原因**：Linux 上 Flutter 的默认字体（GTK 字体 / Roboto）不含 CJK 字形，
而引擎不会自动把缺字回退到系统里已装的中文字体（该机 `fc-list :lang=zh` 有 72 种，
`fc-match sans:lang=zh` 也能解析到 Droid Sans Fallback / Noto Sans CJK SC，
但 Flutter 没用上）。

**修法**（双保险）：
1. **随包字体**：把思源黑体 `NotoSansCJKsc-Regular.otf`（16MB，SIL OFL 授权）放在
   `linux/packaging/fonts/`，打包脚本把它复制到
   `<安装目录>/data/fonts/`（`/opt/apps/<appid>/files/data/fonts/`），许可证进
   `doc/LICENSE-OFL.txt`；
2. **运行时注册**：`lib/theme/cjk_font.dart` 启动时用 `FontLoader` 把该文件注册成
   字体族 `WFLanChatCJK`，并把 `ThemeData.fontFamilyFallback` 设为
   `WFLanChatCJK → Noto Sans CJK SC → Source Han Sans SC → WenQuanYi Micro Hei →
   Droid Sans Fallback → …`，既用随包字体，也能命中系统的中文字体。

**注意**：
- 字体**没有**写进 `pubspec.yaml` 的 `fonts:`，所以 Android/iOS/macOS/Windows 构建
  不会因此变大 16MB；只有 Linux 包会带（由打包脚本塞进 bundle）。
- 验证方式：安装后启动，日志里应出现
  `[font] 已加载中文字体：/opt/apps/cn.wildfirechat.lanchat/files/data/fonts/NotoSansCJKsc-Regular.otf`；
  若出现 `[font] 未找到随包中文字体，改用系统中文字体回退链`，说明字体没进包，
  检查 `linux/packaging/fonts/` 是否同步到了打包机。
- 之后 Linux 包体积增加约 16MB（amd64 54M、arm64 50M）。

## 11. 商店包：UOS / 麒麟两套变体（Docker 编译）

### 11.1 两个变体的差异

| 项 | `--variant uos`（统信商店） | `--variant kylin`（麒麟商店） |
|---|---|---|
| 安装根 | `/opt/apps/<appid>/` | `/opt/apps/<appid>/` |
| 目录结构 | `entries/ files/ info doc/` | 程序与 `lib/`、`data/` 直接在根下 + `doc/` |
| 程序入口 | `files/bin/<appid>`（指向 `../wflanchat` 的软链） | `<appid>/wflanchat` |
| 启动器 | `entries/applications/<appid>.desktop` | `/usr/share/applications/<appid>.desktop` |
| 图标 | `entries/icons/hicolor/...` | `/usr/share/icons/hicolor/...`（全尺寸 + svg） |
| 商店元数据 | `info`（appid/name/version/arch/permissions） | 无 |
| 版本号 | `1.0.1.7`（4 段纯数字，商店要求） | `1.0.1-7`（数字开头，可带 `-revision`） |
| 是否写 `/usr/share` | 不写（由商店服务建立链接） | 必须写 |
| 维护脚本 | 无 | 无 |

两者都不含 `preinst/postinst/prerm/postrm`，安装后只占用 `/opt/apps/<appid>/`（麒麟变体另有 `/usr/share/{applications,icons,doc}`）。

### 11.2 用 Docker 编译

```bash
# 最常用：不带参数 = 两家商店都打，架构取宿主机（amd64 机器出 amd64 包）
tool/docker/build.sh

# 只打一家
tool/docker/build.sh --target uos
tool/docker/build.sh --target kylin

# 显式指定架构（跨架构需 QEMU，见第 13 节）
tool/docker/build.sh --arch arm64
```

- `--arch` 省略时自动取宿主机架构（`dpkg --print-architecture`，取不到则用 `uname -m` 映射）；
- `--target` 省略时依次构建 `uos` + `kylin`；也支持 `--target uos,kylin` 或重复传参；
- 两个变体用不同基础镜像，各自会清一次 `build/linux` 重新编译，所以「不带参数」大约跑两遍
  构建（合计 10 分钟左右）；镜像只在第一次构建。

- 代理：如需代理，用 `PROXY=<proxy-url> tool/docker/build.sh ...`（镜像构建期与容器内都生效）；
- 镜像：`wflan-builder:uos-amd64` / `wflan-builder:kylin-arm64` …（约 4.7GB，内含 Flutter SDK + CMake 3.29）；
- 强制重建镜像：`--rebuild`；进容器排查：`--shell`；不复用缓存：默认每次都会在容器内清 `build/linux`；
- 签名：`SIGNING_KEY=<gpg keyid> tool/docker/build.sh ...` → 产物旁生成 `.asc` 公钥
  （商店正式上架仍需用厂商签名服务，这里只是让自建仓库/麒麟导入公钥后能过校验）。

### 11.3 踩过的坑（脚本已处理）

1. **Ubuntu arm64 走 `ubuntu-ports`**：`mirrors.aliyun.com/ubuntu` 没有 arm64 的 focal 索引，
   会 `404 binary-arm64/Packages`；Dockerfile 按架构自动切 `ubuntu-ports`。
2. **buildkit 会去 registry 解析本地基础镜像**：内网/国内镜像源常回 403。同架构构建默认用
   legacy builder（`DOCKER_BUILDKIT=0`），基础镜像在本地打 tag `wflan-base:<target>-<arch>` 后完全不出网。
3. **基础镜像架构要校验**：同一台机器上如果 `docker run --platform linux/arm64 debian:10` 过，
   `docker tag` 可能指到 arm64 镜像，编出来 `exec format error`；脚本会检查 `.Architecture` 并报错。
4. **arm64 的 flutter_tools 快照**：官方 tarball 里是 x64 预编译快照，替换 dart-sdk 时必须同时删
   `bin/cache/flutter_tools.{stamp,snapshot}`，否则 `Snapshot not compatible with the current VM`。
5. **sqlite3_flutter_libs 的 FetchContent**：`CMake file(DOWNLOAD)` 走 libcurl，**只认小写**
   `http_proxy/https_proxy`；只给大写变量会卡在 `CMake step for sqlite3 failed`。
6. **不同镜像不能共用 `build/linux`**：cmake/ninja 版本不同会 `bad deps log signature`；
   脚本在容器内先 `rm -rf build/linux`（容器是 root，宿主机删不掉 root 建的文件）。

## 12. 在新机器上从零开始（只需 docker）

仓库里已经包含全部打包代码与素材（`tool/docker/`、`tool/linux_build_deb.sh`、
`linux/packaging/{deb,icons,fonts}`、`LINUX_PACKAGING.md`），克隆下来即可构建，
不需要在机器上装 Flutter / CMake / GTK 开发包——这些都在镜像里。

### 12.1 前置条件

```bash
# 1) docker（能 docker run 即可；非 root 用户需要加入 docker 组）
docker version

# 2) 基础镜像（没有的话脚本会自动 pull；内网机器可先在有网机器上 save 再 load）
docker pull debian:10          # UOS 包用
docker pull ubuntu:20.04       # 麒麟包用

# 3) 能访问 aliyun 镜像（apt）、storage.googleapis.com（Flutter）、
#    github.com（CMake/libwebrtc）、sqlite.org（无外网见 12.3）
```

### 12.2 一条命令

```bash
git clone <repo> && cd wflan-chat

tool/docker/build.sh --target uos   --arch amd64
tool/docker/build.sh --target kylin --arch amd64
```

- 产物在 `dist/`：`<appid>_1.0.1.7_amd64.deb`（UOS）、`<appid>_1.0.1-7_amd64.deb`（麒麟）；
  两者**同时存在是正常的**（版本号第 4 段 `-7` / `.7` 就是区分标记）。脚本只打印本次新生成的文件，
  结尾若有“还有 N 个其它变体/历史版本的 deb”提示，说明 `dist/` 里另有别的包（不会自动删除）；
- 首次会先构建镜像（约 5~10 分钟：apt 依赖 + CMake 3.29 + Flutter 3.47.9，镜像约 4.7GB），
  之后复用；
- `--arch` 必须与机器架构一致（原生构建）；跨架构需要 QEMU binfmt，见第 13 节。

### 12.3 内网机没有外网时的做法

```bash
# 有网机器上
docker pull debian:10 && docker save debian:10 | gzip > debian10.tar.gz
# 内网机器上
docker load < debian10.tar.gz
# 镜像构建仍需要 apt/Flutter 等网络；内网环境请自行配置代理，或提前准备好离线镜像/依赖
```

## 13. 能不能交叉编译？

**不能（官方不支持）。** Flutter Linux 桌面构建固定用宿主 `clang/cmake/ninja` + 宿主 sysroot，
引擎产物与 `gen_snapshot` 也是按宿主架构下载的；`--target-platform` 对 Linux 桌面无效。
所以在 x86 上直接产出 arm64 ELF 这条路走不通。

替代方案是 **QEMU 模拟**（把 arm64 工具链跑在 x86 上，产出完全一致，只是慢）：

```bash
sudo apt-get install -y qemu-user-static
sudo systemctl restart systemd-binfmt
tool/docker/build.sh --target kylin --arch arm64   # 在 x86_64 机器上
```

实测成本：原生 arm64 构建约 5 分钟，模拟下预计 20~40 分钟。日常发版仍建议两种架构原生并行。

## 14. 通用 Linux 包（标准 deb + tar.gz + AppImage，Docker 跨架构构建）

商店变体（第 11 节）之外，如果只是要「官网/内网直接分发」的通用包，用：

```bash
# 架构默认取宿主机；Apple Silicon（arm64）与 x86_64 都是原生构建（同架构容器，无 QEMU）
tool/docker/build_generic.sh
tool/docker/build_generic.sh --arch arm64          # 显式指定
tool/docker/build_generic.sh --deb-only            # 只出 deb + tar.gz
tool/docker/build_generic.sh --appimage-only       # 只出 AppImage
tool/docker/build_generic.sh --rebuild             # 强制重建构建镜像
```

- 构建镜像：复用 `tool/docker/Dockerfile`，基础镜像 **debian:10**（glibc 2.28），
  产物可在 Ubuntu 20.04+ / Debian 11+ / 麒麟 V10 / 统信 UOS 20 上直接安装；
  Dockerfile 内置 arm64 自举（换 arm64 Dart SDK + `flutter precache --linux`），
  **不需要在 x86 上跑 QEMU**；
- 容器里已装 Flutter / CMake 3.29 / GTK 开发包，宿主机不需要任何 Linux 工具链
  （macOS/Apple Silicon 上也能出 arm64 Linux 包）；
- 产物：
  - `dist/cn.wildfirechat.lanchat_<version>-<build>_<arch>.deb`（standard 布局，`dpkg -i` 可装）
  - `dist/WFLanChat-<version>-linux-<arch>.tar.gz`（免安装解压即用）
  - `dist/WFLanChat-<version>-linux-<arch>.AppImage`
- AppImage 由 `tool/build_appimage.sh` 生成，脚本已支持 **x86_64 / arm64 自适应**：
  按宿主 `uname -m` 选 `build/linux/{x64|arm64}` 产物、自动下载对应架构的 `appimagetool`，
  并在无 FUSE 的容器里用 `APPIMAGE_EXTRACT_AND_RUN=1` 打包。
- 注意：容器内 Flutter 版本（3.47.9）与宿主机（3.47.5）不同，`flutter pub get`
  可能改写 `pubspec.lock`，脚本会在构建后自动恢复，保持仓库干净。

### 14.1 实测记录（Apple Silicon / arm64 原生构建，Docker）

- 构建镜像：`wflan-linux-builder:arm64`（debian:10 + Flutter 3.47.9 + CMake 3.29.6 + GTK 开发包，约 2.5 GB）；
- 容器内以 **arm64 原生** 编译（无 QEMU），产物：

| 产物 | 架构 | 大小 | 说明 |
|---|---|---|---|
| `dist/cn.wildfirechat.lanchat_1.0.1-7_arm64.deb` | arm64 | ~50 MB | 标准布局，`/opt/apps/<appid>/` + `/usr/share/{applications,icons,doc}`，Depends 由 dpkg-shlibdeps 实算（glibc ≥ 2.28） |
| `dist/WFLanChat-1.0.1-7-linux-arm64.tar.gz` | arm64 | ~71 MB | 解压即用（含 flameshot 截图工具） |
| `dist/WFLanChat-1.0.1-linux-arm64.AppImage` | arm64 | ~71 MB | `--appimage-extract` 校验 AppRun/desktop/icon 齐全，`file` 显示 ELF aarch64 |

- 校验：deb 解包后的 `wflanchat` 为 ELF 64-bit ARM aarch64，容器内 `ldd` 无缺失库；
  AppImage 解包后 `squashfs-root/wflanchat` 同为 aarch64。
- 构建耗时：首次构建镜像约 6~10 分钟（apt + Flutter SDK + CMake），之后每次编译约 3~5 分钟。
- **网络受限时**（GitHub / pub / Flutter 源不可直连）全部走环境变量，不写死任何地址：
  - `GITHUB_PROXY=<GitHub 镜像前缀>`（如公共 GitHub 加速站）
  - `FLUTTER_STORAGE_BASE_URL` / `PUB_HOSTED_URL` / `DART_SDK_BASE_URL`（Flutter/pub 镜像）
  - `HTTP_PROXY` / `HTTPS_PROXY` / `NO_PROXY`（标准代理；容器需能访问到该代理地址）
- 注意：`flameshot` 截图工具来自本机 `native_tools/linux/`（该目录不随仓库分发），
  没有时打出的包不含内置截图工具，其余功能不受影响。

### 14.2 跨架构构建（arm64 Mac 上打 x86_64 包）

Flutter Linux 桌面构建**不支持交叉编译**，必须在目标架构的 Linux 环境里原生构建。
在 Apple Silicon 上构建 x86_64 包的做法是让 Docker 跑 `linux/amd64` 容器（QEMU/Rosetta 模拟），
脚本已支持：

```bash
# 一次性：给 Docker 注册 amd64 模拟（QEMU，通用）
docker run --privileged --rm tonistiigi/binfmt --install amd64

# arm64 宿主机 → amd64 目标包
tool/docker/build_generic.sh --arch amd64
```

- 脚本会自动给 `docker build` / `docker run` 加 `--platform linux/amd64`，
  镜像也按架构分开（`wflan-linux-builder:arm64` / `:amd64`）；
- 产物同样是 `dist/` 下的 deb + tar.gz + AppImage（架构名 `amd64`）；
- **速度**：QEMU 用户态模拟实测约为原生 3~5 倍耗时（shell 基准 0.34s → 1.23s），
  首次完整构建预计 30~45 分钟（镜像 apt 阶段最慢），之后复用镜像约 15~25 分钟；
- 若想快很多：让 colima 启用 Rosetta（需重启 colima，会重启现有容器）：
  `colima stop && colima start --vz-rosetta`，之后跨架构构建接近原生速度；
- 更省事的替代：把 x86_64 打包交给 **GitHub Actions 的 ubuntu-latest（原生 x86_64）**，
  在 CI 里跑 `tool/linux_build_deb.sh --variant generic` + `tool/build_appimage.sh` 即可，
  见 `release/README.md` 的构建命令与 `.github/workflows/`。
