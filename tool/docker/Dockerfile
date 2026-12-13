# 编译器容器：UOS 商店包 / 麒麟商店包
#
# 基础镜像按目标系统选（见 tool/docker/build.sh）：
#   UOS 20   → debian:10   （glibc 2.28，与 UOS 20 同源）
#   麒麟 V10 → ubuntu:20.04（glibc 2.31，与麒麟 V10 基线一致）
#
# 镜像里预装：构建依赖、CMake >= 3.18（flutter_webrtc 需要 ARCHIVE_EXTRACT）、
# Flutter SDK（arm64 会自动换成 arm64 的 Dart SDK 并 precache linux-arm64 引擎）。
ARG BASE_IMAGE=debian:10
FROM ${BASE_IMAGE}

ARG DISTRO=debian
ARG FLUTTER_VERSION=3.47.9
ARG CMAKE_VERSION=3.29.6
# Flutter 3.47.9 的 engine hash（arm64 取 dart-sdk-linux-arm64.zip 用）
ARG ENGINE_HASH=89c39edfdfae2949f6806e4a315c0c08522238b7

ENV DEBIAN_FRONTEND=noninteractive \
    PATH=/opt/cmake/bin:/opt/flutter/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# ---------------------------------------------------------------- 1. apt 源
# Debian 10（buster）已 EOL，走 aliyun 的 debian-archive；
# Ubuntu 20.04（focal）走 aliyun 常规镜像。
RUN set -eux; \
    if [ "$DISTRO" = "debian" ]; then \
      printf '%s\n' \
        'deb http://mirrors.aliyun.com/debian-archive/debian buster main contrib non-free' \
        'deb http://mirrors.aliyun.com/debian-archive/debian-security buster/updates main contrib non-free' \
        > /etc/apt/sources.list; \
    else \
      # Ubuntu 的 arm64 包在 ubuntu-ports（不是 /ubuntu），amd64 在 /ubuntu；
      # 选错会 404。
      arch="$(dpkg --print-architecture)"; \
      if [ "$arch" = "arm64" ]; then ub_mirror="http://mirrors.aliyun.com/ubuntu-ports"; \
      else ub_mirror="http://mirrors.aliyun.com/ubuntu"; fi; \
      printf '%s\n' \
        "deb ${ub_mirror} focal main restricted universe multiverse" \
        "deb ${ub_mirror} focal-updates main restricted universe multiverse" \
        "deb ${ub_mirror} focal-security main restricted universe multiverse" \
        > /etc/apt/sources.list; \
    fi

# ---------------------------------------------------------------- 2. 构建依赖
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      curl ca-certificates xz-utils unzip file git \
      clang cmake ninja-build pkg-config \
      libgtk-3-dev liblzma-dev \
      libpulse-dev libasound2-dev \
      libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
      libsqlite3-dev libsecret-1-dev \
      dpkg-dev dpkg-sig gnupg; \
    # 托盘图标：新版发行版叫 ayatana，老版叫 appindicator，装到哪个算哪个
    apt-get install -y --no-install-recommends libayatana-appindicator3-dev \
      || apt-get install -y --no-install-recommends libappindicator3-dev; \
    # libstdc++ 开发包的名字随 gcc 版本变化
    apt-get install -y --no-install-recommends libstdc++-10-dev \
      || apt-get install -y --no-install-recommends libstdc++-9-dev \
      || apt-get install -y --no-install-recommends libstdc++-8-dev; \
    rm -rf /var/lib/apt/lists/*

# ---------------------------------------------------------------- 3. CMake >= 3.18
# GitHub Releases 在国内部分网络下不可直连，可通过 --build-arg 换官方源，例如：
#   --build-arg CMAKE_BASE_URL=https://cmake.org/files/v3.29
ARG CMAKE_BASE_URL=""
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    case "$arch" in \
      amd64) cm_arch=x86_64 ;; \
      arm64) cm_arch=aarch64 ;; \
      *) echo "unsupported arch: $arch" >&2; exit 1 ;; \
    esac; \
    base="${CMAKE_BASE_URL:-https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}}"; \
    curl -fsSL -o /tmp/cmake.tar.gz \
      "${base}/cmake-${CMAKE_VERSION}-linux-${cm_arch}.tar.gz"; \
    tar -xzf /tmp/cmake.tar.gz -C /opt; \
    mv "/opt/cmake-${CMAKE_VERSION}-linux-${cm_arch}" /opt/cmake; \
    rm -f /tmp/cmake.tar.gz; \
    cmake --version | head -1

# ---------------------------------------------------------------- 4. Flutter SDK
# 中国大陆网络建议用官方镜像（同样路径结构）：
#   --build-arg FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
ARG FLUTTER_STORAGE_BASE_URL="https://storage.googleapis.com"
ENV FLUTTER_STORAGE_BASE_URL="${FLUTTER_STORAGE_BASE_URL}"
RUN set -eux; \
    curl -fsSL --retry 5 --retry-delay 2 -o /tmp/flutter.tar.xz \
      "${FLUTTER_STORAGE_BASE_URL}/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz"; \
    tar -xf /tmp/flutter.tar.xz -C /opt; \
    rm -f /tmp/flutter.tar.xz; \
    git config --global --add safe.directory /opt/flutter

# ---------------------------------------------------------------- 5. arm64 自举
# arm64 需要重建 flutter_tools，会从 pub 拉依赖；大陆网络建议给 pub 镜像：
#   --build-arg PUB_HOSTED_URL=https://pub.flutter-io.cn
ARG PUB_HOSTED_URL="https://pub.dev"
ENV PUB_HOSTED_URL="${PUB_HOSTED_URL}"
# arm64 的 Dart SDK 也可单独指定下载源（默认与 FLUTTER_STORAGE_BASE_URL 一致）
ARG DART_SDK_BASE_URL=""
ENV DART_SDK_BASE_URL="${DART_SDK_BASE_URL}"

# 官方没有 linux-arm64 的 SDK 压缩包：换掉 x64 的 dart-sdk，再让 flutter
# 自己拉 linux-arm64 的引擎产物。
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    if [ "$arch" = "arm64" ]; then \
      # 官方 tarball 里带的是 x64 预编译的 flutter_tools 快照与 Dart SDK，
      # arm64 上必须删掉让其用新 Dart SDK 重新生成（否则报 Snapshot not compatible）
      rm -rf /opt/flutter/bin/cache/dart-sdk /opt/flutter/bin/cache/artifacts; \
      rm -f /opt/flutter/bin/cache/flutter_tools.stamp \
            /opt/flutter/bin/cache/flutter_tools.snapshot; \
      curl -fsSL --retry 5 --retry-delay 2 -o /tmp/dart-sdk.zip \
        "${DART_SDK_BASE_URL:-$FLUTTER_STORAGE_BASE_URL}/flutter_infra_release/flutter/${ENGINE_HASH}/dart-sdk-linux-arm64.zip"; \
      unzip -qo /tmp/dart-sdk.zip -d /opt/flutter/bin/cache; \
      echo "${ENGINE_HASH}" > /opt/flutter/bin/cache/dart-sdk.stamp; \
      rm -f /tmp/dart-sdk.zip; \
    fi; \
    flutter --version; \
    for i in 1 2 3 4 5; do \
      flutter precache --linux && break; \
      echo "precache 失败，第 $i 次重试"; \
      [ "$i" = "5" ] && exit 1; \
      sleep 3; \
    done; \
    flutter config --no-analytics >/dev/null 2>&1 || true

WORKDIR /src
