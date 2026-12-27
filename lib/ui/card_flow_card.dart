import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/image_dimensions.dart';
import '../domain/shot.dart';
import 'album_visual_tokens.dart';
import 'shot_image.dart';

abstract final class CardFlowGeometry {
  static double topContentBound(EdgeInsets padding) =>
      padding.top + pageToolbarHeight + 8.0;

  static double progressSectionTop(Size viewport, EdgeInsets padding) =>
      viewport.height - padding.bottom - 52.0;

  static double stageCenterY(Size viewport, EdgeInsets padding) {
    final topBound = topContentBound(padding);
    final progressTop = progressSectionTop(viewport, padding);
    return topBound +
        math.max(120.0, progressTop - topBound) *
            AlbumVisualTokens.cardOpticalCenterFraction;
  }

  static double maxUndoTop(Size viewport, EdgeInsets padding) =>
      progressSectionTop(viewport, padding) - 44.0 - 6.0;

  static double _normalMaxHeight(Size viewport, EdgeInsets padding) {
    final topBound = topContentBound(padding);
    final progressTop = progressSectionTop(viewport, padding);
    final stageHeight = math.max(120.0, progressTop - topBound);
    final centerY = stageCenterY(viewport, padding);
    final maxClearTop = math.max(120.0, (centerY - topBound) * 2.0);
    return math.min(
      maxClearTop,
      math.min(
        stageHeight * 0.72,
        viewport.height * AlbumVisualTokens.cardMaxHeightFraction,
      ),
    );
  }

  static double defaultUndoTop(Size viewport, EdgeInsets padding) {
    final stageCenter = stageCenterY(viewport, padding);
    final normalCardBottom =
        stageCenter + _normalMaxHeight(viewport, padding) / 2.0;
    final fractionTop =
        viewport.height * (1.0 - AlbumVisualTokens.undoDefaultBottomFraction) -
        44.0;
    final desired = math.max(
      normalCardBottom + AlbumVisualTokens.undoCardMinGap,
      fractionTop,
    );
    return math.min(maxUndoTop(viewport, padding), desired);
  }

  static double computeUndoTop({
    required Size viewport,
    required EdgeInsets padding,
    required Rect? activeCardRect,
  }) {
    final defTop = defaultUndoTop(viewport, padding);
    if (activeCardRect == null) return defTop;
    final limitTop = maxUndoTop(viewport, padding);
    final desired = activeCardRect.bottom + AlbumVisualTokens.undoCardMinGap;
    return math.min(limitTop, math.max(defTop, desired));
  }

  static Rect computeCardRect(
    Size viewport,
    EdgeInsets padding,
    Shot shot,
  ) {
    final dims =
        ImageDimensions.readSyncForShot(shot) ?? const Size(1080, 2340);
    final aspect = dims.width / math.max(1.0, dims.height);
    final isTall = aspect < AlbumVisualTokens.cardTallAspectThreshold;

    final topBound = topContentBound(padding);
    final progressTop = progressSectionTop(viewport, padding);
    final stageHeight = math.max(120.0, progressTop - topBound);
    final centerY = stageCenterY(viewport, padding);

    final double maxHeight;
    if (isTall) {
      final clearTopHalf = math.max(80.0, centerY - topBound);
      final clearUndoHalf = math.max(
        80.0,
        maxUndoTop(viewport, padding) -
            AlbumVisualTokens.undoCardMinGap -
            centerY,
      );
      final symmetricMax = math.min(clearTopHalf, clearUndoHalf) * 2.0;
      maxHeight = math.min(
        symmetricMax,
        math.min(
          stageHeight * 0.84,
          viewport.height * AlbumVisualTokens.cardTallMaxHeightFraction,
        ),
      );
    } else {
      maxHeight = _normalMaxHeight(viewport, padding);
    }

    final maxWidth = viewport.width * AlbumVisualTokens.cardMaxWidthFraction;
    final fitted = applyBoxFit(
      BoxFit.contain,
      dims,
      Size(maxWidth, maxHeight),
    ).destination;

    return Rect.fromCenter(
      center: Offset(viewport.width / 2.0, centerY),
      width: fitted.width,
      height: fitted.height,
    );
  }

  static double desiredPeek(double viewportWidth) =>
      (viewportWidth * AlbumVisualTokens.cardDesiredPeekFraction).clamp(
        AlbumVisualTokens.cardMinPeek,
        AlbumVisualTokens.cardMaxPeek,
      );

  static double computeNeighborStride({
    required double viewportWidth,
    required double focusedCardWidth,
    required double neighborCardWidth,
  }) {
    final halfViewport = viewportWidth / 2.0;
    final peek = desiredPeek(viewportWidth);
    final minEdgeFromCenter =
        focusedCardWidth / 2.0 + AlbumVisualTokens.cardMinGap;
    final peekEdgeFromCenter = halfViewport - peek;
    final neighborInnerEdge = math.max(minEdgeFromCenter, peekEdgeFromCenter);
    final scaledNeighborHalf =
        (neighborCardWidth * AlbumVisualTokens.cardNeighborScale) / 2.0;
    return neighborInnerEdge + scaledNeighborHalf;
  }

  static ({int width, int height}) cardDecodeSize(Size cardSize, double dpr) {
    return (
      width: (cardSize.width * dpr).round().clamp(360, 1080),
      height: (cardSize.height * dpr).round().clamp(480, 2200),
    );
  }

  static double cardCornerRadiusFor(Size cardSize) {
    final shortSide = math.min(cardSize.width, cardSize.height);
    if (shortSide <= 0.0) return 0.0;
    return math.min(
      AlbumVisualTokens.cardCornerRadius,
      shortSide * AlbumVisualTokens.cardMaxCornerShortSideFraction,
    );
  }
}

class PhotoCardSurface extends StatelessWidget {
  const PhotoCardSurface({
    super.key,
    required this.shot,
    required this.cardSize,
    this.decodeCardSize,
    this.radius,
    this.shadowStrength = 1.0,
  });

  final Shot shot;
  final Size cardSize;
  final Size? decodeCardSize;
  final double? radius;
  final double shadowStrength;

  static List<BoxShadow> shadowsFor(double strength) {
    final s = strength.clamp(0.0, 1.0);
    if (s <= 0.005) return const [];
    return [
      BoxShadow(
        color: Color.from(alpha: 0.48 * s, red: 0, green: 0, blue: 0),
        blurRadius: 30 * s,
        offset: Offset(0, 14 * s),
      ),
      BoxShadow(
        color: Color.from(alpha: 0.24 * s, red: 0, green: 0, blue: 0),
        blurRadius: 8 * s,
        offset: Offset(0, 2 * s),
      ),
    ];
  }

  static BorderSide borderSideFor(double strength) {
    final s = strength.clamp(0.0, 1.0);
    if (s <= 0.005) return BorderSide.none;
    return BorderSide(
      color: Color.from(alpha: (0x28 / 255.0) * s, red: 1, green: 1, blue: 1),
      width: 0.85,
    );
  }

  static Border? borderFor(double strength) {
    final side = borderSideFor(strength);
    if (side == BorderSide.none) return null;
    return Border.fromBorderSide(side);
  }

  static RoundedSuperellipseBorder shapeFor(
    double radius, {
    double borderStrength = 0.0,
  }) => RoundedSuperellipseBorder(
    borderRadius: BorderRadius.circular(math.max(0.0, radius)),
    side: borderSideFor(borderStrength),
  );

  static Widget frame({
    required double radius,
    required double shadowStrength,
    required Widget child,
  }) {
    final r = math.max(0.0, radius);
    final s = shadowStrength.clamp(0.0, 1.0);
    final br = BorderRadius.circular(r);
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(borderRadius: br),
        shadows: shadowsFor(s),
      ),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: br,
            side: borderSideFor(s),
          ),
        ),
        child: ClipRSuperellipse(borderRadius: br, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final decode = CardFlowGeometry.cardDecodeSize(
      decodeCardSize ?? cardSize,
      MediaQuery.devicePixelRatioOf(context),
    );
    final effectiveRadius =
        radius ?? CardFlowGeometry.cardCornerRadiusFor(cardSize);
    return SizedBox(
      width: cardSize.width,
      height: cardSize.height,
      child: frame(
        radius: effectiveRadius,
        shadowStrength: shadowStrength,
        child: ProgressiveShotImage(
          shot: shot,
          decodeWidth: decode.width,
          decodeHeight: decode.height,
          width: cardSize.width,
          height: cardSize.height,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }
}
