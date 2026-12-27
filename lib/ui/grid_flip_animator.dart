import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../domain/shot.dart';
import '../domain/shot_grid_model.dart';
import 'exact_extent_sliver.dart';

final class GridDaySection {
  const GridDaySection({
    required this.day,
    required this.startY,
    required this.endY,
  });

  final String day;
  final double startY;
  final double endY;
}

final class GridExtentIndex {
  const GridExtentIndex({
    required this.table,
    required this.topPadding,
    required this.daySections,
  });

  static final GridExtentIndex empty = GridExtentIndex(
    table: ExtentPrefixTable.empty,
    topPadding: 0.0,
    daySections: const [],
  );

  final ExtentPrefixTable table;
  final double topPadding;
  final List<GridDaySection> daySections;

  int dayIndexForContentY(double contentY) {
    final count = daySections.length;
    if (count == 0) return -1;
    if (count == 1 || contentY <= daySections.first.startY) return 0;
    if (contentY >= daySections.last.startY) return count - 1;
    var lo = 0;
    var hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (daySections[mid].endY <= contentY) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}

final class GridLayoutMetrics {
  const GridLayoutMetrics({
    required this.gridWidth,
    required this.margin,
    required this.topPadding,
    required this.tileWidth,
    required this.tileHeight,
    required this.headerTextHeight,
    required this.footerTextHeight,
  });

  static const double tileGap = 3.0;
  static const double tileAspectRatio = 0.56;
  static const double firstHeaderTop = 4.0;
  static const double nextHeaderTop = 20.0;
  static const double headerBottom = 8.0;
  static const double footerTop = 16.0;
  static const double bottomExtra = 24.0;

  final double gridWidth;
  final double margin;
  final double topPadding;
  final double tileWidth;
  final double tileHeight;
  final double headerTextHeight;
  final double footerTextHeight;

  double rowExtent(GridRow row) => switch (row) {
    DayHeaderRow(:final isFirst) =>
      (isFirst ? firstHeaderTop : nextHeaderTop) +
          headerTextHeight +
          headerBottom,
    ShotGridRow() => tileHeight + tileGap,
    GridFooterRow() => footerTop + footerTextHeight,
  };

  Map<String, ({Rect rect, Shot shot})> computeTileContentRects(
    GridLayoutData layout, {
    double minY = double.negativeInfinity,
    double maxY = double.infinity,
  }) {
    final result = <String, ({Rect rect, Shot shot})>{};
    var y = topPadding;
    for (final row in layout.rows) {
      final extent = rowExtent(row);
      if (row is ShotGridRow && y + tileHeight >= minY && y <= maxY) {
        for (var col = 0; col < row.shots.length; col++) {
          final shot = row.shots[col];
          final x = margin + col * (tileWidth + tileGap);
          result[shot.file.path] = (
            rect: Rect.fromLTWH(x, y, tileWidth, tileHeight),
            shot: shot,
          );
        }
      }
      y += extent;
      if (y > maxY) break;
    }
    return result;
  }

  Map<String, ({Rect rect, DayHeaderRow row})> computeHeaderContentRects(
    GridLayoutData layout, {
    double minY = double.negativeInfinity,
    double maxY = double.infinity,
  }) {
    final result = <String, ({Rect rect, DayHeaderRow row})>{};
    var y = topPadding;
    for (final row in layout.rows) {
      final extent = rowExtent(row);
      if (row is DayHeaderRow && y + extent >= minY && y <= maxY) {
        result[row.day] = (
          rect: Rect.fromLTWH(margin, y, gridWidth, extent),
          row: row,
        );
      }
      y += extent;
      if (y > maxY) break;
    }
    return result;
  }

  double? computeFooterContentTop(GridLayoutData layout) {
    var y = topPadding;
    for (final row in layout.rows) {
      if (row is GridFooterRow) return y;
      y += rowExtent(row);
    }
    return null;
  }

  Rect? findTileContentRect(GridLayoutData layout, String filePath) {
    var y = topPadding;
    for (final row in layout.rows) {
      final extent = rowExtent(row);
      if (row is ShotGridRow) {
        for (var col = 0; col < row.shots.length; col++) {
          if (row.shots[col].file.path == filePath) {
            final x = margin + col * (tileWidth + tileGap);
            return Rect.fromLTWH(x, y, tileWidth, tileHeight);
          }
        }
      }
      y += extent;
    }
    return null;
  }

  int? hitTestFlatIndex(
    GridLayoutData layout,
    double localX,
    double contentY, {
    bool snapAcrossGaps = true,
  }) {
    if (layout.totalCount <= 0) return null;
    if (contentY < topPadding) {
      return snapAcrossGaps ? 0 : null;
    }
    final colStep = tileWidth + tileGap;
    final rawCol = colStep > 0 ? ((localX - margin) / colStep).floor() : 0;
    var y = topPadding;
    int? lastShotIndex;
    for (final row in layout.rows) {
      final extent = rowExtent(row);
      if (row is ShotGridRow) {
        if (contentY >= y && contentY < y + extent) {
          if (!snapAcrossGaps) {
            if (rawCol < 0 || rawCol >= row.shots.length) return null;
            final x = margin + rawCol * colStep;
            if (localX < x || localX > x + tileWidth) return null;
          }
          final col = rawCol.clamp(0, row.shots.length - 1);
          return row.startIndex + col;
        }
        lastShotIndex = row.startIndex + row.shots.length - 1;
      } else if (row is DayHeaderRow && contentY >= y && contentY < y + extent) {
        if (!snapAcrossGaps) return null;
        if (lastShotIndex != null && contentY < y + extent * 0.45) {
          return lastShotIndex;
        }
        return lastShotIndex == null
            ? 0
            : math.min(layout.totalCount - 1, lastShotIndex + 1);
      }
      y += extent;
    }
    return snapAcrossGaps ? layout.totalCount - 1 : null;
  }

  double totalContentHeight(GridLayoutData layout, double bottomPadding) {
    var y = topPadding;
    for (final row in layout.rows) {
      y += rowExtent(row);
    }
    return y + bottomPadding;
  }

  GridExtentIndex buildExtentIndex(GridLayoutData layout) {
    final rows = layout.rows;
    if (rows.isEmpty) {
      return GridExtentIndex(
        table: ExtentPrefixTable.empty,
        topPadding: topPadding,
        daySections: const [],
      );
    }
    final extents = List<double>.generate(
      rows.length,
      (i) => rowExtent(rows[i]),
      growable: false,
    );
    final table = ExtentPrefixTable.fromExtents(extents);
    final sections = <GridDaySection>[];
    String? currentDay;
    var currentStartY = topPadding;
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      if (row is DayHeaderRow) {
        final rowTop = topPadding + table.offsetOf(i);
        if (currentDay != null) {
          sections.add(
            GridDaySection(
              day: currentDay,
              startY: currentStartY,
              endY: rowTop,
            ),
          );
        }
        currentDay = row.day;
        currentStartY = rowTop;
      } else if (row is GridFooterRow && currentDay != null) {
        sections.add(
          GridDaySection(
            day: currentDay,
            startY: currentStartY,
            endY: topPadding + table.offsetOf(i),
          ),
        );
        currentDay = null;
      }
    }
    if (currentDay != null) {
      sections.add(
        GridDaySection(
          day: currentDay,
          startY: currentStartY,
          endY: topPadding + table.totalExtent,
        ),
      );
    }
    return GridExtentIndex(
      table: table,
      topPadding: topPadding,
      daySections: List<GridDaySection>.unmodifiable(sections),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GridLayoutMetrics &&
      other.gridWidth == gridWidth &&
      other.margin == margin &&
      other.topPadding == topPadding &&
      other.tileWidth == tileWidth &&
      other.tileHeight == tileHeight &&
      other.headerTextHeight == headerTextHeight &&
      other.footerTextHeight == footerTextHeight;

  @override
  int get hashCode => Object.hash(
    gridWidth,
    margin,
    topPadding,
    tileWidth,
    tileHeight,
    headerTextHeight,
    footerTextHeight,
  );
}

final class FlipGhostTile {
  const FlipGhostTile({
    required this.shot,
    required this.viewportRect,
    this.thumbPath,
  });

  final Shot shot;
  final Rect viewportRect;
  final String? thumbPath;
}

final class FlipGhostHeader {
  const FlipGhostHeader({required this.row, required this.viewportRect});

  final DayHeaderRow row;
  final Rect viewportRect;
}

final class GridTransitionAnchor {
  final ValueNotifier<String?> hiddenTilePath = ValueNotifier<String?>(null);

  Rect? Function(String filePath, {bool ensureVisible})? _rectResolver;
  bool _disposed = false;

  void attach(Rect? Function(String filePath, {bool ensureVisible}) resolver) {
    if (_disposed) return;
    _rectResolver = resolver;
  }

  void detach(Rect? Function(String filePath, {bool ensureVisible}) resolver) {
    if (_rectResolver == resolver) {
      _rectResolver = null;
    }
  }

  Rect? resolveTileRect(String filePath, {bool ensureVisible = false}) {
    if (_disposed) return null;
    return _rectResolver?.call(filePath, ensureVisible: ensureVisible);
  }

  void setHiddenTile(String? filePath) {
    if (_disposed) return;
    if (hiddenTilePath.value != filePath) {
      hiddenTilePath.value = filePath;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _rectResolver = null;
    hiddenTilePath.dispose();
  }
}

double computeScrollTargetForRect({
  required Rect contentRect,
  required double currentOffset,
  required double viewportHeight,
  required double maxScrollExtent,
  required double topBarOverlap,
  required double bottomSafe,
}) {
  final viewportTop = currentOffset + topBarOverlap * 0.35;
  final viewportBottom = currentOffset + viewportHeight - 8.0;
  if (contentRect.bottom > viewportTop && contentRect.top < viewportBottom) {
    return currentOffset;
  }
  final availableH = math.max(
    contentRect.height,
    viewportHeight - topBarOverlap - bottomSafe,
  );
  final centered =
      contentRect.top -
      topBarOverlap -
      (availableH - contentRect.height) / 2.0;
  return centered.clamp(0.0, math.max(0.0, maxScrollExtent));
}

final class AlbumScrollController extends ScrollController {
  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return AlbumScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

final class AlbumScrollPosition extends ScrollPositionWithSingleContext {
  AlbumScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels = 0.0,
    super.keepScrollOffset = true,
    super.oldPosition,
    super.debugLabel,
  });

  void forceJumpTo(double value) {
    forcePixels(value);
  }
}
