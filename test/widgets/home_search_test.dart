import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/app.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/album_snapshot.dart';
import 'package:screenshot_album/domain/app_sort.dart';
import 'package:screenshot_album/domain/platform_bridge.dart';
import 'package:screenshot_album/l10n/album_localizations.dart';
import 'package:screenshot_album/theme/album_theme_config.dart';
import 'package:screenshot_album/ui/grid_page.dart';
import 'package:screenshot_album/ui/home_page.dart';
import 'package:screenshot_album/ui/home_search_bar.dart';

import 'test_harness.dart';

void main() {
  Future<({Directory root, AlbumController controller, MockPlatformBridge bridge})>
  createMultiAppAlbum() async {
    final root = Directory.systemTemp.createTempSync('album_home_search_');
    final src = Directory('${root.path}/DCIM/Screenshots')
      ..createSync(recursive: true);
    Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);

    const files = [
      'Screenshot_2026-12-10-10-00-01_tv.danmaku.bili.png',
      'Screenshot_2026-12-10-10-00-02_tv.danmaku.bili.png',
      'Screenshot_2026-12-10-10-00-03_com.RoamingStar.BlueArchive.png',
      'Screenshot_2026-12-10-10-00-04_com.tencent.mm.png',
      'Screenshot_2026-12-10-10-00-05_com.xingin.xhs.png',
      'Screenshot_2026-12-10-10-00-06_com.twitter.android.png',
      'Screenshot_2026-12-10-10-00-07_com.sg.mrt.guide.png',
    ];
    for (final name in files) {
      File('${src.path}/$name').writeAsBytesSync(kValidTinyPng);
    }

    final bridge = MockPlatformBridge(
      externalRoot: root.path,
      appLabels: {
        'com.RoamingStar.BlueArchive': 'BlueArchive',
        'com.twitter.android': 'X',
        'com.sg.mrt.guide': '新加坡地铁',
      },
    );
    final controller = AlbumController(
      platform: bridge,
      isolateMutations: false,
    );
    await controller.initialize();
    return (root: root, controller: controller, bridge: bridge);
  }

  testWidgets(
    'Home search supports fuzzy pinyin, IME composing, bold highlight, package aliases, persistence across navigation, and Back exit',
    (tester) async {
      final env = await tester.runAsync(createMultiAppAlbum);
      addTearDown(() async {
        env!.controller.dispose();
        await env.bridge.dispose();
        if (env.root.existsSync()) env.root.deleteSync(recursive: true);
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
      );

      final searchBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.search,
        ),
        matching: find.byType(AppBarActionButton),
      );
      expect(searchBtn, findsOneWidget);
      final searchRect = tester.getRect(searchBtn);
      expect(searchRect.width, moreOrLessEquals(44.0, epsilon: 0.5));
      expect(searchRect.height, moreOrLessEquals(44.0, epsilon: 0.5));
      expect(searchRect.right, lessThanOrEqualTo(412.0));

      await tester.tap(searchBtn);
      await tester.pumpAndSettle();

      expect(find.byType(SearchField), findsOneWidget);
      expect(find.text('全部来源'), findsOneWidget);
      expect(find.text('回收站'), findsOneWidget);

      final textField = tester.widget<TextField>(find.byType(TextField));
      final textController = textField.controller!;

      textController.value = const TextEditingValue(
        text: "wei'xin",
        selection: TextSelection.collapsed(offset: 7),
        composing: TextRange(start: 0, end: 7),
      );
      await tester.pumpAndSettle();

      expect(find.text('全部来源'), findsNothing);
      expect(find.text('回收站'), findsNothing);
      expect(textController.value.composing, const TextRange(start: 0, end: 7));

      final matchedRich = find.byWidgetPredicate((w) {
        if (w is! RichText) return false;
        if (w.text.toPlainText() != '微信') return false;
        var hasBold = false;
        w.text.visitChildren((span) {
          if (span is TextSpan &&
              span.text == '微信' &&
              span.style?.fontWeight == FontWeight.w700) {
            hasBold = true;
          }
          return true;
        });
        return hasBold;
      });
      expect(matchedRich, findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Xinjaipo');
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == '新加坡地铁',
        ),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), 'bilibili');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(DecorationListItem, 'B站'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'hhh');
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的应用'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Blue Archive');
      await tester.pumpAndSettle();
      final blueItem = find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText() == 'BlueArchive',
      );
      expect(blueItem, findsOneWidget);

      await tester.tap(blueItem);
      await tester.pumpAndSettle();
      expect(find.byType(GridPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(GridPage), findsNothing);
      expect(find.byType(SearchField), findsOneWidget);
      expect(textController.text, 'Blue Archive');
      expect(find.text('全部来源'), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('全部来源'), findsOneWidget);
      expect(find.text('回收站'), findsOneWidget);
      expect(textController.text, isEmpty);
    },
  );

  testWidgets(
    'SWR pre-hydrated cold start paints real list and cached icon on frame 1 with zero loading indicators',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('album_swr_widget_');
      final cacheDir = Directory('${root.path}/cache')
        ..createSync(recursive: true);
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);
      final shotFile = File(
        '${src.path}/Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
      )..writeAsBytesSync(kValidTinyPng);
      final iconFile = File('${cacheDir.path}/mm_icon.png')
        ..writeAsBytesSync(kValidTinyPng);

      final bridge = MockPlatformBridge(
        externalRoot: root.path,
        cacheDirPath: cacheDir.path,
      )..appIconPaths['com.tencent.mm'] = iconFile.path;

      addTearDown(() async {
        await bridge.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });

      final bootstrap = StartupBootstrap(
        externalStoragePath: root.path,
        cacheDirPath: cacheDir.path,
        hasStoragePermission: true,
        cachedIcons: {'com.tencent.mm': iconFile.path},
      );

      final seedController = AlbumController(
        platform: bridge,
        initialBootstrap: bootstrap,
        isolateMutations: false,
      );
      await tester.runAsync(seedController.initialize);
      final snap = AlbumSnapshotStore.readSync(
        AlbumSnapshotStore.defaultPathFor(cacheDir.path),
      );
      seedController.dispose();
      expect(snap, isNotNull);
      expect(shotFile.existsSync(), isTrue);

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ScreenshotAlbumApp(
          themeConfig: const AlbumThemeConfig(liquidGlass: null),
          platform: bridge,
          initialBootstrap: bootstrap,
          initialSnapshot: snap,
        ),
      );

      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(NullStatus), findsNothing);
      expect(
        tester
            .widget<NullStatusSwitcher>(find.byType(NullStatusSwitcher))
            .isLoading,
        isFalse,
      );
      expect(find.text('全部来源'), findsOneWidget);
      final mmRow = find.widgetWithText(DecorationListItem, '微信');
      expect(mmRow, findsOneWidget);
      expect(
        find.descendant(of: mmRow, matching: find.byType(Image)),
        findsOneWidget,
      );

      await tester.pumpAndSettle();
      expect(bridge.reportFullyDrawnCalls, greaterThanOrEqualTo(1));
    },
  );

  testWidgets(
    'Emoji app highlights render safely, disableAnimations keeps search button full scale, and empty albums hide search',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('album_search_edges_');
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);
      File('${src.path}/Screenshot_2026-12-10-10-00-01_com.example.emoji.png')
          .writeAsBytesSync(kValidTinyPng);

      final bridge = MockPlatformBridge(
        externalRoot: root.path,
        appLabels: {'com.example.emoji': 'Test😀'},
      );
      final controller = AlbumController(
        platform: bridge,
        isolateMutations: false,
      );
      await tester.runAsync(controller.initialize);
      addTearDown(() async {
        controller.dispose();
        await bridge.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(412, 915),
            padding: EdgeInsets.only(top: 32, bottom: 24),
            disableAnimations: true,
          ),
          child: ScreenshotAlbumApp(
            themeConfig: const AlbumThemeConfig(liquidGlass: null),
            controller: controller,
            platform: bridge,
          ),
        ),
      );
      await tester.pumpAndSettle();

      Finder searchBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.search,
        ),
        matching: find.byType(AppBarActionButton),
      );

      await tester.tap(searchBtn());
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'testz');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == 'Test😀',
        ),
        findsOneWidget,
      );

      final closeBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.close,
        ),
        matching: find.byType(AppBarActionButton),
      );
      await tester.tap(closeBtn);
      await tester.pumpAndSettle();

      final restoredRect = tester.getRect(searchBtn());
      expect(restoredRect.width, moreOrLessEquals(44.0, epsilon: 1.0));
      expect(restoredRect.height, moreOrLessEquals(44.0, epsilon: 1.0));

      final emptyRoot = Directory.systemTemp.createTempSync('album_empty_');
      final emptyBridge = MockPlatformBridge(externalRoot: emptyRoot.path);
      final emptyController = AlbumController(
        platform: emptyBridge,
        isolateMutations: false,
      );
      await tester.runAsync(emptyController.initialize);
      addTearDown(() async {
        emptyController.dispose();
        await emptyBridge.dispose();
        if (emptyRoot.existsSync()) emptyRoot.deleteSync(recursive: true);
      });

      await tester.pumpWidget(
        ScreenshotAlbumApp(
          themeConfig: const AlbumThemeConfig(liquidGlass: null),
          controller: emptyController,
          platform: emptyBridge,
        ),
      );
      await tester.pumpAndSettle();
      expect(searchBtn(), findsNothing);
    },
  );

  testWidgets(
    'Home top bar groups [Search | Sort] in TonalButtonGroup, animates open+close with continuous opacity/geometry, and keeps left-flank Sort interactive',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('album_home_sort_ui_');
      final cacheDir = Directory('${root.path}/cache')
        ..createSync(recursive: true);
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);

      final specs = [
        ('Screenshot_2026-12-01-10-00-01_tv.danmaku.bili.png', DateTime(2026, 12, 1, 10)),
        ('Screenshot_2026-12-01-10-00-02_tv.danmaku.bili.png', DateTime(2026, 12, 1, 11)),
        ('Screenshot_2026-12-05-10-00-01_com.tencent.mm.png', DateTime(2026, 12, 5, 10)),
        ('Screenshot_2026-12-06-10-00-01_com.sina.weibo.png', DateTime(2026, 12, 6, 10)),
        ('Screenshot_2026-12-09-10-00-01_com.RoamingStar.BlueArchive.png', DateTime(2026, 12, 9, 10)),
        ('Screenshot_2026-12-08-10-00-01_com.xingin.xhs.png', DateTime(2026, 12, 8, 10)),
        ('Screenshot_2026-12-07-10-00-01_com.twitter.android.png', DateTime(2026, 12, 7, 10)),
      ];
      for (final (name, mtime) in specs) {
        final f = File('${src.path}/$name')..writeAsBytesSync(kValidTinyPng);
        f.setLastModifiedSync(mtime);
      }

      final bridge = MockPlatformBridge(
        externalRoot: root.path,
        cacheDirPath: cacheDir.path,
        appLabels: {
          'com.RoamingStar.BlueArchive': 'BlueArchive',
          'com.twitter.android': 'X',
        },
      );
      final controller = AlbumController(
        platform: bridge,
        isolateMutations: false,
      );
      await tester.runAsync(controller.initialize);
      addTearDown(() async {
        controller.dispose();
        await bridge.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });

      await pumpAlbumApp(
        tester,
        controller: controller,
        bridge: bridge,
      );

      List<String> renderedSourceOrder() {
        final items = tester.widgetList<DecorationListItem>(
          find.byType(DecorationListItem),
        );
        final names = <String>[];
        for (final item in items) {
          final el = tester.element(find.byWidget(item));
          final textWidget = find
              .descendant(
                of: find.byElementPredicate((e) => e == el),
                matching: find.byType(RichText),
              )
              .evaluate()
              .first
              .widget as RichText;
          final label = textWidget.text.toPlainText();
          if (label != '全部来源' && label != '回收站') {
            names.add(label);
          }
        }
        return names;
      }

      expect(
        renderedSourceOrder(),
        ['BlueArchive', '小红书', 'X', '微博', '微信', 'B站'],
      );
      expect(
        tester.getTopLeft(find.widgetWithText(DecorationListItem, '全部来源')).dy,
        lessThan(
          tester.getTopLeft(find.widgetWithText(DecorationListItem, '回收站')).dy,
        ),
      );
      expect(
        tester.getTopLeft(find.widgetWithText(DecorationListItem, '回收站')).dy,
        lessThan(
          tester.getTopLeft(find.widgetWithText(DecorationListItem, 'BlueArchive')).dy,
        ),
      );

      final searchBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.search,
        ),
        matching: find.byType(AppBarActionButton),
      );
      final sortBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.sort,
        ),
        matching: find.byType(AppBarActionButton),
      );
      expect(searchBtn, findsOneWidget);
      expect(sortBtn, findsOneWidget);

      final pillGroup = find.ancestor(
        of: searchBtn,
        matching: find.byType(TonalButtonGroup),
      );
      expect(pillGroup, findsOneWidget);
      expect(
        find.descendant(of: pillGroup, matching: sortBtn),
        findsOneWidget,
      );
      final pillRect = tester.getRect(pillGroup);
      expect(pillRect.width, moreOrLessEquals(88.0, epsilon: 1.0));
      expect(pillRect.height, moreOrLessEquals(44.0, epsilon: 0.5));

      await tester.tap(sortBtn);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      expect(find.text('按修改时间'), findsOneWidget);
      expect(find.text('按名称'), findsOneWidget);
      final menuWidget = tester.widget<PopupMenu>(find.byType(PopupMenu));
      expect(menuWidget.items.length, 2);
      expect(menuWidget.items[0].checked, isTrue);
      expect(menuWidget.items[1].checked, isFalse);

      await tester.tap(find.text('按名称'));
      await tester.pumpAndSettle();
      expect(controller.sortOrder, AppSortOrder.name);
      expect(
        renderedSourceOrder(),
        ['BlueArchive', 'B站', '微博', '微信', 'X', '小红书'],
      );
      expect(
        tester.getTopLeft(find.widgetWithText(DecorationListItem, '全部来源')).dy,
        lessThan(
          tester.getTopLeft(find.widgetWithText(DecorationListItem, 'BlueArchive')).dy,
        ),
      );

      await tester.tap(searchBtn);
      var sawExpandingField = false;
      for (var step = 0; step < 50; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final fades = tester.widgetList<LiquidGlassFade>(
          find.byType(LiquidGlassFade),
        );
        final maxOpacity = fades.fold<double>(
          0.0,
          (best, f) => f.opacity.value > best ? f.opacity.value : best,
        );
        expect(
          maxOpacity,
          greaterThan(0.45),
          reason: 'Zero visibility gap allowed during search open (step $step)',
        );
        if (find.byType(SearchField).evaluate().isNotEmpty) {
          sawExpandingField = true;
        }
      }
      await tester.pumpAndSettle();
      expect(sawExpandingField, isTrue);

      final openSortBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.sort,
        ),
        matching: find.byType(AppBarActionButton),
      );
      final openCloseBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.close,
        ),
        matching: find.byType(AppBarActionButton),
      );
      expect(openSortBtn, findsOneWidget);
      expect(openCloseBtn, findsOneWidget);
      final fieldRect = tester.getRect(find.byType(SearchField));
      final leftSortRect = tester.getRect(openSortBtn);
      final rightCloseRect = tester.getRect(openCloseBtn);
      expect(leftSortRect.right, lessThan(fieldRect.left));
      expect(rightCloseRect.left, greaterThan(fieldRect.right));
      expect(leftSortRect.width, moreOrLessEquals(44.0, epsilon: 0.5));
      expect(rightCloseRect.width, moreOrLessEquals(44.0, epsilon: 0.5));

      await tester.tap(openSortBtn);
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenu), findsOneWidget);
      await tester.tap(find.text('按修改时间'));
      await tester.pumpAndSettle();
      expect(controller.sortOrder, AppSortOrder.modifiedTime);
      expect(
        renderedSourceOrder(),
        ['BlueArchive', '小红书', 'X', '微博', '微信', 'B站'],
      );
      expect(find.byType(SearchField), findsOneWidget);

      await tester.tap(openCloseBtn);
      var sawSustainedFieldAt120ms = false;
      for (var step = 0; step < 75; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final fades = tester.widgetList<LiquidGlassFade>(
          find.byType(LiquidGlassFade),
        );
        final maxOpacity = fades.fold<double>(
          0.0,
          (best, f) => f.opacity.value > best ? f.opacity.value : best,
        );
        expect(
          maxOpacity,
          greaterThan(0.55),
          reason:
              'Search close must maintain continuous optical handoff without droplet cutout (step $step)',
        );
        if (step == 14) {
          final overlayFades = tester.widgetList<LiquidGlassFade>(
            find.ancestor(
              of: find.byType(GooSurface),
              matching: find.byType(LiquidGlassFade),
            ),
          );
          if (overlayFades.isNotEmpty &&
              overlayFades.first.opacity.value > 0.95) {
            sawSustainedFieldAt120ms = true;
          }
        }
      }
      await tester.pumpAndSettle();
      expect(
        sawSustainedFieldAt120ms,
        isTrue,
        reason:
            'Under _SearchReturn.group, fieldOpacity must stay opaque while shrinking back into the pill at ~120ms',
      );
      expect(tester.getRect(pillGroup).width, moreOrLessEquals(88.0, epsilon: 1.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Cold-start hydration reads persisted sort preference pre-runApp and paints exact A-Z order on frame 1',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('album_cold_sort_');
      final cacheDir = Directory('${root.path}/cache')
        ..createSync(recursive: true);
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);

      final fWechat = File(
        '${src.path}/Screenshot_2026-12-10-10-00-01_com.tencent.mm.png',
      )..writeAsBytesSync(kValidTinyPng);
      final fBlue = File(
        '${src.path}/Screenshot_2026-12-01-10-00-01_com.RoamingStar.BlueArchive.png',
      )..writeAsBytesSync(kValidTinyPng);
      fWechat.setLastModifiedSync(DateTime(2026, 12, 10, 10));
      fBlue.setLastModifiedSync(DateTime(2026, 12, 1, 10));

      final bridge = MockPlatformBridge(
        externalRoot: root.path,
        cacheDirPath: cacheDir.path,
        appLabels: {'com.RoamingStar.BlueArchive': 'BlueArchive'},
      );
      addTearDown(() async {
        await bridge.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });

      final bootstrap = StartupBootstrap(
        externalStoragePath: root.path,
        cacheDirPath: cacheDir.path,
        hasStoragePermission: true,
      );
      final seed = AlbumController(
        platform: bridge,
        initialBootstrap: bootstrap,
        isolateMutations: false,
      );
      await tester.runAsync(seed.initialize);
      seed.setSortOrder(AppSortOrder.name);
      final snap = AlbumSnapshotStore.readSync(
        AlbumSnapshotStore.defaultPathFor(cacheDir.path),
      );
      final savedSort = AlbumPrefsStore.readSync(
        AlbumPrefsStore.defaultPathFor(cacheDir.path),
      );
      seed.dispose();
      expect(snap, isNotNull);
      expect(savedSort, AppSortOrder.name);

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ScreenshotAlbumApp(
          themeConfig: const AlbumThemeConfig(liquidGlass: null),
          platform: bridge,
          initialBootstrap: bootstrap,
          initialSnapshot: snap,
          initialSortOrder: savedSort,
        ),
      );

      final blueY = tester
          .getTopLeft(find.widgetWithText(DecorationListItem, 'BlueArchive'))
          .dy;
      final wechatY = tester
          .getTopLeft(find.widgetWithText(DecorationListItem, '微信'))
          .dy;
      expect(
        blueY,
        lessThan(wechatY),
        reason: 'Frame 1 must already reflect persisted A-Z sort order',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .getTopLeft(find.widgetWithText(DecorationListItem, 'BlueArchive'))
            .dy,
        lessThan(
          tester.getTopLeft(find.widgetWithText(DecorationListItem, '微信')).dy,
        ),
      );
    },
  );

  testWidgets(
    'Left-flank Sort reorders active non-empty search results, mid-flight close->open stays stable, and RTL layout flips flanks cleanly',
    (tester) async {
      final root = Directory.systemTemp.createTempSync('album_search_sort_rt_');
      final cacheDir = Directory('${root.path}/cache')
        ..createSync(recursive: true);
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);

      final specs = [
        ('Screenshot_2026-12-01-10-00-01_com.example.amap.png', DateTime(2026, 12, 12, 10)),
        ('Screenshot_2026-12-02-10-00-01_com.example.activity.png', DateTime(2026, 12, 2, 10)),
        ('Screenshot_2026-12-03-10-00-01_com.example.ailife.png', DateTime(2026, 12, 8, 10)),
      ];
      for (final (name, mtime) in specs) {
        final f = File('${src.path}/$name')..writeAsBytesSync(kValidTinyPng);
        f.setLastModifiedSync(mtime);
      }

      final bridge = MockPlatformBridge(
        externalRoot: root.path,
        cacheDirPath: cacheDir.path,
        appLabels: {
          'com.example.amap': 'Amap',
          'com.example.activity': 'activity',
          'com.example.ailife': 'AI Life',
        },
      );
      final controller = AlbumController(
        platform: bridge,
        isolateMutations: false,
      );
      await tester.runAsync(controller.initialize);
      addTearDown(() async {
        controller.dispose();
        await bridge.dispose();
        if (root.existsSync()) root.deleteSync(recursive: true);
      });

      await pumpAlbumApp(
        tester,
        controller: controller,
        bridge: bridge,
      );

      Finder searchBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.search,
        ),
        matching: find.byType(AppBarActionButton),
      );
      Finder sortBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.sort,
        ),
        matching: find.byType(AppBarActionButton),
      );
      Finder closeBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.close,
        ),
        matching: find.byType(AppBarActionButton),
      );

      List<String> visibleAppRows() {
        final items = tester.widgetList<DecorationListItem>(
          find.byType(DecorationListItem),
        );
        return [
          for (final item in items)
            (find
                        .descendant(
                          of: find.byWidget(item),
                          matching: find.byType(RichText),
                        )
                        .evaluate()
                        .first
                        .widget
                    as RichText)
                .text
                .toPlainText(),
        ];
      }

      await tester.tap(searchBtn());
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'a');
      await tester.pumpAndSettle();
      expect(visibleAppRows(), ['Amap', 'AI Life', 'activity']);

      await tester.tap(sortBtn());
      await tester.pumpAndSettle();
      await tester.tap(find.text('按名称'));
      await tester.pumpAndSettle();
      expect(visibleAppRows(), ['activity', 'AI Life', 'Amap']);

      await tester.tap(sortBtn());
      await tester.pumpAndSettle();
      await tester.tap(find.text('按修改时间'));
      await tester.pumpAndSettle();
      expect(visibleAppRows(), ['Amap', 'AI Life', 'activity']);

      // Mid-flight interruption: close, then re-open during groupSwell/uncollapse.
      await tester.tap(closeBtn());
      for (var i = 0; i < 38; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      await tester.tap(searchBtn());
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      await tester.tap(closeBtn());
      await tester.pumpAndSettle();
      final pillRect = tester.getRect(find.byType(TonalButtonGroup));
      expect(pillRect.width, moreOrLessEquals(88.0, epsilon: 1.0));
      expect(tester.takeException(), isNull);

      // RTL flank migration check (Directionality inside PrismApp so it isn't overridden by WidgetsApp).
      await tester.pumpWidget(
        PrismApp(
          theme: const AlbumThemeConfig(liquidGlass: null).buildTheme(Brightness.light),
          liquidGlass: null,
          localizationsDelegates: const [
            AlbumUiLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh', 'CN')],
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: ViewScope(
              size: const Size(412, 915),
              isMobile: true,
              child: HomePage(controller: controller),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(searchBtn());
      await tester.pumpAndSettle();
      final fieldRectRtl = tester.getRect(find.byType(SearchField));
      final sortRectRtl = tester.getRect(sortBtn());
      final closeRectRtl = tester.getRect(closeBtn());
      expect(sortRectRtl.left, greaterThan(fieldRectRtl.right));
      expect(closeRectRtl.right, lessThan(fieldRectRtl.left));
      await tester.tap(closeBtn());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search open hides hint/cursor content while capsule is narrow and aligns overlay insets on wide viewports (>= 600dp)',
    (tester) async {
      final env = await tester.runAsync(createMultiAppAlbum);
      addTearDown(() async {
        env!.controller.dispose();
        await env.bridge.dispose();
        if (env.root.existsSync()) env.root.deleteSync(recursive: true);
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
      );

      Finder searchBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.search,
        ),
        matching: find.byType(AppBarActionButton),
      );
      Finder sortBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.sort,
        ),
        matching: find.byType(AppBarActionButton),
      );
      Finder closeBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.close,
        ),
        matching: find.byType(AppBarActionButton),
      );

      await tester.tap(searchBtn());
      await tester.pumpAndSettle();
      final fullFieldWidth = tester.getRect(find.byType(SearchField)).width;
      await tester.tap(closeBtn());
      await tester.pumpAndSettle();

      await tester.tap(searchBtn());
      var sawNarrowHiddenFrames = 0;
      var sawContentFadeIn = false;
      for (var step = 0; step < 50; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final clipFinder = find.ancestor(
          of: find.byType(SearchField),
          matching: find.byType(ClipRSuperellipse),
        );
        if (clipFinder.evaluate().isEmpty) continue;
        final contentFadeFinder = find.descendant(
          of: clipFinder.first,
          matching: find.byType(FadeTransition),
        );
        final contentOpacity = tester
            .widget<FadeTransition>(contentFadeFinder.first)
            .opacity
            .value;
        final currentWidth = tester.getRect(clipFinder.first).width;
        if (currentWidth < fullFieldWidth * 0.72) {
          sawNarrowHiddenFrames++;
          expect(
            contentOpacity,
            equals(0.0),
            reason:
                'Search field content must remain hidden while capsule is narrow '
                '(step $step, width=$currentWidth, full=$fullFieldWidth)',
          );
        } else if (contentOpacity > 0.0 && contentOpacity < 1.0) {
          sawContentFadeIn = true;
        }
      }
      await tester.pumpAndSettle();
      expect(sawNarrowHiddenFrames, greaterThanOrEqualTo(10));
      expect(sawContentFadeIn, isTrue);

      await tester.tap(closeBtn());
      await tester.pumpAndSettle();

      tester.view.physicalSize = const Size(840, 600);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 16);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ScreenshotAlbumApp(
          themeConfig: const AlbumThemeConfig(liquidGlass: null),
          controller: env.controller,
          platform: env.bridge,
        ),
      );
      await tester.pumpAndSettle();

      final widePillRect = tester.getRect(find.byType(TonalButtonGroup));
      expect(
        840.0 - widePillRect.right,
        moreOrLessEquals(ListInsets.wide.leading, epsilon: 0.5),
      );

      await tester.tap(searchBtn());
      await tester.pumpAndSettle();

      final wideLeftSortRect = tester.getRect(sortBtn());
      final wideRightCloseRect = tester.getRect(closeBtn());
      expect(
        wideRightCloseRect.right,
        moreOrLessEquals(widePillRect.right, epsilon: 0.5),
        reason: 'Open close button right edge must match closed pill right edge on >= 600dp viewports',
      );
      expect(
        wideLeftSortRect.left,
        moreOrLessEquals(ListInsets.wide.leading, epsilon: 0.5),
        reason: 'Open sort button left edge must use wide bar action inset on >= 600dp viewports',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Search open prevents half-character clipping under narrow width + scaled font, mid-close reopen, and wide asymmetric cutout',
    (tester) async {
      final env = await tester.runAsync(createMultiAppAlbum);
      addTearDown(() async {
        env!.controller.dispose();
        await env.bridge.dispose();
        if (env.root.existsSync()) env.root.deleteSync(recursive: true);
      });

      Finder searchBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.search,
        ),
        matching: find.byType(AppBarActionButton),
      );
      Finder sortBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.sort,
        ),
        matching: find.byType(AppBarActionButton),
      );
      Finder closeBtn() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == Glyphs.close,
        ),
        matching: find.byType(AppBarActionButton),
      );

      // 1. Narrow viewport (320dp) + 1.8x system font scale: content must stay hidden
      // while capsule width is narrower than prefix (41dp) + rendered hint width.
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 16);
      tester.platformDispatcher.textScaleFactorTestValue = 1.8;
      addTearDown(() {
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        tester.view.reset();
      });

      await tester.pumpWidget(
        ScreenshotAlbumApp(
          themeConfig: const AlbumThemeConfig(liquidGlass: null),
          controller: env!.controller,
          platform: env.bridge,
        ),
      );
      await tester.pumpAndSettle();

      final searchContext = tester.element(find.byType(HomeSearchBar));
      final hintPainter = TextPainter(
        text: TextSpan(
          text: '搜索应用',
          style: AppTextStyle.body.of(searchContext),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(searchContext),
      )..layout();
      final minUnclippedWidth = 41.0 + hintPainter.width;
      hintPainter.dispose();

      await tester.tap(searchBtn());
      var sawGuardedNarrowFrame = false;
      for (var step = 0; step < 50; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final clipFinder = find.ancestor(
          of: find.byType(SearchField),
          matching: find.byType(ClipRSuperellipse),
        );
        if (clipFinder.evaluate().isEmpty) continue;
        final fadeFinder = find.descendant(
          of: clipFinder.first,
          matching: find.byType(FadeTransition),
        );
        final opacity = tester
            .widget<FadeTransition>(fadeFinder.first)
            .opacity
            .value;
        final currentWidth = tester.getRect(clipFinder.first).width;
        if (currentWidth < minUnclippedWidth) {
          sawGuardedNarrowFrame = true;
          expect(
            opacity,
            equals(0.0),
            reason:
                'Scaled hint must not paint while capsule width ($currentWidth) '
                '< unclipped hint width ($minUnclippedWidth) at step $step',
          );
        }
      }
      await tester.pumpAndSettle();
      expect(sawGuardedNarrowFrame, isTrue);

      final settledFade = find.descendant(
        of: find.ancestor(
          of: find.byType(SearchField),
          matching: find.byType(ClipRSuperellipse),
        ).first,
        matching: find.byType(FadeTransition),
      );
      expect(
        tester.widget<FadeTransition>(settledFade.first).opacity.value,
        equals(1.0),
      );

      // 2. Mid-close -> re-open interruption while narrow must also never expose clipped text.
      await tester.tap(closeBtn());
      for (var step = 0; step < 30; step++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      await tester.tap(searchBtn());
      for (var step = 0; step < 50; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final clipFinder = find.ancestor(
          of: find.byType(SearchField),
          matching: find.byType(ClipRSuperellipse),
        );
        if (clipFinder.evaluate().isEmpty) continue;
        final fadeFinder = find.descendant(
          of: clipFinder.first,
          matching: find.byType(FadeTransition),
        );
        final opacity = tester
            .widget<FadeTransition>(fadeFinder.first)
            .opacity
            .value;
        final currentWidth = tester.getRect(clipFinder.first).width;
        if (currentWidth < minUnclippedWidth) {
          expect(
            opacity,
            equals(0.0),
            reason:
                'Mid-close reopen must keep hint hidden while capsule width '
                '($currentWidth) < unclipped hint width ($minUnclippedWidth)',
          );
        }
      }
      await tester.pumpAndSettle();
      await tester.tap(closeBtn());
      await tester.pumpAndSettle();

      // 3. Landscape wide viewport (>= 600dp) with asymmetric display cutout padding.
      tester.view.physicalSize = const Size(840, 420);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(
        left: 44,
        top: 24,
        right: 0,
        bottom: 16,
      );
      tester.view.viewPadding = const FakeViewPadding(
        left: 44,
        top: 24,
        right: 0,
        bottom: 16,
      );

      await tester.pumpWidget(
        ScreenshotAlbumApp(
          themeConfig: const AlbumThemeConfig(liquidGlass: null),
          controller: env.controller,
          platform: env.bridge,
        ),
      );
      await tester.pumpAndSettle();

      final closedPill = tester.getRect(find.byType(TonalButtonGroup));
      expect(
        840.0 - closedPill.right,
        moreOrLessEquals(ListInsets.wide.leading, epsilon: 0.5),
      );

      await tester.tap(searchBtn());
      await tester.pump();
      final frame1Clip = tester.getRect(
        find.ancestor(
          of: find.byType(SearchField),
          matching: find.byType(ClipRSuperellipse),
        ).first,
      );
      expect(
        frame1Clip.right,
        moreOrLessEquals(closedPill.right, epsilon: 0.5),
        reason: 'Frame-1 overlay must start aligned with closed pill right edge',
      );

      await tester.pumpAndSettle();
      final openSort = tester.getRect(sortBtn());
      final openClose = tester.getRect(closeBtn());
      expect(
        openSort.left,
        moreOrLessEquals(44.0 + ListInsets.wide.leading, epsilon: 0.5),
      );
      expect(
        openClose.right,
        moreOrLessEquals(closedPill.right, epsilon: 0.5),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
