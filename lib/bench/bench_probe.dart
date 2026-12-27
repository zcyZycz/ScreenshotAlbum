import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

final class BenchVariant {
  const BenchVariant({
    this.name = 'prod_ultra',
    this.glassQuality = LiquidGlassQuality.ultra,
  });

  final String name;
  final LiquidGlassQuality? glassQuality;

  static BenchVariant? current;

  static BenchVariant loadFromDeviceFile() {
    try {
      final f = File('/sdcard/Download/bench_variant.txt');
      if (!f.existsSync()) return const BenchVariant();
      final name = f.readAsStringSync().trim();
      return switch (name) {
        'prod_standard' => const BenchVariant(
            name: 'prod_standard',
            glassQuality: LiquidGlassQuality.standard,
          ),
        'prod_off' => const BenchVariant(
            name: 'prod_off',
            glassQuality: null,
          ),
        _ => const BenchVariant(),
      };
    } catch (_) {
      return const BenchVariant();
    }
  }
}

final class BenchProbe {
  BenchProbe() {
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  static BenchProbe? active;

  final Stopwatch _clock = Stopwatch()..start();
  final List<FrameTiming> _pushTimings = [];
  final List<FrameTiming> _scrollTimings = [];
  final List<FrameTiming> _flingSessionTimings = [];

  bool _collectingPush = false;
  bool _collectingScroll = false;
  bool _flingSessionActive = false;

  int? _tapUs;
  int? _ttidUs;
  int? _ttfdUs;
  String? _activeLabel;
  int _activeTotal = 0;

  final Map<String, ({int w, int h})> _resolvedImages = {};
  final Set<String> _framedTiles = {};
  final Set<String> _expectedTiles = {};
  final Set<String> _errorTiles = {};
  bool _viewportFrozen = false;
  bool _pushWindowClosed = false;
  bool _pushReported = false;
  Timer? _pushFallbackTimer;
  Timer? _scrollReportTimer;
  Timer? _flingSessionTimer;
  int _scrollRound = 0;

  void emit(String event, Map<String, Object?> data) {
    debugPrint('[ALBUM_BENCH] ${jsonEncode({'event': event, ...data})}');
  }

  void dispose() {
    _pushFallbackTimer?.cancel();
    _scrollReportTimer?.cancel();
    _flingSessionTimer?.cancel();
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }

  void _onTimings(List<FrameTiming> timings) {
    if (_collectingPush) {
      _pushTimings.addAll(timings);
    }
    if (_collectingScroll) {
      _scrollTimings.addAll(timings);
    }
    if (_flingSessionActive) {
      _flingSessionTimings.addAll(timings);
    }
  }

  void markPointerDown() {
    _tapUs = _clock.elapsedMicroseconds;
  }

  void onGridMounted({
    required String label,
    required int totalCount,
    required BuildContext context,
  }) {
    final startUs = _tapUs ?? _clock.elapsedMicroseconds;
    _activeLabel = label;
    _activeTotal = totalCount;
    _ttidUs = null;
    _ttfdUs = null;
    _pushTimings.clear();
    _resolvedImages.clear();
    _framedTiles.clear();
    _expectedTiles.clear();
    _errorTiles.clear();
    _viewportFrozen = false;
    _pushWindowClosed = false;
    _pushReported = false;
    _collectingPush = true;
    _pushFallbackTimer?.cancel();

    SchedulerBinding.instance.addPostFrameCallback((_) {
      _ttidUs ??= _clock.elapsedMicroseconds - startUs;
      Future<void>.delayed(const Duration(milliseconds: 60), () {
        _viewportFrozen = true;
        _maybeFinishPush(startUs);
      });
      Future<void>.delayed(const Duration(milliseconds: 650), () {
        _pushWindowClosed = true;
        _maybeFinishPush(startUs);
      });
    });

    _pushFallbackTimer = Timer(const Duration(seconds: 15), () {
      _pushWindowClosed = true;
      if (!_pushReported) {
        _ttfdUs ??= _clock.elapsedMicroseconds - startUs;
        Future<void>.delayed(const Duration(milliseconds: 250), () {
          _collectingPush = false;
          _reportPush(timedOut: true);
        });
      }
    });
  }

  void registerViewportTile(String key, BuildContext context) {
    if (_viewportFrozen || _pushReported) return;
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      final pos = ro.localToGlobal(Offset.zero);
      final screenH = View.of(context).physicalSize.height /
          View.of(context).devicePixelRatio;
      if (pos.dy < screenH && (pos.dy + ro.size.height) > 0) {
        _expectedTiles.add(key);
      }
      return;
    }
    _expectedTiles.add(key);
  }

  void markTileImageResolved(String key, int width, int height) {
    if (_pushReported) return;
    if (width <= 0 || height <= 0) {
      _errorTiles.add(key);
    } else {
      _resolvedImages[key] = (w: width, h: height);
    }
    _checkPushProgress();
  }

  void markTileFramePainted(String key, int? frame) {
    if (_pushReported || frame == null) return;
    _framedTiles.add(key);
    _checkPushProgress();
  }

  void markTileError(String key) {
    if (_pushReported) return;
    _errorTiles.add(key);
    _checkPushProgress();
  }

  void _checkPushProgress() {
    if (_viewportFrozen && !_pushReported) {
      final startUs = _tapUs ?? _clock.elapsedMicroseconds;
      _maybeFinishPush(startUs);
    }
  }

  void _maybeFinishPush(int startUs) {
    if (_pushReported || !_viewportFrozen) return;
    if (_expectedTiles.isEmpty && _activeTotal > 0) return;
    final allDone = _expectedTiles.every(
      (k) =>
          (_resolvedImages.containsKey(k) && _framedTiles.contains(k)) ||
          _errorTiles.contains(k),
    );
    if (allDone && _ttfdUs == null) {
      _ttfdUs = _clock.elapsedMicroseconds - startUs;
    }
    if (allDone && _pushWindowClosed) {
      Future<void>.delayed(const Duration(milliseconds: 260), () {
        _collectingPush = false;
        _reportPush(timedOut: false);
      });
    }
  }

  void _reportPush({required bool timedOut}) {
    if (_pushReported) return;
    _pushReported = true;
    _pushFallbackTimer?.cancel();
    final paintedCount = _expectedTiles
        .where((k) => _resolvedImages.containsKey(k) && _framedTiles.contains(k))
        .length;
    emit('PUSH_DONE', {
      'label': _activeLabel ?? '',
      'total': _activeTotal,
      'ttid_ms': double.parse(((_ttidUs ?? 0) / 1000.0).toStringAsFixed(2)),
      'ttfd_ms': double.parse(((_ttfdUs ?? 0) / 1000.0).toStringAsFixed(2)),
      'timed_out': timedOut,
      'tiles_expected': _expectedTiles.length,
      'tiles_painted': paintedCount,
      'decode_errors': _errorTiles.length,
      'frames': summarizeTimings(_pushTimings),
    });
  }

  void onScrollStart() {
    _scrollReportTimer?.cancel();
    _flingSessionTimer?.cancel();
    if (!_flingSessionActive) {
      _flingSessionTimings.clear();
      _flingSessionActive = true;
      _scrollRound = 0;
    }
    if (!_collectingScroll) {
      _scrollTimings.clear();
      _collectingScroll = true;
      _scrollRound++;
    }
  }

  void onScrollEnd() {
    _scrollReportTimer?.cancel();
    _flingSessionTimer?.cancel();
    _scrollReportTimer = Timer(const Duration(milliseconds: 350), () {
      if (!_collectingScroll) return;
      _collectingScroll = false;
      emit('FLING_DONE', {
        'round': _scrollRound,
        'frames': summarizeTimings(_scrollTimings),
      });
    });
    _flingSessionTimer = Timer(const Duration(milliseconds: 1400), () {
      if (!_flingSessionActive) return;
      _flingSessionActive = false;
      emit('FLING_SESSION_DONE', {
        'rounds': _scrollRound,
        'frames': summarizeTimings(_flingSessionTimings),
      });
    });
  }

  static Map<String, Object?> summarizeTimings(List<FrameTiming> list) {
    if (list.isEmpty) {
      return const {'count': 0};
    }
    final builds = [
      for (final f in list) f.buildDuration.inMicroseconds / 1000.0,
    ]..sort();
    final rasters = [
      for (final f in list) f.rasterDuration.inMicroseconds / 1000.0,
    ]..sort();
    final totals = [
      for (final f in list) f.totalSpan.inMicroseconds / 1000.0,
    ]..sort();

    final intervals = <double>[];
    for (var i = 1; i < list.length; i++) {
      final prev = list[i - 1].timestampInMicroseconds(ui.FramePhase.rasterFinish);
      final curr = list[i].timestampInMicroseconds(ui.FramePhase.rasterFinish);
      final deltaMs = (curr - prev) / 1000.0;
      if (deltaMs > 0.5 && deltaMs < 500.0) {
        intervals.add(deltaMs);
      }
    }
    intervals.sort();

    double pct(List<double> sorted, double p) {
      if (sorted.isEmpty) return 0;
      final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
      return double.parse(sorted[idx].toStringAsFixed(2));
    }

    final jankCount = totals.where((t) => t > 16.67).length;
    final severeJank = totals.where((t) => t > 33.33).length;

    return {
      'count': list.length,
      'build_p50_ms': pct(builds, 0.50),
      'build_p90_ms': pct(builds, 0.90),
      'build_p95_ms': pct(builds, 0.95),
      'build_p99_ms': pct(builds, 0.99),
      'build_max_ms': pct(builds, 1.00),
      'raster_p50_ms': pct(rasters, 0.50),
      'raster_p90_ms': pct(rasters, 0.90),
      'raster_p95_ms': pct(rasters, 0.95),
      'raster_p99_ms': pct(rasters, 0.99),
      'raster_max_ms': pct(rasters, 1.00),
      'total_p50_ms': pct(totals, 0.50),
      'total_p95_ms': pct(totals, 0.95),
      'total_max_ms': pct(totals, 1.00),
      'present_p50_ms': intervals.isEmpty ? 0 : pct(intervals, 0.50),
      'present_p95_ms': intervals.isEmpty ? 0 : pct(intervals, 0.95),
      'present_max_ms': intervals.isEmpty ? 0 : pct(intervals, 1.00),
      'jank_count': jankCount,
      'severe_jank_count': severeJank,
      'jank_pct': double.parse(
        ((jankCount * 100.0) / list.length).toStringAsFixed(1),
      ),
    };
  }
}

class BenchTileTracker extends StatefulWidget {
  const BenchTileTracker({
    super.key,
    required this.tileKey,
    required this.provider,
    required this.child,
  });

  final String tileKey;
  final ImageProvider provider;
  final Widget child;

  @override
  State<BenchTileTracker> createState() => _BenchTileTrackerState();
}

class _BenchTileTrackerState extends State<BenchTileTracker> {
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        BenchProbe.active?.registerViewportTile(widget.tileKey, context);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _attach();
  }

  @override
  void didUpdateWidget(BenchTileTracker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tileKey != widget.tileKey ||
        oldWidget.provider != widget.provider) {
      _attach();
    }
  }

  void _attach() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    final stream = widget.provider.resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener(
      (info, _) {
        BenchProbe.active?.markTileImageResolved(
          widget.tileKey,
          info.image.width,
          info.image.height,
        );
      },
      onError: (_, _) {
        BenchProbe.active?.markTileError(widget.tileKey);
      },
    );
    _stream = stream;
    _listener = listener;
    stream.addListener(listener);
  }

  @override
  void dispose() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
