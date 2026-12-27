import 'package:flutter/foundation.dart';

import 'album_controller.dart';
import 'platform_bridge.dart';

final class AppIconPipeline extends ChangeNotifier {
  AppIconPipeline({required PlatformBridge platform}) : _platform = platform;

  final PlatformBridge _platform;
  final Map<String, String?> _paths = {};
  final Map<String, String> _seededPackagePaths = {};
  final Map<String, Future<String?>> _inFlight = {};
  final Set<String> _revalidatedKeys = {};

  static String _cacheKey(String appName, List<String> packages, int sizePx) =>
      '$appName|${packages.join(",")}|$sizePx';

  static String _pkgKey(String pkg, int sizePx) => '$pkg|$sizePx';

  void seedPackagePaths(Map<String, String> pkgPaths, {int sizePx = 96}) {
    for (final entry in pkgPaths.entries) {
      if (entry.key.isNotEmpty && entry.value.isNotEmpty) {
        _seededPackagePaths[_pkgKey(entry.key, sizePx)] = entry.value;
      }
    }
  }

  String? _resolveSeeded(List<String> packages, int sizePx) {
    for (final pkg in packages) {
      final hit = _seededPackagePaths[_pkgKey(pkg, sizePx)];
      if (hit != null && hit.isNotEmpty) return hit;
    }
    return null;
  }

  ({bool hit, String? path}) lookup(
    String appName,
    List<String> packages, {
    int sizePx = 96,
  }) {
    if (packages.isNotEmpty) {
      final key = _cacheKey(appName, packages, sizePx);
      if (_paths.containsKey(key)) {
        return (hit: true, path: _paths[key]);
      }
      final seeded = _resolveSeeded(packages, sizePx);
      if (seeded != null) {
        _paths[key] = seeded;
        return (hit: true, path: seeded);
      }
      return (hit: false, path: null);
    }
    for (final entry in _paths.entries) {
      if (entry.key.startsWith('$appName|')) {
        return (hit: true, path: entry.value);
      }
    }
    return (hit: false, path: null);
  }

  bool hasEntry(
    String appName, {
    List<String> packages = const [],
    int sizePx = 96,
  }) => lookup(appName, packages, sizePx: sizePx).hit;

  String? peekPath(
    String appName, {
    List<String> packages = const [],
    int sizePx = 96,
  }) => lookup(appName, packages, sizePx: sizePx).path;

  Future<String?> acquire(
    String appName,
    List<String> packages, {
    int sizePx = 96,
  }) {
    final key = _cacheKey(appName, packages, sizePx);
    if (packages.isEmpty) {
      _paths[key] = null;
      return Future<String?>.value(null);
    }
    final found = lookup(appName, packages, sizePx: sizePx);
    if (found.hit) {
      return Future<String?>.value(found.path);
    }
    return _inFlight[key] ??= _fetch(key, packages, sizePx);
  }

  Future<String?> _fetch(
    String key,
    List<String> packages,
    int sizePx,
  ) async {
    try {
      final path = await _platform.getAppIcon(packages, sizePx: sizePx);
      final normalized = (path != null && path.isNotEmpty) ? path : null;
      final previous = _paths[key];
      _paths[key] = normalized;
      _revalidatedKeys.add(key);
      if (previous != normalized) {
        notifyListeners();
      }
      return normalized;
    } catch (_) {
      return null;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<void> prewarmTop(
    AlbumController controller, {
    int limit = 20,
    int sizePx = 96,
  }) async {
    final apps = controller.apps;
    final count = apps.length < limit ? apps.length : limit;
    final tasks = <Future<void>>[];
    for (var i = 0; i < count; i++) {
      final app = apps[i];
      final pkgs = controller.packagesForApp(app);
      if (pkgs.isEmpty) continue;
      final key = _cacheKey(app, pkgs, sizePx);
      final found = lookup(app, pkgs, sizePx: sizePx);
      if (!found.hit) {
        tasks.add(acquire(app, pkgs, sizePx: sizePx));
      } else if (!_revalidatedKeys.contains(key)) {
        tasks.add(_inFlight[key] ??= _fetch(key, pkgs, sizePx));
      }
    }
    if (tasks.isNotEmpty) {
      await Future.wait(tasks);
    }
  }

  void clear() {
    _paths.clear();
    _seededPackagePaths.clear();
    _inFlight.clear();
    _revalidatedKeys.clear();
  }
}
