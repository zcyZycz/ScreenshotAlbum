import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/app_sort.dart';
import 'package:screenshot_album/domain/shot.dart';
import 'package:screenshot_album/domain/shot_catalog.dart';
import 'package:screenshot_album/domain/shot_grid_model.dart';
import 'package:screenshot_album/ui/album_glyphs.dart';
import 'package:screenshot_album/ui/exact_extent_sliver.dart';
import 'package:screenshot_album/ui/glass_bar.dart';
import 'package:screenshot_album/ui/grid_flip_animator.dart';
import 'package:screenshot_album/ui/grid_page.dart';
import 'package:screenshot_album/ui/shot_grid_body.dart';
import 'package:screenshot_album/ui/trash_page.dart';

import 'test_harness.dart';

List<Shot> _buildSkewed4320Shots({required int currentYear}) {
  final shots = <Shot>[];
  var dayCursor = DateTime(currentYear, 12, 26);
  var seq = 0;

  void addDay(int count) {
    final dayStr =
        '${dayCursor.year.toString().padLeft(4, '0')}-'
        '${dayCursor.month.toString().padLeft(2, '0')}-'
        '${dayCursor.day.toString().padLeft(2, '0')}';
    for (var i = 0; i < count; i++) {
      final ts = dayCursor.millisecondsSinceEpoch + (count - i) * 1000;
      shots.add(
        Shot(
          name: 's_${seq++}.png',
          app: '微信',
          day: dayStr,
          dateText: dayStr,
          ts: ts,
          dirPath: '/tmp',
        ),
      );
    }
    dayCursor = dayCursor.subtract(const Duration(days: 1));
  }

  for (var i = 0; i < 6; i++) {
    addDay(300);
  }
  dayCursor = DateTime(currentYear - 1, 12, 31);
  for (var i = 0; i < 150; i++) {
    addDay(1);
  }
  for (var i = 0; i < 7; i++) {
    addDay(300);
  }
  addDay(270);
  assert(shots.length == 4320);
  return shots;
}

String? _readHintPillText(WidgetTester tester) {
  final pill = find.byKey(const ValueKey('scrollbarHintPill'));
  if (pill.evaluate().isEmpty) return null;
  final texts = find.descendant(of: pill, matching: find.byType(Text));
  if (texts.evaluate().isEmpty) return null;
  return tester.widget<Text>(texts.first).data;
}

Future<void> _revealScrollbarThumb(
  WidgetTester tester,
  ScrollController ctrl,
) async {
  ctrl.jumpTo(40.0);
  await tester.pump(const Duration(milliseconds: 120));
  ctrl.jumpTo(0.0);
  await tester.pump(const Duration(milliseconds: 120));
}

int _parseChineseDateOrdinal(String label, int currentYear) {
  final full = RegExp(r'^(\d{4})年(\d{1,2})月(\d{1,2})日$').firstMatch(label);
  if (full != null) {
    return int.parse(full.group(1)!) * 10000 +
        int.parse(full.group(2)!) * 100 +
        int.parse(full.group(3)!);
  }
  final cur = RegExp(r'^(\d{1,2})月(\d{1,2})日$').firstMatch(label);
  if (cur != null) {
    return currentYear * 10000 +
        int.parse(cur.group(1)!) * 100 +
        int.parse(cur.group(2)!);
  }
  throw FormatException('Unexpected scrollbar date label: $label');
}

int _bucketRank(String bucket) {
  if (bucket == '#') return 26;
  expect(bucket.length, 1);
  final code = bucket.codeUnitAt(0);
  expect(code, inInclusiveRange(0x41, 0x5A));
  return code - 0x41;
}

void main() {
  testWidgets(
    'Skewed 4320-shot grid: zero maxScrollExtent drift, strictly monotonic scrub, exact spatial-to-semantic date mapping, zero boundary flicker, and FLIP mutation invariance',
    (tester) async {
      final currentYear = DateTime.now().year;
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);

      final shots = _buildSkewed4320Shots(currentYear: currentYear);
      final layout = buildGridRows(shots);
      final scrollController = AlbumScrollController();
      addTearDown(scrollController.dispose);

      Widget buildHost(GridLayoutData activeLayout, List<Shot> activeShots) {
        return PrismApp(
          liquidGlass: null,
          builder: (context, child) => ViewScope(
            size: const Size(412, 915),
            isMobile: true,
            child: child!,
          ),
          home: PrismScaffold(
            bar: buildAlbumScaffoldBar(
              listenable: ValueNotifier<int>(0),
              titleOf: (_) => '全部来源',
            ),
            body: ShotGridBody(
              layout: activeLayout,
              shots: activeShots,
              scrollController: scrollController,
              selecting: false,
              selectedNames: const {},
              onTapShot: (_, _) {},
              onSelectionChanged: (_, {bool enterSelection = false}) {},
            ),
          ),
        );
      }

      await tester.pumpWidget(buildHost(layout, shots));
      await tester.pumpAndSettle();

      final initialMaxExtent = scrollController.position.maxScrollExtent;
      expect(initialMaxExtent, greaterThan(200000.0));

      final gridContext = tester.element(find.byType(ShotGridBody));
      final insets = gridContext.listInsets;
      final measure = MeasureScope.of(gridContext);
      final topPad = gridContext.contentTopPadding;
      final bottomSafe = gridContext.bottomInset;
      final gridW = 412.0 - insets.margin * 2;
      final tileW = (gridW - GridLayoutMetrics.tileGap * 2) / 3.0;
      final metrics = GridLayoutMetrics(
        gridWidth: gridW,
        margin: insets.margin,
        topPadding: topPad,
        tileWidth: tileW,
        tileHeight: tileW / GridLayoutMetrics.tileAspectRatio,
        headerTextHeight: math.max(
          measure.textHeight(AppTextStyle.headline),
          measure.textHeight(AppTextStyle.footnote),
        ),
        footerTextHeight: measure.textHeight(AppTextStyle.footnote),
      );
      final expectedIndex = metrics.buildExtentIndex(layout);
      final expectedMaxExtent =
          topPad +
          expectedIndex.table.totalExtent +
          bottomSafe +
          GridLayoutMetrics.bottomExtra -
          915.0;
      expect(
        initialMaxExtent,
        moreOrLessEquals(expectedMaxExtent, epsilon: 0.01),
      );

      await _revealScrollbarThumb(tester, scrollController);

      final startY = topPad + 24.0;
      final gesture = await tester.startGesture(Offset(406, startY));
      await tester.pump(const Duration(milliseconds: 8));
      await tester.pump(const Duration(milliseconds: 8));

      final downPixels = <double>[];
      final downPillYs = <double>[];
      final rightEdges = <double>[];
      final seenLabels = <String>[];

      for (var step = 0; step <= 48; step++) {
        final y = startY + step * 15.5;
        await gesture.moveTo(Offset(406, y));
        await tester.pump(const Duration(milliseconds: 8));

        final pos = scrollController.position;
        expect(
          pos.maxScrollExtent,
          moreOrLessEquals(initialMaxExtent, epsilon: 0.001),
          reason: 'maxScrollExtent must stay strictly invariant at down step $step',
        );
        downPixels.add(pos.pixels);

        final pill = find.byKey(const ValueKey('scrollbarHintPill'));
        if (pill.evaluate().isNotEmpty) {
          final rect = tester.getRect(pill);
          downPillYs.add(rect.center.dy);
          rightEdges.add(rect.right);
          final label = _readHintPillText(tester)!;
          seenLabels.add(label);

          final anchorY = computeReadingAnchorY(
            pixels: pos.pixels,
            minScrollExtent: pos.minScrollExtent,
            maxScrollExtent: pos.maxScrollExtent,
            viewportDimension: pos.viewportDimension,
            topClearance: topPad,
            bottomClearance: bottomSafe,
          );
          final rawIdx = expectedIndex.dayIndexForContentY(anchorY);
          final allowedDays = <String>{
            expectedIndex.daySections[rawIdx].day,
            if (rawIdx > 0 &&
                anchorY - expectedIndex.daySections[rawIdx].startY <= 8.5)
              expectedIndex.daySections[rawIdx - 1].day,
            if (rawIdx + 1 < expectedIndex.daySections.length &&
                expectedIndex.daySections[rawIdx].endY - anchorY <= 8.5)
              expectedIndex.daySections[rawIdx + 1].day,
          };
          final allowedLabels = {
            for (final d in allowedDays)
              ShotCatalog.formatScrollbarDateLabel(
                d,
                referenceYear: currentYear,
              ),
          };
          expect(
            allowedLabels,
            contains(label),
            reason:
                'Bubble "$label" must match reading anchor day(s) $allowedLabels at step $step (pixels=${pos.pixels})',
          );
        }
      }

      expect(downPillYs.length, greaterThan(30));
      for (var i = 1; i < downPixels.length; i++) {
        expect(
          downPixels[i],
          greaterThanOrEqualTo(downPixels[i - 1] - 0.01),
          reason: 'pixels must be strictly monotonic during downward drag',
        );
      }
      for (var i = 1; i < downPillYs.length; i++) {
        expect(
          downPillYs[i],
          greaterThanOrEqualTo(downPillYs[i - 1] - 0.01),
          reason: 'bubble center Y must be strictly monotonic during downward drag',
        );
      }
      expect(seenLabels.first, '12月26日');
      expect(
        seenLabels.last,
        ShotCatalog.formatScrollbarDateLabel(
          layout.days.last,
          referenceYear: currentYear,
        ),
      );
      expect(seenLabels.last, contains('${currentYear - 1}年'));
      final rightSpread =
          rightEdges.reduce(math.max) - rightEdges.reduce(math.min);
      expect(rightSpread, lessThan(0.01));

      final upPixels = <double>[];
      final upPillYs = <double>[];
      for (var step = 48; step >= 0; step--) {
        final y = startY + step * 15.5;
        await gesture.moveTo(Offset(406, y));
        await tester.pump(const Duration(milliseconds: 8));
        final pos = scrollController.position;
        expect(
          pos.maxScrollExtent,
          moreOrLessEquals(initialMaxExtent, epsilon: 0.001),
        );
        upPixels.add(pos.pixels);
        final pill = find.byKey(const ValueKey('scrollbarHintPill'));
        if (pill.evaluate().isNotEmpty) {
          upPillYs.add(tester.getRect(pill).center.dy);
        }
      }
      for (var i = 1; i < upPixels.length; i++) {
        expect(upPixels[i], lessThanOrEqualTo(upPixels[i - 1] + 0.01));
      }
      for (var i = 1; i < upPillYs.length; i++) {
        expect(upPillYs[i], lessThanOrEqualTo(upPillYs[i - 1] + 0.01));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      final boundarySec = expectedIndex.daySections[10];
      final usableSpan = math.max(0.0, (915.0 - bottomSafe) - topPad);
      final seamPixels =
          ((boundarySec.startY - topPad) /
                  (1.0 + usableSpan / initialMaxExtent))
              .clamp(0.0, initialMaxExtent);
      scrollController.jumpTo(seamPixels - 12.0);
      await tester.pump(const Duration(milliseconds: 120));
      scrollController.jumpTo(seamPixels);
      await tester.pump(const Duration(milliseconds: 120));
      final fractionAtSeam = seamPixels / initialMaxExtent;
      final trackTop = topPad;
      final trackBottom = 915.0 - bottomSafe;
      final thumbY =
          trackTop + fractionAtSeam * (trackBottom - trackTop - 48.0) + 24.0;
      final jitterGesture = await tester.startGesture(Offset(406, thumbY));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));

      final baselineLabel = _readHintPillText(tester);
      expect(baselineLabel, isNotNull);
      for (var k = 0; k < 16; k++) {
        scrollController.jumpTo(seamPixels + (k.isEven ? 4.0 : -4.0));
        await tester.pump();
        expect(
          _readHintPillText(tester),
          baselineLabel,
          reason: 'Micro-jitter +/-4px across day seam must not flicker bubble',
        );
      }
      await jitterGesture.up();
      await tester.pumpAndSettle();

      final mutatedShots = List<Shot>.of(shots)..removeAt(6 * 300);
      final mutatedLayout = buildGridRows(mutatedShots);
      final expectedMutatedMax =
          topPad +
          metrics.buildExtentIndex(mutatedLayout).table.totalExtent +
          bottomSafe +
          GridLayoutMetrics.bottomExtra -
          915.0;

      await tester.pumpWidget(buildHost(mutatedLayout, mutatedShots));
      await tester.pump();
      expect(
        scrollController.position.maxScrollExtent,
        moreOrLessEquals(expectedMutatedMax, epsilon: 0.01),
      );
      for (final f in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        scrollController.jumpTo(f * scrollController.position.maxScrollExtent);
        await tester.pump();
        expect(
          scrollController.position.maxScrollExtent,
          moreOrLessEquals(expectedMutatedMax, epsilon: 0.01),
        );
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'HomePage: zero maxScrollExtent drift at textScale 1.0x and 1.4x, exact preceding offset, monotonic modifiedTime dates and A-Z/# buckets, top-header first-app label, search N-apps label, and short-list quiet hide',
    (tester) async {
      final currentYear = DateTime.now().year;
      final root = Directory.systemTemp.createTempSync('album_home_scroll_inv_');
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${root.path}/Download/截图相册/回收站').createSync(recursive: true);

      final appLabels = <String, String>{};
      final customNames = <String>[
        'Alpha',
        'Apple',
        'BlueArchive',
        'B站',
        'ChatGPT',
        'DeepSeek',
        'Google',
        'Notes',
        '微信',
        '微博',
        '小红书',
        '中国银行',
        'Zoom',
        '-demo',
        '_under',
        '12306',
        '7-Eleven',
        '😀Fun',
      ];
      for (var i = 0; i < 102; i++) {
        final letter = String.fromCharCode(0x41 + (i % 26));
        customNames.add('${letter}App_${i.toString().padLeft(3, '0')}');
      }

      var dayCursor = DateTime(currentYear, 12, 26, 12);
      for (var i = 0; i < customNames.length; i++) {
        final pkg = 'com.test.app$i';
        appLabels[pkg] = customNames[i];
        if (i == 60) {
          dayCursor = DateTime(currentYear - 1, 12, 30, 12);
        }
        final dayStr =
            '${dayCursor.year.toString().padLeft(4, '0')}-'
            '${dayCursor.month.toString().padLeft(2, '0')}-'
            '${dayCursor.day.toString().padLeft(2, '0')}';
        final file = File(
          '${src.path}/Screenshot_$dayStr-10-00-${(i % 60).toString().padLeft(2, '0')}_$pkg.png',
        )..writeAsBytesSync(kValidTinyPng);
        file.setLastModifiedSync(dayCursor);
        dayCursor = dayCursor.subtract(const Duration(hours: 18));
      }

      final bridge = MockPlatformBridge(
        externalRoot: root.path,
        appLabels: appLabels,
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

      for (final textScale in [1.0, 1.4]) {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        controller.setSortOrder(AppSortOrder.modifiedTime);
        await pumpAlbumApp(
          tester,
          controller: controller,
          bridge: bridge,
        );

        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        final scrollCtrl = scrollable.widget.controller!;
        final initialMax = scrollCtrl.position.maxScrollExtent;
        expect(initialMax, greaterThan(4000.0));

        await _revealScrollbarThumb(tester, scrollCtrl);

        final homeTopPad =
            tester.element(find.byType(CustomScrollView).first).contentTopPadding;
        final startY = homeTopPad + 24.0;
        var gesture = await tester.startGesture(Offset(406, startY));
        await tester.pump(const Duration(milliseconds: 8));
        await tester.pump(const Duration(milliseconds: 8));

        final dateLabels = <String>[];
        final pixelsSeen = <double>[];
        for (var step = 0; step <= 40; step++) {
          await gesture.moveTo(Offset(406, startY + step * 18.0));
          await tester.pump(const Duration(milliseconds: 8));
          expect(
            scrollCtrl.position.maxScrollExtent,
            moreOrLessEquals(initialMax, epsilon: 0.001),
            reason: 'HomePage maxScrollExtent must not drift at textScale=$textScale',
          );
          pixelsSeen.add(scrollCtrl.position.pixels);
          final label = _readHintPillText(tester);
          if (label != null) dateLabels.add(label);
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(dateLabels, isNotEmpty);
        expect(dateLabels.first, '12月26日');
        final lastApp = controller.apps.last;
        final expectedLastDate = ShotCatalog.formatScrollbarDateFromEpochMs(
          controller.latestModifiedMsForApp(lastApp),
          referenceYear: currentYear,
        );
        expect(dateLabels.last, expectedLastDate);
        expect(dateLabels.last, contains('${currentYear - 1}年'));
        for (var i = 1; i < pixelsSeen.length; i++) {
          expect(pixelsSeen[i], greaterThanOrEqualTo(pixelsSeen[i - 1] - 0.01));
        }
        for (var i = 1; i < dateLabels.length; i++) {
          expect(
            _parseChineseDateOrdinal(dateLabels[i], currentYear),
            lessThanOrEqualTo(
              _parseChineseDateOrdinal(dateLabels[i - 1], currentYear),
            ),
            reason: 'Home modifiedTime bubble dates must be monotonically non-increasing: $dateLabels',
          );
        }

        controller.setSortOrder(AppSortOrder.name);
        await tester.pumpAndSettle();
        await _revealScrollbarThumb(tester, scrollCtrl);
        final nameMax = scrollCtrl.position.maxScrollExtent;
        expect(nameMax, moreOrLessEquals(initialMax, epsilon: 0.01));

        gesture = await tester.startGesture(Offset(406, startY));
        await tester.pump(const Duration(milliseconds: 8));
        await tester.pump(const Duration(milliseconds: 8));

        final bucketLabels = <String>[];
        for (var step = 0; step <= 40; step++) {
          await gesture.moveTo(Offset(406, startY + step * 18.0));
          await tester.pump(const Duration(milliseconds: 8));
          expect(
            scrollCtrl.position.maxScrollExtent,
            moreOrLessEquals(nameMax, epsilon: 0.001),
          );
          final label = _readHintPillText(tester);
          if (label != null) bucketLabels.add(label);
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(bucketLabels, isNotEmpty);
        expect(bucketLabels.first, 'A');
        expect(bucketLabels.last, '#');
        for (var i = 1; i < bucketLabels.length; i++) {
          expect(
            _bucketRank(bucketLabels[i]),
            greaterThanOrEqualTo(_bucketRank(bucketLabels[i - 1])),
            reason: 'Name sort buckets must be strictly monotonic A-Z then #: $bucketLabels',
          );
        }

        final searchBtn = find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == Glyphs.search,
          ),
          matching: find.byType(AppBarActionButton),
        );
        await tester.tap(searchBtn);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'App');
        await tester.pumpAndSettle();

        final searchMatches = controller.searchApps('App').length;
        expect(searchMatches, greaterThan(40));
        final searchMax = scrollCtrl.position.maxScrollExtent;
        expect(searchMax, greaterThan(500.0));

        await _revealScrollbarThumb(tester, scrollCtrl);

        gesture = await tester.startGesture(Offset(406, startY));
        await tester.pump(const Duration(milliseconds: 8));
        await tester.pump(const Duration(milliseconds: 8));
        final searchLabels = <String>[];
        for (var step = 0; step <= 20; step++) {
          await gesture.moveTo(Offset(406, startY + step * 30.0));
          await tester.pump(const Duration(milliseconds: 8));
          expect(
            scrollCtrl.position.maxScrollExtent,
            moreOrLessEquals(searchMax, epsilon: 0.001),
          );
          final label = _readHintPillText(tester);
          if (label != null) searchLabels.add(label);
        }
        await gesture.up();
        await tester.pumpAndSettle();
        expect(searchLabels, isNotEmpty);
        expect(
          searchLabels.every((l) => l == '$searchMatches 个应用'),
          isTrue,
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }

      tester.platformDispatcher.clearTextScaleFactorTestValue();
      final shortRoot = Directory.systemTemp.createTempSync('album_home_short_');
      final shortSrc = Directory('${shortRoot.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      Directory('${shortRoot.path}/Download/截图相册/回收站').createSync(recursive: true);
      File('${shortSrc.path}/Screenshot_2026-12-10-10-00-01_com.tencent.mm.png')
          .writeAsBytesSync(kValidTinyPng);
      final shortBridge = MockPlatformBridge(externalRoot: shortRoot.path);
      final shortCtrl = AlbumController(
        platform: shortBridge,
        isolateMutations: false,
      );
      await tester.runAsync(shortCtrl.initialize);
      addTearDown(() async {
        shortCtrl.dispose();
        await shortBridge.dispose();
        if (shortRoot.existsSync()) shortRoot.deleteSync(recursive: true);
      });
      await pumpAlbumApp(tester, controller: shortCtrl, bridge: shortBridge);
      final shortScroll =
          tester.state<ScrollableState>(find.byType(Scrollable).first).widget.controller!;
      expect(shortScroll.position.maxScrollExtent, 0.0);
      expect(find.byKey(const ValueKey('scrollbarHintPill')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'GridPage (single app + date filter active) and TrashPage preserve zero maxScrollExtent drift and accurate endpoints',
    (tester) async {
      final currentYear = DateTime.now().year;
      final root = Directory.systemTemp.createTempSync('album_grid_trash_inv_');
      final src = Directory('${root.path}/DCIM/Screenshots')
        ..createSync(recursive: true);
      final trash = Directory('${root.path}/Download/截图相册/回收站')
        ..createSync(recursive: true);

      for (var i = 0; i < 30; i++) {
        File(
          '${src.path}/Screenshot_$currentYear-12-26-10-${(i ~/ 60).toString().padLeft(2, '0')}-${(i % 60).toString().padLeft(2, '0')}_com.tencent.mm.png',
        ).writeAsBytesSync(kValidTinyPng);
      }
      for (var d = 1; d <= 29; d++) {
        final dt = DateTime(currentYear - 1, 12, 31).subtract(Duration(days: d));
        final day =
            '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
        File('${src.path}/Screenshot_$day-10-00-00_com.tencent.mm.png')
            .writeAsBytesSync(kValidTinyPng);
      }
      for (var d = 0; d < 25; d++) {
        final dt = DateTime(currentYear, 12, 20).subtract(Duration(days: d * 15));
        final day =
            '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
        final f = File(
          '${trash.path}/1700000000000s$d-Screenshot_$day-10-00-00_com.tencent.mm.png',
        )..writeAsBytesSync(kValidTinyPng);
        f.setLastModifiedSync(dt);
      }

      final bridge = MockPlatformBridge(externalRoot: root.path);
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

      await tester.tap(find.widgetWithText(DecorationListItem, '微信'));
      await tester.pumpAndSettle();
      expect(find.byType(GridPage), findsOneWidget);

      Future<void> verifyGridThumbScrub({
        required ScrollController scroll,
        required List<String> expectedDays,
        required double trackStartY,
        required double trackStepY,
        required String label,
      }) async {
        final maxExtent = scroll.position.maxScrollExtent;
        expect(maxExtent, greaterThan(1000.0), reason: label);
        await _revealScrollbarThumb(tester, scroll);

        final gesture = await tester.startGesture(Offset(406, trackStartY));
        await tester.pump(const Duration(milliseconds: 8));
        await tester.pump(const Duration(milliseconds: 8));

        final seen = <String>[];
        final pixels = <double>[];
        for (var step = 0; step <= 36; step++) {
          await gesture.moveTo(Offset(406, trackStartY + step * trackStepY));
          await tester.pump(const Duration(milliseconds: 8));
          expect(
            scroll.position.maxScrollExtent,
            moreOrLessEquals(maxExtent, epsilon: 0.001),
            reason: '$label maxScrollExtent must not drift at step $step',
          );
          pixels.add(scroll.position.pixels);
          final text = _readHintPillText(tester);
          if (text != null) seen.add(text);
        }
        await gesture.up();
        await tester.pumpAndSettle();

        expect(seen, isNotEmpty, reason: '$label must show hint pill');
        expect(
          seen.first,
          ShotCatalog.formatScrollbarDateLabel(
            expectedDays.first,
            referenceYear: currentYear,
          ),
          reason: '$label 0% must hit first day',
        );
        expect(
          seen.last,
          ShotCatalog.formatScrollbarDateLabel(
            expectedDays.last,
            referenceYear: currentYear,
          ),
          reason: '$label 100% must hit last day',
        );
        for (var i = 1; i < pixels.length; i++) {
          expect(pixels[i], greaterThanOrEqualTo(pixels[i - 1] - 0.01));
        }
        for (var i = 1; i < seen.length; i++) {
          expect(
            _parseChineseDateOrdinal(seen[i], currentYear),
            lessThanOrEqualTo(
              _parseChineseDateOrdinal(seen[i - 1], currentYear),
            ),
            reason: '$label dates must be monotonic: $seen',
          );
        }
      }

      final gridScroll = tester
          .widget<ShotGridBody>(find.byType(ShotGridBody))
          .scrollController;
      final gridTopPad =
          tester.element(find.byType(ShotGridBody)).contentTopPadding;
      await verifyGridThumbScrub(
        scroll: gridScroll,
        expectedDays: controller.availableDaysForApp('微信'),
        trackStartY: gridTopPad + 24.0,
        trackStepY: 20.5,
        label: 'Single-app GridPage',
      );

      final filterBtn = find.ancestor(
        of: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.calendarFilter,
        ),
        matching: find.byType(AppBarActionButton),
      );
      await tester.tap(filterBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(find.byType(Chip), findsOneWidget);
      final filteredGridBox = tester.getRect(find.byType(ShotGridBody));
      expect(
        tester.element(find.byType(ShotGridBody)).contentTopPadding,
        0.0,
      );
      gridScroll.jumpTo(0.0);
      await tester.pumpAndSettle();
      await verifyGridThumbScrub(
        scroll: gridScroll,
        expectedDays: controller.availableDaysForApp('微信'),
        trackStartY: filteredGridBox.top + 24.0,
        trackStepY: 19.0,
        label: 'Date-filtered GridPage (topPad=0)',
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      expect(find.byType(TrashPage), findsOneWidget);

      final trashScroll = tester
          .widget<ShotGridBody>(find.byType(ShotGridBody))
          .scrollController;
      final trashTopPad =
          tester.element(find.byType(ShotGridBody)).contentTopPadding;
      await verifyGridThumbScrub(
        scroll: trashScroll,
        expectedDays: controller.trashLayout.days,
        trackStartY: trashTopPad + 24.0,
        trackStepY: 20.5,
        label: 'TrashPage',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ShotGridBody mid-scrub viewport width resize and extreme shrink (4320 -> 1 -> 0) keep hint pill synchronized and crash-free',
    (tester) async {
      final currentYear = DateTime.now().year;
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(top: 32, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 32, bottom: 24);
      addTearDown(tester.view.reset);

      final shots = _buildSkewed4320Shots(currentYear: currentYear);
      final layout = buildGridRows(shots);
      final scrollController = AlbumScrollController();
      addTearDown(scrollController.dispose);

      Widget buildHost(GridLayoutData activeLayout, List<Shot> activeShots, Size size) {
        return PrismApp(
          liquidGlass: null,
          builder: (context, child) => ViewScope(
            size: size,
            isMobile: true,
            child: child!,
          ),
          home: PrismScaffold(
            bar: buildAlbumScaffoldBar(
              listenable: ValueNotifier<int>(0),
              titleOf: (_) => '全部来源',
            ),
            body: ShotGridBody(
              layout: activeLayout,
              shots: activeShots,
              scrollController: scrollController,
              selecting: false,
              selectedNames: const {},
              onTapShot: (_, _) {},
              onSelectionChanged: (_, {bool enterSelection = false}) {},
            ),
          ),
        );
      }

      await tester.pumpWidget(buildHost(layout, shots, const Size(412, 915)));
      await tester.pumpAndSettle();

      await _revealScrollbarThumb(tester, scrollController);
      final topPad = tester.element(find.byType(ShotGridBody)).contentTopPadding;
      final startY = topPad + 24.0;
      final gesture = await tester.startGesture(Offset(406, startY));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      for (var step = 1; step <= 20; step++) {
        await gesture.moveTo(Offset(406, startY + step * 18.0));
        await tester.pump(const Duration(milliseconds: 8));
      }
      final labelBeforeResize = _readHintPillText(tester);
      expect(labelBeforeResize, isNotNull);

      tester.view.physicalSize = const Size(640, 915);
      await tester.pumpWidget(buildHost(layout, shots, const Size(640, 915)));

      final gridContext = tester.element(find.byType(ShotGridBody));
      final insets = gridContext.listInsets;
      final measure = MeasureScope.of(gridContext);
      final gridW640 = 640.0 - insets.margin * 2;
      final tileW640 = (gridW640 - GridLayoutMetrics.tileGap * 2) / 3.0;
      final metrics640 = GridLayoutMetrics(
        gridWidth: gridW640,
        margin: insets.margin,
        topPadding: gridContext.contentTopPadding,
        tileWidth: tileW640,
        tileHeight: tileW640 / GridLayoutMetrics.tileAspectRatio,
        headerTextHeight: math.max(
          measure.textHeight(AppTextStyle.headline),
          measure.textHeight(AppTextStyle.footnote),
        ),
        footerTextHeight: measure.textHeight(AppTextStyle.footnote),
      );
      final index640 = metrics640.buildExtentIndex(layout);
      final pos640 = scrollController.position;
      final anchor640 = computeReadingAnchorY(
        pixels: pos640.pixels,
        minScrollExtent: pos640.minScrollExtent,
        maxScrollExtent: pos640.maxScrollExtent,
        viewportDimension: pos640.viewportDimension,
        topClearance: gridContext.contentTopPadding,
        bottomClearance: gridContext.bottomInset,
      );
      final expectedDay640 =
          index640.daySections[index640.dayIndexForContentY(anchor640)].day;
      final expectedLabel640 = ShotCatalog.formatScrollbarDateLabel(
        expectedDay640,
        referenceYear: currentYear,
      );
      expect(
        _readHintPillText(tester),
        expectedLabel640,
        reason:
            'Hint pill must immediately match new 640px geometry on the resize frame (not stale 412px metrics)',
      );

      final withoutCurrentDay = [
        for (final s in shots)
          if (s.day != expectedDay640) s,
      ];
      final withoutDayLayout = buildGridRows(withoutCurrentDay);
      await tester.pumpWidget(
        buildHost(withoutDayLayout, withoutCurrentDay, const Size(640, 915)),
      );
      await tester.pump();
      final postDeleteLabel = _readHintPillText(tester);
      expect(postDeleteLabel, isNotNull);
      expect(
        postDeleteLabel,
        isNot(expectedLabel640),
        reason: 'Deleted day must not linger in scrollbar hint pill',
      );

      await gesture.up();
      await tester.pumpAndSettle();

      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pump();
      final singleShot = [shots.first];
      final singleLayout = buildGridRows(singleShot);
      await tester.pumpWidget(
        buildHost(singleLayout, singleShot, const Size(640, 915)),
      );
      await tester.pumpAndSettle();
      expect(scrollController.position.maxScrollExtent, 0.0);
      expect(scrollController.position.pixels, 0.0);

      await tester.pumpWidget(
        buildHost(GridLayoutData.empty, const [], const Size(640, 915)),
      );
      await tester.pumpAndSettle();
      expect(scrollController.position.maxScrollExtent, 0.0);
      expect(tester.takeException(), isNull);
    },
  );

  test('ExtentPrefixTable handles empty, single, zero/non-finite extents, and exact boundary lookups', () {
    expect(ExtentPrefixTable.empty.count, 0);
    expect(ExtentPrefixTable.empty.isEmpty, isTrue);
    expect(ExtentPrefixTable.empty.totalExtent, 0.0);
    expect(ExtentPrefixTable.empty.offsetOf(0), 0.0);
    expect(ExtentPrefixTable.empty.extentOf(0), 0.0);
    expect(ExtentPrefixTable.empty.indexForOffset(10.0), 0);

    final table = ExtentPrefixTable.fromExtents([
      100.0,
      0.0,
      -5.0,
      double.nan,
      double.infinity,
      50.0,
    ]);
    expect(table.count, 6);
    expect(table.totalExtent, 150.0);
    expect(table.offsetOf(0), 0.0);
    expect(table.offsetOf(1), 100.0);
    expect(table.offsetOf(5), 100.0);
    expect(table.offsetOf(6), 150.0);
    expect(table.indexForOffset(-10.0), 0);
    expect(table.indexForOffset(0.0), 0);
    expect(table.indexForOffset(99.9), 0);
    expect(table.indexForOffset(100.0), 5);
    expect(table.indexForOffset(149.9), 5);
    expect(table.indexForOffset(150.0), 5);
    expect(table.indexForOffset(999.0), 5);
  });
}
