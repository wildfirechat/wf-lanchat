import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'cjk_font.dart';

/// 由 AppColors 令牌构建 ColorScheme。
///
/// 默认的 ColorScheme.fromSeed 会按种子色生成一整套色调，和 PC 端的
/// 微信风灰阶对不上；这里直接用令牌显式指定，移动端与 PC 端保持同色系。
ColorScheme buildColorScheme(AppColors c, Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  return ColorScheme(
    brightness: brightness,
    primary: c.accent,
    onPrimary: c.onAccent,
    // primaryContainer 驱动移动端发送气泡底色、默认头像底色，
    // 直接取 PC 端发送气泡色，两端观感一致。
    primaryContainer: c.bubbleSentDesktop,
    onPrimaryContainer: isDark ? c.onAccent : c.accent,
    secondary: c.accent,
    onSecondary: c.onAccent,
    secondaryContainer: c.accentSoft,
    onSecondaryContainer: isDark ? c.onAccent : c.accent,
    tertiary: c.accent,
    onTertiary: c.onAccent,
    tertiaryContainer: c.accentSoft,
    onTertiaryContainer: isDark ? c.onAccent : c.accent,
    error: c.danger,
    onError: c.onAccent,
    surface: c.surface,
    onSurface: c.textPrimary,
    onSurfaceVariant: c.textSecondary,
    surfaceContainerLowest: isDark ? c.chatBgDesktop : c.surface,
    // 接收气泡、日期分隔条底色
    surfaceContainerHighest: c.bubbleReceivedDesktop,
    outline: c.hairline,
    outlineVariant: c.hairlineSoft,
    // M3 默认会在 surface 上叠一层主色色调，灰阶面板会被染色，关掉。
    surfaceTint: Colors.transparent,
    shadow: c.shadow,
    scrim: c.scrim,
    inverseSurface: isDark ? const Color(0xFFE0E0E4) : const Color(0xFF2C2C2E),
    onInverseSurface: isDark ? const Color(0xFF1C1C1E) : const Color(0xFFFFFFFF),
    inversePrimary: isDark ? const Color(0xFF0A84FF) : const Color(0xFF9DBDF5),
  );
}

/// 全局主题：颜色全部来自 AppColors 令牌。
ThemeData buildAppTheme(AppColors colors, Brightness brightness) {
  final scheme = buildColorScheme(colors, brightness);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    // Linux（麒麟/统信等）上 Flutter 不一定能把中文回退到系统字体，
    // 这里显式给一条 CJK 回退链，配合 cjk_font.dart 里注册的随包字体。
    fontFamilyFallback: kCjkFontFallback,
    scaffoldBackgroundColor: scheme.surface,
    dividerColor: colors.hairline,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: colors.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surface,
      indicatorColor: colors.accentSoft,
    ),
    extensions: [colors],
  );
}
