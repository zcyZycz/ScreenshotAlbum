import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/prism_ui.dart';

import 'domain/album_controller.dart';
import 'domain/album_snapshot.dart';
import 'domain/app_icon_pipeline.dart';
import 'domain/app_sort.dart';
import 'domain/platform_bridge.dart';
import 'domain/thumbnail_pipeline.dart';
import 'l10n/album_localizations.dart';
import 'theme/album_theme_config.dart';
import 'ui/album_visual_tokens.dart';
import 'ui/app_icon_scope.dart';
import 'ui/edge_to_edge.dart';
import 'ui/home_page.dart';
import 'ui/shot_image.dart';
import 'ui/thumbnail_scope.dart';

void configureAlbumImageCache() {
  final cache = PaintingBinding.instance.imageCache;
  cache.maximumSize = 500;
  cache.maximumSizeBytes = 128 << 20;
}

class ScreenshotAlbumApp extends StatefulWidget {
  const ScreenshotAlbumApp({
    super.key,
    this.themeConfig = const AlbumThemeConfig(),
    this.controller,
    this.platform,
    this.initialBootstrap,
    this.initialSnapshot,
    this.initialSortOrder,
  });

  final AlbumThemeConfig themeConfig;
  final AlbumController? controller;
  final PlatformBridge? platform;
  final StartupBootstrap? initialBootstrap;
  final AlbumSnapshot? initialSnapshot;
  final AppSortOrder? initialSortOrder;

  @override
  State<ScreenshotAlbumApp> createState() => _ScreenshotAlbumAppState();
}

class _ScreenshotAlbumAppState extends State<ScreenshotAlbumApp>
    with WidgetsBindingObserver {
  late final PlatformBridge _platform;
  late final ThumbnailPipeline _thumbnailPipeline;
  late final AppIconPipeline _appIconPipeline;
  late final AlbumController _controller;
  late final bool _ownsController;
  bool _prewarmPostFrameScheduled = false;
  bool _reportedFullyDrawn = false;
  final Set<String> _pendingDeferredEvictions = {};
  Timer? _deferredEvictTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    configureAlbumImageCache();
    _platform = widget.platform ?? MethodChannelPlatformBridge();
    _thumbnailPipeline = ThumbnailPipeline(platform: _platform);
    _appIconPipeline = AppIconPipeline(platform: _platform);
    final bootstrap = widget.initialBootstrap;
    if (bootstrap != null && bootstrap.cachedIcons.isNotEmpty) {
      _appIconPipeline.seedPackagePaths(
        bootstrap.cachedIcons,
        sizePx: AlbumVisualTokens.appIconRenderPx,
      );
    }
    _ownsController = widget.controller == null;
    _controller =
        widget.controller ??
        AlbumController(
          platform: _platform,
          initialBootstrap: bootstrap,
          initialSnapshot: widget.initialSnapshot,
          initialSortOrder: widget.initialSortOrder,
          onImagesInvalidated: _evictImageCaches,
        );
    _controller.addListener(_onControllerChanged);
    if (_controller.loaded) {
      _schedulePostFrameTasks(triggerInit: _ownsController);
    } else {
      unawaited(_controller.initialize());
    }
  }

  void _onControllerChanged() {
    if (_controller.loaded && !_controller.scanning) {
      _schedulePostFrameTasks(triggerInit: false);
    }
  }

  void _schedulePostFrameTasks({required bool triggerInit}) {
    if (_prewarmPostFrameScheduled) return;
    _prewarmPostFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _prewarmPostFrameScheduled = false;
      if (!mounted) return;
      if (!_reportedFullyDrawn && _controller.loaded) {
        _reportedFullyDrawn = true;
        unawaited(_platform.reportFullyDrawn());
      }
      if (triggerInit) {
        unawaited(_controller.initialize());
      }
      unawaited(_thumbnailPipeline.prewarmHeads(_controller));
      unawaited(
        _appIconPipeline.prewarmTop(
          _controller,
          sizePx: AlbumVisualTokens.appIconRenderPx,
        ),
      );
      _controller.warmSearchIndex();
    });
  }

  void _evictPathsNow(List<String> paths) {
    if (paths.isEmpty) return;
    final evictable = [
      for (final path in paths)
        if (!ShotImageProviders.isRetained(path)) path,
    ];
    if (evictable.isEmpty) return;
    _thumbnailPipeline.invalidatePaths(evictable);
    final cache = PaintingBinding.instance.imageCache;
    for (final path in evictable) {
      ShotImageProviders.evictKnown(cache, path);
    }
  }

  void _evictImageCaches(List<String> paths, {bool removed = false}) {
    if (paths.isEmpty) return;
    if (!removed) {
      _pendingDeferredEvictions.removeAll(paths);
      _evictPathsNow(paths);
      return;
    }
    _pendingDeferredEvictions.addAll(paths);
    _deferredEvictTimer?.cancel();
    _deferredEvictTimer = Timer(const Duration(milliseconds: 550), () {
      _deferredEvictTimer = null;
      if (!mounted || _pendingDeferredEvictions.isEmpty) return;
      final batch = _pendingDeferredEvictions.toList(growable: false);
      _pendingDeferredEvictions.clear();
      final missing = [
        for (final path in batch)
          if (!File(path).existsSync()) path,
      ];
      _evictPathsNow(missing);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_controller.handleAppResumed());
    }
  }

  @override
  void dispose() {
    _deferredEvictTimer?.cancel();
    _deferredEvictTimer = null;
    _pendingDeferredEvictions.clear();
    _controller.removeListener(_onControllerChanged);
    WidgetsBinding.instance.removeObserver(this);
    _thumbnailPipeline.clearMemory();
    _appIconPipeline.clear();
    _appIconPipeline.dispose();
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.themeConfig;
    return PrismApp(
      title: '截图相册',
      theme: config.buildTheme(Brightness.light),
      darkTheme: config.buildTheme(Brightness.dark),
      themeMode: config.themeMode,
      liquidGlass: config.liquidGlass,
      bannerTopInset: pageToolbarHeight + 4,
      debugShowCheckedModeBanner: false,
      localizationsDelegates: const [
        AlbumUiLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ],
      supportedLocales: const [Locale('zh', 'CN')],
      builder: (context, child) {
        final size = MediaQuery.sizeOf(context);
        final brightness = Theme.brightnessOf(context);
        return ViewScope(
          size: size,
          isMobile: size.width < 600,
          child: ThumbnailPipelineScope(
            pipeline: _thumbnailPipeline,
            child: AppIconPipelineScope(
              pipeline: _appIconPipeline,
              child: EdgeToEdgeOverlay(
                brightness: brightness,
                platform: _platform,
                child: child!,
              ),
            ),
          ),
        );
      },
      onGenerateRoute: (settings) => HomeRoute(
        settings: settings,
        builder: (_) => KeyboardInsetHold(
          child: HomePage(controller: _controller),
        ),
      ),
    );
  }
}
