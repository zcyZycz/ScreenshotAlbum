import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'album_index.dart';
import 'album_snapshot.dart';
import 'app_search.dart';
import 'app_sort.dart';
import 'path_utils.dart';
import 'platform_bridge.dart';
import 'shot.dart';
import 'shot_catalog.dart';
import 'shot_grid_model.dart';
import 'trash_store.dart';

class AlbumController extends ChangeNotifier {
  AlbumController({
    required PlatformBridge platform,
    Directory? initialSourceDir,
    TrashStore? initialTrashStore,
    StartupBootstrap? initialBootstrap,
    AlbumSnapshot? initialSnapshot,
    AppSortOrder? initialSortOrder,
    String? snapshotPath,
    String? prefsPath,
    void Function(List<String> paths, {bool removed})? onImagesInvalidated,
    bool isolateMutations = true,
  }) : _platform = platform,
       _sourceDir = initialSourceDir ?? Directory('/sdcard/DCIM/Screenshots'),
       _trashStore =
           initialTrashStore ??
           TrashStore(Directory('/sdcard/Download/截图相册/回收站')),
       _snapshotPath = snapshotPath,
       _prefsPath = prefsPath,
       _sortOrder = initialSortOrder ?? AppSortOrder.modifiedTime,
       _hasExplicitSortOrder = initialSortOrder != null,
       _onImagesInvalidated = onImagesInvalidated,
       _isolateMutations = isolateMutations {
    if (initialBootstrap != null) {
      _applyBootstrap(
        initialBootstrap,
        preserveSourceDir: initialSourceDir != null,
        preserveTrashStore: initialTrashStore != null,
      );
    }
    if (!_hasExplicitSortOrder && _prefsPath != null) {
      _sortOrder = AlbumPrefsStore.readSync(_prefsPath!);
    }
    if (initialSnapshot != null && (_hasPermission || initialBootstrap == null)) {
      _hydrateFromSnapshot(initialSnapshot);
    }
  }

  final PlatformBridge _platform;
  final void Function(List<String> paths, {bool removed})? _onImagesInvalidated;
  final bool _isolateMutations;

  Directory? _externalRoot;
  Directory _sourceDir;
  TrashStore _trashStore;
  String? _snapshotPath;
  String? _prefsPath;
  AppSortOrder _sortOrder;
  bool _hasExplicitSortOrder;
  bool _prefsDirty = false;
  int _prefsWriteSeq = 0;
  IndexedAlbumData _data = IndexedAlbumData.empty;

  bool _hasPermission = false;
  bool _loaded = false;
  bool _scanning = false;
  bool _sourceDirLocked = false;
  bool _hydratedFromSnapshot = false;
  int _revision = 0;
  String _lastSourceSignature = '';
  String _lastTrashSignature = '';
  Map<String, String> _lastSourceMeta = const {};
  String? _watchedDirPath;
  final Map<String, String> _labelCache = {};
  int _trashSeq = 0;

  AppSearchIndex _searchIndex = AppSearchIndex.empty;
  int _searchIndexRevision = -1;
  int _searchIndexSeq = 0;
  bool _searchIndexBuilding = false;

  bool _snapshotWriteInFlight = false;
  bool _snapshotDirty = false;
  AlbumSnapshot? _pendingSnapshot;
  int _snapshotWriteSeq = 0;

  StreamSubscription<String>? _mediaSub;
  Timer? _debounceTimer;
  Timer? _snapshotSaveTimer;
  DateTime? _ownMediaChangeUntil;
  Future<void>? _inFlight;
  bool _disposed = false;

  Directory get sourceDir => _sourceDir;
  TrashStore get trashStore => _trashStore;
  UnmodifiableListView<Shot> get all => UnmodifiableListView(_data.all);
  UnmodifiableListView<Shot> get trash => UnmodifiableListView(_data.trash);
  UnmodifiableMapView<String, int> get appCounts =>
      UnmodifiableMapView(_data.appCounts);
  UnmodifiableListView<String> get apps => UnmodifiableListView(_data.apps);
  GridLayoutData get allLayout => _data.allLayout;
  GridLayoutData get trashLayout => _data.trashLayout;
  int get trashCount => _data.trash.length;
  bool get hasPermission => _hasPermission;
  bool get loaded => _loaded;
  bool get scanning => _scanning;
  bool get hydratedFromSnapshot => _hydratedFromSnapshot;
  int get revision => _revision;
  AppSortOrder get sortOrder => _sortOrder;

  void setSortOrder(AppSortOrder order) {
    if (_disposed) return;
    _hasExplicitSortOrder = true;
    final changed = _sortOrder != order;
    if (!changed && !_prefsDirty) return;
    _sortOrder = order;
    if (changed && _data.apps.length > 1) {
      _data = reorderIndexedApps(_data, order);
    }
    final prefsPath = _prefsPath;
    if (prefsPath != null) {
      _prefsDirty = false;
      AlbumPrefsStore.writeAtomicSync(
        prefsPath,
        order,
        seq: ++_prefsWriteSeq,
      );
    } else {
      _prefsDirty = true;
    }
    if (changed) {
      _notify();
    }
  }

  void _applyBootstrap(
    StartupBootstrap bootstrap, {
    bool preserveSourceDir = false,
    bool preserveTrashStore = false,
  }) {
    _externalRoot = Directory(bootstrap.externalStoragePath);
    if (!preserveSourceDir) {
      _sourceDir = joinSubdir(_externalRoot!, 'DCIM/Screenshots');
    }
    if (!preserveTrashStore) {
      _trashStore = TrashStore(TrashStore.defaultDirFor(_externalRoot!));
    }
    _hasPermission = bootstrap.hasStoragePermission;
    if (_snapshotPath == null && bootstrap.cacheDirPath.isNotEmpty) {
      _snapshotPath = AlbumSnapshotStore.defaultPathFor(bootstrap.cacheDirPath);
    }
    if (_prefsPath == null && bootstrap.prefsDirPath.isNotEmpty) {
      _prefsPath = AlbumPrefsStore.defaultPathFor(bootstrap.prefsDirPath);
    }
    if (_prefsDirty && _prefsPath != null) {
      _prefsDirty = false;
      AlbumPrefsStore.writeAtomicSync(
        _prefsPath!,
        _sortOrder,
        seq: ++_prefsWriteSeq,
      );
    }
  }

  void _hydrateFromSnapshot(AlbumSnapshot snapshot) {
    _sourceDir = Directory(snapshot.sourceDirPath);
    _sourceDirLocked = snapshot.all.isNotEmpty;
    _data = buildIndexedFromShots(
      snapshot.all,
      snapshot.trash,
      sortOrder: _sortOrder,
    );
    _revision++;
    _lastSourceSignature = snapshot.sourceSig;
    _lastTrashSignature = snapshot.trashSig;
    _lastSourceMeta = {
      for (final s in snapshot.all)
        s.file.path: '${s.fileSize}:${s.fileMtimeMs}',
    };
    _labelCache.addAll(snapshot.labels);
    _loaded = true;
    _hydratedFromSnapshot = true;
  }

  List<AppSearchMatch> searchApps(String query) {
    final index = _ensureSearchIndex();
    return index.search(query, appOrder: _data.appOrderIndex);
  }

  void warmSearchIndex() {
    if (_disposed ||
        !_isolateMutations ||
        !_loaded ||
        _data.apps.isEmpty ||
        _searchIndexRevision == _revision ||
        _searchIndexBuilding) {
      return;
    }
    final rev = _revision;
    final apps = List<String>.from(_data.apps);
    final counts = Map<String, int>.from(_data.appCounts);
    final packages = <String, List<String>>{
      for (final app in apps) app: List<String>.from(packagesForApp(app)),
    };
    final seq = ++_searchIndexSeq;
    _searchIndexBuilding = true;
    unawaited(
      _runStaticIsolate(_buildSearchIndexRecord, (apps, counts, packages))
          .then((built) {
            if (_disposed || seq != _searchIndexSeq || rev != _revision) {
              return;
            }
            _searchIndex = built;
            _searchIndexRevision = rev;
          })
          .catchError((_) {})
          .whenComplete(() {
            if (seq == _searchIndexSeq) {
              _searchIndexBuilding = false;
            }
          }),
    );
  }

  AppSearchIndex _ensureSearchIndex() {
    if (_searchIndexRevision == _revision) return _searchIndex;
    _searchIndexSeq++;
    _searchIndexBuilding = false;
    final apps = _data.apps;
    final built = AppSearchIndex.build(
      apps: apps,
      appCounts: _data.appCounts,
      packagesByApp: {for (final app in apps) app: packagesForApp(app)},
    );
    _searchIndex = built;
    _searchIndexRevision = _revision;
    return built;
  }

  static AppSearchIndex _buildSearchIndexRecord(
    (List<String>, Map<String, int>, Map<String, List<String>>) args,
  ) => AppSearchIndex.build(
    apps: args.$1,
    appCounts: args.$2,
    packagesByApp: args.$3,
  );

  List<Shot> shotsForApp(String? appName) {
    if (appName == null) return _data.all;
    return _data.shotsByApp[appName] ?? const [];
  }

  List<Shot> filteredShots({String? appName, DateRangeFilter? dateFilter}) {
    final base = shotsForApp(appName);
    if (dateFilter == null) return base;
    return [
      for (final s in base)
        if (dateFilter.matches(s.day)) s,
    ];
  }

  GridLayoutData layoutForApp(String? appName) => _data.layoutForApp(appName);

  List<String> availableDaysForApp(String? appName) =>
      _data.availableDaysForApp(appName);

  List<String> packagesForApp(String appName) =>
      _data.packagesByApp[appName] ?? const [];

  int latestModifiedMsForApp(String appName) =>
      _data.appLatestModifiedMs[appName] ?? _data.appLatestTs[appName] ?? 0;

  AppCollationKey collationKeyForApp(String appName) =>
      _data.appCollationKeys[appName] ?? buildAppCollationKey(appName);

  Future<R> _runIo<A, R>(R Function(A) fn, A arg) =>
      _isolateMutations ? _runStaticIsolate(fn, arg) : Future<R>.value(fn(arg));

  static Future<R> _runStaticIsolate<A, R>(R Function(A) fn, A arg) =>
      Isolate.run(() => fn(arg));

  Future<void> initialize() {
    return _enqueue(() async {
      try {
        if (_externalRoot == null) {
          final bootstrap = await _platform.bootstrapStartup(iconSizePx: 0);
          if (_disposed) return;
          if (bootstrap != null) {
            _applyBootstrap(
              bootstrap,
              preserveSourceDir: _hydratedFromSnapshot,
            );
            if (!_hasExplicitSortOrder && _prefsPath != null) {
              final savedSort = AlbumPrefsStore.readSync(_prefsPath!);
              if (savedSort != _sortOrder) {
                _sortOrder = savedSort;
                if (_data.apps.length > 1) {
                  _data = reorderIndexedApps(_data, _sortOrder);
                  _notify();
                }
              }
            }
          } else {
            final rootPath = await _platform.getExternalStoragePath();
            if (_disposed) return;
            final hasPerm = await _platform.hasStoragePermission();
            if (_disposed) return;
            _applyBootstrap(
              StartupBootstrap(
                externalStoragePath: rootPath,
                cacheDirPath: '',
                hasStoragePermission: hasPerm,
              ),
              preserveSourceDir: _hydratedFromSnapshot,
            );
          }
        }
        _mediaSub ??= _platform.mediaChanges.listen(
          (_) => scheduleReactiveSync(),
        );
        if (_hasPermission) {
          if (!_loaded && _snapshotPath != null) {
            final cached = AlbumSnapshotStore.readSync(_snapshotPath!);
            if (cached != null && !_disposed) {
              _hydrateFromSnapshot(cached);
              _notify();
            }
          }
          await _scanLocked(force: !_loaded);
        } else {
          _loaded = true;
          _notify();
        }
      } catch (_) {
        if (!_disposed) {
          _loaded = true;
          _notify();
        }
      }
    });
  }

  Future<bool> requestPermission() {
    return _enqueue(() async {
      final grantedNow = await _platform.requestStoragePermission();
      if (_disposed) return false;
      final checked = grantedNow || await _platform.hasStoragePermission();
      if (_disposed) return false;
      _hasPermission = checked;
      if (checked) {
        await _scanLocked(force: true);
      } else {
        _notify();
      }
      return checked;
    }, fallback: false);
  }

  void _markOwnMediaChange() {
    _ownMediaChangeUntil = DateTime.now().add(
      const Duration(milliseconds: 1500),
    );
    _debounceTimer?.cancel();
  }

  void scheduleReactiveSync() {
    if (_disposed) return;
    _debounceTimer?.cancel();
    var delay = const Duration(milliseconds: 300);
    final until = _ownMediaChangeUntil;
    if (until != null) {
      final remaining = until.difference(DateTime.now());
      if (remaining > Duration.zero) {
        delay = remaining + const Duration(milliseconds: 300);
      } else {
        _ownMediaChangeUntil = null;
      }
    }
    _debounceTimer = Timer(delay, () {
      unawaited(syncIfChanged().catchError((_) {}));
    });
  }

  Future<void> handleAppResumed() {
    return _enqueue(() async {
      final hadPerm = _hasPermission;
      _hasPermission = await _platform.hasStoragePermission();
      if (_disposed) return;
      if (!_hasPermission) {
        if (hadPerm != _hasPermission) _notify();
        return;
      }
      await _scanLocked(force: !hadPerm || !_loaded);
    });
  }

  Future<void> syncIfChanged() => _enqueue(() => _scanLocked(force: false));

  Future<void> refresh() => _enqueue(() => _scanLocked(force: true));

  Future<Set<String>> moveToTrash(Iterable<String> names) {
    return _enqueue(() async {
      final nameList = names.toList(growable: false);
      if (nameList.isEmpty) return <String>{};
      _markOwnMediaChange();
      final srcPath = _sourceDir.path;
      final trashPath = _trashStore.dir.path;
      final stamp =
          '${DateTime.now().millisecondsSinceEpoch}s${_trashSeq++}';
      final existingAll = _data.all;
      final res = await _runIo(
        _moveToTrashRecord,
        (srcPath, trashPath, nameList, stamp, existingAll, _sortOrder),
      );
      if (_disposed || res.moved.isEmpty || res.indexed == null) {
        return res.moved;
      }
      final movedPaths = [
        for (final name in res.moved) joinPath(srcPath, name),
      ];
      _onImagesInvalidated?.call(movedPaths, removed: true);
      _data = reorderIndexedApps(res.indexed!, _sortOrder);
      _revision++;
      final nextMeta = Map<String, String>.of(_lastSourceMeta);
      for (final p in movedPaths) {
        nextMeta.remove(p);
      }
      _lastSourceMeta = nextMeta;
      _lastSourceSignature = res.sourceSig;
      _lastTrashSignature = res.trashSig;
      _scheduleSnapshotSave();
      _notify();
      _markOwnMediaChange();
      await _platform.notifyMediaChanged(movedPaths);
      return res.moved;
    }, fallback: <String>{});
  }

  Future<bool> moveSingleToTrash(Shot shot) async {
    final trashName = await moveSingleToTrashWithKey(shot);
    return trashName != null;
  }

  Future<String?> moveSingleToTrashWithKey(Shot shot) {
    return _enqueue<String?>(() async {
      _markOwnMediaChange();
      final srcPath = _sourceDir.path;
      final trashPath = _trashStore.dir.path;
      final stamp =
          '${DateTime.now().millisecondsSinceEpoch}s${_trashSeq++}';
      final op = await _runIo(
        _moveSingleRecord,
        (srcPath, trashPath, shot.name, stamp),
      );
      if (_disposed || !op.ok) return null;

      final trashName = '$stamp-${shot.name}';
      final movedPath = joinPath(srcPath, shot.name);
      _onImagesInvalidated?.call([movedPath], removed: true);

      _data = applySingleRemoval(
        _data,
        shot,
        op.trash,
        sortOrder: _sortOrder,
      );
      _revision++;
      final nextMeta = Map<String, String>.of(_lastSourceMeta)..remove(movedPath);
      _lastSourceMeta = nextMeta;
      _lastSourceSignature = sigFromShots(_data.all);
      _lastTrashSignature = sigFromShots(_data.trash);
      _scheduleSnapshotSave();
      _notify();
      _markOwnMediaChange();
      await _platform.notifyMediaChanged([movedPath]);
      return trashName;
    }, fallback: null);
  }

  Future<bool> restoreSingleFromTrash(String trashName) {
    return _enqueue<bool>(() async {
      final restored = await _restoreBatchLocked([trashName]);
      return restored.contains(trashName);
    }, fallback: false);
  }

  Future<Set<String>> restoreFromTrash(Iterable<String> trashNames) {
    return _enqueue<Set<String>>(
      () => _restoreBatchLocked(trashNames.toList(growable: false)),
      fallback: <String>{},
    );
  }

  Future<Set<String>> _restoreBatchLocked(List<String> nameList) async {
    if (nameList.isEmpty) return <String>{};
    _markOwnMediaChange();
    final srcPath = _sourceDir.path;
    final trashPath = _trashStore.dir.path;
    final restoreRes = await _runIo(
      _restoreStep1Record,
      (srcPath, trashPath, nameList),
    );
    final restoredKeys = restoreRes.restored.keys.toSet();
    if (_disposed || restoredKeys.isEmpty) return restoredKeys;
    final restoredPaths = restoreRes.restored.values.toList(growable: false);
    _onImagesInvalidated?.call([
      ...restoredPaths,
      for (final name in restoredKeys) joinPath(trashPath, name),
    ]);
    final missing = restoreRes.unknown
        .where((pkg) => !_labelCache.containsKey(pkg))
        .toList(growable: false);
    if (missing.isNotEmpty) {
      final resolved = await _platform.resolveAppLabels(missing);
      if (_disposed) return restoredKeys;
      for (final pkg in missing) {
        _labelCache[pkg] = resolved[pkg] ?? '';
      }
    }
    if (restoredKeys.length == 1 && _loaded) {
      final restoredPath = restoredPaths.first;
      final trashItems = await _runIo(_listTrashPath, trashPath);
      if (_disposed) return restoredKeys;
      final restoredShot = shotFromFile(
        File(restoredPath),
        _sourceDir.path,
        _labelCache,
      );
      if (restoredShot != null) {
        _data = applySingleInsertion(
          _data,
          restoredShot,
          trashItems,
          sortOrder: _sortOrder,
        );
        _revision++;
        final nextMeta = Map<String, String>.of(_lastSourceMeta);
        nextMeta[restoredPath] =
            '${restoredShot.fileSize}:${restoredShot.fileMtimeMs}';
        _lastSourceMeta = nextMeta;
        _lastSourceSignature = sigFromShots(_data.all);
        _lastTrashSignature = sigFromShots(_data.trash);
        _scheduleSnapshotSave();
        _notify();
        _markOwnMediaChange();
        await _platform.notifyMediaChanged(restoredPaths);
        return restoredKeys;
      }
    }
    final labelsCopy = Map<String, String>.from(_labelCache);
    final res = await _runIo(
      _rescanIndexedRecord,
      (srcPath, trashPath, labelsCopy, _sortOrder),
    );
    if (_disposed) return restoredKeys;
    _data = reorderIndexedApps(res.indexed, _sortOrder);
    _revision++;
    _lastSourceMeta = res.sourceMeta;
    _lastSourceSignature = res.sourceSig;
    _lastTrashSignature = res.trashSig;
    _scheduleSnapshotSave();
    _notify();
    _markOwnMediaChange();
    await _platform.notifyMediaChanged(restoredPaths);
    return restoredKeys;
  }

  Future<Set<String>> restoreAllFromTrash() =>
      restoreFromTrash([for (final shot in _data.trash) shot.name]);

  Future<Set<String>> purgeFromTrash(Iterable<String> trashNames) {
    return _enqueue(() async {
      final nameList = trashNames.toList(growable: false);
      if (nameList.isEmpty) return <String>{};
      _markOwnMediaChange();
      final trashPath = _trashStore.dir.path;
      final res = await _runIo(_purgeRecord, (trashPath, nameList));
      if (_disposed) return res.deleted;
      if (res.deleted.isNotEmpty) {
        _onImagesInvalidated?.call([
          for (final name in res.deleted) joinPath(trashPath, name),
        ], removed: true);
        _applyTrashUpdate(res.trash, res.trashSig);
        _scheduleSnapshotSave();
        _notify();
        _markOwnMediaChange();
      }
      return res.deleted;
    }, fallback: <String>{});
  }

  Future<int> purgeAllTrash() {
    return _enqueue(() async {
      _markOwnMediaChange();
      final prevPaths = [for (final shot in _data.trash) shot.file.path];
      final trashPath = _trashStore.dir.path;
      final res = await _runIo(_purgeAllSync, trashPath);
      if (_disposed) return res.deleted;
      if (res.deleted > 0) {
        _onImagesInvalidated?.call(prevPaths, removed: true);
        _applyTrashUpdate(res.trash, res.trashSig);
        _scheduleSnapshotSave();
        _notify();
        _markOwnMediaChange();
      }
      return res.deleted;
    }, fallback: 0);
  }

  void _applyTrashUpdate(List<Shot> trashItems, String trashSig) {
    _data = IndexedAlbumData(
      all: _data.all,
      trash: List<Shot>.unmodifiable(trashItems),
      appCounts: _data.appCounts,
      apps: _data.apps,
      packagesByApp: _data.packagesByApp,
      shotsByApp: _data.shotsByApp,
      appLatestModifiedMs: _data.appLatestModifiedMs,
      appLatestTs: _data.appLatestTs,
      appCollationKeys: _data.appCollationKeys,
      allLayout: _data.peekAllLayout(),
      layoutByApp: _data.copyAllCachedLayouts(),
    );
    _lastTrashSignature = trashSig;
  }

  Future<bool> openEditor(Shot shot) => _platform.openEditor(shot.file.path);

  Future<void> _scanLocked({required bool force}) async {
    if (!_hasPermission || _disposed) return;
    final allowSwitchDir = !_sourceDirLocked || !_sourceDir.existsSync();
    final curSrc = _sourceDir.path;
    final curTrash = _trashStore.dir.path;
    final rootPath = allowSwitchDir ? _externalRoot?.path : null;
    final scan = await _runIo(
      _singlePassScanRecord,
      (curSrc, curTrash, rootPath),
    );
    if (_disposed) return;
    final dirChanged = scan.pickedPath != _sourceDir.path;
    if (dirChanged) {
      _sourceDir = Directory(scan.pickedPath);
      force = true;
    }
    if (scan.hasScreenshots) {
      _sourceDirLocked = true;
    }
    if (_watchedDirPath != _sourceDir.path) {
      await _platform.setWatchDir(_sourceDir.path);
      if (_disposed) return;
      _watchedDirPath = _sourceDir.path;
    }
    if (!force &&
        _loaded &&
        scan.sourceSig == _lastSourceSignature &&
        scan.trashSig == _lastTrashSignature) {
      return;
    }

    _scanning = true;
    try {
      final missing = scan.unknownPackages
          .where((pkg) => !_labelCache.containsKey(pkg))
          .toList(growable: false);
      if (!_loaded && missing.isNotEmpty) {
        final quickLabels = Map<String, String>.from(_labelCache);
        final phase1 = await _runIo(
          _buildIndexedRecord,
          (scan.pickedPath, scan.rawSource, scan.trash, quickLabels, _sortOrder),
        );
        if (_disposed) return;
        _data = reorderIndexedApps(phase1, _sortOrder);
        _revision++;
        _loaded = true;
        _notify();
      }
      if (missing.isNotEmpty) {
        final resolved = await _platform.resolveAppLabels(missing);
        if (_disposed) return;
        for (final pkg in missing) {
          _labelCache[pkg] = resolved[pkg] ?? '';
        }
      }
      final labelsCopy = Map<String, String>.from(_labelCache);
      final indexed = await _runIo(
        _buildIndexedRecord,
        (scan.pickedPath, scan.rawSource, scan.trash, labelsCopy, _sortOrder),
      );
      if (_disposed) return;
      _notifyChangedFiles(_lastSourceMeta, scan.sourceMeta);
      _data = reorderIndexedApps(indexed, _sortOrder);
      _revision++;
      _lastSourceMeta = scan.sourceMeta;
      _lastSourceSignature = scan.sourceSig;
      _lastTrashSignature = scan.trashSig;
      _loaded = true;
      _persistSnapshotNow();
    } finally {
      _scanning = false;
      _notify();
    }
  }

  AlbumSnapshot _currentSnapshot() => AlbumSnapshot(
    sourceDirPath: _sourceDir.path,
    trashDirPath: _trashStore.dir.path,
    sourceSig: _lastSourceSignature,
    trashSig: _lastTrashSignature,
    labels: Map<String, String>.from(_labelCache),
    all: _data.all,
    trash: _data.trash,
  );

  void _scheduleSnapshotSave() {
    final path = _snapshotPath;
    if (path == null || _disposed || !_loaded) return;
    _snapshotDirty = true;
    if (!_isolateMutations) {
      _persistSnapshotNow();
      return;
    }
    _snapshotSaveTimer?.cancel();
    _snapshotSaveTimer = Timer(const Duration(milliseconds: 200), () {
      _snapshotSaveTimer = null;
      _persistSnapshotNow();
    });
  }

  void _persistSnapshotNow() {
    final path = _snapshotPath;
    if (path == null || _disposed || !_loaded) return;
    _snapshotSaveTimer?.cancel();
    _snapshotSaveTimer = null;
    _snapshotDirty = false;
    final snapshot = _currentSnapshot();
    if (!_isolateMutations) {
      AlbumSnapshotStore.writeAtomicSync(
        path,
        snapshot,
        seq: ++_snapshotWriteSeq,
      );
      return;
    }
    _pendingSnapshot = snapshot;
    if (!_snapshotWriteInFlight) {
      unawaited(_drainSnapshotWrites(path));
    }
  }

  Future<void> _drainSnapshotWrites(String path) async {
    _snapshotWriteInFlight = true;
    try {
      while (_pendingSnapshot != null) {
        final next = _pendingSnapshot!;
        _pendingSnapshot = null;
        final seq = ++_snapshotWriteSeq;
        await _runStaticIsolate(_writeSnapshotRecord, (path, next, seq))
            .catchError((_) => false);
      }
    } finally {
      _snapshotWriteInFlight = false;
      if (_pendingSnapshot != null && !_disposed) {
        unawaited(_drainSnapshotWrites(path));
      }
    }
  }

  static bool _writeSnapshotRecord(
    (String path, AlbumSnapshot snapshot, int seq) args,
  ) => AlbumSnapshotStore.writeAtomicSync(args.$1, args.$2, seq: args.$3);

  void _notifyChangedFiles(
    Map<String, String> previous,
    Map<String, String> next,
  ) {
    final callback = _onImagesInvalidated;
    if (callback == null || previous.isEmpty) return;
    final invalidated = <String>[];
    for (final entry in next.entries) {
      final oldMeta = previous[entry.key];
      if (oldMeta != null && oldMeta != entry.value) {
        invalidated.add(entry.key);
      }
    }
    if (invalidated.isNotEmpty) {
      callback(invalidated);
    }
  }

  static SinglePassScanResult _singlePassScanRecord(
    (String src, String trash, String? root) args,
  ) => singlePassScanWithFallback(args.$1, args.$2, args.$3);

  static IndexedAlbumData _buildIndexedRecord(
    (
      String dirPath,
      List<RawScanEntry> rawSource,
      List<Shot> trash,
      Map<String, String> labelsCopy,
      AppSortOrder sortOrder,
    ) args,
  ) => buildIndexedFromRaw(
    args.$1,
    args.$2,
    args.$3,
    args.$4,
    sortOrder: args.$5,
  );

  static List<Shot> _listTrashPath(String trashPath) =>
      TrashStore(Directory(trashPath)).list();

  static ({bool ok, List<Shot> trash}) _moveSingleRecord(
    (String srcPath, String trashPath, String fileName, String stamp) args,
  ) {
    final store = TrashStore(Directory(args.$2));
    final ok = store.moveToTrash(File(joinPath(args.$1, args.$3)), args.$4);
    if (!ok) return (ok: false, trash: const <Shot>[]);
    return (ok: true, trash: store.list());
  }

  static ({
    Set<String> moved,
    IndexedAlbumData? indexed,
    String sourceSig,
    String trashSig,
  })
  _moveToTrashRecord(
    (
      String srcPath,
      String trashPath,
      List<String> nameList,
      String stamp,
      List<Shot> existingAll,
      AppSortOrder sortOrder,
    ) args,
  ) {
    final store = TrashStore(Directory(args.$2));
    final srcDir = Directory(args.$1);
    final moved = store.moveAllToTrash(srcDir, args.$3, args.$4);
    if (moved.isEmpty) {
      return (
        moved: moved,
        indexed: null,
        sourceSig: '',
        trashSig: '',
      );
    }
    final remaining = args.$5
        .where((s) => !moved.contains(s.name))
        .toList(growable: false);
    final trashItems = store.list();
    return (
      moved: moved,
      indexed: buildIndexedFromShots(
        remaining,
        trashItems,
        sortOrder: args.$6,
      ),
      sourceSig: sigFromShots(remaining),
      trashSig: sigFromShots(trashItems),
    );
  }

  static ({Map<String, String> restored, List<String> unknown})
  _restoreStep1Record(
    (String srcPath, String trashPath, List<String> nameList) args,
  ) {
    final store = TrashStore(Directory(args.$2));
    final restored = store.restoreWithPaths(Directory(args.$1), args.$3);
    if (restored.isEmpty) {
      return (restored: restored, unknown: const <String>[]);
    }
    return (
      restored: restored,
      unknown: unknownPackagesFromPaths(restored.values),
    );
  }

  static ({
    IndexedAlbumData indexed,
    Map<String, String> sourceMeta,
    String sourceSig,
    String trashSig,
  })
  _rescanIndexedRecord(
    (
      String srcPath,
      String trashPath,
      Map<String, String> labelsCopy,
      AppSortOrder sortOrder,
    ) args,
  ) {
    final srcDir = Directory(args.$1);
    final store = TrashStore(Directory(args.$2));
    final scan = scanSinglePass(srcDir, store.dir);
    final indexed = buildIndexedFromRaw(
      srcDir.path,
      scan.rawSource,
      scan.trash,
      args.$3,
      sortOrder: args.$4,
    );
    return (
      indexed: indexed,
      sourceMeta: scan.sourceMeta,
      sourceSig: scan.sourceSig,
      trashSig: scan.trashSig,
    );
  }

  static ({Set<String> deleted, List<Shot> trash, String trashSig})
  _purgeRecord((String trashPath, List<String> nameList) args) {
    final store = TrashStore(Directory(args.$1));
    final deleted = store.purge(args.$2);
    if (deleted.isEmpty) {
      return (deleted: deleted, trash: const <Shot>[], trashSig: '');
    }
    final trashItems = store.list();
    return (
      deleted: deleted,
      trash: trashItems,
      trashSig: sigFromShots(trashItems),
    );
  }

  static ({int deleted, List<Shot> trash, String trashSig}) _purgeAllSync(
    String trashPath,
  ) {
    final store = TrashStore(Directory(trashPath));
    final deleted = store.purgeAll();
    if (deleted <= 0) {
      return (deleted: deleted, trash: const <Shot>[], trashSig: '');
    }
    final trashItems = store.list();
    return (
      deleted: deleted,
      trash: trashItems,
      trashSig: sigFromShots(trashItems),
    );
  }

  Future<T> _enqueue<T>(Future<T> Function() action, {T? fallback}) async {
    final previous = _inFlight;
    final gate = Completer<void>();
    final next = gate.future;
    _inFlight = next;
    if (previous != null) {
      await previous;
    }
    try {
      if (_disposed) {
        if (fallback != null || null is T) {
          return fallback as T;
        }
        throw StateError('AlbumController disposed');
      }
      return await action();
    } finally {
      if (identical(_inFlight, next)) {
        _inFlight = null;
      }
      gate.complete();
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    final path = _snapshotPath;
    final hasUnflushed =
        _snapshotSaveTimer != null ||
        _snapshotDirty ||
        _pendingSnapshot != null;
    _snapshotSaveTimer?.cancel();
    _snapshotSaveTimer = null;
    _pendingSnapshot = null;
    _snapshotDirty = false;
    if (path != null && _loaded && hasUnflushed) {
      AlbumSnapshotStore.writeAtomicSync(
        path,
        _currentSnapshot(),
        seq: ++_snapshotWriteSeq,
      );
    }
    _disposed = true;
    _debounceTimer?.cancel();
    unawaited(_mediaSub?.cancel());
    _mediaSub = null;
    super.dispose();
  }
}
