import 'dart:async';

import 'album_controller.dart';
import 'platform_bridge.dart';
import 'shot.dart';

final class _InFlightEntry {
  _InFlightEntry(this.future);

  final Future<String?> future;
  bool cancelled = false;
}

final class ThumbnailPipeline {
  ThumbnailPipeline({required PlatformBridge platform}) : _platform = platform;

  final PlatformBridge _platform;
  final Map<String, String> _l1Paths = {};
  final Map<String, _InFlightEntry> _inFlight = {};
  final Set<String> _prewarmedKeys = {};

  static String keyFor(Shot shot, {int width = 340, int height = 600}) =>
      '${shot.file.path}|${shot.fileSize}|${shot.fileMtimeMs}|${width}x$height';

  static bool _keyMatchesPaths(String key, Set<String> paths) {
    final sep = key.indexOf('|');
    final p = sep > 0 ? key.substring(0, sep) : key;
    return paths.contains(p);
  }

  String? peekReadyPath(
    Shot shot, {
    int width = 340,
    int height = 600,
  }) {
    return _l1Paths[keyFor(shot, width: width, height: height)];
  }

  Future<String?> acquire(
    Shot shot, {
    int width = 340,
    int height = 600,
    int priority = 10,
  }) {
    final key = keyFor(shot, width: width, height: height);
    final hit = _l1Paths[key];
    if (hit != null) {
      return Future<String?>.value(hit);
    }
    final existing = _inFlight[key];
    if (existing != null && !existing.cancelled) {
      return existing.future;
    }
    late final _InFlightEntry entry;
    final future = _platform
        .getThumbnail(
          path: shot.file.path,
          size: shot.fileSize,
          mtimeMs: shot.fileMtimeMs,
          width: width,
          height: height,
          priority: priority,
        )
        .then((out) {
          if (!entry.cancelled && out != null && out.isNotEmpty) {
            _l1Paths[key] = out;
          }
          return out;
        })
        .catchError((Object _) => null)
        .whenComplete(() {
          if (identical(_inFlight[key], entry)) {
            _inFlight.remove(key);
          }
        });
    entry = _InFlightEntry(future);
    _inFlight[key] = entry;
    return future;
  }

  void cancelPending(Iterable<String> srcPaths) {
    final list = srcPaths.toList(growable: false);
    if (list.isEmpty) return;
    final set = list.toSet();
    _inFlight.removeWhere((k, entry) {
      if (_keyMatchesPaths(k, set)) {
        entry.cancelled = true;
        return true;
      }
      return false;
    });
    unawaited(_platform.cancelThumbnails(list).catchError((_) {}));
  }

  void invalidatePaths(List<String> paths) {
    if (paths.isEmpty) return;
    final set = paths.toSet();
    _inFlight.removeWhere((k, entry) {
      if (_keyMatchesPaths(k, set)) {
        entry.cancelled = true;
        return true;
      }
      return false;
    });
    _l1Paths.removeWhere((k, _) => _keyMatchesPaths(k, set));
    _prewarmedKeys.removeWhere((k) => _keyMatchesPaths(k, set));
    unawaited(_platform.evictThumbnails(paths).catchError((_) {}));
  }

  Future<void> prewarmHeads(
    AlbumController controller, {
    int width = 340,
    int height = 600,
  }) async {
    final seenKeys = <String>{};

    List<Shot> takeFrom(List<Shot> source, int limit) {
      final out = <Shot>[];
      final count = source.length < limit ? source.length : limit;
      for (var i = 0; i < count; i++) {
        final s = source[i];
        final k = keyFor(s, width: width, height: height);
        if (_l1Paths.containsKey(k) || !_prewarmedKeys.add(k)) {
          continue;
        }
        if (seenKeys.add(k)) {
          out.add(s);
        }
      }
      return out;
    }

    Future<void> runBatch(List<Shot> shots, {required int priority}) async {
      if (shots.isEmpty) return;
      final items = <Map<String, Object>>[
        for (final s in shots)
          {
            'path': s.file.path,
            'size': s.fileSize,
            'mtime': s.fileMtimeMs,
            'w': width,
            'h': height,
          },
      ];
      try {
        final readyMap = await _platform.prewarmThumbnails(
          items,
          priority: priority,
        );
        if (readyMap.isEmpty) return;
        for (final s in shots) {
          final out = readyMap[s.file.path];
          if (out != null && out.isNotEmpty) {
            _l1Paths[keyFor(s, width: width, height: height)] = out;
          }
        }
      } catch (_) {}
    }

    final phase1 = takeFrom(controller.all, 24);
    final phase2 = <Shot>[];
    final apps = controller.apps;
    final topApps = apps.length < 8 ? apps.length : 8;
    for (var i = 0; i < topApps; i++) {
      phase2.addAll(takeFrom(controller.shotsForApp(apps[i]), 15));
    }
    phase2.addAll(takeFrom(controller.trash, 15));

    await runBatch(phase1, priority: 2);
    await runBatch(phase2, priority: 1);
  }

  void clearMemory() {
    for (final entry in _inFlight.values) {
      entry.cancelled = true;
    }
    _inFlight.clear();
    _l1Paths.clear();
    _prewarmedKeys.clear();
  }
}
