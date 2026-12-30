import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/repo_guard.dart';

Directory _makeFixture(Map<String, String> files) {
  final dir = Directory.systemTemp.createTempSync('repo_guard_fixture_');
  for (final entry in files.entries) {
    final file = File('${dir.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
  }
  return dir;
}

void main() {
  test('current repository passes repo_guard with zero violations', () {
    expect(checkRepo(Directory.current), isEmpty);
  });

  test('fails on past raw ResizeImage outside shot_image.dart', () {
    final dir = _makeFixture({
      'lib/ui/viewer_page.dart':
          'final p = ResizeImage(FileImage(file), width: 2048, height: 4096);',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(1));
    expect(violations.single.ruleId, 'no_raw_resize_image');
    expect(violations.single.message, contains('ShotImageProviders'));
  });

  test('fails on past PrismUI LiquidGlass breakers (FloatingHeader, pill haze, BackdropFilter, GlassTitlePill)', () {
    final dir = _makeFixture({
      'lib/ui/bad_glass.dart': '''
final a = FloatingHeader(child: x);
final b = LiquidGlassStyle.pill;
final c = BackdropFilter(filter: f, child: x);
final d = GlassTitlePill();
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(4));
    expect(
      violations.every((v) => v.ruleId == 'no_prism_glass_breakers'),
      isTrue,
    );
  });

  test('fails on past raw Opacity wrapping LiquidGlass bar widgets', () {
    final dir = _makeFixture({
      'lib/ui/bad_fade.dart': '''
Widget build() => Opacity(
  opacity: 0.5,
  child: AlbumOverlayBar(listenable: l, titleOf: (_) => 'x'),
);
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(1));
    expect(violations.single.ruleId, 'no_opacity_over_glass');
    expect(violations.single.message, contains('LiquidGlassFade'));
  });

  test('fails on past unclamped ImageFilter.blur missing TileMode.clamp', () {
    final dir = _makeFixture({
      'lib/ui/card_flow_backdrop.dart':
          'final f = ui.ImageFilter.blur(sigmaX: 24, sigmaY: 24);',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(1));
    expect(violations.single.ruleId, 'require_clamped_blur');
    expect(violations.single.message, contains('TileMode.clamp'));
  });

  test('fails on past PageRoute HeroController frame-1 offstage flicker', () {
    final dir = _makeFixture({
      'lib/ui/gallery_transition.dart':
          'class GalleryTransitionRoute<T> extends PageRoute<T> {}',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(1));
    expect(violations.single.ruleId, 'no_page_route_hero_flicker');
    expect(violations.single.message, contains('ModalRoute'));
  });

  test('fails on direct SystemChrome.setSystemUIOverlayStyle outside edge_to_edge.dart', () {
    final dir = _makeFixture({
      'lib/ui/home_page.dart':
          'void f() { SystemChrome.setSystemUIOverlayStyle(style); }',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(1));
    expect(violations.single.ruleId, 'no_direct_system_overlay_style');
    expect(violations.single.message, contains('EdgeToEdgeOverlay'));
  });

  test('fails on loading spinners, indeterminate LinearProgressIndicator, and bottom bars', () {
    final dir = _makeFixture({
      'lib/ui/bad_chrome.dart': '''
final a = CircularProgressIndicator();
final b = LinearProgressIndicator(minHeight: 4);
final c = NullStatusSwitcher(isLoading: true, isEmpty: false);
final d = NavigationBar(destinations: const []);
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations, hasLength(4));
    expect(
      violations.map((v) => v.ruleId).toList(),
      [
        'no_loading_spinners',
        'no_loading_spinners',
        'no_bottom_bars',
        'no_loading_spinners',
      ],
    );
  });

  test('fails on INTERNET permission in main manifest and local paths in pubspec.yaml', () {
    final dir = _makeFixture({
      'android/app/src/main/AndroidManifest.xml':
          '<uses-permission android:name="android.permission.INTERNET" />',
      'pubspec.yaml': '''
dependencies:
  prism_ui:
    path: F:\\GitHub\\prism_ui
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations.map((v) => v.ruleId).toSet(), {
      'no_internet_permission',
      'no_local_pubspec_paths',
    });
  });

  test('enforces expiry and approval metadata on inline repo-guard-ignore exceptions', () {
    final dir = _makeFixture({
      'lib/ui/expired_ignore.dart': '''
// repo-guard-ignore: no_bottom_bars | reason=temp | expires=2020-01-01 | approved-by=owner
final x = NavigationBar(destinations: const []);
''',
      'lib/ui/valid_ignore.dart': '''
// repo-guard-ignore: no_bottom_bars | reason=temp | expires=2099-12-31 | approved-by=owner
final y = NavigationBar(destinations: const []);
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations.map((v) => v.ruleId).toList(), [
      'expired_ignore_directive',
      'no_bottom_bars',
    ]);
  });

  test('fails on hardcoded dark overlayBrightness, wheel split-clip opacity, and blurred GlyphIcon', () {
    final dir = _makeFixture({
      'lib/ui/bad_overlay.dart': '''
final bar = AlbumOverlayBar(
  listenable: l,
  overlayBrightness: Brightness.dark,
  titleOf: (_) => 'x',
);
final wheel = ListWheelScrollView.useDelegate(
  itemExtent: 32,
  overAndUnderCenterOpacity: 0.34,
  childDelegate: d,
);
final icon = ImageFiltered(
  imageFilter: ui.ImageFilter.blur(sigmaX: 4, sigmaY: 4, tileMode: ui.TileMode.clamp),
  child: GlyphIcon(g),
);
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations.map((v) => v.ruleId).toList(), [
      'no_hardcoded_dark_overlay_bar',
      'no_wheel_split_clip_opacity',
      'no_blur_on_glyph_icon',
    ]);
  });

  test('fails on raw ClipRRect, GestureDetector onScaleStart, and literal backdrop dismiss factor 1.0', () {
    final dir = _makeFixture({
      'lib/ui/bad_patterns.dart': '''
final a = ClipRRect(borderRadius: BorderRadius.circular(18), child: x);
final b = GestureDetector(onScaleStart: _onStart, child: x);
void c() {
  widget.onInteractiveDismissFactor?.call(1.0);
  widget.onInteractiveDismissFactor!(1.0);
  backdrop.setInteractiveDismissFactor(1);
}
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations.map((v) => v.ruleId).toList(), [
      'no_raw_clip_rrect',
      'no_raw_scale_gesture_detector',
      'no_literal_backdrop_dismiss_one',
      'no_literal_backdrop_dismiss_one',
      'no_literal_backdrop_dismiss_one',
    ]);
    expect(violations[0].message, contains('ClipRSuperellipse'));
    expect(violations[1].message, contains('EagerMultiTouchScaleRecognizer'));
    expect(violations[2].message, contains('null'));
  });

  test('fails on SliverVariedExtentList and SliverPrismList/PrismListView without non-null itemExtent', () {
    final dir = _makeFixture({
      'lib/ui/bad_scroll.dart': '''
final a = SliverVariedExtentList.builder(itemExtentBuilder: f, itemBuilder: b);
final b = SliverPrismList(itemCount: 10, itemBuilder: b);
final c = SliverPrismList(itemCount: 10, itemExtent: null, itemBuilder: b);
final d = PrismListView(itemCount: 10, itemBuilder: b);
final ok = SliverPrismList(itemCount: 10, itemExtent: 53.0, itemBuilder: b);
''',
    });
    addTearDown(() => dir.deleteSync(recursive: true));

    final violations = checkRepo(dir);
    expect(violations.map((v) => v.ruleId).toList(), [
      'no_sliver_varied_extent_list',
      'require_exact_prism_list_extent',
      'require_exact_prism_list_extent',
      'require_exact_prism_list_extent',
    ]);
    expect(violations[0].message, contains('ExactExtentSliverList'));
    expect(violations[1].message, contains('itemExtent'));
  });
}
