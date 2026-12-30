import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/album_controller.dart';
import '../domain/image_dimensions.dart';
import '../domain/path_utils.dart';
import '../domain/shot.dart';
import '../domain/shot_catalog.dart';
import 'album_glyphs.dart';
import 'album_visual_tokens.dart';
import 'card_flow_card.dart';
import 'edge_to_edge.dart';
import 'gallery_transition.dart';
import 'glass_bar.dart';
import 'motion_physics.dart';
import 'shot_image.dart';
import 'thumbnail_scope.dart';
import 'viewer_page.dart';

export 'card_flow_card.dart' show CardFlowGeometry;

enum _CardGestureMode {
  idle,
  undecided,
  horizontalCarousel,
  verticalDelete,
  interactiveDismiss,
  pinchZoom,
}

final class _UndoRecord {
  _UndoRecord({
    required this.shot,
    required this.insertIndex,
    this.imageKeepAlive,
  });

  final Shot shot;
  final int insertIndex;
  final ShotImageKeepAlive? imageKeepAlive;
  final Completer<String?> trashNameCompleter = Completer<String?>();
}

final class _CardSlotSpring {
  _CardSlotSpring({
    required this.dx,
    required this.dy,
    required this.scale,
    required this.opacity,
    required this.controller,
  });

  double dx;
  final double dy;
  final double scale;
  final double opacity;
  final AnimationController controller;
}

final class _CardUndoDrop {
  _CardUndoDrop({
    required this.shotPath,
    required this.startDy,
    required this.controller,
  });

  final String shotPath;
  final double startDy;
  final AnimationController controller;
}

final class _FlyingDeletedCard {
  _FlyingDeletedCard({
    required this.shot,
    required this.baseRect,
    required this.startOffset,
    required this.startRotation,
    required this.startScale,
    required this.controller,
  });

  final Shot shot;
  final Rect baseRect;
  final Offset startOffset;
  final double startRotation;
  final double startScale;
  final AnimationController controller;
}

class CardFlowController {
  Shot? Function()? _activeShotGetter;
  final ValueNotifier<String?> hiddenCardPath = ValueNotifier<String?>(null);
  bool Function(String shotPath)? _jumpToPathHandler;
  bool _disposed = false;

  Shot? get activeShot => _activeShotGetter?.call();

  bool jumpToShotPath(String shotPath) =>
      _jumpToPathHandler?.call(shotPath) ?? false;

  void setHiddenCard(String? path) {
    if (_disposed) return;
    if (hiddenCardPath.value != path) {
      hiddenCardPath.value = path;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _activeShotGetter = null;
    _jumpToPathHandler = null;
    hiddenCardPath.dispose();
  }
}

class CardFlowPage extends StatefulWidget {
  const CardFlowPage({
    super.key,
    required this.controller,
    required this.flowController,
    required this.initialShots,
    required this.initialIndex,
    this.appName,
    this.dateFilter,
    this.onActiveShotChanged,
    this.onInteractiveDismissFactor,
    this.onInteractiveHiddenTile,
    this.onRequestInteractivePop,
    this.onClaimOpeningFlight,
    this.onOptimisticMutation,
  });

  final AlbumController controller;
  final CardFlowController flowController;
  final List<Shot> initialShots;
  final int initialIndex;
  final String? appName;
  final DateRangeFilter? dateFilter;
  final ValueChanged<Shot?>? onActiveShotChanged;
  final ValueChanged<double?>? onInteractiveDismissFactor;
  final ValueChanged<String?>? onInteractiveHiddenTile;
  final InteractivePopCallback? onRequestInteractivePop;
  final GalleryFlightSnapshot? Function()? onClaimOpeningFlight;
  final VoidCallback? onOptimisticMutation;

  @override
  State<CardFlowPage> createState() => _CardFlowPageState();
}

typedef _CardVisualState = ({
  double dx,
  double dy,
  double scale,
  double opacity,
  double vx,
  double vy,
});

class _CardFlowPageState extends State<CardFlowPage>
    with TickerProviderStateMixin {
  static const double _dismissMinScale = 0.70;
  static const double _deleteMinScale = 0.93;

  late List<Shot> _shots;
  late int _index;
  late final AnimationController _pageAnim;
  late final AnimationController _deleteReturnAnim;
  late final AnimationController _dismissReturnAnim;
  late final AnimationController _pinchReturnAnim;

  final ValueNotifier<int> _barTick = ValueNotifier<int>(0);
  final ValueNotifier<double> _viewerOverlayFactor = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _chromeOpacityNotifier = ValueNotifier<double>(
    1.0,
  );
  final ValueNotifier<double> _leadingOpacityNotifier = ValueNotifier<double>(
    1.0,
  );
  late final Animation<double> _chromeOpacityAnim =
      Animation.fromValueListenable(_chromeOpacityNotifier);
  late final Animation<double> _leadingOpacityAnim =
      Animation.fromValueListenable(_leadingOpacityNotifier);
  final List<_UndoRecord> _undoStack = [];
  final Set<ShotImageKeepAlive> _inFlightRestoreKeepAlives = {};
  final List<_FlyingDeletedCard> _flyingCards = [];
  final Map<String, int> _pendingDeleteTokens = {};
  final Map<String, Shot> _optimisticallyRestored = {};
  final Map<String, _CardSlotSpring> _slotSprings = {};
  final Map<String, _CardUndoDrop> _undoDrops = {};
  final OneEuroFilter2D _dragFilter = OneEuroFilter2D();
  Future<void> _mutationTail = Future<void>.value();
  Timer? _precacheTimer;
  int _deleteTokenSeq = 0;
  int _lastPointerTimeUs = 0;

  int _clockUs() => _lastPointerTimeUs;

  _CardGestureMode _gestureMode = _CardGestureMode.idle;
  final Set<int> _activeStagePointers = {};

  bool get _scaleGestureActive => _gestureMode != _CardGestureMode.idle;
  double _prevRawPinchScale = 1.0;
  int _prevPinchPointers = 0;
  double _rawPinchScale = 1.0;
  double _pinchDisplayScale = 1.0;
  Offset _pinchOffset = Offset.zero;
  double _smoothedPinchVel = 0.0;
  int _lastPinchUpdateUs = 0;
  int? _lastPinchScaleMotionUs;
  bool _pinchVisualActive = false;
  double _pinchReturnStartScale = 1.0;
  Offset _pinchReturnStartOffset = Offset.zero;
  double _viewerOpeningBackdropFloor = 0.0;
  double _lastObservedPagePos = 0.0;

  Offset _rawGestureDelta = Offset.zero;
  Offset _rawDragAccum = Offset.zero;
  Offset _lastFilteredDrag = Offset.zero;
  Offset _deleteOffset = Offset.zero;
  Offset _deleteReturnStart = Offset.zero;
  bool _crossedDeleteDetent = false;

  Offset _dismissOffset = Offset.zero;
  Offset _dismissReturnStart = Offset.zero;
  bool _interactiveDismissActive = false;

  bool _suppressPageTick = false;
  Animation<double>? _secondaryAnim;
  Listenable? _chromeListenable;
  GalleryTransitionRoute<void>? _activeViewerRoute;

  @override
  void initState() {
    super.initState();
    _shots = List<Shot>.of(widget.initialShots);
    _index = _shots.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _shots.length - 1);
    _pageAnim = AnimationController.unbounded(
      vsync: this,
      value: _index.toDouble(),
    )..addListener(_onPageAnimTick);
    _lastObservedPagePos = _index.toDouble();
    _deleteReturnAnim = AnimationController.unbounded(vsync: this)
      ..addListener(_onDeleteReturnTick);
    _dismissReturnAnim = AnimationController.unbounded(vsync: this)
      ..addListener(_onDismissReturnTick);
    _pinchReturnAnim = AnimationController.unbounded(vsync: this)
      ..addListener(_onPinchReturnTick);

    widget.flowController._activeShotGetter = _currentShot;
    widget.flowController._jumpToPathHandler = _jumpToShotPath;
    widget.controller.addListener(_syncWithController);
    _prefetchAround(_index, immediateDims: true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextSecondary = ModalRoute.of(context)?.secondaryAnimation;
    if (_secondaryAnim != nextSecondary || _chromeListenable == null) {
      _secondaryAnim = nextSecondary;
      _chromeListenable = Listenable.merge([
        nextSecondary ?? kAlwaysDismissedAnimation,
        _viewerOverlayFactor,
      ]);
    }
  }

  @override
  void didUpdateWidget(CardFlowPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncWithController);
      widget.controller.addListener(_syncWithController);
      _syncWithController();
    }
  }

  @override
  void dispose() {
    _activeViewerRoute?.finishClosingImmediately();
    _activeViewerRoute = null;
    _clearInteractiveDismiss();
    _precacheTimer?.cancel();
    _precacheTimer = null;
    for (final record in _undoStack) {
      record.imageKeepAlive?.release(evictIfMissing: true);
    }
    _undoStack.clear();
    for (final keepAlive in _inFlightRestoreKeepAlives) {
      keepAlive.release(evictIfMissing: true);
    }
    _inFlightRestoreKeepAlives.clear();
    _clearAllSlotSprings();
    _clearAllUndoDrops();
    for (final flying in List<_FlyingDeletedCard>.of(_flyingCards)) {
      flying.controller
        ..removeListener(_onMotionTick)
        ..dispose();
    }
    _flyingCards.clear();
    widget.controller.removeListener(_syncWithController);
    if (widget.flowController._activeShotGetter == _currentShot) {
      widget.flowController._activeShotGetter = null;
    }
    if (widget.flowController._jumpToPathHandler == _jumpToShotPath) {
      widget.flowController._jumpToPathHandler = null;
    }
    _pageAnim
      ..removeListener(_onPageAnimTick)
      ..dispose();
    _deleteReturnAnim
      ..removeListener(_onDeleteReturnTick)
      ..dispose();
    _dismissReturnAnim
      ..removeListener(_onDismissReturnTick)
      ..dispose();
    _pinchReturnAnim
      ..removeListener(_onPinchReturnTick)
      ..dispose();
    _barTick.dispose();
    _viewerOverlayFactor.dispose();
    _chromeOpacityNotifier.dispose();
    _leadingOpacityNotifier.dispose();
    super.dispose();
  }

  void _setPagePosSilently(double value) {
    _suppressPageTick = true;
    _pageAnim.value = value;
    _lastObservedPagePos = value;
    _suppressPageTick = false;
  }

  void _clearInteractiveDismiss() {
    _dismissOffset = Offset.zero;
    if (_interactiveDismissActive) {
      _interactiveDismissActive = false;
      widget.onInteractiveDismissFactor?.call(null);
      widget.onActiveShotChanged?.call(_currentShot());
    }
  }

  void _cancelFlyingForShot(String shotPath) {
    for (var i = _flyingCards.length - 1; i >= 0; i--) {
      final flying = _flyingCards[i];
      if (flying.shot.file.path == shotPath) {
        _flyingCards.removeAt(i);
        flying.controller
          ..removeListener(_onMotionTick)
          ..dispose();
      }
    }
  }

  void _onMotionTick() {
    if (mounted) setState(() {});
  }

  void _disposeSlotSpring(String path) {
    final removed = _slotSprings.remove(path);
    if (removed != null) {
      removed.controller
        ..removeListener(_onMotionTick)
        ..dispose();
    }
  }

  void _clearAllSlotSprings() {
    for (final spring in _slotSprings.values) {
      spring.controller
        ..removeListener(_onMotionTick)
        ..dispose();
    }
    _slotSprings.clear();
  }

  void _disposeUndoDrop(String path) {
    final removed = _undoDrops.remove(path);
    if (removed != null) {
      removed.controller
        ..removeListener(_onMotionTick)
        ..dispose();
    }
  }

  void _clearAllUndoDrops() {
    for (final drop in _undoDrops.values) {
      drop.controller
        ..removeListener(_onMotionTick)
        ..dispose();
    }
    _undoDrops.clear();
  }

  double _consumeUndoDropDy(String path) {
    final drop = _undoDrops[path];
    if (drop == null) return 0.0;
    final dy = drop.startDy * drop.controller.value;
    _disposeUndoDrop(path);
    return dy;
  }

  void _startSlotSpring({
    required String path,
    required double dx,
    required double dy,
    required double scale,
    required double opacity,
    double initialVelocity = 0.0,
  }) {
    _disposeSlotSpring(path);
    final ctrl = AnimationController.unbounded(vsync: this, value: 1.0)
      ..addListener(_onMotionTick);
    final spring = _CardSlotSpring(
      dx: dx,
      dy: dy,
      scale: scale,
      opacity: opacity,
      controller: ctrl,
    );
    _slotSprings[path] = spring;
    unawaited(
      ctrl
          .animateWith(
            SpringSimulation(
              AlbumMotionPhysics.cardSlotProjectionSpring,
              1.0,
              0.0,
              initialVelocity.clamp(-8.0, 8.0),
              tolerance: AlbumMotionPhysics.settleTolerance,
              snapToEnd: true,
            ),
          )
          .whenComplete(() {
            if (identical(_slotSprings[path], spring)) {
              _disposeSlotSpring(path);
              if (mounted) setState(() {});
            }
          }),
    );
  }

  _CardVisualState _baseCardVisualAt(
    int index,
    double pagePos,
    Size viewport,
    EdgeInsets pad,
  ) {
    final dx = _cardHorizontalOffset(index, pagePos, viewport, pad);
    final dist = (index - pagePos).abs().clamp(0.0, 1.0);
    final scale = ui.lerpDouble(1.0, AlbumVisualTokens.cardNeighborScale, dist)!;
    final opacity = ui.lerpDouble(
      1.0,
      AlbumVisualTokens.cardNeighborOpacity,
      dist,
    )!;
    return (dx: dx, dy: 0.0, scale: scale, opacity: opacity, vx: 0.0, vy: 0.0);
  }

  Map<String, _CardVisualState> _captureVisibleCardVisuals(
    Size viewport,
    EdgeInsets pad,
  ) {
    final captured = <String, _CardVisualState>{};
    if (_shots.isEmpty) return captured;
    final pagePos = _pageAnim.value;
    final last = _shots.length - 1;
    final startIdx = (pagePos.floor() - 2).clamp(0, last);
    final endIdx = (pagePos.ceil() + 2).clamp(0, last);
    for (var i = startIdx; i <= endIdx; i++) {
      final path = _shots[i].file.path;
      final base = _baseCardVisualAt(i, pagePos, viewport, pad);
      var dx = base.dx;
      var dy = base.dy;
      var scale = base.scale;
      var opacity = base.opacity;
      var vx = 0.0;
      var vy = 0.0;
      final spring = _slotSprings[path];
      if (spring != null) {
        final v = spring.controller.value;
        final vel = spring.controller.isAnimating
            ? spring.controller.velocity
            : 0.0;
        if (v.abs() > 0.0005) {
          dx += spring.dx * v;
          dy += spring.dy * v;
          scale += spring.scale * v;
          opacity += spring.opacity * v;
          vx = spring.dx * vel;
          vy = spring.dy * vel;
        }
      }
      captured[path] = (
        dx: dx,
        dy: dy,
        scale: scale,
        opacity: opacity,
        vx: vx,
        vy: vy,
      );
    }
    return captured;
  }

  void _startKeyedSlotProjection(
    Map<String, _CardVisualState> before,
    Size viewport,
    EdgeInsets pad, {
    String? skipPath,
    double initialVelocity = 0.0,
  }) {
    if (_shots.isEmpty || before.isEmpty) {
      _clearAllSlotSprings();
      return;
    }
    final pagePos = _pageAnim.value;
    final last = _shots.length - 1;
    final startIdx = (pagePos.floor() - 2).clamp(0, last);
    final endIdx = (pagePos.ceil() + 2).clamp(0, last);
    final retained = <String>{};
    for (var i = startIdx; i <= endIdx; i++) {
      final path = _shots[i].file.path;
      if (path == skipPath) continue;
      final prev = before[path];
      if (prev == null) continue;
      final target = _baseCardVisualAt(i, pagePos, viewport, pad);
      final dDx = prev.dx - target.dx;
      final dDy = prev.dy - target.dy;
      final dScale = prev.scale - target.scale;
      final dOpacity = prev.opacity - target.opacity;
      if (dDx.abs() > 0.5 ||
          dDy.abs() > 0.5 ||
          dScale.abs() > 0.002 ||
          dOpacity.abs() > 0.005) {
        var vel = initialVelocity;
        if (prev.vx.abs() > 1.0 && dDx.abs() > 1.0) {
          vel = (prev.vx / dDx).clamp(-6.0, 6.0);
        } else if (prev.vy.abs() > 1.0 && dDy.abs() > 1.0) {
          vel = (prev.vy / dDy).clamp(-6.0, 6.0);
        }
        _startSlotSpring(
          path: path,
          dx: dDx,
          dy: dDy,
          scale: dScale,
          opacity: dOpacity,
          initialVelocity: vel,
        );
        retained.add(path);
      } else {
        _disposeSlotSpring(path);
      }
    }
    for (final path in List<String>.of(_slotSprings.keys)) {
      if (!retained.contains(path)) {
        _disposeSlotSpring(path);
      }
    }
  }

  void _absorbSlotSpringsForPageDelta(
    double oldPage,
    double nextPage,
    Size viewport,
    EdgeInsets pad,
  ) {
    if (_slotSprings.isEmpty || (nextPage - oldPage).abs() <= 1e-6) return;
    for (var i = 0; i < _shots.length; i++) {
      final spring = _slotSprings[_shots[i].file.path];
      if (spring == null) continue;
      final v = spring.controller.value;
      if (v.abs() <= 0.0005 || spring.dx.abs() <= 0.5) continue;
      final oldBaseDx = _cardHorizontalOffset(i, oldPage, viewport, pad);
      final newBaseDx = _cardHorizontalOffset(i, nextPage, viewport, pad);
      final deltaBase = newBaseDx - oldBaseDx;
      final currentSpringDx = spring.dx * v;
      if (deltaBase * currentSpringDx > 0.0) {
        final nextSpringDx = currentSpringDx.abs() <= deltaBase.abs()
            ? 0.0
            : currentSpringDx - deltaBase;
        spring.dx = nextSpringDx / v;
      }
    }
  }

  void _onPageAnimTick() {
    if (_suppressPageTick || !mounted || _shots.isEmpty) return;
    final nextPage = _pageAnim.value;
    if (_slotSprings.isNotEmpty && (nextPage - _lastObservedPagePos).abs() > 1e-6) {
      final viewport = MediaQuery.maybeSizeOf(context);
      final pad = MediaQuery.maybePaddingOf(context);
      if (viewport != null && pad != null) {
        _absorbSlotSpringsForPageDelta(_lastObservedPagePos, nextPage, viewport, pad);
      }
    }
    _lastObservedPagePos = nextPage;
    final rounded = nextPage.round().clamp(0, _shots.length - 1);
    if (rounded != _index) {
      _index = rounded;
      _barTick.value++;
      widget.onActiveShotChanged?.call(_currentShot());
      _prefetchAround(rounded);
    }
    setState(() {});
  }

  void _onDeleteReturnTick() {
    if (!mounted) return;
    final frac = _deleteReturnAnim.value.clamp(0.0, 1.5);
    setState(() {
      _deleteOffset = _deleteReturnStart * frac;
    });
  }

  void _onDismissReturnTick() {
    if (!mounted) return;
    final frac = _dismissReturnAnim.value.clamp(0.0, 1.5);
    final next = _dismissReturnStart * frac;
    final viewportH = MediaQuery.sizeOf(context).height;
    final progress = _dismissProgressFor(next, viewportH);
    if (frac <= 0.002) {
      _dismissReturnAnim.stop();
      _clearInteractiveDismiss();
    } else {
      _dismissOffset = next;
      widget.onInteractiveDismissFactor?.call(1.0 - progress);
    }
    setState(() {});
  }

  void _onPinchReturnTick() {
    if (!mounted) return;
    final frac = _pinchReturnAnim.value.clamp(0.0, 1.5);
    if (frac <= 0.002) {
      _pinchReturnAnim.stop();
      _clearPinchState();
    } else {
      final clamped = frac.clamp(0.0, 1.0);
      _pinchDisplayScale = ui.lerpDouble(1.0, _pinchReturnStartScale, clamped)!;
      _pinchOffset = _pinchReturnStartOffset * frac;
      if (_pinchDisplayScale < 1.0) {
        final shrinkProgress = ((1.0 - _pinchDisplayScale) / 0.42).clamp(
          0.0,
          1.0,
        );
        widget.onInteractiveDismissFactor?.call(1.0 - shrinkProgress);
      }
    }
    setState(() {});
  }

  void _clearPinchState() {
    _pinchVisualActive = false;
    _rawPinchScale = 1.0;
    _pinchDisplayScale = 1.0;
    _pinchOffset = Offset.zero;
    _pinchReturnStartScale = 1.0;
    _pinchReturnStartOffset = Offset.zero;
    if (_interactiveDismissActive && _dismissOffset == Offset.zero) {
      _clearInteractiveDismiss();
    }
  }

  Shot? _currentShot() {
    if (_shots.isEmpty || _index < 0 || _index >= _shots.length) return null;
    return _shots[_index];
  }

  bool _jumpToShotPath(String shotPath) {
    final idx = _shots.indexWhere((s) => s.file.path == shotPath);
    if (idx < 0) return false;
    _pageAnim.stop();
    _clearAllSlotSprings();
    _clearAllUndoDrops();
    if (idx != _index || (_pageAnim.value - idx).abs() > 0.001) {
      _setPagePosSilently(idx.toDouble());
      setState(() => _index = idx);
      _barTick.value++;
      _prefetchAround(idx);
    }
    return true;
  }

  void _prefetchAround(int center, {bool immediateDims = false}) {
    if (_shots.isEmpty) return;
    if (immediateDims) {
      final dimStart = math.max(0, center - 2);
      final dimEnd = math.min(_shots.length - 1, center + 4);
      unawaited(
        ImageDimensions.prefetch([
          for (var i = dimStart; i <= dimEnd; i++) _shots[i],
        ]),
      );
    }

    _precacheTimer?.cancel();
    _precacheTimer = Timer(const Duration(milliseconds: 140), () {
      if (!mounted || _shots.isEmpty) return;
      if (!immediateDims) {
        final dimStart = math.max(0, center - 2);
        final dimEnd = math.min(_shots.length - 1, center + 6);
        unawaited(
          ImageDimensions.prefetch([
            for (var i = dimStart; i <= dimEnd; i++) _shots[i],
          ]),
        );
      }
      final viewport = MediaQuery.sizeOf(context);
      final padding = MediaQuery.paddingOf(context);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      for (final offset in const [-1, 1]) {
        final idx = center + offset;
        if (idx < 0 || idx >= _shots.length) continue;
        final shot = _shots[idx];
        final cardRect = CardFlowGeometry.computeCardRect(
          viewport,
          padding,
          shot,
        );
        final decode = CardFlowGeometry.cardDecodeSize(cardRect.size, dpr);
        unawaited(
          precacheImage(
            ShotImageProviders.sized(
              shot.file,
              width: decode.width,
              height: decode.height,
            ),
            context,
          ).catchError((_) {}),
        );
      }
    });
  }

  void _syncWithController() {
    if (!mounted) return;
    final currentPath = _currentShot()?.file.path;
    final seen = <String>{};
    final nextShots = <Shot>[];
    final baseShots = widget.controller.filteredShots(
      appName: widget.appName,
      dateFilter: widget.dateFilter,
    );
    for (final s in baseShots) {
      final suppressedByDelete =
          _pendingDeleteTokens.containsKey(s.name) &&
          !_optimisticallyRestored.containsKey(s.name);
      if (!suppressedByDelete && seen.add(s.name)) {
        nextShots.add(s);
      }
    }
    var addedPendingRestore = false;
    for (final s in _optimisticallyRestored.values) {
      final matchesFilter =
          (widget.appName == null || s.app == widget.appName) &&
          (widget.dateFilter == null || widget.dateFilter!.matches(s.day));
      if (matchesFilter && seen.add(s.name)) {
        nextShots.add(s);
        addedPendingRestore = true;
      }
    }
    if (addedPendingRestore) {
      sortShotsNewestFirst(nextShots);
    }

    final int nextIndex;
    if (nextShots.isEmpty) {
      nextIndex = 0;
    } else if (currentPath == null) {
      nextIndex = _index.clamp(0, nextShots.length - 1);
    } else {
      final match = nextShots.indexWhere((s) => s.file.path == currentPath);
      nextIndex = match >= 0 ? match : _index.clamp(0, nextShots.length - 1);
    }

    final maxPage = math.max(0, nextShots.length - 1).toDouble();
    final listChanged =
        nextShots.length != _shots.length ||
        nextIndex != _index ||
        (nextShots.isNotEmpty &&
            _shots.isNotEmpty &&
            nextShots[nextIndex].file.path != _shots[_index].file.path);

    Map<String, _CardVisualState>? beforeVisuals;
    final viewport = MediaQuery.maybeSizeOf(context);
    final pad = MediaQuery.maybePaddingOf(context);
    if (listChanged && viewport != null && pad != null && _shots.isNotEmpty) {
      beforeVisuals = _captureVisibleCardVisuals(viewport, pad);
    }

    final draggingCarousel =
        _scaleGestureActive &&
        _gestureMode == _CardGestureMode.horizontalCarousel;
    if (draggingCarousel) {
      if (listChanged) {
        final frac = _pageAnim.value - _index;
        _setPagePosSilently(
          (nextIndex + frac).clamp(-0.35, maxPage + 0.35),
        );
      } else if (_pageAnim.value < -0.35 || _pageAnim.value > maxPage + 0.35) {
        _setPagePosSilently(_pageAnim.value.clamp(-0.35, maxPage + 0.35));
      }
    } else if (listChanged || _pageAnim.value > maxPage || _pageAnim.value < 0.0) {
      if (_pageAnim.isAnimating) {
        _pageAnim.stop();
      }
      _setPagePosSilently(nextIndex.toDouble());
    }

    if (nextShots.isEmpty) {
      _clearInteractiveDismiss();
      _deleteOffset = Offset.zero;
    }

    setState(() {
      _shots = nextShots;
      _index = nextIndex;
    });
    if (beforeVisuals != null && viewport != null && pad != null) {
      _startKeyedSlotProjection(beforeVisuals, viewport, pad);
    }
    _barTick.value++;
  }

  Future<void> _editCurrent() async {
    final shot = _currentShot();
    if (shot == null) return;
    final ok = await widget.controller.openEditor(shot);
    if (!ok && mounted) {
      BannerHost.maybeOf(context)?.show(
        '没有可用的图片编辑器',
        level: BannerLevel.warning,
      );
    }
  }

  double _cardWidthAt(int idx, Size viewport, EdgeInsets padding) {
    if (idx < 0 || idx >= _shots.length) {
      return viewport.width * 0.58;
    }
    return CardFlowGeometry.computeCardRect(
      viewport,
      padding,
      _shots[idx],
    ).width;
  }

  double _strideBetween(int fromIdx, int toIdx, Size viewport, EdgeInsets pad) {
    return CardFlowGeometry.computeNeighborStride(
      viewportWidth: viewport.width,
      focusedCardWidth: _cardWidthAt(fromIdx, viewport, pad),
      neighborCardWidth: _cardWidthAt(toIdx, viewport, pad),
    );
  }

  double _offsetAtIntegerFocus(
    int cardIdx,
    int focusIdx,
    Size viewport,
    EdgeInsets pad,
  ) {
    if (cardIdx == focusIdx) return 0.0;
    var acc = 0.0;
    if (cardIdx > focusIdx) {
      for (var k = focusIdx; k < cardIdx; k++) {
        acc += _strideBetween(k, k + 1, viewport, pad);
      }
    } else {
      for (var k = focusIdx; k > cardIdx; k--) {
        acc -= _strideBetween(k, k - 1, viewport, pad);
      }
    }
    return acc;
  }

  double _cardHorizontalOffset(
    int cardIdx,
    double pagePos,
    Size viewport,
    EdgeInsets pad,
  ) {
    if (_shots.isEmpty) return 0.0;
    final last = _shots.length - 1;
    if (pagePos < 0.0) {
      final base = _offsetAtIntegerFocus(cardIdx, 0, viewport, pad);
      final stride = _strideBetween(0, math.min(1, last), viewport, pad);
      return base - pagePos * stride;
    }
    if (pagePos > last) {
      final base = _offsetAtIntegerFocus(cardIdx, last, viewport, pad);
      final stride = _strideBetween(last, math.max(0, last - 1), viewport, pad);
      return base - (pagePos - last) * stride;
    }
    final lo = pagePos.floor().clamp(0, last);
    final hi = pagePos.ceil().clamp(0, last);
    if (lo == hi) {
      return _offsetAtIntegerFocus(cardIdx, lo, viewport, pad);
    }
    final frac = (pagePos - lo).clamp(0.0, 1.0);
    return ui.lerpDouble(
      _offsetAtIntegerFocus(cardIdx, lo, viewport, pad),
      _offsetAtIntegerFocus(cardIdx, hi, viewport, pad),
      frac,
    )!;
  }

  double _dismissProgressFor(Offset offset, double viewportH) =>
      (offset.distance / (viewportH * 0.34)).clamp(0.0, 1.0);

  ({double scale, double rotation}) _deleteVisuals(
    Offset offset,
    Size viewport,
  ) {
    final progress = (-offset.dy / (viewport.height * 0.50)).clamp(0.0, 1.0);
    return (
      scale: ui.lerpDouble(1.0, _deleteMinScale, progress)!,
      rotation: (offset.dx / math.max(1.0, viewport.width)) * 0.12,
    );
  }

  void _absorbFlightSnapshot(GalleryFlightSnapshot claimed) {
    if (!mounted) return;
    final viewport = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final idx = _shots.indexWhere((s) => s.file.path == claimed.shot.file.path);
    if (idx >= 0 && idx != _index) {
      _index = idx;
      _setPagePosSilently(idx.toDouble());
      _barTick.value++;
      widget.onActiveShotChanged?.call(_currentShot());
    }
    final targetShot = _currentShot() ?? claimed.shot;
    final baseRect = CardFlowGeometry.computeCardRect(viewport, pad, targetShot);
    final dDx = claimed.rect.center.dx - baseRect.center.dx;
    final dDy = claimed.rect.center.dy - baseRect.center.dy;
    final dScale =
        (claimed.rect.width / math.max(1.0, baseRect.width)).clamp(0.45, 2.2) -
        1.0;
    if (dDx.abs() > 0.5 || dDy.abs() > 0.5 || dScale.abs() > 0.002) {
      _startSlotSpring(
        path: targetShot.file.path,
        dx: dDx,
        dy: dDy,
        scale: dScale,
        opacity: 0.0,
      );
    }
  }

  void _absorbActiveFlights() {
    final viewer = _activeViewerRoute;
    if (viewer != null && viewer.isClosing) {
      final claimed = viewer.claimClosingFlight();
      _activeViewerRoute = null;
      _viewerOverlayFactor.value = 0.0;
      widget.flowController.setHiddenCard(null);
      if (claimed != null) {
        _absorbFlightSnapshot(claimed);
      }
    }
    final opening = widget.onClaimOpeningFlight?.call();
    if (opening != null) {
      widget.flowController.setHiddenCard(null);
      _absorbFlightSnapshot(opening);
    }
  }

  void _stopAllInterruptibleAnimations({bool preserveLiveOffsets = false}) {
    if (_pageAnim.isAnimating) _pageAnim.stop();
    if (_deleteReturnAnim.isAnimating) {
      _deleteReturnAnim.stop();
      if (!preserveLiveOffsets) {
        _deleteOffset = Offset.zero;
      }
    }
    if (_dismissReturnAnim.isAnimating) {
      _dismissReturnAnim.stop();
      if (!preserveLiveOffsets) {
        _clearInteractiveDismiss();
      }
    }
    if (_pinchReturnAnim.isAnimating) {
      _pinchReturnAnim.stop();
      if (!preserveLiveOffsets) {
        _clearPinchState();
      }
    }
  }

  double _pinchExpandRatioFor(Size viewport, EdgeInsets pad, Shot shot) {
    final baseCardRect = CardFlowGeometry.computeCardRect(viewport, pad, shot);
    final viewerRect = ViewerPage.computeTargetRect(viewport, pad, shot);
    final widthRatio = viewerRect.width / math.max(1.0, baseCardRect.width);
    final heightRatio = viewerRect.height / math.max(1.0, baseCardRect.height);
    return math.max(1.18, math.max(widthRatio, heightRatio));
  }

  ({
    Rect rect,
    double radius,
    double shadow,
    double expandProgress,
    double shrinkProgress,
  })
  _computePinchVisuals(Size viewport, EdgeInsets pad, Shot shot) {
    final baseRect = CardFlowGeometry.computeCardRect(viewport, pad, shot);
    final baseRadius = CardFlowGeometry.cardCornerRadiusFor(baseRect.size);
    final viewerRect = ViewerPage.computeTargetRect(viewport, pad, shot);
    final expandRatio = _pinchExpandRatioFor(viewport, pad, shot);
    if (_pinchDisplayScale >= 1.0) {
      final expandProgress =
          ((_pinchDisplayScale - 1.0) / (expandRatio - 1.0)).clamp(0.0, 1.0);
      final overScale = _pinchDisplayScale > expandRatio
          ? _pinchDisplayScale / expandRatio
          : 1.0;
      final lerped = Rect.lerp(baseRect, viewerRect, expandProgress)!;
      final offsetDamp = ui.lerpDouble(1.0, 0.35, expandProgress)!;
      final rect = Rect.fromCenter(
        center: lerped.center + _pinchOffset * offsetDamp,
        width: lerped.width * overScale,
        height: lerped.height * overScale,
      );
      return (
        rect: rect,
        radius: ui.lerpDouble(baseRadius, 0.0, expandProgress)!,
        shadow: (1.0 - expandProgress).clamp(0.0, 1.0),
        expandProgress: expandProgress,
        shrinkProgress: 0.0,
      );
    }
    final shrinkProgress = ((1.0 - _pinchDisplayScale) / 0.42).clamp(0.0, 1.0);
    final rect = Rect.fromCenter(
      center: baseRect.center + _pinchOffset,
      width: baseRect.width * _pinchDisplayScale,
      height: baseRect.height * _pinchDisplayScale,
    );
    return (
      rect: rect,
      radius: ui.lerpDouble(
        baseRadius,
        AlbumVisualTokens.gridTileCornerRadius,
        shrinkProgress,
      )!,
      shadow: (1.0 - shrinkProgress * 0.6).clamp(0.0, 1.0),
      expandProgress: 0.0,
      shrinkProgress: shrinkProgress,
    );
  }

  void _enterPinchMode(int nowUs) {
    _gestureMode = _CardGestureMode.pinchZoom;
    _deleteOffset = Offset.zero;
    if (_interactiveDismissActive) {
      _clearInteractiveDismiss();
    } else {
      _dismissOffset = Offset.zero;
    }
    _setPagePosSilently(_index.toDouble());
    if (!_pinchVisualActive) {
      _pinchVisualActive = true;
      _rawPinchScale = 1.0;
      _pinchDisplayScale = 1.0;
      _pinchOffset = Offset.zero;
    }
    _smoothedPinchVel = 0.0;
    _lastPinchUpdateUs = nowUs;
    _lastPinchScaleMotionUs = null;
    setState(() {});
  }

  void _onScaleStart(ScaleStartDetails details) {
    if (_shots.isEmpty) return;
    final nowUs = _clockUs();
    if (!_scaleGestureActive) {
      _absorbActiveFlights();
      final resumingDelete =
          _deleteReturnAnim.isAnimating && _deleteOffset.distance > 1.0;
      final resumingDismiss =
          _dismissReturnAnim.isAnimating && _dismissOffset.distance > 1.0;
      final resumingPinch = _pinchReturnAnim.isAnimating && _pinchVisualActive;
      _stopAllInterruptibleAnimations(preserveLiveOffsets: true);
      if (details.pointerCount >= 2 || resumingPinch) {
        _rawPinchScale = resumingPinch ? _pinchDisplayScale : 1.0;
        _enterPinchMode(nowUs);
      } else if (resumingDelete) {
        _gestureMode = _CardGestureMode.verticalDelete;
        _rawGestureDelta = _deleteOffset;
        _rawDragAccum = _deleteOffset;
        _lastFilteredDrag = _deleteOffset;
        _dragFilter.reset(_deleteOffset, nowUs);
        _crossedDeleteDetent =
            _deleteOffset.dy <= -AlbumVisualTokens.cardDeleteThreshold;
      } else if (resumingDismiss) {
        _gestureMode = _CardGestureMode.interactiveDismiss;
        _rawGestureDelta = _dismissOffset;
        _rawDragAccum = _dismissOffset;
        _lastFilteredDrag = _dismissOffset;
        _dragFilter.reset(_dismissOffset, nowUs);
        _crossedDeleteDetent = false;
      } else {
        _deleteOffset = Offset.zero;
        if (_interactiveDismissActive) {
          _clearInteractiveDismiss();
        }
        if (_pinchVisualActive) {
          _clearPinchState();
        }
        _gestureMode = _CardGestureMode.undecided;
        _rawGestureDelta = Offset.zero;
        _rawDragAccum = Offset.zero;
        _lastFilteredDrag = Offset.zero;
        _dragFilter.reset(Offset.zero, nowUs);
        _crossedDeleteDetent = false;
      }
    } else if (details.pointerCount >= 2 &&
        _gestureMode != _CardGestureMode.pinchZoom &&
        (_gestureMode == _CardGestureMode.undecided ||
            _rawDragAccum.distance < 64.0)) {
      _enterPinchMode(nowUs);
    }

    _prevRawPinchScale = 1.0;
    _prevPinchPointers = details.pointerCount;
  }

  Offset _dampedDeleteOffset(Offset filtered, Size viewport) {
    final dy = filtered.dy > 0
        ? AlbumMotionPhysics.rubberBand(filtered.dy, 72.0, coefficient: 0.42)
        : AlbumMotionPhysics.dampedDrag(
            filtered.dy,
            viewport.height * 0.24,
            viewport.height * 0.45,
            coefficient: 0.62,
          );
    final dx = AlbumMotionPhysics.rubberBand(
      filtered.dx * 0.22,
      viewport.width * 0.14,
      coefficient: 0.55,
    );
    return Offset(dx, dy);
  }

  Offset _dampedDismissOffset(Offset filtered, Size viewport) {
    final dx = AlbumMotionPhysics.dampedDrag(
      filtered.dx,
      viewport.width * 0.35,
      viewport.width * 0.45,
      coefficient: 0.55,
    );
    final dy = filtered.dy < 0
        ? AlbumMotionPhysics.rubberBand(filtered.dy, 72.0, coefficient: 0.40)
        : AlbumMotionPhysics.dampedDrag(
            filtered.dy,
            viewport.height * 0.34,
            viewport.height * 0.45,
            coefficient: 0.55,
          );
    return Offset(dx, dy);
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (_shots.isEmpty || !_scaleGestureActive) return;
    final viewport = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final nowUs = _clockUs();

    if (details.pointerCount != _prevPinchPointers) {
      _prevRawPinchScale = details.scale;
      _prevPinchPointers = details.pointerCount;
      if (details.pointerCount >= 2 &&
          _gestureMode != _CardGestureMode.pinchZoom &&
          (_gestureMode == _CardGestureMode.undecided ||
              _rawDragAccum.distance < 64.0)) {
        _enterPinchMode(nowUs);
      }
      return;
    }

    final delta = details.focalPointDelta;
    final rawRatio = _prevRawPinchScale > 1e-6
        ? (details.scale / _prevRawPinchScale)
        : 1.0;
    _prevRawPinchScale = details.scale;

    if (_gestureMode == _CardGestureMode.pinchZoom) {
      final current = _currentShot();
      if (current == null) return;
      final dtSec = (nowUs - _lastPinchUpdateUs) / 1000000.0;
      if (dtSec > 0.001 && rawRatio > 0.0 && (rawRatio - 1.0).abs() > 1e-5) {
        final instantVel = (rawRatio - 1.0) / dtSec;
        _smoothedPinchVel = _smoothedPinchVel * 0.55 + instantVel * 0.45;
        _lastPinchScaleMotionUs = nowUs;
      } else if (_lastPinchScaleMotionUs != null &&
          nowUs - _lastPinchScaleMotionUs! > 120000) {
        _smoothedPinchVel = 0.0;
      }
      _lastPinchUpdateUs = nowUs;

      _rawPinchScale = (_rawPinchScale * rawRatio).clamp(0.35, 3.2);
      _pinchOffset += delta;

      final expandRatio = _pinchExpandRatioFor(viewport, pad, current);
      if (_rawPinchScale >= 1.0) {
        if (_interactiveDismissActive) {
          _clearInteractiveDismiss();
        }
        if (_rawPinchScale <= expandRatio) {
          _pinchDisplayScale = _rawPinchScale;
        } else {
          final over = (_rawPinchScale - expandRatio) / expandRatio;
          final banded = AlbumMotionPhysics.rubberBand(
            over,
            0.25,
            coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
          );
          _pinchDisplayScale = expandRatio * (1.0 + banded);
        }
      } else {
        if (!_interactiveDismissActive) {
          _interactiveDismissActive = true;
          widget.onInteractiveHiddenTile?.call(current.file.path);
        }
        _pinchDisplayScale = _rawPinchScale >= 0.55
            ? _rawPinchScale
            : (0.55 -
                      AlbumMotionPhysics.rubberBand(
                        0.55 - _rawPinchScale,
                        0.20,
                        coefficient:
                            AlbumMotionPhysics.zoomRubberBandCoefficient,
                      ))
                  .clamp(0.42, 0.55);
        final shrinkProgress = ((1.0 - _pinchDisplayScale) / 0.42).clamp(
          0.0,
          1.0,
        );
        widget.onInteractiveDismissFactor?.call(1.0 - shrinkProgress);
      }
      setState(() {});
      return;
    }

    if (_gestureMode == _CardGestureMode.undecided) {
      if (details.pointerCount >= 2) {
        _enterPinchMode(nowUs);
        return;
      }
      _rawGestureDelta += delta;
      if (_rawGestureDelta.distance < 4.0) return;

      final dx = _rawGestureDelta.dx;
      final dy = _rawGestureDelta.dy;
      final current = _currentShot();
      if (dy < 0 && -dy >= dx.abs() * 0.85) {
        _gestureMode = _CardGestureMode.verticalDelete;
        final dropDy = current == null
            ? 0.0
            : _consumeUndoDropDy(current.file.path);
        _rawDragAccum = _rawGestureDelta + Offset(0.0, dropDy);
        _dragFilter.reset(_rawDragAccum, nowUs);
        _deleteOffset = _dampedDeleteOffset(_rawDragAccum, viewport);
        _setPagePosSilently(_index.toDouble());
        setState(() {});
      } else if (dy > 0 && dy >= dx.abs() * 0.70) {
        _gestureMode = _CardGestureMode.interactiveDismiss;
        final dropDy = current == null
            ? 0.0
            : _consumeUndoDropDy(current.file.path);
        _rawDragAccum = _rawGestureDelta + Offset(0.0, dropDy);
        _dragFilter.reset(_rawDragAccum, nowUs);
        _dismissOffset = _dampedDismissOffset(_rawDragAccum, viewport);
        _setPagePosSilently(_index.toDouble());
        _interactiveDismissActive = true;
        if (current != null) {
          widget.onInteractiveHiddenTile?.call(current.file.path);
        }
        widget.onInteractiveDismissFactor?.call(
          1.0 - _dismissProgressFor(_dismissOffset, viewport.height),
        );
        setState(() {});
      } else {
        _gestureMode = _CardGestureMode.horizontalCarousel;
        _rawDragAccum = _rawGestureDelta;
        _lastFilteredDrag = _rawDragAccum;
        _dragFilter.reset(_rawDragAccum, nowUs);
        _applyHorizontalDelta(_rawGestureDelta.dx, viewport, pad);
      }
      return;
    }

    switch (_gestureMode) {
      case _CardGestureMode.horizontalCarousel:
        _rawDragAccum += delta;
        final nextFiltered = _dragFilter.filter(_rawDragAccum, nowUs);
        final stepDx = nextFiltered.dx - _lastFilteredDrag.dx;
        _lastFilteredDrag = nextFiltered;
        _applyHorizontalDelta(stepDx, viewport, pad);
      case _CardGestureMode.verticalDelete:
        _rawDragAccum += delta;
        final filtered = _dragFilter.filter(_rawDragAccum, nowUs);
        final nextOffset = _dampedDeleteOffset(filtered, viewport);
        if (!_crossedDeleteDetent &&
            nextOffset.dy <= -AlbumVisualTokens.cardDeleteThreshold) {
          _crossedDeleteDetent = true;
          HapticFeedback.selectionClick();
        } else if (_crossedDeleteDetent &&
            nextOffset.dy > -AlbumVisualTokens.cardDeleteThreshold * 0.82) {
          _crossedDeleteDetent = false;
        }
        setState(() => _deleteOffset = nextOffset);
      case _CardGestureMode.interactiveDismiss:
        _rawDragAccum += delta;
        final filtered = _dragFilter.filter(_rawDragAccum, nowUs);
        final next = _dampedDismissOffset(filtered, viewport);
        final progress = _dismissProgressFor(next, viewport.height);
        widget.onInteractiveDismissFactor?.call(1.0 - progress);
        setState(() => _dismissOffset = next);
      case _CardGestureMode.idle:
      case _CardGestureMode.undecided:
      case _CardGestureMode.pinchZoom:
        break;
    }
  }

  void _applyHorizontalDelta(double dx, Size viewport, EdgeInsets pad) {
    final cur = _pageAnim.value;
    final lastInt = math.max(0, _shots.length - 1);
    final last = lastInt.toDouble();
    final refIdx = cur.round().clamp(0, lastInt);
    final neighborIdx = dx < 0
        ? math.min(lastInt, refIdx + 1)
        : math.max(0, refIdx - 1);
    final stride = _strideBetween(refIdx, neighborIdx, viewport, pad);
    var deltaPages = -dx / math.max(80.0, stride);
    if ((cur <= 0.0 && deltaPages < 0) || (cur >= last && deltaPages > 0)) {
      deltaPages *= 0.30;
    }
    final nextPage = (cur + deltaPages).clamp(-0.35, last + 0.35);
    _absorbSlotSpringsForPageDelta(cur, nextPage, viewport, pad);
    _lastObservedPagePos = nextPage;
    _pageAnim.value = nextPage;
  }

  void _handleStagePointerEnded(int pointer) {
    _activeStagePointers.remove(pointer);
    if (_activeStagePointers.isEmpty && _scaleGestureActive) {
      scheduleMicrotask(() {
        if (mounted && _activeStagePointers.isEmpty && _scaleGestureActive) {
          _finishScaleGesture(Velocity.zero);
        }
      });
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (details.pointerCount > 0) {
      return;
    }
    _finishScaleGesture(details.velocity);
  }

  void _finishScaleGesture(Velocity releaseVelocity) {
    if (!_scaleGestureActive) return;
    final mode = _gestureMode;
    _gestureMode = _CardGestureMode.idle;
    if (_shots.isEmpty) {
      _clearInteractiveDismiss();
      _clearPinchState();
      if (_deleteOffset != Offset.zero) {
        setState(() => _deleteOffset = Offset.zero);
      }
      return;
    }
    final viewport = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final velocity = releaseVelocity.pixelsPerSecond;

    switch (mode) {
      case _CardGestureMode.horizontalCarousel:
        final last = math.max(0, _shots.length - 1);
        final refIdx = _pageAnim.value.round().clamp(0, last);
        final neighborIdx = velocity.dx < 0
            ? math.min(last, refIdx + 1)
            : math.max(0, refIdx - 1);
        final stride = _strideBetween(refIdx, neighborIdx, viewport, pad);
        final velPages = (-velocity.dx / math.max(80.0, stride)).clamp(
          -12.0,
          12.0,
        );
        final projected = _pageAnim.value + velPages * 0.14;
        var target = projected.round().clamp(0, last);
        final startFloor = _pageAnim.value.floor();
        final startCeil = _pageAnim.value.ceil();
        target = target.clamp(
          math.max(0, startFloor - 1),
          math.min(last, startCeil + 1),
        );
        _animateCarouselTo(target, velocityPagesPerSec: velPages);

      case _CardGestureMode.verticalDelete:
        final vy = velocity.dy;
        final dy = _deleteOffset.dy;
        final projectedY = dy + vy * 0.14;
        final shouldDelete =
            dy <= -AlbumVisualTokens.cardDeleteThreshold ||
            projectedY <= -AlbumVisualTokens.cardDeleteThreshold * 1.35 ||
            vy <= -AlbumVisualTokens.cardDeleteVelocity;
        if (shouldDelete) {
          _commitSwipeDelete(velocity);
        } else {
          _springBackDelete(vy);
        }

      case _CardGestureMode.interactiveDismiss:
        final vy = velocity.dy;
        final shouldDismiss =
            _dismissOffset.dy > AlbumVisualTokens.cardDismissThreshold ||
            (_dismissOffset.distance > 112.0 && _dismissOffset.dy > 32.0) ||
            (vy > AlbumVisualTokens.cardDismissVelocity &&
                _dismissOffset.dy > 18.0);
        if (shouldDismiss) {
          _commitInteractiveDismiss(viewport, pad, velocity);
        } else {
          _springBackDismiss(velocity);
        }

      case _CardGestureMode.pinchZoom:
        _finishPinchZoom(viewport, pad, velocity);

      case _CardGestureMode.idle:
      case _CardGestureMode.undecided:
        break;
    }
  }

  void _finishPinchZoom(Size viewport, EdgeInsets pad, Offset velocity) {
    final current = _currentShot();
    if (current == null) {
      _clearPinchState();
      setState(() {});
      return;
    }
    final visuals = _computePinchVisuals(viewport, pad, current);
    final lastMotionUs = _lastPinchScaleMotionUs;
    final freshPinchVel =
        (lastMotionUs != null && (_clockUs() - lastMotionUs) <= 120000)
        ? _smoothedPinchVel
        : 0.0;
    if (_pinchDisplayScale >= 1.0) {
      final shouldOpen =
          visuals.expandProgress >= 0.30 || freshPinchVel > 0.55;
      if (shouldOpen) {
        final launchVel = visuals.expandProgress >= 0.88
            ? 0.0
            : (freshPinchVel * 1.4).clamp(0.0, 4.5);
        _clearPinchState();
        setState(() {});
        _openViewer(
          _index,
          initialRect: visuals.rect,
          initialRadius: visuals.radius,
          initialShadowStrength: visuals.shadow,
          initialBackdropProgress: visuals.expandProgress,
          initialOpenVelocity: launchVel,
        );
        return;
      }
      _springBackPinch();
      return;
    }

    final shouldDismiss =
        visuals.shrinkProgress >= 0.28 || freshPinchVel < -0.55;
    if (shouldDismiss && widget.onRequestInteractivePop != null) {
      final fromBackdrop = (1.0 - visuals.shrinkProgress).clamp(0.0, 1.0);
      _pinchVisualActive = false;
      _rawPinchScale = 1.0;
      _pinchDisplayScale = 1.0;
      _pinchOffset = Offset.zero;
      _interactiveDismissActive = false;
      setState(() {});
      widget.onRequestInteractivePop!(
        fromRect: visuals.rect,
        fromRadius: visuals.radius,
        fromBackdropProgress: fromBackdrop,
        fromShadowStrength: visuals.shadow,
        releaseVelocity: velocity,
      );
      return;
    }
    _springBackPinch();
  }

  void _springBackPinch() {
    if ((_pinchDisplayScale - 1.0).abs() < 0.002 &&
        _pinchOffset.distance < 0.5) {
      _clearPinchState();
      setState(() {});
      return;
    }
    _pinchReturnStartScale = _pinchDisplayScale;
    _pinchReturnStartOffset = _pinchOffset;
    final sim = SpringSimulation(
      AlbumMotionPhysics.zoomBounceSpring,
      1.0,
      0.0,
      0.0,
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    unawaited(_pinchReturnAnim.animateWith(sim));
  }

  void _animateCarouselTo(int target, {double velocityPagesPerSec = 0.0}) {
    if (_shots.isEmpty) return;
    final clamped = target.clamp(0, _shots.length - 1);
    final sim = SpringSimulation(
      AlbumMotionPhysics.carouselSpring,
      _pageAnim.value,
      clamped.toDouble(),
      velocityPagesPerSec,
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    unawaited(_pageAnim.animateWith(sim));
  }

  void _springBackDelete(double vy) {
    if (_deleteOffset.distance < 0.5) {
      setState(() => _deleteOffset = Offset.zero);
      return;
    }
    _deleteReturnStart = _deleteOffset;
    final normVel = _deleteReturnStart.dy.abs() > 1.0
        ? (vy / _deleteReturnStart.dy).clamp(-10.0, 10.0)
        : 0.0;
    final sim = SpringSimulation(
      AlbumMotionPhysics.cardReturnSpring,
      1.0,
      0.0,
      normVel,
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    unawaited(_deleteReturnAnim.animateWith(sim));
  }

  void _springBackDismiss(Offset velocity) {
    if (_dismissOffset.distance < 0.5) {
      _clearInteractiveDismiss();
      setState(() {});
      return;
    }
    _dismissReturnStart = _dismissOffset;
    final projectedVel = _dismissReturnStart.distance > 1.0
        ? AlbumMotionPhysics.projectedVelocity(velocity, _dismissReturnStart)
        : 0.0;
    final sim = SpringSimulation(
      AlbumMotionPhysics.cardReturnSpring,
      1.0,
      0.0,
      projectedVel.clamp(-10.0, 10.0),
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    unawaited(_dismissReturnAnim.animateWith(sim));
  }

  void _commitInteractiveDismiss(
    Size viewport,
    EdgeInsets pad,
    Offset releaseVelocity,
  ) {
    final current = _currentShot();
    if (current == null || widget.onRequestInteractivePop == null) {
      _clearInteractiveDismiss();
      Navigator.of(context).maybePop();
      return;
    }
    final baseRect = CardFlowGeometry.computeCardRect(viewport, pad, current);
    final spring = _slotSprings[current.file.path];
    final liveProjOffset =
        (spring != null && spring.controller.value.abs() > 0.0005)
        ? Offset(
            spring.dx * spring.controller.value,
            spring.dy * spring.controller.value,
          )
        : Offset.zero;
    final liveProjScale =
        (spring != null && spring.controller.value.abs() > 0.0005)
        ? (1.0 + spring.scale * spring.controller.value).clamp(0.75, 1.15)
        : 1.0;
    final progress = _dismissProgressFor(_dismissOffset, viewport.height);
    final scale = ui.lerpDouble(1.0, _dismissMinScale, progress)! * liveProjScale;
    final center = baseRect.center + liveProjOffset + _dismissOffset;
    final fromRect = Rect.fromCenter(
      center: center,
      width: baseRect.width * scale,
      height: baseRect.height * scale,
    );
    final fromBackdrop = (1.0 - progress).clamp(0.0, 1.0);
    final fromShadow = (1.0 - progress * 0.6).clamp(0.0, 1.0);
    final baseRadius = CardFlowGeometry.cardCornerRadiusFor(baseRect.size);
    final fromRadius = ui.lerpDouble(
      baseRadius,
      AlbumVisualTokens.gridTileCornerRadius,
      progress,
    )!;
    _interactiveDismissActive = false;
    _dismissOffset = Offset.zero;
    widget.onRequestInteractivePop!(
      fromRect: fromRect,
      fromRadius: fromRadius,
      fromBackdropProgress: fromBackdrop,
      fromShadowStrength: fromShadow,
      releaseVelocity: releaseVelocity,
    );
  }

  void _commitSwipeDelete(Offset releaseVelocity) {
    final shot = _currentShot();
    if (shot == null) {
      setState(() => _deleteOffset = Offset.zero);
      return;
    }
    HapticFeedback.mediumImpact();
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final baseRect = CardFlowGeometry.computeCardRect(viewport, padding, shot);
    final spring = _slotSprings[shot.file.path];
    final liveProjOffset =
        (spring != null && spring.controller.value.abs() > 0.0005)
        ? Offset(
            spring.dx * spring.controller.value,
            spring.dy * spring.controller.value,
          )
        : Offset.zero;
    final liveProjScale =
        (spring != null && spring.controller.value.abs() > 0.0005)
        ? (1.0 + spring.scale * spring.controller.value).clamp(0.75, 1.15)
        : 1.0;
    final dropDy = _consumeUndoDropDy(shot.file.path);
    final visuals = _deleteVisuals(_deleteOffset, viewport);
    final startOffset = _deleteOffset + liveProjOffset + Offset(0.0, dropDy);
    _deleteOffset = Offset.zero;

    _cancelFlyingForShot(shot.file.path);
    final flyCtrl = AnimationController.unbounded(
      vsync: this,
      value: startOffset.dy,
    );
    final flying = _FlyingDeletedCard(
      shot: shot,
      baseRect: baseRect,
      startOffset: startOffset,
      startRotation: visuals.rotation,
      startScale: visuals.scale * liveProjScale,
      controller: flyCtrl,
    );
    _flyingCards.add(flying);
    final targetDy = -(viewport.height * 1.08);
    final launchVy = math.min(releaseVelocity.dy, -1100.0);
    final sim = SpringSimulation(
      AlbumMotionPhysics.cardThrowSpring,
      startOffset.dy,
      targetDy,
      launchVy,
      tolerance: const Tolerance(distance: 0.5, velocity: 5.0),
      snapToEnd: true,
    );
    flyCtrl.addListener(_onMotionTick);
    unawaited(
      flyCtrl.animateWith(sim).whenComplete(() {
        if (!_flyingCards.remove(flying)) return;
        flyCtrl
          ..removeListener(_onMotionTick)
          ..dispose();
        if (mounted) setState(() {});
      }),
    );

    _handleSwipeDelete(shot);
  }

  void _handleSwipeDelete(Shot shot) {
    final idx = _shots.indexWhere((s) => s.file.path == shot.file.path);
    if (idx < 0) return;

    widget.onOptimisticMutation?.call();
    final viewport = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final beforeVisuals = _captureVisibleCardVisuals(viewport, pad);

    final cardRect = CardFlowGeometry.computeCardRect(viewport, pad, shot);
    final decode = CardFlowGeometry.cardDecodeSize(cardRect.size, dpr);
    final thumbPath =
        ThumbnailPipelineScope.maybeOf(context)?.peekReadyPath(shot);
    final imageKeepAlive = ShotImageProviders.retainPath(
      shot.file.path,
      extraProviders: [
        ShotImageProviders.sized(
          shot.file,
          width: decode.width,
          height: decode.height,
        ),
        if (thumbPath != null) FileImage(File(thumbPath)),
      ],
    );

    final token = ++_deleteTokenSeq;
    _optimisticallyRestored.remove(shot.name);
    _pendingDeleteTokens[shot.name] = token;
    final record = _UndoRecord(
      shot: shot,
      insertIndex: idx,
      imageKeepAlive: imageKeepAlive,
    );

    final nextShotsLen = _shots.length - 1;
    final int nextIdx = nextShotsLen == 0
        ? 0
        : idx.clamp(0, nextShotsLen - 1);

    _setPagePosSilently(nextIdx.toDouble());
    setState(() {
      _undoStack.add(record);
      _shots.removeAt(idx);
      _index = nextIdx;
    });

    _startKeyedSlotProjection(
      beforeVisuals,
      viewport,
      pad,
      initialVelocity: -1.1,
    );

    _barTick.value++;
    widget.onActiveShotChanged?.call(_currentShot());
    _prefetchAround(_index);

    _mutationTail = _mutationTail.then((_) async {
      String? trashKey;
      try {
        trashKey = await widget.controller.moveSingleToTrashWithKey(shot);
      } catch (_) {
        trashKey = null;
      } finally {
        record.trashNameCompleter.complete(trashKey);
      }
      final stillCurrent = _pendingDeleteTokens[shot.name] == token;
      if (stillCurrent) {
        _pendingDeleteTokens.remove(shot.name);
        if (mounted && trashKey == null) {
          _rollbackRecord(record, showError: true);
        }
      }
    });
  }

  void _rollbackRecord(_UndoRecord record, {bool showError = false}) {
    record.imageKeepAlive?.release(evictIfMissing: false);
    final existingIdx = _shots.indexWhere(
      (s) => s.file.path == record.shot.file.path,
    );
    final int nextIdx;
    if (existingIdx < 0) {
      nextIdx = record.insertIndex.clamp(0, _shots.length);
      _setPagePosSilently(nextIdx.toDouble());
    } else {
      nextIdx = _index;
    }
    setState(() {
      _undoStack.remove(record);
      if (existingIdx < 0) {
        _shots.insert(nextIdx, record.shot);
        _index = nextIdx;
      }
    });
    _barTick.value++;
    if (showError && mounted) {
      BannerHost.maybeOf(context)?.show('移入回收站失败', level: BannerLevel.error);
    }
  }

  void _undoLastDelete() {
    if (_undoStack.isEmpty) return;
    _absorbActiveFlights();
    HapticFeedback.lightImpact();
    widget.onOptimisticMutation?.call();
    final record = _undoStack.removeLast();
    final keepAlive = record.imageKeepAlive;
    if (keepAlive != null) {
      _inFlightRestoreKeepAlives.add(keepAlive);
    }
    _cancelFlyingForShot(record.shot.file.path);

    final viewport = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final beforeVisuals = _captureVisibleCardVisuals(viewport, pad);
    _stopAllInterruptibleAnimations();
    final targetIdx = record.insertIndex.clamp(0, _shots.length);

    _pendingDeleteTokens.remove(record.shot.name);
    _optimisticallyRestored[record.shot.name] = record.shot;

    final existingIdx = _shots.indexWhere(
      (s) => s.file.path == record.shot.file.path,
    );
    final nextIdx = existingIdx >= 0 ? existingIdx : targetIdx;
    _setPagePosSilently(nextIdx.toDouble());

    final dropPath = record.shot.file.path;
    _disposeUndoDrop(dropPath);
    final dropCtrl = AnimationController.unbounded(vsync: this, value: 1.0)
      ..addListener(_onMotionTick);
    final drop = _CardUndoDrop(
      shotPath: dropPath,
      startDy: -(viewport.height * 0.72),
      controller: dropCtrl,
    );
    _undoDrops[dropPath] = drop;

    setState(() {
      if (existingIdx < 0) {
        _shots.insert(targetIdx, record.shot);
      }
      _index = nextIdx;
    });

    unawaited(
      dropCtrl
          .animateWith(
            SpringSimulation(
              AlbumMotionPhysics.undoDropSpring,
              1.0,
              0.0,
              0.0,
              tolerance: AlbumMotionPhysics.settleTolerance,
              snapToEnd: true,
            ),
          )
          .whenComplete(() {
            if (identical(_undoDrops[dropPath], drop)) {
              _disposeUndoDrop(dropPath);
              if (mounted) setState(() {});
            }
          }),
    );
    _startKeyedSlotProjection(
      beforeVisuals,
      viewport,
      pad,
      skipPath: dropPath,
    );

    _barTick.value++;
    widget.onActiveShotChanged?.call(_currentShot());
    _prefetchAround(_index);

    _mutationTail = _mutationTail.then((_) async {
      final trashKey = await record.trashNameCompleter.future;
      if (trashKey == null) {
        _optimisticallyRestored.remove(record.shot.name);
        if (keepAlive != null && _inFlightRestoreKeepAlives.remove(keepAlive)) {
          keepAlive.release(evictIfMissing: false);
        }
        return;
      }
      var restored = false;
      try {
        restored = await widget.controller.restoreSingleFromTrash(trashKey);
      } catch (_) {
        restored = false;
      } finally {
        _optimisticallyRestored.remove(record.shot.name);
        if (keepAlive != null && _inFlightRestoreKeepAlives.remove(keepAlive)) {
          keepAlive.release(evictIfMissing: !restored);
        }
      }
      if (!mounted) return;
      if (!restored) {
        _rollbackFailedRestore(record, '恢复失败');
      } else if (!_pendingDeleteTokens.containsKey(record.shot.name) &&
          !widget.controller.all.any((s) => s.name == record.shot.name)) {
        _syncWithController();
      }
    });
  }

  void _rollbackFailedRestore(_UndoRecord record, String message) {
    if (!mounted) return;
    final remaining = _shots
        .where((s) => s.file.path != record.shot.file.path)
        .toList();
    final nextIdx = remaining.isEmpty
        ? 0
        : _index.clamp(0, remaining.length - 1);
    _setPagePosSilently(nextIdx.toDouble());
    setState(() {
      _shots = remaining;
      _index = nextIdx;
    });
    _barTick.value++;
    BannerHost.maybeOf(context)?.show(message, level: BannerLevel.error);
  }

  Rect _liveCardRectAt(int idx, Size viewport, EdgeInsets pad) {
    final shot = _shots[idx];
    final baseRect = CardFlowGeometry.computeCardRect(viewport, pad, shot);
    final baseVisual = _baseCardVisualAt(idx, _pageAnim.value, viewport, pad);
    var dx = baseVisual.dx;
    var dy = 0.0;
    var scale = baseVisual.scale;
    final spring = _slotSprings[shot.file.path];
    if (spring != null && spring.controller.value.abs() > 0.0005) {
      final v = spring.controller.value;
      dx += spring.dx * v;
      dy += spring.dy * v;
      scale += spring.scale * v;
    }
    final drop = _undoDrops[shot.file.path];
    if (drop != null && drop.controller.value.abs() > 0.001) {
      final dv = drop.controller.value;
      dy += drop.startDy * dv;
      scale *= ui.lerpDouble(1.0, 0.93, dv.clamp(0.0, 1.0))!;
    }
    return Rect.fromCenter(
      center: baseRect.center + Offset(dx, dy),
      width: baseRect.width * scale,
      height: baseRect.height * scale,
    );
  }

  void _openViewer(
    int index, {
    Rect? initialRect,
    double? initialRadius,
    double? initialShadowStrength,
    double? initialBackdropProgress,
    double? initialOpenVelocity,
  }) {
    if (_shots.isEmpty || index < 0 || index >= _shots.length) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final shot = _shots[index];
    GalleryFlightSnapshot? reclaimed;
    final existing = _activeViewerRoute;
    if (existing != null) {
      if (existing.isClosing) {
        if (existing.flightShot?.file.path == shot.file.path) {
          reclaimed = existing.claimClosingFlight();
        } else {
          existing.finishClosingImmediately();
        }
        _activeViewerRoute = null;
      } else {
        return;
      }
    }

    final opening = widget.onClaimOpeningFlight?.call();
    if (opening != null) {
      widget.flowController.setHiddenCard(null);
      _absorbFlightSnapshot(opening);
    }

    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final restingCardRect = CardFlowGeometry.computeCardRect(
      viewport,
      padding,
      shot,
    );
    final sourceRect =
        initialRect ?? reclaimed?.rect ?? _liveCardRectAt(index, viewport, padding);
    final openingBackdrop =
        initialBackdropProgress ?? reclaimed?.backdropProgress ?? 0.0;
    _viewerOpeningBackdropFloor = openingBackdrop;
    _viewerOverlayFactor.value = 1.0;

    late final GalleryTransitionRoute<void> route;
    route = buildViewerTransitionRoute(
      controller: widget.controller,
      initialShots: List<Shot>.of(_shots),
      initialIndex: index,
      trashMode: false,
      appName: widget.appName,
      dateFilter: widget.dateFilter,
      beginRadius: CardFlowGeometry.cardCornerRadiusFor(restingCardRect.size),
      beginRadiusResolver: (viewport, padding, s) =>
          CardFlowGeometry.cardCornerRadiusFor(
            CardFlowGeometry.computeCardRect(viewport, padding, s).size,
          ),
      initialOpenRadius: initialRadius ?? reclaimed?.radius,
      beginShadowStrength: 1.0,
      initialOpenShadowStrength:
          initialShadowStrength ?? reclaimed?.shadowStrength,
      initialBackdropProgress: openingBackdrop,
      initialOpenVelocity: initialOpenVelocity,
      targetChangeListenable: _pageAnim,
      initialSourceRect: sourceRect,
      externalScrimFactor: _viewerOverlayFactor,
      ownerRoute: ModalRoute.of(context),
      sourceRectResolver: (shotPath, {required bool ensureVisible}) {
        if (!mounted) return null;
        if (ensureVisible) {
          widget.flowController.jumpToShotPath(shotPath);
        }
        final idx = _shots.indexWhere((s) => s.file.path == shotPath);
        if (idx < 0) return null;
        return _liveCardRectAt(
          idx,
          MediaQuery.sizeOf(context),
          MediaQuery.paddingOf(context),
        );
      },
      onUnderlyingHiddenChanged: (shotPath) {
        if (!identical(_activeViewerRoute, route)) return;
        widget.flowController.setHiddenCard(shotPath);
      },
      onInteractiveHiddenTarget: (shotPath) {
        if (!identical(_activeViewerRoute, route)) return;
        if (shotPath != null) {
          widget.flowController.jumpToShotPath(shotPath);
          widget.onActiveShotChanged?.call(_currentShot());
        }
        widget.flowController.setHiddenCard(shotPath);
      },
      onDisposed: () {
        if (identical(_activeViewerRoute, route)) {
          _activeViewerRoute = null;
          _viewerOpeningBackdropFloor = 0.0;
          if (mounted) {
            _viewerOverlayFactor.value = 0.0;
          }
        }
      },
    );
    _activeViewerRoute = route;

    unawaited(Navigator.of(context).push<void>(route));
  }

  Widget _buildCarouselStage(Size viewport, EdgeInsets pad) {
    final pagePos = _pageAnim.value;
    final last = _shots.length - 1;
    final startIdx = (pagePos.floor() - 2).clamp(0, last);
    final endIdx = (pagePos.ceil() + 2).clamp(0, last);

    final dismissProgress = _dismissProgressFor(_dismissOffset, viewport.height);
    final current = _currentShot();
    final pinchVisuals = (_pinchVisualActive && current != null)
        ? _computePinchVisuals(viewport, pad, current)
        : null;
    final double pinchNeighborFade;
    if (pinchVisuals == null) {
      pinchNeighborFade = 1.0;
    } else if (pinchVisuals.expandProgress > 0.0) {
      pinchNeighborFade = (1.0 - pinchVisuals.expandProgress * 2.4).clamp(
        0.0,
        1.0,
      );
    } else {
      pinchNeighborFade = (1.0 - pinchVisuals.shrinkProgress * 3.5).clamp(
        0.0,
        1.0,
      );
    }
    final double openingNeighborFade =
        (_activeViewerRoute?.isOpening == true &&
            _viewerOpeningBackdropFloor > 0.0)
        ? (1.0 - _viewerOpeningBackdropFloor * 2.4).clamp(0.0, 1.0)
        : 1.0;
    final neighborFade =
        ((1.0 - dismissProgress * 4.0).clamp(0.0, 1.0) *
                pinchNeighborFade *
                openingNeighborFade)
            .clamp(0.0, 1.0);

    final backgroundIndices = <int>[];
    final droppingIndices = <int>[];
    var focusedInRange = false;
    for (var i = startIdx; i <= endIdx; i++) {
      if (i == _index) {
        focusedInRange = true;
        continue;
      }
      if (_undoDrops.containsKey(_shots[i].file.path)) {
        droppingIndices.add(i);
      } else {
        backgroundIndices.add(i);
      }
    }

    final expandScrimAlpha = pinchVisuals?.expandProgress ?? 0.0;

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _lastPointerTimeUs = e.timeStamp.inMicroseconds;
        _activeStagePointers.add(e.pointer);
      },
      onPointerMove: (e) => _lastPointerTimeUs = e.timeStamp.inMicroseconds,
      onPointerUp: (e) {
        _lastPointerTimeUs = e.timeStamp.inMicroseconds;
        _handleStagePointerEnded(e.pointer);
      },
      onPointerCancel: (e) {
        _lastPointerTimeUs = e.timeStamp.inMicroseconds;
        _handleStagePointerEnded(e.pointer);
      },
      child: RawGestureDetector(
        key: const ValueKey('card_flow_stage'),
        behavior: HitTestBehavior.translucent,
        gestures: <Type, GestureRecognizerFactory>{
          EagerMultiTouchScaleRecognizer:
              GestureRecognizerFactoryWithHandlers<
                EagerMultiTouchScaleRecognizer
              >(
                () => EagerMultiTouchScaleRecognizer(
                  dragStartBehavior: DragStartBehavior.down,
                ),
                (EagerMultiTouchScaleRecognizer instance) {
                  instance
                    ..dragStartBehavior = DragStartBehavior.down
                    ..onStart = _onScaleStart
                    ..onUpdate = _onScaleUpdate
                    ..onEnd = _onScaleEnd;
                },
              ),
        },
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            for (final i in backgroundIndices)
              _buildPositionedCard(
                index: i,
                pagePos: pagePos,
                viewport: viewport,
                pad: pad,
                dismissProgress: dismissProgress,
                neighborFade: neighborFade,
                pinchVisuals: null,
              ),
            if (expandScrimAlpha > 0.005)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColoredBox(
                    color: Color.from(
                      alpha: expandScrimAlpha,
                      red: 0.0,
                      green: 0.0,
                      blue: 0.0,
                    ),
                  ),
                ),
              ),
            if (focusedInRange)
              _buildPositionedCard(
                index: _index,
                pagePos: pagePos,
                viewport: viewport,
                pad: pad,
                dismissProgress: dismissProgress,
                neighborFade: neighborFade,
                pinchVisuals: pinchVisuals,
              ),
            for (final i in droppingIndices)
              _buildPositionedCard(
                index: i,
                pagePos: pagePos,
                viewport: viewport,
                pad: pad,
                dismissProgress: dismissProgress,
                neighborFade: neighborFade,
                pinchVisuals: null,
              ),
            for (final flying in _flyingCards)
              _buildFlyingDeletedCard(flying, viewport),
          ],
        ),
      ),
    );
  }

  Widget _buildPositionedCard({
    required int index,
    required double pagePos,
    required Size viewport,
    required EdgeInsets pad,
    required double dismissProgress,
    required double neighborFade,
    required ({
      Rect rect,
      double radius,
      double shadow,
      double expandProgress,
      double shrinkProgress,
    })?
    pinchVisuals,
  }) {
    final shot = _shots[index];
    final baseRect = CardFlowGeometry.computeCardRect(viewport, pad, shot);
    final baseVisual = _baseCardVisualAt(index, pagePos, viewport, pad);
    var dx = baseVisual.dx;
    var dy = 0.0;
    var rotation = 0.0;
    var scale = baseVisual.scale;
    var opacity = baseVisual.opacity;

    final isFocused = index == _index;
    final spring = _slotSprings[shot.file.path];
    if (spring != null && spring.controller.value.abs() > 0.0005) {
      final v = spring.controller.value;
      dx += spring.dx * v;
      dy += spring.dy * v;
      scale += spring.scale * v;
      opacity += spring.opacity * v;
    }

    final drop = _undoDrops[shot.file.path];
    if (drop != null && drop.controller.value.abs() > 0.001) {
      final dv = drop.controller.value;
      dy += drop.startDy * dv;
      rotation += -0.04 * dv;
      scale *= ui.lerpDouble(1.0, 0.93, dv.clamp(0.0, 1.0))!;
      opacity *= ui.lerpDouble(1.0, 0.70, dv.clamp(0.0, 1.0))!;
    }

    final baseRadius = CardFlowGeometry.cardCornerRadiusFor(baseRect.size);
    Rect positionedRect;
    Size surfaceSize = baseRect.size;
    double cardRadius = baseRadius;
    double shadowStrength = isFocused ? (1.0 - dismissProgress * 0.6) : 0.55;

    if (isFocused && pinchVisuals != null) {
      positionedRect = pinchVisuals.rect;
      surfaceSize = pinchVisuals.rect.size;
      cardRadius = pinchVisuals.radius;
      shadowStrength = pinchVisuals.shadow;
      scale = 1.0;
      rotation = 0.0;
    } else if (isFocused && _dismissOffset != Offset.zero) {
      final dismissScale = ui.lerpDouble(1.0, _dismissMinScale, dismissProgress)!;
      final effectiveScale = scale * dismissScale;
      dx += _dismissOffset.dx;
      dy += _dismissOffset.dy;
      positionedRect = Rect.fromCenter(
        center: baseRect.center + Offset(dx, dy),
        width: baseRect.width * effectiveScale,
        height: baseRect.height * effectiveScale,
      );
      surfaceSize = positionedRect.size;
      cardRadius = ui.lerpDouble(
        baseRadius,
        AlbumVisualTokens.gridTileCornerRadius,
        dismissProgress,
      )!;
      scale = 1.0;
    } else {
      if (isFocused) {
        if (_deleteOffset != Offset.zero) {
          final visuals = _deleteVisuals(_deleteOffset, viewport);
          dx += _deleteOffset.dx;
          dy += _deleteOffset.dy;
          scale *= visuals.scale;
          rotation += visuals.rotation;
        }
      } else {
        opacity *= neighborFade;
      }
      positionedRect = Rect.fromCenter(
        center: baseRect.center + Offset(dx, dy),
        width: baseRect.width,
        height: baseRect.height,
      );
    }

    Widget card = GestureDetector(
      key: ValueKey('card_flow_card_${shot.file.path}'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (index != _index) {
          _animateCarouselTo(index);
        } else {
          _openViewer(index);
        }
      },
      child: PhotoCardSurface(
        shot: shot,
        cardSize: surfaceSize,
        decodeCardSize: baseRect.size,
        radius: cardRadius,
        shadowStrength: shadowStrength,
      ),
    );

    if (rotation.abs() > 0.0005) {
      card = Transform.rotate(angle: rotation, child: card);
    }
    if ((scale - 1.0).abs() > 0.001) {
      card = Transform.scale(scale: scale, child: card);
    }
    if (opacity < 0.999) {
      card = Opacity(opacity: opacity.clamp(0.0, 1.0), child: card);
    }

    return Positioned.fromRect(
      key: ValueKey('card_slot_${shot.file.path}'),
      rect: positionedRect,
      child: RepaintBoundary(
        child: HiddenPathVisibility(
          hiddenPathListenable: widget.flowController.hiddenCardPath,
          shotPath: shot.file.path,
          child: card,
        ),
      ),
    );
  }

  Widget _buildFlyingDeletedCard(_FlyingDeletedCard flying, Size viewport) {
    final dy = flying.controller.value;
    final totalTravel = math.max(
      1.0,
      viewport.height * 1.08 + flying.startOffset.dy,
    );
    final flown = ((flying.startOffset.dy - dy) / totalTravel).clamp(0.0, 1.0);
    final scale = ui.lerpDouble(flying.startScale, 0.84, flown)!;
    final opacity = (1.0 - flown * 1.15).clamp(0.0, 1.0);
    final dx = flying.startOffset.dx * (1.0 + flown * 0.45);
    final rect = Rect.fromCenter(
      center: flying.baseRect.center + Offset(dx, dy),
      width: flying.baseRect.width,
      height: flying.baseRect.height,
    );
    return Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: Opacity(
          opacity: opacity,
          child: Transform.rotate(
            angle: flying.startRotation * (1.0 + flown * 0.5),
            child: Transform.scale(
              scale: scale,
              child: PhotoCardSurface(
                shot: flying.shot,
                cardSize: flying.baseRect.size,
                shadowStrength: (1.0 - flown).clamp(0.0, 1.0),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, ColorScheme darkScheme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GlyphIcon(
              AlbumGlyphs.photo,
              size: 36,
              color: darkScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text(
              '当前列表已清空',
              style: AppTextStyle.headline
                  .of(context)
                  .copyWith(color: darkScheme.onSurface),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    double topBarHeight,
    double chromeOpacity,
    double leadingOpacity,
  ) {
    final media = MediaQuery.of(context);
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: topBarHeight,
      child: IgnorePointer(
        ignoring: chromeOpacity < 0.05 && leadingOpacity < 0.05,
        child: MediaQuery(
          data: media.removePadding(removeBottom: true),
          child: AlbumOverlayBar(
            listenable: _barTick,
            animateLeading: true,
            animateActions: true,
            leadingOpacity: _leadingOpacityAnim,
            contentOpacity: _chromeOpacityAnim,
            leadingDataOf: (context) => IconButtonData(
              glyph: Glyphs.backFor(defaultTargetPlatform),
              tooltip: '返回',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            titleOf: (_) {
              final cur = _currentShot();
              return cur == null ? '' : cur.dateText.replaceAll('-', '.');
            },
            actionsOf: (_) => [
              albumBarIconButton(
                IconButtonData(
                  glyph: AlbumGlyphs.edit,
                  tooltip: '编辑',
                  onPressed: _currentShot() == null
                      ? null
                      : () => unawaited(_editCurrent()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUndoPill(double undoTop, double chromeOpacity) {
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      left: 0,
      right: 0,
      top: undoTop,
      child: IgnorePointer(
        ignoring: chromeOpacity < 0.05 || _undoStack.isEmpty,
        child: LiquidGlassFade(
          opacity: _chromeOpacityAnim,
          child: Center(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, anim) => LiquidGlassFade(
                opacity: anim,
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.88, end: 1.0).animate(anim),
                  child: child,
                ),
              ),
              child: _undoStack.isEmpty
                  ? const SizedBox.shrink(key: ValueKey('undo_hidden'))
                  : AlbumGlassPillButton(
                      key: const ValueKey('undo_visible'),
                      glyph: AlbumGlyphs.restore,
                      label: '撤回',
                      onPressed: _undoLastDelete,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProgressFooter(
    BuildContext context,
    ColorScheme darkScheme,
    double bottomPad,
    double chromeOpacity,
  ) {
    final progressValue = _shots.length <= 1
        ? 1.0
        : (_index + 1) / _shots.length;
    final sourceLabel = widget.appName ?? '全部来源';
    return Positioned(
      left: 0,
      right: 0,
      bottom: bottomPad + 14,
      child: IgnorePointer(
        child: Opacity(
          opacity: chromeOpacity,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 144,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: progressValue),
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    builder: (_, val, _) => LinearProgressIndicator(
                      value: val <= 0.0
                          ? 0.0
                          : math.max(4.0 / 144.0, val).clamp(0.0, 1.0),
                      minHeight: 4,
                      backgroundColor: const Color(0x38FFFFFF),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _shots.isEmpty
                      ? sourceLabel
                      : '$sourceLabel  ${_index + 1} / ${_shots.length}',
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context, emphasized: true)
                      .copyWith(
                        color: darkScheme.onSurface.withValues(alpha: 0.86),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);

    final current = _currentShot();
    final activeCardRect = current == null
        ? null
        : CardFlowGeometry.computeCardRect(viewport, padding, current);
    final undoTop = CardFlowGeometry.computeUndoTop(
      viewport: viewport,
      padding: padding,
      activeCardRect: activeCardRect,
    );
    final dismissProgress = _dismissProgressFor(_dismissOffset, viewport.height);
    var pinchChromeOpacity = 1.0;
    if (_pinchVisualActive && current != null) {
      final pv = _computePinchVisuals(viewport, padding, current);
      if (pv.expandProgress > 0.0) {
        pinchChromeOpacity = (1.0 - pv.expandProgress / 0.28).clamp(0.0, 1.0);
      } else {
        pinchChromeOpacity = (1.0 - pv.shrinkProgress * 2.8).clamp(0.0, 1.0);
      }
    }
    final dismissChromeOpacity =
        ((1.0 - dismissProgress * 2.8).clamp(0.0, 1.0) * pinchChromeOpacity)
            .clamp(0.0, 1.0);
    final secondaryAnim = _secondaryAnim ?? kAlwaysDismissedAnimation;
    final topBarHeight = padding.top + pageToolbarHeight;

    return DarkChromeScope(
      builder: (darkContext) {
        final darkScheme = darkContext.colorScheme;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_shots.isEmpty)
              _buildEmptyState(darkContext, darkScheme)
            else
              _buildCarouselStage(viewport, padding),
            ListenableBuilder(
              listenable: _chromeListenable ?? _viewerOverlayFactor,
              builder: (context, _) {
                const handoff = 0.28;
                const interactiveFadeStartOverlay = 0.70;
                final secVal = secondaryAnim.value;
                final isInteractiveOverlay =
                    secondaryAnim.status == AnimationStatus.completed ||
                    (secondaryAnim.status == AnimationStatus.reverse &&
                        _viewerOverlayFactor.value < 0.999);
                final double chromeOpacity;
                final double leadingOpacity;
                if (isInteractiveOverlay) {
                  final effectiveOverlay =
                      secondaryAnim.status == AnimationStatus.completed
                      ? _viewerOverlayFactor.value
                      : (secVal * _viewerOverlayFactor.value).clamp(0.0, 1.0);
                  final viewerFade =
                      (effectiveOverlay / interactiveFadeStartOverlay).clamp(
                        0.0,
                        1.0,
                      );
                  chromeOpacity = ((1.0 - viewerFade) * dismissChromeOpacity)
                      .clamp(0.0, 1.0);
                  leadingOpacity = chromeOpacity;
                } else if (secondaryAnim.status == AnimationStatus.reverse) {
                  final viewerFade = Curves.easeOut.transform(
                    (secVal / handoff).clamp(0.0, 1.0),
                  );
                  chromeOpacity = ((1.0 - viewerFade) * dismissChromeOpacity)
                      .clamp(0.0, 1.0);
                  leadingOpacity =
                      (secVal >= handoff ? 0.0 : dismissChromeOpacity).clamp(
                        0.0,
                        1.0,
                      );
                } else {
                  final effectiveOpenSec = _activeViewerRoute?.isOpening == true
                      ? ui.lerpDouble(
                          _viewerOpeningBackdropFloor,
                          1.0,
                          secVal,
                        )!
                      : secVal;
                  final viewerFade = Curves.easeOut.transform(
                    (effectiveOpenSec / handoff).clamp(0.0, 1.0),
                  );
                  chromeOpacity = ((1.0 - viewerFade) * dismissChromeOpacity)
                      .clamp(0.0, 1.0);
                  leadingOpacity =
                      (effectiveOpenSec >= handoff ? 0.0 : dismissChromeOpacity)
                          .clamp(0.0, 1.0);
                }
                _chromeOpacityNotifier.value = chromeOpacity;
                _leadingOpacityNotifier.value = leadingOpacity;

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildTopBar(
                      context,
                      topBarHeight,
                      chromeOpacity,
                      leadingOpacity,
                    ),
                    _buildUndoPill(undoTop, chromeOpacity),
                    _buildProgressFooter(
                      context,
                      darkScheme,
                      padding.bottom,
                      chromeOpacity,
                    ),
                  ],
                );
              },
            ),
          ],
        );
      },
    );
  }
}
