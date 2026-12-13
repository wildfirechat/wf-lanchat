import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';

import 'sticker_loader.dart';

/// 显示一个动态表情（.tgs / Lottie）。
///
/// 动画受 [TickerMode] 控制，页面不可见时自动暂停；同一贴纸多处显示共享解析缓存。
class StickerView extends StatefulWidget {
  const StickerView.asset(
    this.path, {
    super.key,
    this.width,
    this.height,
    this.animate = true,
  }) : isAsset = true;

  const StickerView.file(
    this.path, {
    super.key,
    this.width,
    this.height,
    this.animate = true,
  }) : isAsset = false;

  final String path;
  final bool isAsset;
  final double? width;
  final double? height;
  final bool animate;

  @override
  State<StickerView> createState() => _StickerViewState();
}

class _StickerViewState extends State<StickerView> {
  LottieComposition? _composition;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(StickerView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        oldWidget.isAsset != widget.isAsset) {
      _composition = null;
      _failed = false;
      _resolve();
    }
  }

  void _resolve() {
    final future = widget.isAsset
        ? StickerLoader.loadAsset(widget.path)
        : StickerLoader.loadFile(widget.path);
    future.then((composition) {
      if (mounted) setState(() => _composition = composition);
    }, onError: (Object error) {
      debugPrint('load sticker ${widget.path} failed: $error');
      if (mounted) setState(() => _failed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return _broken();
    final composition = _composition;
    if (composition == null) {
      return SizedBox(width: widget.width, height: widget.height);
    }
    return Lottie(
      composition: composition,
      width: widget.width,
      height: widget.height,
      fit: BoxFit.contain,
      animate: widget.animate,
      frameRate: const FrameRate(30),
      renderCache: RenderCache.drawingCommands,
    );
  }

  Widget _broken() {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: const Center(
        child: Icon(Icons.hide_image_outlined, size: 28),
      ),
    );
  }
}
