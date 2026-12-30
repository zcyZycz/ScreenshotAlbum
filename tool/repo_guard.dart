import 'dart:io';

final class GuardViolation {
  const GuardViolation({
    required this.path,
    required this.line,
    required this.ruleId,
    required this.message,
  });

  final String path;
  final int line;
  final String ruleId;
  final String message;

  String format() => '$path:$line: [$ruleId] $message';
}

final RegExp _ignoreDirective = RegExp(
  r'repo-guard-ignore:\s*([a-z0-9_]+)\s*\|\s*reason=([^|]+)\|\s*expires=(\d{4}-\d{2}-\d{2})\s*\|\s*approved-by=([^\s|]+)',
);

String _relPath(FileSystemEntity entity, Directory root) {
  final rootPath = root.absolute.path.replaceAll('\\', '/');
  final fullPath = entity.absolute.path.replaceAll('\\', '/');
  if (fullPath.startsWith('$rootPath/')) {
    return fullPath.substring(rootPath.length + 1);
  }
  return fullPath;
}

int _lineNumberAt(String content, int offset) {
  var line = 1;
  for (var i = 0; i < offset && i < content.length; i++) {
    if (content.codeUnitAt(i) == 10) line++;
  }
  return line;
}

String? _extractBalancedParens(String source, int openParenIndex) {
  if (openParenIndex < 0 ||
      openParenIndex >= source.length ||
      source.codeUnitAt(openParenIndex) != 40) {
    return null;
  }
  var depth = 0;
  var inSingle = false;
  var inDouble = false;
  var escaped = false;
  for (var i = openParenIndex; i < source.length; i++) {
    final ch = source.codeUnitAt(i);
    if (escaped) {
      escaped = false;
      continue;
    }
    if (inSingle) {
      if (ch == 92) {
        escaped = true;
      } else if (ch == 39) {
        inSingle = false;
      }
      continue;
    }
    if (inDouble) {
      if (ch == 92) {
        escaped = true;
      } else if (ch == 34) {
        inDouble = false;
      }
      continue;
    }
    if (ch == 39) {
      inSingle = true;
    } else if (ch == 34) {
      inDouble = true;
    } else if (ch == 40) {
      depth++;
    } else if (ch == 41) {
      depth--;
      if (depth == 0) {
        return source.substring(openParenIndex, i + 1);
      }
    }
  }
  return null;
}

bool _isSuppressed({
  required List<String> lines,
  required int lineNumber,
  required String ruleId,
  required String relPath,
  required List<GuardViolation> violations,
}) {
  final candidates = <String>[
    if (lineNumber - 1 >= 0 && lineNumber - 1 < lines.length)
      lines[lineNumber - 1],
    if (lineNumber - 2 >= 0 && lineNumber - 2 < lines.length)
      lines[lineNumber - 2],
  ];
  for (final line in candidates) {
    if (!line.contains('repo-guard-ignore:')) continue;
    final match = _ignoreDirective.firstMatch(line);
    if (match == null) {
      violations.add(
        GuardViolation(
          path: relPath,
          line: lineNumber,
          ruleId: 'invalid_ignore_directive',
          message:
              'Invalid repo-guard-ignore syntax. Required: repo-guard-ignore: <rule> | reason=<why> | expires=<YYYY-MM-DD> | approved-by=<human>.',
        ),
      );
      return false;
    }
    if (match.group(1) != ruleId) continue;
    final expiry = DateTime.tryParse(match.group(3)!);
    final today = DateTime.now();
    final todayDate = DateTime(today.year, today.month, today.day);
    if (expiry == null || expiry.isBefore(todayDate)) {
      violations.add(
        GuardViolation(
          path: relPath,
          line: lineNumber,
          ruleId: 'expired_ignore_directive',
          message:
              'Suppression for [$ruleId] expired on ${match.group(3)}. Fix the underlying violation or renew with human approval.',
        ),
      );
      return false;
    }
    return true;
  }
  return false;
}

void _recordMatch({
  required String relPath,
  required String content,
  required List<String> lines,
  required int offset,
  required String ruleId,
  required String message,
  required List<GuardViolation> violations,
}) {
  final lineNumber = _lineNumberAt(content, offset);
  if (_isSuppressed(
    lines: lines,
    lineNumber: lineNumber,
    ruleId: ruleId,
    relPath: relPath,
    violations: violations,
  )) {
    return;
  }
  violations.add(
    GuardViolation(
      path: relPath,
      line: lineNumber,
      ruleId: ruleId,
      message: message,
    ),
  );
}

List<File> _collectFiles(Directory dir, bool Function(File) predicate) {
  if (!dir.existsSync()) return const [];
  final files = <File>[];
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    if (entity is File && predicate(entity)) {
      files.add(entity);
    }
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  return files;
}

void _checkDartFile(
  File file,
  Directory root,
  List<GuardViolation> violations,
) {
  final relPath = _relPath(file, root);
  final content = file.readAsStringSync();
  final lines = content.split('\n');

  final patternRules = <(RegExp, String, String, Set<String>)>[
    (
      RegExp(r'\bResizeImage\s*\('),
      'no_raw_resize_image',
      'Use ShotImageProviders (gridFallback / viewer / sized) in lib/ui/shot_image.dart so decode cache keys and eviction stay in sync.',
      const {'lib/ui/shot_image.dart'},
    ),
    (
      RegExp(r'\bFloatingHeader\s*\('),
      'no_prism_glass_breakers',
      'Use AlbumOverlayBar or buildAlbumScaffoldBar in lib/ui/glass_bar.dart (FloatingHeader injects an opaque black top scrim).',
      const {},
    ),
    (
      RegExp(r'\bLiquidGlassStyle\.pill\b'),
      'no_prism_glass_breakers',
      'Use LiquidGlassStyle.regular (LiquidGlassStyle.pill haze exceeds GPU raster budget under LiquidGlassQuality.ultra).',
      const {},
    ),
    (
      RegExp(r'\bBackdropFilter\s*\('),
      'no_prism_glass_breakers',
      'Use CardFlowBackdropHost (ImageFiltered + frozen snapshot) in lib/ui/card_flow_backdrop.dart instead of live BackdropFilter.',
      const {},
    ),
    (
      RegExp(r'\bGlassTitlePill\b'),
      'no_prism_glass_breakers',
      'Render bare AppBar title text via buildAlbumScaffoldBar in lib/ui/glass_bar.dart instead of GlassTitlePill.',
      const {},
    ),
    (
      RegExp(r'\bSystemChrome\.setSystemUIOverlayStyle\s*\('),
      'no_direct_system_overlay_style',
      'Route system bar overlay updates through EdgeToEdgeOverlay and DarkChromeScope in lib/ui/edge_to_edge.dart.',
      const {'lib/ui/edge_to_edge.dart'},
    ),
    (
      RegExp(
        r'\b(?:extends\s+PageRoute|MaterialPageRoute|CupertinoPageRoute|PageRouteBuilder)\b',
      ),
      'no_page_route_hero_flicker',
      'Extend ModalRoute (GalleryTransitionRoute in lib/ui/gallery_transition.dart) or use prism_ui HomeRoute; PageRoute triggers HeroControllerScope frame-1 offstage flicker.',
      const {},
    ),
    (
      RegExp(
        r'\b(?:CircularProgressIndicator|RefreshProgressIndicator|CupertinoActivityIndicator|LoadingIndicator)\b|\bisLoading\s*:\s*true\b',
      ),
      'no_loading_spinners',
      'Do not show loading spinners; render progressive thumbnails or cached layouts immediately.',
      const {},
    ),
    (
      RegExp(
        r'\b(?:NavigationBar|NavigationDock|FloatingFootBar|BottomNavigationBar)\s*\(',
      ),
      'no_bottom_bars',
      'Zero bottom bars allowed; place direct actions in the top bar via buildAlbumScaffoldBar in lib/ui/glass_bar.dart.',
      const {},
    ),
    (
      RegExp(r'\boverlayBrightness\s*:\s*Brightness\.dark\b'),
      'no_hardcoded_dark_overlay_bar',
      'Omit overlayBrightness on AlbumOverlayBar/buildAlbumScaffoldBar so it inherits DarkChromeScope.overlayBrightnessOf(context) and releases status-bar brightness on frame 1 of pop.',
      const {},
    ),
    (
      RegExp(
        r'\boverAndUnderCenterOpacity\s*:\s*(?!1(?:\.0+)?\b)[^\s,\)\n]+',
      ),
      'no_wheel_split_clip_opacity',
      'Set overAndUnderCenterOpacity: 1.0 on ListWheelScrollView and fade edges via ShaderMask(BlendMode.dstIn) so Impeller does not slice glyphs across the center clip seam.',
      const {},
    ),
    (
      RegExp(r'\bClipRRect\s*\('),
      'no_raw_clip_rrect',
      'Use ClipRSuperellipse (with AlbumVisualTokens.gridTileCornerRadius or CardFlowGeometry.cardCornerRadiusFor) instead of ClipRRect to keep PrismUI natural Squircle corners.',
      const {},
    ),
    (
      RegExp(r'\bonScaleStart\s*:'),
      'no_raw_scale_gesture_detector',
      'Use RawGestureDetector with EagerMultiTouchScaleRecognizer in lib/ui/motion_physics.dart instead of GestureDetector(onScaleStart: ...), which loses multi-touch arena battles under Android 8dp touchSlop.',
      const {},
    ),
    (
      RegExp(
        r'\b(?:setInteractiveDismissFactor|onInteractiveDismissFactor(?:\?\.call|!))\s*\(\s*1(?:\.0+)?\s*\)',
      ),
      'no_literal_backdrop_dismiss_one',
      'Pass null (not 1.0) to release interactive dismiss so CardFlowBackdropController returns to frozen snapshot instead of locking in live blur.',
      const {},
    ),
    (
      RegExp(r'\bSliverVariedExtentList\s*(?:\.|\()'),
      'no_sliver_varied_extent_list',
      'Use ExactExtentSliverList with ExtentPrefixTable in lib/ui/exact_extent_sliver.dart instead of SliverVariedExtentList (which extrapolates maxScrollExtent from viewport-mean height and triggers closed-loop scrollbar oscillation).',
      const {},
    ),
  ];

  for (final (pattern, ruleId, message, allowedPaths) in patternRules) {
    if (allowedPaths.contains(relPath)) continue;
    for (final match in pattern.allMatches(content)) {
      _recordMatch(
        relPath: relPath,
        content: content,
        lines: lines,
        offset: match.start,
        ruleId: ruleId,
        message: message,
        violations: violations,
      );
    }
  }

  final linearRegex = RegExp(r'\bLinearProgressIndicator\s*\(');
  for (final match in linearRegex.allMatches(content)) {
    final openIdx = content.indexOf('(', match.start);
    final args = _extractBalancedParens(content, openIdx);
    if (args == null || !RegExp(r'\bvalue\s*:').hasMatch(args)) {
      _recordMatch(
        relPath: relPath,
        content: content,
        lines: lines,
        offset: match.start,
        ruleId: 'no_loading_spinners',
        message:
            'Indeterminate LinearProgressIndicator is forbidden; pass an explicit determinate value: or remove the loading indicator.',
        violations: violations,
      );
    }
  }

  final blurRegex = RegExp(r'ImageFilter\.blur\s*\(');
  for (final match in blurRegex.allMatches(content)) {
    final openIdx = content.indexOf('(', match.start);
    final args = _extractBalancedParens(content, openIdx);
    if (args == null || !args.contains('TileMode.clamp')) {
      _recordMatch(
        relPath: relPath,
        content: content,
        lines: lines,
        offset: match.start,
        ruleId: 'require_clamped_blur',
        message:
            'Pass tileMode: ui.TileMode.clamp to ImageFilter.blur(...) so live blur edges match frozen backdrop snapshots.',
        violations: violations,
      );
    }
  }

  if (relPath.startsWith('lib/ui/')) {
    final opacityRegex = RegExp(r'\b(?:Animated)?Opacity\s*\(');
    final glassMarkers = RegExp(
      r'\b(?:AlbumOverlayBar|AlbumGlassPillButton|AlbumBarTextButton|AppBarActionButton|LiquidGlass|TonalButtonGroup|builtChild)\b',
    );
    for (final match in opacityRegex.allMatches(content)) {
      final openIdx = content.indexOf('(', match.start);
      final subtree = _extractBalancedParens(content, openIdx);
      if (subtree != null && glassMarkers.hasMatch(subtree)) {
        _recordMatch(
          relPath: relPath,
          content: content,
          lines: lines,
          offset: match.start,
          ruleId: 'no_opacity_over_glass',
          message:
              'Use prism_ui LiquidGlassFade instead of Opacity/AnimatedOpacity around LiquidGlass widgets (raw OpacityLayer breaks _LiquidGlassHostLayer capture).',
          violations: violations,
        );
      }
    }

    final imageFilteredRegex = RegExp(r'\bImageFiltered\s*\(');
    for (final match in imageFilteredRegex.allMatches(content)) {
      final openIdx = content.indexOf('(', match.start);
      final subtree = _extractBalancedParens(content, openIdx);
      if (subtree != null &&
          subtree.contains('ImageFilter.blur') &&
          subtree.contains('GlyphIcon')) {
        _recordMatch(
          relPath: relPath,
          content: content,
          lines: lines,
          offset: match.start,
          ruleId: 'no_blur_on_glyph_icon',
          message:
              'Do not wrap GlyphIcon in ImageFilter.blur (Impeller clamps to the tight glyph ink rect, creating a hard grey square); use scale + rotate + FadeTransition instead.',
          violations: violations,
        );
      }
    }

    final prismListRegex = RegExp(r'\b(?:SliverPrismList|PrismListView)\s*\(');
    for (final match in prismListRegex.allMatches(content)) {
      final openIdx = content.indexOf('(', match.start);
      final args = _extractBalancedParens(content, openIdx);
      final hasNonNullExtent =
          args != null &&
          RegExp(r'\bitemExtent\s*:\s*(?!null\b)[^\s,\)]+').hasMatch(args);
      if (!hasNonNullExtent) {
        _recordMatch(
          relPath: relPath,
          content: content,
          lines: lines,
          offset: match.start,
          ruleId: 'require_exact_prism_list_extent',
          message:
              'Pass a non-null MeasureScope-derived itemExtent to SliverPrismList/PrismListView so it uses deterministic SliverFixedExtentList without lazy 64dp maxScrollExtent drift.',
          violations: violations,
        );
      }
    }
  }
}

void _checkAndroidManifests(Directory root, List<GuardViolation> violations) {
  final androidDir = Directory('${root.path}/android');
  final manifests = _collectFiles(
    androidDir,
    (f) {
      final norm = f.path.replaceAll('\\', '/');
      return norm.endsWith('AndroidManifest.xml') &&
          !norm.contains('/debug/') &&
          !norm.contains('/profile/');
    },
  );
  final internetRegex = RegExp(r'android\.permission\.INTERNET\b');
  for (final file in manifests) {
    final relPath = _relPath(file, root);
    final content = file.readAsStringSync();
    final lines = content.split('\n');
    for (final match in internetRegex.allMatches(content)) {
      _recordMatch(
        relPath: relPath,
        content: content,
        lines: lines,
        offset: match.start,
        ruleId: 'no_internet_permission',
        message:
            'Remove android.permission.INTERNET; ScreenshotAlbum is strictly offline.',
        violations: violations,
      );
    }
  }
}

void _checkPubspec(Directory root, List<GuardViolation> violations) {
  final pubspec = File('${root.path}/pubspec.yaml');
  if (!pubspec.existsSync()) return;
  final relPath = _relPath(pubspec, root);
  final content = pubspec.readAsStringSync();
  final lines = content.split('\n');
  final localPathRegex = RegExp(
    r'(^\s*path\s*:)|([A-Za-z]:\\)|(/Users/)|(/home/)',
    multiLine: true,
  );
  for (final match in localPathRegex.allMatches(content)) {
    _recordMatch(
      relPath: relPath,
      content: content,
      lines: lines,
      offset: match.start,
      ruleId: 'no_local_pubspec_paths',
      message:
          'Remove local path overrides or machine-specific absolute paths from pubspec.yaml; pin via git ref or pub.dev.',
      violations: violations,
    );
  }
}

List<GuardViolation> checkRepo(Directory root) {
  final violations = <GuardViolation>[];
  final libDir = Directory('${root.path}/lib');
  for (final file in _collectFiles(libDir, (f) => f.path.endsWith('.dart'))) {
    _checkDartFile(file, root, violations);
  }
  _checkAndroidManifests(root, violations);
  _checkPubspec(root, violations);
  return violations;
}

int runGuard(Directory root) {
  final violations = checkRepo(root);

  if (violations.isEmpty) {
    stdout.writeln('repo_guard: OK (0 violations)');
    return 0;
  }
  stderr.writeln('repo_guard: FAILED (${violations.length} violation(s)):');
  for (final v in violations) {
    stderr.writeln('  ${v.format()}');
  }
  return 1;
}

void main(List<String> args) {
  final target = args.isNotEmpty ? Directory(args.first) : Directory.current;
  exitCode = runGuard(target);
}
