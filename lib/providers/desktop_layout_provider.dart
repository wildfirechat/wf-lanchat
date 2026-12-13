import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/logger.dart';

final _log = Logger('DesktopLayout');

/// 桌面端布局尺寸状态（中栏宽度、输入区高度）。
class DesktopLayoutState {
  final double middleColumnWidth;
  final double inputAreaHeight;

  const DesktopLayoutState({
    this.middleColumnWidth = DesktopLayoutNotifier.defaultWidth,
    this.inputAreaHeight = DesktopLayoutNotifier.defaultInputAreaHeight,
  });
}

/// 桌面端用户可拖拽调整的布局尺寸，与设备无关，拖拽结束时落盘，下次启动恢复。
class DesktopLayoutNotifier extends Notifier<DesktopLayoutState> {
  static const String _middleColumnWidthKey = 'pc_middle_column_width';
  static const String _inputAreaHeightKey = 'pc_input_area_height';

  static const double defaultWidth = 298;
  static const double minWidth = 220;
  static const double maxWidth = 420;

  /// 输入区高度（含工具栏与内边距）：默认约 3 行，拖拽上限约 12 行。
  /// 新版输入卡片：手柄 6 + 外留白 16 + 工具栏 36 + 发送按钮 32 + 余量，
  /// 最小 106 才不挤压输入行。
  static const double defaultInputAreaHeight = 120;
  static const double minInputAreaHeight = 106;
  static const double maxInputAreaHeight = 320;

  @override
  DesktopLayoutState build() {
    _load();
    return const DesktopLayoutState();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final width = prefs.getDouble(_middleColumnWidthKey);
      final inputHeight = prefs.getDouble(_inputAreaHeightKey);
      if (width != null || inputHeight != null) {
        state = DesktopLayoutState(
          middleColumnWidth: clampMiddleColumnWidth(width ?? state.middleColumnWidth),
          inputAreaHeight:
              clampInputAreaHeight(inputHeight ?? state.inputAreaHeight),
        );
        _log.d('load middleColumnWidth=${state.middleColumnWidth} '
            'inputAreaHeight=${state.inputAreaHeight}');
      }
    } catch (e) {
      _log.w('load layout failed: $e');
    }
  }

  void setMiddleColumnWidth(double width) {
    final clamped = clampMiddleColumnWidth(width);
    if (clamped == state.middleColumnWidth) return;
    state = DesktopLayoutState(
      middleColumnWidth: clamped,
      inputAreaHeight: state.inputAreaHeight,
    );
  }

  void setInputAreaHeight(double height) {
    final clamped = clampInputAreaHeight(height);
    if (clamped == state.inputAreaHeight) return;
    state = DesktopLayoutState(
      middleColumnWidth: state.middleColumnWidth,
      inputAreaHeight: clamped,
    );
  }

  /// 拖拽结束时调用。拖拽过程中每帧写 prefs 没有意义，只在落点持久化。
  Future<void> persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_middleColumnWidthKey, state.middleColumnWidth);
      await prefs.setDouble(_inputAreaHeightKey, state.inputAreaHeight);
      _log.d('persist middleColumnWidth=${state.middleColumnWidth} '
          'inputAreaHeight=${state.inputAreaHeight}');
    } catch (e) {
      _log.w('persist layout failed: $e');
    }
  }

  static double clampMiddleColumnWidth(double width) =>
      width.clamp(minWidth, maxWidth).toDouble();

  static double clampInputAreaHeight(double height) =>
      height.clamp(minInputAreaHeight, maxInputAreaHeight).toDouble();
}

final desktopLayoutProvider =
    NotifierProvider<DesktopLayoutNotifier, DesktopLayoutState>(DesktopLayoutNotifier.new);
