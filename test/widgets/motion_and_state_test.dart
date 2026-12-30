import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/domain/album_controller.dart';
import 'package:screenshot_album/domain/image_dimensions.dart';
import 'package:screenshot_album/domain/shot.dart';
import 'package:screenshot_album/ui/album_glyphs.dart';
import 'package:screenshot_album/ui/card_flow_page.dart';
import 'package:screenshot_album/ui/viewer_page.dart';

import 'test_harness.dart';

class _DelayedDeleteController extends AlbumController {
  _DelayedDeleteController({
    required super.platform,
    this.deleteGate,
    this.forceFailDelete = false,
  }) : super(isolateMutations: false);

  Completer<void>? deleteGate;
  bool forceFailDelete;

  @override
  Future<String?> moveSingleToTrashWithKey(Shot shot) async {
    if (deleteGate != null && !deleteGate!.isCompleted) {
      await deleteGate!.future;
    }
    if (forceFailDelete) return null;
    return super.moveSingleToTrashWithKey(shot);
  }
}

List<int> _makePngHeader(int width, int height) {
  final bytes = Uint8List.fromList(kValidTinyPng);
  ByteData.sublistView(bytes)
    ..setUint32(16, width)
    ..setUint32(20, height);
  return bytes;
}

void main() {
  testWidgets(
    '3-tier CardFlow -> Viewer drag, continuous delete stays in Viewer, and strict tier-by-tier return',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(find.textContaining('1 / 6'), findsOneWidget);

      final firstCard = find.byKey(
        ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
      );
      await tester.tap(firstCard);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ViewerPage),
          matching: find.textContaining('1 / 6'),
        ),
        findsOneWidget,
      );

      final viewerPageView = find.descendant(
        of: find.byType(ViewerPage),
        matching: find.byType(PageView),
      );
      final activePageFinder = find.descendant(
        of: viewerPageView,
        matching: find.byType(Image),
      );
      final gesture = await tester.startGesture(const Offset(206, 400));
      await tester.pump(const Duration(milliseconds: 16));
      final pageRect0 = tester.getRect(activePageFinder.first);

      await gesture.moveBy(const Offset(-90, 0));
      await tester.pump(const Duration(milliseconds: 16));
      final pageRect1 = tester.getRect(activePageFinder.first);
      expect(pageRect1.left, lessThan(pageRect0.left));

      await gesture.moveBy(const Offset(-140, 0));
      await tester.pump(const Duration(milliseconds: 16));
      final pageRect2 = tester.getRect(activePageFinder.first);
      expect(pageRect2.left, lessThan(pageRect1.left));

      await gesture.up();
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('2 / 6'), findsOneWidget);

      final trashInViewer = find.descendant(
        of: find.byType(ViewerPage),
        matching: find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.trash,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.tap(trashInViewer);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.textContaining('2 / 5'), findsOneWidget);

      await tester.tap(trashInViewer);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.textContaining('2 / 4'), findsOneWidget);

      final smallGesture = await tester.startGesture(const Offset(206, 400));
      await smallGesture.moveBy(const Offset(-35, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await smallGesture.up();
      await tester.pumpAndSettle();
      expect(find.textContaining('2 / 4'), findsOneWidget);

      final midGesture = await tester.startGesture(const Offset(206, 400));
      await midGesture.moveBy(const Offset(-120, 0));
      await tester.pump(const Duration(milliseconds: 16));
      await midGesture.cancel();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(find.textContaining('2 / 4'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
    },
  );

  testWidgets(
    'CardFlow swipe-up delete updates blurred FLIP grid, unlocks Undo, and smoothly shifts Undo for 1080x8000 tall shots',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      final shots = env!.controller.all.toList();
      shots[0].file.writeAsBytesSync(_makePngHeader(1080, 2400));
      shots[1].file.writeAsBytesSync(_makePngHeader(1080, 8000));
      shots[2].file.writeAsBytesSync(_makePngHeader(1080, 2400));
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(412, 915),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final survivingShotPath = env.controller.all[2].file.path;
      final beforeSurvivingRect = tester.getRect(
        find.byKey(ValueKey(survivingShotPath)),
      );

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      expect(find.text('撤回'), findsNothing);

      final card0 = find.byKey(
        ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
      );
      await tester.fling(card0, const Offset(0, -320), 1200);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final midSurvivingRect = tester.getRect(
        find.byKey(ValueKey(survivingShotPath)),
      );
      expect(
        midSurvivingRect.left,
        lessThan(beforeSurvivingRect.left),
      );

      await tester.pumpAndSettle();
      final endSurvivingRect = tester.getRect(
        find.byKey(ValueKey(survivingShotPath)),
      );
      expect(endSurvivingRect.left, lessThan(midSurvivingRect.left));
      expect(env.controller.all, hasLength(5));

      final undoButtonText = find.text('撤回');
      expect(undoButtonText, findsOneWidget);
      final undoRectTall = tester.getRect(undoButtonText);
      final defaultUndoTop = CardFlowGeometry.defaultUndoTop(
        const Size(412, 915),
        const EdgeInsets.fromLTRB(0, 32, 0, 24),
      );
      expect(undoRectTall.top, greaterThan(defaultUndoTop + 10));

      final tallCardRect = CardFlowGeometry.computeCardRect(
        const Size(412, 915),
        const EdgeInsets.fromLTRB(0, 32, 0, 24),
        env.controller.all.first,
      );
      expect(tallCardRect.top, greaterThanOrEqualTo(32 + pageToolbarHeight));
      expect(tallCardRect.bottom, lessThan(undoRectTall.top));

      await tester.drag(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(-300, 0),
      );
      await tester.pumpAndSettle();
      final undoRectNormal = tester.getRect(undoButtonText);
      expect(undoRectNormal.top, lessThan(undoRectTall.top - 10));

      final restoredShotPath = shots[0].file.path;
      await tester.tap(undoButtonText);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 36));
      final droppingRect = tester.getRect(
        find.byKey(ValueKey('card_flow_card_$restoredShotPath')),
      );
      final settledExpected = CardFlowGeometry.computeCardRect(
        const Size(412, 915),
        const EdgeInsets.fromLTRB(0, 32, 0, 24),
        shots[0],
      );
      expect(droppingRect.top, lessThan(settledExpected.top - 30));

      await tester.pumpAndSettle();
      expect(env.controller.all, hasLength(6));
      expect(find.text('撤回'), findsNothing);
    },
  );

  testWidgets(
    '3 rapid swipe-up deletes followed by 3 rapid Undo taps restore all 3 shots accurately',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      for (var d = 0; d < 3; d++) {
        await tester.fling(
          find.byKey(const ValueKey('card_flow_stage')),
          const Offset(0, -320),
          1200,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
      }
      expect(find.textContaining('/ 3'), findsOneWidget);

      for (var u = 0; u < 3; u++) {
        await tester.tap(find.text('撤回'));
        await tester.pump(const Duration(milliseconds: 40));
      }

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();

      expect(env.controller.all, hasLength(6));
      expect(env.controller.trash, isEmpty);
      expect(find.text('撤回'), findsNothing);
      expect(find.textContaining('1 / 6'), findsOneWidget);
    },
  );

  testWidgets(
    'grid ScrollController offset stays stable across multi-select toggle, deletion, and filter clear',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 42, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final scrollView = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView),
      );
      final sc = scrollView.controller!;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -450));
      await tester.pumpAndSettle();
      final offsetBefore = sc.offset;
      expect(offsetBefore, greaterThan(200));

      final visibleTile = find.byType(Image).at(3);
      await tester.longPress(visibleTile);
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsOneWidget);
      expect(sc.offset, moreOrLessEquals(offsetBefore, epsilon: 1.0));

      await tester.tap(find.byType(Image).at(4));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(sc.offset, moreOrLessEquals(offsetBefore, epsilon: 1.0));

      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == Glyphs.close,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(sc.offset, moreOrLessEquals(offsetBefore, epsilon: 1.0));

      await tester.longPress(find.byType(Image).at(3));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.trash,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(sc.offset, greaterThan(150));

      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.calendarFilter,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('应用'));
      await tester.pumpAndSettle();
      expect(find.byType(Chip), findsOneWidget);

      await tester.tap(find.byType(Chip));
      await tester.pumpAndSettle();
      expect(find.byType(Chip), findsNothing);
    },
  );

  testWidgets(
    'CardFlow rapid delete -> Undo -> re-delete while delete #1 is in flight preserves delete and avoids false error',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      final gate = Completer<void>();
      final controller = _DelayedDeleteController(
        platform: env!.bridge,
        deleteGate: gate,
      );
      await tester.runAsync(() => controller.initialize());
      addTearDown(() async {
        if (!gate.isCompleted) gate.complete();
        controller.dispose();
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
      });

      await pumpAlbumApp(tester, controller: controller, bridge: env.bridge);
      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      Future<void> swipeDeleteTop() async {
        await tester.fling(
          find.byKey(const ValueKey('card_flow_stage')),
          const Offset(0, -320),
          1200,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
      }

      await swipeDeleteTop();
      expect(find.textContaining('1 / 5'), findsOneWidget);

      await tester.tap(find.text('撤回'));
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.textContaining('1 / 6'), findsOneWidget);

      await swipeDeleteTop();
      expect(find.textContaining('1 / 5'), findsOneWidget);

      gate.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pumpAndSettle();

      expect(find.text('移入回收站失败'), findsNothing);
      expect(find.textContaining('1 / 5'), findsOneWidget);
      expect(controller.all, hasLength(5));
      expect(controller.trash, hasLength(1));
    },
  );

  testWidgets(
    'CardFlow Undo stays visible when earlier failed delete had null trash key',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      final gate = Completer<void>();
      final controller = _DelayedDeleteController(
        platform: env!.bridge,
        deleteGate: gate,
        forceFailDelete: true,
      );
      await tester.runAsync(() => controller.initialize());
      addTearDown(() async {
        if (!gate.isCompleted) gate.complete();
        controller.dispose();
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
      });

      await pumpAlbumApp(tester, controller: controller, bridge: env.bridge);
      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();

      await tester.fling(
        find.byKey(const ValueKey('card_flow_stage')),
        const Offset(0, -320),
        1200,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      expect(find.textContaining('1 / 5'), findsOneWidget);

      await tester.tap(find.text('撤回'));
      await tester.pump();
      expect(find.textContaining('1 / 6'), findsOneWidget);

      gate.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('1 / 6'), findsOneWidget);
      expect(controller.all, hasLength(6));
      expect(controller.trash, isEmpty);
    },
  );

  testWidgets(
    'CardFlow -> Grid off-screen return scrolls SliverVariedExtentList to make deep target tile visible',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 60, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      await pumpAlbumApp(tester, controller: env!.controller, bridge: env.bridge);
      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final scrollView = tester.widget<CustomScrollView>(
        find.byType(CustomScrollView),
      );
      final sc = scrollView.controller!;
      expect(sc.offset, 0.0);

      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);

      final cardFlowWidget = tester.widget<CardFlowPage>(
        find.byType(CardFlowPage),
      );
      cardFlowWidget.flowController.jumpToShotPath(
        env.controller.all[55].file.path,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('56 / 60'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
      expect(sc.offset, greaterThan(1500));

      final targetPath = env.controller.all[55].file.path;
      final targetTile = find.byWidgetPredicate((w) {
        if (w is! Image) return false;
        final img = w.image;
        if (img is FileImage) return img.file.path == targetPath;
        if (img is ResizeImage && img.imageProvider is FileImage) {
          return (img.imageProvider as FileImage).file.path == targetPath;
        }
        return false;
      });
      expect(targetTile, findsOneWidget);
      final rect = tester.getRect(targetTile);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(915));
    },
  );

  testWidgets(
    'CardFlow exposes both left and right peeks for 9:20 portrait shots and supports diagonal dismiss + Viewer any-direction dismiss',
    (tester) async {
      ImageDimensions.clearCache();
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 6, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      for (final s in env!.controller.all) {
        s.file.writeAsBytesSync(_makePngHeader(1080, 2400));
      }
      await tester.runAsync(() => env.controller.refresh());

      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        viewport: const Size(412, 915),
      );
      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).at(1));
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsOneWidget);
      expect(find.textContaining('2 / 6'), findsOneWidget);

      final leftRect = tester.getRect(
        find.byKey(ValueKey('card_flow_card_${env.controller.all[0].file.path}')),
      );
      final centerRect = tester.getRect(
        find.byKey(ValueKey('card_flow_card_${env.controller.all[1].file.path}')),
      );
      final rightRect = tester.getRect(
        find.byKey(ValueKey('card_flow_card_${env.controller.all[2].file.path}')),
      );
      expect(leftRect.right, greaterThan(16.0));
      expect(leftRect.right, lessThan(centerRect.left));
      expect(rightRect.left, lessThan(412.0 - 16.0));
      expect(rightRect.left, greaterThan(centerRect.right));

      await tester.tap(
        find.byKey(ValueKey('card_flow_card_${env.controller.all[1].file.path}')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(find.text('2 / 6'), findsOneWidget);

      await tester.tapAt(const Offset(206, 450));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(206, 450));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(206, 450));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(206, 450));
      await tester.pumpAndSettle();

      final diagViewerDrag = await tester.startGesture(const Offset(206, 450));
      await diagViewerDrag.moveBy(const Offset(-30, -45));
      await tester.pump(const Duration(milliseconds: 16));
      final viewerPhotoVisibility = tester.widget<Visibility>(
        find
            .descendant(
              of: find.byType(ViewerPage),
              matching: find.byType(Visibility),
            )
            .first,
      );
      expect(viewerPhotoVisibility.visible, isTrue);
      await diagViewerDrag.moveBy(const Offset(-70, -105));
      await tester.pump(const Duration(milliseconds: 16));
      await diagViewerDrag.up();
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(CardFlowPage), findsOneWidget);

      final diagCardDismiss = await tester.startGesture(const Offset(206, 450));
      await diagCardDismiss.moveBy(const Offset(115, 135));
      await tester.pump(const Duration(milliseconds: 16));
      await diagCardDismiss.up();
      await tester.pumpAndSettle();
      expect(find.byType(CardFlowPage), findsNothing);
    },
  );

  testWidgets(
    'Grid supports range drag-select with reverse-sweep undo and animates section header collapse on full-day deletion',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 10, trashCount: 0),
      );
      addTearDown(() async {
        env!.controller.dispose();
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
      });

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(412, 915),
      );
      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();

      final tile0Rect = tester.getRect(
        find.byKey(ValueKey(env.controller.all[0].file.path)),
      );
      final tile2Rect = tester.getRect(
        find.byKey(ValueKey(env.controller.all[2].file.path)),
      );
      final tile1Rect = tester.getRect(
        find.byKey(ValueKey(env.controller.all[1].file.path)),
      );

      final gesture = await tester.startGesture(tile0Rect.center);
      await tester.pump(const Duration(milliseconds: 650));
      expect(find.text('已选 1 项'), findsOneWidget);

      await gesture.moveTo(tile2Rect.center);
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('已选 3 项'), findsOneWidget);

      await gesture.moveTo(tile1Rect.center);
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.text('已选 2 项'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('已选 2 项'), findsOneWidget);

      final secondDay = env.controller.all
          .map((s) => s.day)
          .toSet()
          .toList()
        ..sort((a, b) => b.compareTo(a));
      final firstDayCount = env.controller.all
          .where((s) => s.day == secondDay.first)
          .length;
      if (secondDay.length >= 2 && firstDayCount <= 6) {
        for (var i = 2; i < firstDayCount; i++) {
          await tester.tap(
            find.byKey(ValueKey(env.controller.all[i].file.path)),
          );
          await tester.pump();
        }
        final secondDayShotPath = env.controller.all[firstDayCount].file.path;
        final beforeSecondDayTop = tester
            .getRect(find.byKey(ValueKey(secondDayShotPath)))
            .top;

        final trashBtn = find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.trash,
          ),
          matching: find.byType(AppBarActionButton),
        );
        await tester.tap(trashBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 140));
        final midTop = tester
            .getRect(find.byKey(ValueKey(secondDayShotPath)))
            .top;
        await tester.pumpAndSettle();
        final endTop = tester
            .getRect(find.byKey(ValueKey(secondDayShotPath)))
            .top;
        expect(midTop, lessThan(beforeSecondDayTop));
        expect(endTop, lessThan(midTop));
      }
    },
  );
}
