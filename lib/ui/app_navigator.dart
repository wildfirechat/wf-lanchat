import 'package:flutter/widgets.dart';

/// 全局导航 key：来电/去电全屏页、Toast Overlay 等需要从任意位置访问。
///
/// 由 [MaterialApp.navigatorKey] 注入；独立子窗口（通话/预览）有自己的
/// Navigator，取不到时会退化为子窗口内的 Overlay。
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
