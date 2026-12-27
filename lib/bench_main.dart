import 'dart:async';

import 'package:flutter/widgets.dart';

import 'app.dart';
import 'bench/bench_probe.dart';
import 'domain/album_controller.dart';
import 'domain/platform_bridge.dart';
import 'theme/album_theme_config.dart';
import 'ui/edge_to_edge.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await EdgeToEdgeOverlay.enableSystemMode();
  final variant = BenchVariant.loadFromDeviceFile();
  BenchVariant.current = variant;
  final probe = BenchProbe();
  BenchProbe.active = probe;
  probe.emit('VARIANT', {'name': variant.name});
  runApp(_BenchApp(probe: probe, variant: variant));
}

class _BenchApp extends StatefulWidget {
  const _BenchApp({required this.probe, required this.variant});

  final BenchProbe probe;
  final BenchVariant variant;

  @override
  State<_BenchApp> createState() => _BenchAppState();
}

class _BenchAppState extends State<_BenchApp> {
  final _platform = MethodChannelPlatformBridge();
  late final AlbumController _controller;
  final _scanClock = Stopwatch()..start();
  bool _readyEmitted = false;

  @override
  void initState() {
    super.initState();
    _controller = AlbumController(platform: _platform);
    _controller.addListener(_onController);
    unawaited(_controller.initialize());
  }

  void _onController() {
    if (!_readyEmitted && _controller.loaded && !_controller.scanning) {
      _readyEmitted = true;
      widget.probe.emit('READY', {
        'total': _controller.all.length,
        'apps': _controller.apps.length,
        'trash': _controller.trashCount,
        'scan_ms': _scanClock.elapsedMilliseconds,
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _emitTargets());
    }
  }

  void _emitTargets() {
    final root = WidgetsBinding.instance.rootElement;
    if (root == null) return;
    final dpr = View.of(context).devicePixelRatio;
    Offset? allCenter;
    Offset? subCenter;
    String? subLabel;

    final subCandidates = ['B站', '微信', '原神'];
    void visit(Element el) {
      final widget = el.widget;
      if (widget is Text && widget.data != null) {
        final ro = el.findRenderObject();
        if (ro is RenderBox && ro.hasSize) {
          final c = ro.localToGlobal(ro.size.center(Offset.zero));
          if (widget.data == '全部来源' && allCenter == null) {
            allCenter = Offset(c.dx * dpr, c.dy * dpr);
          } else if (widget.data == 'B站' ||
              (subCenter == null && subCandidates.contains(widget.data))) {
            subLabel = widget.data;
            subCenter = Offset(c.dx * dpr, c.dy * dpr);
          }
        }
      }
      el.visitChildren(visit);
    }

    visit(root);
    widget.probe.emit('TARGETS', {
      'all_x': allCenter?.dx.round() ?? 540,
      'all_y': allCenter?.dy.round() ?? 340,
      'sub_x': subCenter?.dx.round() ?? 540,
      'sub_y': subCenter?.dy.round() ?? 820,
      'sub_label': subLabel ?? 'unknown',
      'dpr': dpr,
    });
  }

  @override
  void dispose() {
    _controller.removeListener(_onController);
    _controller.dispose();
    widget.probe.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => widget.probe.markPointerDown(),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification is ScrollStartNotification) {
            widget.probe.onScrollStart();
          } else if (notification is ScrollEndNotification) {
            widget.probe.onScrollEnd();
          }
          return false;
        },
        child: ScreenshotAlbumApp(
          themeConfig: AlbumThemeConfig(
            liquidGlass: widget.variant.glassQuality,
          ),
          controller: _controller,
          platform: _platform,
        ),
      ),
    );
  }
}
