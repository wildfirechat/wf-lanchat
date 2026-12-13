# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "wflanchat")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "cn.wildfirechat.lanchat")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)
# 直接调用 XSetErrorHandler/XQueryExtension 需要显式链接 libX11
#（gtk+-3.0.pc 不带 -lX11）。Wayland-only 环境找不到就跳过。
pkg_check_modules(X11 IMPORTED_TARGET x11)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
# 有些构建环境（容器 / CI / 非 root 用户 + flutter 显式传参）下
# CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT 不会为真，前缀会残留 /usr/local，
# 导致 `cmake --install` 往 /usr/local/share 写而 Permission denied。
# 这两种情况都强制改回 bundle 目录。
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT OR CMAKE_INSTALL_PREFIX STREQUAL "/usr/local")
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

# 应用图标：hicolor 目录树装进 bundle/share/icons。
# 运行时 my_application.cc 从 <exe 目录>/share/icons 直接读 PNG 设窗口图标
#（X11 窗口/任务栏图标，不依赖系统 hicolor-icon-theme）；
# 打 deb/rpm 时整个 share/ 铺到 /usr/share 即被应用菜单识别。
install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/packaging/icons"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/share"
  COMPONENT Runtime)

# 应用启动器/桌面文件：GNOME Shell 等桌面环境靠它匹配窗口并显示正确的应用栏图标。
install(DIRECTORY "${CMAKE_CURRENT_SOURCE_DIR}/packaging/applications"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/share"
  COMPONENT Runtime)

# 一键安装脚本：把图标和 .desktop 复制到 ~/.local/share，让任务栏/启动器识别。
install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/packaging/install_desktop_entry.sh"
  DESTINATION "${CMAKE_INSTALL_PREFIX}"
  PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE GROUP_READ GROUP_EXECUTE WORLD_READ WORLD_EXECUTE
  COMPONENT Runtime)

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# === Bundle flameshot screenshot tool ===
# 根据目标架构选择对应的 flameshot 二进制目录（目录名与
# ScreenshotService._linuxArch() 的映射保持一致：arm64 不是 aarch64）。
if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
  set(FLAMESHOT_ARCH "x86_64")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64|arm64")
  set(FLAMESHOT_ARCH "arm64")
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "arm")
  set(FLAMESHOT_ARCH "arm")
else()
  set(FLAMESHOT_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
  message(WARNING "flameshot: unknown target architecture '${CMAKE_SYSTEM_PROCESSOR}', falling back to literal directory name")
endif()

# native_tools 在应用根目录，不在 linux/ 下。
set(NATIVE_TOOLS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../native_tools")

# 布局是 `flameshot.AppImage --appimage-extract` 的原始产物
# （native_tools/linux/flameshot/<arch>/squashfs-root/usr/{bin,lib,plugins,share}）：
# bin/flameshot + bin/qt.conf（Prefix=../, Plugins=plugins）+ lib/*.so* + plugins/。
# qt.conf 靠 bin/ 和 plugins/ 的兄弟关系找 Qt 平台插件，因此按 usr/ 整体搬运，
# 不能拍平成单层目录，否则 Qt 找不到 platforms 插件起不来。
set(FLAMESHOT_TOOL_DIR "${NATIVE_TOOLS_DIR}/linux/flameshot/${FLAMESHOT_ARCH}/squashfs-root/usr")
if(EXISTS "${FLAMESHOT_TOOL_DIR}/bin/flameshot")
  # install(DIRECTORY) 默认不保留源文件权限，会把 flameshot 可执行文件的
  # 执行位拍成普通 644，导致运行时 Permission denied，必须显式保留源权限。
  install(DIRECTORY "${FLAMESHOT_TOOL_DIR}/"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/flameshot/${FLAMESHOT_ARCH}"
    USE_SOURCE_PERMISSIONS
    COMPONENT Runtime)
  # 兜底：无论源文件权限如何，确保 flameshot 二进制有执行位。
  install(CODE "
    execute_process(
      COMMAND chmod +x \"${CMAKE_INSTALL_PREFIX}/flameshot/${FLAMESHOT_ARCH}/bin/flameshot\"
    )
  " COMPONENT Runtime)
else()
  message(WARNING "flameshot: 未找到 ${FLAMESHOT_TOOL_DIR}/bin/flameshot，"
    "截图功能在打出来的包里不可用（见 native_tools/README.md 准备二进制）。")
endif()

# === Bundle flameshot license notices ===
set(FLAMESHOT_LICENSE "${NATIVE_TOOLS_DIR}/LICENSE.flameshot")
set(FLAMESHOT_NOTICE "${NATIVE_TOOLS_DIR}/NOTICE.md")
if(EXISTS "${FLAMESHOT_LICENSE}")
  install(FILES "${FLAMESHOT_LICENSE}" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
endif()
if(EXISTS "${FLAMESHOT_NOTICE}")
  install(FILES "${FLAMESHOT_NOTICE}" DESTINATION "${CMAKE_INSTALL_PREFIX}" COMPONENT Runtime)
endif()
