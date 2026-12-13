import 'package:flutter/material.dart';

/// 语义化颜色令牌，桌面端三栏（侧栏 → 中栏 → 右栏）配色的唯一来源。
///
/// 色值参考 flutter-chat 项目（`lib/theme/app_colors.dart`）：
/// - 浅色：微信 PC 式灰阶三段纵深（灰 → 更灰 → 最浅），主色品牌蓝。
/// - 暗色：对齐 macOS Sonoma 深色面板，三段明度差反过来（最亮 → 中 → 最深）。
///
/// 取值走 `context.colors`，widget 里不要再写死颜色。
@immutable
class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.accent,
    required this.accentSoft,
    required this.onAccent,
    required this.danger,
    required this.success,
    required this.badge,
    required this.surface,
    required this.popupBg,
    required this.sidebarBgDesktop,
    required this.middleBgDesktop,
    required this.chatBgDesktop,
    required this.inputBg,
    required this.searchBg,
    required this.searchBgHover,
    required this.cellHoverDesktop,
    required this.cellSelectedDesktop,
    required this.cellTopDesktop,
    required this.sidebarHoverBg,
    required this.hoverOverlay,
    required this.bubbleSentDesktop,
    required this.bubbleReceivedDesktop,
    required this.bubbleSentText,
    required this.bubbleReceivedText,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.iconPrimary,
    required this.iconSecondary,
    required this.hairline,
    required this.hairlineSoft,
    required this.listDivider,
    required this.resizeHandleHover,
    required this.scrim,
    required this.shadow,
  });

  // ---- 品牌色 ----
  /// 选中 tab、发送按钮、拖拽中的分隔条。
  final Color accent;

  /// accent 的淡底：选中项底色等。
  final Color accentSoft;

  /// accent 实心底上的前景色。
  final Color onAccent;

  /// 危险操作（删除）。
  final Color danger;

  /// 成功态（toast 勾选图标等）。
  final Color success;

  /// 未读角标。
  final Color badge;

  // ---- 背景层 ----
  /// 卡片 / 输入栏的基础面。
  final Color surface;

  /// 浮层（popup menu、对话框）。
  final Color popupBg;

  /// 桌面端三段纵深：侧栏 → 中栏 → 右栏。
  /// 浅色是「灰 → 更灰 → 最浅」，暗色反过来，层次方向保持一致。
  final Color sidebarBgDesktop;
  final Color middleBgDesktop;
  final Color chatBgDesktop;

  /// 输入框底色。
  final Color inputBg;

  /// 桌面端中栏顶部搜索框底色（常态 / hover）。
  final Color searchBg;
  final Color searchBgHover;

  // ---- 列表项状态 ----
  /// 半透明蒙层，叠在静止底色上；实色一旦等于中栏底色，hover 就等于没画。
  final Color cellHoverDesktop;
  final Color cellSelectedDesktop;

  /// 置顶会话底色。
  final Color cellTopDesktop;
  final Color sidebarHoverBg;

  /// 盖在任意底色上的通用 hover 蒙版（半透明）：浅色压黑、暗色提白。
  final Color hoverOverlay;

  // ---- 消息气泡（桌面端） ----
  final Color bubbleSentDesktop;
  final Color bubbleReceivedDesktop;
  final Color bubbleSentText;
  final Color bubbleReceivedText;

  // ---- 文字 ----
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;

  // ---- 图标 ----
  final Color iconPrimary;
  final Color iconSecondary;

  // ---- 描边 ----
  /// 发丝线：栏间分隔、header 下边线。
  final Color hairline;

  /// 比 [hairline] 更淡：浮层轮廓。
  final Color hairlineSoft;

  /// 列表项之间的分隔线：在中栏灰底（#EEEEF0）上要清晰可见，
  /// 比 [hairline] 更深一点。
  final Color listDivider;
  final Color resizeHandleHover;

  // ---- 其他 ----
  /// 模态遮罩。
  final Color scrim;

  /// 浮层投影。
  final Color shadow;

  /// 浅色：微信 PC 观感。
  static const AppColors light = AppColors(
    accent: Color(0xFF1F64E4),
    accentSoft: Color(0xFFE8F0FE),
    onAccent: Color(0xFFFFFFFF),
    danger: Color(0xFFED4C4D),
    success: Color(0xFF07C160),
    badge: Color(0xFFFA5151),
    surface: Color(0xFFFFFFFF),
    popupBg: Color(0xFFFFFFFF),
    sidebarBgDesktop: Color(0xFFE2E2E2),
    middleBgDesktop: Color(0xFFEEEEF0),
    chatBgDesktop: Color(0xFFFAFAFA),
    inputBg: Color(0xFFF0F0F2),
    searchBg: Color(0xFFFAFAFA),
    searchBgHover: Color(0xFFF6F6F7),
    cellHoverDesktop: Color(0x14000000),
    // 选中 cell：低饱和淡蓝（accent 的 12% 左右浓度），文字保持正文色，
    // 不用实心底+白字——大面积高饱和色块是界面显「糙」的主因。
    cellSelectedDesktop: Color(0xFFDCE6F7),
    cellTopDesktop: Color(0xFFE6E6E7),
    sidebarHoverBg: Color(0xFFDCDCDC),
    hoverOverlay: Color(0x0A000000),
    bubbleSentDesktop: Color(0xFFD6E4FF),
    bubbleReceivedDesktop: Color(0xFFEEEEF0),
    bubbleSentText: Color(0xFF191919),
    bubbleReceivedText: Color(0xFF191919),
    textPrimary: Color(0xFF191919),
    textSecondary: Color(0xFF7F7F7F),
    textTertiary: Color(0xFFB2B2B2),
    iconPrimary: Color(0xFF191919),
    iconSecondary: Color(0xFF555555),
    hairline: Color(0xFFDDDCDB),
    hairlineSoft: Color(0xFFEBEAE9),
    listDivider: Color(0xFFD2D1D0),
    resizeHandleHover: Color(0xFFC2C1C0),
    scrim: Color(0x4D000000),
    shadow: Color(0x40000000),
  );

  /// 暗色：macOS 深色面板。hover/selected 用半透明白而不是实色 ——
  /// 三栏底色不同，同一个实色压不住。
  static const AppColors dark = AppColors(
    accent: Color(0xFF0A84FF),
    accentSoft: Color(0x330A84FF),
    onAccent: Color(0xFFFFFFFF),
    danger: Color(0xFFFF453A),
    success: Color(0xFF30D158),
    badge: Color(0xFFFF453A),
    surface: Color(0xFF2C2C2E),
    popupBg: Color(0xFF323232),
    sidebarBgDesktop: Color(0xFF2C2C2E),
    middleBgDesktop: Color(0xFF252527),
    chatBgDesktop: Color(0xFF1C1C1E),
    inputBg: Color(0xFF3A3A3C),
    searchBg: Color(0xFF2C2C2E),
    searchBgHover: Color(0xFF323232),
    cellHoverDesktop: Color(0x0DFFFFFF),
    cellSelectedDesktop: Color(0x1AFFFFFF),
    cellTopDesktop: Color(0xFF1C1C1E),
    sidebarHoverBg: Color(0xFF3A3A3C),
    hoverOverlay: Color(0x14FFFFFF),
    bubbleSentDesktop: Color(0xFF409CFF),
    bubbleReceivedDesktop: Color(0xFF2C2C2E),
    bubbleSentText: Color(0xFFFFFFFF),
    bubbleReceivedText: Color(0xFFE0E0E4),
    textPrimary: Color(0xFFE0E0E4),
    textSecondary: Color(0xFF8E8E93),
    textTertiary: Color(0xFF636366),
    iconPrimary: Color(0xFFE0E0E4),
    iconSecondary: Color(0xFF8E8E93),
    hairline: Color(0xFF3A3A3C),
    hairlineSoft: Color(0xFF2F2F31),
    listDivider: Color(0xFF48484A),
    resizeHandleHover: Color(0xFF48484A),
    scrim: Color(0x99000000),
    shadow: Color(0x99000000),
  );

  @override
  AppColors copyWith({
    Color? accent,
    Color? accentSoft,
    Color? onAccent,
    Color? danger,
    Color? success,
    Color? badge,
    Color? surface,
    Color? popupBg,
    Color? sidebarBgDesktop,
    Color? middleBgDesktop,
    Color? chatBgDesktop,
    Color? inputBg,
    Color? searchBg,
    Color? searchBgHover,
    Color? cellHoverDesktop,
    Color? cellSelectedDesktop,
    Color? cellTopDesktop,
    Color? sidebarHoverBg,
    Color? hoverOverlay,
    Color? bubbleSentDesktop,
    Color? bubbleReceivedDesktop,
    Color? bubbleSentText,
    Color? bubbleReceivedText,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? iconPrimary,
    Color? iconSecondary,
    Color? hairline,
    Color? hairlineSoft,
    Color? listDivider,
    Color? resizeHandleHover,
    Color? scrim,
    Color? shadow,
  }) {
    return AppColors(
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
      danger: danger ?? this.danger,
      success: success ?? this.success,
      badge: badge ?? this.badge,
      surface: surface ?? this.surface,
      popupBg: popupBg ?? this.popupBg,
      sidebarBgDesktop: sidebarBgDesktop ?? this.sidebarBgDesktop,
      middleBgDesktop: middleBgDesktop ?? this.middleBgDesktop,
      chatBgDesktop: chatBgDesktop ?? this.chatBgDesktop,
      inputBg: inputBg ?? this.inputBg,
      searchBg: searchBg ?? this.searchBg,
      searchBgHover: searchBgHover ?? this.searchBgHover,
      cellHoverDesktop: cellHoverDesktop ?? this.cellHoverDesktop,
      cellSelectedDesktop: cellSelectedDesktop ?? this.cellSelectedDesktop,
      cellTopDesktop: cellTopDesktop ?? this.cellTopDesktop,
      sidebarHoverBg: sidebarHoverBg ?? this.sidebarHoverBg,
      hoverOverlay: hoverOverlay ?? this.hoverOverlay,
      bubbleSentDesktop: bubbleSentDesktop ?? this.bubbleSentDesktop,
      bubbleReceivedDesktop: bubbleReceivedDesktop ?? this.bubbleReceivedDesktop,
      bubbleSentText: bubbleSentText ?? this.bubbleSentText,
      bubbleReceivedText: bubbleReceivedText ?? this.bubbleReceivedText,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      iconPrimary: iconPrimary ?? this.iconPrimary,
      iconSecondary: iconSecondary ?? this.iconSecondary,
      hairline: hairline ?? this.hairline,
      hairlineSoft: hairlineSoft ?? this.hairlineSoft,
      listDivider: listDivider ?? this.listDivider,
      resizeHandleHover: resizeHandleHover ?? this.resizeHandleHover,
      scrim: scrim ?? this.scrim,
      shadow: shadow ?? this.shadow,
    );
  }

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) {
      return this;
    }
    Color mix(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppColors(
      accent: mix(accent, other.accent),
      accentSoft: mix(accentSoft, other.accentSoft),
      onAccent: mix(onAccent, other.onAccent),
      danger: mix(danger, other.danger),
      success: mix(success, other.success),
      badge: mix(badge, other.badge),
      surface: mix(surface, other.surface),
      popupBg: mix(popupBg, other.popupBg),
      sidebarBgDesktop: mix(sidebarBgDesktop, other.sidebarBgDesktop),
      middleBgDesktop: mix(middleBgDesktop, other.middleBgDesktop),
      chatBgDesktop: mix(chatBgDesktop, other.chatBgDesktop),
      inputBg: mix(inputBg, other.inputBg),
      searchBg: mix(searchBg, other.searchBg),
      searchBgHover: mix(searchBgHover, other.searchBgHover),
      cellHoverDesktop: mix(cellHoverDesktop, other.cellHoverDesktop),
      cellSelectedDesktop: mix(cellSelectedDesktop, other.cellSelectedDesktop),
      cellTopDesktop: mix(cellTopDesktop, other.cellTopDesktop),
      sidebarHoverBg: mix(sidebarHoverBg, other.sidebarHoverBg),
      hoverOverlay: mix(hoverOverlay, other.hoverOverlay),
      bubbleSentDesktop: mix(bubbleSentDesktop, other.bubbleSentDesktop),
      bubbleReceivedDesktop: mix(bubbleReceivedDesktop, other.bubbleReceivedDesktop),
      bubbleSentText: mix(bubbleSentText, other.bubbleSentText),
      bubbleReceivedText: mix(bubbleReceivedText, other.bubbleReceivedText),
      textPrimary: mix(textPrimary, other.textPrimary),
      textSecondary: mix(textSecondary, other.textSecondary),
      textTertiary: mix(textTertiary, other.textTertiary),
      iconPrimary: mix(iconPrimary, other.iconPrimary),
      iconSecondary: mix(iconSecondary, other.iconSecondary),
      hairline: mix(hairline, other.hairline),
      hairlineSoft: mix(hairlineSoft, other.hairlineSoft),
      listDivider: mix(listDivider, other.listDivider),
      resizeHandleHover: mix(resizeHandleHover, other.resizeHandleHover),
      scrim: mix(scrim, other.scrim),
      shadow: mix(shadow, other.shadow),
    );
  }
}

extension AppColorsContext on BuildContext {
  /// 当前主题的语义色令牌。
  ///
  /// 兜底成浅色而不是抛异常：少数子树可能没带上 extension，
  /// 取不到时宁可退化成浅色，也不要在运行时炸掉整个页面。
  AppColors get colors => Theme.of(this).extension<AppColors>() ?? AppColors.light;
}
