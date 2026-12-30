import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/image_dimensions.dart';
import 'package:screenshot_album/theme/album_theme_config.dart';
import 'package:screenshot_album/ui/album_visual_tokens.dart';
import 'package:screenshot_album/ui/card_flow_backdrop.dart';
import 'package:screenshot_album/ui/card_flow_card.dart';
import 'package:screenshot_album/ui/card_flow_page.dart';
import 'package:screenshot_album/ui/edge_to_edge.dart';
import 'package:screenshot_album/ui/gallery_transition.dart';
import 'package:screenshot_album/ui/glass_bar.dart';
import 'package:screenshot_album/ui/grid_flip_animator.dart';
import 'package:screenshot_album/ui/motion_physics.dart';
import 'package:screenshot_album/ui/shot_image.dart';
import 'package:screenshot_album/ui/viewer_page.dart';

import 'test_harness.dart';

List<int> _makePngHeader(int width, int height) {
  final bytes = Uint8List.fromList(kValidTinyPng);
  ByteData.sublistView(bytes)
    ..setUint32(16, width)
    ..setUint32(20, height);
  return bytes;
}

Future<void> _cleanupEnv(
  ({
    MockPlatformBridge bridge,
    AlbumController controller,
    Directory root,
    Directory src,
    Directory trash,
  })
  env,
) async {
  env.controller.dispose();
  await env.bridge.dispose();
  PaintingBinding.instance.imageCache.clear();
  ImageDimensions.clearCache();
  for (var attempt = 0; attempt < 10 && env.root.existsSync(); attempt++) {
    try {
      env.root.deleteSync(recursive: true);
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

void main() {
  test('OneEuroFilter2D damps slow 120Hz jitter while keeping fast flicks responsive', () {
    final filter = OneEuroFilter2D(minCutoff: 3.4, beta: 0.05);
    filter.reset(Offset.zero, 0);

    var maxJitterOut = 0.0;
    for (var i = 1; i <= 40; i++) {
      final raw = Offset(i.isEven ? 2.5 : -2.5, i.isEven ? -2.5 : 2.5);
      final out = filter.filter(raw, i * 8333);
      if (i > 10) {
        maxJitterOut = math.max(maxJitterOut, out.dx.abs());
      }
    }
    expect(maxJitterOut, lessThan(1.25));

    filter.reset(Offset.zero, 0);
    var lastOut = Offset.zero;
    const stepPerFrame = 18.0;
    for (var i = 1; i <= 20; i++) {
      final raw = Offset(0, -stepPerFrame * i);
      lastOut = filter.filter(raw, i * 8333);
    }
    const expected = -stepPerFrame * 20;
    expect((lastOut.dy - expected).abs(), lessThan(expected.abs() * 0.15));
  });

  testWidgets(
    'CardFlow left and right neighbors never single-frame teleport on mixed-aspect delete and Undo (8ms steps)',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 0, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await tester.runAsync(() async {
        final specs = [
          ('Screenshot_2026-12-10-12-00-04-000_com.test.a.png', 900, 2000),
          ('Screenshot_2026-12-10-12-00-03-000_com.test.a.png', 2000, 900),
          ('Screenshot_2026-12-10-12-00-02-000_com.test.a.png', 900, 2000),
          ('Screenshot_2026-12-10-12-00-01-000_com.test.a.png', 2000, 900),
        ];
        for (final (name, w, h) in specs) {
          File('${env!.src.path}/$name').writeAsBytesSync(
            _makePngHeader(w, h),
          );
        }
        await env!.controller.refresh();
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).at(1));
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      final leftShot = env.controller.all[0];
      final rightShot = env.controller.all[2];
      final leftCardFinder = find.byKey(
        ValueKey('card_flow_card_${leftShot.file.path}'),
      );
      final rightCardFinder = find.byKey(
        ValueKey('card_flow_card_${rightShot.file.path}'),
      );
      expect(leftCardFinder, findsOneWidget);
      expect(rightCardFinder, findsOneWidget);

      final leftBefore = tester.getCenter(leftCardFinder).dx;
      final rightBefore = tester.getCenter(rightCardFinder).dx;

      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -240),
        1600,
      );

      var prevLeftX = leftBefore;
      var prevRightX = rightBefore;
      var maxLeftStep = 0.0;
      var maxRightStep = 0.0;
      double? firstLeftDelta;

      for (var step = 0; step < 70; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final curLeftX = tester.getCenter(leftCardFinder).dx;
        final curRightX = tester.getCenter(rightCardFinder).dx;
        final leftDelta = (curLeftX - prevLeftX).abs();
        final rightDelta = (curRightX - prevRightX).abs();
        firstLeftDelta ??= leftDelta;
        if (leftDelta > maxLeftStep) maxLeftStep = leftDelta;
        if (rightDelta > maxRightStep) maxRightStep = rightDelta;
        prevLeftX = curLeftX;
        prevRightX = curRightX;
      }

      expect(firstLeftDelta!, lessThan(3.0));
      expect(maxLeftStep, lessThan(4.0));
      expect(maxRightStep, lessThan(36.0));
      expect((prevLeftX - leftBefore).abs(), greaterThan(5.0));

      final leftBeforeUndo = tester.getCenter(leftCardFinder).dx;
      await tester.tap(find.text('撤回'));

      prevLeftX = leftBeforeUndo;
      var maxUndoLeftStep = 0.0;
      double? firstUndoLeftDelta;
      for (var step = 0; step < 70; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final curLeftX = tester.getCenter(leftCardFinder).dx;
        final d = (curLeftX - prevLeftX).abs();
        firstUndoLeftDelta ??= d;
        if (d > maxUndoLeftStep) maxUndoLeftStep = d;
        prevLeftX = curLeftX;
      }

      expect(firstUndoLeftDelta!, lessThan(3.0));
      expect(maxUndoLeftStep, lessThan(4.0));
      expect((prevLeftX - leftBefore).abs(), lessThan(2.0));
    },
  );

  testWidgets(
    'Cross-group multi-select deletion animates on 2nd consecutive delete with smooth 8ms header and tile reflow',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 0, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await tester.runAsync(() async {
        final days = ['2026-12-12', '2026-12-11', '2026-12-10'];
        var seq = 0;
        for (final day in days) {
          for (var i = 0; i < 3; i++) {
            final name =
                'Screenshot_$day-12-00-${(50 - seq).toString().padLeft(2, '0')}-000_com.test.a.png';
            File('${env!.src.path}/$name').writeAsBytesSync(
              _makePngHeader(1080, 1920),
            );
            seq++;
          }
        }
        await env!.controller.refresh();
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.runAsync(
        () => env.controller.moveSingleToTrash(env.controller.all.first),
      );
      await tester.pumpAndSettle();

      final day3HeaderFinder = find.text('12月10日 周四');
      expect(day3HeaderFinder, findsOneWidget);
      final day3BeforeTop = tester.getTopLeft(day3HeaderFinder).dy;

      final toDelete = <String>{
        env.controller.all[0].name,
        env.controller.all[1].name,
        env.controller.all[2].name,
        env.controller.all[3].name,
        env.controller.all[4].name,
      };
      await tester.runAsync(() => env.controller.moveToTrash(toDelete));

      final samples = <double>[];
      for (var step = 0; step < 55; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        if (day3HeaderFinder.evaluate().isNotEmpty) {
          samples.add(tester.getTopLeft(day3HeaderFinder).dy);
        }
      }

      expect(samples.length, greaterThan(20));
      final finalTop = samples.last;
      expect(day3BeforeTop - finalTop, greaterThan(120.0));
      expect((samples.first - day3BeforeTop).abs(), lessThan(45.0));
      expect(samples[3], greaterThan(finalTop + 20.0));

      var maxStep = 0.0;
      for (var i = 1; i < samples.length; i++) {
        final d = (samples[i] - samples[i - 1]).abs();
        if (d > maxStep) maxStep = d;
      }
      expect(maxStep, lessThan(48.0));
    },
  );

  testWidgets(
    'Glass bar buttons keep 1:1 circular geometry, use LiquidGlassFade, and card sits at optical center',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      final cfBar = find.byType(AlbumOverlayBar);
      expect(cfBar, findsOneWidget);
      expect(
        find.ancestor(of: cfBar, matching: find.byType(LiquidGlassFade)),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.ancestor(of: cfBar, matching: find.byType(Opacity)),
        findsNothing,
      );

      final buttons = find.descendant(
        of: cfBar,
        matching: find.byType(AppBarActionButton),
      );
      expect(buttons, findsNWidgets(2));
      for (final el in buttons.evaluate()) {
        final box = el.renderObject! as RenderBox;
        expect((box.size.width - box.size.height).abs(), lessThan(0.5));
        expect(box.size.width, closeTo(44.0, 0.5));
      }

      const viewport = Size(390, 844);
      const pad = EdgeInsets.zero;
      final geometricMid =
          (CardFlowGeometry.topContentBound(pad) +
              CardFlowGeometry.progressSectionTop(viewport, pad)) /
          2.0;
      final cardRect = CardFlowGeometry.computeCardRect(
        viewport,
        pad,
        env.controller.all.first,
      );
      expect(cardRect.center.dy, lessThan(geometricMid - 12.0));
      expect(
        cardRect.top,
        greaterThanOrEqualTo(CardFlowGeometry.topContentBound(pad) - 0.5),
      );

      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      final vwBar = find.descendant(
        of: find.byType(ViewerPage),
        matching: find.byType(AlbumOverlayBar),
      );
      expect(vwBar, findsOneWidget);
      expect(
        find.ancestor(of: vwBar, matching: find.byType(LiquidGlassFade)),
        findsAtLeastNWidgets(1),
      );
      expect(
        find.ancestor(of: vwBar, matching: find.byType(Opacity)),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Viewer top bar paints above expanding transition shuttle during CardFlow -> Viewer open',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));

      expect(find.byType(ViewerPage), findsOneWidget);
      final viewerBarObj = tester.renderObject(
        find.descendant(
          of: find.byType(ViewerPage),
          matching: find.byType(AlbumOverlayBar),
        ),
      );
      final shuttlePhotoObjs = [
        for (final el in find.byType(ProgressiveShotImage).evaluate())
          if (find
              .ancestor(
                of: find.byElementPredicate((e) => e == el),
                matching: find.byType(ViewerPage),
              )
              .evaluate()
              .isEmpty)
            if (find
                .ancestor(
                  of: find.byElementPredicate((e) => e == el),
                  matching: find.byType(CardFlowPage),
                )
                .evaluate()
                .isEmpty)
              el.renderObject!,
      ];
      expect(shuttlePhotoObjs, hasLength(1));

      List<RenderObject> ancestorsOf(RenderObject node) {
        final list = <RenderObject>[];
        RenderObject? cur = node;
        while (cur != null) {
          list.add(cur);
          cur = cur.parent;
        }
        return list;
      }

      final barChain = ancestorsOf(viewerBarObj);
      final shuttleChain = ancestorsOf(shuttlePhotoObjs.single);
      RenderStack? sharedStack;
      RenderBox? barChild;
      RenderBox? shuttleChild;
      for (var i = 1; i < barChain.length; i++) {
        final candidate = barChain[i];
        if (candidate is RenderStack) {
          final shuttleIdx = shuttleChain.indexOf(candidate);
          if (shuttleIdx > 0) {
            sharedStack = candidate;
            barChild = barChain[i - 1] as RenderBox;
            shuttleChild = shuttleChain[shuttleIdx - 1] as RenderBox;
            break;
          }
        }
      }
      expect(sharedStack, isNotNull);

      var paintIndex = 0;
      int? barPaintIndex;
      int? shuttlePaintIndex;
      RenderBox? child = sharedStack!.firstChild;
      while (child != null) {
        if (identical(child, barChild)) barPaintIndex = paintIndex;
        if (identical(child, shuttleChild)) shuttlePaintIndex = paintIndex;
        paintIndex++;
        child = (child.parentData! as StackParentData).nextSibling;
      }
      expect(barPaintIndex, isNotNull);
      expect(shuttlePaintIndex, isNotNull);
      expect(barPaintIndex!, greaterThan(shuttlePaintIndex!));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'DarkChromeScope balances dark chrome depth across Grid -> CardFlow -> Viewer -> Grid without leaking',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pumpAndSettle();
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 2);

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.pop();
      await tester.pump(const Duration(milliseconds: 16));
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);
      await tester.pumpAndSettle();
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      nav.pop();
      await tester.pump(const Duration(milliseconds: 16));
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      await tester.pumpAndSettle();
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
    },
  );

  testWidgets(
    'CardFlow horizontal drag tracks finger closely without double-filter attenuation',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      final cardFinder = find.byKey(
        ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
      );
      final startX = tester.getCenter(cardFinder).dx;
      final stageCenter = tester.getCenter(
        find.byKey(const ValueKey('card_flow_stage')),
      );

      final gesture = await tester.startGesture(stageCenter);
      for (var i = 0; i < 12; i++) {
        await gesture.moveBy(const Offset(-10, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final draggedX = tester.getCenter(cardFinder).dx;
      final travel = startX - draggedX;
      await gesture.up();
      await tester.pumpAndSettle();

      expect(travel, greaterThan(90.0));
      expect(travel, lessThan(135.0));
    },
  );

  testWidgets(
    'CardFlowBackdropController preserves interactive blur scale on release and returns immediately to normal on endSession',
    (tester) async {
      late BuildContext captured;
      final backdrop = CardFlowBackdropController();
      addTearDown(backdrop.dispose);

      const themeConfig = AlbumThemeConfig();
      await tester.pumpWidget(
        PrismApp(
          theme: themeConfig.buildTheme(Brightness.light),
          darkTheme: themeConfig.buildTheme(Brightness.dark),
          builder: (ctx, child) {
            captured = ctx;
            return child!;
          },
          home: const SizedBox.expand(),
        ),
      );

      final sessionId = backdrop.beginSession(captured);
      expect(backdrop.phase, GridBackdropPhase.inFlight);
      expect(backdrop.inFlightBlurScale, 1.0);

      backdrop.onFlightChanged(false);
      backdrop.setInteractiveDismissFactor(0.42);
      expect(backdrop.phase, GridBackdropPhase.interactiveDismiss);

      backdrop.onFlightChanged(true);
      expect(backdrop.phase, GridBackdropPhase.inFlight);
      expect(backdrop.inFlightBlurScale, closeTo(0.42, 1e-6));

      backdrop.endSession(sessionId: sessionId);
      expect(backdrop.phase, GridBackdropPhase.normal);
      expect(backdrop.inFlightBlurScale, 1.0);
    },
  );

  testWidgets(
    'GalleryTransitionRoute renders immediately on frame 1 and reverses cleanly on mid-flight back interruption',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pump(const Duration(milliseconds: 8));
      expect(find.byType(CardFlowPage), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 72));
      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.maybePop();

      for (var i = 0; i < 65; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(find.byType(CardFlowPage), findsNothing);
      expect(find.text('全部来源'), findsOneWidget);
    },
  );

  test(
    'computeScrollTargetForRect preserves scroll offset for partially clipped bottom or top tiles',
    () {
      final bottomClipped = computeScrollTargetForRect(
        contentRect: const Rect.fromLTWH(16, 790, 110, 145),
        currentOffset: 0.0,
        viewportHeight: 844.0,
        maxScrollExtent: 2000.0,
        topBarOverlap: 104.0,
        bottomSafe: 24.0,
      );
      expect(bottomClipped, 0.0);

      final topClipped = computeScrollTargetForRect(
        contentRect: const Rect.fromLTWH(16, 40, 110, 145),
        currentOffset: 0.0,
        viewportHeight: 844.0,
        maxScrollExtent: 2000.0,
        topBarOverlap: 104.0,
        bottomSafe: 24.0,
      );
      expect(topClipped, 0.0);

      final fullyOffscreen = computeScrollTargetForRect(
        contentRect: const Rect.fromLTWH(16, 1400, 110, 145),
        currentOffset: 0.0,
        viewportHeight: 844.0,
        maxScrollExtent: 2000.0,
        topBarOverlap: 104.0,
        bottomSafe: 24.0,
      );
      expect(fullyOffscreen, greaterThan(500.0));
    },
  );

  test(
    'PhotoCardSurface shadow and border helpers interpolate monotonically from 0 to 1',
    () {
      expect(PhotoCardSurface.shadowsFor(0.0), isEmpty);
      expect(PhotoCardSurface.borderFor(0.0), isNull);

      final mid = PhotoCardSurface.shadowsFor(0.5);
      final full = PhotoCardSurface.shadowsFor(1.0);
      expect(mid, hasLength(2));
      expect(full, hasLength(2));
      expect(mid.first.blurRadius, closeTo(full.first.blurRadius * 0.5, 1e-6));
      expect(PhotoCardSurface.borderFor(1.0), isNotNull);
    },
  );

  testWidgets(
    'Source grid tile stays occluded throughout CardFlow lifetime, tracks active card, and restores on return',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final firstPath = env.controller.all[0].file.path;
      final secondPath = env.controller.all[1].file.path;

      bool isGridTileHidden(String path) {
        final match = find.byWidgetPredicate(
          (w) => w is HiddenPathVisibility && w.shotPath == path,
          skipOffstage: false,
        );
        for (final el in match.evaluate()) {
          final w = el.widget as HiddenPathVisibility;
          if (w.hiddenPathListenable?.value == path) return true;
        }
        return false;
      }

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(isGridTileHidden(firstPath), isTrue);

      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(-260, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(isGridTileHidden(firstPath), isFalse);
      expect(isGridTileHidden(secondPath), isTrue);

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.maybePop();
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
      expect(isGridTileHidden(secondPath), isFalse);
    },
  );

  testWidgets(
    'Mid-pop Viewer -> CardFlow swipe-up delete interrupts closing flight cleanly without double-card overlap',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      final firstPath = env.controller.all[0].file.path;
      final secondPath = env.controller.all[1].file.path;

      await tester.tap(find.byKey(ValueKey('card_flow_card_$firstPath')));
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.pop();
      await tester.pump(const Duration(milliseconds: 64));

      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -260),
        1600,
      );
      await tester.pumpAndSettle();

      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(find.text('撤回'), findsOneWidget);
      final nextCard = find.byKey(ValueKey('card_flow_card_$secondPath'));
      expect(nextCard, findsOneWidget);
      expect(tester.getCenter(nextCard).dx, closeTo(195.0, 2.0));
    },
  );

  testWidgets(
    'DateRangeFilter wheel disables split-clip opacity and uses concentric transparent superellipse focus ring',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('时间范围筛选'));
      await tester.pumpAndSettle();

      final wheels = tester.widgetList<ListWheelScrollView>(
        find.byType(ListWheelScrollView),
      );
      expect(wheels.length, 6);
      for (final wheel in wheels) {
        expect(wheel.overAndUnderCenterOpacity, 1.0);
      }

      final yearWheel = find.byKey(const ValueKey('from_year'));
      await tester.tap(yearWheel);
      await tester.pumpAndSettle();

      expect(find.byType(EditableText), findsOneWidget);
      final focusContainer = tester.widget<Container>(
        find.ancestor(
          of: find.byType(EditableText),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Container &&
                w.decoration is ShapeDecoration &&
                (w.decoration! as ShapeDecoration).shape
                    is RoundedSuperellipseBorder,
          ),
        ),
      );
      final dec = focusContainer.decoration! as ShapeDecoration;
      expect(dec.color, isNull);
      final shape = dec.shape as RoundedSuperellipseBorder;
      expect(
        shape.borderRadius,
        BorderRadius.circular(AlbumVisualTokens.dateWheelInputRadius),
      );
      expect(dec.shadows, isNotEmpty);
      expect(dec.shadows!.first.blurStyle, BlurStyle.outer);
    },
  );

  testWidgets(
    'DarkChromeScope and AlbumOverlayBar release dark status bar style immediately on route reverse before dispose',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      final barRegionsBefore = tester
          .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.descendant(
              of: find.byType(CardFlowPage),
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            ),
          )
          .toList();
      expect(barRegionsBefore, isNotEmpty);
      expect(
        barRegionsBefore.every(
          (r) => r.value.statusBarIconBrightness == Brightness.light,
        ),
        isTrue,
      );

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.pop();
      await tester.pump(const Duration(milliseconds: 24));

      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      final barRegionsDuringPop = tester
          .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.descendant(
              of: find.byType(CardFlowPage),
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            ),
          )
          .toList();
      expect(barRegionsDuringPop, isNotEmpty);
      expect(
        barRegionsDuringPop.every(
          (r) => r.value.statusBarIconBrightness == Brightness.dark,
        ),
        isTrue,
      );

      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
    },
  );

  testWidgets(
    'Nested DarkChromeScope keeps status bar icons light on every frame of Viewer -> CardFlow pop and switches dark only on CardFlow -> Grid pop',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 2);

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.pop();

      for (var step = 0; step < 45; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);
        final rootEdgeRegion = tester
            .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
              find.descendant(
                of: find.byType(EdgeToEdgeOverlay),
                matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
              ),
            )
            .first;
        final viewerRegions = tester
            .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
              find.descendant(
                of: find.byType(ViewerPage),
                matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
              ),
            )
            .toList();
        final cardFlowRegions = tester
            .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
              find.descendant(
                of: find.byType(CardFlowPage),
                matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
              ),
            )
            .toList();
        final activeRegions = [
          rootEdgeRegion,
          ...viewerRegions,
          ...cardFlowRegions,
        ];
        expect(activeRegions, isNotEmpty);
        for (final region in activeRegions) {
          expect(
            region.value.statusBarIconBrightness,
            Brightness.light,
            reason:
                'Frame $step of Viewer -> CardFlow pop must keep white status bar icons while CardFlow DarkChromeScope is active',
          );
        }
      }

      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      nav.pop();
      await tester.pump(const Duration(milliseconds: 16));
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      final cardFlowRegions = tester
          .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.descendant(
              of: find.byType(CardFlowPage),
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            ),
          )
          .toList();
      expect(cardFlowRegions, isNotEmpty);
      expect(
        cardFlowRegions.every(
          (r) => r.value.statusBarIconBrightness == Brightness.dark,
        ),
        isTrue,
      );
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Multi-select exit animates trailing action cluster smoothly instead of 1-frame snap',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.longPress(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('移入回收站'), findsOneWidget);
      expect(find.byTooltip('时间范围筛选'), findsNothing);

      await tester.tap(find.byTooltip('取消选择'));
      await tester.pump(const Duration(milliseconds: 48));
      expect(find.byTooltip('移入回收站'), findsOneWidget);
      expect(find.byTooltip('时间范围筛选'), findsNothing);

      await tester.pumpAndSettle();
      expect(find.byTooltip('移入回收站'), findsNothing);
      expect(find.byTooltip('时间范围筛选'), findsOneWidget);
    },
  );

  testWidgets(
    'CardFlow to Viewer shuttle paints cached card bitmap on frame 1 without blank flicker when thumbnail is absent and viewer decode is cold',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final shot = env.controller.all.first;
      final cache = PaintingBinding.instance.imageCache;

      await tester.runAsync(() async {
        final ctx = tester.element(find.byType(Navigator).last);
        final viewport = MediaQuery.sizeOf(ctx);
        final padding = MediaQuery.paddingOf(ctx);
        final dpr = MediaQuery.devicePixelRatioOf(ctx);
        final cardRect = CardFlowGeometry.computeCardRect(
          viewport,
          padding,
          shot,
        );
        final cardDecode = CardFlowGeometry.cardDecodeSize(cardRect.size, dpr);
        final cardProvider = ShotImageProviders.sized(
          shot.file,
          width: cardDecode.width,
          height: cardDecode.height,
        );
        Object? cardKey;
        await cardProvider.obtainKey(ImageConfiguration.empty).then((k) {
          cardKey = k;
        });
        cache.evict(cardKey!, includeLive: true);
        await precacheImage(cardProvider, ctx);
      });

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      final cardFlowDecodedBeforeTap = tester
          .widgetList<RawImage>(
            find.descendant(
              of: find.byKey(ValueKey('card_flow_card_${shot.file.path}')),
              matching: find.byType(RawImage),
            ),
          )
          .where((img) => img.image != null)
          .toList();
      expect(
        cardFlowDecodedBeforeTap,
        isNotEmpty,
        reason: 'CardFlow card must be decoded in ImageCache before tap',
      );

      final viewerProvider = ShotImageProviders.viewer(shot.file);
      Object? viewerKey;
      await viewerProvider.obtainKey(ImageConfiguration.empty).then((k) {
        viewerKey = k;
      });
      cache.evict(viewerKey!, includeLive: true);
      expect(cache.statusForKey(viewerKey!).keepAlive, isFalse);

      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${shot.file.path}')),
      );
      await tester.pump(const Duration(milliseconds: 8));

      final cardFlowVisibleCards = tester
          .widgetList<Visibility>(
            find.descendant(
              of: find.byType(CardFlowPage),
              matching: find.byType(Visibility),
            ),
          )
          .where((v) => !v.visible)
          .toList();
      expect(cardFlowVisibleCards, isNotEmpty);

      final shuttleProgressive = tester
          .widgetList<ProgressiveShotImage>(find.byType(ProgressiveShotImage))
          .where(
            (w) =>
                w.shot.file.path == shot.file.path &&
                w.decodeWidth == ShotImageProviders.viewerDecodeSize.width &&
                w.decodeHeight == ShotImageProviders.viewerDecodeSize.height,
          )
          .toList();
      expect(shuttleProgressive, isNotEmpty);

      final viewerProgressiveRaw = tester
          .widgetList<RawImage>(
            find.descendant(
              of: find.byWidgetPredicate(
                (w) =>
                    w is ProgressiveShotImage &&
                    w.shot.file.path == shot.file.path &&
                    w.decodeWidth == ShotImageProviders.viewerDecodeSize.width,
              ),
              matching: find.byType(RawImage),
            ),
          )
          .where((img) => img.image != null)
          .toList();
      expect(
        viewerProgressiveRaw,
        isNotEmpty,
        reason:
            'Shuttle ProgressiveShotImage must synchronously paint the cached CardFlow bitmap on frame 1 instead of flashing hollow/blank while viewerDecodeSize decodes',
      );

      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'ProgressiveShotImage falls back to cached viewer bitmap when card decode is cold and evictKnown clears tracked sizes',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 1, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      final shot = env!.controller.all.first;
      final cache = PaintingBinding.instance.imageCache;
      final viewerProvider = ShotImageProviders.viewer(shot.file);
      final cardProvider = ShotImageProviders.sized(
        shot.file,
        width: 720,
        height: 1440,
      );

      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox.shrink(),
        ),
      );

      await tester.runAsync(() async {
        final ctx = tester.element(find.byType(SizedBox));
        await precacheImage(viewerProvider, ctx);
      });
      expect(ShotImageProviders.isReadyInCache(viewerProvider, cache), isTrue);
      expect(ShotImageProviders.isReadyInCache(cardProvider, cache), isFalse);

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: ProgressiveShotImage(
            shot: shot,
            decodeWidth: 720,
            decodeHeight: 1440,
          ),
        ),
      );

      final rendered = tester
          .widgetList<RawImage>(find.byType(RawImage))
          .where((img) => img.image != null)
          .toList();
      expect(
        rendered,
        isNotEmpty,
        reason:
            'Card ProgressiveShotImage must fall back synchronously to cached viewer bitmap when cardDecodeSize is cold',
      );

      await tester.runAsync(() async {
        final ctx = tester.element(find.byType(ProgressiveShotImage));
        Object? cardKey;
        await cardProvider.obtainKey(ImageConfiguration.empty).then((k) {
          cardKey = k;
        });
        cache.evict(cardKey!, includeLive: true);
        await precacheImage(cardProvider, ctx);
      });
      expect(ShotImageProviders.isReadyInCache(cardProvider, cache), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      ShotImageProviders.evictKnown(cache, shot.file.path);
      expect(ShotImageProviders.isReadyInCache(viewerProvider, cache), isFalse);
      expect(ShotImageProviders.isReadyInCache(cardProvider, cache), isFalse);
    },
  );

  testWidgets(
    'CardFlow rapid double-back (56ms) pops cleanly to HomePage with zero orphan shuttle, zero backdrop blur, and zero dark chrome leak',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 2),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      Finder backButtons() => find.ancestor(
        of: find.byWidgetPredicate(
          (w) =>
              w is GlyphIcon &&
              w.glyph == Glyphs.backFor(TargetPlatform.android),
        ),
        matching: find.byType(AppBarActionButton),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(CardFlowPage),
          matching: backButtons(),
        ),
      );
      for (var i = 0; i < 7; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(find.byType(CardFlowPage), findsOneWidget);

      await tester.tap(backButtons().first);
      for (var i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 8));
        expect(
          find.byType(CardFlowPage),
          findsNothing,
          reason:
              'CardFlowPage route must be aborted immediately on GridPage pop (step $i)',
        );
        expect(
          find.byType(CardFlowBackdropOverlay),
          findsNothing,
          reason:
              'CardFlowBackdropOverlay must not linger over HomePage (step $i)',
        );
        expect(
          EdgeToEdgeOverlay.debugDarkChromeDepth,
          0,
          reason: 'DarkChromeScope must stay released (step $i)',
        );
        final backdropHosts = tester.widgetList<CardFlowBackdropHost>(
          find.byType(CardFlowBackdropHost),
        );
        for (final host in backdropHosts) {
          expect(host.controller.phase, GridBackdropPhase.normal);
          expect(host.controller.isOpen, isFalse);
        }
      }
      await tester.pumpAndSettle();
      expect(find.text('截图相册'), findsOneWidget);
      expect(find.text('全部来源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Triple rapid cascade back (Viewer -> CardFlow -> Grid -> Home) and Trash Viewer double-back leave zero orphan routes or dark chrome leaks',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 3),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${env.controller.all.first.file.path}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 2);

      await tester.binding.handlePopRoute();
      for (var i = 0; i < 7; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(find.byType(ViewerPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 8));
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 8));
      expect(find.byType(CardFlowPage), findsNothing);
      expect(find.byType(CardFlowBackdropOverlay), findsNothing);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      await tester.pumpAndSettle();
      expect(find.text('全部来源'), findsOneWidget);

      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      await tester.binding.handlePopRoute();
      for (var i = 0; i < 7; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 8));
      expect(find.byType(ViewerPage), findsNothing);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      await tester.pumpAndSettle();
      expect(find.text('全部来源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Interactive swipe-down CardFlow dismiss + 56ms GridPage back and mid-open popUntil leave zero orphan shuttles or dark chrome leaks',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      // Case 1: Interactive swipe-down dismiss of CardFlowPage, then 56ms later pop GridPage.
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 1);

      final shotPath = env.controller.all.first.file.path;
      await tester.fling(
        find.byKey(ValueKey('card_flow_card_$shotPath')),
        const Offset(0, 260),
        1200,
      );
      for (var i = 0; i < 7; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(find.byType(CardFlowPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 8));
        expect(find.byType(CardFlowPage), findsNothing);
        expect(find.byType(CardFlowBackdropOverlay), findsNothing);
        expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      }
      await tester.pumpAndSettle();
      expect(find.text('全部来源'), findsOneWidget);

      // Case 2: Mid-open CardFlowPage interrupted by Navigator.popUntil back to HomePage.
      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(find.byType(CardFlowPage), findsOneWidget);

      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.popUntil((r) => r.isFirst);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 8));
        expect(find.byType(CardFlowPage), findsNothing);
        expect(find.byType(CardFlowBackdropOverlay), findsNothing);
        expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      }
      await tester.pumpAndSettle();
      expect(find.text('截图相册'), findsOneWidget);
      expect(find.text('全部来源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
