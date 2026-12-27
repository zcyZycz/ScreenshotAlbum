import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import 'album_visual_tokens.dart';

enum GridBackdropPhase { normal, inFlight, frozen, liveFlip, interactiveDismiss }

final class CardFlowBackdropController extends ChangeNotifier {
  final GlobalKey boundaryKey = GlobalKey();

  Animation<double>? _blurAnimation;
  ui.Image? _frozenBackdrop;
  bool _snapshotDirty = true;
  double _interactiveFactor = 1.0;
  double _inFlightBlurScale = 1.0;

  Timer? _freezeTimer;
  Brightness? _lastBrightness;
  int _snapshotGen = 0;
  int _sessionId = 0;
  bool _routeFlying = false;
  bool _interactiveActive = false;
  bool _open = false;
  bool _disposed = false;
  BuildContext? _sessionContext;

  Animation<double>? get blurAnimation => _blurAnimation;
  ui.Image? get frozenBackdrop => _frozenBackdrop;
  double get interactiveFactor => _interactiveFactor;
  double get inFlightBlurScale => _inFlightBlurScale;
  bool get isOpen => _open;

  GridBackdropPhase get phase {
    if (!_open) return GridBackdropPhase.normal;
    if (_routeFlying) return GridBackdropPhase.inFlight;
    if (_interactiveActive) return GridBackdropPhase.interactiveDismiss;
    if (_frozenBackdrop != null && !_snapshotDirty && _freezeTimer == null) {
      return GridBackdropPhase.frozen;
    }
    return GridBackdropPhase.liveFlip;
  }

  int beginSession(BuildContext context) {
    final sessionId = ++_sessionId;
    _snapshotGen++;
    _freezeTimer?.cancel();
    _freezeTimer = null;
    _sessionContext = context;
    _lastBrightness = Theme.brightnessOf(context);
    _replaceFrozenBackdrop(null);
    _snapshotDirty = true;
    _interactiveFactor = 1.0;
    _inFlightBlurScale = 1.0;
    _routeFlying = true;
    _interactiveActive = false;
    _open = true;
    _notify();
    return sessionId;
  }

  void attachRouteAnimation(Animation<double>? animation) {
    if (_disposed || identical(_blurAnimation, animation)) return;
    _blurAnimation = animation;
    _notify();
  }

  void setInteractiveDismissFactor(double? factor) {
    if (_disposed || !_open) return;
    if (factor == null) {
      if (!_interactiveActive && _interactiveFactor == 1.0) return;
      _interactiveActive = false;
      _interactiveFactor = 1.0;
      _notify();
      return;
    }
    _interactiveActive = true;
    _interactiveFactor = factor.clamp(0.0, 1.0);
    _notify();
  }

  void endSession({required int sessionId}) {
    if (sessionId != _sessionId) return;
    _snapshotGen++;
    _freezeTimer?.cancel();
    _freezeTimer = null;
    _sessionContext = null;
    _routeFlying = false;
    _interactiveActive = false;
    _open = false;
    _replaceFrozenBackdrop(null);
    _blurAnimation = null;
    _snapshotDirty = false;
    _interactiveFactor = 1.0;
    _inFlightBlurScale = 1.0;
    _notify();
  }

  void onFlightChanged(bool flying) {
    if (_disposed || !_open) return;
    _routeFlying = flying;
    if (flying) {
      _freezeTimer?.cancel();
      _freezeTimer = null;
      _inFlightBlurScale = _interactiveActive ? _interactiveFactor : 1.0;
      _interactiveActive = false;
      _interactiveFactor = 1.0;
    } else {
      _inFlightBlurScale = 1.0;
      if ((_frozenBackdrop == null || _snapshotDirty) &&
          _sessionContext != null &&
          _sessionContext!.mounted) {
        _scheduleRecapture(
          _sessionContext!,
          delay: const Duration(milliseconds: 60),
        );
      }
    }
    _notify();
  }

  void onBrightnessMaybeChanged(BuildContext context) {
    if (!_open || _disposed) return;
    final brightness = Theme.brightnessOf(context);
    if (_lastBrightness != null && _lastBrightness != brightness) {
      _lastBrightness = brightness;
      _snapshotDirty = true;
      _scheduleRecapture(context, delay: const Duration(milliseconds: 160));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && context.mounted && _open) {
          _notify();
        }
      });
    }
  }

  void notifyLiveGridChanged(BuildContext context) {
    if (!_open || _disposed) return;
    _snapshotDirty = true;
    _notify();
    _scheduleRecapture(context, delay: const Duration(milliseconds: 640));
  }

  void _scheduleRecapture(BuildContext context, {required Duration delay}) {
    final gen = ++_snapshotGen;
    _freezeTimer?.cancel();
    _freezeTimer = Timer(delay, () {
      _freezeTimer = null;
      if (_disposed || !context.mounted || !_open || _routeFlying) return;
      unawaited(_refreshSnapshotAndFreezeIfSettled(context, gen));
    });
  }

  Future<void> _refreshSnapshotAndFreezeIfSettled(
    BuildContext context,
    int expectedGen,
  ) async {
    await SchedulerBinding.instance.endOfFrame;
    if (_disposed ||
        !context.mounted ||
        !_open ||
        _routeFlying ||
        expectedGen != _snapshotGen) {
      return;
    }
    final next = await _captureBlurredGridSnapshotAsync(context, expectedGen);
    if (next == null) return;
    if (_disposed ||
        !context.mounted ||
        !_open ||
        _routeFlying ||
        expectedGen != _snapshotGen) {
      next.dispose();
      return;
    }
    _replaceFrozenBackdrop(next);
    _snapshotDirty = false;
    _notify();
  }

  Future<ui.Image?> _captureBlurredGridSnapshotAsync(
    BuildContext context,
    int expectedGen,
  ) async {
    if (_disposed || !context.mounted || expectedGen != _snapshotGen) {
      return null;
    }
    final ro = boundaryKey.currentContext?.findRenderObject();
    if (ro is! RenderRepaintBoundary || !ro.hasSize || ro.size.isEmpty) {
      return null;
    }
    if (ro.debugNeedsPaint) return null;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final captureRatio = (dpr * 0.35).clamp(0.65, 1.0);

    ui.Image? raw;
    ui.Picture? picture;
    try {
      raw = await ro.toImage(pixelRatio: captureRatio);
      if (_disposed || !context.mounted || expectedGen != _snapshotGen) {
        return null;
      }
      final width = raw.width.toDouble();
      final height = raw.height.toDouble();
      if (width <= 0 || height <= 0) return null;

      final sigmaPx = AlbumVisualTokens.backdropBlurSigma * captureRatio;
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final rect = Rect.fromLTWH(0, 0, width, height);
      canvas.saveLayer(
        rect,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: sigmaPx,
            sigmaY: sigmaPx,
            tileMode: ui.TileMode.clamp,
          ),
      );
      canvas.drawImage(
        raw,
        Offset.zero,
        Paint()..filterQuality = FilterQuality.medium,
      );
      canvas.restore();
      picture = recorder.endRecording();
      final blurred = await picture.toImage(raw.width, raw.height);
      if (_disposed || !context.mounted || expectedGen != _snapshotGen) {
        blurred.dispose();
        return null;
      }
      return blurred;
    } catch (_) {
      return null;
    } finally {
      picture?.dispose();
      raw?.dispose();
    }
  }

  void _replaceFrozenBackdrop(ui.Image? next) {
    final prev = _frozenBackdrop;
    _frozenBackdrop = next;
    if (prev != null && !identical(prev, next)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        prev.dispose();
      });
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _snapshotGen++;
    _freezeTimer?.cancel();
    _freezeTimer = null;
    _sessionContext = null;
    final oldImg = _frozenBackdrop;
    _frozenBackdrop = null;
    oldImg?.dispose();
    super.dispose();
  }
}

class CardFlowBackdropHost extends StatelessWidget {
  const CardFlowBackdropHost({
    super.key,
    required this.controller,
    required this.child,
  });

  final CardFlowBackdropController controller;
  final Widget child;

  Widget _maybeBlur(double sigma, Widget target) {
    if (sigma <= 0.1) return target;
    return ImageFiltered(
      imageFilter: ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: ui.TileMode.clamp,
      ),
      child: target,
    );
  }

  @override
  Widget build(BuildContext context) {
    final captured = RepaintBoundary(
      key: controller.boundaryKey,
      child: child,
    );

    return ListenableBuilder(
      listenable: controller,
      child: captured,
      builder: (_, inner) {
        switch (controller.phase) {
          case GridBackdropPhase.normal:
            return inner!;
          case GridBackdropPhase.interactiveDismiss:
            return _maybeBlur(
              AlbumVisualTokens.backdropBlurSigma *
                  controller.interactiveFactor,
              inner!,
            );
          case GridBackdropPhase.inFlight:
            final anim = controller.blurAnimation;
            if (anim == null) return inner!;
            return AnimatedBuilder(
              animation: anim,
              child: inner,
              builder: (_, gridChild) => _maybeBlur(
                AlbumVisualTokens.backdropBlurSigma *
                    anim.value.clamp(0.0, 1.0) *
                    controller.inFlightBlurScale,
                gridChild!,
              ),
            );
          case GridBackdropPhase.frozen:
            return Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: inner!,
            );
          case GridBackdropPhase.liveFlip:
            return _maybeBlur(AlbumVisualTokens.backdropBlurSigma, inner!);
        }
      },
    );
  }
}

class CardFlowBackdropOverlay extends StatefulWidget {
  const CardFlowBackdropOverlay({
    super.key,
    required this.controller,
    required this.progress,
  });

  final CardFlowBackdropController controller;
  final double progress;

  @override
  State<CardFlowBackdropOverlay> createState() =>
      _CardFlowBackdropOverlayState();
}

class _CardFlowBackdropOverlayState extends State<CardFlowBackdropOverlay> {
  final ValueNotifier<Color?> _veilColor = ValueNotifier<Color?>(null);
  late final Animation<Color?> _veilAnim = Animation.fromValueListenable(
    _veilColor,
  );

  @override
  void dispose() {
    _veilColor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = context.colorScheme.brightness == Brightness.dark;
    final baseAlpha = isDark
        ? AlbumVisualTokens.backdropDarkScrimAlpha
        : AlbumVisualTokens.backdropLightScrimAlpha;

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (_, _) {
        final effectiveProgress =
            (widget.progress * widget.controller.interactiveFactor).clamp(
              0.0,
              1.0,
            );
        _veilColor.value = isDark
            ? Color.from(
                alpha: baseAlpha * effectiveProgress,
                red: 0.02,
                green: 0.02,
                blue: 0.03,
              )
            : Color.from(
                alpha: baseAlpha * effectiveProgress,
                red: 0.03,
                green: 0.03,
                blue: 0.04,
              );
        final veil = LiquidGlassVeil(color: _veilAnim);
        if (widget.controller.phase != GridBackdropPhase.frozen) {
          return veil;
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            RawImage(
              image: widget.controller.frozenBackdrop!,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
            ),
            Positioned.fill(child: veil),
          ],
        );
      },
    );
  }
}

Widget buildCardFlowBackdrop(
  BuildContext context,
  double progress, {
  required CardFlowBackdropController controller,
}) => CardFlowBackdropOverlay(controller: controller, progress: progress);
