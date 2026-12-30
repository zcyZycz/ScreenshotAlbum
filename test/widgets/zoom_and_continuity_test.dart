import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/image_dimensions.dart';
import 'package:screenshot_album/domain/shot.dart';
import 'package:screenshot_album/ui/album_visual_tokens.dart';
import 'package:screenshot_album/ui/card_flow_backdrop.dart';
import 'package:screenshot_album/ui/card_flow_page.dart';
import 'package:screenshot_album/ui/edge_to_edge.dart';
import 'package:screenshot_album/ui/glass_bar.dart';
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

Future<void> _performTwoFingerPinch(
  WidgetTester tester, {
  required Offset center,
  required double startHalfSpan,
  required double endHalfSpan,
  int steps = 10,
  Duration stepDuration = const Duration(milliseconds: 16),
}) async {
  final g1 = await tester.startGesture(center - Offset(startHalfSpan, 0));
  final g2 = await tester.startGesture(center + Offset(startHalfSpan, 0));
  await tester.pump(stepDuration);
  for (var i = 1; i <= steps; i++) {
    final t = i / steps;
    final half = startHalfSpan + (endHalfSpan - startHalfSpan) * t;
    await g1.moveTo(center - Offset(half, 0));
    await g2.moveTo(center + Offset(half, 0));
    await tester.pump(stepDuration);
  }
  await g1.up();
  await g2.up();
}

double _viewerPhotoTransformScale(WidgetTester tester) {
  final transforms = tester.widgetList<Transform>(
    find.descendant(
      of: find.byType(ViewerPage),
      matching: find.byType(Transform),
    ),
  );
  double result = 1.0;
  for (final t in transforms) {
    final hasShotImage = find
        .descendant(
          of: find.byWidget(t),
          matching: find.byType(ProgressiveShotImage),
        )
        .evaluate()
        .isNotEmpty;
    if (hasShotImage) {
      result = t.transform.storage[0];
    }
  }
  return result;
}

class _GatedUndoController extends AlbumController {
  _GatedUndoController({
    required super.platform,
    required this.restoreGate,
  }) : super(isolateMutations: false);

  final Completer<void> restoreGate;
  final Map<String, Shot> _trashed = {};
  int _seq = 0;

  @override
  Future<String?> moveSingleToTrashWithKey(Shot shot) async {
    final key = 'gated${++_seq}-${shot.name}';
    _trashed[key] = shot;
    // Simulate real app.dart deferred eviction while file is in trash.
    ShotImageProviders.evictKnown(
      PaintingBinding.instance.imageCache,
      shot.file.path,
    );
    return key;
  }

  @override
  Future<bool> restoreSingleFromTrash(String trashName) async {
    await restoreGate.future;
    final shot = _trashed.remove(trashName);
    if (shot == null) return false;
    // Simulate _restoreBatchLocked invalidation firing on restore completion.
    ShotImageProviders.evictKnown(
      PaintingBinding.instance.imageCache,
      shot.file.path,
    );
    return true;
  }
}

void main() {
  test(
    'PhotoZoomGeometry computes aspect-aware double-tap targets, dynamic maxScale, and crisp long-image decode sizes',
    () {
      const viewport = Size(390, 844);

      // Tall long screenshot (1080x8000): fills screen width (~3.423x)
      const tall = Size(1080, 8000);
      final tallTarget = PhotoZoomGeometry.doubleTapTargetScale(tall, viewport);
      expect(tallTarget, closeTo(3.423, 0.02));
      expect(PhotoZoomGeometry.maxScaleFor(tall, viewport), greaterThan(8.0));

      // Wide landscape photo (2400x1080): fills screen height (~4.809x)
      const wide = Size(2400, 1080);
      final wideTarget = PhotoZoomGeometry.doubleTapTargetScale(wide, viewport);
      expect(wideTarget, closeTo(4.809, 0.02));
      expect(PhotoZoomGeometry.maxScaleFor(wide, viewport), greaterThan(11.0));

      // Standard full-screen screenshot (1200x2670): fitFill < 1.5 -> 2.5x
      const standard = Size(1200, 2670);
      expect(
        PhotoZoomGeometry.doubleTapTargetScale(standard, viewport),
        closeTo(2.5, 1e-6),
      );
      expect(
        PhotoZoomGeometry.maxScaleFor(standard, viewport),
        closeTo(4.5, 1e-6),
      );

      // Zoomed decode sizing keeps 1080x8000 native 1:1 and clamps 1080x16000 safely
      final tallDecode = ShotImageProviders.viewerZoomedDecodeSize(tall);
      expect(tallDecode.width, 1080);
      expect(tallDecode.height, 8000);

      final ultraTallDecode = ShotImageProviders.viewerZoomedDecodeSize(
        const Size(1080, 16000),
      );
      expect(ultraTallDecode.height, lessThanOrEqualTo(8192));
      expect(
        ultraTallDecode.width * ultraTallDecode.height,
        lessThanOrEqualTo(12000000),
      );

      final stdDecode = ShotImageProviders.viewerZoomedDecodeSize(
        const Size(1080, 2400),
      );
      expect(stdDecode, ShotImageProviders.viewerDecodeSize);
    },
  );

  testWidgets(
    'CardFlow swipe-delete retains decoded image across >650ms eviction window and gated restore so Undo paints synchronously with zero flicker',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      final restoreGate = Completer<void>();
      final controller = _GatedUndoController(
        platform: env!.bridge,
        restoreGate: restoreGate,
      );
      await tester.runAsync(() => controller.initialize());
      addTearDown(() async {
        if (!restoreGate.isCompleted) restoreGate.complete();
        controller.dispose();
        await _cleanupEnv(env);
      });

      await pumpAlbumApp(
        tester,
        controller: controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final deletedShot = controller.all.first;
      final cache = PaintingBinding.instance.imageCache;
      late ImageProvider cardProvider;
      await tester.runAsync(() async {
        final ctx = tester.element(find.byType(Navigator).last);
        final viewport = MediaQuery.sizeOf(ctx);
        final padding = MediaQuery.paddingOf(ctx);
        final dpr = MediaQuery.devicePixelRatioOf(ctx);
        final cardRect = CardFlowGeometry.computeCardRect(
          viewport,
          padding,
          deletedShot,
        );
        final decode = CardFlowGeometry.cardDecodeSize(cardRect.size, dpr);
        cardProvider = ShotImageProviders.sized(
          deletedShot.file,
          width: decode.width,
          height: decode.height,
        );
        final key = await cardProvider.obtainKey(ImageConfiguration.empty);
        cache.evict(key, includeLive: true);
        await precacheImage(cardProvider, ctx);
      });
      expect(ShotImageProviders.isReadyInCache(cardProvider), isTrue);

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -320),
        1400,
      );
      await tester.pumpAndSettle();
      expect(find.text('撤回'), findsOneWidget);

      // Wait well past app.dart's 550ms deferred eviction timer and trigger evictKnown.
      await tester.pump(const Duration(milliseconds: 700));
      expect(ShotImageProviders.isRetained(deletedShot.file.path), isTrue);
      ShotImageProviders.evictKnown(cache, deletedShot.file.path);
      expect(ShotImageProviders.isReadyInCache(cardProvider), isTrue);

      // Tap Undo while disk restore is still gated (in-flight): frame 1 must paint decoded bitmap synchronously!
      await tester.tap(find.text('撤回'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ShotImageProviders.isRetained(deletedShot.file.path), isTrue);
      expect(ShotImageProviders.isReadyInCache(cardProvider), isTrue);
      final undoneRawImages = tester
          .widgetList<RawImage>(
            find.descendant(
              of: find.byKey(ValueKey('card_flow_card_${deletedShot.file.path}')),
              matching: find.byType(RawImage),
            ),
          )
          .where((img) => img.image != null)
          .toList();
      expect(
        undoneRawImages,
        isNotEmpty,
        reason:
            'Undone card must paint decoded bitmap on frame 1 while restore is in flight',
      );

      // Complete disk restore: keep-alive must stay retained during restore invalidation, then release cleanly.
      restoreGate.complete();
      await tester.pumpAndSettle();
      expect(ShotImageProviders.isRetained(deletedShot.file.path), isFalse);
      expect(ShotImageProviders.isReadyInCache(cardProvider), isTrue);
    },
  );

  testWidgets(
    'CardFlow Undo + immediate fast horizontal swipe flings dropping card along carousel track without overlapping neighbor',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 5, trashCount: 0),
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

      final shot0 = env.controller.all[0];
      final shot1 = env.controller.all[1];

      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -320),
        1400,
      );
      await tester.pumpAndSettle();
      expect(find.text('撤回'), findsOneWidget);

      await tester.tap(find.text('撤回'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 24));

      final card0Finder = find.byKey(
        ValueKey('card_flow_card_${shot0.file.path}'),
      );
      final card1Finder = find.byKey(
        ValueKey('card_flow_card_${shot1.file.path}'),
      );
      expect(card0Finder, findsOneWidget);
      expect(card1Finder, findsOneWidget);
      final dropStartY = tester.getCenter(card0Finder).dy;

      // Immediately swipe left while card 0 is still mid-drop and card 1's slot spring is still active.
      final gesture = await tester.startGesture(const Offset(240, 420));
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-22, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final r1 = tester.getRect(card1Finder);
        // Card 1 must NEVER be double-shifted left past center (195) into dropping card 0!
        expect(
          r1.center.dx,
          greaterThanOrEqualTo(188.0),
          reason: 'Step $i: card 1 must not overshoot left past center during swipe',
        );
      }

      final midCard0Rect = tester.getRect(card0Finder);
      final midCard1Rect = tester.getRect(card1Finder);
      // Dropping card 0 must have moved off to the left (not stuck at center 195),
      // while continuing to drop vertically and staying completely clear of card 1.
      expect(midCard0Rect.center.dx, lessThan(110.0));
      expect(midCard0Rect.center.dy, greaterThan(dropStartY));
      expect(midCard1Rect.left, greaterThanOrEqualTo(midCard0Rect.right - 2.0));

      await gesture.up();
      await tester.pumpAndSettle();

      // Card 1 settles cleanly at center, card 0 is off to the left.
      expect(tester.getCenter(card1Finder).dx, closeTo(195.0, 2.0));
      expect(tester.getCenter(card0Finder).dx, lessThan(50.0));
    },
  );

  testWidgets(
    'Viewer 1x pinch-out then continuous pinch-in below 1x bounces back to 1x without dismissing, and tapping mid-bounce never freezes scale < 1x',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      final shots = env!.controller.all.toList();
      shots[0].file.writeAsBytesSync(_makePngHeader(1200, 2670));
      shots[1].file.writeAsBytesSync(_makePngHeader(1200, 2670));
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${shots[0].file.path}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      // Single continuous gesture: start at 1x -> spread out to ~1.8x -> pinch back below 0.75x -> release.
      const center = Offset(195, 422);
      final g1 = await tester.startGesture(center - const Offset(60, 0));
      final g2 = await tester.startGesture(center + const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 6; i++) {
        final half = 60.0 + 60.0 * (i / 6);
        await g1.moveTo(center - Offset(half, 0));
        await g2.moveTo(center + Offset(half, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(_viewerPhotoTransformScale(tester), greaterThan(1.4));
      for (var i = 1; i <= 10; i++) {
        final half = 120.0 - 95.0 * (i / 10);
        await g1.moveTo(center - Offset(half, 0));
        await g2.moveTo(center + Offset(half, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        _viewerPhotoTransformScale(tester),
        lessThan(0.98),
        reason: 'Rubber-banded scale before lift must be < 0.98',
      );
      await g1.up();
      await g2.up();

      // Tap mid-bounce (32ms later) — must NOT freeze image at < 1.0x!
      await tester.pump(const Duration(milliseconds: 32));
      expect(_viewerPhotoTransformScale(tester), lessThan(0.99));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      expect(find.byType(ViewerPage), findsOneWidget);
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.01));
    },
  );

  testWidgets(
    'CardFlow pinch keeps decode size stable, ignores stale velocity after stationary hold, and hands off to Viewer without chrome flash on staggered 2->1->0 lift',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      final shot0 = env.controller.all.first;
      const center = Offset(195, 400);

      // 1) Fast pinch-out (~23% expand, below 30% threshold) + 250ms stationary hold + release must NOT falsely open Viewer.
      {
        final g1 = await tester.startGesture(center - const Offset(155, 0));
        final g2 = await tester.startGesture(center + const Offset(155, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveTo(center - const Offset(175, 0));
        await g2.moveTo(center + const Offset(175, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 250));
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(find.byType(ViewerPage), findsNothing);
        expect(find.byType(CardFlowPage), findsOneWidget);
      }

      // 2) Full pinch-out: decode size must stay constant across all frames, and staggered 2->1->0 lift opens Viewer cleanly with zero CardFlow chrome flash.
      ({int w, int h}) currentCardDecode() {
        final img = tester.widget<ProgressiveShotImage>(
          find.descendant(
            of: find.byKey(ValueKey('card_flow_card_${shot0.file.path}')),
            matching: find.byType(ProgressiveShotImage),
          ),
        );
        return (w: img.decodeWidth, h: img.decodeHeight);
      }

      final initialDecode = currentCardDecode();
      final g1 = await tester.startGesture(center - const Offset(50, 0));
      final g2 = await tester.startGesture(center + const Offset(50, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 8; i++) {
        final half = 50.0 + 95.0 * (i / 8);
        await g1.moveTo(center - Offset(half, 0));
        await g2.moveTo(center + Offset(half, 0));
        await tester.pump(const Duration(milliseconds: 16));
        expect(currentCardDecode(), initialDecode);
      }
      // Staggered lift: lift finger 1, wait 32ms, then lift finger 2.
      await g1.up();
      await tester.pump(const Duration(milliseconds: 32));
      await g2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(find.byType(ViewerPage), findsOneWidget);
      // CardFlow chrome must remain hidden (opacity == 0.0) on frame 1 of push — zero flash!
      final cardFlowBar = tester.widget<AlbumOverlayBar>(
        find.descendant(
          of: find.byType(CardFlowPage),
          matching: find.byType(AlbumOverlayBar),
        ),
      );
      expect(cardFlowBar.contentOpacity!.value, lessThan(0.05));
      expect(cardFlowBar.leadingOpacity!.value, lessThan(0.05));

      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));
    },
  );

  testWidgets(
    'Viewer aspect-aware double-tap animates smoothly, auto-hides top bar, enforces two-stage pinch anti-dismiss, and supports 1x pinch-to-dismiss',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 2),
      );
      addTearDown(() => _cleanupEnv(env!));

      final shots = env!.controller.all.toList();
      shots[0].file.writeAsBytesSync(_makePngHeader(1080, 8000)); // tall
      shots[1].file.writeAsBytesSync(_makePngHeader(2400, 1080)); // wide
      shots[2].file.writeAsBytesSync(_makePngHeader(1200, 2670)); // standard
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      // Zero-delay single tap on CardFlow opens Viewer immediately on next frame.
      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${shots[0].file.path}')),
      );
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(ViewerPage), findsOneWidget);
      await tester.pumpAndSettle();

      // Verify top bar is initially visible (ignoring == false).
      bool isViewerTopBarVisible() {
        final bar = find.descendant(
          of: find.byType(ViewerPage),
          matching: find.byType(AlbumOverlayBar),
        );
        final ignore = tester.widget<IgnorePointer>(
          find
              .ancestor(of: bar, matching: find.byType(IgnorePointer))
              .first,
        );
        return !ignore.ignoring;
      }

      expect(isViewerTopBarVisible(), isTrue);

      // Double-tap tall screenshot (1080x8000): animates smoothly to fill-width (~3.42x).
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final midScale = _viewerPhotoTransformScale(tester);
      expect(midScale, greaterThan(1.1));
      expect(midScale, lessThan(3.35));

      await tester.pumpAndSettle();
      final tallZoomedScale = _viewerPhotoTransformScale(tester);
      expect(tallZoomedScale, closeTo(3.423, 0.05));
      // Top bar auto-hides on zoom.
      expect(isViewerTopBarVisible(), isFalse);

      // Two-stage anti-accidental-dismiss: pinching down from zoomed state past 1x bounces back to 1x and stays in Viewer.
      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 422),
        startHalfSpan: 150,
        endHalfSpan: 20,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));
      // Top bar stays hidden when returning to 1x; single tap reveals it.
      expect(isViewerTopBarVisible(), isFalse);
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 360));
      await tester.pumpAndSettle();
      expect(isViewerTopBarVisible(), isTrue);

      // Swipe to wide screenshot (2400x1080) and double-tap -> fills height (~4.81x).
      await tester.fling(
        find.byType(PageView),
        const Offset(-280, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(4.809, 0.08));

      // Double-tap again returns smoothly to 1x.
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));

      // 1x two-finger pinch-in dismisses Viewer back to CardFlow!
      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 422),
        startHalfSpan: 140,
        endHalfSpan: 50,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      // Return to Home -> Trash -> Trash Viewer 1x pinch-in dismisses straight to Trash grid.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 422),
        startHalfSpan: 140,
        endHalfSpan: 50,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.text('回收站'), findsOneWidget);
    },
  );

  testWidgets(
    'CardFlow two-finger pinch-out enters Viewer settled at 1x and two-finger pinch-in dismisses to Grid',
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

      // Pinch OUT strongly (> 2.2x) on CardFlow -> enters Viewer settled at 1.0x!
      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 400),
        startHalfSpan: 50,
        endHalfSpan: 155,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));

      // Back to CardFlow.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      // Pinch IN on CardFlow -> returns smoothly to GridPage!
      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 400),
        startHalfSpan: 140,
        endHalfSpan: 55,
      );
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
      expect(find.text('全部来源'), findsOneWidget);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
    },
  );

  testWidgets(
    'Fast dismiss + immediate Grid scroll tracks live target tile off-screen without landing on another tile',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 45, trashCount: 0),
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

      final scrollView = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView),
      );
      final sc = scrollView.controller!;
      expect(sc.offset, 0.0);

      final firstShotPath = env.controller.all.first.file.path;
      final initialTileRect = tester.getRect(
        find.byKey(ValueKey(firstShotPath)),
      );
      expect(initialTileRect.top, greaterThan(50.0));

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      // Start pop back to Grid.
      final nav = tester.state<NavigatorState>(find.byType(Navigator).last);
      nav.pop();
      await tester.pump(const Duration(milliseconds: 24));

      // Immediately drag the underlying Grid down fast during reverse flight!
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -750));
      await tester.pump(const Duration(milliseconds: 16));
      expect(sc.offset, greaterThan(500.0));

      // Find the closing transition shuttle (ProgressiveShotImage outside CardFlowPage).
      double? lastShuttleTop;
      for (var step = 0; step < 30; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final shuttles = [
          for (final el in find.byType(ProgressiveShotImage).evaluate())
            if (find
                .ancestor(
                  of: find.byElementPredicate((e) => e == el),
                  matching: find.byType(CardFlowPage),
                )
                .evaluate()
                .isEmpty)
              el,
        ];
        if (shuttles.isNotEmpty) {
          final box = shuttles.first.renderObject! as RenderBox;
          lastShuttleTop = box.localToGlobal(Offset.zero).dy;
        }
      }

      // Shuttle must have tracked upward past the old tile top toward the offscreen target!
      expect(lastShuttleTop, isNotNull);
      expect(lastShuttleTop!, lessThan(0.0));

      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
      final backdropHosts = tester.widgetList<CardFlowBackdropHost>(
        find.byType(CardFlowBackdropHost),
      );
      for (final host in backdropHosts) {
        expect(host.controller.phase, GridBackdropPhase.normal);
      }
    },
  );

  testWidgets(
    'Viewer zoomed pan supports 2D inertia, edge bounce, horizontal edge pager handoff, and over-zoom spring-back',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      final shots = env!.controller.all.toList();
      shots[0].file.writeAsBytesSync(_makePngHeader(1200, 2670));
      shots[1].file.writeAsBytesSync(_makePngHeader(1200, 2670));
      shots[2].file.writeAsBytesSync(_makePngHeader(1200, 2670));
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${shots[0].file.path}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      // Over-zoom past maxScale (4.5x) via pinch-out -> springs cleanly back to maxScale.
      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 422),
        startHalfSpan: 24,
        endHalfSpan: 170,
        steps: 12,
      );
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(4.5, 0.08));

      // Double-tap back to 1x, then double-tap to 2.5x.
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));

      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(2.5, 0.05));

      // Pan all the way to the right edge of photo 0, then continue dragging left to hand off to photo 1!
      await tester.drag(find.byType(ViewerPage), const Offset(-380, 0));
      await tester.pumpAndSettle();
      await tester.fling(find.byType(ViewerPage), const Offset(-260, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));
    },
  );

  testWidgets(
    'Rapid 2x delete + 2x Undo + fast swipe + pop leaks zero ShotImageKeepAlive handles and renders fallback cleanly while file is in trash',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 5, trashCount: 0),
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

      final shot0 = env.controller.all[0];
      final shot1 = env.controller.all[1];

      // Delete shot 0 and shot 1 back-to-back.
      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -320),
        1400,
      );
      await tester.pump(const Duration(milliseconds: 120));
      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -320),
        1400,
      );
      await tester.pumpAndSettle();
      expect(ShotImageProviders.isRetained(shot0.file.path), isTrue);
      expect(ShotImageProviders.isRetained(shot1.file.path), isTrue);

      // Tap Undo twice rapidly, then swipe fast, then pop back to Grid.
      await tester.tap(find.text('撤回'));
      await tester.pump(const Duration(milliseconds: 32));
      await tester.tap(find.text('撤回'));
      await tester.pump(const Duration(milliseconds: 24));
      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(-220, 0),
        1400,
      );
      await tester.pump(const Duration(milliseconds: 48));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(CardFlowPage), findsNothing);
      expect(ShotImageProviders.isRetained(shot0.file.path), isFalse);
      expect(ShotImageProviders.isRetained(shot1.file.path), isFalse);
      expect(EdgeToEdgeOverlay.debugDarkChromeDepth, 0);
    },
  );

  testWidgets(
    'ViewerPage two-finger pinch-to-zoom succeeds under Android 8dp touchSlop with horizontal asymmetric spread, diagonal spread, staggered landing drift, and trash mode',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 2),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      for (final s in env.controller.trash) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      tester.view.gestureSettings = const ui.GestureSettings(
        physicalTouchSlop: 8.0,
      );
      await pumpAlbumApp(
        tester,
        controller: env.controller,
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
      expect(find.text('1 / 3'), findsOneWidget);

      // 1) Horizontal ASYMMETRIC spread inside PageView (thumb anchored, index finger spreads horizontally).
      {
        final g1 = await tester.startGesture(const Offset(140, 422));
        final g2 = await tester.startGesture(const Offset(210, 422));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 1; i <= 8; i++) {
          await g2.moveTo(Offset(210.0 + 16.0 * i, 422));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.8));
        expect(find.text('1 / 3'), findsOneWidget);
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.8));
      }

      // Reset to 1x via double-tap.
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));

      // 2) Staggered two-finger landing with horizontal drift (Finger 1 down + 24px horizontal drift -> Finger 2 down -> horizontal spread).
      {
        final g1 = await tester.startGesture(const Offset(160, 422));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveBy(const Offset(-12, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveBy(const Offset(-12, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final g2 = await tester.startGesture(const Offset(240, 422));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 1; i <= 8; i++) {
          await g1.moveBy(const Offset(-10, 0));
          await g2.moveBy(const Offset(10, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.7));
        expect(find.text('1 / 3'), findsOneWidget);
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.7));
      }

      // Reset to 1x.
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));

      // 3) Staggered two-finger landing with vertical drift (Finger 1 down + 24px vertical drift -> Finger 2 down -> diagonal spread).
      {
        final g1 = await tester.startGesture(const Offset(150, 450));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveBy(const Offset(0, 24));
        await tester.pump(const Duration(milliseconds: 16));
        final g2 = await tester.startGesture(const Offset(240, 380));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 1; i <= 8; i++) {
          await g1.moveBy(const Offset(-7, 9));
          await g2.moveBy(const Offset(7, -9));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(find.byType(ViewerPage), findsOneWidget);
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.6));
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.6));
      }

      // Reset to 1x and verify single-finger horizontal paging still works crisply under 8dp slop.
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      await tester.fling(
        find.byType(PageView),
        const Offset(-260, 0),
        1200,
      );
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      // 4) Trash mode ViewerPage also supports two-finger pinch-to-zoom.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      await _performTwoFingerPinch(
        tester,
        center: const Offset(195, 422),
        startHalfSpan: 45,
        endHalfSpan: 135,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(_viewerPhotoTransformScale(tester), greaterThan(2.0));
    },
  );

  testWidgets(
    'CardFlowPage multi-touch pinch succeeds under Android 8dp touchSlop with asymmetric spread and staggered landing drift',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      tester.view.gestureSettings = const ui.GestureSettings(
        physicalTouchSlop: 8.0,
      );
      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      // 1) Staggered landing with horizontal drift -> spread opens ViewerPage cleanly.
      {
        final g1 = await tester.startGesture(const Offset(160, 400));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveBy(const Offset(-24, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final g2 = await tester.startGesture(const Offset(230, 400));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 1; i <= 8; i++) {
          await g1.moveBy(const Offset(-12, 0));
          await g2.moveBy(const Offset(12, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(find.byType(ViewerPage), findsOneWidget);
      }

      // Return to CardFlow.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      // 2) Staggered landing with horizontal drift -> pinch-in dismisses CardFlow back to Grid.
      {
        final g1 = await tester.startGesture(const Offset(95, 400));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveBy(const Offset(20, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final g2 = await tester.startGesture(const Offset(305, 400));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 1; i <= 8; i++) {
          await g1.moveBy(const Offset(10, 0));
          await g2.moveBy(const Offset(-10, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(find.byType(CardFlowPage), findsNothing);
        expect(find.text('全部来源'), findsOneWidget);
      }
    },
  );

  testWidgets(
    'Unified natural superellipse corners and zero-snap corner-radius continuity across Grid, CardFlow, Viewer, wide/narrow aspects, and handoffs',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 1),
      );
      addTearDown(() => _cleanupEnv(env!));

      final shots = env!.controller.all.toList();
      shots[0].file.writeAsBytesSync(_makePngHeader(1200, 2670)); // standard
      shots[1].file.writeAsBytesSync(_makePngHeader(1080, 8000)); // ultra-narrow tall
      shots[2].file.writeAsBytesSync(_makePngHeader(2400, 1080)); // wide landscape
      env.controller.trash.first.file.writeAsBytesSync(
        _makePngHeader(2400, 1080),
      );
      await tester.runAsync(() => env.controller.refresh());

      const viewport = Size(390, 844);
      const pad = EdgeInsets.fromLTRB(0, 32, 0, 24);
      final standardCardRect = CardFlowGeometry.computeCardRect(
        viewport,
        pad,
        shots[0],
      );
      final narrowCardRect = CardFlowGeometry.computeCardRect(
        viewport,
        pad,
        shots[1],
      );
      final wideCardRect = CardFlowGeometry.computeCardRect(
        viewport,
        pad,
        shots[2],
      );
      final standardRadius = CardFlowGeometry.cardCornerRadiusFor(
        standardCardRect.size,
      );
      final narrowRadius = CardFlowGeometry.cardCornerRadiusFor(
        narrowCardRect.size,
      );
      final wideRadius = CardFlowGeometry.cardCornerRadiusFor(
        wideCardRect.size,
      );
      expect(standardRadius, closeTo(AlbumVisualTokens.cardCornerRadius, 1e-6));
      expect(narrowRadius, lessThan(AlbumVisualTokens.cardCornerRadius));
      expect(narrowRadius, greaterThan(AlbumVisualTokens.gridTileCornerRadius));
      expect(wideRadius, closeTo(AlbumVisualTokens.cardCornerRadius, 1e-6));

      double extractRadius(ClipRSuperellipse clip) =>
          (clip.borderRadius as BorderRadius).topLeft.x;

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: viewport,
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      // 1) Grid tiles use ClipRSuperellipse(6.0dp) and zero ClipRRect.
      expect(find.byType(ClipRRect), findsNothing);
      final gridTileClip = tester.widget<ClipRSuperellipse>(
        find
            .descendant(
              of: find.byKey(ValueKey(shots[0].file.path)),
              matching: find.byType(ClipRSuperellipse),
            )
            .first,
      );
      expect(
        extractRadius(gridTileClip),
        closeTo(AlbumVisualTokens.gridTileCornerRadius, 1e-6),
      );

      // 2) Open CardFlow -> resting normal card uses 18.0dp superellipse, narrow card uses capped radius.
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(find.byType(ClipRRect), findsNothing);

      double cardRadiusFor(Shot shot) {
        final clip = tester.widget<ClipRSuperellipse>(
          find
              .descendant(
                of: find.byKey(ValueKey('card_flow_card_${shot.file.path}')),
                matching: find.byType(ClipRSuperellipse),
              )
              .first,
        );
        return extractRadius(clip);
      }

      expect(cardRadiusFor(shots[0]), closeTo(standardRadius, 1e-6));
      expect(cardRadiusFor(shots[1]), closeTo(narrowRadius, 1e-6));

      // 3) CardFlow pinch-in expand smoothly decreases radius to 0dp and holds 0dp during over-stretch.
      {
        const center = Offset(195, 400);
        final g1 = await tester.startGesture(center - const Offset(40, 0));
        final g2 = await tester.startGesture(center + const Offset(40, 0));
        await tester.pump(const Duration(milliseconds: 16));
        var prevRadius = cardRadiusFor(shots[0]);
        for (var i = 1; i <= 10; i++) {
          final half = 40.0 + 14.0 * i;
          await g1.moveTo(center - Offset(half, 0));
          await g2.moveTo(center + Offset(half, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final r = cardRadiusFor(shots[0]);
          expect(r, lessThanOrEqualTo(prevRadius + 0.01));
          prevRadius = r;
        }
        expect(prevRadius, closeTo(0.0, 0.01));
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(find.byType(ViewerPage), findsOneWidget);
      }

      // 4) Viewer resting state is 0.0dp superellipse, clipped to the fitted photo rect.
      ClipRSuperellipse activeViewerPhotoClip() {
        final clips = find.descendant(
          of: find.descendant(
            of: find.byType(ViewerPage),
            matching: find.byType(PageView),
          ),
          matching: find.byType(ClipRSuperellipse),
        );
        return tester.widget<ClipRSuperellipse>(clips.first);
      }

      expect(extractRadius(activeViewerPhotoClip()), closeTo(0.0, 1e-6));

      // 5) Swipe in Viewer from normal shot[0] to ultra-narrow shot[1] and pop back:
      // shuttle must target shot[1]'s capped narrowRadius (never overshoot to 18.0dp!).
      await tester.fling(find.byType(PageView), const Offset(-260, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);

      await tester.binding.handlePopRoute();
      final popRadii = <double>[];
      for (var step = 0; step < 30; step++) {
        await tester.pump(const Duration(milliseconds: 10));
        final shuttleClips = [
          for (final el in find.byType(ClipRSuperellipse).evaluate())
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
                if (find
                    .ancestor(
                      of: find.byElementPredicate((e) => e == el),
                      matching: find.byType(CustomScrollView),
                    )
                    .evaluate()
                    .isEmpty)
                  el.widget as ClipRSuperellipse,
        ];
        if (shuttleClips.isNotEmpty) {
          popRadii.add(extractRadius(shuttleClips.last));
        }
      }
      expect(popRadii, isNotEmpty);
      expect(popRadii.first, lessThan(narrowRadius));
      for (final r in popRadii) {
        expect(r, lessThanOrEqualTo(narrowRadius + 0.2));
      }
      expect(popRadii.last, closeTo(narrowRadius, 1.5));
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);

      // 6) Open wide landscape shot[2] into Viewer and verify interactive drag dismiss
      // clips the ACTUAL fitted landscape rect (height << viewport height) AND hands off with zero radius snap!
      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(-260, 0),
        1200,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${shots[2].file.path}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.text('3 / 3'), findsOneWidget);

      final dismissGesture = await tester.startGesture(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 16));
      var lastDragRadius = 0.0;
      for (var i = 1; i <= 8; i++) {
        await dismissGesture.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
        final clipFinder = find.descendant(
          of: find.descendant(
            of: find.byType(ViewerPage),
            matching: find.byType(PageView),
          ),
          matching: find.byType(ClipRSuperellipse),
        );
        final clipRect = tester.getRect(clipFinder.first);
        // Must hug the fitted landscape photo (aspect ~2.22), NOT the full 390x844 viewport!
        expect(clipRect.height, lessThan(220.0));
        expect(clipRect.width, greaterThan(clipRect.height * 1.9));
        final r = extractRadius(tester.widget<ClipRSuperellipse>(clipFinder.first));
        expect(r, greaterThanOrEqualTo(lastDragRadius - 0.05));
        lastDragRadius = r;
      }
      expect(lastDragRadius, greaterThan(6.0));
      expect(lastDragRadius, lessThanOrEqualTo(wideRadius + 0.05));

      await dismissGesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      final viewerBarOnHandoff = tester.widget<AlbumOverlayBar>(
        find.descendant(
          of: find.byType(ViewerPage),
          matching: find.byType(AlbumOverlayBar),
        ),
      );
      expect(
        viewerBarOnHandoff.contentOpacity!.value,
        lessThan(0.05),
        reason: 'Viewer top bar must stay hidden after interactive dismiss release (zero chrome flash)',
      );
      expect(viewerBarOnHandoff.leadingOpacity!.value, lessThan(0.05));
      final handoffShuttleClips = [
        for (final el in find.byType(ClipRSuperellipse).evaluate())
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
              if (find
                  .ancestor(
                    of: find.byElementPredicate((e) => e == el),
                    matching: find.byType(CustomScrollView),
                  )
                  .evaluate()
                  .isEmpty)
                el.widget as ClipRSuperellipse,
      ];
      expect(handoffShuttleClips, isNotEmpty);
      final shuttleStartRadius = extractRadius(handoffShuttleClips.last);
      expect(
        (shuttleStartRadius - lastDragRadius).abs(),
        lessThan(1.5),
        reason: 'Viewer interactive dismiss -> shuttle handoff must have zero corner-radius snap',
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      // 7) CardFlow -> Grid interactive swipe-down dismiss morphs radius monotonically toward 6.0dp with zero handoff snap!
      final cfDismiss = await tester.startGesture(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 16));
      var lastCfRadius = cardRadiusFor(shots[2]);
      expect(lastCfRadius, closeTo(wideRadius, 0.05));
      for (var i = 1; i <= 8; i++) {
        await cfDismiss.moveBy(const Offset(0, 20));
        await tester.pump(const Duration(milliseconds: 16));
        final r = cardRadiusFor(shots[2]);
        expect(r, lessThanOrEqualTo(lastCfRadius + 0.05));
        expect(r, greaterThanOrEqualTo(AlbumVisualTokens.gridTileCornerRadius - 0.05));
        lastCfRadius = r;
      }
      expect(lastCfRadius, lessThan(wideRadius - 2.0));

      await cfDismiss.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      final cfShuttleClips = [
        for (final el in find.byType(ClipRSuperellipse).evaluate())
          if (find
              .ancestor(
                of: find.byElementPredicate((e) => e == el),
                matching: find.byType(CardFlowPage),
              )
              .evaluate()
              .isEmpty)
            if (find
                .ancestor(
                  of: find.byElementPredicate((e) => e == el),
                  matching: find.byType(CustomScrollView),
                )
                .evaluate()
                .isEmpty)
              el.widget as ClipRSuperellipse,
      ];
      expect(cfShuttleClips, isNotEmpty);
      final cfShuttleRadius = extractRadius(cfShuttleClips.last);
      expect(
        (cfShuttleRadius - lastCfRadius).abs(),
        lessThan(1.5),
        reason: 'CardFlow interactive dismiss -> shuttle handoff must have zero corner-radius snap',
      );
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
    },
  );

  testWidgets(
    'ViewerPage mid-ballistic-scroll pinch snaps PageView to integer page',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      tester.view.gestureSettings = const ui.GestureSettings(
        physicalTouchSlop: 8.0,
      );
      await pumpAlbumApp(
        tester,
        controller: env.controller,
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

      double currentPageOffset() {
        final pv = tester.widget<PageView>(find.byType(PageView));
        return pv.controller!.page!;
      }

      final swipe = await tester.startGesture(const Offset(320, 422));
      await tester.pump(const Duration(milliseconds: 16));
      await swipe.moveBy(const Offset(-140, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await swipe.moveBy(const Offset(-90, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await swipe.up();
      await tester.pump(const Duration(milliseconds: 16));
      final midPage = currentPageOffset();
      expect((midPage - midPage.round()).abs(), greaterThan(0.05));

      const center = Offset(195, 422);
      final p1 = await tester.startGesture(center - const Offset(45, 0));
      final p2 = await tester.startGesture(center + const Offset(45, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 6; i++) {
        await p1.moveBy(const Offset(-14, 0));
        await p2.moveBy(const Offset(14, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final pageDuringZoom = currentPageOffset();
      expect(
        (pageDuringZoom - pageDuringZoom.round()).abs(),
        lessThan(0.005),
        reason:
            'PageView must snap to an integer page when pinch-zoom interrupts ballistic scroll',
      );
      expect(_viewerPhotoTransformScale(tester), greaterThan(1.8));
      await p1.up();
      await p2.up();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'ViewerPage symmetric pinch 2->1->0 release avoids stale fling and over-zoom 2->1 move has zero double-rubber-band snap',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      tester.view.gestureSettings = const ui.GestureSettings(
        physicalTouchSlop: 8.0,
      );
      await pumpAlbumApp(
        tester,
        controller: env.controller,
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

      Offset currentPhotoTranslation() {
        final transforms = tester.widgetList<Transform>(
          find.descendant(
            of: find.byType(ViewerPage),
            matching: find.byType(Transform),
          ),
        );
        for (final t in transforms) {
          final hasShotImage = find
              .descendant(
                of: find.byWidget(t),
                matching: find.byType(ProgressiveShotImage),
              )
              .evaluate()
              .isNotEmpty;
          if (hasShotImage) {
            return Offset(t.transform.storage[12], t.transform.storage[13]);
          }
        }
        return Offset.zero;
      }

      const center = Offset(195, 422);
      // Fast symmetric outward spread with real 16ms event timestamps (so VelocityTracker
      // records ~-1000px/s on finger 1) -> lift finger 1 while moving fast,
      // hold finger 2 stationary for 200ms, then lift finger 2.
      final p1 = await tester.startGesture(center - const Offset(45, 0));
      final p2 = await tester.startGesture(center + const Offset(45, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 6; i++) {
        await p1.moveBy(
          const Offset(-16, 0),
          timeStamp: const Duration(milliseconds: 16),
        );
        await p2.moveBy(
          const Offset(16, 0),
          timeStamp: const Duration(milliseconds: 16),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      final transBeforeLift = currentPhotoTranslation();
      await p1.up(timeStamp: const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      await p2.up(timeStamp: const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final transAfterSettle = currentPhotoTranslation();
      expect(
        (transAfterSettle - transBeforeLift).distance,
        lessThan(8.0),
        reason:
            'Symmetric pinch release with stationary second finger must not fling photo sideways',
      );

      // Reset to 1x via double-tap.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));

      // Over-zoom past maxScale (4.5x) into rubber-band zone -> lift finger 1 ->
      // move finger 2 by 2px -> scale must NOT snap downward from double-rubber-banding!
      final o1 = await tester.startGesture(center - const Offset(20, 0));
      final o2 = await tester.startGesture(center + const Offset(20, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 12; i++) {
        await o1.moveBy(const Offset(-14, 0));
        await o2.moveBy(const Offset(14, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final scaleBeforeFinger1Lift = _viewerPhotoTransformScale(tester);
      expect(scaleBeforeFinger1Lift, greaterThan(4.7));
      await o1.up();
      await tester.pump(const Duration(milliseconds: 16));
      await o2.moveBy(const Offset(2, 0));
      await tester.pump(const Duration(milliseconds: 16));
      final scaleAfter1PxMove = _viewerPhotoTransformScale(tester);
      expect(
        (scaleAfter1PxMove - scaleBeforeFinger1Lift).abs(),
        lessThan(0.02),
        reason:
            'Lifting 1 finger while over-zoomed and moving remaining finger 2px must not double-rubber-band snap scale',
      );
      await o2.up();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Mid-open pop from CardFlow pinch-to-Viewer has zero corner-radius snap',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      double extractRadius(ClipRSuperellipse clip) =>
          (clip.borderRadius as BorderRadius).topLeft.x;

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      const center = Offset(195, 400);
      final g1 = await tester.startGesture(center - const Offset(60, 0));
      final g2 = await tester.startGesture(center + const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 6; i++) {
        await g1.moveBy(const Offset(-5, 0));
        await g2.moveBy(const Offset(5, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g1.up();
      await g2.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.byType(ViewerPage), findsOneWidget);

      double? currentShuttleRadius() {
        final clips = [
          for (final el in find.byType(ClipRSuperellipse).evaluate())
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
                if (find
                    .ancestor(
                      of: find.byElementPredicate((e) => e == el),
                      matching: find.byType(CustomScrollView),
                    )
                    .evaluate()
                    .isEmpty)
                  el.widget as ClipRSuperellipse,
        ];
        return clips.isEmpty ? null : extractRadius(clips.last);
      }

      final radiusBeforePop = currentShuttleRadius();
      expect(radiusBeforePop, isNotNull);
      expect(radiusBeforePop!, lessThan(12.0));

      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 8));
      final radiusRightAfterPop = currentShuttleRadius();
      expect(radiusRightAfterPop, isNotNull);
      expect(
        (radiusRightAfterPop! - radiusBeforePop).abs(),
        lessThan(1.5),
        reason:
            'Mid-open pop must continue smoothly from live mid-flight radius ($radiusBeforePop) without snapping to $radiusRightAfterPop',
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
    },
  );

  testWidgets(
    'Grid multi-select deselection preserves 6dp superellipse throughout scale-back animation',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      final shots = env!.controller.all.toList();
      for (final s in shots) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      double extractRadius(ClipRSuperellipse clip) =>
          (clip.borderRadius as BorderRadius).topLeft.x;

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final firstTileFinder = find.byKey(ValueKey(shots[0].file.path));
      await tester.longPress(firstTileFinder);
      await tester.pumpAndSettle();
      await tester.tap(firstTileFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final tileClipsMidDeselect = tester
          .widgetList<ClipRSuperellipse>(
            find.descendant(
              of: firstTileFinder,
              matching: find.byType(ClipRSuperellipse),
            ),
          )
          .toList();
      expect(tileClipsMidDeselect.length, greaterThanOrEqualTo(2));
      for (final clip in tileClipsMidDeselect) {
        expect(
          extractRadius(clip),
          closeTo(AlbumVisualTokens.gridTileCornerRadius, 0.01),
          reason:
              'Grid tile must keep 6.0dp superellipse corners throughout deselection animation (no 0dp snap)',
        );
      }

      // Re-select tile 0, then exit multi-select entirely (selecting: true -> false):
      // tile must animate 0.94 -> 1.0 smoothly instead of 1-frame snapping!
      await tester.tap(firstTileFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('取消选择'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));

      final tileTransformsMidExit = tester
          .widgetList<Transform>(
            find.descendant(
              of: firstTileFinder,
              matching: find.byType(Transform),
            ),
          )
          .map((t) => t.transform.storage[0])
          .where((s) => s > 0.94 && s < 0.999)
          .toList();
      expect(
        tileTransformsMidExit,
        isNotEmpty,
        reason:
            'Exiting multi-select must smoothly animate selected tile scale 0.94 -> 1.0 instead of snapping in 1 frame',
      );
      await tester.pumpAndSettle();
    },
  );

  test(
    'PhotoZoomGeometry centers under-1x translationBounds and clampTranslation around viewport center',
    () {
      const viewport = Size(390, 844);
      const intrinsic = Size(1200, 2670);

      final boundsAtOne = PhotoZoomGeometry.translationBounds(
        scale: 1.0,
        intrinsic: intrinsic,
        viewport: viewport,
      );
      expect(boundsAtOne.minTx, 0.0);
      expect(boundsAtOne.minTy, 0.0);

      final boundsUnderOne = PhotoZoomGeometry.translationBounds(
        scale: 0.80,
        intrinsic: intrinsic,
        viewport: viewport,
      );
      expect(boundsUnderOne.minTx, closeTo(39.0, 1e-6));
      expect(boundsUnderOne.maxTx, closeTo(39.0, 1e-6));
      expect(boundsUnderOne.minTy, closeTo(84.4, 1e-6));
      expect(boundsUnderOne.maxTy, closeTo(84.4, 1e-6));

      final clamped = PhotoZoomGeometry.clampTranslation(
        translation: Offset.zero,
        scale: 0.80,
        intrinsic: intrinsic,
        viewport: viewport,
      );
      expect(clamped.dx, closeTo(39.0, 1e-6));
      expect(clamped.dy, closeTo(84.4, 1e-6));
    },
  );

  testWidgets(
    'Viewer gradual 1x pinch-in leaks zero zoom transform into pinchDismiss on enter, cancel, zoom reversal, and commit',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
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

      Rect activePhotoRect() => tester.getRect(
        find
            .descendant(
              of: find.byType(ViewerPage),
              matching: find.byType(ProgressiveShotImage),
            )
            .first,
      );

      const center = Offset(195, 422);
      final restingRect = activePhotoRect();

      // 1) Gradual 1.0 -> 0.985 -> 0.97 -> 0.95 -> 0.90 pinch-in + cancel:
      // outer zoom Transform must stay 1.0 (no double-scale), and cancel must return to exact 1.0 centered.
      {
        final g1 = await tester.startGesture(center - const Offset(100, 0));
        final g2 = await tester.startGesture(center + const Offset(100, 0));
        await tester.pump(const Duration(milliseconds: 16));
        for (final half in [98.5, 97.0, 95.0, 92.5, 90.0]) {
          await g1.moveTo(center - Offset(half, 0));
          await g2.moveTo(center + Offset(half, 0));
          await tester.pump(const Duration(milliseconds: 16));
          expect(
            _viewerPhotoTransformScale(tester),
            closeTo(1.0, 0.001),
            reason:
                'Gradual 1x pinch-in at halfSpan=$half must never leak stale zoom scale into outer Transform',
          );
        }
        final shrunkRect = activePhotoRect();
        expect(shrunkRect.width / restingRect.width, closeTo(0.90, 0.03));

        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();

        expect(find.byType(ViewerPage), findsOneWidget);
        expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.002));
        final restoredRect = activePhotoRect();
        expect(restoredRect.width, closeTo(restingRect.width, 1.0));
        expect(
          (restoredRect.center - restingRect.center).distance,
          lessThan(1.0),
        );
      }

      // 2) Gradual pinchDismiss + translation offset -> reverse into zoom (> 1.01):
      // must start cleanly from 1.0 without teleporting photo center back to origin.
      {
        final g1 = await tester.startGesture(center - const Offset(100, 0));
        final g2 = await tester.startGesture(center + const Offset(100, 0));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 1; i <= 5; i++) {
          final half = 100.0 - 2.5 * i; // 97.5 -> 87.5
          final shift = Offset(6.0 * i, 8.0 * i); // +30, +40
          await g1.moveTo(center + shift - Offset(half, 0));
          await g2.moveTo(center + shift + Offset(half, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        final beforeReverseCenter = activePhotoRect().center;
        expect(
          (beforeReverseCenter - center).distance,
          greaterThan(20.0),
          reason: 'Pinch dismiss should carry finger offset before reversal',
        );

        // Reverse smoothly outward across 1.01 into zoom, wobble back across [0.96, 1.0)
        // and re-enter pinchDismiss (< 0.96) -> zero 1-frame center teleport across all transitions.
        for (final half in [94.0, 99.0, 104.0]) {
          const shift = Offset(30.0, 40.0);
          await g1.moveTo(center + shift - Offset(half, 0));
          await g2.moveTo(center + shift + Offset(half, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        final centerAt104 = activePhotoRect().center;
        expect(
          (centerAt104 - beforeReverseCenter).distance,
          lessThan(10.0),
          reason:
              'Reversing pinchDismiss -> zoom must preserve visual position without teleporting back to viewport center',
        );
        expect(
          (centerAt104 - center).distance,
          greaterThan(22.0),
          reason:
              'Carry offset must remain preserved on reversal instead of snapping to viewport center',
        );
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.01));

        // Wobble slightly inward to 0.99 (still below anti-dismiss latch 1.12):
        // must keep carry offset instead of teleporting back to viewport center!
        {
          const shift = Offset(30.0, 40.0);
          await g1.moveTo(center + shift - const Offset(99.0, 0));
          await g2.moveTo(center + shift + const Offset(99.0, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final centerAtWobble = activePhotoRect().center;
          expect(
            (centerAtWobble - centerAt104).distance,
            lessThan(10.0),
            reason:
                'Wobbling back across 1.0 -> 0.99 before latch must not teleport photo back to viewport center',
          );
          expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.001));

          // Re-enter pinchDismiss (< 0.96): must transfer visual center cleanly and keep outer zoom scale 1.0.
          await g1.moveTo(center + shift - const Offset(93.0, 0));
          await g2.moveTo(center + shift + const Offset(93.0, 0));
          await tester.pump(const Duration(milliseconds: 16));
          final centerReenteredDismiss = activePhotoRect().center;
          expect(
            (centerReenteredDismiss - centerAtWobble).distance,
            lessThan(10.0),
            reason:
                'Re-entering pinchDismiss from pre-latch zoom must carry visual center offset without snapping',
          );
          expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.001));
        }

        // Reverse outward cleanly into full zoom (> 1.3x).
        for (final half in [99.0, 105.0, 120.0, 140.0]) {
          const shift = Offset(30.0, 40.0);
          await g1.moveTo(center + shift - Offset(half, 0));
          await g2.moveTo(center + shift + Offset(half, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.3));
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(find.byType(ViewerPage), findsOneWidget);
        expect(_viewerPhotoTransformScale(tester), greaterThan(1.3));
      }

      // Reset to 1x via double-tap and tap once to restore top bar.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.02));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 360));
      await tester.pumpAndSettle();

      // 3) 2% touchdown jitter (+3% outward roll) must NOT block 1x pinch-to-dismiss or hide top bar.
      {
        final barFinder = find.descendant(
          of: find.byType(ViewerPage),
          matching: find.byType(AlbumOverlayBar),
        );
        expect(
          tester.widget<AlbumOverlayBar>(barFinder).contentOpacity!.value,
          greaterThan(0.9),
        );
        final g1 = await tester.startGesture(center - const Offset(100, 0));
        final g2 = await tester.startGesture(center + const Offset(100, 0));
        await tester.pump(const Duration(milliseconds: 16));
        await g1.moveTo(center - const Offset(103, 0));
        await g2.moveTo(center + const Offset(103, 0));
        await tester.pump(const Duration(milliseconds: 16));
        final barAfterJitter = tester.widget<AlbumOverlayBar>(barFinder);
        expect(
          barAfterJitter.contentOpacity!.value,
          greaterThan(0.9),
          reason: '3% touchdown jitter must not hide Viewer top bar',
        );
        for (final half in [98.0, 95.0, 86.0, 74.0, 62.0]) {
          await g1.moveTo(center - Offset(half, 0));
          await g2.moveTo(center + Offset(half, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await g1.up();
        await g2.up();
        await tester.pumpAndSettle();
        expect(
          find.byType(ViewerPage),
          findsNothing,
          reason:
              'Inward pinch following 3% touchdown jitter must still dismiss Viewer cleanly',
        );
      }
    },
  );

  testWidgets(
    'Two-stage under-1x pinch rubber-band keeps photo centered without top-left pull',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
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

      const center = Offset(195, 422);
      final g1 = await tester.startGesture(center - const Offset(60, 0));
      final g2 = await tester.startGesture(center + const Offset(60, 0));
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 1; i <= 6; i++) {
        final half = 60.0 + 60.0 * (i / 6);
        await g1.moveTo(center - Offset(half, 0));
        await g2.moveTo(center + Offset(half, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(_viewerPhotoTransformScale(tester), greaterThan(1.5));

      // Pinch down well below 1.0x centered on viewport center.
      for (var i = 1; i <= 10; i++) {
        final half = 120.0 - 95.0 * (i / 10);
        await g1.moveTo(center - Offset(half, 0));
        await g2.moveTo(center + Offset(half, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(_viewerPhotoTransformScale(tester), lessThan(0.92));

      final photoRect = tester.getRect(
        find
            .descendant(
              of: find.byType(ViewerPage),
              matching: find.byType(ProgressiveShotImage),
            )
            .first,
      );
      expect(
        (photoRect.center.dx - center.dx).abs(),
        lessThan(6.0),
        reason:
            'Under-1x rubber-band must stay horizontally centered instead of pulling left',
      );
      expect(
        (photoRect.center.dy - center.dy).abs(),
        lessThan(6.0),
        reason:
            'Under-1x rubber-band must stay vertically centered instead of pulling up',
      );

      await g1.up();
      await g2.up();
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(_viewerPhotoTransformScale(tester), closeTo(1.0, 0.01));
    },
  );

  testWidgets(
    'Viewer interactive dismiss fades leading Back button smoothly, boundary horizontal swipes stay open, and mid-open double-tap/pinch claim opening flight',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      // 1) Mid-open double-tap claims opening flight and zooms immediately.
      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 24));
      expect(find.byType(ViewerPage), findsOneWidget);

      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      expect(
        _viewerPhotoTransformScale(tester),
        greaterThan(1.15),
        reason:
            'Mid-open double-tap must claim opening shuttle flight and animate zoom immediately',
      );
      final liveVis = tester
          .widgetList<Visibility>(
            find.descendant(
              of: find.byType(ViewerPage),
              matching: find.byType(Visibility),
            ),
          )
          .where((v) => v.visible)
          .toList();
      expect(liveVis, isNotEmpty);
      await tester.pumpAndSettle();

      // Double-tap back to 1x and pop to CardFlow to test mid-open pinch-out.
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(195, 422));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 2) Mid-open two-finger pinch-out claims opening flight immediately.
      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pump(const Duration(milliseconds: 24));
      expect(find.byType(ViewerPage), findsOneWidget);

      const center = Offset(195, 422);
      final m1 = await tester.startGesture(center - const Offset(45, 0));
      final m2 = await tester.startGesture(center + const Offset(45, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await m1.moveTo(center - const Offset(85, 0));
      await m2.moveTo(center + const Offset(85, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_viewerPhotoTransformScale(tester), greaterThan(1.4));
      final visibleDuringPinch = tester
          .widgetList<Visibility>(
            find.descendant(
              of: find.byType(ViewerPage),
              matching: find.byType(Visibility),
            ),
          )
          .where((v) => v.visible)
          .toList();
      expect(visibleDuringPinch, isNotEmpty);
      await m1.up();
      await m2.up();
      await tester.pumpAndSettle();

      // Double-tap back to 1x and show top bar.
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(center);
      await tester.pumpAndSettle();
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 360));
      await tester.pumpAndSettle();

      // 3) Purely horizontal swipe at index 0 (right) and last index (left) must NOT dismiss Viewer.
      await tester.fling(find.byType(PageView), const Offset(240, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(-260, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(-240, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);

      // 4) Interactive drag down fades Viewer leading Back button smoothly (never hard-0 on frame 1).
      final drag = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveBy(const Offset(0, 18));
      await tester.pump(const Duration(milliseconds: 16));

      final viewerBar = tester.widget<AlbumOverlayBar>(
        find.descendant(
          of: find.byType(ViewerPage),
          matching: find.byType(AlbumOverlayBar),
        ),
      );
      final leadingAtStart = viewerBar.leadingOpacity!.value;
      final contentAtStart = viewerBar.contentOpacity!.value;
      expect(
        leadingAtStart,
        greaterThan(0.55),
        reason:
            'Viewer leading Back button must fade smoothly on interactive dismiss start instead of snapping to 0.0 on frame 1',
      );
      expect(leadingAtStart, closeTo(contentAtStart, 0.02));

      final cfBar = tester.widget<AlbumOverlayBar>(
        find.descendant(
          of: find.byType(CardFlowPage),
          matching: find.byType(AlbumOverlayBar),
        ),
      );
      expect(
        cfBar.leadingOpacity!.value,
        closeTo(0.0, 0.001),
        reason:
            'CardFlow leading Back button must stay hidden while Viewer bar is fading out (zero double-draw)',
      );
      expect(
        cfBar.contentOpacity!.value,
        closeTo(0.0, 0.001),
        reason:
            'CardFlow title/actions must stay hidden while Viewer bar is fading out (zero overlapping title ghosting)',
      );

      await drag.moveBy(const Offset(0, 48));
      await tester.pump(const Duration(milliseconds: 16));
      expect(viewerBar.leadingOpacity!.value, lessThan(leadingAtStart));

      // Drag far enough that Viewer bar is gone and CardFlow chrome is clearly fading in (> 0.25),
      // then release to commit pop and verify CardFlow title NEVER drops back to 0 and Back button NEVER snaps to 1.0!
      for (var i = 0; i < 6; i++) {
        await drag.moveBy(const Offset(0, 24));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final cfContentBeforeRelease = cfBar.contentOpacity!.value;
      final cfLeadingBeforeRelease = cfBar.leadingOpacity!.value;
      expect(cfContentBeforeRelease, greaterThan(0.25));
      expect(cfContentBeforeRelease, lessThan(0.85));
      expect(cfLeadingBeforeRelease, closeTo(cfContentBeforeRelease, 0.02));

      await drag.up();
      var prevCfContent = cfContentBeforeRelease;
      var prevCfLeading = cfLeadingBeforeRelease;
      for (var step = 0; step < 30; step++) {
        await tester.pump(const Duration(milliseconds: 8));
        final nextContent = cfBar.contentOpacity!.value;
        final nextLeading = cfBar.leadingOpacity!.value;
        expect(
          nextContent,
          greaterThanOrEqualTo(prevCfContent - 0.02),
          reason:
              'CardFlow chrome must rise monotonically after interactive dismiss release without flashing back to 0 (step $step)',
        );
        expect(
          nextLeading,
          closeTo(nextContent, 0.02),
          reason:
              'CardFlow leading Back button must stay locked to CardFlow chrome after interactive dismiss release without snapping to 1.0 (step $step)',
        );
        if (step == 0) {
          expect(
            nextLeading - prevCfLeading,
            lessThan(0.15),
            reason:
                'CardFlow leading Back button must not snap to 1.0 on frame 1 of interactive dismiss release',
          );
        }
        prevCfContent = nextContent;
        prevCfLeading = nextLeading;
      }
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      // Re-open Viewer on a 1-photo album: purely horizontal swipes (both left & right) stay in Viewer, while vertical drag still dismisses.
      await tester.runAsync(
        () => env.controller.moveSingleToTrash(env.controller.all.last),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(220, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(-220, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(0, 260), 1400);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
    },
  );

  testWidgets(
    'CardFlow pinch-in reversed to pinch-out releases CardFlowBackdropController from interactiveDismiss live blur',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 3, trashCount: 0),
      );
      addTearDown(() => _cleanupEnv(env!));

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1200, 2670));
      }
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(390, 844),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      final backdropController = tester
          .widget<CardFlowBackdropHost>(find.byType(CardFlowBackdropHost))
          .controller;
      expect(
        backdropController.phase,
        isNot(GridBackdropPhase.interactiveDismiss),
      );

      const center = Offset(195, 400);
      final g1 = await tester.startGesture(center - const Offset(100, 0));
      final g2 = await tester.startGesture(center + const Offset(100, 0));
      await tester.pump(const Duration(milliseconds: 16));

      // Pinch IN (< 1.0) -> enters interactiveDismiss.
      await g1.moveTo(center - const Offset(85, 0));
      await g2.moveTo(center + const Offset(85, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(backdropController.phase, GridBackdropPhase.interactiveDismiss);

      // Reverse to pinch OUT (>= 1.0, below Viewer open threshold) -> must release interactiveDismiss (null, not 1.0)!
      await g1.moveTo(center - const Offset(106, 0));
      await g2.moveTo(center + const Offset(106, 0));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        backdropController.phase,
        isNot(GridBackdropPhase.interactiveDismiss),
        reason:
            'Reversing CardFlow pinch-in to >= 1.0 must release interactiveDismiss with null instead of locking live blur with 1.0',
      );

      await g1.up();
      await g2.up();
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(
        backdropController.phase,
        isNot(GridBackdropPhase.interactiveDismiss),
      );
    },
  );
}
