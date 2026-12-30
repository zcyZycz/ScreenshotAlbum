import 'dart:io';

import 'app_sort.dart';
import 'path_utils.dart';
import 'shot.dart';
import 'shot_catalog.dart';
import 'shot_grid_model.dart';
import 'trash_store.dart';

typedef RawScanEntry = ({
  String name,
  String? pkg,
  String day,
  int ts,
  int fileSize,
  int fileMtimeMs,
});

typedef SinglePassScanResult = ({
  String pickedPath,
  bool hasScreenshots,
  String sourceSig,
  String trashSig,
  Map<String, String> sourceMeta,
  List<String> unknownPackages,
  List<RawScanEntry> rawSource,
  List<Shot> trash,
});

final class IndexedAlbumData {
  IndexedAlbumData({
    required this.all,
    required this.trash,
    required this.appCounts,
    required this.apps,
    required this.packagesByApp,
    required this.shotsByApp,
    Map<String, int>? appLatestModifiedMs,
    Map<String, int>? appLatestTs,
    Map<String, AppCollationKey>? appCollationKeys,
    GridLayoutData? allLayout,
    Map<String, GridLayoutData>? layoutByApp,
    GridLayoutData? trashLayout,
  }) : appLatestModifiedMs = appLatestModifiedMs ?? const {},
       appLatestTs = appLatestTs ?? const {},
       appCollationKeys = appCollationKeys ?? const {},
       appOrderIndex = Map<String, int>.unmodifiable({
         for (var i = 0; i < apps.length; i++) apps[i]: i,
       }),
       _allLayout = allLayout,
       _trashLayout = trashLayout,
       _layoutCache = layoutByApp != null ? Map.of(layoutByApp) : {};

  static final IndexedAlbumData empty = IndexedAlbumData(
    all: const [],
    trash: const [],
    appCounts: const {},
    apps: const [],
    packagesByApp: const {},
    shotsByApp: const {},
    appLatestModifiedMs: const {},
    appLatestTs: const {},
    appCollationKeys: const {},
    allLayout: GridLayoutData.empty,
    trashLayout: GridLayoutData.empty,
  );

  final List<Shot> all;
  final List<Shot> trash;
  final Map<String, int> appCounts;
  final List<String> apps;
  final Map<String, List<String>> packagesByApp;
  final Map<String, List<Shot>> shotsByApp;
  final Map<String, int> appLatestModifiedMs;
  final Map<String, int> appLatestTs;
  final Map<String, AppCollationKey> appCollationKeys;
  final Map<String, int> appOrderIndex;

  GridLayoutData? _allLayout;
  GridLayoutData? _trashLayout;
  final Map<String, GridLayoutData> _layoutCache;

  GridLayoutData get allLayout => _allLayout ??= buildGridRows(all);
  GridLayoutData get trashLayout => _trashLayout ??= buildGridRows(trash);
  List<String> get availableDaysAll => allLayout.days;

  GridLayoutData layoutForApp(String? appName) {
    if (appName == null) return allLayout;
    final cached = _layoutCache[appName];
    if (cached != null) return cached;
    final shots = shotsByApp[appName];
    if (shots == null || shots.isEmpty) return GridLayoutData.empty;
    final built = buildGridRows(shots);
    _layoutCache[appName] = built;
    return built;
  }

  List<String> availableDaysForApp(String? appName) =>
      layoutForApp(appName).days;

  Map<String, GridLayoutData> copyCachedLayoutsExcept(String excludedApp) => {
    for (final entry in _layoutCache.entries)
      if (entry.key != excludedApp) entry.key: entry.value,
  };

  Map<String, GridLayoutData> copyAllCachedLayouts() =>
      Map<String, GridLayoutData>.of(_layoutCache);

  GridLayoutData? peekAllLayout() => _allLayout;
}

SinglePassScanResult singlePassScanWithFallback(
  String currentSourcePath,
  String trashPath,
  String? rootPath,
) {
  final currentDir = Directory(currentSourcePath);
  final initial = scanSinglePass(currentDir, Directory(trashPath));
  if (initial.hasScreenshots || rootPath == null) {
    return initial;
  }
  final picked = ShotCatalog.pickSourceDir(currentDir, Directory(rootPath));
  if (picked.path == currentDir.path) {
    return initial;
  }
  return scanSinglePass(picked, Directory(trashPath));
}

SinglePassScanResult scanSinglePass(Directory srcDir, Directory trashDir) {
  final rawSource = <RawScanEntry>[];
  final sourceMeta = <String, String>{};
  final sigEntries = <String>[];
  final unknownPkgs = <String>{};
  var hasShots = false;

  if (srcDir.existsSync()) {
    try {
      for (final entity in srcDir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = basename(entity.path);
        final lower = name.toLowerCase();
        if (!ShotCatalog.isSupportedImage(lower)) continue;
        if (lower.startsWith('screenshot')) hasShots = true;

        final stat = entity.statSync();
        final size = stat.size;
        final mtimeMs = stat.modified.millisecondsSinceEpoch;
        sourceMeta[entity.path] = '$size:$mtimeMs';
        sigEntries.add('$name:$size:$mtimeMs');

        final dot = name.lastIndexOf('.');
        final base = dot > 0 ? name.substring(0, dot) : name;
        final pkg = ShotCatalog.extractPackageNameFromBase(base);
        if (pkg != null && !ShotCatalog.knownAppNames.containsKey(pkg)) {
          unknownPkgs.add(pkg);
        }
        final parsed = ShotCatalog.parseTimestampAndDay(base, mtimeMs);
        rawSource.add((
          name: name,
          pkg: pkg,
          day: parsed.day,
          ts: parsed.ts,
          fileSize: size,
          fileMtimeMs: mtimeMs,
        ));
      }
    } catch (_) {}
  }

  sigEntries.sort();
  final sourceSig = sigEntries.join('|');
  final trashItems = TrashStore(trashDir).list();
  final trashSig = sigFromShots(trashItems);

  return (
    pickedPath: srcDir.path,
    hasScreenshots: hasShots,
    sourceSig: sourceSig,
    trashSig: trashSig,
    sourceMeta: sourceMeta,
    unknownPackages: unknownPkgs.toList(growable: false),
    rawSource: rawSource,
    trash: trashItems,
  );
}

IndexedAlbumData buildIndexedFromRaw(
  String dirPath,
  List<RawScanEntry> rawSource,
  List<Shot> trashItems,
  Map<String, String> labelsCopy, {
  AppSortOrder sortOrder = AppSortOrder.modifiedTime,
}) {
  String? resolver(String pkg) {
    final cached = labelsCopy[pkg];
    return (cached != null && cached.isNotEmpty) ? cached : null;
  }

  final all = <Shot>[
    for (final r in rawSource)
      Shot(
        name: r.name,
        app: r.pkg == null
            ? '其他图片'
            : ShotCatalog.resolveAppLabel(r.pkg!, resolver),
        day: r.day,
        dateText: r.day,
        ts: r.ts,
        dirPath: dirPath,
        packageName: r.pkg,
        fileSize: r.fileSize,
        fileMtimeMs: r.fileMtimeMs,
      ),
  ];
  sortShotsNewestFirst(all);
  return buildIndexedFromShots(all, trashItems, sortOrder: sortOrder);
}

({int latestModifiedMs, int latestTs}) _appTimeStats(List<Shot> shots) {
  var latestModified = 0;
  var latestTs = 0;
  for (final s in shots) {
    final mod = s.fileMtimeMs > 0 ? s.fileMtimeMs : s.ts;
    if (mod > latestModified) latestModified = mod;
    if (s.ts > latestTs) latestTs = s.ts;
  }
  return (latestModifiedMs: latestModified, latestTs: latestTs);
}

List<String> _sortAppNames(
  Iterable<String> appNames, {
  required AppSortOrder sortOrder,
  required Map<String, int> latestModifiedMs,
  required Map<String, int> latestTs,
  required Map<String, AppCollationKey> collationKeys,
  Map<int, String>? hanSingleCache,
}) {
  final order = appNames.toList();
  final resolvedKeys = Map<String, AppCollationKey>.of(collationKeys);
  AppCollationKey keyOf(String app) => resolvedKeys.putIfAbsent(
    app,
    () => buildAppCollationKey(app, hanSingleCache: hanSingleCache),
  );
  order.sort((a, b) {
    if (sortOrder == AppSortOrder.modifiedTime) {
      final modDiff = (latestModifiedMs[b] ?? 0).compareTo(
        latestModifiedMs[a] ?? 0,
      );
      if (modDiff != 0) return modDiff;
      final tsDiff = (latestTs[b] ?? 0).compareTo(latestTs[a] ?? 0);
      if (tsDiff != 0) return tsDiff;
    }
    return keyOf(a).compareTo(keyOf(b));
  });
  return List<String>.unmodifiable(order);
}

List<String> orderedPackagesForPrewarm(
  List<Shot> all, {
  AppSortOrder sortOrder = AppSortOrder.modifiedTime,
}) {
  if (all.isEmpty) return const [];
  final grouped = <String, List<Shot>>{};
  for (final shot in all) {
    grouped.putIfAbsent(shot.app, () => <Shot>[]).add(shot);
  }
  final hanCache = <int, String>{};
  final latestMod = <String, int>{};
  final latestTs = <String, int>{};
  final collationKeys = <String, AppCollationKey>{};
  for (final entry in grouped.entries) {
    final stats = _appTimeStats(entry.value);
    latestMod[entry.key] = stats.latestModifiedMs;
    latestTs[entry.key] = stats.latestTs;
    if (sortOrder == AppSortOrder.name) {
      collationKeys[entry.key] = buildAppCollationKey(
        entry.key,
        hanSingleCache: hanCache,
      );
    }
  }
  final orderedApps = _sortAppNames(
    grouped.keys,
    sortOrder: sortOrder,
    latestModifiedMs: latestMod,
    latestTs: latestTs,
    collationKeys: collationKeys,
    hanSingleCache: hanCache,
  );
  final seen = <String>{};
  final result = <String>[];
  for (final app in orderedApps) {
    for (final pkg in orderedPackagesFor(grouped[app]!)) {
      if (seen.add(pkg)) {
        result.add(pkg);
      }
    }
  }
  return result;
}

IndexedAlbumData buildIndexedFromShots(
  List<Shot> all,
  List<Shot> trashItems, {
  AppSortOrder sortOrder = AppSortOrder.modifiedTime,
}) {
  final grouped = <String, List<Shot>>{};
  for (final shot in all) {
    grouped.putIfAbsent(shot.app, () => <Shot>[]).add(shot);
  }
  final hanCache = <int, String>{};
  final latestModifiedMs = <String, int>{};
  final latestTs = <String, int>{};
  final collationKeys = <String, AppCollationKey>{};
  for (final entry in grouped.entries) {
    final stats = _appTimeStats(entry.value);
    latestModifiedMs[entry.key] = stats.latestModifiedMs;
    latestTs[entry.key] = stats.latestTs;
    if (sortOrder == AppSortOrder.name) {
      collationKeys[entry.key] = buildAppCollationKey(
        entry.key,
        hanSingleCache: hanCache,
      );
    }
  }

  final order = _sortAppNames(
    grouped.keys,
    sortOrder: sortOrder,
    latestModifiedMs: latestModifiedMs,
    latestTs: latestTs,
    collationKeys: collationKeys,
    hanSingleCache: hanCache,
  );

  final appCounts = <String, int>{
    for (final app in order) app: grouped[app]!.length,
  };
  final shotsByApp = <String, List<Shot>>{
    for (final app in order) app: List<Shot>.unmodifiable(grouped[app]!),
  };
  final packagesByApp = <String, List<String>>{
    for (final app in order) app: orderedPackagesFor(shotsByApp[app]!),
  };

  return IndexedAlbumData(
    all: List<Shot>.unmodifiable(all),
    trash: List<Shot>.unmodifiable(trashItems),
    appCounts: appCounts,
    apps: order,
    packagesByApp: packagesByApp,
    shotsByApp: shotsByApp,
    appLatestModifiedMs: Map<String, int>.unmodifiable(latestModifiedMs),
    appLatestTs: Map<String, int>.unmodifiable(latestTs),
    appCollationKeys: Map<String, AppCollationKey>.unmodifiable(collationKeys),
  );
}

IndexedAlbumData reorderIndexedApps(
  IndexedAlbumData current,
  AppSortOrder sortOrder,
) {
  if (current.apps.length <= 1) return current;
  final hanCache = <int, String>{};
  final nextCollationKeys = Map<String, AppCollationKey>.of(
    current.appCollationKeys,
  );
  if (sortOrder == AppSortOrder.name) {
    for (final app in current.apps) {
      nextCollationKeys[app] ??= buildAppCollationKey(
        app,
        hanSingleCache: hanCache,
      );
    }
  }
  final nextApps = _sortAppNames(
    current.apps,
    sortOrder: sortOrder,
    latestModifiedMs: current.appLatestModifiedMs,
    latestTs: current.appLatestTs,
    collationKeys: nextCollationKeys,
    hanSingleCache: hanCache,
  );
  return IndexedAlbumData(
    all: current.all,
    trash: current.trash,
    appCounts: {for (final a in nextApps) a: current.appCounts[a] ?? 0},
    apps: nextApps,
    packagesByApp: current.packagesByApp,
    shotsByApp: current.shotsByApp,
    appLatestModifiedMs: current.appLatestModifiedMs,
    appLatestTs: current.appLatestTs,
    appCollationKeys: Map<String, AppCollationKey>.unmodifiable(
      nextCollationKeys,
    ),
    allLayout: current.peekAllLayout(),
    layoutByApp: current.copyAllCachedLayouts(),
  );
}

IndexedAlbumData applySingleRemoval(
  IndexedAlbumData current,
  Shot shot,
  List<Shot> trashItems, {
  AppSortOrder sortOrder = AppSortOrder.modifiedTime,
}) {
  final nextAll = [
    for (final s in current.all)
      if (s.name != shot.name) s,
  ];
  final nextAppShots = [
    for (final s in current.shotsByApp[shot.app] ?? const <Shot>[])
      if (s.name != shot.name) s,
  ];
  return _rebuildAfterAppChange(
    current: current,
    nextAll: nextAll,
    trashItems: trashItems,
    appName: shot.app,
    nextAppShots: nextAppShots,
    sortOrder: sortOrder,
  );
}

IndexedAlbumData applySingleInsertion(
  IndexedAlbumData current,
  Shot shot,
  List<Shot> trashItems, {
  AppSortOrder sortOrder = AppSortOrder.modifiedTime,
}) {
  final nextAll = [
    for (final s in current.all)
      if (s.name != shot.name) s,
    shot,
  ];
  sortShotsNewestFirst(nextAll);
  final nextAppShots = [
    for (final s in current.shotsByApp[shot.app] ?? const <Shot>[])
      if (s.name != shot.name) s,
    shot,
  ];
  sortShotsNewestFirst(nextAppShots);
  return _rebuildAfterAppChange(
    current: current,
    nextAll: nextAll,
    trashItems: trashItems,
    appName: shot.app,
    nextAppShots: nextAppShots,
    sortOrder: sortOrder,
  );
}

IndexedAlbumData _rebuildAfterAppChange({
  required IndexedAlbumData current,
  required List<Shot> nextAll,
  required List<Shot> trashItems,
  required String appName,
  required List<Shot> nextAppShots,
  required AppSortOrder sortOrder,
}) {
  final nextShotsByApp = Map<String, List<Shot>>.of(current.shotsByApp);
  final nextLayoutByApp = current.copyCachedLayoutsExcept(appName);
  final nextCounts = Map<String, int>.of(current.appCounts);
  final nextPackagesByApp = Map<String, List<String>>.of(
    current.packagesByApp,
  );
  final nextLatestModifiedMs = Map<String, int>.of(current.appLatestModifiedMs);
  final nextLatestTs = Map<String, int>.of(current.appLatestTs);
  final nextCollationKeys = Map<String, AppCollationKey>.of(
    current.appCollationKeys,
  );

  if (nextAppShots.isEmpty) {
    nextShotsByApp.remove(appName);
    nextCounts.remove(appName);
    nextPackagesByApp.remove(appName);
    nextLatestModifiedMs.remove(appName);
    nextLatestTs.remove(appName);
    nextCollationKeys.remove(appName);
  } else {
    final appList = List<Shot>.unmodifiable(nextAppShots);
    final stats = _appTimeStats(appList);
    nextShotsByApp[appName] = appList;
    nextCounts[appName] = appList.length;
    nextPackagesByApp[appName] = orderedPackagesFor(appList);
    nextLatestModifiedMs[appName] = stats.latestModifiedMs;
    nextLatestTs[appName] = stats.latestTs;
    nextCollationKeys[appName] ??= buildAppCollationKey(appName);
  }

  final nextApps = _sortAppNames(
    nextCounts.keys,
    sortOrder: sortOrder,
    latestModifiedMs: nextLatestModifiedMs,
    latestTs: nextLatestTs,
    collationKeys: nextCollationKeys,
  );

  return IndexedAlbumData(
    all: List<Shot>.unmodifiable(nextAll),
    trash: List<Shot>.unmodifiable(trashItems),
    appCounts: {for (final a in nextApps) a: nextCounts[a]!},
    apps: nextApps,
    packagesByApp: nextPackagesByApp,
    shotsByApp: nextShotsByApp,
    appLatestModifiedMs: Map<String, int>.unmodifiable(nextLatestModifiedMs),
    appLatestTs: Map<String, int>.unmodifiable(nextLatestTs),
    appCollationKeys: Map<String, AppCollationKey>.unmodifiable(
      nextCollationKeys,
    ),
    layoutByApp: nextLayoutByApp,
  );
}

List<String> orderedPackagesFor(List<Shot> shots) {
  final counts = <String, int>{};
  for (final s in shots) {
    final pkg = s.packageName;
    if (pkg != null && pkg.isNotEmpty) {
      counts[pkg] = (counts[pkg] ?? 0) + 1;
    }
  }
  if (counts.isEmpty) return const [];
  final pkgs = counts.keys.toList()
    ..sort((a, b) {
      final diff = counts[b]! - counts[a]!;
      return diff != 0 ? diff : a.compareTo(b);
    });
  return List<String>.unmodifiable(pkgs);
}

String sigFromShots(List<Shot> shots) {
  final entries = <String>[
    for (final s in shots) '${s.name}:${s.fileSize}:${s.fileMtimeMs}',
  ]..sort();
  return entries.join('|');
}

List<String> unknownPackagesFromPaths(Iterable<String> paths) {
  final unknown = <String>{};
  for (final filePath in paths) {
    final name = basename(filePath);
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final pkg = ShotCatalog.extractPackageNameFromBase(base);
    if (pkg != null && !ShotCatalog.knownAppNames.containsKey(pkg)) {
      unknown.add(pkg);
    }
  }
  return unknown.toList(growable: false);
}

Shot? shotFromFile(
  File file,
  String dirPath,
  Map<String, String> labelCache,
) {
  try {
    if (!file.existsSync()) return null;
    final name = basename(file.path);
    final stat = file.statSync();
    final mtimeMs = stat.modified.millisecondsSinceEpoch;
    final dot = name.lastIndexOf('.');
    final base = dot > 0 ? name.substring(0, dot) : name;
    final pkg = ShotCatalog.extractPackageNameFromBase(base);
    final parsed = ShotCatalog.parseTimestampAndDay(base, mtimeMs);
    final app = pkg == null
        ? '其他图片'
        : ShotCatalog.resolveAppLabel(pkg, (p) {
            final cached = labelCache[p];
            return (cached != null && cached.isNotEmpty) ? cached : null;
          });
    return Shot(
      name: name,
      app: app,
      day: parsed.day,
      dateText: parsed.day,
      ts: parsed.ts,
      dirPath: dirPath,
      packageName: pkg,
      fileSize: stat.size,
      fileMtimeMs: mtimeMs,
    );
  } catch (_) {
    return null;
  }
}
