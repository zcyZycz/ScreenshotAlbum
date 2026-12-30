import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

abstract final class AlbumMotionPhysics {
  static final SpringDescription routeOpenSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 330),
      );

  static const double routeOpenLaunchSpeed = 5.8;

  static final SpringDescription routeCloseSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 310),
      );

  static final SpringDescription interactiveDismissSpring =
      SpringDescription.withDurationAndBounce(
        duration: const Duration(milliseconds: 340),
      );

  static final SpringDescription carouselSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 340.0,
        ratio: 0.96,
      );

  static final SpringDescription cardSlotProjectionSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 310.0,
        ratio: 0.94,
      );

  static final SpringDescription cardReturnSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 380.0,
        ratio: 0.94,
      );

  static final SpringDescription cardThrowSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 210.0,
        ratio: 0.98,
      );

  static final SpringDescription undoDropSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 300.0,
        ratio: 0.88,
      );

  static final SpringDescription gridFlipMoveSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 320.0,
        ratio: 0.92,
      );

  static final SpringDescription zoomToggleSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 320.0,
        ratio: 0.94,
      );

  static final SpringDescription zoomBounceSpring =
      SpringDescription.withDampingRatio(
        mass: 1.0,
        stiffness: 340.0,
        ratio: 0.92,
      );

  static const double zoomPanDrag = 0.025;
  static const double zoomRubberBandCoefficient = 0.45;

  static const Tolerance settleTolerance = Tolerance(
    distance: 1e-3,
    velocity: 1e-2,
  );

  static double projectedVelocity(
    Offset velocity,
    Offset axis, {
    double minDistance = 1.0,
  }) {
    final dist = math.max(minDistance, axis.distance);
    return (velocity.dx * axis.dx + velocity.dy * axis.dy) / (dist * dist);
  }

  static double rubberBand(
    double offset,
    double dimension, {
    double coefficient = 0.55,
  }) {
    if (offset == 0.0 || dimension <= 0.0) return 0.0;
    final abs = offset.abs();
    final clamped =
        (1.0 - (1.0 / ((abs * coefficient / dimension) + 1.0))) * dimension;
    return offset.isNegative ? -clamped : clamped;
  }

  static double inverseRubberBand(
    double damped,
    double dimension, {
    double coefficient = 0.55,
  }) {
    if (damped == 0.0 || dimension <= 0.0 || coefficient <= 0.0) return 0.0;
    final abs = damped.abs();
    final clamped = math.min(abs, dimension * 0.90);
    final raw = (dimension / coefficient) * (clamped / (dimension - clamped));
    return damped.isNegative ? -raw : raw;
  }

  static double dampedDrag(
    double rawDelta,
    double knee,
    double dimension, {
    double coefficient = 0.55,
  }) {
    final abs = rawDelta.abs();
    if (abs <= knee) return rawDelta;
    final excess = abs - knee;
    final banded = knee + rubberBand(excess, dimension, coefficient: coefficient);
    return rawDelta.isNegative ? -banded : banded;
  }
}

final class OneEuroFilter {
  OneEuroFilter({
    this.minCutoff = 3.4,
    this.beta = 0.05,
    this.dCutoff = 1.0,
  });

  final double minCutoff;
  final double beta;
  final double dCutoff;

  double? _prevValue;
  double _prevDerivative = 0.0;
  int? _prevTimestampUs;

  void reset([double? initialValue, int? timestampUs]) {
    _prevValue = initialValue;
    _prevDerivative = 0.0;
    _prevTimestampUs = timestampUs;
  }

  double filter(double value, int timestampUs) {
    final prev = _prevValue;
    final prevTs = _prevTimestampUs;
    if (prev == null || prevTs == null) {
      _prevValue = value;
      _prevDerivative = 0.0;
      _prevTimestampUs = timestampUs;
      return value;
    }

    final dt = ((timestampUs - prevTs) / 1000000.0).clamp(1.0 / 240.0, 0.1);
    _prevTimestampUs = timestampUs;

    final rawDerivative = (value - prev) / dt;
    final alphaD = _smoothingFactor(dt, dCutoff);
    final derivative = _exponentialSmoothing(
      alphaD,
      rawDerivative,
      _prevDerivative,
    );
    _prevDerivative = derivative;

    final cutoff = minCutoff + beta * derivative.abs();
    final alpha = _smoothingFactor(dt, cutoff);
    final filtered = _exponentialSmoothing(alpha, value, prev);
    _prevValue = filtered;
    return filtered;
  }

  static double _smoothingFactor(double dt, double cutoff) {
    final r = 2.0 * math.pi * cutoff * dt;
    return r / (r + 1.0);
  }

  static double _exponentialSmoothing(
    double alpha,
    double current,
    double previous,
  ) => alpha * current + (1.0 - alpha) * previous;
}

final class OneEuroFilter2D {
  OneEuroFilter2D({
    double minCutoff = 3.4,
    double beta = 0.05,
    double dCutoff = 1.0,
  }) : _x = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff),
       _y = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff);

  final OneEuroFilter _x;
  final OneEuroFilter _y;

  void reset([Offset? initial, int? timestampUs]) {
    _x.reset(initial?.dx, timestampUs);
    _y.reset(initial?.dy, timestampUs);
  }

  Offset filter(Offset value, int timestampUs) {
    return Offset(
      _x.filter(value.dx, timestampUs),
      _y.filter(value.dy, timestampUs),
    );
  }
}

typedef ZoomTranslationBounds = ({
  double minTx,
  double maxTx,
  double minTy,
  double maxTy,
});

abstract final class PhotoZoomGeometry {
  static const double fitFillMinToggleRatio = 1.5;
  static const double defaultDoubleTapScale = 2.5;
  static const double minDynamicMaxScale = 4.5;
  static const double maxDynamicMaxScale = 24.0;

  static Size fittedSize(Size? intrinsic, Size viewport) {
    if (intrinsic == null ||
        intrinsic.width <= 0 ||
        intrinsic.height <= 0 ||
        viewport.width <= 0 ||
        viewport.height <= 0) {
      return viewport;
    }
    return applyBoxFit(BoxFit.contain, intrinsic, viewport).destination;
  }

  static double fitFillScale(Size? intrinsic, Size viewport) {
    final fitted = fittedSize(intrinsic, viewport);
    if (fitted.width <= 0 || fitted.height <= 0) return 1.0;
    final fillW = viewport.width / fitted.width;
    final fillH = viewport.height / fitted.height;
    return math.max(1.0, math.max(fillW, fillH));
  }

  static double doubleTapTargetScale(Size? intrinsic, Size viewport) {
    final fill = fitFillScale(intrinsic, viewport);
    if (fill >= fitFillMinToggleRatio) {
      return fill.clamp(fitFillMinToggleRatio, maxDynamicMaxScale);
    }
    return defaultDoubleTapScale;
  }

  static double maxScaleFor(Size? intrinsic, Size viewport) {
    final fill = fitFillScale(intrinsic, viewport);
    return math
        .max(minDynamicMaxScale, fill * 2.5)
        .clamp(minDynamicMaxScale, maxDynamicMaxScale);
  }

  static ZoomTranslationBounds translationBounds({
    required double scale,
    required Size? intrinsic,
    required Size viewport,
  }) {
    if (scale <= 1.0001) {
      final centeredTx = viewport.width * 0.5 * (1.0 - scale);
      final centeredTy = viewport.height * 0.5 * (1.0 - scale);
      return (
        minTx: centeredTx,
        maxTx: centeredTx,
        minTy: centeredTy,
        maxTy: centeredTy,
      );
    }
    final img = fittedSize(intrinsic, viewport);
    final imgLeft = (viewport.width - img.width) / 2.0;
    final imgTop = (viewport.height - img.height) / 2.0;
    final scaledW = img.width * scale;
    final scaledH = img.height * scale;

    final double minTx;
    final double maxTx;
    if (scaledW <= viewport.width + 0.5) {
      final centered = (viewport.width - scaledW) / 2.0 - imgLeft * scale;
      minTx = centered;
      maxTx = centered;
    } else {
      minTx = viewport.width - (imgLeft + img.width) * scale;
      maxTx = -imgLeft * scale;
    }

    final double minTy;
    final double maxTy;
    if (scaledH <= viewport.height + 0.5) {
      final centered = (viewport.height - scaledH) / 2.0 - imgTop * scale;
      minTy = centered;
      maxTy = centered;
    } else {
      minTy = viewport.height - (imgTop + img.height) * scale;
      maxTy = -imgTop * scale;
    }

    return (minTx: minTx, maxTx: maxTx, minTy: minTy, maxTy: maxTy);
  }

  static Offset clampTranslation({
    required Offset translation,
    required double scale,
    required Size? intrinsic,
    required Size viewport,
  }) {
    if (scale <= 1.0001) {
      return Offset(
        viewport.width * 0.5 * (1.0 - scale),
        viewport.height * 0.5 * (1.0 - scale),
      );
    }
    final bounds = translationBounds(
      scale: scale,
      intrinsic: intrinsic,
      viewport: viewport,
    );
    return Offset(
      translation.dx.clamp(bounds.minTx, bounds.maxTx),
      translation.dy.clamp(bounds.minTy, bounds.maxTy),
    );
  }

  static Offset doubleTapTranslation({
    required Offset focalPoint,
    required double targetScale,
    required Size? intrinsic,
    required Size viewport,
  }) {
    final raw = Offset(
      focalPoint.dx * (1.0 - targetScale),
      focalPoint.dy * (1.0 - targetScale),
    );
    return clampTranslation(
      translation: raw,
      scale: targetScale,
      intrinsic: intrinsic,
      viewport: viewport,
    );
  }

  static double rubberBandScale({
    required double rawScale,
    required double maxScale,
    required bool allowUnderOneBounce,
  }) {
    if (rawScale > maxScale) {
      final excess = rawScale - maxScale;
      return maxScale +
          AlbumMotionPhysics.rubberBand(
            excess,
            maxScale * 0.45,
            coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
          );
    }
    if (rawScale < 1.0 && allowUnderOneBounce) {
      final excess = 1.0 - rawScale;
      return (1.0 -
              AlbumMotionPhysics.rubberBand(
                excess,
                0.28,
                coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
              ))
          .clamp(0.72, 1.0);
    }
    return rawScale.clamp(0.42, maxScale);
  }

  static Offset rubberBandTranslation({
    required Offset rawTranslation,
    required double scale,
    required Size? intrinsic,
    required Size viewport,
  }) {
    final bounds = translationBounds(
      scale: scale,
      intrinsic: intrinsic,
      viewport: viewport,
    );
    double dampAxis(double value, double minV, double maxV, double dim) {
      if (value < minV) {
        return minV -
            AlbumMotionPhysics.rubberBand(
              minV - value,
              dim * 0.35,
              coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
            );
      }
      if (value > maxV) {
        return maxV +
            AlbumMotionPhysics.rubberBand(
              value - maxV,
              dim * 0.35,
              coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
            );
      }
      return value;
    }

    return Offset(
      dampAxis(rawTranslation.dx, bounds.minTx, bounds.maxTx, viewport.width),
      dampAxis(rawTranslation.dy, bounds.minTy, bounds.maxTy, viewport.height),
    );
  }

  static Offset rawTranslationForDisplay({
    required Offset displayTranslation,
    required double scale,
    required Size? intrinsic,
    required Size viewport,
  }) {
    final bounds = translationBounds(
      scale: scale,
      intrinsic: intrinsic,
      viewport: viewport,
    );
    double undampAxis(double value, double minV, double maxV, double dim) {
      if (value < minV) {
        return minV -
            AlbumMotionPhysics.inverseRubberBand(
              minV - value,
              dim * 0.35,
              coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
            );
      }
      if (value > maxV) {
        return maxV +
            AlbumMotionPhysics.inverseRubberBand(
              value - maxV,
              dim * 0.35,
              coefficient: AlbumMotionPhysics.zoomRubberBandCoefficient,
            );
      }
      return value;
    }

    return Offset(
      undampAxis(
        displayTranslation.dx,
        bounds.minTx,
        bounds.maxTx,
        viewport.width,
      ),
      undampAxis(
        displayTranslation.dy,
        bounds.minTy,
        bounds.maxTy,
        viewport.height,
      ),
    );
  }
}

class EagerMultiTouchScaleRecognizer extends ScaleGestureRecognizer {
  EagerMultiTouchScaleRecognizer({
    super.debugOwner,
    super.supportedDevices,
    super.dragStartBehavior,
  });

  final Map<int, Offset> _downPositions = <int, Offset>{};
  bool _accepted = false;

  double get _singleFingerDragSlop {
    final configured = gestureSettings?.touchSlop;
    if (configured != null && configured > 0) {
      return configured.clamp(6.0, kTouchSlop);
    }
    return 10.0;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _downPositions[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void acceptGesture(int pointer) {
    _accepted = true;
    super.acceptGesture(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    _downPositions.remove(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && !_accepted) {
      if (_downPositions.length >= 2) {
        resolve(GestureDisposition.accepted);
      } else {
        final origin = _downPositions[event.pointer];
        if (origin != null &&
            (event.position - origin).distance > _singleFingerDragSlop) {
          resolve(GestureDisposition.accepted);
        }
      }
    }
    super.handleEvent(event);
    if (event is PointerDownEvent && _downPositions.length >= 2) {
      resolve(GestureDisposition.accepted);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _downPositions.remove(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _accepted = false;
    _downPositions.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}
