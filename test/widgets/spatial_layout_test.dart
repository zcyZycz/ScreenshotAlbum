import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/ui/album_glyphs.dart';
import 'package:screenshot_album/ui/card_flow_page.dart';
import 'package:screenshot_album/ui/glass_bar.dart';
import 'package:screenshot_album/ui/viewer_page.dart';

import 'test_harness.dart';

void main() {
  void assertNoBottomBar() {
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byType(NavigationDock), findsNothing);
    expect(find.byType(FloatingFootBar), findsNothing);
  }

  void assertBareTitleAndSymmetricBar(
    WidgetTester tester,
    Finder? leadingFinder,
    List<Finder> trailingSlots,
    Size screen,
  ) {
    final titleInBar = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(Text),
    );
    expect(titleInBar, findsWidgets);
    expect(
      find.ancestor(of: titleInBar.first, matching: find.byType(LiquidGlass)),
      findsNothing,
    );
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == 'GlassTitlePill',
      ),
      findsNothing,
    );

    Rect? leadingRect;
    if (leadingFinder != null) {
      leadingRect = tester.getRect(leadingFinder);
      expect(leadingRect.width, moreOrLessEquals(44.0, epsilon: 0.5));
      expect(leadingRect.height, moreOrEqual(44.0));
      expect(leadingRect.height, moreOrLessEquals(44.0, epsilon: 0.5));
      expect(leadingRect.left, greaterThanOrEqualTo(0.0));
      expect(leadingRect.top, greaterThanOrEqualTo(32.0));
      expect(leadingRect.bottom, lessThanOrEqualTo(32.0 + pageToolbarHeight));
    }

    expect(trailingSlots, isNotEmpty);
    final rects = [for (final f in trailingSlots) tester.getRect(f)];
    for (final rect in rects) {
      expect(rect.width, greaterThanOrEqualTo(44.0));
      expect(rect.height, moreOrLessEquals(44.0, epsilon: 0.5));
      expect(rect.left, greaterThanOrEqualTo(0.0));
      expect(rect.right, lessThanOrEqualTo(screen.width));
      expect(rect.top, greaterThanOrEqualTo(32.0));
      expect(rect.bottom, lessThanOrEqualTo(32.0 + pageToolbarHeight));
      if (leadingRect != null) {
        expect(
          rect.center.dy,
          moreOrLessEquals(leadingRect.center.dy, epsilon: 0.5),
        );
      }
    }
    for (var i = 1; i < rects.length; i++) {
      expect(rects[i].top, moreOrLessEquals(rects[0].top, epsilon: 0.5));
      expect(rects[i].bottom, moreOrLessEquals(rects[0].bottom, epsilon: 0.5));
      expect(
        rects[i].left - rects[i - 1].right,
        moreOrLessEquals(barButtonGap, epsilon: 0.5),
      );
    }
  }

  testWidgets('HomePage renders real Android app icon when resolved and falls back cleanly otherwise', (tester) async {
    final env = await tester.runAsync(
      () => createSeededAlbum(
        count: 2,
        trashCount: 0,
        pkg: 'com.tencent.mm',
      ),
    );
    final otherFile = File('${env!.src.path}/plain_image.png')
      ..writeAsBytesSync(kValidTinyPng);
    final iconFile = File('${env.root.path}/mm_icon.png')
      ..writeAsBytesSync(kValidTinyPng);
    env.bridge.appIconPaths['com.tencent.mm'] = iconFile.path;
    await tester.runAsync(() => env.controller.refresh());
    expect(otherFile.existsSync(), isTrue);

    addTearDown(() async {
      env.controller.dispose();
      await env.bridge.dispose();
      if (env.root.existsSync()) env.root.deleteSync(recursive: true);
    });

    await pumpAlbumApp(
      tester,
      controller: env.controller,
      bridge: env.bridge,
    );

    final mmRow = find.widgetWithText(DecorationListItem, '微信');
    expect(
      find.descendant(of: mmRow, matching: find.byType(Image)),
      findsOneWidget,
    );
    final otherRow = find.widgetWithText(DecorationListItem, '其他图片');
    expect(
      find.descendant(
        of: otherRow,
        matching: find.byWidgetPredicate(
          (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.appSource,
        ),
      ),
      findsOneWidget,
    );
  });

  for (final screen in const [
    Size(320, 720),
    Size(360, 800),
    Size(412, 915),
  ]) {
    testWidgets(
      'spatial layout across Grid -> CardFlow -> Viewer -> Trash with symmetric 44dp bar at ${screen.width.toInt()}dp',
      (tester) async {
        const longPkg = 'com.example.verylongname';
        const longLabel = '这是一个非常长的第三方应用名称用于测试标题截断不会挤出按钮';
        final env = await tester.runAsync(
          () => createSeededAlbum(
            count: 24,
            trashCount: 6,
            pkg: longPkg,
            appLabels: {longPkg: longLabel},
          ),
        );
        addTearDown(() async {
          env!.controller.dispose();
          await env.bridge.dispose();
          if (env.root.existsSync()) env.root.deleteSync(recursive: true);
        });

        await pumpAlbumApp(
          tester,
          controller: env!.controller,
          bridge: env.bridge,
          viewport: screen,
        );

        assertNoBottomBar();
        final barRect = tester.getRect(find.byType(ScaffoldBar));
        expect(barRect.top, 0.0);
        expect(barRect.bottom, 32.0 + pageToolbarHeight);

        final bgSurface = tester.getRect(find.byType(Surface).first);
        expect(bgSurface.top, 0.0);
        expect(bgSurface.bottom, screen.height);

        final firstRowRect = tester.getRect(
          find.widgetWithText(DecorationListItem, '全部来源'),
        );
        expect(
          firstRowRect.top,
          greaterThanOrEqualTo(32.0 + pageToolbarHeight),
        );

        await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
        await tester.pumpAndSettle();
        final lastRowRect = tester.getRect(
          find.widgetWithText(DecorationListItem, longLabel),
        );
        expect(lastRowRect.bottom, lessThanOrEqualTo(screen.height - 20.0));

        await tester.tap(find.widgetWithText(DecorationListItem, longLabel));
        await tester.pumpAndSettle();
        assertNoBottomBar();
        expect(tester.takeException(), isNull);

        Finder backButton() => find.ancestor(
          of: find.byWidgetPredicate(
            (w) =>
                w is GlyphIcon &&
                w.glyph == Glyphs.backFor(TargetPlatform.android),
          ),
          matching: find.byType(AppBarActionButton),
        );
        Finder closeButton() => find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == Glyphs.close,
          ),
          matching: find.byType(AppBarActionButton),
        );

        final filterBtn = find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.calendarFilter,
          ),
          matching: find.byType(AppBarActionButton),
        );
        assertBareTitleAndSymmetricBar(tester, backButton(), [filterBtn], screen);

        await tester.longPress(find.byType(Image).first);
        await tester.pumpAndSettle();
        expect(find.text('已选 1 项'), findsOneWidget);
        expect(tester.takeException(), isNull);

        final selectAllBtn = find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == Glyphs.selectAll,
          ),
          matching: find.byType(AppBarActionButton),
        );
        final trashMoveBtn = find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.trash,
          ),
          matching: find.byType(AppBarActionButton),
        );
        expect(tester.getSize(selectAllBtn).width, greaterThanOrEqualTo(44.0));
        expect(tester.getSize(trashMoveBtn).width, greaterThanOrEqualTo(44.0));
        final gridActionGroup = find.ancestor(
          of: selectAllBtn,
          matching: find.byType(TonalButtonGroup),
        );
        assertBareTitleAndSymmetricBar(
          tester,
          closeButton(),
          [gridActionGroup],
          screen,
        );

        await tester.tap(closeButton());
        await tester.pumpAndSettle();

        await tester.tap(find.byType(Image).first);
        await tester.pumpAndSettle();
        assertNoBottomBar();
        expect(find.byType(CardFlowPage), findsOneWidget);
        expect(find.byType(ViewerPage), findsNothing);
        expect(tester.takeException(), isNull);

        final editInCardFlow = find.descendant(
          of: find.byType(CardFlowPage),
          matching: find.ancestor(
            of: find.byWidgetPredicate(
              (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.edit,
            ),
            matching: find.byType(AppBarActionButton),
          ),
        );
        final backInCardFlow = find.descendant(
          of: find.byType(CardFlowPage),
          matching: backButton(),
        );
        assertBareTitleAndSymmetricBar(
          tester,
          backInCardFlow,
          [editInCardFlow],
          screen,
        );
        expect(
          find.descendant(
            of: find.byType(CardFlowPage),
            matching: find.byWidgetPredicate(
              (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.trash,
            ),
          ),
          findsNothing,
        );
        final progressFinder = find.descendant(
          of: find.byType(CardFlowPage),
          matching: find.byType(LinearProgressIndicator),
        );
        expect(progressFinder, findsOneWidget);
        final progressRect = tester.getRect(progressFinder);
        expect(progressRect.center.dx, moreOrLessEquals(screen.width / 2, epsilon: 2.0));
        expect(progressRect.top, greaterThan(screen.height * 0.7));

        expect(
          find.descendant(
            of: find.byType(CardFlowPage),
            matching: find.byType(FloatingHeader),
          ),
          findsNothing,
        );

        final activeCard = find.byKey(
          ValueKey('card_flow_card_${env.controller.all.first.file.path}'),
        );
        final cardRect = tester.getRect(activeCard);
        final expectedCenterY = CardFlowGeometry.stageCenterY(
          screen,
          const EdgeInsets.fromLTRB(0, 32, 0, 24),
        );
        expect(
          cardRect.center.dy,
          moreOrLessEquals(expectedCenterY, epsilon: 1.5),
        );

        final rightPeekCard = find.byKey(
          ValueKey('card_flow_card_${env.controller.all[1].file.path}'),
        );
        expect(rightPeekCard, findsOneWidget);
        final rightPeekRect = tester.getRect(rightPeekCard);
        expect(rightPeekRect.left, lessThan(screen.width - 16.0));
        expect(rightPeekRect.left, greaterThan(cardRect.right));

        await tester.tap(activeCard);
        await tester.pumpAndSettle();
        assertNoBottomBar();
        expect(find.byType(ViewerPage), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ViewerPage),
            matching: find.byType(FloatingHeader),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        final editBtn = find.descendant(
          of: find.byType(ViewerPage),
          matching: find.ancestor(
            of: find.byWidgetPredicate(
              (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.edit,
            ),
            matching: find.byType(AppBarActionButton),
          ),
        );
        final backInViewer = find.descendant(
          of: find.byType(ViewerPage),
          matching: backButton(),
        );
        expect(tester.getSize(editBtn).width, greaterThanOrEqualTo(44.0));
        final viewerActionGroup = find.ancestor(
          of: editBtn,
          matching: find.byType(TonalButtonGroup),
        );
        assertBareTitleAndSymmetricBar(
          tester,
          backInViewer,
          [viewerActionGroup],
          screen,
        );

        await tester.tap(backInViewer);
        await tester.pumpAndSettle();
        expect(find.byType(ViewerPage), findsNothing);
        expect(find.byType(CardFlowPage), findsOneWidget);

        await tester.tap(backInCardFlow);
        await tester.pumpAndSettle();
        expect(find.byType(CardFlowPage), findsNothing);

        await tester.tap(backButton());
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
        await tester.pumpAndSettle();
        assertNoBottomBar();
        expect(tester.takeException(), isNull);

        assertBareTitleAndSymmetricBar(
          tester,
          backButton(),
          [
            find.widgetWithText(AlbumBarTextButton, '全部恢复'),
            find.widgetWithText(AlbumBarTextButton, '清空'),
          ],
          screen,
        );

        await tester.longPress(find.byType(Image).first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final restoreBtn = find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.restore,
          ),
          matching: find.byType(AppBarActionButton),
        );
        expect(tester.getSize(restoreBtn).width, greaterThanOrEqualTo(44.0));
        final trashActionGroup = find.ancestor(
          of: restoreBtn,
          matching: find.byType(TonalButtonGroup),
        );
        assertBareTitleAndSymmetricBar(
          tester,
          closeButton(),
          [
            trashActionGroup,
            find.widgetWithText(AlbumBarTextButton, '彻底删除'),
          ],
          screen,
        );
      },
    );
  }
}

Matcher moreOrEqual(double minVal) => greaterThanOrEqualTo(minVal - 0.5);
