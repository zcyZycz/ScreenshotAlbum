import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../domain/shot.dart';
import 'thumbnail_scope.dart';

final class ShotImageKeepAlive {
  ShotImageKeepAlive._(this.path, this._subscriptions);

  final String path;
  final List<({ImageStream stream, ImageStreamListener listener})>
  _subscriptions;
  bool _released = false;

  bool get isReleased => _released;

  void release({bool evictIfMissing = true}) {
    if (_released) return;
    _released = true;
    for (final sub in _subscriptions) {
      sub.stream.removeListener(sub.listener);
    }
    _subscriptions.clear();
    ShotImageProviders._releaseRetained(path, evictIfMissing: evictIfMissing);
  }
}

abstract final class ShotImageProviders {
  static const ({int width, int height}) gridFallbackSize = (
    width: 340,
    height: 600,
  );

  static const ({int width, int height}) viewerDecodeSize = (
    width: 2048,
    height: 4096,
  );

  static const int _maxZoomedTextureDim = 8192;
  static const int _maxZoomedPixels = 12000000;

  static const int _maxTrackedPaths = 512;
  static const int _maxVariantsPerPath = 8;
  static final LinkedHashMap<String, List<({ImageProvider provider, int pixels})>>
  _knownVariants = LinkedHashMap();
  static final Map<String, int> _retainedCounts = {};

  static ResizeImage _buildSized(File file, int width, int height) =>
      ResizeImage(
        FileImage(file),
        width: width,
        height: height,
        policy: ResizeImagePolicy.fit,
      );

  static ({int width, int height}) viewerZoomedDecodeSize(Size? intrinsicDims) {
    if (intrinsicDims == null ||
        intrinsicDims.width <= 0 ||
        intrinsicDims.height <= 0) {
      return viewerDecodeSize;
    }
    final rawW = intrinsicDims.width;
    final rawH = intrinsicDims.height;
    if (rawW <= viewerDecodeSize.width && rawH <= viewerDecodeSize.height) {
      return viewerDecodeSize;
    }
    var scale = 1.0;
    final maxDim = math.max(rawW, rawH);
    if (maxDim > _maxZoomedTextureDim) {
      scale = math.min(scale, _maxZoomedTextureDim / maxDim);
    }
    final pixels = rawW * rawH * scale * scale;
    if (pixels > _maxZoomedPixels) {
      scale *= math.sqrt(_maxZoomedPixels / pixels);
    }
    final targetW = (rawW * scale).round().clamp(1, _maxZoomedTextureDim);
    final targetH = (rawH * scale).round().clamp(1, _maxZoomedTextureDim);
    if (targetW <= viewerDecodeSize.width &&
        targetH <= viewerDecodeSize.height) {
      return viewerDecodeSize;
    }
    return (width: targetW, height: targetH);
  }

  static bool isRetained(String path) => (_retainedCounts[path] ?? 0) > 0;

  static ShotImageKeepAlive retainPath(
    String path, {
    Iterable<ImageProvider> extraProviders = const [],
    ImageCache? cache,
  }) {
    _retainedCounts[path] = (_retainedCounts[path] ?? 0) + 1;
    final targetCache = cache ?? PaintingBinding.instance.imageCache;
    final candidates = <ImageProvider>[];
    void addUnique(ImageProvider provider) {
      if (!candidates.contains(provider)) {
        candidates.add(provider);
      }
    }

    final tracked = _knownVariants[path];
    if (tracked != null) {
      for (final entry in tracked) {
        if (isReadyInCache(entry.provider, targetCache)) {
          addUnique(entry.provider);
        }
      }
    }
    for (final provider in extraProviders) {
      if (isReadyInCache(provider, targetCache) ||
          _isLiveOrPendingInCache(provider, targetCache)) {
        addUnique(provider);
      }
    }
    if (candidates.isEmpty && File(path).existsSync()) {
      for (final provider in extraProviders) {
        addUnique(provider);
      }
    }

    final subs = <({ImageStream stream, ImageStreamListener listener})>[];
    for (final provider in candidates) {
      final stream = provider.resolve(ImageConfiguration.empty);
      final listener = ImageStreamListener(
        (_, _) {},
        onError: (_, _) {},
      );
      stream.addListener(listener);
      subs.add((stream: stream, listener: listener));
    }
    return ShotImageKeepAlive._(path, subs);
  }

  static void _releaseRetained(String path, {required bool evictIfMissing}) {
    final prev = _retainedCounts[path];
    if (prev == null) return;
    if (prev <= 1) {
      _retainedCounts.remove(path);
      if (evictIfMissing && !File(path).existsSync()) {
        evictKnown(PaintingBinding.instance.imageCache, path, force: true);
      }
    } else {
      _retainedCounts[path] = prev - 1;
    }
  }

  static Object? _syncKeyOf(ImageProvider provider) {
    Object? key;
    provider.obtainKey(ImageConfiguration.empty).then((resolved) {
      key = resolved;
    });
    return key;
  }

  static void _rememberVariant(
    String path,
    ImageProvider provider,
    int pixels,
  ) {
    final existing = _knownVariants.remove(path);
    final variants = existing ?? <({ImageProvider provider, int pixels})>[];
    if (!variants.any((entry) => entry.provider == provider)) {
      variants.add((provider: provider, pixels: pixels));
      if (variants.length > _maxVariantsPerPath) {
        variants.removeAt(0);
      }
    }
    _knownVariants[path] = variants;
    while (_knownVariants.length > _maxTrackedPaths) {
      _knownVariants.remove(_knownVariants.keys.first);
    }
  }

  static bool _isLiveOrPendingInCache(
    ImageProvider provider, [
    ImageCache? cache,
  ]) {
    final key = _syncKeyOf(provider);
    if (key == null) return false;
    final targetCache = cache ?? PaintingBinding.instance.imageCache;
    final status = targetCache.statusForKey(key);
    return status.keepAlive || status.live || status.pending;
  }

  static bool isReadyInCache(ImageProvider provider, [ImageCache? cache]) {
    final key = _syncKeyOf(provider);
    if (key == null) return false;
    final targetCache = cache ?? PaintingBinding.instance.imageCache;
    final status = targetCache.statusForKey(key);
    if (status.keepAlive) return true;
    return status.live &&
        !status.pending &&
        targetCache.maximumSize > 0 &&
        targetCache.maximumSizeBytes > 0;
  }

  static ImageProvider? bestCachedFallback(
    Shot shot, {
    required ImageProvider exclude,
    String? thumbPath,
    ImageCache? cache,
  }) {
    final targetCache = cache ?? PaintingBinding.instance.imageCache;
    ImageProvider? best;
    var bestPixels = -1;

    final tracked = _knownVariants[shot.file.path];
    if (tracked != null) {
      for (final entry in tracked) {
        if (entry.provider == exclude || entry.pixels <= bestPixels) continue;
        if (isReadyInCache(entry.provider, targetCache)) {
          best = entry.provider;
          bestPixels = entry.pixels;
        }
      }
    }
    if (best != null) return best;

    if (thumbPath != null) {
      return FileImage(File(thumbPath));
    }
    return null;
  }

  static ImageProvider sized(
    File file, {
    required int width,
    required int height,
  }) {
    final provider = _buildSized(file, width, height);
    _rememberVariant(file.path, provider, width * height);
    return provider;
  }

  static ImageProvider gridFallback(File file) => sized(
    file,
    width: gridFallbackSize.width,
    height: gridFallbackSize.height,
  );

  static ImageProvider viewer(File file) => sized(
    file,
    width: viewerDecodeSize.width,
    height: viewerDecodeSize.height,
  );

  static void _evictProvider(ImageCache cache, ImageProvider provider) {
    final key = _syncKeyOf(provider);
    if (key != null) {
      cache.evict(key);
    }
  }

  static void evictKnown(ImageCache cache, String path, {bool force = false}) {
    if (!force && isRetained(path)) return;
    final file = File(path);
    _evictProvider(cache, FileImage(file));
    _evictProvider(
      cache,
      _buildSized(file, gridFallbackSize.width, gridFallbackSize.height),
    );
    _evictProvider(
      cache,
      _buildSized(file, viewerDecodeSize.width, viewerDecodeSize.height),
    );
    final tracked = _knownVariants.remove(path);
    if (tracked != null) {
      for (final entry in tracked) {
        _evictProvider(cache, entry.provider);
      }
    }
  }
}

class ProgressiveShotImage extends StatelessWidget {
  const ProgressiveShotImage({
    super.key,
    required this.shot,
    required this.decodeWidth,
    required this.decodeHeight,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.filterQuality = FilterQuality.medium,
    this.placeholder,
  });

  final Shot shot;
  final int decodeWidth;
  final int decodeHeight;
  final double? width;
  final double? height;
  final BoxFit fit;
  final FilterQuality filterQuality;
  final Widget? placeholder;

  @override
  Widget build(BuildContext context) {
    final primaryProvider = ShotImageProviders.sized(
      shot.file,
      width: decodeWidth,
      height: decodeHeight,
    );
    final ImageProvider? fallbackProvider;
    if (ShotImageProviders.isReadyInCache(primaryProvider)) {
      fallbackProvider = null;
    } else {
      final thumbPath =
          ThumbnailPipelineScope.maybeOf(context)?.peekReadyPath(shot);
      fallbackProvider = ShotImageProviders.bestCachedFallback(
        shot,
        exclude: primaryProvider,
        thumbPath: thumbPath,
      );
    }

    Widget buildFallbackImage() => Image(
      image: fallbackProvider!,
      width: width,
      height: height,
      fit: fit,
      filterQuality: filterQuality,
      gaplessPlayback: true,
      errorBuilder: placeholder == null ? null : (_, _, _) => placeholder!,
    );

    if (fallbackProvider != null &&
        ShotImageProviders.isRetained(shot.file.path) &&
        !shot.file.existsSync()) {
      return buildFallbackImage();
    }

    return Image(
      image: primaryProvider,
      width: width,
      height: height,
      fit: fit,
      filterQuality: filterQuality,
      gaplessPlayback: true,
      frameBuilder: fallbackProvider == null
          ? null
          : (_, child, frame, wasSynchronouslyLoaded) {
              if (wasSynchronouslyLoaded || frame != null) {
                return child;
              }
              return buildFallbackImage();
            },
      errorBuilder: fallbackProvider != null
          ? (_, _, _) => buildFallbackImage()
          : (placeholder == null ? null : (_, _, _) => placeholder!),
    );
  }
}
