# 本目录是 pub.dev sqlite3 2.9.4 的本地补丁副本，仅供鸿蒙构建通过
# tool/ohos/pubspec_overrides.yaml 覆盖使用。
#
# 与上游唯一差异：
# 1. lib/src/ffi/load_library.dart 增加 ohos 分支，从 libs/<abi>/libsqlite3.so
#    加载原生库（该库由 sqlite3_flutter_libs 的鸿蒙插件通过 ohpm 包
#    sqlite3-native-library 打包进 HAP）；找不到时回退 libsqlite.z.so。
# 2. pubspec.yaml 去掉上游的 resolution: workspace（独立路径依赖不需要）。
# 其它平台仍使用 pub.dev 版本，不受影响。
