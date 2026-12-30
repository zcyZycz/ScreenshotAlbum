import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/shot.dart';
import 'album_visual_tokens.dart';
import 'card_flow_card.dart';
import 'motion_physics.dart';
import 'shot_image.dart';

typedef TransitionShotRectResolver =
    Rect? Function(String shotPath, {required bool ensureVisible});

typedef TransitionTargetRectBuilder =
    Rect Function(Size viewport, EdgeInsets padding, Shot shot);

typedef TransitionRadiusResolver =
    double Function(Size viewport, EdgeInsets padding, Shot shot);

typedef TransitionDecodeSizeBuilder =
    ({int width, int height}) Function(
      Size targetSize,
      Size viewport,
      double dpr,
    );

typedef InteractivePopCallback =
    void Function({
      required Rect fromRect,
      required double fromRadius,
      required double fromBackdropProgress,
      required Offset releaseVelocity,
      double? fromShadowStrength,
    });

typedef GalleryFlightSnapshot = ({
  Shot shot,
  Rect rect,
  double radius,
  double shadowStrength,
  double backdropProgress,
});

class HiddenPathVisibility extends StatelessWidget {
  const HiddenPathVisibility({
    super.key,
    required this.hiddenPathListenable,
    required this.shotPath,
    required this.child,
  });

  final ValueListenable<String?>? hiddenPathListenable;
  final String shotPath;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final listenable = hiddenPathListenable;
    if (listenable == null) return child;
    return ValueListenableBuilder<String?>(
      valueListenable: listenable,
      child: child,
      builder: (_, hiddenPath, built) => Visibility(
        visible: hiddenPath != shotPath,
        maintainSize: true,
        maintainAnimation: true,
        maintainState: true,
        child: built!,
      ),
    );
  }
}

class GalleryTransitionRoute<T> extends ModalRoute<T> {
  GalleryTransitionRoute({
    required this.initialShot,
    required this.builder,
    required this.sourceRectResolver,
    required this.targetRectBuilder,
    required this.shuttleDecodeSizeBuilder,
    this.initialSourceRect,
    this.activeShotResolver,
    this.onFlightChanged,
    this.onUnderlyingOcclusionChanged,
    this.onRouteDismissed,
    this.onRouteDisposed,
    this.beginRadius = AlbumVisualTokens.gridTileCornerRadius,
    this.endRadius = AlbumVisualTokens.cardCornerRadius,
    this.beginRadiusResolver,
    this.endRadiusResolver,
    this.initialOpenRadius,
    this.beginShadowStrength = 0.0,
    this.endShadowStrength = 0.0,
    this.initialOpenShadowStrength,
    this.initialBackdropProgress = 0.0,
    this.initialOpenVelocity,
    this.targetChangeListenable,
    this.fadeScrimColor,
    this.maxScrimAlpha = 0.0,
    this.interactiveScrimFactor,
    this.backdropWidgetBuilder,
    this.shuttleBehindContent = false,
    this.fadeContentDuringTransition = true,
    required this.ownerRoute,
    super.settings,
  });

  final Shot initialShot;
  final WidgetBuilder builder;
  final Rect? initialSourceRect;
  final TransitionShotRectResolver sourceRectResolver;
  final TransitionTargetRectBuilder targetRectBuilder;
  final TransitionDecodeSizeBuilder shuttleDecodeSizeBuilder;
  final Shot? Function()? activeShotResolver;
  final void Function(bool inFlight, String? hiddenShotPath)? onFlightChanged;
  final ValueChanged<String?>? onUnderlyingOcclusionChanged;
  final VoidCallback? onRouteDismissed;
  final VoidCallback? onRouteDisposed;
  final double beginRadius;
  final double endRadius;
  final TransitionRadiusResolver? beginRadiusResolver;
  final TransitionRadiusResolver? endRadiusResolver;
  final double? initialOpenRadius;
  final double beginShadowStrength;
  final double endShadowStrength;
  final double? initialOpenShadowStrength;
  final double initialBackdropProgress;
  final double? initialOpenVelocity;
  final Listenable? targetChangeListenable;
  final Color? fadeScrimColor;
  final double maxScrimAlpha;
  final ValueListenable<double>? interactiveScrimFactor;
  final Widget Function(BuildContext context, double progress)?
  backdropWidgetBuilder;
  final bool shuttleBehindContent;
  final bool fadeContentDuringTransition;
  final ModalRoute<dynamic>? ownerRoute;

  Rect? _flightSourceRect;
  Rect? _flightTargetRect;
  Shot? _flightShot;
  bool _inFlight = false;
  String? _lastFlightPath;
  String? _occludedUnderlyingPath;
  bool _openingLaunch = true;
  bool _ownerSettled = false;
  bool _ownerListening = false;
  bool _abortedByOwner = false;

  bool _interactivePop = false;
  Rect? _interactiveStartRect;
  double? _interactiveStartRadius;
  double? _interactiveStartShadow;
  double _interactiveStartBackdrop = 1.0;
  Offset _interactiveReleaseVelocity = Offset.zero;
  double _interactiveProgressVelocity = 0.0;

  bool _midFlightPop = false;
  double _midFlightStartT = 1.0;
  Rect? _midFlightStartRect;
  double? _midFlightStartRadius;
  double? _midFlightStartShadow;
  double _midFlightStartBackdrop = 1.0;

  Rect? _lastShuttleRect;
  double _lastShuttleRadius = 0.0;
  double _lastShuttleShadow = 0.0;
  double _lastBackdropProgress = 0.0;

  final ValueNotifier<double> _contentOpacityNotifier = ValueNotifier<double>(
    0.0,
  );
  final ValueNotifier<Color?> _veilColorNotifier = ValueNotifier<Color?>(null);
  late final Animation<double> _contentOpacityAnim =
      Animation.fromValueListenable(_contentOpacityNotifier);
  late final Animation<Color?> _veilColorAnim = Animation.fromValueListenable(
    _veilColorNotifier,
  );
  Listenable? _transitionListenable;

  bool get isClosing => animation?.status == AnimationStatus.reverse;

  bool get isOpening => animation?.status == AnimationStatus.forward;

  Shot? get flightShot => _flightShot;

  void syncUnderlyingOcclusion(String? shotPath) {
    if (_occludedUnderlyingPath == shotPath) return;
    _occludedUnderlyingPath = shotPath;
    onUnderlyingOcclusionChanged?.call(shotPath);
  }

  GalleryFlightSnapshot? claimClosingFlight() {
    final ctrl = controller;
    if (ctrl == null || ctrl.status != AnimationStatus.reverse) return null;
    final shot = _flightShot;
    final rect = _lastShuttleRect;
    final snapshot = (shot != null && rect != null)
        ? (
            shot: shot,
            rect: rect,
            radius: _lastShuttleRadius,
            shadowStrength: _lastShuttleShadow,
            backdropProgress: _lastBackdropProgress,
          )
        : null;
    ctrl.value = 0.0;
    return snapshot;
  }

  GalleryFlightSnapshot? claimOpeningFlight() {
    final ctrl = controller;
    if (ctrl == null || ctrl.status != AnimationStatus.forward) return null;
    final shot = _flightShot;
    final rect = _lastShuttleRect;
    final snapshot = (shot != null && rect != null)
        ? (
            shot: shot,
            rect: rect,
            radius: _lastShuttleRadius,
            shadowStrength: _lastShuttleShadow,
            backdropProgress: _lastBackdropProgress,
          )
        : null;
    ctrl.value = 1.0;
    return snapshot;
  }

  void finishClosingImmediately() {
    final ctrl = controller;
    if (ctrl != null && ctrl.status == AnimationStatus.reverse) {
      ctrl.value = 0.0;
    }
  }

  void _attachOwnerRoute() {
    final owner = ownerRoute;
    final ownerAnim = owner?.animation;
    if (_ownerListening || owner == null || ownerAnim == null) return;
    _ownerListening = true;
    _ownerSettled = ownerAnim.status == AnimationStatus.completed;
    ownerAnim.addStatusListener(_handleOwnerStatus);
    ownerAnim.addListener(_handleOwnerValue);
  }

  void _detachOwnerRoute() {
    if (!_ownerListening) return;
    _ownerListening = false;
    final ownerAnim = ownerRoute?.animation;
    ownerAnim?.removeStatusListener(_handleOwnerStatus);
    ownerAnim?.removeListener(_handleOwnerValue);
  }

  void _handleOwnerStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _ownerSettled = true;
      return;
    }
    if (status == AnimationStatus.reverse ||
        status == AnimationStatus.dismissed) {
      _abortForOwnerPop();
    }
  }

  void _handleOwnerValue() {
    final owner = ownerRoute;
    final ownerAnim = owner?.animation;
    if (owner == null || ownerAnim == null) return;
    if (!owner.isActive ||
        (_ownerSettled && ownerAnim.value < 0.999 && isClosing)) {
      _abortForOwnerPop();
    }
  }

  void _abortForOwnerPop() {
    if (_abortedByOwner) return;
    final ctrl = controller;
    if (ctrl == null) return;
    if (ctrl.status == AnimationStatus.reverse || !isActive) {
      _abortedByOwner = true;
      _detachOwnerRoute();
      if (!ctrl.isDismissed) {
        ctrl.value = 0.0;
      } else {
        _setFlight(false, null);
        syncUnderlyingOcclusion(null);
      }
      return;
    }
    if (ownerRoute?.isActive == false && isActive) {
      _abortedByOwner = true;
      _detachOwnerRoute();
      _setFlight(false, null);
      syncUnderlyingOcclusion(null);
      navigator?.removeRoute(this);
    }
  }

  static Duration _settlingDuration(
    SpringDescription spring,
    double launchSpeed,
  ) {
    final sim = ArrivingSimulation(
      SpringSimulation(
        spring,
        0.0,
        1.0,
        launchSpeed,
        tolerance: AlbumMotionPhysics.settleTolerance,
      ),
      end: 1.0,
    );
    var ms = 0;
    while (!sim.isDone(ms / 1000.0) && ms < 800) {
      ms += 4;
    }
    return Duration(milliseconds: ms.clamp(180, 600));
  }

  static final Duration _openDuration = _settlingDuration(
    AlbumMotionPhysics.routeOpenSpring,
    AlbumMotionPhysics.routeOpenLaunchSpeed,
  );
  static final Duration _closeDuration = _settlingDuration(
    AlbumMotionPhysics.routeCloseSpring,
    0.0,
  );

  void popInteractively({
    required Rect fromRect,
    required double fromRadius,
    double fromBackdropProgress = 1.0,
    Offset releaseVelocity = Offset.zero,
    double? fromShadowStrength,
    T? result,
  }) {
    if (!isCurrent || _interactivePop) return;
    _interactivePop = true;
    _interactiveStartRect = fromRect;
    _interactiveStartRadius = fromRadius;
    _interactiveStartShadow = fromShadowStrength;
    _interactiveStartBackdrop = fromBackdropProgress.clamp(0.0, 1.0);
    _interactiveReleaseVelocity = Offset(
      releaseVelocity.dx.clamp(-3200.0, 3200.0),
      releaseVelocity.dy.clamp(-3200.0, 3200.0),
    );
    final active = activeShotResolver != null
        ? activeShotResolver!()
        : (_flightShot ?? initialShot);
    final dstRect = active == null
        ? null
        : sourceRectResolver(active.file.path, ensureVisible: false);
    if (dstRect != null) {
      final along = AlbumMotionPhysics.projectedVelocity(
        _interactiveReleaseVelocity,
        dstRect.center - fromRect.center,
        minDistance: 120.0,
      );
      _interactiveProgressVelocity = (-along).clamp(-8.0, 2.0);
    } else {
      _interactiveProgressVelocity = -2.2;
    }
    navigator?.pop(result);
  }

  @override
  bool get opaque => false;

  @override
  bool get barrierDismissible => false;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => _openDuration;

  @override
  Duration get reverseTransitionDuration => _closeDuration;

  TickerFuture _settleTo(
    double target, {
    required SpringDescription spring,
    required double velocity,
  }) {
    final ctrl = controller!;
    final from = ctrl.value;
    final sim = SpringSimulation(
      spring,
      from,
      target,
      velocity,
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    final arriving = ArrivingSimulation(sim, end: target);
    return target >= from
        ? ctrl.animateWith(arriving)
        : ctrl.animateBackWith(arriving);
  }

  void _setFlight(bool flying, String? hiddenPath) {
    if (_inFlight == flying && _lastFlightPath == hiddenPath) return;
    _inFlight = flying;
    _lastFlightPath = hiddenPath;
    onFlightChanged?.call(flying, hiddenPath);
  }

  void _handleStatus(AnimationStatus status) {
    switch (status) {
      case AnimationStatus.forward:
      case AnimationStatus.reverse:
        _setFlight(true, _flightShot?.file.path);
        syncUnderlyingOcclusion(_flightShot?.file.path);
      case AnimationStatus.completed:
        _openingLaunch = false;
        _setFlight(false, null);
        final active = activeShotResolver?.call() ?? _flightShot;
        syncUnderlyingOcclusion(active?.file.path);
      case AnimationStatus.dismissed:
        _openingLaunch = false;
        _setFlight(false, null);
        syncUnderlyingOcclusion(null);
        onRouteDismissed?.call();
    }
  }

  @override
  TickerFuture didPush() {
    _flightShot = initialShot;
    _openingLaunch = true;
    _flightSourceRect =
        initialSourceRect ??
        sourceRectResolver(initialShot.file.path, ensureVisible: false);
    animation?.addStatusListener(_handleStatus);
    _attachOwnerRoute();
    syncUnderlyingOcclusion(initialShot.file.path);
    _setFlight(true, initialShot.file.path);
    super.didPush();
    return _settleTo(
      1.0,
      spring: AlbumMotionPhysics.routeOpenSpring,
      velocity: initialOpenVelocity ?? AlbumMotionPhysics.routeOpenLaunchSpeed,
    );
  }

  @override
  bool didPop(T? result) {
    if (willHandlePopInternally) {
      _interactivePop = false;
      return super.didPop(result);
    }
    final ctrl = controller!;
    final priorVelocity = ctrl.isAnimating ? ctrl.velocity : 0.0;
    final active = activeShotResolver != null
        ? activeShotResolver!()
        : (_flightShot ?? initialShot);
    final popped = super.didPop(result);
    if (!popped) {
      _interactivePop = false;
      _midFlightPop = false;
      return false;
    }
    final isMidFlight =
        !_interactivePop &&
        ctrl.value > 0.001 &&
        ctrl.value < 0.999 &&
        _lastShuttleRect != null &&
        active != null;
    if (isMidFlight) {
      _midFlightPop = true;
      _midFlightStartT = ctrl.value;
      _midFlightStartRect = _lastShuttleRect;
      _midFlightStartRadius = _lastShuttleRadius;
      _midFlightStartShadow = _lastShuttleShadow;
      _midFlightStartBackdrop = _lastBackdropProgress;
    } else {
      _midFlightPop = false;
    }
    _openingLaunch = false;
    _flightShot = active;
    if (active != null) {
      _flightSourceRect = sourceRectResolver(
        active.file.path,
        ensureVisible: true,
      );
      if (_interactivePop && _interactiveStartRect != null) {
        _flightTargetRect = _interactiveStartRect;
      } else if (_midFlightPop && _midFlightStartRect != null) {
        _flightTargetRect = _midFlightStartRect;
      } else {
        final ctx = subtreeContext;
        if (ctx != null && ctx.mounted) {
          _flightTargetRect = targetRectBuilder(
            MediaQuery.sizeOf(ctx),
            MediaQuery.paddingOf(ctx),
            active,
          );
        }
      }
      syncUnderlyingOcclusion(active.file.path);
      _setFlight(true, active.file.path);
    } else {
      _flightSourceRect = null;
      _flightTargetRect = null;
      syncUnderlyingOcclusion(null);
      _setFlight(true, null);
    }
    if (!ctrl.isDismissed) {
      if (_interactivePop) {
        _settleTo(
          0.0,
          spring: AlbumMotionPhysics.interactiveDismissSpring,
          velocity: _interactiveProgressVelocity,
        );
      } else {
        _settleTo(
          0.0,
          spring: AlbumMotionPhysics.routeCloseSpring,
          velocity: priorVelocity,
        );
      }
    }
    return popped;
  }

  @override
  void dispose() {
    _detachOwnerRoute();
    _setFlight(false, null);
    syncUnderlyingOcclusion(null);
    animation?.removeStatusListener(_handleStatus);
    _contentOpacityNotifier.dispose();
    _veilColorNotifier.dispose();
    super.dispose();
    onRouteDisposed?.call();
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      child: builder(context),
    );
  }

  Rect _computeShuttleRect(Rect srcRect, Rect dstRect, double t) {
    final base = Rect.lerp(srcRect, dstRect, t)!;
    if (!_interactivePop || _interactiveReleaseVelocity == Offset.zero) {
      return base;
    }
    final arc = t * (1.0 - t);
    return base.shift(_interactiveReleaseVelocity * (0.11 * arc));
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final viewport = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final listenable = _transitionListenable ??= Listenable.merge([
      animation,
      ?interactiveScrimFactor,
      ?targetChangeListenable,
    ]);

    return AnimatedBuilder(
      animation: listenable,
      child: child,
      builder: (context, builtChild) {
        if (_abortedByOwner) {
          return const SizedBox.shrink();
        }
        final isSettled = animation.isCompleted;
        final isReversing =
            animation.status == AnimationStatus.reverse ||
            animation.status == AnimationStatus.dismissed;
        final t = animation.value.clamp(0.0, 1.0);
        final flightT = _midFlightPop
            ? (t / _midFlightStartT).clamp(0.0, 1.0)
            : t;

        final effectiveBackdrop = isSettled
            ? (interactiveScrimFactor?.value ?? 1.0).clamp(0.0, 1.0)
            : (_interactivePop
                  ? (t * _interactiveStartBackdrop).clamp(0.0, 1.0)
                  : (_midFlightPop
                        ? (flightT * _midFlightStartBackdrop).clamp(0.0, 1.0)
                        : (_openingLaunch && initialBackdropProgress > 0.0
                              ? ui.lerpDouble(initialBackdropProgress, 1.0, t)!
                              : t)));
        _lastBackdropProgress = effectiveBackdrop;

        if (fadeScrimColor != null && maxScrimAlpha > 0) {
          _veilColorNotifier.value = fadeScrimColor!.withValues(
            alpha: maxScrimAlpha * effectiveBackdrop,
          );
        }

        final backdropLayers = <Widget>[
          if (backdropWidgetBuilder != null)
            Positioned.fill(
              child: IgnorePointer(
                child: backdropWidgetBuilder!(context, effectiveBackdrop),
              ),
            ),
          if (fadeScrimColor != null && maxScrimAlpha > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: LiquidGlassVeil(color: _veilColorAnim),
              ),
            ),
        ];

        final shot = _flightShot;
        Rect? srcRect;
        if (!isSettled && shot != null) {
          if (isReversing) {
            final liveRect = sourceRectResolver(
              shot.file.path,
              ensureVisible: false,
            );
            _flightSourceRect = liveRect;
            srcRect = liveRect;
          } else {
            srcRect = _flightSourceRect;
          }
        }
        final dstRect = isSettled || shot == null
            ? null
            : (_flightTargetRect ?? targetRectBuilder(viewport, padding, shot));

        final interactiveFallback =
            !isSettled && _interactivePop && srcRect == null && dstRect != null;
        final contentOpacity = isSettled || !fadeContentDuringTransition
            ? 1.0
            : (_interactivePop ? 0.0 : (t / 0.65).clamp(0.0, 1.0));
        _contentOpacityNotifier.value = contentOpacity;

        Widget pageContent = LiquidGlassFade(
          opacity: _contentOpacityAnim,
          child: builtChild,
        );
        if (!isSettled && srcRect == null && !_interactivePop) {
          final fallbackScale = ui.lerpDouble(0.94, 1.0, t)!;
          pageContent = Transform.scale(
            scale: fallbackScale,
            child: pageContent,
          );
        }

        final Rect? shuttleRect;
        final double shuttleOpacity;
        if (!isSettled && srcRect != null && dstRect != null) {
          shuttleRect = _computeShuttleRect(srcRect, dstRect, flightT);
          shuttleOpacity = 1.0;
        } else if (interactiveFallback) {
          final fallScale = ui.lerpDouble(0.82, 1.0, t)!;
          final fallOffset = _interactiveReleaseVelocity * (0.08 * (1.0 - t));
          shuttleRect = Rect.fromCenter(
            center: dstRect.center + fallOffset,
            width: dstRect.width * fallScale,
            height: dstRect.height * fallScale,
          );
          shuttleOpacity = t;
        } else {
          shuttleRect = null;
          shuttleOpacity = 1.0;
        }

        final resolvedBeginRadius = (shot != null && beginRadiusResolver != null)
            ? beginRadiusResolver!(viewport, padding, shot)
            : beginRadius;
        final bottomRadius = (_openingLaunch && initialOpenRadius != null)
            ? initialOpenRadius!
            : resolvedBeginRadius;
        final resolvedEndRadius = (shot != null && endRadiusResolver != null)
            ? endRadiusResolver!(viewport, padding, shot)
            : endRadius;
        final topRadius = _interactivePop
            ? (_interactiveStartRadius ?? resolvedEndRadius)
            : (_midFlightPop
                  ? (_midFlightStartRadius ?? resolvedEndRadius)
                  : resolvedEndRadius);
        final radius = ui.lerpDouble(bottomRadius, topRadius, flightT)!;
        final bottomShadow = (_openingLaunch && initialOpenShadowStrength != null)
            ? initialOpenShadowStrength!
            : beginShadowStrength;
        final topShadow = _interactivePop
            ? (_interactiveStartShadow ?? endShadowStrength)
            : (_midFlightPop
                  ? (_midFlightStartShadow ?? endShadowStrength)
                  : endShadowStrength);
        final shadowStrength = ui.lerpDouble(
          bottomShadow,
          topShadow,
          flightT,
        )!;

        _lastShuttleRect = shuttleRect;
        _lastShuttleRadius = radius;
        _lastShuttleShadow = shadowStrength;

        Widget? shuttleLayer;
        if (shuttleRect != null) {
          Widget photo = _ShuttlePhoto(
            shot: shot!,
            targetSize: dstRect!.size,
            radius: radius,
            shadowStrength: shadowStrength,
            decodeSizeBuilder: shuttleDecodeSizeBuilder,
          );
          if (shuttleOpacity < 0.999) {
            photo = Opacity(opacity: shuttleOpacity, child: photo);
          }
          shuttleLayer = Positioned.fromRect(
            rect: shuttleRect,
            child: IgnorePointer(child: photo),
          );
        }

        final contentLayer = IgnorePointer(
          ignoring: isReversing,
          child: pageContent,
        );

        return Stack(
          fit: StackFit.expand,
          children: [
            ...backdropLayers,
            if (shuttleBehindContent && shuttleLayer != null) shuttleLayer,
            contentLayer,
            if (!shuttleBehindContent && shuttleLayer != null) shuttleLayer,
          ],
        );
      },
    );
  }
}

class _ShuttlePhoto extends StatelessWidget {
  const _ShuttlePhoto({
    required this.shot,
    required this.targetSize,
    required this.radius,
    required this.shadowStrength,
    required this.decodeSizeBuilder,
  });

  final Shot shot;
  final Size targetSize;
  final double radius;
  final double shadowStrength;
  final TransitionDecodeSizeBuilder decodeSizeBuilder;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final viewport = MediaQuery.sizeOf(context);
    final sz = decodeSizeBuilder(targetSize, viewport, dpr);

    return PhotoCardSurface.frame(
      radius: radius,
      shadowStrength: shadowStrength,
      child: ProgressiveShotImage(
        shot: shot,
        decodeWidth: sz.width,
        decodeHeight: sz.height,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}
