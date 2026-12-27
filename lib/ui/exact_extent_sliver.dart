import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

final class ExtentPrefixTable {
  ExtentPrefixTable._(this.count, this._prefixSums);

  factory ExtentPrefixTable.fromExtents(List<double> extents) {
    final n = extents.length;
    final sums = Float64List(n + 1);
    var acc = 0.0;
    for (var i = 0; i < n; i++) {
      sums[i] = acc;
      final extent = extents[i];
      acc += extent.isFinite && extent > 0.0 ? extent : 0.0;
    }
    sums[n] = acc;
    return ExtentPrefixTable._(n, sums);
  }

  static final ExtentPrefixTable empty = ExtentPrefixTable._(
    0,
    Float64List(1),
  );

  final int count;
  final Float64List _prefixSums;

  double get totalExtent => _prefixSums[count];

  bool get isEmpty => count == 0;

  double offsetOf(int index) {
    if (index <= 0 || count == 0) return 0.0;
    if (index >= count) return totalExtent;
    return _prefixSums[index];
  }

  double extentOf(int index) {
    if (index < 0 || index >= count) return 0.0;
    return _prefixSums[index + 1] - _prefixSums[index];
  }

  int indexForOffset(double offset) {
    if (count <= 1 || offset <= 0.0) return 0;
    if (offset >= totalExtent) return count - 1;
    var lo = 0;
    var hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_prefixSums[mid + 1] <= offset) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }
}

/// A varied-extent sliver backed by an exact [ExtentPrefixTable].
///
/// Unlike Flutter's [SliverVariedExtentList] (which extrapolates remaining
/// extents from the viewport's mean row height and scans O(N) on every layout),
/// [ExactExtentSliverList] reports an O(1) deterministic `scrollExtent` and
/// resolves visible row ranges in O(log N), eliminating closed-loop scrollbar
/// hunting oscillation on skewed content.
class ExactExtentSliverList extends SliverMultiBoxAdaptorWidget {
  ExactExtentSliverList({
    super.key,
    required this.table,
    required NullableIndexedWidgetBuilder itemBuilder,
    ChildIndexGetter? findChildIndexCallback,
    bool addAutomaticKeepAlives = true,
    bool addRepaintBoundaries = true,
    bool addSemanticIndexes = true,
    int semanticIndexOffset = 0,
  }) : super(
         delegate: SliverChildBuilderDelegate(
           itemBuilder,
           childCount: table.count,
           findChildIndexCallback: findChildIndexCallback,
           addAutomaticKeepAlives: addAutomaticKeepAlives,
           addRepaintBoundaries: addRepaintBoundaries,
           addSemanticIndexes: addSemanticIndexes,
           semanticIndexOffset: semanticIndexOffset,
         ),
       );

  final ExtentPrefixTable table;

  @override
  RenderExactExtentSliverList createRenderObject(BuildContext context) {
    return RenderExactExtentSliverList(
      childManager: context as SliverMultiBoxAdaptorElement,
      table: table,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderExactExtentSliverList renderObject,
  ) {
    renderObject.table = table;
  }
}

class RenderExactExtentSliverList extends RenderSliverFixedExtentBoxAdaptor {
  RenderExactExtentSliverList({
    required super.childManager,
    required ExtentPrefixTable table,
  }) : _table = table;

  ExtentPrefixTable _table;

  ExtentPrefixTable get table => _table;

  set table(ExtentPrefixTable value) {
    if (identical(_table, value)) return;
    _table = value;
    markNeedsLayout();
  }

  @override
  double? get itemExtent => null;

  @override
  ItemExtentBuilder get itemExtentBuilder => _extentFor;

  double? _extentFor(int index, SliverLayoutDimensions dimensions) {
    if (index < 0 || index >= _table.count) return null;
    return _table.extentOf(index);
  }

  @override
  double indexToLayoutOffset(double itemExtent, int index) =>
      _table.offsetOf(index);

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) {
    if (_table.count == 0 || scrollOffset <= 0.0) return 0;
    if (scrollOffset >= _table.totalExtent) return _table.count;
    return _table.indexForOffset(scrollOffset);
  }

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) {
    if (_table.count == 0 || scrollOffset <= 0.0) return 0;
    if (scrollOffset >= _table.totalExtent) return _table.count - 1;
    return _table.indexForOffset(scrollOffset);
  }

  @override
  double estimateMaxScrollOffset(
    SliverConstraints constraints, {
    int? firstIndex,
    int? lastIndex,
    double? leadingScrollOffset,
    double? trailingScrollOffset,
  }) => _table.totalExtent;

  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => _table.totalExtent;
}

double computeReadingAnchorY({
  required double pixels,
  required double minScrollExtent,
  required double maxScrollExtent,
  required double viewportDimension,
  required double topClearance,
  required double bottomClearance,
}) {
  final scrollable = maxScrollExtent - minScrollExtent;
  final fraction = scrollable > 0.0
      ? ((pixels - minScrollExtent) / scrollable).clamp(0.0, 1.0)
      : 0.0;
  final usableBottom = math.max(
    topClearance,
    viewportDimension - bottomClearance,
  );
  final anchorInViewport =
      topClearance + fraction * (usableBottom - topClearance);
  return pixels + anchorInViewport;
}

final class HysteresisSectionResolver {
  HysteresisSectionResolver({this.hysteresisPx = defaultHysteresisPx});

  static const double defaultHysteresisPx = 8.0;
  static const double _endpointEpsilon = 0.0001;

  final double hysteresisPx;
  int _activeIndex = -1;
  int _sectionCount = 0;

  void reset() {
    _activeIndex = -1;
    _sectionCount = 0;
  }

  int resolve({
    required double anchorY,
    required double fraction,
    required int sectionCount,
    required ({double startY, double endY}) Function(int index) boundsOf,
    required int Function(double y) rawIndexForY,
  }) {
    if (sectionCount <= 0) {
      reset();
      return -1;
    }
    if (sectionCount == 1) {
      _sectionCount = 1;
      _activeIndex = 0;
      return 0;
    }
    if (fraction <= _endpointEpsilon) {
      _sectionCount = sectionCount;
      _activeIndex = 0;
      return 0;
    }
    if (fraction >= 1.0 - _endpointEpsilon) {
      _sectionCount = sectionCount;
      _activeIndex = sectionCount - 1;
      return sectionCount - 1;
    }
    if (_sectionCount != sectionCount ||
        _activeIndex < 0 ||
        _activeIndex >= sectionCount) {
      _sectionCount = sectionCount;
      _activeIndex = rawIndexForY(anchorY).clamp(0, sectionCount - 1);
      return _activeIndex;
    }
    final bounds = boundsOf(_activeIndex);
    final span = math.max(0.0, bounds.endY - bounds.startY);
    final deadzone = math.min(hysteresisPx, span * 0.25);
    if (anchorY >= bounds.startY - deadzone &&
        anchorY < bounds.endY + deadzone) {
      return _activeIndex;
    }
    _activeIndex = rawIndexForY(anchorY).clamp(0, sectionCount - 1);
    return _activeIndex;
  }
}
