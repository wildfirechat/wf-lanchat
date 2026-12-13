import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

/// 可缩放单图查看器：双指缩放、双击放大/还原。
/// 移动端全屏预览页（[ImageViewerPage]）与 PC 图片预览子窗口共用。
class ZoomableImageView extends StatefulWidget {
  final String imagePath;

  /// 缩放状态变化回调（移动端用来在缩放时禁用下滑关闭）
  final ValueChanged<bool>? onZoomChanged;

  const ZoomableImageView({
    super.key,
    required this.imagePath,
    this.onZoomChanged,
  });

  @override
  State<ZoomableImageView> createState() => _ZoomableImageViewState();
}

class _ZoomableImageViewState extends State<ZoomableImageView>
    with SingleTickerProviderStateMixin {
  final TransformationController _controller = TransformationController();
  late AnimationController _animationController;
  Animation<Matrix4>? _animation;
  bool _isZoomed = false;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
  }

  @override
  void dispose() {
    _animationController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _setZoomed(bool zoomed) {
    if (_isZoomed == zoomed) return;
    _isZoomed = zoomed;
    widget.onZoomChanged?.call(zoomed);
  }

  void _onDoubleTap() {
    if (_isZoomed) {
      _animateTo(Matrix4.identity());
      _setZoomed(false);
    } else {
      _animateTo(Matrix4.identity()..scaleByVector3(Vector3(2.5, 2.5, 1.0)));
      _setZoomed(true);
    }
  }

  void _animateTo(Matrix4 target) {
    _animation = Matrix4Tween(
      begin: _controller.value,
      end: target,
    ).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: Curves.easeOut,
      ),
    );
    _animationController
      ..reset()
      ..forward();
    _animation?.addListener(() {
      if (_animation != null) {
        _controller.value = _animation!.value;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTap: _onDoubleTap,
      child: Center(
        child: InteractiveViewer(
          transformationController: _controller,
          minScale: 0.8,
          maxScale: 4.0,
          onInteractionEnd: (_) {
            _setZoomed(_controller.value != Matrix4.identity());
          },
          child: Image.file(
            File(widget.imagePath),
            fit: BoxFit.contain,
            errorBuilder: (_, __, ___) =>
                const Icon(Icons.broken_image, color: Colors.white),
          ),
        ),
      ),
    );
  }
}

/// 图片全屏预览页（移动端）
///
/// 支持双指缩放、双击放大/还原、下滑关闭。
class ImageViewerPage extends StatefulWidget {
  final String imagePath;

  const ImageViewerPage({super.key, required this.imagePath});

  @override
  State<ImageViewerPage> createState() => _ImageViewerPageState();
}

class _ImageViewerPageState extends State<ImageViewerPage> {
  double _dragStartY = 0;
  double _dragOffsetY = 0;
  bool _isZoomed = false;

  void _onVerticalDragStart(DragStartDetails details) {
    _dragStartY = details.globalPosition.dy;
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    if (_isZoomed) return;
    setState(() {
      _dragOffsetY = details.globalPosition.dy - _dragStartY;
    });
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_dragOffsetY > 120) {
      Navigator.pop(context);
      return;
    }
    setState(() => _dragOffsetY = 0);
  }

  @override
  Widget build(BuildContext context) {
    final opacity = max(0.0, 1.0 - (_dragOffsetY.abs() / 400));

    return Scaffold(
      backgroundColor: Colors.black.withValues(alpha: opacity),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      extendBodyBehindAppBar: true,
      body: GestureDetector(
        onVerticalDragStart: _onVerticalDragStart,
        onVerticalDragUpdate: _onVerticalDragUpdate,
        onVerticalDragEnd: _onVerticalDragEnd,
        child: Transform.translate(
          offset: Offset(0, _dragOffsetY),
          child: ZoomableImageView(
            imagePath: widget.imagePath,
            onZoomChanged: (zoomed) => _isZoomed = zoomed,
          ),
        ),
      ),
    );
  }
}
