import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';

/// 解析后的贴纸：目前内置包全是 .tgs，统一按 Lottie 渲染。
///
/// 解析结果按资源 key 做 LRU 缓存，列表滚动回来不会重复解析；
/// 解析放到后台 isolate 并限制并发，打开一页几十个贴纸不会卡主线程。
class StickerLoader {
  StickerLoader._();

  static const int _capacity = 100;
  static const int _maxParallelDecodes = 2;

  static final LinkedHashMap<String, LottieComposition> _cache =
      LinkedHashMap();
  static final Map<String, Future<LottieComposition>> _pending = {};
  static int _activeDecodes = 0;
  static final Queue<Completer<void>> _decodeWaiters = Queue();

  static LottieComposition? peek(String key) {
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
    }
    return hit;
  }

  static Future<LottieComposition> loadAsset(String path) {
    final key = 'asset:$path';
    final hit = peek(key);
    if (hit != null) return Future.value(hit);
    return _pending[key] ??= _load(key, () async {
      final data = await rootBundle.load(path);
      return data.buffer
          .asUint8List(data.offsetInBytes, data.lengthInBytes);
    });
  }

  static Future<LottieComposition> loadFile(String path) {
    final key = 'file:$path';
    final hit = peek(key);
    if (hit != null) return Future.value(hit);
    return _pending[key] ??= _load(key, () => File(path).readAsBytes());
  }

  static Future<LottieComposition> _load(
    String key,
    Future<Uint8List> Function() readBytes,
  ) {
    return _loadInternal(key, readBytes).then((composition) {
      _pending.remove(key);
      _cache[key] = composition;
      if (_cache.length > _capacity) {
        _cache.remove(_cache.keys.first);
      }
      return composition;
    }, onError: (Object error, StackTrace stackTrace) {
      _pending.remove(key);
      Error.throwWithStackTrace(error, stackTrace);
    });
  }

  static Future<LottieComposition> _loadInternal(
    String key,
    Future<Uint8List> Function() readBytes,
  ) async {
    final bytes = await readBytes();
    await _acquire();
    try {
      return await Isolate.run(
        () => LottieComposition.fromBytes(
          bytes,
          decoder: LottieComposition.decodeGZip,
        ),
      );
    } finally {
      _release();
    }
  }

  static Future<void> _acquire() async {
    if (_activeDecodes < _maxParallelDecodes) {
      _activeDecodes++;
      return;
    }
    final waiter = Completer<void>();
    _decodeWaiters.add(waiter);
    await waiter.future;
  }

  static void _release() {
    if (_decodeWaiters.isNotEmpty) {
      _decodeWaiters.removeFirst().complete();
    } else {
      _activeDecodes--;
    }
  }
}
