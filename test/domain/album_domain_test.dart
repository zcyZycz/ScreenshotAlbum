import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/album_index.dart';
import 'package:screenshot_album/domain/album_snapshot.dart';
import 'package:screenshot_album/domain/app_icon_pipeline.dart';
import 'package:screenshot_album/domain/app_sort.dart';
import 'package:screenshot_album/domain/image_dimensions.dart';
import 'package:screenshot_album/domain/platform_bridge.dart';
import 'package:screenshot_album/domain/shot.dart';
import 'package:screenshot_album/domain/shot_catalog.dart';
import 'package:screenshot_album/domain/thumbnail_pipeline.dart';
import 'package:screenshot_album/domain/trash_store.dart';
import 'package:screenshot_album/domain/shot_grid_model.dart';

class _FakePlatformBridge implements PlatformBridge {
  _FakePlatformBridge({
    required this.externalRoot,
    this.cacheDirPath = '',
    this.permissionGranted = true,
    Map<String, String>? appLabels,
  }) : _appLabels = appLabels ?? const {};

  final String externalRoot;
  final String cacheDirPath;
  final Map<String, String> _appLabels;
  final StreamController<String> _changes = StreamController<String>.broadcast();

  bool permissionGranted;
  String? watchedDir;
  final List<String> notifiedPaths = [];
  int resolveAppLabelCalls = 0;
  int reportFullyDrawnCalls = 0;

  @override
  Future<StartupBootstrap?> bootstrapStartup({int iconSizePx = 96}) async =>
      StartupBootstrap(
        externalStoragePath: externalRoot,
        cacheDirPath: cacheDirPath,
        hasStoragePermission: permissionGranted,
        cachedIcons: Map<String, String>.from(appIconPaths),
      );

  @override
  Future<void> reportFullyDrawn() async {
    reportFullyDrawnCalls++;
  }

  @override
  Future<bool> hasStoragePermission() async => permissionGranted;

  @override
  Future<bool> requestStoragePermission() async => permissionGranted;

  @override
  Future<String> getExternalStoragePath() async => externalRoot;

  @override
  Future<Map<String, String>> resolveAppLabels(List<String> packages) async {
    resolveAppLabelCalls++;
    return {
      for (final pkg in packages)
        if (_appLabels.containsKey(pkg)) pkg: _appLabels[pkg]!,
    };
  }

  final Map<String, String> appIconPaths = {};
  final List<List<String>> appIconRequests = [];

  @override
  Future<String?> getAppIcon(
    List<String> packages, {
    int sizePx = 96,
  }) async {
    appIconRequests.add(packages);
    for (final pkg in packages) {
      final path = appIconPaths[pkg];
      if (path != null) return path;
    }
    return null;
  }

  @override
  Future<bool> openEditor(String path) async => true;

  @override
  Future<void> notifyMediaChanged(List<String> paths) async {
    notifiedPaths.addAll(paths);
  }

  @override
  Future<void> setWatchDir(String path) async {
    watchedDir = path;
  }

  @override
  Future<void> syncSystemBars({required bool isDark}) async {}

  @override
  Stream<String> get mediaChanges => _changes.stream;

  final List<({String path, int priority})> thumbnailCalls = [];
  final List<({int count, int priority})> prewarmBatches = [];
  final List<String> evictedPaths = [];
  Completer<String?>? nextThumbnailCompleter;

  @override
  Future<String?> getThumbnail({
    required String path,
    required int size,
    required int mtimeMs,
    int width = 340,
    int height = 600,
    int priority = 10,
  }) async {
    thumbnailCalls.add((path: path, priority: priority));
    final pending = nextThumbnailCompleter;
    if (pending != null) {
      nextThumbnailCompleter = null;
      return pending.future;
    }
    return '$path.thumb.webp';
  }

  @override
  Future<Map<String, String>> prewarmThumbnails(
    List<Map<String, Object>> items, {
    int priority = 1,
  }) async {
    prewarmBatches.add((count: items.length, priority: priority));
    return {
      for (final item in items)
        item['path'] as String: '${item['path']}.prewarm.webp',
    };
  }

  @override
  Future<void> cancelThumbnails(List<String> paths) async {}

  @override
  Future<void> evictThumbnails(List<String> paths) async {
    evictedPaths.addAll(paths);
  }

  @override
  Future<void> setThumbnailConcurrency(int threads) async {}

  @override
  Future<void> clearThumbnailCache() async {}

  void emitChange([String source = 'fileObserver']) {
    _changes.add(source);
  }

  Future<void> close() => _changes.close();
}

void main() {
  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('album_domain_test_');
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  Directory subDir(Directory parent, String relative) {
    final normalized = relative.replaceAll('/', Platform.pathSeparator);
    return Directory('${parent.path}${Platform.pathSeparator}$normalized');
  }

  File childFile(Directory dir, String name) =>
      File('${dir.path}${Platform.pathSeparator}$name');

  test('app label resolution matches known map, resolver, and fallback', () {
    expect(ShotCatalog.resolveAppLabel('com.tencent.mm', (_) => 'WeChat'), '微信');
    expect(ShotCatalog.resolveAppLabel('tv.danmaku.bili'), 'B站');
    expect(ShotCatalog.resolveAppLabel('com.bilibili.star.bili'), 'B站');
    expect(
      ShotCatalog.resolveAppLabel('com.example.demo', (_) => 'Custom App'),
      'Custom App',
    );
    expect(ShotCatalog.resolveAppLabel('com.example.demo', (_) => ''), 'demo');
    expect(
      ShotCatalog.resolveAppLabel(
        'com.example.demo',
        (_) => throw StateError('boom'),
      ),
      'demo',
    );
    expect(ShotCatalog.resolveAppLabel('plainpkg'), 'plainpkg');
  });

  test('source directory discovery handles known dirs, custom dirs, and webp', () {
    final missing = subDir(tempRoot, 'missing');
    final ext1 = subDir(tempRoot, 'ext1');
    final picShots = subDir(ext1, 'Pictures/Screenshots')..createSync(recursive: true);
    childFile(picShots, 'Screenshot_2026-12-01.webp').createSync();

    expect(ShotCatalog.hasScreenshots(picShots), isTrue);
    expect(ShotCatalog.pickSourceDir(missing, ext1).path, picShots.path);

    final ext2 = subDir(tempRoot, 'ext2');
    final customSub = subDir(ext2, 'DCIM/我的截屏')..createSync(recursive: true);
    childFile(customSub, 'Screenshot_2026-12-01.png').createSync();
    expect(ShotCatalog.pickSourceDir(missing, ext2).path, customSub.path);

    final ext3 = subDir(tempRoot, 'ext3');
    final camera = subDir(ext3, 'DCIM/Camera')..createSync(recursive: true);
    childFile(camera, 'IMG_001.jpg').createSync();
    expect(ShotCatalog.hasScreenshots(camera), isFalse);
    expect(ShotCatalog.pickSourceDir(missing, ext3).path, missing.path);
  });

  test('scanDirectory and hasScreenshots are consistent for webp-only dirs', () {
    final webpOnly = subDir(tempRoot, 'webp-only')..createSync(recursive: true);
    final webpShot = childFile(
      webpOnly,
      'Screenshot_2026-12-02-11-22-33_com.tencent.mm.webp',
    )..createSync();
    childFile(webpOnly, 'notes.txt').createSync();

    expect(ShotCatalog.hasScreenshots(webpOnly), isTrue);
    final shots = ShotCatalog.scanDirectory(webpOnly);
    expect(shots, hasLength(1));
    expect(shots.single.name, 'Screenshot_2026-12-02-11-22-33_com.tencent.mm.webp');
    expect(shots.single.file.path, webpShot.path);
    expect(shots.single.app, '微信');
  });

  test('scanDirectory parses formats, strips edit suffixes, sorts, and counts', () {
    final src = subDir(tempRoot, 'scan')..createSync(recursive: true);
    childFile(src, 'Screenshot_2026-11-28-10-15-30-123_com.tencent.mm.jpg').createSync();
    childFile(src, 'Screenshot_2026-11-29-08-00-00-000_com.miHoYo.Yuanshen_1700000000edit.png')
        .createSync();
    childFile(src, 'IMG_2026-11-27-12-00-00.jpeg').createSync();
    childFile(src, 'Screenshot_2026-11-26-09-00-00_com.tencent.mobileqq.webp')
        .createSync();

    final shots = ShotCatalog.scanDirectory(src);
    expect(shots, hasLength(4));
    expect(
      shots[0].name,
      'Screenshot_2026-11-29-08-00-00-000_com.miHoYo.Yuanshen_1700000000edit.png',
    );
    expect(shots[0].app, '原神');
    expect(shots[0].day, '2026-11-29');
    expect(shots[1].app, '微信');
    expect(shots[2].app, '其他图片');
    expect(shots[3].app, 'QQ');

    final counts = ShotCatalog.countByApp([
      ...shots,
      Shot(
        name: 'extra.jpg',
        app: '微信',
        day: '2026-11-28',
        dateText: '2026-11-28',
        ts: 1,
        dirPath: src.path,
      ),
    ]);
    expect(counts.keys.first, '微信');
    expect(counts['微信'], 2);
  });

  test('closed-interval date filtering, day labels, daysInMonth, and decode size', () {
    final all = <Shot>[
      for (var d = 10; d >= 1; d--)
        for (var k = 0; k < 4; k++)
          Shot(
            name: 's_${d}_$k.jpg',
            app: k.isEven ? '微信' : 'QQ',
            day: '2026-11-${d.toString().padLeft(2, '0')}',
            dateText: '2026-11-${d.toString().padLeft(2, '0')}',
            ts: d * 100 + k,
            dirPath: tempRoot.path,
          ),
    ];

    final filtered = ShotCatalog.groupByDay(
      all,
      appName: '微信',
      filter: const DateRangeFilter(from: '2026-11-02', to: '2026-11-09'),
    );
    expect(filtered, hasLength(8));
    expect(filtered.first.day, '2026-11-09');
    expect(filtered.last.day, '2026-11-02');
    expect(filtered.first.items, hasLength(2));

    expect(ShotCatalog.daysInMonth(2024, 2), 29);
    expect(ShotCatalog.daysInMonth(2025, 2), 28);
    expect(ShotCatalog.formatDayLabel('2026-11-28'), '11月28日 周六');
    expect(
      ShotCatalog.formatScrollbarDateLabel('2026-12-26', referenceYear: 2026),
      '12月26日',
    );
    expect(
      ShotCatalog.formatScrollbarDateLabel('2025-12-26', referenceYear: 2026),
      '2025年12月26日',
    );
    expect(
      ShotCatalog.formatScrollbarDateFromEpochMs(
        DateTime(2026, 7, 5, 14, 30).millisecondsSinceEpoch,
        referenceYear: 2026,
      ),
      '7月5日',
    );
    expect(
      ShotCatalog.formatScrollbarDateFromEpochMs(
        DateTime(2024, 12, 31, 23, 59).millisecondsSinceEpoch,
        referenceYear: 2026,
      ),
      '2024年12月31日',
    );
    expect(ShotCatalog.formatScrollbarDateFromEpochMs(0), '');

    final tall = ShotCatalog.computeDecodeDimensions(
      1080,
      8000,
      maxSide: 4096,
      maxPixels: 1080 * 4096,
    );
    expect(tall.cacheHeight, 4096);
    expect(tall.cacheWidth, 553);
  });

  test('TrashStore round-trip handles .nomedia, _1/_2 restore collisions, and purge', () {
    final src = subDir(tempRoot, 'trash-src')..createSync(recursive: true);
    final trashDir = subDir(tempRoot, 'trash-bin');
    childFile(src, 'a.jpg').createSync();
    childFile(src, 'b.png').createSync();
    childFile(src, 'c.png').createSync();

    final store = TrashStore(trashDir);
    final moved = store.moveAllToTrash(src, ['a.jpg', 'b.png', 'missing.jpg'], 't1');
    expect(moved, {'a.jpg', 'b.png'});
    expect(childFile(trashDir, '.nomedia').existsSync(), isTrue);
    expect(store.count(), 2);

    expect(store.moveToTrash(childFile(src, 'c.png'), 't2'), isTrue);
    expect(store.count(), 3);
    final listed = store.list();
    expect(listed, hasLength(3));
    expect(listed.first.app, '回收站');

    childFile(src, 'a.jpg').createSync();
    childFile(src, 'a_1.jpg').createSync();
    final restored = store.restore(src, ['t1-a.jpg']);
    expect(restored, {'t1-a.jpg'});
    expect(childFile(src, 'a_2.jpg').existsSync(), isTrue);

    expect(store.purge(['t1-b.png']), {'t1-b.png'});
    expect(store.purgeAll(), 1);
    expect(store.count(), 0);
    expect(childFile(trashDir, '.nomedia').existsSync(), isTrue);
  });

  test('AlbumController reactive sync and partial-move failure preservation', () async {
    final ext = subDir(tempRoot, 'ext')..createSync(recursive: true);
    final src = subDir(ext, 'DCIM/Screenshots')..createSync(recursive: true);
    final trashDir = TrashStore.defaultDirFor(ext);

    childFile(src, 'Screenshot_2026-12-01-10-00-00_com.tencent.mm.jpg').createSync();
    childFile(src, 'Screenshot_2026-12-01-09-00-00_com.example.custom.webp').createSync();

    final bridge = _FakePlatformBridge(
      externalRoot: ext.path,
      appLabels: {'com.example.custom': '示例应用'},
    );
    final controller = AlbumController(platform: bridge);
    addTearDown(() async {
      controller.dispose();
      await bridge.close();
    });

    await controller.initialize();
    expect(controller.loaded, isTrue);
    expect(controller.all, hasLength(2));
    expect(controller.appCounts, {'微信': 1, '示例应用': 1});
    expect(bridge.watchedDir, src.path);

    childFile(src, 'Screenshot_2026-12-02-12-00-00_com.tencent.mobileqq.png')
        .createSync();
    bridge.emitChange('fileObserver');
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(controller.all, hasLength(3));
    expect(controller.appCounts['QQ'], 1);

    final blockingDir = Directory(
      '${trashDir.path}${Platform.pathSeparator}block',
    )..createSync(recursive: true);
    expect(blockingDir.existsSync(), isTrue);

    final moved = await controller.moveToTrash([
      'Screenshot_2026-12-01-10-00-00_com.tencent.mm.jpg',
      'nonexistent.jpg',
    ]);
    expect(moved, {'Screenshot_2026-12-01-10-00-00_com.tencent.mm.jpg'});
    expect(controller.all, hasLength(2));
    expect(controller.appCounts.containsKey('微信'), isFalse);
    expect(controller.trashCount, 1);

    final partialSrc = subDir(tempRoot, 'partial-src')..createSync(recursive: true);
    final partialTrash = subDir(tempRoot, 'partial-trash');
    childFile(partialSrc, 'a.jpg').createSync();
    childFile(partialSrc, 'b.jpg').createSync();
    Directory('${partialTrash.path}${Platform.pathSeparator}t1-b.jpg')
        .createSync(recursive: true);

    final partialBridge = _FakePlatformBridge(externalRoot: tempRoot.path);
    final partialController = AlbumController(
      platform: partialBridge,
      initialSourceDir: partialSrc,
      initialTrashStore: TrashStore(partialTrash),
    );
    addTearDown(() async {
      partialController.dispose();
      await partialBridge.close();
    });
    final partialMoved = partialController.trashStore.moveAllToTrash(
      partialSrc,
      ['a.jpg', 'b.jpg'],
      't1',
    );
    expect(partialMoved, {'a.jpg'});
    expect(childFile(partialSrc, 'b.jpg').existsSync(), isTrue);

    final deniedBridge = _FakePlatformBridge(
      externalRoot: ext.path,
      permissionGranted: false,
    );
    final deniedController = AlbumController(platform: deniedBridge);
    addTearDown(() async {
      deniedController.dispose();
      await deniedBridge.close();
    });
    await deniedController.initialize();
    expect(deniedController.hasPermission, isFalse);
    expect(deniedController.all, isEmpty);
    deniedBridge.permissionGranted = true;
    expect(await deniedController.requestPermission(), isTrue);
    expect(deniedController.hasPermission, isTrue);
    expect(deniedController.all, hasLength(2));
  });

  test('regression: collision suffixes, hyphenated stamps, empty-dir lock, and cache invalidation', () async {
    final ext = subDir(tempRoot, 'reg-ext')..createSync(recursive: true);
    final dcim = subDir(ext, 'DCIM/Screenshots')..createSync(recursive: true);
    final pics = subDir(ext, 'Pictures/Screenshots')..createSync(recursive: true);
    childFile(pics, 'Screenshot_2026-10-01-08-00-00_com.tencent.mobileqq.png')
        .createSync();

    const mmName = 'Screenshot_2026-12-01-10-00-00_com.tencent.mm.jpg';
    const editName = 'Screenshot_2026-12-01-10-00-01_com.miHoYo.Yuanshen_1700000000edit.png';
    final mmFile = childFile(dcim, mmName)..createSync();
    childFile(dcim, editName).createSync();

    final invalidated = <String>[];
    final bridge = _FakePlatformBridge(externalRoot: ext.path);
    final controller = AlbumController(
      platform: bridge,
      onImagesInvalidated: (paths, {removed = false}) =>
          invalidated.addAll(paths),
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.close();
    });

    await controller.initialize();
    await controller.moveToTrash([mmName, editName]);
    await controller.syncIfChanged();
    expect(controller.sourceDir.path, dcim.path);

    childFile(dcim, mmName).createSync();
    childFile(dcim, editName).createSync();
    await controller.restoreAllFromTrash();
    final appsByName = {for (final s in controller.all) s.name: s.app};
    expect(
      appsByName['Screenshot_2026-12-01-10-00-00_com.tencent.mm_1.jpg'],
      '微信',
    );
    expect(
      appsByName['Screenshot_2026-12-01-10-00-01_com.miHoYo.Yuanshen_1700000000edit_1.png'],
      '原神',
    );

    mmFile.writeAsBytesSync([1, 2, 3, 4]);
    mmFile.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 10)));
    await controller.syncIfChanged();
    expect(invalidated, contains(mmFile.path));

    final bin = TrashStore(subDir(tempRoot, 'reg-trash'));
    final plain = childFile(dcim, 'my-vacation-shot.jpg')..createSync();
    expect(bin.moveToTrash(plain, '2026-12-01'), isTrue);
    bin.restore(dcim, ['2026-12-01-my-vacation-shot.jpg']);
    expect(childFile(dcim, 'my-vacation-shot.jpg').existsSync(), isTrue);
  });

  test('buildGridRows, Shot file metadata, and 2-phase ThumbnailPipeline', () async {
    final ext = subDir(tempRoot, 'pipe-ext')..createSync(recursive: true);
    final dcim = subDir(ext, 'DCIM/Screenshots')..createSync(recursive: true);
    final trashDir = TrashStore.defaultDirFor(ext)..createSync(recursive: true);

    final f0 = childFile(dcim, 'Screenshot_2026-12-10-10-00-00_com.tencent.mm.png');
    f0.writeAsBytesSync([1, 2, 3]);
    childFile(dcim, 'Screenshot_2026-12-10-09-00-00_com.tencent.mm.png')
        .writeAsBytesSync([1, 2, 3, 4]);
    childFile(dcim, 'Screenshot_2026-12-10-08-00-00_com.tencent.mm.png')
        .writeAsBytesSync([1, 2]);
    childFile(dcim, 'Screenshot_2026-12-09-12-00-00_com.tencent.mm.png')
        .writeAsBytesSync([1]);
    childFile(dcim, 'Screenshot_2026-12-09-11-00-00_com.tencent.mobileqq.png')
        .writeAsBytesSync([1, 2, 3, 4, 5]);
    childFile(trashDir, 't1-Screenshot_2026-12-01-08-00-00_com.tencent.mm.png')
        .writeAsBytesSync([9, 8]);

    final scanned = ShotCatalog.scanDirectory(dcim);
    expect(scanned.first.fileSize, 3);
    expect(scanned.first.fileMtimeMs, greaterThan(0));

    final layout = buildGridRows(scanned);
    expect(layout.totalCount, 5);
    expect(layout.days, ['2026-12-10', '2026-12-09']);
    expect(layout.rows, hasLength(5));
    expect((layout.rows[0] as DayHeaderRow).isFirst, isTrue);
    expect((layout.rows[1] as ShotGridRow).shots, hasLength(3));
    expect((layout.rows[2] as DayHeaderRow).isFirst, isFalse);
    expect((layout.rows[3] as ShotGridRow).startIndex, 3);
    expect((layout.rows[3] as ShotGridRow).shots, hasLength(2));
    expect((layout.rows[4] as GridFooterRow).totalCount, 5);

    final bridge = _FakePlatformBridge(externalRoot: ext.path);
    final controller = AlbumController(platform: bridge);
    addTearDown(() async {
      controller.dispose();
      await bridge.close();
    });
    await controller.initialize();

    final pipeline = ThumbnailPipeline(platform: bridge);
    await pipeline.prewarmHeads(controller);
    expect(bridge.prewarmBatches.first.priority, 2);
    expect(bridge.prewarmBatches.first.count, 5);
    expect(bridge.prewarmBatches[1].priority, 1);
    expect(bridge.prewarmBatches[1].count, 1);

    final l1Hit = pipeline.peekReadyPath(controller.all.first);
    expect(l1Hit, '${f0.path}.prewarm.webp');
    expect(await pipeline.acquire(controller.all.first), l1Hit);
    expect(bridge.thumbnailCalls, isEmpty);

    pipeline.invalidatePaths([f0.path]);
    expect(pipeline.peekReadyPath(controller.all.first), isNull);
    expect(bridge.evictedPaths, contains(f0.path));
    await pipeline.acquire(controller.all.first, priority: 10);
    expect(bridge.thumbnailCalls, [(path: f0.path, priority: 10)]);

    final s1 = controller.all[1];
    pipeline.invalidatePaths([s1.file.path]);
    final staleCompleter = Completer<String?>();
    bridge.nextThumbnailCompleter = staleCompleter;
    final firstFuture = pipeline.acquire(s1, priority: 10);
    pipeline.cancelPending([s1.file.path]);
    final secondFuture = pipeline.acquire(s1, priority: 10);
    expect(identical(firstFuture, secondFuture), isFalse);
    expect(await secondFuture, '${s1.file.path}.thumb.webp');
    staleCompleter.complete(null);
    await firstFuture;
    expect(pipeline.peekReadyPath(s1), '${s1.file.path}.thumb.webp');
  });

  test('ImageDimensions parses PNG, JPEG+EXIF, and WebP headers quickly', () {
    ImageDimensions.clearCache();

    final png = Uint8List(24)
      ..setAll(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
      ..setAll(12, [0x49, 0x48, 0x44, 0x52]);
    ByteData.sublistView(png)
      ..setUint32(16, 1080)
      ..setUint32(20, 2400);
    expect(ImageDimensions.parseBytes(png), const Size(1080, 2400));

    final vp8l = Uint8List(25);
    vp8l.setAll(0, [0x52, 0x49, 0x46, 0x46]);
    vp8l.setAll(8, [0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C]);
    vp8l[20] = 0x2F;
    const packed = ((1080 - 1) & 0x3FFF) | (((8000 - 1) & 0x3FFF) << 14);
    ByteData.sublistView(vp8l).setUint32(21, packed, Endian.little);
    expect(ImageDimensions.parseBytes(vp8l), const Size(1080, 8000));

    final vp8 = Uint8List(30);
    vp8.setAll(0, [0x52, 0x49, 0x46, 0x46]);
    vp8.setAll(8, [0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x20]);
    ByteData.sublistView(vp8)
      ..setUint16(26, 640, Endian.little)
      ..setUint16(28, 480, Endian.little);
    expect(ImageDimensions.parseBytes(vp8), const Size(640, 480));

    final vp8x = Uint8List(30);
    vp8x.setAll(0, [0x52, 0x49, 0x46, 0x46]);
    vp8x.setAll(8, [0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x58]);
    vp8x[24] = (1200 - 1) & 0xFF;
    vp8x[25] = ((1200 - 1) >> 8) & 0xFF;
    vp8x[26] = ((1200 - 1) >> 16) & 0xFF;
    vp8x[27] = (2600 - 1) & 0xFF;
    vp8x[28] = ((2600 - 1) >> 8) & 0xFF;
    vp8x[29] = ((2600 - 1) >> 16) & 0xFF;
    expect(ImageDimensions.parseBytes(vp8x), const Size(1200, 2600));

    final rotatedExifJpeg = BytesBuilder()
      ..add([0xFF, 0xD8])
      ..add([0xFF, 0xE1, 0x00, 0x22])
      ..add([0x45, 0x78, 0x69, 0x66, 0x00, 0x00])
      ..add([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
      ..add([0x01, 0x00, 0x12, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x06, 0x00, 0x00, 0x00])
      ..add([0x00, 0x00, 0x00, 0x00])
      ..add([0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x04, 0x38, 0x09, 0x60, 0x03, 0x01, 0x11, 0x00]);
    expect(ImageDimensions.parseBytes(rotatedExifJpeg.toBytes()), const Size(1080, 2400));
  });

  test('packagesForApp frequency ordering, AppIconPipeline cache, and incremental single move/restore', () async {
    final ext = subDir(tempRoot, 'icon-ext')..createSync(recursive: true);
    final dcim = subDir(ext, 'DCIM/Screenshots')..createSync(recursive: true);

    childFile(dcim, 'Screenshot_2026-12-10-10-00-00_com.bilibili.star.bili.png')
        .createSync();
    childFile(dcim, 'Screenshot_2026-12-10-09-00-00_com.bilibili.star.bili.png')
        .createSync();
    childFile(dcim, 'Screenshot_2026-12-10-08-00-00_tv.danmaku.bili.png')
        .createSync();
    childFile(dcim, 'Screenshot_2026-12-09-08-00-00_com.unknown.app.png')
        .createSync();
    childFile(dcim, 'plain_screenshot.png').createSync();

    final bridge = _FakePlatformBridge(
      externalRoot: ext.path,
      appLabels: {'com.unknown.app': 'B站'},
    )..appIconPaths['tv.danmaku.bili'] = '/cache/bili.webp';

    final controller = AlbumController(
      platform: bridge,
      isolateMutations: false,
    );
    addTearDown(() async {
      controller.dispose();
      await bridge.close();
    });
    await controller.initialize();

    final biliPackages = controller.packagesForApp('B站');
    expect(biliPackages.first, 'com.bilibili.star.bili');
    expect(biliPackages, contains('tv.danmaku.bili'));
    expect(controller.packagesForApp('其他图片'), isEmpty);

    final iconPipeline = AppIconPipeline(platform: bridge);
    expect(
      await iconPipeline.acquire('B站', biliPackages),
      '/cache/bili.webp',
    );
    expect(await iconPipeline.acquire('B站', biliPackages), '/cache/bili.webp');
    expect(bridge.appIconRequests, hasLength(1));

    expect(await iconPipeline.acquire('其他图片', const []), isNull);
    expect(iconPipeline.hasEntry('其他图片'), isTrue);

    final target = controller.all.firstWhere(
      (s) => s.name == 'Screenshot_2026-12-10-10-00-00_com.bilibili.star.bili.png',
    );
    final trashKey = await controller.moveSingleToTrashWithKey(target);
    expect(trashKey, isNotNull);
    expect(controller.all.any((s) => s.name == target.name), isFalse);
    expect(controller.trash.any((s) => s.name == trashKey), isTrue);
    expect(controller.appCounts['B站'], 3);

    childFile(dcim, target.name).writeAsBytesSync([7, 7, 7]);
    expect(await controller.restoreSingleFromTrash(trashKey!), isTrue);
    expect(
      controller.all.any(
        (s) => s.name == 'Screenshot_2026-12-10-10-00-00_com.bilibili.star.bili_1.png',
      ),
      isTrue,
    );
    final isoController = AlbumController(
      platform: bridge,
      isolateMutations: true,
    );
    addTearDown(isoController.dispose);
    await isoController.initialize();
    final isoShot = isoController.all.first;
    final isoKey = await isoController.moveSingleToTrashWithKey(isoShot);
    expect(isoKey, isNotNull);
    expect(isoController.all.any((s) => s.name == isoShot.name), isFalse);
    expect(await isoController.restoreSingleFromTrash(isoKey!), isTrue);
    expect(isoController.all.any((s) => s.name == isoShot.name), isTrue);

    bridge.appIconPaths['com.pkg.a'] = '/cache/a.webp';
    bridge.appIconPaths['com.pkg.b'] = '/cache/b.webp';
    final beforeCount = bridge.appIconRequests.length;
    expect(
      await iconPipeline.acquire('Multi', ['com.pkg.a'], sizePx: 96),
      '/cache/a.webp',
    );
    expect(
      await iconPipeline.acquire('Multi', ['com.pkg.b'], sizePx: 96),
      '/cache/b.webp',
    );
    expect(
      await iconPipeline.acquire('Multi', ['com.pkg.a'], sizePx: 128),
      '/cache/a.webp',
    );
    expect(bridge.appIconRequests.length - beforeCount, 3);
  });

  test('ImageDimensions.parseBytes handles 0xFF fill bytes without mutating UnmodifiableUint8ListView', () {
    final jpeg = BytesBuilder()
      ..add([0xFF, 0xD8])
      ..add([0xFF, 0xFF, 0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x09, 0x60, 0x04, 0x38, 0x03, 0x01, 0x11, 0x00]);
    final raw = Uint8List.fromList(jpeg.toBytes());
    final snapshot = Uint8List.fromList(raw);
    final view = raw.asUnmodifiableView();
    expect(ImageDimensions.parseBytes(view), const Size(1080, 2400));
    expect(ImageDimensions.parseBytes(view), const Size(1080, 2400));
    expect(raw, snapshot);
  });

  test('SWR atomic snapshot hydrates cold start, self-heals corruption, reconciles diffs, and lazily materializes grid layouts', () async {
    final ext = Directory.systemTemp.createTempSync('album_swr_test_');
    final cacheDir = Directory('${ext.path}/cache')..createSync(recursive: true);
    final dcim = Directory('${ext.path}/DCIM/Screenshots')..createSync(recursive: true);
    addTearDown(() {
      if (ext.existsSync()) ext.deleteSync(recursive: true);
    });

    File('${dcim.path}/Screenshot_2026-12-10-10-00-01_com.tencent.mm.png')
        .writeAsBytesSync([1, 2, 3]);
    File('${dcim.path}/Screenshot_2026-12-10-10-00-02_com.custom.alpha.png')
        .writeAsBytesSync([4, 5, 6]);

    final bridge1 = _FakePlatformBridge(
      externalRoot: ext.path,
      cacheDirPath: cacheDir.path,
      appLabels: {'com.custom.alpha': '自定义应用'},
    );
    final first = AlbumController(
      platform: bridge1,
      isolateMutations: false,
    );
    addTearDown(first.dispose);
    await first.initialize();
    expect(first.loaded, isTrue);
    expect(first.apps, containsAll(['微信', '自定义应用']));
    expect(bridge1.resolveAppLabelCalls, 1);

    final snapPath = AlbumSnapshotStore.defaultPathFor(cacheDir.path);
    final saved = AlbumSnapshotStore.readSync(snapPath);
    expect(saved, isNotNull);
    expect(saved!.all.length, 2);
    expect(saved.labels['com.custom.alpha'], '自定义应用');

    final lazyData = buildIndexedFromShots(saved.all, saved.trash);
    expect(lazyData.peekAllLayout(), isNull);
    expect(lazyData.copyAllCachedLayouts(), isEmpty);
    final wechatLayout = lazyData.layoutForApp('微信');
    expect(wechatLayout.rows.length, greaterThan(0));
    expect(lazyData.copyAllCachedLayouts().keys, ['微信']);
    expect(lazyData.peekAllLayout(), isNull);

    final bridge2 = _FakePlatformBridge(
      externalRoot: ext.path,
      cacheDirPath: cacheDir.path,
      appLabels: {'com.custom.alpha': '自定义应用'},
    );
    final bootstrap = await bridge2.bootstrapStartup();
    final warm = AlbumController(
      platform: bridge2,
      initialBootstrap: bootstrap,
      initialSnapshot: saved,
      isolateMutations: false,
    );
    addTearDown(warm.dispose);
    expect(warm.loaded, isTrue);
    expect(warm.hydratedFromSnapshot, isTrue);
    expect(warm.apps, containsAll(['微信', '自定义应用']));

    var notifications = 0;
    warm.addListener(() => notifications++);
    await warm.initialize();
    expect(notifications, 0);
    expect(bridge2.resolveAppLabelCalls, 0);

    File('${dcim.path}/Screenshot_2026-12-11-12-00-00_tv.danmaku.bili.png')
        .writeAsBytesSync([9, 9, 9]);
    File('${dcim.path}/Screenshot_2026-12-10-10-00-01_com.tencent.mm.png')
        .deleteSync();
    await warm.syncIfChanged();
    expect(warm.apps, containsAll(['B站', '自定义应用']));
    expect(warm.apps, isNot(contains('微信')));

    File(snapPath).writeAsStringSync('{corrupt_json');
    expect(AlbumSnapshotStore.readSync(snapPath), isNull);
    expect(File(snapPath).existsSync(), isFalse);

    final iconPipeline = AppIconPipeline(platform: bridge2);
    iconPipeline.seedPackagePaths({'com.tencent.mm': '/cache/mm_96.webp'});
    expect(
      iconPipeline.hasEntry('微信', packages: const ['com.tencent.mm']),
      isTrue,
    );
    expect(
      iconPipeline.peekPath('微信', packages: const ['com.tencent.mm']),
      '/cache/mm_96.webp',
    );
    expect(bridge2.appIconRequests, isEmpty);

    File(snapPath).writeAsStringSync('');
    expect(AlbumSnapshotStore.readSync(snapPath), isNull);
    expect(File(snapPath).existsSync(), isFalse);

    final validWithTrash = AlbumSnapshot(
      sourceDirPath: dcim.path,
      trashDirPath: '${ext.path}/Download/截图相册/回收站',
      sourceSig: '',
      trashSig: sigFromShots([
        Shot(
          name: '1700000000000s0-Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
          app: '回收站',
          day: '2026-12-10',
          dateText: 'Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
          ts: 1,
          dirPath: '${ext.path}/Download/截图相册/回收站',
          fileSize: 3,
          fileMtimeMs: 1,
        ),
      ]),
      labels: const {},
      all: const [],
      trash: [
        Shot(
          name: '1700000000000s0-Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
          app: '回收站',
          day: '2026-12-10',
          dateText: 'Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
          ts: 1,
          dirPath: '${ext.path}/Download/截图相册/回收站',
          fileSize: 3,
          fileMtimeMs: 1,
        ),
      ],
    );
    expect(AlbumSnapshotStore.writeAtomicSync(snapPath, validWithTrash), isTrue);
    final decodedTrash = AlbumSnapshotStore.readSync(snapPath);
    expect(decodedTrash, isNotNull);
    expect(
      decodedTrash!.trash.single.dateText,
      'Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
    );

    final badSigSnap = AlbumSnapshot(
      sourceDirPath: dcim.path,
      trashDirPath: '${ext.path}/Download/截图相册/回收站',
      sourceSig: 'mismatched_sig',
      trashSig: '',
      labels: const {},
      all: [
        Shot(
          name: 'ghost.png',
          app: '其他图片',
          day: '2026-12-10',
          dateText: '2026-12-10',
          ts: 1,
          dirPath: dcim.path,
          fileSize: 3,
          fileMtimeMs: 1,
        ),
      ],
      trash: const [],
    );
    expect(AlbumSnapshotStore.writeAtomicSync(snapPath, badSigSnap), isTrue);
    expect(AlbumSnapshotStore.readSync(snapPath), isNull);
    expect(File(snapPath).existsSync(), isFalse);
  });

  test('AlbumController flushes debounced snapshot on dispose and serializes concurrent isolate snapshot writes', () async {
    final ext = Directory.systemTemp.createTempSync('album_snap_flush_');
    final cacheDir = Directory('${ext.path}/cache')..createSync(recursive: true);
    final dcim = Directory('${ext.path}/DCIM/Screenshots')..createSync(recursive: true);
    addTearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (ext.existsSync()) ext.deleteSync(recursive: true);
    });

    File('${dcim.path}/Screenshot_2026-12-10-10-00-01_com.tencent.mm.png')
        .writeAsBytesSync([1, 2, 3]);
    File('${dcim.path}/Screenshot_2026-12-10-10-00-02_tv.danmaku.bili.png')
        .writeAsBytesSync([4, 5, 6]);

    final bridge = _FakePlatformBridge(
      externalRoot: ext.path,
      cacheDirPath: cacheDir.path,
    );
    final controller = AlbumController(
      platform: bridge,
      isolateMutations: true,
    );
    await controller.initialize();
    expect(controller.all.length, 2);

    final removedKey = await controller.moveSingleToTrashWithKey(
      controller.all.first,
    );
    expect(removedKey, isNotNull);
    controller.dispose();

    final snapPath = AlbumSnapshotStore.defaultPathFor(cacheDir.path);
    final flushed = AlbumSnapshotStore.readSync(snapPath);
    expect(flushed, isNotNull);
    expect(flushed!.all.length, 1);
    expect(flushed.trash.length, 1);
  });

  test('Locale-aware collation key sorts mixed Chinese/English, polyphones, symbols, emoji, and tie-breaks deterministically', () {
    final samples = [
      '微信',
      'WeChat',
      '微博',
      'B站',
      'BlueArchive',
      'bilibili',
      'X',
      '小红书',
      '中国银行',
      '重庆银行',
      '音乐播放器',
      '12306',
      '爱',
      'ai',
      'AI',
      'Test😀',
    ];
    final keys = {for (final s in samples) s: buildAppCollationKey(s)};
    final sorted = List<String>.of(samples)
      ..sort((a, b) => keys[a]!.compareTo(keys[b]!));

    expect(sorted.indexOf('AI'), lessThan(sorted.indexOf('ai')));
    expect(sorted.indexOf('ai'), lessThan(sorted.indexOf('爱')));
    expect(sorted.indexOf('bilibili'), lessThan(sorted.indexOf('BlueArchive')));
    expect(sorted.indexOf('BlueArchive'), lessThan(sorted.indexOf('B站')));
    expect(sorted.indexOf('重庆银行'), lessThan(sorted.indexOf('中国银行')));
    expect(keys['重庆银行']!.primary.startsWith('chongqingyinhang'), isTrue);
    expect(keys['音乐播放器']!.primary.startsWith('yinyue'), isTrue);
    expect(sorted.indexOf('WeChat'), lessThan(sorted.indexOf('微博')));
    expect(sorted.indexOf('微博'), lessThan(sorted.indexOf('微信')));
    expect(sorted.indexOf('X'), lessThan(sorted.indexOf('小红书')));
    expect(sorted.indexOf('中国银行'), lessThan(sorted.indexOf('12306')));
    expect(keys['Test😀']!.primary, 'test😀');
    expect(keys['12306']!.sectionBucket, '#');
    expect(keys['微信']!.sectionBucket, 'W');
    expect(keys['B站']!.sectionBucket, 'B');
    expect(keys['中国银行']!.sectionBucket, 'Z');
  });

  test('Collation key preserves collapsed word boundaries for multi-word English, mixed CJK/Latin, polyphones, numbers, and symbols', () {
    expect(
      buildAppCollationKey('\u200B  App\u00A0\t\u3000vault \u200B ').primary,
      'app vault',
    );
    expect(buildAppCollationKey('App \u200B vault').primary, 'app vault');
    expect(
      buildAppCollationKey('重\u200B庆银行').primary,
      'chongqingyinhang',
    );
    expect(buildAppCollationKey('\u200B   \uFEFF').primary, '');
    expect(buildAppCollationKey('\u200B   \uFEFF').folded, '');

    List<String> sortByName(List<String> names) {
      final keys = {for (final n in names) n: buildAppCollationKey(n)};
      return List<String>.of(names)
        ..sort((a, b) => keys[a]!.compareTo(keys[b]!));
    }

    expect(
      sortByName(['appunion', 'Apple Music', 'App vault']),
      ['App vault', 'Apple Music', 'appunion'],
    );

    expect(
      sortByName(['Airbnb', 'AI Scanner', 'AI calls', 'Aida64', 'AI Life', 'AI']),
      ['AI', 'AI calls', 'AI Life', 'AI Scanner', 'Aida64', 'Airbnb'],
    );

    expect(
      sortByName([
        '微信小程序',
        '微信 读书',
        '微信',
        'WeChat Pay',
        'WeChat',
        'B站',
        'BlueArchive',
        'B 站',
      ]),
      [
        'B 站',
        'BlueArchive',
        'B站',
        'WeChat',
        'WeChat Pay',
        '微信',
        '微信 读书',
        '微信小程序',
      ],
    );

    expect(
      sortByName(['中国银行', '长途客运', '重庆银行', '音乐播放器', '银行']),
      ['长途客运', '重庆银行', '银行', '音乐播放器', '中国银行'],
    );

    expect(
      sortByName(['AB', 'A-B', 'A B', '7-Eleven', '1Password', '12306', '-demo', '😀Fun', '中国银行']),
      ['A B', 'A-B', 'AB', '中国银行', '-demo', '12306', '1Password', '7-Eleven', '😀Fun'],
    );
    final mixedSorted = sortByName([
      '😀Fun',
      '996',
      '~tilde',
      '-dash',
      'Alpha',
      '微信',
      '中国银行',
      '_under',
      '12306',
      'B站',
      '   ',
    ]);
    final buckets = [for (final s in mixedSorted) buildAppCollationKey(s).sectionBucket];
    int bucketRank(String b) => b == '#' ? 26 : (b.codeUnitAt(0) - 0x41);
    for (var i = 1; i < buckets.length; i++) {
      expect(
        bucketRank(buckets[i]),
        greaterThanOrEqualTo(bucketRank(buckets[i - 1])),
        reason: 'Buckets must stay strictly monotonic A-Z then #: $buckets',
      );
    }
    expect(buckets.first, 'A');
    expect(buckets.last, '#');
  });

  test('AppSortOrder defaults to modifiedTime newest-first, switches to name, persists atomically, and self-heals corrupt prefs', () async {
    final ext = Directory.systemTemp.createTempSync('album_sort_test_');
    final cacheDir = Directory('${ext.path}/cache')..createSync(recursive: true);
    final dcim = Directory('${ext.path}/DCIM/Screenshots')..createSync(recursive: true);
    addTearDown(() {
      if (ext.existsSync()) ext.deleteSync(recursive: true);
    });

    final fBili1 = File('${dcim.path}/Screenshot_2026-12-01-10-00-01_tv.danmaku.bili.png')
      ..writeAsBytesSync([1]);
    final fBili2 = File('${dcim.path}/Screenshot_2026-12-01-10-00-02_tv.danmaku.bili.png')
      ..writeAsBytesSync([2]);
    final fBili3 = File('${dcim.path}/Screenshot_2026-12-01-10-00-03_tv.danmaku.bili.png')
      ..writeAsBytesSync([3]);
    final fWechat = File('${dcim.path}/Screenshot_2026-12-05-10-00-00_com.tencent.mm.png')
      ..writeAsBytesSync([4]);
    final fBlue = File('${dcim.path}/Screenshot_2026-12-09-10-00-00_com.RoamingStar.BlueArchive.png')
      ..writeAsBytesSync([5]);

    fBili1.setLastModifiedSync(DateTime(2026, 12, 1, 10, 0, 1));
    fBili2.setLastModifiedSync(DateTime(2026, 12, 1, 10, 0, 2));
    fBili3.setLastModifiedSync(DateTime(2026, 12, 1, 10, 0, 3));
    fWechat.setLastModifiedSync(DateTime(2026, 12, 5, 10, 0, 0));
    fBlue.setLastModifiedSync(DateTime(2026, 12, 9, 10, 0, 0));

    final bridge = _FakePlatformBridge(
      externalRoot: ext.path,
      cacheDirPath: cacheDir.path,
      appLabels: {'com.RoamingStar.BlueArchive': 'BlueArchive'},
    );
    final ctrl1 = AlbumController(
      platform: bridge,
      isolateMutations: false,
    );
    addTearDown(ctrl1.dispose);
    await ctrl1.initialize();

    expect(ctrl1.sortOrder, AppSortOrder.modifiedTime);
    expect(ctrl1.apps, ['BlueArchive', '微信', 'B站']);

    ctrl1.setSortOrder(AppSortOrder.name);
    expect(ctrl1.sortOrder, AppSortOrder.name);
    expect(ctrl1.apps, ['BlueArchive', 'B站', '微信']);

    final prefsPath = AlbumPrefsStore.defaultPathFor(cacheDir.path);
    expect(AlbumPrefsStore.readSync(prefsPath), AppSortOrder.name);

    final snapPath = AlbumSnapshotStore.defaultPathFor(cacheDir.path);
    final savedSnap = AlbumSnapshotStore.readSync(snapPath);
    expect(savedSnap, isNotNull);

    final bootstrap = await bridge.bootstrapStartup();
    final ctrl2 = AlbumController(
      platform: bridge,
      initialBootstrap: bootstrap,
      initialSnapshot: savedSnap,
      isolateMutations: false,
    );
    addTearDown(ctrl2.dispose);
    expect(ctrl2.sortOrder, AppSortOrder.name);
    expect(ctrl2.apps, ['BlueArchive', 'B站', '微信']);

    ctrl2.setSortOrder(AppSortOrder.modifiedTime);
    expect(ctrl2.apps, ['BlueArchive', '微信', 'B站']);

    fBili3.setLastModifiedSync(DateTime(2026, 12, 15, 12, 0, 0));
    await ctrl2.syncIfChanged();
    expect(ctrl2.apps, ['B站', 'BlueArchive', '微信']);

    File(prefsPath).writeAsStringSync('{corrupt');
    expect(AlbumPrefsStore.readSync(prefsPath), AppSortOrder.modifiedTime);
    expect(File(prefsPath).existsSync(), isFalse);
  });

  test('setSortOrder before initialize flushes prefs, late-loaded prefs reorder snapshot data, and search respects sort order within each match tier', () async {
    final ext = Directory.systemTemp.createTempSync('album_sort_edges_');
    final cacheDir = Directory('${ext.path}/cache')..createSync(recursive: true);
    final dcim = Directory('${ext.path}/DCIM/Screenshots')..createSync(recursive: true);
    addTearDown(() {
      if (ext.existsSync()) ext.deleteSync(recursive: true);
    });

    final specs = [
      ('Screenshot_2026-12-01-10-00-01_com.example.amap.png', DateTime(2026, 12, 1, 10)),
      ('Screenshot_2026-12-09-10-00-01_com.example.activity.png', DateTime(2026, 12, 9, 10)),
      ('Screenshot_2026-12-05-10-00-01_com.example.ailife.png', DateTime(2026, 12, 5, 10)),
      ('Screenshot_2026-12-10-10-00-01_com.example.chat.png', DateTime(2026, 12, 10, 10)),
    ];
    for (final (name, mtime) in specs) {
      final f = File('${dcim.path}/$name')..writeAsBytesSync([1, 2]);
      f.setLastModifiedSync(mtime);
    }

    final bridge = _FakePlatformBridge(
      externalRoot: ext.path,
      cacheDirPath: cacheDir.path,
      appLabels: {
        'com.example.amap': 'Amap',
        'com.example.activity': 'activity',
        'com.example.ailife': 'AI Life',
        'com.example.chat': 'ChatGPT',
      },
    );

    final preInit = AlbumController(platform: bridge, isolateMutations: false);
    addTearDown(preInit.dispose);
    preInit.setSortOrder(AppSortOrder.name);
    await preInit.initialize();
    final prefsPath = AlbumPrefsStore.defaultPathFor(cacheDir.path);
    expect(AlbumPrefsStore.readSync(prefsPath), AppSortOrder.name);
    expect(preInit.apps, ['activity', 'AI Life', 'Amap', 'ChatGPT']);

    expect(
      preInit.searchApps('a').map((m) => m.appName).toList(),
      ['activity', 'AI Life', 'Amap', 'ChatGPT'],
    );
    preInit.setSortOrder(AppSortOrder.modifiedTime);
    expect(
      preInit.searchApps('a').map((m) => m.appName).toList(),
      ['activity', 'AI Life', 'Amap', 'ChatGPT'],
    );
    File('${dcim.path}/Screenshot_2026-12-01-10-00-01_com.example.amap.png')
        .setLastModifiedSync(DateTime(2026, 12, 15, 10));
    await preInit.syncIfChanged();
    expect(
      preInit.searchApps('a').map((m) => m.appName).toList(),
      ['Amap', 'activity', 'AI Life', 'ChatGPT'],
    );
    preInit.setSortOrder(AppSortOrder.name);
    expect(
      preInit.searchApps('a').map((m) => m.appName).toList(),
      ['activity', 'AI Life', 'Amap', 'ChatGPT'],
    );

    final snap = AlbumSnapshotStore.readSync(
      AlbumSnapshotStore.defaultPathFor(cacheDir.path),
    );
    expect(snap, isNotNull);
    final lateCtrl = AlbumController(
      platform: bridge,
      initialSnapshot: snap,
      isolateMutations: false,
    );
    addTearDown(lateCtrl.dispose);
    expect(lateCtrl.sortOrder, AppSortOrder.modifiedTime);
    expect(lateCtrl.apps.first, 'Amap');
    var notified = 0;
    lateCtrl.addListener(() => notified++);
    await lateCtrl.initialize();
    expect(lateCtrl.sortOrder, AppSortOrder.name);
    expect(lateCtrl.apps, ['activity', 'AI Life', 'Amap', 'ChatGPT']);
    expect(notified, greaterThanOrEqualTo(1));
  });
}
