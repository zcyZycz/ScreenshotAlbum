import 'dart:async';

import 'package:flutter/services.dart';

final class StartupBootstrap {
  const StartupBootstrap({
    required this.externalStoragePath,
    required this.cacheDirPath,
    required this.hasStoragePermission,
    this.filesDirPath = '',
    this.cachedIcons = const {},
  });

  final String externalStoragePath;
  final String cacheDirPath;
  final bool hasStoragePermission;
  final String filesDirPath;
  final Map<String, String> cachedIcons;

  String get prefsDirPath =>
      filesDirPath.isNotEmpty ? filesDirPath : cacheDirPath;
}

abstract interface class PlatformBridge {
  Future<StartupBootstrap?> bootstrapStartup({int iconSizePx = 96});
  Future<void> reportFullyDrawn();
  Future<bool> hasStoragePermission();
  Future<bool> requestStoragePermission();
  Future<String> getExternalStoragePath();
  Future<Map<String, String>> resolveAppLabels(List<String> packages);
  Future<String?> getAppIcon(List<String> packages, {int sizePx = 96});
  Future<bool> openEditor(String path);
  Future<void> notifyMediaChanged(List<String> paths);
  Future<void> setWatchDir(String path);
  Future<void> syncSystemBars({required bool isDark});
  Stream<String> get mediaChanges;

  Future<String?> getThumbnail({
    required String path,
    required int size,
    required int mtimeMs,
    int width = 340,
    int height = 600,
    int priority = 10,
  });

  Future<Map<String, String>> prewarmThumbnails(
    List<Map<String, Object>> items, {
    int priority = 1,
  });

  Future<void> cancelThumbnails(List<String> paths);
  Future<void> evictThumbnails(List<String> paths);
  Future<void> setThumbnailConcurrency(int threads);
  Future<void> clearThumbnailCache();
}

final class MethodChannelPlatformBridge implements PlatformBridge {
  static const _channel = MethodChannel('com.dsh.screenshotalbum/platform');
  static const _events = EventChannel('com.dsh.screenshotalbum/media_changes');

  Stream<String>? _mediaStream;

  @override
  Future<StartupBootstrap?> bootstrapStartup({int iconSizePx = 96}) async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>(
        'bootstrapStartup',
        {'iconSizePx': iconSizePx},
      );
      if (raw == null) return null;
      final extPath = raw['externalStoragePath'];
      final cachePath = raw['cacheDirPath'];
      final filesPath = raw['filesDirPath'];
      final hasPerm = raw['hasStoragePermission'];
      final rawIcons = raw['cachedIcons'];
      if (extPath is! String || cachePath is! String || hasPerm is! bool) {
        return null;
      }
      final cachedIcons = <String, String>{};
      if (rawIcons is Map) {
        for (final entry in rawIcons.entries) {
          final k = entry.key;
          final v = entry.value;
          if (k is String && v is String && v.isNotEmpty) {
            cachedIcons[k] = v;
          }
        }
      }
      return StartupBootstrap(
        externalStoragePath: extPath,
        cacheDirPath: cachePath,
        filesDirPath: filesPath is String ? filesPath : '',
        hasStoragePermission: hasPerm,
        cachedIcons: cachedIcons,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> reportFullyDrawn() async {
    try {
      await _channel.invokeMethod<bool>('reportFullyDrawn');
    } catch (_) {}
  }

  @override
  Future<bool> hasStoragePermission() async {
    return await _channel.invokeMethod<bool>('hasStoragePermission') ?? false;
  }

  @override
  Future<bool> requestStoragePermission() async {
    return await _channel.invokeMethod<bool>('requestStoragePermission') ??
        false;
  }

  @override
  Future<String> getExternalStoragePath() async {
    return await _channel.invokeMethod<String>('getExternalStoragePath') ??
        '/sdcard';
  }

  @override
  Future<Map<String, String>> resolveAppLabels(List<String> packages) async {
    if (packages.isEmpty) return const {};
    final raw = await _channel.invokeMapMethod<String, String>(
      'resolveAppLabels',
      {'packages': packages},
    );
    return raw ?? const {};
  }

  @override
  Future<String?> getAppIcon(
    List<String> packages, {
    int sizePx = 96,
  }) async {
    if (packages.isEmpty) return null;
    return _channel.invokeMethod<String>('getAppIcon', {
      'packages': packages,
      'sizePx': sizePx,
    });
  }

  @override
  Future<bool> openEditor(String path) async {
    return await _channel.invokeMethod<bool>('openEditor', {'path': path}) ??
        false;
  }

  @override
  Future<void> notifyMediaChanged(List<String> paths) async {
    if (paths.isEmpty) return;
    await _channel.invokeMethod<bool>('notifyMediaChanged', {'paths': paths});
  }

  @override
  Future<void> setWatchDir(String path) async {
    await _channel.invokeMethod<bool>('setWatchDir', {'path': path});
  }

  @override
  Future<void> syncSystemBars({required bool isDark}) async {
    await _channel.invokeMethod<bool>('syncSystemBars', {'isDark': isDark});
  }

  @override
  Stream<String> get mediaChanges => _mediaStream ??= _events
      .receiveBroadcastStream()
      .map(
        (event) =>
            event is Map ? (event['source'] as String? ?? 'unknown') : 'unknown',
      )
      .asBroadcastStream(
        onCancel: (sub) {
          unawaited(sub.cancel());
          _mediaStream = null;
        },
      );

  @override
  Future<String?> getThumbnail({
    required String path,
    required int size,
    required int mtimeMs,
    int width = 340,
    int height = 600,
    int priority = 10,
  }) {
    return _channel.invokeMethod<String>('getThumbnail', {
      'path': path,
      'size': size,
      'mtime': mtimeMs,
      'w': width,
      'h': height,
      'priority': priority,
    });
  }

  @override
  Future<Map<String, String>> prewarmThumbnails(
    List<Map<String, Object>> items, {
    int priority = 1,
  }) async {
    if (items.isEmpty) return const {};
    final raw = await _channel.invokeMapMethod<String, String>(
      'prewarmThumbnails',
      {'items': items, 'priority': priority},
    );
    return raw ?? const {};
  }

  @override
  Future<void> cancelThumbnails(List<String> paths) async {
    if (paths.isEmpty) return;
    await _channel.invokeMethod<bool>('cancelThumbnails', {'paths': paths});
  }

  @override
  Future<void> evictThumbnails(List<String> paths) async {
    if (paths.isEmpty) return;
    await _channel.invokeMethod<bool>('evictThumbnails', {'paths': paths});
  }

  @override
  Future<void> setThumbnailConcurrency(int threads) async {
    await _channel.invokeMethod<bool>('setThumbnailConcurrency', {
      'threads': threads,
    });
  }

  @override
  Future<void> clearThumbnailCache() async {
    await _channel.invokeMethod<bool>('clearThumbnailCache');
  }
}
