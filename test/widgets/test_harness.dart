import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_album/app.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/platform_bridge.dart';
import 'package:screenshot_album/theme/album_theme_config.dart';

const List<int> kValidTinyPng = [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
  0xDE, 0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41,
  0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00,
  0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D,
  0xB0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E,
  0x44, 0xAE, 0x42, 0x60, 0x82,
];

class MockPlatformBridge implements PlatformBridge {
  MockPlatformBridge({
    required this.externalRoot,
    this.cacheDirPath = '',
    this.permissionGranted = true,
    Map<String, String>? appLabels,
  }) : _appLabels = appLabels ?? const {};

  final String externalRoot;
  final String cacheDirPath;
  final Map<String, String> _appLabels;
  final _changes = StreamController<String>.broadcast();
  bool permissionGranted;
  final List<bool> syncedBarBrightness = [];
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
  Future<Map<String, String>> resolveAppLabels(List<String> packages) async => {
    for (final pkg in packages)
      if (_appLabels.containsKey(pkg)) pkg: _appLabels[pkg]!,
  };

  final Map<String, String> appIconPaths = {};

  @override
  Future<String?> getAppIcon(
    List<String> packages, {
    int sizePx = 96,
  }) async {
    for (final pkg in packages) {
      final path = appIconPaths[pkg];
      if (path != null) return path;
    }
    return null;
  }

  @override
  Future<bool> openEditor(String path) async => true;

  @override
  Future<void> notifyMediaChanged(List<String> paths) async {}

  @override
  Future<void> setWatchDir(String path) async {}

  @override
  Future<void> syncSystemBars({required bool isDark}) async {
    syncedBarBrightness.add(isDark);
  }

  @override
  Stream<String> get mediaChanges => _changes.stream;

  @override
  Future<String?> getThumbnail({
    required String path,
    required int size,
    required int mtimeMs,
    int width = 340,
    int height = 600,
    int priority = 10,
  }) async => null;

  @override
  Future<Map<String, String>> prewarmThumbnails(
    List<Map<String, Object>> items, {
    int priority = 1,
  }) async => const {};

  @override
  Future<void> cancelThumbnails(List<String> paths) async {}

  @override
  Future<void> evictThumbnails(List<String> paths) async {}

  @override
  Future<void> setThumbnailConcurrency(int threads) async {}

  @override
  Future<void> clearThumbnailCache() async {}

  Future<void> dispose() => _changes.close();
}

Future<({Directory root, Directory src, Directory trash, AlbumController controller, MockPlatformBridge bridge})>
createSeededAlbum({
  int count = 12,
  int trashCount = 4,
  String pkg = 'com.tencent.mm',
  Map<String, String>? appLabels,
}) async {
  final root = Directory.systemTemp.createTempSync('album_widget_test_');
  final src = Directory('${root.path}/DCIM/Screenshots')..createSync(recursive: true);
  final trash = Directory('${root.path}/Download/截图相册/回收站')..createSync(recursive: true);

  for (var i = 0; i < count; i++) {
    final day = (10 - (i ~/ 4)).clamp(1, 28).toString().padLeft(2, '0');
    final sec = (i % 60).toString().padLeft(2, '0');
    final file = File('${src.path}/Screenshot_2026-12-$day-10-00-$sec-${i}_$pkg.png');
    file.writeAsBytesSync(kValidTinyPng);
  }
  for (var i = 0; i < trashCount; i++) {
    final file = File('${trash.path}/t$i-Screenshot_2026-12-01-08-00-0${i}_$pkg.png');
    file.writeAsBytesSync(kValidTinyPng);
  }

  final bridge = MockPlatformBridge(
    externalRoot: root.path,
    appLabels: appLabels,
  );
  final controller = AlbumController(
    platform: bridge,
    isolateMutations: false,
  );
  await controller.initialize();
  return (
    root: root,
    src: src,
    trash: trash,
    controller: controller,
    bridge: bridge,
  );
}

Future<void> pumpAlbumApp(
  WidgetTester tester, {
  required AlbumController controller,
  required PlatformBridge bridge,
  Size viewport = const Size(412, 915),
  AlbumThemeConfig themeConfig = const AlbumThemeConfig(
    liquidGlass: null,
  ),
}) async {
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
  tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ScreenshotAlbumApp(
      themeConfig: themeConfig,
      controller: controller,
      platform: bridge,
    ),
  );
  await tester.pumpAndSettle();
}
