import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/platform_bridge.dart';

class EdgeToEdgeOverlay extends StatefulWidget {
  const EdgeToEdgeOverlay({
    super.key,
    required this.brightness,
    required this.platform,
    required this.child,
  });

  final Brightness brightness;
  final PlatformBridge? platform;
  final Widget child;

  static final ValueNotifier<int> _darkOverrideDepth = ValueNotifier<int>(0);

  @visibleForTesting
  static int get debugDarkChromeDepth => _darkOverrideDepth.value;

  static void _beginDarkChrome() => _darkOverrideDepth.value++;
  static void _endDarkChrome() {
    if (_darkOverrideDepth.value > 0) {
      _darkOverrideDepth.value--;
    }
  }

  static SystemUiOverlayStyle styleFor(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    final iconBrightness = isDark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: const Color(0x00000000),
      statusBarIconBrightness: iconBrightness,
      statusBarBrightness: brightness,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: const Color(0x00000000),
      systemNavigationBarDividerColor: const Color(0x00000000),
      systemNavigationBarIconBrightness: iconBrightness,
      systemNavigationBarContrastEnforced: false,
    );
  }

  static Future<void> enableSystemMode() =>
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  @override
  State<EdgeToEdgeOverlay> createState() => _EdgeToEdgeOverlayState();
}

class _EdgeToEdgeOverlayState extends State<EdgeToEdgeOverlay> {
  Brightness? _lastSynced;
  bool _postFrameScheduled = false;

  @override
  void initState() {
    super.initState();
    EdgeToEdgeOverlay._darkOverrideDepth.addListener(_handleDarkChromeChange);
    _scheduleSync();
  }

  @override
  void didUpdateWidget(EdgeToEdgeOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleSync();
  }

  @override
  void dispose() {
    EdgeToEdgeOverlay._darkOverrideDepth.removeListener(_handleDarkChromeChange);
    super.dispose();
  }

  bool _darkSyncScheduled = false;

  void _handleDarkChromeChange() {
    if (!mounted || _darkSyncScheduled) return;
    _darkSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _darkSyncScheduled = false;
      if (!mounted) return;
      setState(() {});
      _syncNow();
    });
  }

  void _syncNow() {
    final effective = EdgeToEdgeOverlay._darkOverrideDepth.value > 0
        ? Brightness.dark
        : widget.brightness;
    SystemChrome.setSystemUIOverlayStyle(EdgeToEdgeOverlay.styleFor(effective));
    if (_lastSynced != effective) {
      _lastSynced = effective;
      unawaited(
        widget.platform?.syncSystemBars(isDark: effective == Brightness.dark) ??
            Future<void>.value(),
      );
    }
  }

  void _scheduleSync() {
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      if (!mounted) return;
      _syncNow();
    });
  }

  @override
  Widget build(BuildContext context) {
    final effective = EdgeToEdgeOverlay._darkOverrideDepth.value > 0
        ? Brightness.dark
        : widget.brightness;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: EdgeToEdgeOverlay.styleFor(effective),
      child: widget.child,
    );
  }
}

class DarkChromeScope extends StatefulWidget {
  const DarkChromeScope({super.key, required this.builder});

  final WidgetBuilder builder;

  static Brightness overlayBrightnessOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_DarkChromeBrightnessScope>()
          ?.overlayBrightness ??
      Theme.brightnessOf(context);

  @override
  State<DarkChromeScope> createState() => _DarkChromeScopeState();
}

class _DarkChromeBrightnessScope extends InheritedWidget {
  const _DarkChromeBrightnessScope({
    required this.overlayBrightness,
    required super.child,
  });

  final Brightness overlayBrightness;

  @override
  bool updateShouldNotify(_DarkChromeBrightnessScope oldWidget) =>
      overlayBrightness != oldWidget.overlayBrightness;
}

class _DarkChromeScopeState extends State<DarkChromeScope> {
  final ValueNotifier<bool> _effectiveDarkNotifier = ValueNotifier<bool>(true);
  bool _acquired = false;
  bool _deferredSyncScheduled = false;
  Animation<double>? _routeAnim;
  ThemeData? _cachedDarkTheme;
  Color? _cachedSeedColor;

  @override
  void initState() {
    super.initState();
    EdgeToEdgeOverlay._beginDarkChrome();
    _acquired = true;
    EdgeToEdgeOverlay._darkOverrideDepth.addListener(_onDarkDepthChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final parentTheme = Theme.of(context);
    final seed = parentTheme.colorScheme.primary;
    if (_cachedDarkTheme == null || _cachedSeedColor != seed) {
      _cachedSeedColor = seed;
      final darkScheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.dark,
        style: ColorStyle.monochrome,
      );
      _cachedDarkTheme = parentTheme.copyWith(
        colorScheme: darkScheme,
        scaffoldBackgroundColor: const Color(0x00000000),
      );
    }
    final nextAnim = ModalRoute.of(context)?.animation;
    if (_routeAnim != nextAnim) {
      _routeAnim?.removeStatusListener(_onRouteStatusChanged);
      _routeAnim = nextAnim;
      _routeAnim?.addStatusListener(_onRouteStatusChanged);
    }
  }

  void _onRouteStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed) {
      _release(notify: true);
    }
  }

  void _onDarkDepthChanged() => _syncEffectiveDark();

  void _syncEffectiveDark() {
    if (!mounted) return;
    final next = _acquired || EdgeToEdgeOverlay._darkOverrideDepth.value > 0;
    if (_effectiveDarkNotifier.value == next) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_deferredSyncScheduled) return;
      _deferredSyncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _deferredSyncScheduled = false;
        if (!mounted) return;
        _effectiveDarkNotifier.value =
            _acquired || EdgeToEdgeOverlay._darkOverrideDepth.value > 0;
      });
    } else {
      _effectiveDarkNotifier.value = next;
    }
  }

  void _release({required bool notify}) {
    if (_acquired) {
      _acquired = false;
      EdgeToEdgeOverlay._endDarkChrome();
      if (notify) {
        _syncEffectiveDark();
      }
    }
  }

  @override
  void dispose() {
    EdgeToEdgeOverlay._darkOverrideDepth.removeListener(_onDarkDepthChanged);
    _routeAnim?.removeStatusListener(_onRouteStatusChanged);
    _routeAnim = null;
    _release(notify: false);
    _effectiveDarkNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final parentBrightness = Theme.brightnessOf(context);
    return Theme(
      data: _cachedDarkTheme ?? Theme.of(context),
      child: ValueListenableBuilder<bool>(
        valueListenable: _effectiveDarkNotifier,
        child: Builder(builder: widget.builder),
        builder: (_, effectiveDark, child) {
          final overlayBrightness = effectiveDark
              ? Brightness.dark
              : parentBrightness;
          return _DarkChromeBrightnessScope(
            overlayBrightness: overlayBrightness,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: EdgeToEdgeOverlay.styleFor(overlayBrightness),
              child: child!,
            ),
          );
        },
      ),
    );
  }
}
