import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';
import 'package:screenshot_album/theme/album_theme_config.dart';
import 'package:screenshot_album/ui/album_glyphs.dart';
import 'package:screenshot_album/ui/edge_to_edge.dart';
import 'package:screenshot_album/ui/glass_bar.dart';
import 'package:screenshot_album/ui/trash_page.dart';
import 'package:screenshot_album/ui/viewer_page.dart';

import 'test_harness.dart';

void main() {
  testWidgets(
    'Trash purge-all and multi-select purge require confirmation and preserve files on cancel',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 3),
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
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 3);

      await tester.longPress(find.byType(Image).first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AlbumBarTextButton, '彻底删除'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 3);

      await tester.tap(find.widgetWithText(AlbumBarTextButton, '彻底删除'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '彻底删除'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 2);

      await tester.tap(find.widgetWithText(AlbumBarTextButton, '清空'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 2);

      await tester.tap(find.widgetWithText(AlbumBarTextButton, '清空'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '清空'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 0);
      expect(find.text('回收站是空的'), findsOneWidget);
    },
  );

  testWidgets(
    'Trash restore-all requires confirmation and keeps trash intact when cancelled',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 1, trashCount: 3),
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
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 3);

      await tester.tap(find.widgetWithText(AlbumBarTextButton, '全部恢复'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 3);

      await tester.tap(find.widgetWithText(AlbumBarTextButton, '全部恢复'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '全部恢复').last);
      await tester.pumpAndSettle();
      expect(env.controller.trashCount, 0);
      expect(env.controller.all, hasLength(4));
    },
  );

  testWidgets(
    'DateRangeDialog wheel scroll, keyboard white-box direct edit, partial typing, leap clamp, and keyboard inset safety',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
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
        viewport: const Size(360, 720),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.calendarFilter,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ListWheelScrollView), findsNWidgets(6));

      final fromDayWheel = find.byKey(const ValueKey('from_day'));
      await tester.drag(fromDayWheel, const Offset(0, -32));
      await tester.pumpAndSettle();
      expect(find.text('11日'), findsWidgets);

      final fromYearWheel = find.byKey(const ValueKey('from_year'));
      await tester.tap(fromYearWheel);
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsOneWidget);

      await tester.enterText(find.byType(EditableText), '2');
      await tester.pump();
      expect(tester.widget<EditableText>(find.byType(EditableText)).controller.text, '2');

      await tester.enterText(find.byType(EditableText), '2025');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);
      expect(find.text('2025年'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('from_month')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '2');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      await tester.tap(fromDayWheel);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '31');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('28日'), findsWidgets);

      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.tap(find.byKey(const ValueKey('to_year')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '2024');
      await tester.pump();
      await tester.tap(find.widgetWithText(TextButton, '应用'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AlbumThemeConfig defaults to ultra + monochrome and propagates developer overrides',
    (tester) async {
      const defaults = AlbumThemeConfig();
      expect(defaults.liquidGlass, LiquidGlassQuality.ultra);
      expect(defaults.colorStyle, ColorStyle.monochrome);
      expect(defaults.themeMode, ThemeMode.system);

      final env = await tester.runAsync(
        () => createSeededAlbum(count: 1, trashCount: 0),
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
        themeConfig: defaults,
      );
      final defaultCtx = tester.element(find.text('截图相册'));
      expect(LiquidGlassScope.of(defaultCtx), isTrue);
      expect(LiquidGlassScope.qualityOf(defaultCtx), LiquidGlassQuality.ultra);

      const override = AlbumThemeConfig(
        liquidGlass: LiquidGlassQuality.standard,
        colorStyle: ColorStyle.vivid,
        seedColor: Color(0xFF007AFF),
        themeMode: ThemeMode.dark,
      );
      await pumpAlbumApp(
        tester,
        controller: env.controller,
        bridge: env.bridge,
        themeConfig: override,
      );
      final overriddenCtx = tester.element(find.text('截图相册'));
      expect(LiquidGlassScope.qualityOf(overriddenCtx), LiquidGlassQuality.standard);
      final theme = Theme.of(overriddenCtx);
      expect(theme.brightness, Brightness.dark);
      final expectedPrimary = ColorScheme.fromSeed(
        seedColor: const Color(0xFF007AFF),
        brightness: Brightness.dark,
        style: ColorStyle.vivid,
      ).primary;
      expect(theme.colorScheme.primary, expectedPrimary);
    },
  );

  testWidgets(
    'ViewerPage trash delete preserves TrashPage underneath, restores light bars on pop, and DateRangeDialog fits 320dp',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 2, trashCount: 1),
      );
      addTearDown(() async {
        env!.controller.dispose();
        await env.bridge.dispose();
        if (env.root.existsSync()) env.root.deleteSync(recursive: true);
      });

      tester.binding.platformDispatcher.platformBrightnessTestValue =
          Brightness.light;
      addTearDown(tester.binding.platformDispatcher.clearPlatformBrightnessTestValue);

      await pumpAlbumApp(
        tester,
        controller: env!.controller,
        bridge: env.bridge,
        viewport: const Size(320, 640),
      );
      expect(env.bridge.syncedBarBrightness.last, isFalse);

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.calendarFilter,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(DecorationListItem, '回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsOneWidget);
      expect(env.bridge.syncedBarBrightness.last, isTrue);

      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.trash,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '彻底删除'));
      await tester.pumpAndSettle();
      expect(find.byType(ViewerPage), findsNothing);
      expect(find.byType(TrashPage), findsOneWidget);
      expect(env.controller.trashCount, 0);
      expect(env.bridge.syncedBarBrightness.last, isFalse);
      final overlayRegion = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.descendant(
          of: find.byType(EdgeToEdgeOverlay),
          matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        ).first,
      );
      expect(overlayRegion.value.statusBarBrightness, Brightness.light);
    },
  );

  testWidgets(
    'DateRangeDialog direct switch between editable year fields commits the latest field on Apply',
    (tester) async {
      final env = await tester.runAsync(
        () => createSeededAlbum(count: 4, trashCount: 0),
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
        viewport: const Size(360, 720),
      );

      await tester.tap(find.widgetWithText(DecorationListItem, '全部来源'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.ancestor(
          of: find.byWidgetPredicate(
            (w) => w is GlyphIcon && w.glyph == AlbumGlyphs.calendarFilter,
          ),
          matching: find.byType(AppBarActionButton),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('from_year')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '2024');
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('to_year')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '2028');
      await tester.pump();

      await tester.tap(find.widgetWithText(TextButton, '应用'));
      await tester.pumpAndSettle();

      final chip = tester.widget<Chip>(find.byType(Chip));
      expect(chip.label, startsWith('2024-'));
      expect(chip.label, endsWith('至 2028-12-10'));
    },
  );
}
