import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/album_controller.dart';
import '../domain/image_dimensions.dart';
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

GalleryTransitionRoute<void> buildViewerTransitionRoute({
  required AlbumController controller,
  required List<Shot> initialShots,
  required int initialIndex,
  required bool trashMode,
  required double beginRadius,
  required Rect? initialSourceRect,
  required TransitionShotRectResolver sourceRectResolver,
  required ValueChanged<String?> onUnderlyingHiddenChanged,
  ValueChanged<String?>? onInteractiveHiddenTarget,
  TransitionRadiusResolver? beginRadiusResolver,
  double? initialOpenRadius,
  double beginShadowStrength = 0.0,
  double? initialOpenShadowStrength,
  double initialBackdropProgress = 0.0,
  double? initialOpenVelocity,
  Listenable? targetChangeListenable,
  String? appName,
  DateRangeFilter? dateFilter,
  ValueNotifier<double>? externalScrimFactor,
  required ModalRoute<dynamic>? ownerRoute,
  VoidCallback? onDisposed,
}) {
  final shot = initialShots[initialIndex];
  final activeHolder = <Shot?>[shot];
  final hiddenViewerPath = ValueNotifier<String?>(null);
  final ownedScrim = externalScrimFactor == null;
  final scrimFactor = externalScrimFactor ?? ValueNotifier<double>(1.0);
  var routeDisposed = false;

  late final GalleryTransitionRoute<void> route;
  route = GalleryTransitionRoute<void>(
    initialShot: shot,
    initialSourceRect: initialSourceRect,
    beginRadius: beginRadius,
    endRadius: 0.0,
    beginRadiusResolver: beginRadiusResolver,
    initialOpenRadius: initialOpenRadius,
    beginShadowStrength: beginShadowStrength,
    endShadowStrength: 0.0,
    initialOpenShadowStrength: initialOpenShadowStrength,
    initialBackdropProgress: initialBackdropProgress,
    initialOpenVelocity: initialOpenVelocity,
    targetChangeListenable: targetChangeListenable,
    fadeScrimColor: const Color(0xFF000000),
    maxScrimAlpha: 1.0,
    interactiveScrimFactor: scrimFactor,
    shuttleBehindContent: true,
    fadeContentDuringTransition: false,
    ownerRoute: ownerRoute,
    shuttleDecodeSizeBuilder: (_, _, _) => ShotImageProviders.viewerDecodeSize,
    sourceRectResolver: sourceRectResolver,
    targetRectBuilder: ViewerPage.computeTargetRect,
    activeShotResolver: () => activeHolder[0],
    onFlightChanged: (flying, hiddenPath) {
      if (routeDisposed) return;
      hiddenViewerPath.value = flying ? hiddenPath : null;
    },
    onUnderlyingOcclusionChanged: (path) {
      if (routeDisposed) return;
      onUnderlyingHiddenChanged(path);
    },
    onRouteDisposed: () {
      if (routeDisposed) return;
      routeDisposed = true;
      onUnderlyingHiddenChanged(null);
      hiddenViewerPath.dispose();
      if (ownedScrim) {
        scrimFactor.dispose();
      }
      onDisposed?.call();
    },
    builder: (_) => ViewerPage(
      controller: controller,
      initialShots: initialShots,
      initialIndex: initialIndex,
      trashMode: trashMode,
      appName: appName,
      dateFilter: dateFilter,
      fadeLeadingOnOpen: initialBackdropProgress > 0.01,
      activeShotSink: (s) {
        activeHolder[0] = s;
        if (!routeDisposed) {
          route.syncUnderlyingOcclusion(s?.file.path);
        }
      },
      hiddenShotPathListenable: hiddenViewerPath,
      onInteractiveDismissProgress: (dragProgress) {
        if (!routeDisposed) {
          scrimFactor.value = (1.0 - dragProgress).clamp(0.0, 1.0);
        }
      },
      onInteractiveHiddenTarget: (shotPath) {
        if (!routeDisposed) {
          (onInteractiveHiddenTarget ?? onUnderlyingHiddenChanged)(shotPath);
        }
      },
      onRequestInteractivePop: route.popInteractively,
      onClaimOpeningFlight: route.claimOpeningFlight,
    ),
  );
  return route;
}

class ViewerPage extends StatefulWidget {
  const ViewerPage({
    super.key,
    required this.controller,
    required this.initialShots,
    required this.initialIndex,
    required this.trashMode,
    this.appName,
    this.dateFilter,
    this.fadeLeadingOnOpen = false,
    this.activeShotSink,
    this.hiddenShotPathListenable,
    this.onInteractiveDismissProgress,
    this.onInteractiveHiddenTarget,
    this.onRequestInteractivePop,
    this.onClaimOpeningFlight,
  });

  static Rect computeTargetRect(Size viewport, EdgeInsets _, Shot targetShot) {
    final dims = ImageDimensions.readSyncForShot(targetShot);
    if (dims == null || dims.width <= 0 || dims.height <= 0) {
      return Offset.zero & viewport;
    }
    final fitted = applyBoxFit(BoxFit.contain, dims, viewport).destination;
    return Rect.fromCenter(
      center: viewport.center(Offset.zero),
      width: fitted.width,
      height: fitted.height,
    );
  }

  final AlbumController controller;
  final List<Shot> initialShots;
  final int initialIndex;
  final bool trashMode;
  final String? appName;
  final DateRangeFilter? dateFilter;
  final bool fadeLeadingOnOpen;
  final ValueChanged<Shot?>? activeShotSink;
  final ValueListenable<String?>? hiddenShotPathListenable;
  final ValueChanged<double>? onInteractiveDismissProgress;
  final ValueChanged<String?>? onInteractiveHiddenTarget;
  final InteractivePopCallback? onRequestInteractivePop;
  final GalleryFlightSnapshot? Function()? onClaimOpeningFlight;

  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

enum _ViewerGestureMode {
  idle,
  undecided,
  horizontalPage,
  singleDismiss,
  pinchDismiss,
  zoom,
}

class _ViewerPageState extends State<ViewerPage>
    with TickerProviderStateMixin {
  late List<Shot> _shots;
  late int _index;
  late final PageController _pageController;
  late final AnimationController _chromeAnim;
  late final AnimationController _dismissReturnAnim;
  final ValueNotifier<int> _barTick = ValueNotifier<int>(0);
  final ValueNotifier<double> _topBarOpacityNotifier = ValueNotifier<double>(
    1.0,
  );
  final ValueNotifier<double> _leadingOpacityNotifier = ValueNotifier<double>(
    1.0,
  );
  final ValueNotifier<bool> _revealActiveNotifier = ValueNotifier<bool>(false);
  late final Animation<double> _topBarOpacityAnim =
      Animation.fromValueListenable(_topBarOpacityNotifier);
  late final Animation<double> _leadingOpacityAnim =
      Animation.fromValueListenable(_leadingOpacityNotifier);
  late Listenable _barListenable;
  Listenable? _topBarAnimListenable;
  final OneEuroFilter2D _dismissFilter = OneEuroFilter2D();
  final Stopwatch _dismissClock = Stopwatch()..start();

  final Map<int, _ZoomablePhotoPageState> _pageStates = {};
  final Set<int> _activePointers = {};

  bool _chromeVisible = true;
  bool _currentZoomed = false;
  bool _acting = false;
  bool _popped = false;
  bool _poppedInteractively = false;
  Animation<double>? _routeAnim;

  _ViewerGestureMode _gestureMode = _ViewerGestureMode.idle;
  bool _stoppedPhysicsOnDown = false;
  bool _lastPointerCanceled = false;
  double _prevRawScale = 1.0;
  int _prevPointerCount = 0;
  double _smoothedScaleVel = 0.0;
  int _lastScaleUpdateUs = 0;
  int? _lastScaleMotionUs;
  int _lastPointerTimeUs = 0;

  bool get _scaleGestureActive => _gestureMode != _ViewerGestureMode.idle;

  Offset _rawGestureDelta = Offset.zero;
  Offset _gestureStartGlobal = Offset.zero;
  Offset _gestureStartLocal = Offset.zero;
  Offset? _doubleTapPosition;

  double _pinchDismissRawScale = 1.0;
  Offset _pinchDismissOffset = Offset.zero;

  Offset _rawDismissAccum = Offset.zero;
  Offset _dismissOffset = Offset.zero;
  Offset _dismissReturnStart = Offset.zero;
  double? _dismissScaleOverride;
  double? _dismissReturnStartScale;
  bool _draggingDismiss = false;

  Drag? _pageDrag;
  ScrollHoldController? _pageHold;
  double _pageDragDistance = 0.0;

  int _clockUs() => _lastPointerTimeUs;

  _ZoomablePhotoPageState? get _activePageState => _pageStates[_index];

  bool get _isDismissingVisual =>
      _dismissOffset != Offset.zero || _dismissScaleOverride != null;

  @override
  void initState() {
    super.initState();
    _shots = List<Shot>.of(widget.initialShots);
    _index = widget.initialIndex.clamp(
      0,
      _shots.isEmpty ? 0 : _shots.length - 1,
    );
    _pageController = PageController(initialPage: _index);
    _chromeAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
      value: 1,
    );
    _dismissReturnAnim = AnimationController.unbounded(vsync: this)
      ..addListener(_onDismissReturnTick);
    _barListenable = Listenable.merge([widget.controller, _barTick]);
    widget.activeShotSink?.call(_shots.isEmpty ? null : _shots[_index]);
    widget.controller.addListener(_syncWithController);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextAnim = ModalRoute.of(context)?.animation;
    if (_routeAnim != nextAnim || _topBarAnimListenable == null) {
      _routeAnim?.removeStatusListener(_onRouteStatusChanged);
      _routeAnim = nextAnim;
      _routeAnim?.addStatusListener(_onRouteStatusChanged);
      _topBarAnimListenable = Listenable.merge([
        _chromeAnim,
        nextAnim ?? kAlwaysCompleteAnimation,
      ]);
    }
  }

  void _onRouteStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed) {
      _popped = true;
    }
  }

  @override
  void didUpdateWidget(ViewerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_syncWithController);
      widget.controller.addListener(_syncWithController);
      _barListenable = Listenable.merge([widget.controller, _barTick]);
      _syncWithController();
    }
  }

  void _syncWithController() {
    if (!mounted) return;
    final currentName = _shots.isEmpty ? null : _shots[_index].name;
    final nextShots = widget.trashMode
        ? widget.controller.trash.toList(growable: false)
        : widget.controller.filteredShots(
            appName: widget.appName,
            dateFilter: widget.dateFilter,
          );
    if (nextShots.isEmpty) {
      widget.activeShotSink?.call(null);
      if (!_popped && (ModalRoute.of(context)?.isCurrent ?? false)) {
        _popped = true;
        Navigator.of(context).maybePop();
      }
      return;
    }
    var nextIndex = currentName == null
        ? -1
        : nextShots.indexWhere((s) => s.name == currentName);
    if (nextIndex < 0) {
      nextIndex = _index.clamp(0, nextShots.length - 1);
      _currentZoomed = false;
    }
    widget.activeShotSink?.call(nextShots[nextIndex]);
    setState(() {
      _shots = nextShots;
      _index = nextIndex;
    });
    _barTick.value++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageController.hasClients || _shots.isEmpty) return;
      final clamped = nextIndex.clamp(0, _shots.length - 1);
      if (_pageController.page?.round() != clamped) {
        _pageController.jumpToPage(clamped);
      }
    });
  }

  @override
  void dispose() {
    _pageHold?.cancel();
    _pageHold = null;
    _pageDrag?.cancel();
    _pageDrag = null;
    _pageStates.clear();
    _routeAnim?.removeStatusListener(_onRouteStatusChanged);
    _routeAnim = null;
    widget.controller.removeListener(_syncWithController);
    _dismissReturnAnim
      ..removeListener(_onDismissReturnTick)
      ..dispose();
    _pageController.dispose();
    _chromeAnim.dispose();
    _barTick.dispose();
    _topBarOpacityNotifier.dispose();
    _leadingOpacityNotifier.dispose();
    _revealActiveNotifier.dispose();
    super.dispose();
  }

  double _dismissTargetRadiusFor(
    Size viewport,
    EdgeInsets padding,
    Shot shot,
  ) {
    if (widget.trashMode) return AlbumVisualTokens.gridTileCornerRadius;
    return CardFlowGeometry.cardCornerRadiusFor(
      CardFlowGeometry.computeCardRect(viewport, padding, shot).size,
    );
  }

  double _dismissProgressFor(
    Offset offset,
    double viewportH, {
    double? scaleOverride,
  }) {
    final dragProgress = (offset.distance / (viewportH * 0.36)).clamp(0.0, 1.0);
    if (scaleOverride == null) return dragProgress;
    final scaleProgress = ((1.0 - scaleOverride) / 0.44).clamp(0.0, 1.0);
    return math.max(dragProgress, scaleProgress);
  }

  ({double scale, double radius, double shadow}) _dismissVisuals(
    double progress,
    Size viewport,
    EdgeInsets padding,
    Shot shot, {
    double? scaleOverride,
  }) {
    final targetRadius = _dismissTargetRadiusFor(viewport, padding, shot);
    return (
      scale: (scaleOverride ?? ui.lerpDouble(1.0, 0.58, progress)!).clamp(
        0.42,
        1.0,
      ),
      radius: ui.lerpDouble(
        0.0,
        targetRadius,
        (progress * 1.4).clamp(0.0, 1.0),
      )!,
      shadow: widget.trashMode ? 0.0 : (progress * 0.85).clamp(0.0, 1.0),
    );
  }

  void _clearDismissState() {
    _dismissOffset = Offset.zero;
    _dismissScaleOverride = null;
    _dismissReturnStartScale = null;
    if (_draggingDismiss) {
      _draggingDismiss = false;
      widget.onInteractiveDismissProgress?.call(0.0);
    }
  }

  void _onDismissReturnTick() {
    if (!mounted) return;
    final frac = _dismissReturnAnim.value.clamp(0.0, 1.5);
    final next = _dismissReturnStart * frac;
    final startScale = _dismissReturnStartScale;
    final nextScale = startScale == null
        ? null
        : ui.lerpDouble(1.0, startScale, frac.clamp(0.0, 1.0))!;
    final viewportH = MediaQuery.sizeOf(context).height;
    final progress = _dismissProgressFor(
      next,
      viewportH,
      scaleOverride: nextScale,
    );
    if (frac <= 0.002) {
      _dismissReturnAnim.stop();
      _clearDismissState();
    } else {
      _dismissOffset = next;
      _dismissScaleOverride = nextScale;
      widget.onInteractiveDismissProgress?.call(progress);
    }
    setState(() {});
  }

  Offset _dampedDismissOffset(Offset filtered, Size viewport) => Offset(
    AlbumMotionPhysics.dampedDrag(
      filtered.dx,
      viewport.width * 0.36,
      viewport.width * 0.45,
      coefficient: 0.55,
    ),
    AlbumMotionPhysics.dampedDrag(
      filtered.dy,
      viewport.height * 0.36,
      viewport.height * 0.45,
      coefficient: 0.55,
    ),
  );

  void _onDismissStart(Offset initialDelta) {
    if (_popped || _shots.isEmpty || _currentZoomed) return;
    _settlePageForNonPagingGesture();
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final claimedOpening = widget.onClaimOpeningFlight?.call();
    var startBase = Offset.zero;
    if (_dismissReturnAnim.isAnimating && _dismissOffset.distance > 1.0) {
      startBase = _dismissOffset;
    } else if (claimedOpening != null) {
      final baseRect = ViewerPage.computeTargetRect(
        viewport,
        padding,
        _shots[_index],
      );
      startBase = claimedOpening.rect.center - baseRect.center;
    }
    _dismissReturnAnim.stop();
    _draggingDismiss = true;
    _dismissScaleOverride = null;
    _dismissReturnStartScale = null;
    _rawDismissAccum = startBase + initialDelta;
    _dismissFilter.reset(_rawDismissAccum, _dismissClock.elapsedMicroseconds);
    _dismissOffset = _dampedDismissOffset(_rawDismissAccum, viewport);
    widget.onInteractiveHiddenTarget?.call(_shots[_index].file.path);
    widget.onInteractiveDismissProgress?.call(
      _dismissProgressFor(_dismissOffset, viewport.height),
    );
    setState(() {});
  }

  void _onDismissUpdate(Offset delta) {
    if (_popped || !_draggingDismiss) return;
    final viewport = MediaQuery.sizeOf(context);
    _rawDismissAccum += delta;
    final filtered = _dismissFilter.filter(
      _rawDismissAccum,
      _dismissClock.elapsedMicroseconds,
    );
    final next = _dampedDismissOffset(filtered, viewport);
    widget.onInteractiveDismissProgress?.call(
      _dismissProgressFor(next, viewport.height),
    );
    setState(() => _dismissOffset = next);
  }

  void _commitInteractivePop({
    required Size viewport,
    required EdgeInsets padding,
    required double progress,
    required Offset releaseVelocity,
    double? scaleOverride,
  }) {
    final shot = _shots[_index];
    final baseRect = ViewerPage.computeTargetRect(viewport, padding, shot);
    final visuals = _dismissVisuals(
      progress,
      viewport,
      padding,
      shot,
      scaleOverride: scaleOverride,
    );
    final fromRect = Rect.fromCenter(
      center: baseRect.center + _dismissOffset,
      width: baseRect.width * visuals.scale,
      height: baseRect.height * visuals.scale,
    );
    final fromBackdrop = (1.0 - progress).clamp(0.0, 1.0);
    _draggingDismiss = false;
    _dismissOffset = Offset.zero;
    _dismissScaleOverride = null;
    _dismissReturnStartScale = null;
    _popped = true;
    _poppedInteractively = true;
    if (widget.onRequestInteractivePop != null) {
      widget.onRequestInteractivePop!(
        fromRect: fromRect,
        fromRadius: visuals.radius,
        fromBackdropProgress: fromBackdrop,
        fromShadowStrength: visuals.shadow,
        releaseVelocity: releaseVelocity,
      );
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _onDismissEnd(Offset releaseVelocity) {
    if (_popped || !_draggingDismiss) return;
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final progress = _dismissProgressFor(_dismissOffset, viewport.height);
    final shouldPop =
        _dismissOffset.distance > AlbumVisualTokens.viewerDismissThreshold ||
        releaseVelocity.distance > AlbumVisualTokens.viewerDismissVelocity;
    if (shouldPop && _shots.isNotEmpty) {
      _commitInteractivePop(
        viewport: viewport,
        padding: padding,
        progress: progress,
        releaseVelocity: releaseVelocity,
      );
      return;
    }

    _springBackDismiss(releaseVelocity);
  }

  void _onPinchDismissStart(double scale, Offset offset) {
    if (_popped || _shots.isEmpty) return;
    _settlePageForNonPagingGesture();
    _activePageState?.resetTransformForPinchDismiss();
    widget.onClaimOpeningFlight?.call();
    _dismissReturnAnim.stop();
    final viewport = MediaQuery.sizeOf(context);
    _draggingDismiss = true;
    _dismissOffset = offset;
    _dismissScaleOverride = scale.clamp(0.42, 1.0);
    _dismissReturnStartScale = null;
    widget.onInteractiveHiddenTarget?.call(_shots[_index].file.path);
    widget.onInteractiveDismissProgress?.call(
      _dismissProgressFor(
        _dismissOffset,
        viewport.height,
        scaleOverride: _dismissScaleOverride,
      ),
    );
    setState(() {});
  }

  void _onPinchDismissUpdate(double scale, Offset offset) {
    if (_popped || !_draggingDismiss) return;
    final viewport = MediaQuery.sizeOf(context);
    final clampedScale = scale.clamp(0.42, 1.0);
    widget.onInteractiveDismissProgress?.call(
      _dismissProgressFor(offset, viewport.height, scaleOverride: clampedScale),
    );
    setState(() {
      _dismissOffset = offset;
      _dismissScaleOverride = clampedScale;
    });
  }

  void _onPinchDismissCancelToZoom() {
    _dismissReturnAnim.stop();
    _clearDismissState();
    setState(() {});
  }

  void _onPinchDismissEnd(Offset releaseVelocity, double scaleVelocity) {
    if (_popped || !_draggingDismiss) return;
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final scale = _dismissScaleOverride ?? 1.0;
    final progress = _dismissProgressFor(
      _dismissOffset,
      viewport.height,
      scaleOverride: scale,
    );
    final shouldPop =
        scale < 0.85 ||
        scaleVelocity < -0.55 ||
        _dismissOffset.distance > AlbumVisualTokens.viewerDismissThreshold;
    if (shouldPop && _shots.isNotEmpty) {
      _commitInteractivePop(
        viewport: viewport,
        padding: padding,
        progress: progress,
        releaseVelocity: releaseVelocity,
        scaleOverride: scale,
      );
      return;
    }
    _springBackDismiss(releaseVelocity);
  }

  void _springBackDismiss(Offset releaseVelocity) {
    final scaleOverride = _dismissScaleOverride;
    if (_dismissOffset.distance < 0.5 &&
        (scaleOverride == null || (1.0 - scaleOverride).abs() < 0.002)) {
      _clearDismissState();
      setState(() {});
      return;
    }
    _dismissReturnStart = _dismissOffset;
    _dismissReturnStartScale = scaleOverride;
    final projectedVel = _dismissReturnStart.distance > 1.0
        ? AlbumMotionPhysics.projectedVelocity(
            releaseVelocity,
            _dismissReturnStart,
          )
        : 0.0;
    final sim = SpringSimulation(
      scaleOverride != null
          ? AlbumMotionPhysics.zoomBounceSpring
          : AlbumMotionPhysics.cardReturnSpring,
      1.0,
      0.0,
      projectedVel.clamp(-10.0, 10.0),
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    unawaited(_dismissReturnAnim.animateWith(sim));
  }

  void _setChromeVisible(bool visible) {
    if (_chromeVisible == visible) return;
    setState(() {
      _chromeVisible = visible;
    });
    if (_chromeVisible) {
      unawaited(_chromeAnim.forward());
    } else {
      unawaited(_chromeAnim.reverse());
    }
  }

  void _toggleChrome() {
    if (_popped || _isDismissingVisual) return;
    _setChromeVisible(!_chromeVisible);
  }

  void _handleDoubleTap() {
    if (_popped || _shots.isEmpty || _isDismissingVisual) return;
    _stoppedPhysicsOnDown = false;
    widget.onClaimOpeningFlight?.call();
    final viewport = context.size ?? MediaQuery.sizeOf(context);
    final focal = _doubleTapPosition ?? viewport.center(Offset.zero);
    _activePageState?.handleDoubleTap(focal);
  }

  void _startPageDrag(DragStartDetails details) {
    if (!_pageController.hasClients) return;
    _pageHold = null;
    _pageDrag?.cancel();
    _pageDragDistance = 0.0;
    _pageDrag = _pageController.position.drag(details, () {
      _pageDrag = null;
    });
  }

  void _updatePageDrag(DragUpdateDetails details) {
    _pageDragDistance += details.primaryDelta ?? details.delta.dx;
    _pageDrag?.update(details);
  }

  void _endPageDrag(DragEndDetails details) {
    final drag = _pageDrag;
    _pageDrag = null;
    _pageDragDistance = 0.0;
    drag?.end(details);
  }

  void _cancelPageDrag({bool snapToCurrent = false}) {
    final drag = _pageDrag;
    _pageDrag = null;
    _pageDragDistance = 0.0;
    drag?.cancel();
    if (snapToCurrent && _pageController.hasClients && _shots.isNotEmpty) {
      final clamped = _index.clamp(0, _shots.length - 1);
      _pageController.jumpToPage(clamped);
    }
  }

  void _settlePageForNonPagingGesture() {
    final hold = _pageHold;
    _pageHold = null;
    hold?.cancel();
    final drag = _pageDrag;
    _pageDrag = null;
    _pageDragDistance = 0.0;
    drag?.cancel();
    if (_pageController.hasClients && _shots.isNotEmpty) {
      final currentPage = _pageController.page;
      if (currentPage != null) {
        final target = currentPage.round().clamp(0, _shots.length - 1);
        if ((currentPage - target).abs() > 0.001) {
          _pageController.jumpToPage(target);
        }
      }
    }
  }

  void _enterZoomMode(int nowUs) {
    _settlePageForNonPagingGesture();
    widget.onClaimOpeningFlight?.call();
    _gestureMode = _ViewerGestureMode.zoom;
    _smoothedScaleVel = 0.0;
    _lastScaleUpdateUs = nowUs;
    _lastScaleMotionUs = null;
    _activePageState?.beginZoomSession();
  }

  bool _tryPromoteToZoom(int nowUs) {
    if (_gestureMode == _ViewerGestureMode.zoom ||
        _gestureMode == _ViewerGestureMode.pinchDismiss) {
      return true;
    }
    if (_gestureMode == _ViewerGestureMode.undecided) {
      _enterZoomMode(nowUs);
      return true;
    }
    if (_gestureMode == _ViewerGestureMode.horizontalPage &&
        _pageDragDistance.abs() < 64.0) {
      _cancelPageDrag(snapToCurrent: true);
      _enterZoomMode(nowUs);
      return true;
    }
    if (_gestureMode == _ViewerGestureMode.singleDismiss &&
        _dismissOffset.distance < 64.0) {
      _dismissReturnAnim.stop();
      _clearDismissState();
      setState(() {});
      _enterZoomMode(nowUs);
      return true;
    }
    return false;
  }

  void _onStagePointerDown(PointerDownEvent e) {
    _lastPointerTimeUs = e.timeStamp.inMicroseconds;
    _lastPointerCanceled = false;
    _activePointers.add(e.pointer);
    final activePage = _activePageState;
    if (activePage != null && activePage.hasRunningPhysics) {
      _stoppedPhysicsOnDown = true;
      activePage.stopPhysics();
    }
    if (_activePointers.length == 1 &&
        _pageController.hasClients &&
        _pageDrag == null &&
        _pageController.position.isScrollingNotifier.value) {
      _pageHold?.cancel();
      _pageHold = _pageController.position.hold(() {
        _pageHold = null;
      });
    }
  }

  void _onStagePointerMove(PointerMoveEvent e) {
    _lastPointerTimeUs = e.timeStamp.inMicroseconds;
  }

  void _handleStagePointerEnded(int pointer, {required bool canceled}) {
    _activePointers.remove(pointer);
    if (canceled) {
      _lastPointerCanceled = true;
    }
    if (_activePointers.isEmpty) {
      final hold = _pageHold;
      _pageHold = null;
      hold?.cancel();
      if (_scaleGestureActive) {
        scheduleMicrotask(() {
          if (mounted && _activePointers.isEmpty && _scaleGestureActive) {
            _finishStageScaleGesture(
              Velocity.zero,
              canceled: _lastPointerCanceled,
            );
          }
        });
      } else if (_stoppedPhysicsOnDown) {
        scheduleMicrotask(() {
          if (mounted && _activePointers.isEmpty && !_scaleGestureActive) {
            _stoppedPhysicsOnDown = false;
            _activePageState?.ensureLegalTransform();
          }
        });
      }
    }
  }

  void _onStageScaleStart(ScaleStartDetails details) {
    if (_popped || _shots.isEmpty) return;
    _stoppedPhysicsOnDown = false;
    final nowUs = _clockUs();
    if (!_scaleGestureActive) {
      final activePage = _activePageState;
      final isZoomed = _currentZoomed || (activePage?.isZoomed ?? false);
      if (details.pointerCount >= 2 || isZoomed) {
        _enterZoomMode(nowUs);
      } else if (_dismissReturnAnim.isAnimating &&
          _dismissOffset.distance > 1.0) {
        _gestureMode = _ViewerGestureMode.singleDismiss;
        _onDismissStart(Offset.zero);
      } else {
        _gestureMode = _ViewerGestureMode.undecided;
        _rawGestureDelta = Offset.zero;
        _gestureStartGlobal = details.focalPoint;
        _gestureStartLocal = details.localFocalPoint;
      }
    } else if (details.pointerCount >= 2) {
      _tryPromoteToZoom(nowUs);
    }
    _prevRawScale = 1.0;
    _prevPointerCount = details.pointerCount;
  }

  void _onStageScaleUpdate(ScaleUpdateDetails details) {
    if (_popped || _shots.isEmpty || !_scaleGestureActive) return;
    final nowUs = _clockUs();
    if (details.pointerCount != _prevPointerCount) {
      _prevRawScale = details.scale;
      _prevPointerCount = details.pointerCount;
      if (details.pointerCount >= 2) {
        _tryPromoteToZoom(nowUs);
      }
      return;
    }

    final deltaFocal = details.focalPointDelta;
    final rawRatio = _prevRawScale > 1e-6
        ? (details.scale / _prevRawScale)
        : 1.0;
    _prevRawScale = details.scale;

    final dtSec = (nowUs - _lastScaleUpdateUs) / 1000000.0;
    if (dtSec > 0.001 && rawRatio > 0.0 && (rawRatio - 1.0).abs() > 1e-5) {
      final instantVel = (rawRatio - 1.0) / dtSec;
      _smoothedScaleVel = _smoothedScaleVel * 0.55 + instantVel * 0.45;
      _lastScaleMotionUs = nowUs;
    } else if (_lastScaleMotionUs != null &&
        nowUs - _lastScaleMotionUs! > 120000) {
      _smoothedScaleVel = 0.0;
    }
    _lastScaleUpdateUs = nowUs;

    if (_gestureMode == _ViewerGestureMode.undecided) {
      if (details.pointerCount >= 2) {
        _enterZoomMode(nowUs);
      } else {
        _rawGestureDelta += deltaFocal;
        if (_rawGestureDelta.distance < 4.0) return;
        final isHorizontal =
            _rawGestureDelta.dx.abs() > _rawGestureDelta.dy.abs() * 1.35;
        if (isHorizontal) {
          _gestureMode = _ViewerGestureMode.horizontalPage;
          _startPageDrag(
            DragStartDetails(
              globalPosition: _gestureStartGlobal,
              localPosition: _gestureStartLocal,
            ),
          );
          _updatePageDrag(
            DragUpdateDetails(
              globalPosition: details.focalPoint,
              localPosition: details.localFocalPoint,
              delta: Offset(_rawGestureDelta.dx, 0.0),
              primaryDelta: _rawGestureDelta.dx,
            ),
          );
        } else {
          _gestureMode = _ViewerGestureMode.singleDismiss;
          _onDismissStart(_rawGestureDelta);
        }
        return;
      }
    }

    switch (_gestureMode) {
      case _ViewerGestureMode.horizontalPage:
        _updatePageDrag(
          DragUpdateDetails(
            globalPosition: details.focalPoint,
            localPosition: details.localFocalPoint,
            delta: Offset(deltaFocal.dx, 0.0),
            primaryDelta: deltaFocal.dx,
          ),
        );

      case _ViewerGestureMode.singleDismiss:
        _onDismissUpdate(deltaFocal);

      case _ViewerGestureMode.pinchDismiss:
        _pinchDismissRawScale = (_pinchDismissRawScale * rawRatio).clamp(
          0.30,
          1.50,
        );
        _pinchDismissOffset += deltaFocal;
        if (_pinchDismissRawScale >= 1.01) {
          final resumeRatio = _pinchDismissRawScale;
          final carryOffset = _pinchDismissOffset;
          _pinchDismissRawScale = 1.0;
          _pinchDismissOffset = Offset.zero;
          _onPinchDismissCancelToZoom();
          _enterZoomMode(nowUs);
          _activePageState?.resumeFromPinchDismiss(
            resumeScale: resumeRatio,
            carryOffset: carryOffset,
            localFocalPoint: details.localFocalPoint,
          );
          return;
        }
        final dampedScale = _pinchDismissRawScale >= 0.55
            ? _pinchDismissRawScale
            : (0.55 -
                      AlbumMotionPhysics.rubberBand(
                        0.55 - _pinchDismissRawScale,
                        0.22,
                        coefficient:
                            AlbumMotionPhysics.zoomRubberBandCoefficient,
                      ))
                  .clamp(0.42, 0.55);
        _onPinchDismissUpdate(dampedScale, _pinchDismissOffset);

      case _ViewerGestureMode.zoom:
        final activePage = _activePageState;
        if (activePage == null) return;
        if (details.pointerCount == 1 &&
            activePage.isZoomed &&
            (rawRatio - 1.0).abs() < 1e-4 &&
            activePage.shouldStartEdgePageDrag(
              deltaFocal,
              hasPrev: _index > 0,
              hasNext: _index < _shots.length - 1,
            )) {
          activePage.snapTranslationForEdgePageDrag();
          _gestureMode = _ViewerGestureMode.horizontalPage;
          _startPageDrag(
            DragStartDetails(
              globalPosition: details.focalPoint,
              localPosition: details.localFocalPoint,
            ),
          );
          _updatePageDrag(
            DragUpdateDetails(
              globalPosition: details.focalPoint,
              localPosition: details.localFocalPoint,
              delta: Offset(deltaFocal.dx, 0.0),
              primaryDelta: deltaFocal.dx,
            ),
          );
          return;
        }
        final result = activePage.updateZoomOrPinch(
          rawRatio: rawRatio,
          deltaFocal: deltaFocal,
          localFocalPoint: details.localFocalPoint,
          pointerCount: details.pointerCount,
        );
        if (result.enteredPinchDismiss) {
          _gestureMode = _ViewerGestureMode.pinchDismiss;
          _pinchDismissRawScale = result.candidateScale.clamp(0.42, 0.985);
          _pinchDismissOffset = result.carryOffset;
          _onPinchDismissStart(_pinchDismissRawScale, _pinchDismissOffset);
        }

      case _ViewerGestureMode.idle:
      case _ViewerGestureMode.undecided:
        break;
    }
  }

  void _onStageScaleEnd(ScaleEndDetails details) {
    if (details.pointerCount > 0) {
      if (details.pointerCount >= 2) {
        _tryPromoteToZoom(_clockUs());
      }
      return;
    }
    _finishStageScaleGesture(details.velocity, canceled: _lastPointerCanceled);
  }

  void _finishStageScaleGesture(
    Velocity releaseVelocity, {
    bool canceled = false,
  }) {
    if (!_scaleGestureActive) return;
    final mode = _gestureMode;
    _gestureMode = _ViewerGestureMode.idle;

    switch (mode) {
      case _ViewerGestureMode.horizontalPage:
        if (canceled) {
          _cancelPageDrag();
        } else {
          final vx = releaseVelocity.pixelsPerSecond.dx;
          _endPageDrag(
            DragEndDetails(
              velocity: Velocity(pixelsPerSecond: Offset(vx, 0.0)),
              primaryVelocity: vx,
            ),
          );
        }

      case _ViewerGestureMode.singleDismiss:
        if (canceled) {
          _springBackDismiss(Offset.zero);
        } else {
          _onDismissEnd(releaseVelocity.pixelsPerSecond);
        }

      case _ViewerGestureMode.pinchDismiss:
        if (canceled) {
          _springBackDismiss(Offset.zero);
        } else {
          final lastMotionUs = _lastScaleMotionUs;
          final freshScaleVel =
              (lastMotionUs != null && (_clockUs() - lastMotionUs) <= 120000)
              ? _smoothedScaleVel
              : 0.0;
          _onPinchDismissEnd(releaseVelocity.pixelsPerSecond, freshScaleVel);
        }

      case _ViewerGestureMode.zoom:
        _activePageState?.finishZoomGesture(
          canceled ? Velocity.zero : releaseVelocity,
        );

      case _ViewerGestureMode.idle:
      case _ViewerGestureMode.undecided:
        break;
    }
  }

  Future<void> _editCurrent() async {
    if (_shots.isEmpty || _acting || widget.trashMode) return;
    final ok = await widget.controller.openEditor(_shots[_index]);
    if (!ok && mounted) {
      BannerHost.maybeOf(context)?.show(
        '没有可用的图片编辑器',
        level: BannerLevel.warning,
      );
    }
  }

  Future<void> _deleteCurrent() async {
    if (_shots.isEmpty || _acting) return;
    setState(() => _acting = true);
    try {
      final target = _shots[_index];
      if (widget.trashMode) {
        final confirmed = await confirmDestructiveDialog(
          context: context,
          title: '彻底删除',
          message: '将永久删除当前图片，无法恢复。',
          confirmLabel: '彻底删除',
        );
        if (!confirmed || !mounted) return;
        final purged = await widget.controller.purgeFromTrash([target.name]);
        if (!mounted) return;
        if (purged.isEmpty) {
          BannerHost.maybeOf(context)?.show('删除失败', level: BannerLevel.error);
          return;
        }
        BannerHost.maybeOf(context)?.show('已彻底删除');
        return;
      }

      final moved = await widget.controller.moveSingleToTrash(target);
      if (!mounted) return;
      if (!moved) {
        BannerHost.maybeOf(context)?.show('移入回收站失败', level: BannerLevel.error);
        return;
      }
      BannerHost.maybeOf(context)?.show('已移入回收站');
    } finally {
      if (mounted) {
        setState(() => _acting = false);
      }
    }
  }

  Widget _buildCompactTitle(BuildContext context) {
    if (_shots.isEmpty) return const SizedBox.shrink();
    final shot = _shots[_index];
    final dateText = shot.day.replaceAll('-', '.');
    final counterText = '${_index + 1} / ${_shots.length}';
    final colorScheme = context.colorScheme;
    final onSurface = colorScheme.onSurface;
    final glass = LiquidGlassScope.of(context);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            dateText,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.subheadline
                .of(context, emphasized: true)
                .copyWith(color: onSurface, height: 1.15),
          ),
          Text(
            counterText,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: AppTextStyle.caption1
                .of(context)
                .copyWith(
                  color: onSurface.withValues(alpha: 0.82),
                  height: 1.15,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
        ],
      ),
    );
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: SizedBox(
        height: TonalButtonSize.bar.button,
        child: glass
            ? LiquidGlass(
                style: LiquidGlassStyle.regular(colorScheme),
                child: content,
              )
            : DecoratedBox(
                decoration: const ShapeDecoration(
                  color: Color(0x9E1C1C1E),
                  shape: AppShape.full,
                ),
                child: content,
              ),
      ),
    );
  }

  Widget _buildPager(
    double dismissProgress,
    Size viewport,
    EdgeInsets padding,
  ) {
    final dismissing = _isDismissingVisual;
    final activeShot = _shots.isEmpty ? null : _shots[_index];
    final visuals = (dismissing && activeShot != null)
        ? _dismissVisuals(
            dismissProgress,
            viewport,
            padding,
            activeShot,
            scaleOverride: _dismissScaleOverride,
          )
        : (scale: 1.0, radius: 0.0, shadow: 0.0);

    final pager = PageView.builder(
      controller: _pageController,
      clipBehavior: dismissing ? Clip.none : Clip.hardEdge,
      physics: const NeverScrollableScrollPhysics(parent: PageScrollPhysics()),
      itemCount: _shots.length,
      onPageChanged: (page) {
        setState(() {
          _index = page;
          _currentZoomed = false;
        });
        _barTick.value++;
        if (page >= 0 && page < _shots.length) {
          widget.activeShotSink?.call(_shots[page]);
        }
      },
      itemBuilder: (context, i) {
        final isActiveDismissing = dismissing && i == _index;
        return HiddenPathVisibility(
          hiddenPathListenable: widget.hiddenShotPathListenable,
          shotPath: _shots[i].file.path,
          child: _ZoomablePhotoPage(
            key: ValueKey('${_shots[i].file.path}:${_shots[i].ts}'),
            pageIndex: i,
            shot: _shots[i],
            active: i == _index,
            dismissScale: isActiveDismissing ? visuals.scale : 1.0,
            dismissRadius: isActiveDismissing ? visuals.radius : 0.0,
            dismissShadowStrength: isActiveDismissing ? visuals.shadow : 0.0,
            onAttach: (index, state) => _pageStates[index] = state,
            onDetach: (index, state) {
              if (identical(_pageStates[index], state)) {
                _pageStates.remove(index);
              }
            },
            onZoomStarted: () {
              if (i == _index) {
                _setChromeVisible(false);
              }
            },
            onZoomChanged: (zoomed) {
              if (i == _index && zoomed != _currentZoomed) {
                setState(() => _currentZoomed = zoomed);
              }
            },
          ),
        );
      },
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onStagePointerDown,
      onPointerMove: _onStagePointerMove,
      onPointerUp: (e) {
        _lastPointerTimeUs = e.timeStamp.inMicroseconds;
        _handleStagePointerEnded(e.pointer, canceled: false);
      },
      onPointerCancel: (e) {
        _lastPointerTimeUs = e.timeStamp.inMicroseconds;
        _handleStagePointerEnded(e.pointer, canceled: true);
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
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
                    ..onStart = _onStageScaleStart
                    ..onUpdate = _onStageScaleUpdate
                    ..onEnd = _onStageScaleEnd;
                },
              ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleChrome,
          onDoubleTapDown: (d) => _doubleTapPosition = d.localPosition,
          onDoubleTap: _handleDoubleTap,
          child: Transform.translate(
            offset: _dismissOffset,
            child: pager,
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    double topBarHeight,
    Animation<double> routeAnim,
    double dismissChromeFactor,
  ) {
    final media = MediaQuery.of(context);
    const handoff = 0.28;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: topBarHeight,
      child: AnimatedBuilder(
        animation: _topBarAnimListenable ?? _chromeAnim,
        builder: (context, child) {
          final t = routeAnim.value;
          final double contentOpacity;
          final double leadingOpacity;
          final bool revealActive;
          if (_poppedInteractively) {
            contentOpacity = 0.0;
            leadingOpacity = 0.0;
            revealActive = false;
          } else if (widget.trashMode) {
            final routeFade = Curves.easeOut.transform(
              (t / 0.55).clamp(0.0, 1.0),
            );
            contentOpacity =
                (_chromeAnim.value * routeFade * dismissChromeFactor).clamp(
                  0.0,
                  1.0,
                );
            leadingOpacity = contentOpacity;
            revealActive = true;
          } else {
            final phaseIn = Curves.easeOut.transform(
              ((t - handoff) / 0.34).clamp(0.0, 1.0),
            );
            contentOpacity =
                (_chromeAnim.value * phaseIn * dismissChromeFactor).clamp(
                  0.0,
                  1.0,
                );
            final ownsLeading = t >= handoff;
            leadingOpacity =
                ((widget.fadeLeadingOnOpen &&
                        routeAnim.status == AnimationStatus.forward) ||
                    _isDismissingVisual)
                ? contentOpacity
                : (ownsLeading ? _chromeAnim.value : 0.0);
            revealActive = t >= handoff;
          }
          _topBarOpacityNotifier.value = contentOpacity;
          _leadingOpacityNotifier.value = leadingOpacity;
          if (revealActive && !_revealActiveNotifier.value) {
            _revealActiveNotifier.value = true;
          }
          return IgnorePointer(
            ignoring:
                (contentOpacity < 0.05 && leadingOpacity < 0.05) ||
                !_chromeVisible,
            child: child,
          );
        },
        child: MediaQuery(
          data: media.removePadding(removeBottom: true),
          child: AlbumOverlayBar(
            listenable: _barListenable,
            animateLeading: widget.trashMode,
            animateTitle: true,
            animateActions: true,
            revealActiveListenable: _revealActiveNotifier,
            leadingOpacity: _leadingOpacityAnim,
            contentOpacity: _topBarOpacityAnim,
            leadingDataOf: (context) => IconButtonData(
              glyph: Glyphs.backFor(defaultTargetPlatform),
              tooltip: '返回',
              onPressed: () {
                if (_popped) return;
                _popped = true;
                Navigator.of(context).pop();
              },
            ),
            titleWidgetOf: _buildCompactTitle,
            actionsOf: (_) => [
              if (!widget.trashMode)
                TonalButtonGroup(
                  children: [
                    AppBarActionButton(
                      data: IconButtonData(
                        glyph: AlbumGlyphs.edit,
                        tooltip: '编辑',
                        onPressed: _shots.isEmpty || _acting
                            ? null
                            : () => unawaited(_editCurrent()),
                      ),
                    ),
                    AppBarActionButton(
                      data: IconButtonData(
                        glyph: AlbumGlyphs.trash,
                        tooltip: '删除',
                        onPressed: _shots.isEmpty || _acting
                            ? null
                            : () => unawaited(_deleteCurrent()),
                      ),
                    ),
                  ],
                )
              else
                albumBarIconButton(
                  IconButtonData(
                    glyph: AlbumGlyphs.trash,
                    tooltip: '彻底删除',
                    onPressed: _shots.isEmpty || _acting
                        ? null
                        : () => unawaited(_deleteCurrent()),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final topBarHeight = padding.top + pageToolbarHeight;
    final routeAnim = _routeAnim ?? kAlwaysCompleteAnimation;

    final dismissProgress = _dismissProgressFor(
      _dismissOffset,
      viewport.height,
      scaleOverride: _dismissScaleOverride,
    );
    final dismissChromeFactor = (1.0 - dismissProgress / 0.30).clamp(0.0, 1.0);

    return DarkChromeScope(
      builder: (darkContext) => Stack(
        fit: StackFit.expand,
        children: [
          _buildPager(dismissProgress, viewport, padding),
          _buildTopBar(darkContext, topBarHeight, routeAnim, dismissChromeFactor),
        ],
      ),
    );
  }
}

final class _AxisPanMotion {
  _AxisPanMotion({
    required double position,
    required double velocity,
    required this.min,
    required this.max,
  }) {
    if (position < min) {
      _switchToSpring(position, min, velocity, 0.0);
    } else if (position > max) {
      _switchToSpring(position, max, velocity, 0.0);
    } else if (velocity.abs() > 30.0) {
      _friction = FrictionSimulation(
        AlbumMotionPhysics.zoomPanDrag,
        position,
        velocity,
        tolerance: const Tolerance(distance: 0.25, velocity: 12.0),
      );
      _value = position;
    } else {
      _value = position.clamp(min, max);
      _done = true;
    }
  }

  final double min;
  final double max;
  FrictionSimulation? _friction;
  SpringSimulation? _spring;
  double _phaseStartSec = 0.0;
  double _value = 0.0;
  bool _done = false;

  double get value => _value;
  bool get isDone => _done;

  void _switchToSpring(
    double pos,
    double target,
    double velocity,
    double nowSec,
  ) {
    _friction = null;
    _phaseStartSec = nowSec;
    _spring = SpringSimulation(
      AlbumMotionPhysics.zoomBounceSpring,
      pos,
      target,
      velocity.clamp(-4200.0, 4200.0),
      tolerance: const Tolerance(distance: 0.25, velocity: 4.0),
      snapToEnd: true,
    );
    _value = pos;
  }

  void step(double nowSec) {
    if (_done) return;
    final spring = _spring;
    if (spring != null) {
      final t = nowSec - _phaseStartSec;
      _value = spring.x(t);
      if (spring.isDone(t)) {
        _value = _value.clamp(min, max);
        _done = true;
      }
      return;
    }
    final friction = _friction;
    if (friction == null) {
      _done = true;
      return;
    }
    final t = nowSec - _phaseStartSec;
    final nextPos = friction.x(t);
    final nextVel = friction.dx(t);
    if (nextPos < min) {
      _switchToSpring(nextPos, min, nextVel, nowSec);
      return;
    }
    if (nextPos > max) {
      _switchToSpring(nextPos, max, nextVel, nowSec);
      return;
    }
    _value = nextPos;
    if (friction.isDone(t)) {
      _done = true;
    }
  }
}

class _ZoomablePhotoPage extends StatefulWidget {
  const _ZoomablePhotoPage({
    super.key,
    required this.pageIndex,
    required this.shot,
    required this.active,
    required this.dismissScale,
    required this.dismissRadius,
    required this.dismissShadowStrength,
    required this.onAttach,
    required this.onDetach,
    required this.onZoomStarted,
    required this.onZoomChanged,
  });

  final int pageIndex;
  final Shot shot;
  final bool active;
  final double dismissScale;
  final double dismissRadius;
  final double dismissShadowStrength;
  final void Function(int pageIndex, _ZoomablePhotoPageState state) onAttach;
  final void Function(int pageIndex, _ZoomablePhotoPageState state) onDetach;
  final VoidCallback onZoomStarted;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomablePhotoPage> createState() => _ZoomablePhotoPageState();
}

class _ZoomablePhotoPageState extends State<_ZoomablePhotoPage>
    with TickerProviderStateMixin {
  static const double _zoomThreshold = 1.02;
  static const double _antiDismissLatchScale = 1.12;

  double _scale = 1.0;
  Offset _translation = Offset.zero;
  double _rawScale = 1.0;
  Offset _rawTranslation = Offset.zero;
  bool _zoomed = false;
  bool _zoomLatchedInGesture = false;

  ImageStream? _imageStream;
  ImageStreamListener? _imageListener;
  Size? _intrinsicSize;

  Ticker? _physicsTicker;
  SpringSimulation? _springProgressSim;
  double _springStartScale = 1.0;
  double _springTargetScale = 1.0;
  Offset _springStartTranslation = Offset.zero;
  Offset _springTargetTranslation = Offset.zero;
  _AxisPanMotion? _panMotionX;
  _AxisPanMotion? _panMotionY;

  bool get isZoomed => _zoomed || _scale > _zoomThreshold;

  bool get hasRunningPhysics => _physicsTicker != null;

  @override
  void initState() {
    super.initState();
    _intrinsicSize = ImageDimensions.readSyncForShot(widget.shot);
    widget.onAttach(widget.pageIndex, this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_intrinsicSize == null) {
      _resolveImageSize();
    }
  }

  @override
  void didUpdateWidget(_ZoomablePhotoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageIndex != widget.pageIndex ||
        oldWidget.onAttach != widget.onAttach) {
      oldWidget.onDetach(oldWidget.pageIndex, this);
      widget.onAttach(widget.pageIndex, this);
    }
    if (oldWidget.shot.file.path != widget.shot.file.path ||
        oldWidget.shot.ts != widget.shot.ts) {
      stopPhysics();
      _clearImageListener();
      _intrinsicSize = ImageDimensions.readSyncForShot(widget.shot);
      if (_intrinsicSize == null) {
        _resolveImageSize();
      }
      _scale = 1.0;
      _translation = Offset.zero;
      _rawScale = 1.0;
      _rawTranslation = Offset.zero;
      _zoomed = false;
    } else if (oldWidget.active && !widget.active && _scale != 1.0) {
      stopPhysics();
      _scale = 1.0;
      _translation = Offset.zero;
      _rawScale = 1.0;
      _rawTranslation = Offset.zero;
      _zoomed = false;
    }
  }

  void _clearImageListener() {
    if (_imageStream != null && _imageListener != null) {
      _imageStream!.removeListener(_imageListener!);
      _imageStream = null;
      _imageListener = null;
    }
  }

  void _resolveImageSize() {
    _clearImageListener();
    final provider = ShotImageProviders.viewer(widget.shot.file);
    final stream = provider.resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener((info, _) {
      final size = Size(
        info.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      ImageDimensions.remember(widget.shot, size);
      if (mounted) {
        setState(() => _intrinsicSize = size);
      }
      _clearImageListener();
    });
    _imageStream = stream;
    _imageListener = listener;
    stream.addListener(listener);
  }

  @override
  void dispose() {
    widget.onDetach(widget.pageIndex, this);
    stopPhysics();
    _clearImageListener();
    super.dispose();
  }

  void stopPhysics() {
    _physicsTicker?.stop();
    _physicsTicker?.dispose();
    _physicsTicker = null;
    _springProgressSim = null;
    _panMotionX = null;
    _panMotionY = null;
  }

  void _applyTransform(double scale, Offset translation) {
    final nextZoomed = scale > _zoomThreshold;
    setState(() {
      _scale = scale;
      _translation = translation;
    });
    if (nextZoomed != _zoomed) {
      _zoomed = nextZoomed;
      widget.onZoomChanged(nextZoomed);
    }
  }

  void _startSpringTo({
    required double targetScale,
    required Offset targetTranslation,
    required SpringDescription spring,
    double initialVelocity = 0.0,
  }) {
    stopPhysics();
    _springStartScale = _scale;
    _springTargetScale = targetScale;
    _springStartTranslation = _translation;
    _springTargetTranslation = targetTranslation;
    _springProgressSim = SpringSimulation(
      spring,
      0.0,
      1.0,
      initialVelocity.clamp(-8.0, 8.0),
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    _physicsTicker = createTicker(_onPhysicsTick)..start();
  }

  void _startPanInertia(Offset velocity, Size viewport) {
    stopPhysics();
    final bounds = PhotoZoomGeometry.translationBounds(
      scale: _scale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    final motionX = _AxisPanMotion(
      position: _translation.dx,
      velocity: velocity.dx,
      min: bounds.minTx,
      max: bounds.maxTx,
    );
    final motionY = _AxisPanMotion(
      position: _translation.dy,
      velocity: velocity.dy,
      min: bounds.minTy,
      max: bounds.maxTy,
    );
    if (motionX.isDone && motionY.isDone) {
      final clamped = Offset(motionX.value, motionY.value);
      _rawTranslation = clamped;
      _applyTransform(_scale, clamped);
      return;
    }
    _panMotionX = motionX;
    _panMotionY = motionY;
    _physicsTicker = createTicker(_onPhysicsTick)..start();
  }

  void _onPhysicsTick(Duration elapsed) {
    if (!mounted) {
      stopPhysics();
      return;
    }
    final sec = elapsed.inMicroseconds / 1000000.0;
    final springSim = _springProgressSim;
    if (springSim != null) {
      final p = springSim.x(sec);
      final done = springSim.isDone(sec);
      final nextScale = done
          ? _springTargetScale
          : ui.lerpDouble(_springStartScale, _springTargetScale, p)!;
      final nextTrans = done
          ? _springTargetTranslation
          : Offset.lerp(_springStartTranslation, _springTargetTranslation, p)!;
      _rawScale = nextScale;
      _rawTranslation = nextTrans;
      if (done) {
        stopPhysics();
      }
      _applyTransform(nextScale, nextTrans);
      return;
    }

    final mx = _panMotionX;
    final my = _panMotionY;
    if (mx != null && my != null) {
      mx.step(sec);
      my.step(sec);
      final nextTrans = Offset(mx.value, my.value);
      _rawTranslation = nextTrans;
      if (mx.isDone && my.isDone) {
        stopPhysics();
      }
      _applyTransform(_scale, nextTrans);
      return;
    }
    stopPhysics();
  }

  Offset _currentVisualCenterOffset(Size viewport) => Offset(
    _translation.dx + viewport.width * 0.5 * (_scale - 1.0),
    _translation.dy + viewport.height * 0.5 * (_scale - 1.0),
  );

  void _maybeLatchZoom(double displayScale) {
    if (!_zoomLatchedInGesture && displayScale >= _antiDismissLatchScale) {
      _zoomLatchedInGesture = true;
      widget.onZoomStarted();
    }
  }

  void resetTransformForPinchDismiss() {
    stopPhysics();
    _rawScale = 1.0;
    _rawTranslation = Offset.zero;
    _zoomLatchedInGesture = false;
    if (_scale != 1.0 || _translation != Offset.zero || _zoomed) {
      _applyTransform(1.0, Offset.zero);
    }
  }

  void beginZoomSession() {
    stopPhysics();
    _zoomLatchedInGesture = _scale > _zoomThreshold;
    _rawScale = _scale;
    _rawTranslation = _translation;
  }

  void resumeFromPinchDismiss({
    required double resumeScale,
    required Offset carryOffset,
    required Offset localFocalPoint,
  }) {
    final viewport = context.size ?? const Size(360, 800);
    final maxScale = PhotoZoomGeometry.maxScaleFor(_intrinsicSize, viewport);
    final effectiveRawScale = resumeScale.clamp(1.0, maxScale * 2.4);
    final nextDisplayScale = PhotoZoomGeometry.rubberBandScale(
      rawScale: effectiveRawScale,
      maxScale: maxScale,
      allowUnderOneBounce: false,
    );
    _maybeLatchZoom(nextDisplayScale);
    final targetDisplay = Offset(
      localFocalPoint.dx +
          (carryOffset.dx - localFocalPoint.dx) * nextDisplayScale,
      localFocalPoint.dy +
          (carryOffset.dy - localFocalPoint.dy) * nextDisplayScale,
    );
    final raw = PhotoZoomGeometry.rawTranslationForDisplay(
      displayTranslation: targetDisplay,
      scale: nextDisplayScale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    _rawScale = effectiveRawScale;
    _rawTranslation = raw;
    final displayTranslation = PhotoZoomGeometry.rubberBandTranslation(
      rawTranslation: raw,
      scale: nextDisplayScale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    _applyTransform(nextDisplayScale, displayTranslation);
  }

  bool shouldStartEdgePageDrag(
    Offset deltaFocal, {
    required bool hasPrev,
    required bool hasNext,
  }) {
    if (!_zoomed || deltaFocal.dx.abs() <= deltaFocal.dy.abs() * 1.25) {
      return false;
    }
    final viewport = context.size ?? const Size(360, 800);
    final bounds = PhotoZoomGeometry.translationBounds(
      scale: _scale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    final atLeftEdge =
        _rawTranslation.dx >= bounds.maxTx - 1.5 &&
        deltaFocal.dx > 0 &&
        hasPrev;
    final atRightEdge =
        _rawTranslation.dx <= bounds.minTx + 1.5 &&
        deltaFocal.dx < 0 &&
        hasNext;
    return atLeftEdge || atRightEdge;
  }

  void snapTranslationForEdgePageDrag() {
    final viewport = context.size ?? const Size(360, 800);
    final clamped = PhotoZoomGeometry.clampTranslation(
      translation: _translation,
      scale: _scale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    _rawTranslation = clamped;
    _applyTransform(_scale, clamped);
  }

  ({bool enteredPinchDismiss, double candidateScale, Offset carryOffset})
  updateZoomOrPinch({
    required double rawRatio,
    required Offset deltaFocal,
    required Offset localFocalPoint,
    required int pointerCount,
  }) {
    final viewport = context.size ?? const Size(360, 800);
    final maxScale = PhotoZoomGeometry.maxScaleFor(_intrinsicSize, viewport);
    final candidateRawScale = (_rawScale * rawRatio).clamp(
      0.35,
      maxScale * 2.4,
    );

    if (!_zoomLatchedInGesture && pointerCount >= 2) {
      if (candidateRawScale < 0.96) {
        final carryOffset = _currentVisualCenterOffset(viewport) + deltaFocal;
        resetTransformForPinchDismiss();
        return (
          enteredPinchDismiss: true,
          candidateScale: candidateRawScale,
          carryOffset: carryOffset,
        );
      }
      if (candidateRawScale < 1.0) {
        _rawScale = candidateRawScale;
        if (_scale <= 1.0001 && _translation == Offset.zero) {
          _rawTranslation = Offset.zero;
        } else {
          final nextCenter = _currentVisualCenterOffset(viewport) + deltaFocal;
          final raw = PhotoZoomGeometry.rawTranslationForDisplay(
            displayTranslation: nextCenter,
            scale: 1.0,
            intrinsic: _intrinsicSize,
            viewport: viewport,
          );
          _rawTranslation = raw;
          final displayTranslation = PhotoZoomGeometry.rubberBandTranslation(
            rawTranslation: raw,
            scale: 1.0,
            intrinsic: _intrinsicSize,
            viewport: viewport,
          );
          _applyTransform(1.0, displayTranslation);
        }
        return (
          enteredPinchDismiss: false,
          candidateScale: candidateRawScale,
          carryOffset: Offset.zero,
        );
      }
    }

    final effectiveRawScale =
        (!_zoomLatchedInGesture && pointerCount == 1)
        ? math.max(1.0, candidateRawScale)
        : candidateRawScale;

    final nextDisplayScale = PhotoZoomGeometry.rubberBandScale(
      rawScale: effectiveRawScale,
      maxScale: maxScale,
      allowUnderOneBounce: _zoomLatchedInGesture || effectiveRawScale >= 1.0,
    );

    _maybeLatchZoom(nextDisplayScale);

    final prevDisplayScale = _scale;
    final displayScaleRatio = prevDisplayScale > 1e-6
        ? nextDisplayScale / prevDisplayScale
        : 1.0;
    final nextRawTx =
        localFocalPoint.dx +
        (_rawTranslation.dx - localFocalPoint.dx) * displayScaleRatio +
        deltaFocal.dx;
    final nextRawTy =
        localFocalPoint.dy +
        (_rawTranslation.dy - localFocalPoint.dy) * displayScaleRatio +
        deltaFocal.dy;

    _rawScale = effectiveRawScale;
    _rawTranslation = Offset(nextRawTx, nextRawTy);

    final Offset displayTranslation;
    if (nextDisplayScale <= 1.0001) {
      final centered = Offset(
        viewport.width * 0.5 * (1.0 - nextDisplayScale),
        viewport.height * 0.5 * (1.0 - nextDisplayScale),
      );
      displayTranslation = Offset(
        centered.dx +
            AlbumMotionPhysics.rubberBand(
              nextRawTx - centered.dx,
              viewport.width * 0.16,
              coefficient: 0.35,
            ),
        centered.dy +
            AlbumMotionPhysics.rubberBand(
              nextRawTy - centered.dy,
              viewport.height * 0.16,
              coefficient: 0.35,
            ),
      );
    } else {
      displayTranslation = PhotoZoomGeometry.rubberBandTranslation(
        rawTranslation: _rawTranslation,
        scale: nextDisplayScale,
        intrinsic: _intrinsicSize,
        viewport: viewport,
      );
    }

    _applyTransform(nextDisplayScale, displayTranslation);
    return (
      enteredPinchDismiss: false,
      candidateScale: candidateRawScale,
      carryOffset: Offset.zero,
    );
  }

  void ensureLegalTransform() {
    if (_physicsTicker != null) return;
    final viewport = context.size ?? const Size(360, 800);
    final maxScale = PhotoZoomGeometry.maxScaleFor(_intrinsicSize, viewport);
    if (_scale < _zoomThreshold) {
      if ((_scale - 1.0).abs() >= 0.002 || _translation.distance >= 0.5) {
        _startSpringTo(
          targetScale: 1.0,
          targetTranslation: Offset.zero,
          spring: AlbumMotionPhysics.zoomBounceSpring,
        );
      } else {
        _rawScale = 1.0;
        _rawTranslation = Offset.zero;
        _applyTransform(1.0, Offset.zero);
      }
      return;
    }
    if (_scale > maxScale) {
      final center = viewport.center(Offset.zero);
      final ratio = maxScale / _scale;
      final projected = Offset(
        center.dx + (_translation.dx - center.dx) * ratio,
        center.dy + (_translation.dy - center.dy) * ratio,
      );
      final clamped = PhotoZoomGeometry.clampTranslation(
        translation: projected,
        scale: maxScale,
        intrinsic: _intrinsicSize,
        viewport: viewport,
      );
      _startSpringTo(
        targetScale: maxScale,
        targetTranslation: clamped,
        spring: AlbumMotionPhysics.zoomBounceSpring,
      );
      return;
    }
    final bounds = PhotoZoomGeometry.translationBounds(
      scale: _scale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    final outOfBounds =
        _translation.dx < bounds.minTx - 0.5 ||
        _translation.dx > bounds.maxTx + 0.5 ||
        _translation.dy < bounds.minTy - 0.5 ||
        _translation.dy > bounds.maxTy + 0.5;
    if (outOfBounds) {
      _startPanInertia(Offset.zero, viewport);
    }
  }

  void finishZoomGesture(Velocity releaseVelocity) {
    final viewport = context.size ?? const Size(360, 800);
    final maxScale = PhotoZoomGeometry.maxScaleFor(_intrinsicSize, viewport);
    if (_scale < _zoomThreshold) {
      if ((_scale - 1.0).abs() < 0.002 && _translation.distance < 0.5) {
        _rawScale = 1.0;
        _rawTranslation = Offset.zero;
        _applyTransform(1.0, Offset.zero);
      } else {
        _startSpringTo(
          targetScale: 1.0,
          targetTranslation: Offset.zero,
          spring: AlbumMotionPhysics.zoomBounceSpring,
        );
      }
      return;
    }

    if (_scale > maxScale) {
      final center = viewport.center(Offset.zero);
      final ratio = maxScale / _scale;
      final projected = Offset(
        center.dx + (_translation.dx - center.dx) * ratio,
        center.dy + (_translation.dy - center.dy) * ratio,
      );
      final clamped = PhotoZoomGeometry.clampTranslation(
        translation: projected,
        scale: maxScale,
        intrinsic: _intrinsicSize,
        viewport: viewport,
      );
      _startSpringTo(
        targetScale: maxScale,
        targetTranslation: clamped,
        spring: AlbumMotionPhysics.zoomBounceSpring,
      );
      return;
    }

    final velocity = releaseVelocity.pixelsPerSecond;
    final bounds = PhotoZoomGeometry.translationBounds(
      scale: _scale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    final outOfBounds =
        _translation.dx < bounds.minTx - 0.5 ||
        _translation.dx > bounds.maxTx + 0.5 ||
        _translation.dy < bounds.minTy - 0.5 ||
        _translation.dy > bounds.maxTy + 0.5;
    if (outOfBounds || velocity.distance > 60.0) {
      _startPanInertia(velocity, viewport);
    } else {
      final clamped = PhotoZoomGeometry.clampTranslation(
        translation: _translation,
        scale: _scale,
        intrinsic: _intrinsicSize,
        viewport: viewport,
      );
      _rawTranslation = clamped;
      _applyTransform(_scale, clamped);
    }
  }

  void handleDoubleTap(Offset focal) {
    final viewport = context.size ?? const Size(360, 800);
    final currentlyZoomed =
        _zoomed ||
        (_springProgressSim != null && _springTargetScale > _zoomThreshold);
    if (currentlyZoomed) {
      _startSpringTo(
        targetScale: 1.0,
        targetTranslation: Offset.zero,
        spring: AlbumMotionPhysics.zoomToggleSpring,
      );
      return;
    }
    final targetScale = PhotoZoomGeometry.doubleTapTargetScale(
      _intrinsicSize,
      viewport,
    );
    final targetTranslation = PhotoZoomGeometry.doubleTapTranslation(
      focalPoint: focal,
      targetScale: targetScale,
      intrinsic: _intrinsicSize,
      viewport: viewport,
    );
    widget.onZoomStarted();
    _startSpringTo(
      targetScale: targetScale,
      targetTranslation: targetTranslation,
      spring: AlbumMotionPhysics.zoomToggleSpring,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isZoomedOrOpeningZoom =
        _zoomed ||
        (_springProgressSim != null && _springTargetScale > _zoomThreshold);
    final decodeSize = isZoomedOrOpeningZoom
        ? ShotImageProviders.viewerZoomedDecodeSize(_intrinsicSize)
        : ShotImageProviders.viewerDecodeSize;
    final matrix = Matrix4.identity()
      ..translateByDouble(_translation.dx, _translation.dy, 0.0, 1.0)
      ..scaleByDouble(_scale, _scale, 1.0, 1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.biggest;
        final fitted = PhotoZoomGeometry.fittedSize(_intrinsicSize, viewport);
        return Stack(
          fit: StackFit.expand,
          clipBehavior: _scale > 1.001 ? Clip.hardEdge : Clip.none,
          children: [
            Transform(
              transform: matrix,
              child: Center(
                child: SizedBox(
                  width: fitted.width * widget.dismissScale,
                  height: fitted.height * widget.dismissScale,
                  child: PhotoCardSurface.frame(
                    radius: widget.dismissRadius,
                    shadowStrength: widget.dismissShadowStrength,
                    child: ProgressiveShotImage(
                      shot: widget.shot,
                      decodeWidth: decodeSize.width,
                      decodeHeight: decodeSize.height,
                      width: double.infinity,
                      height: double.infinity,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.medium,
                      placeholder: const Center(
                        child: Text(
                          '无法加载图片',
                          style: TextStyle(color: Color(0xFFFFFFFF)),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
