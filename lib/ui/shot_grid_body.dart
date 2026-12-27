import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../bench/bench_probe.dart';
import '../domain/shot.dart';
import '../domain/shot_catalog.dart';
import '../domain/shot_grid_model.dart';
import '../domain/thumbnail_pipeline.dart';
import 'album_visual_tokens.dart';
import 'exact_extent_sliver.dart';
import 'gallery_transition.dart';
import 'grid_flip_animator.dart';
import 'motion_physics.dart';
import 'shot_image.dart';
import 'thumbnail_scope.dart';

class ShotGridBody extends StatefulWidget {
  const ShotGridBody({
    super.key,
    required this.layout,
    required this.shots,
    required this.scrollController,
    required this.selecting,
    required this.selectedNames,
    required this.onTapShot,
    required this.onSelectionChanged,
    this.transitionAnchor,
  });

  final GridLayoutData layout;
  final List<Shot> shots;
  final ScrollController scrollController;
  final bool selecting;
  final Set<String> selectedNames;
  final void Function(Shot shot, int flatIndex) onTapShot;
  final void Function(Set<String> selected, {bool enterSelection})
  onSelectionChanged;
  final GridTransitionAnchor? transitionAnchor;

  @override
  State<ShotGridBody> createState() => _ShotGridBodyState();
}

class _ShotGridBodyState extends State<ShotGridBody>
    with
        ArrivalCacheExtentMixin<ShotGridBody>,
        TickerProviderStateMixin<ShotGridBody> {
  final ValueNotifier<bool> _fastFling = ValueNotifier<bool>(false);
  double _lastPixels = 0;
  int _lastUs = 0;
  bool _scrollingDown = true;
  int _firstVisibleRow = 0;
  final Stopwatch _velClock = Stopwatch()..start();

  late final AnimationController _flipExitCtrl;
  late final AnimationController _flipMoveCtrl;
  late final CurvedAnimation _exitCurve;

  final Map<String, Offset> _flipDeltas = {};
  final Set<String> _enteringPaths = {};
  final List<FlipGhostTile> _exitingGhosts = [];
  final Map<String, double> _headerFlipDeltas = {};
  final Set<String> _enteringHeaderDays = {};
  final List<FlipGhostHeader> _exitingHeaderGhosts = [];
  final Map<String, String> _knownThumbPaths = {};
  double _footerFlipDeltaY = 0.0;
  int _flipRunId = 0;

  GridLayoutMetrics? _lastMetrics;
  GridLayoutData? _indexedLayout;
  GridLayoutMetrics? _indexedMetrics;
  GridExtentIndex _extentIndex = GridExtentIndex.empty;
  final HysteresisSectionResolver _sectionResolver =
      HysteresisSectionResolver();
  double _lastViewportHeight = 0;
  double _lastBottomSafe = 0;

  bool _dragSelecting = false;
  int _dragAnchorIndex = -1;
  int _dragLastIndex = -1;
  bool _dragTargetSelected = true;
  Set<String> _dragBaseSelection = const {};
  Offset _dragLocalPos = Offset.zero;
  double _autoScrollVelocity = 0.0;
  Ticker? _autoScrollTicker;
  Duration _lastAutoScrollElapsed = Duration.zero;

  bool get _hasFlipState =>
      _exitingGhosts.isNotEmpty ||
      _flipDeltas.isNotEmpty ||
      _enteringPaths.isNotEmpty ||
      _headerFlipDeltas.isNotEmpty ||
      _enteringHeaderDays.isNotEmpty ||
      _exitingHeaderGhosts.isNotEmpty ||
      _footerFlipDeltaY.abs() > 0.5;

  bool get _isFlipActive =>
      _hasFlipState &&
      (_flipMoveCtrl.isAnimating || _flipExitCtrl.isAnimating);

  @override
  void initState() {
    super.initState();
    _flipExitCtrl = AnimationController(
      vsync: this,
      duration: AlbumVisualTokens.flipExitDuration,
    );
    _flipMoveCtrl = AnimationController.unbounded(vsync: this, value: 1.0);
    _exitCurve = CurvedAnimation(
      parent: _flipExitCtrl,
      curve: Curves.easeOutCubic,
    );
    widget.transitionAnchor?.attach(_resolveTileRect);
  }

  @override
  void didUpdateWidget(ShotGridBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transitionAnchor != widget.transitionAnchor) {
      oldWidget.transitionAnchor?.detach(_resolveTileRect);
      widget.transitionAnchor?.attach(_resolveTileRect);
    }
    if (!identical(oldWidget.layout, widget.layout)) {
      _sectionResolver.reset();
      _prepareFlipTransition(oldWidget.layout, widget.layout);
    }
    if (oldWidget.selecting && !widget.selecting && _dragSelecting) {
      _endDragSelection();
    }
  }

  @override
  void dispose() {
    _stopAutoScroll();
    widget.transitionAnchor?.detach(_resolveTileRect);
    _exitCurve.dispose();
    _flipExitCtrl.dispose();
    _flipMoveCtrl.dispose();
    _fastFling.dispose();
    super.dispose();
  }

  void _clearFlipState() {
    _exitingGhosts.clear();
    _flipDeltas.clear();
    _enteringPaths.clear();
    _headerFlipDeltas.clear();
    _enteringHeaderDays.clear();
    _exitingHeaderGhosts.clear();
    _footerFlipDeltaY = 0.0;
  }

  void _recordKnownThumb(String shotPath, String thumbPath) {
    if (_knownThumbPaths.length > 600) {
      _knownThumbPaths.remove(_knownThumbPaths.keys.first);
    }
    _knownThumbPaths[shotPath] = thumbPath;
  }

  void _prepareFlipTransition(
    GridLayoutData oldLayout,
    GridLayoutData newLayout,
  ) {
    if (oldLayout.isEmpty || newLayout.isEmpty) {
      _flipRunId++;
      _flipExitCtrl.stop();
      _flipMoveCtrl.stop();
      _clearFlipState();
      return;
    }
    final metrics = _lastMetrics;
    if (metrics == null || !widget.scrollController.hasClients) return;

    final pos = widget.scrollController.position;
    final oldScroll = pos.pixels;
    final viewportH = _lastViewportHeight > 0 ? _lastViewportHeight : 800.0;
    final bottomPadding = _lastBottomSafe + GridLayoutMetrics.bottomExtra;
    final newTotalH = metrics.totalContentHeight(newLayout, bottomPadding);
    final maxNewScroll = math.max(0.0, newTotalH - viewportH);
    final newScroll = oldScroll.clamp(0.0, maxNewScroll);

    final prevMoveRemaining = _flipMoveCtrl.isAnimating
        ? (1.0 - _flipMoveCtrl.value)
        : 0.0;
    final hasCarry = prevMoveRemaining.abs() > 0.002;
    final prevTileCarry = hasCarry
        ? {
            for (final e in _flipDeltas.entries)
              e.key: e.value * prevMoveRemaining,
          }
        : const <String, Offset>{};
    final prevHeaderCarry = hasCarry
        ? {
            for (final e in _headerFlipDeltas.entries)
              e.key: e.value * prevMoveRemaining,
          }
        : const <String, double>{};
    final prevFooterCarry = hasCarry
        ? _footerFlipDeltaY * prevMoveRemaining
        : 0.0;

    const overscanUp = 360.0;
    final overscanDown = math.max(viewportH * 2.0, 1800.0);

    final oldTileRects = metrics.computeTileContentRects(
      oldLayout,
      minY: oldScroll - overscanUp,
      maxY: oldScroll + viewportH + overscanDown,
    );
    final newTileRects = metrics.computeTileContentRects(
      newLayout,
      minY: newScroll - overscanUp,
      maxY: newScroll + viewportH + overscanUp,
    );

    final oldHeaders = metrics.computeHeaderContentRects(
      oldLayout,
      minY: oldScroll - overscanUp,
      maxY: oldScroll + viewportH + overscanDown,
    );
    final newHeaders = metrics.computeHeaderContentRects(
      newLayout,
      minY: newScroll - overscanUp,
      maxY: newScroll + viewportH + overscanUp,
    );

    final survivingPaths = <String>{};
    final survivingDays = <String>{};
    for (final row in newLayout.rows) {
      switch (row) {
        case ShotGridRow():
          for (final s in row.shots) {
            survivingPaths.add(s.file.path);
          }
        case DayHeaderRow():
          survivingDays.add(row.day);
        case GridFooterRow():
          break;
      }
    }

    _flipRunId++;
    final runId = _flipRunId;
    _flipExitCtrl.stop();
    _flipMoveCtrl.stop();
    _clearFlipState();

    final isShrink = newLayout.totalCount < oldLayout.totalCount;
    final isGrowth = newLayout.totalCount > oldLayout.totalCount;
    final hiddenPath = widget.transitionAnchor?.hiddenTilePath.value;
    final pipeline = ThumbnailPipelineScope.maybeOf(context);

    for (final entry in newTileRects.entries) {
      final path = entry.key;
      final newViewportRect = entry.value.rect.translate(0, -newScroll);
      final oldInfo = oldTileRects[path];
      if (oldInfo != null) {
        final carry = prevTileCarry[path] ?? Offset.zero;
        final oldViewportRect = oldInfo.rect
            .translate(0, -oldScroll)
            .shift(carry);
        final delta = oldViewportRect.topLeft - newViewportRect.topLeft;
        if (delta.distance > 0.5) {
          _flipDeltas[path] = delta;
        }
      } else if (isShrink) {
        final slideInY = (viewportH - newViewportRect.top + 80.0).clamp(
          48.0,
          viewportH * 0.9,
        );
        _flipDeltas[path] = Offset(0, slideInY);
      } else if (isGrowth) {
        _enteringPaths.add(path);
      }
    }

    for (final entry in oldTileRects.entries) {
      final path = entry.key;
      if (survivingPaths.contains(path) || path == hiddenPath) continue;
      final carry = prevTileCarry[path] ?? Offset.zero;
      final oldViewportRect = entry.value.rect
          .translate(0, -oldScroll)
          .shift(carry);
      final wasVisible =
          oldViewportRect.bottom >= -40 &&
          oldViewportRect.top <= viewportH + 40;
      if (wasVisible) {
        final thumbPath =
            pipeline?.peekReadyPath(entry.value.shot) ?? _knownThumbPaths[path];
        _exitingGhosts.add(
          FlipGhostTile(
            shot: entry.value.shot,
            viewportRect: oldViewportRect,
            thumbPath: thumbPath,
          ),
        );
      }
    }

    for (final entry in newHeaders.entries) {
      final day = entry.key;
      final newViewportTop = entry.value.rect.top - newScroll;
      final oldInfo = oldHeaders[day];
      if (oldInfo != null) {
        final carryY = prevHeaderCarry[day] ?? 0.0;
        final oldViewportTop = oldInfo.rect.top - oldScroll + carryY;
        final oldPadTop = oldInfo.row.isFirst
            ? GridLayoutMetrics.firstHeaderTop
            : GridLayoutMetrics.nextHeaderTop;
        final newPadTop = entry.value.row.isFirst
            ? GridLayoutMetrics.firstHeaderTop
            : GridLayoutMetrics.nextHeaderTop;
        final deltaY =
            (oldViewportTop + oldPadTop) - (newViewportTop + newPadTop);
        if (deltaY.abs() > 0.5) {
          _headerFlipDeltas[day] = deltaY;
        }
      } else if (isShrink) {
        _headerFlipDeltas[day] = (viewportH - newViewportTop + 80.0).clamp(
          48.0,
          viewportH * 0.9,
        );
      } else if (isGrowth) {
        _enteringHeaderDays.add(day);
      }
    }

    for (final entry in oldHeaders.entries) {
      final day = entry.key;
      if (survivingDays.contains(day)) continue;
      final carryY = prevHeaderCarry[day] ?? 0.0;
      final oldViewportRect = entry.value.rect
          .translate(0, -oldScroll + carryY);
      final wasVisible =
          oldViewportRect.bottom >= -40 &&
          oldViewportRect.top <= viewportH + 40;
      if (wasVisible) {
        _exitingHeaderGhosts.add(
          FlipGhostHeader(row: entry.value.row, viewportRect: oldViewportRect),
        );
      }
    }

    final oldFooterTop = metrics.computeFooterContentTop(oldLayout);
    final newFooterTop = metrics.computeFooterContentTop(newLayout);
    if (oldFooterTop != null && newFooterTop != null) {
      final oldViewportTop = oldFooterTop - oldScroll + prevFooterCarry;
      final newViewportTop = newFooterTop - newScroll;
      final deltaY = oldViewportTop - newViewportTop;
      if (deltaY.abs() > 0.5 && newViewportTop <= viewportH + overscanUp) {
        _footerFlipDeltaY = deltaY;
      }
    }

    if (!_hasFlipState) return;

    if (_exitingGhosts.isNotEmpty || _exitingHeaderGhosts.isNotEmpty) {
      _flipExitCtrl.value = 0.0;
      unawaited(_flipExitCtrl.forward());
    }
    _flipMoveCtrl.value = 0.0;
    final moveSim = SpringSimulation(
      AlbumMotionPhysics.gridFlipMoveSpring,
      0.0,
      1.0,
      0.0,
      tolerance: AlbumMotionPhysics.settleTolerance,
      snapToEnd: true,
    );
    unawaited(
      _flipMoveCtrl.animateWith(moveSim).whenComplete(() {
        if (!mounted || runId != _flipRunId) return;
        if (_hasFlipState) {
          setState(_clearFlipState);
        }
      }),
    );
  }

  void _beginDragSelection(
    Offset localPos, {
    required bool enterIfIdle,
  }) {
    final metrics = _lastMetrics;
    if (metrics == null ||
        widget.shots.isEmpty ||
        !widget.scrollController.hasClients) {
      return;
    }
    final scrollPx = widget.scrollController.position.pixels;
    final hitIndex = metrics.hitTestFlatIndex(
      widget.layout,
      localPos.dx,
      localPos.dy + scrollPx,
      snapAcrossGaps: !enterIfIdle,
    );
    if (hitIndex == null || hitIndex < 0 || hitIndex >= widget.shots.length) {
      return;
    }
    final anchorShot = widget.shots[hitIndex];
    final alreadySelected =
        widget.selecting && widget.selectedNames.contains(anchorShot.name);

    _dragSelecting = true;
    _dragAnchorIndex = hitIndex;
    _dragLastIndex = hitIndex;
    _dragLocalPos = localPos;
    _dragTargetSelected = !alreadySelected;
    _dragBaseSelection = widget.selecting
        ? Set<String>.of(widget.selectedNames)
        : <String>{};

    if (!widget.selecting && enterIfIdle) {
      HapticFeedback.mediumImpact();
    } else {
      HapticFeedback.selectionClick();
    }
    _applyDragRange(hitIndex, enterSelection: !widget.selecting && enterIfIdle);
  }

  void _updateDragSelection(Offset localPos) {
    if (!_dragSelecting) return;
    _dragLocalPos = localPos;
    _updateAutoScrollVelocity(localPos.dy);
    _hitTestAndApplyDrag(localPos);
  }

  void _hitTestAndApplyDrag(Offset localPos) {
    final metrics = _lastMetrics;
    if (metrics == null ||
        widget.shots.isEmpty ||
        !widget.scrollController.hasClients) {
      return;
    }
    final scrollPx = widget.scrollController.position.pixels;
    final currentIndex = metrics.hitTestFlatIndex(
      widget.layout,
      localPos.dx,
      localPos.dy + scrollPx,
      snapAcrossGaps: true,
    );
    if (currentIndex == null ||
        currentIndex < 0 ||
        currentIndex >= widget.shots.length) {
      return;
    }
    if (currentIndex != _dragLastIndex) {
      _dragLastIndex = currentIndex;
      HapticFeedback.selectionClick();
      _applyDragRange(currentIndex, enterSelection: false);
    }
  }

  void _applyDragRange(int currentIndex, {required bool enterSelection}) {
    if (_dragAnchorIndex < 0 || widget.shots.isEmpty) return;
    final lo = math
        .min(_dragAnchorIndex, currentIndex)
        .clamp(0, widget.shots.length - 1);
    final hi = math
        .max(_dragAnchorIndex, currentIndex)
        .clamp(0, widget.shots.length - 1);
    final next = Set<String>.of(_dragBaseSelection);
    for (var i = lo; i <= hi; i++) {
      final name = widget.shots[i].name;
      if (_dragTargetSelected) {
        next.add(name);
      } else {
        next.remove(name);
      }
    }
    widget.onSelectionChanged(next, enterSelection: enterSelection);
  }

  void _updateAutoScrollVelocity(double localY) {
    final metrics = _lastMetrics;
    if (metrics == null || _lastViewportHeight <= 0) {
      _stopAutoScroll();
      return;
    }
    const maxSpeed = 760.0;
    final topZoneBottom = metrics.topPadding + 72.0;
    final bottomZoneTop = _lastViewportHeight - _lastBottomSafe - 84.0;
    if (localY < topZoneBottom) {
      final ratio = ((topZoneBottom - localY) / 72.0).clamp(0.0, 1.0);
      _autoScrollVelocity = -maxSpeed * ratio;
      _ensureAutoScrollTicker();
    } else if (localY > bottomZoneTop) {
      final ratio = ((localY - bottomZoneTop) / 84.0).clamp(0.0, 1.0);
      _autoScrollVelocity = maxSpeed * ratio;
      _ensureAutoScrollTicker();
    } else {
      _stopAutoScroll();
    }
  }

  void _ensureAutoScrollTicker() {
    if (_autoScrollTicker != null) return;
    _lastAutoScrollElapsed = Duration.zero;
    _autoScrollTicker = createTicker(_onAutoScrollTick)..start();
  }

  void _onAutoScrollTick(Duration elapsed) {
    if (!_dragSelecting ||
        !widget.scrollController.hasClients ||
        _autoScrollVelocity.abs() < 1.0) {
      _stopAutoScroll();
      return;
    }
    final dt = _lastAutoScrollElapsed == Duration.zero
        ? 0.016
        : ((elapsed - _lastAutoScrollElapsed).inMicroseconds / 1000000.0)
              .clamp(0.001, 0.05);
    _lastAutoScrollElapsed = elapsed;

    final pos = widget.scrollController.position;
    final target = (pos.pixels + _autoScrollVelocity * dt).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((target - pos.pixels).abs() > 0.25) {
      widget.scrollController.jumpTo(target);
      _hitTestAndApplyDrag(_dragLocalPos);
    }
  }

  void _stopAutoScroll() {
    _autoScrollVelocity = 0.0;
    _autoScrollTicker?.stop();
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
    _lastAutoScrollElapsed = Duration.zero;
  }

  void _endDragSelection() {
    _dragSelecting = false;
    _dragAnchorIndex = -1;
    _dragLastIndex = -1;
    _dragBaseSelection = const {};
    _stopAutoScroll();
  }

  Rect? _resolveTileRect(String filePath, {bool ensureVisible = false}) {
    final renderObj = context.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize) return null;
    final metrics = _buildCurrentMetrics(renderObj.size.width);

    final contentRect = metrics.findTileContentRect(widget.layout, filePath);
    if (contentRect == null) return null;

    double scrollOffset = 0.0;
    if (widget.scrollController.hasClients) {
      final pos = widget.scrollController.position;
      scrollOffset = pos.pixels;
      if (ensureVisible) {
        final bottomSafe = _lastBottomSafe > 0
            ? _lastBottomSafe
            : MediaQuery.paddingOf(context).bottom;
        final expectedMaxExtent = math.max(
          0.0,
          metrics.totalContentHeight(
                widget.layout,
                bottomSafe + GridLayoutMetrics.bottomExtra,
              ) -
              renderObj.size.height,
        );
        final target = computeScrollTargetForRect(
          contentRect: contentRect,
          currentOffset: scrollOffset,
          viewportHeight: renderObj.size.height,
          maxScrollExtent: expectedMaxExtent,
          topBarOverlap: metrics.topPadding,
          bottomSafe: bottomSafe,
        );
        if ((target - scrollOffset).abs() > 0.5) {
          if (target <= pos.maxScrollExtent || pos is! AlbumScrollPosition) {
            widget.scrollController.jumpTo(target);
          } else {
            pos.forceJumpTo(target);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || !widget.scrollController.hasClients) return;
              final nextPos = widget.scrollController.position;
              final clamped = target.clamp(0.0, nextPos.maxScrollExtent);
              if ((nextPos.pixels - clamped).abs() > 0.5) {
                widget.scrollController.jumpTo(clamped);
              }
            });
          }
          scrollOffset = target;
        }
      }
    }

    final localRect = contentRect.translate(0, -scrollOffset);
    final topLeft = renderObj.localToGlobal(localRect.topLeft);
    return topLeft & localRect.size;
  }

  GridLayoutMetrics _buildCurrentMetrics(double width) {
    final insets = context.listInsets;
    final measure = MeasureScope.of(context);
    final headerTextHeight = math.max(
      measure.textHeight(AppTextStyle.headline),
      measure.textHeight(AppTextStyle.footnote),
    );
    final footerTextHeight = measure.textHeight(AppTextStyle.footnote);
    final gridWidth = math.max(0.0, width - insets.margin * 2);
    final tileWidth = math.max(
      1.0,
      (gridWidth - GridLayoutMetrics.tileGap * 2) / 3.0,
    );
    final tileHeight = tileWidth / GridLayoutMetrics.tileAspectRatio;
    return GridLayoutMetrics(
      gridWidth: gridWidth,
      margin: insets.margin,
      topPadding: context.contentTopPadding,
      tileWidth: tileWidth,
      tileHeight: tileHeight,
      headerTextHeight: headerTextHeight,
      footerTextHeight: footerTextHeight,
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification) {
      final nowUs = _velClock.elapsedMicroseconds;
      final dtUs = nowUs - _lastUs;
      final pixels = notification.metrics.pixels;
      if (dtUs > 1000 && _lastUs > 0) {
        final dp = pixels - _lastPixels;
        if (dp.abs() > 0.5) {
          _scrollingDown = dp > 0;
        }
        final velocity = dp.abs() * 1000000.0 / dtUs;
        if (velocity > 2600 && !_fastFling.value) {
          _fastFling.value = true;
        } else if (velocity < 900 && _fastFling.value) {
          _fastFling.value = false;
        }
      }
      _lastPixels = pixels;
      _lastUs = nowUs;
    } else if (notification is ScrollEndNotification) {
      if (_fastFling.value) {
        _fastFling.value = false;
      }
      _lastUs = 0;
      _prefetchAhead();
    }
    return false;
  }

  void _prefetchAhead() {
    final pipeline = ThumbnailPipelineScope.maybeOf(context);
    if (pipeline == null) return;
    final rows = widget.layout.rows;
    if (rows.isEmpty) return;
    final start = _scrollingDown
        ? _firstVisibleRow
        : math.max(0, _firstVisibleRow - 18);
    final end = _scrollingDown
        ? math.min(rows.length, _firstVisibleRow + 18)
        : _firstVisibleRow;
    for (var r = start; r < end; r++) {
      final row = rows[r];
      if (row is! ShotGridRow) continue;
      for (final shot in row.shots) {
        if (pipeline.peekReadyPath(shot) == null) {
          unawaited(pipeline.acquire(shot, priority: 4));
        }
      }
    }
  }

  Widget _buildDayHeaderContent(BuildContext context, DayHeaderRow row) {
    final colorScheme = context.colorScheme;
    return Padding(
      padding: EdgeInsets.only(
        top: row.isFirst
            ? GridLayoutMetrics.firstHeaderTop
            : GridLayoutMetrics.nextHeaderTop,
        bottom: GridLayoutMetrics.headerBottom,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            row.label,
            style: AppTextStyle.headline
                .of(context)
                .copyWith(color: colorScheme.onSurface),
          ),
          Text(
            '${row.count} 张',
            style: AppTextStyle.footnote
                .of(context)
                .copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildDayHeaderWithFlip(BuildContext context, DayHeaderRow row) {
    final content = _buildDayHeaderContent(context, row);
    final deltaY = _headerFlipDeltas[row.day];
    final entering = _enteringHeaderDays.contains(row.day);
    if ((deltaY == null && !entering) || !_isFlipActive) {
      return content;
    }
    return AnimatedBuilder(
      animation: _flipMoveCtrl,
      child: content,
      builder: (_, child) {
        Widget current = child!;
        final progress = _flipMoveCtrl.value;
        if (entering) {
          current = Opacity(
            opacity: progress.clamp(0.0, 1.0),
            child: current,
          );
        }
        if (deltaY != null) {
          final dy = deltaY * (1.0 - progress);
          current = Transform.translate(offset: Offset(0, dy), child: current);
        }
        return current;
      },
    );
  }

  Widget _buildFooterWithFlip(BuildContext context, GridFooterRow row) {
    final colorScheme = context.colorScheme;
    final content = Padding(
      padding: const EdgeInsets.only(top: GridLayoutMetrics.footerTop),
      child: Center(
        child: Text(
          '共 ${row.totalCount} 张',
          style: AppTextStyle.footnote
              .of(context)
              .copyWith(color: colorScheme.onSurfaceVariant),
        ),
      ),
    );
    if (_footerFlipDeltaY.abs() <= 0.5 || !_isFlipActive) {
      return content;
    }
    return AnimatedBuilder(
      animation: _flipMoveCtrl,
      child: content,
      builder: (_, child) {
        final dy = _footerFlipDeltaY * (1.0 - _flipMoveCtrl.value);
        return Transform.translate(offset: Offset(0, dy), child: child);
      },
    );
  }

  GridExtentIndex _ensureExtentIndex(
    GridLayoutData layout,
    GridLayoutMetrics metrics,
  ) {
    if (identical(_indexedLayout, layout) && _indexedMetrics == metrics) {
      return _extentIndex;
    }
    _indexedLayout = layout;
    _indexedMetrics = metrics;
    _extentIndex = metrics.buildExtentIndex(layout);
    _sectionResolver.reset();
    return _extentIndex;
  }

  String _resolveScrollbarHint(
    double fraction,
    GridExtentIndex extentIndex,
    double viewportHeight,
    double topPad,
    double bottomSafe,
  ) {
    final sections = extentIndex.daySections;
    if (sections.isEmpty) return '';

    final totalH =
        topPad +
        extentIndex.table.totalExtent +
        bottomSafe +
        GridLayoutMetrics.bottomExtra;
    final exactMaxExtent = math.max(0.0, totalH - viewportHeight);
    final double pixels;
    final double resolvedFraction;
    if (widget.scrollController.hasClients) {
      final pos = widget.scrollController.position;
      pixels = pos.pixels.clamp(0.0, exactMaxExtent);
      resolvedFraction = exactMaxExtent > 0.0
          ? (pixels / exactMaxExtent).clamp(0.0, 1.0)
          : fraction.clamp(0.0, 1.0);
    } else {
      resolvedFraction = fraction.clamp(0.0, 1.0);
      pixels = resolvedFraction * exactMaxExtent;
    }
    final anchorY = computeReadingAnchorY(
      pixels: pixels,
      minScrollExtent: 0.0,
      maxScrollExtent: exactMaxExtent,
      viewportDimension: viewportHeight,
      topClearance: topPad,
      bottomClearance: bottomSafe,
    );

    final idx = _sectionResolver.resolve(
      anchorY: anchorY,
      fraction: resolvedFraction,
      sectionCount: sections.length,
      boundsOf: (i) => (startY: sections[i].startY, endY: sections[i].endY),
      rawIndexForY: extentIndex.dayIndexForContentY,
    );
    return ShotCatalog.formatScrollbarDateLabel(sections[idx].day);
  }

  @override
  Widget build(BuildContext context) {
    final insets = context.listInsets;
    final layout = widget.layout;
    final rows = layout.rows;
    final topPad = context.contentTopPadding;
    final bottomSafe = context.bottomInset;
    _lastBottomSafe = bottomSafe;

    final scrollWidget = LayoutBuilder(
      builder: (context, constraints) {
        final viewportH = constraints.maxHeight;
        _lastViewportHeight = viewportH;
        final activeMetrics = _buildCurrentMetrics(constraints.maxWidth);
        if (constraints.maxWidth > 0) {
          _lastMetrics = activeMetrics;
        }
        final extentIndex = _ensureExtentIndex(layout, activeMetrics);

        return FloatingScrollbar(
          controller: widget.scrollController,
          hintBuilder: (fraction) => _resolveScrollbarHint(
            fraction,
            extentIndex,
            viewportH,
            topPad,
            bottomSafe,
          ),
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScrollNotification,
            child: Listener(
              onPointerCancel: (_) {
                if (_dragSelecting) _endDragSelection();
              },
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                dragStartBehavior: DragStartBehavior.down,
                onLongPressStart: (details) => _beginDragSelection(
                  details.localPosition,
                  enterIfIdle: true,
                ),
                onLongPressMoveUpdate: (details) =>
                    _updateDragSelection(details.localPosition),
                onLongPressEnd: (_) => _endDragSelection(),
                onLongPressCancel: _endDragSelection,
                onHorizontalDragStart: widget.selecting
                    ? (details) => _beginDragSelection(
                        details.localPosition,
                        enterIfIdle: false,
                      )
                    : null,
                onHorizontalDragUpdate: widget.selecting
                    ? (details) => _updateDragSelection(details.localPosition)
                    : null,
                onHorizontalDragEnd: widget.selecting
                    ? (_) => _endDragSelection()
                    : null,
                onHorizontalDragCancel: widget.selecting
                    ? _endDragSelection
                    : null,
                child: CustomScrollView(
                  controller: widget.scrollController,
                  scrollCacheExtent: arrivalCacheExtent,
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.only(
                        top: topPad,
                        left: insets.margin,
                        right: insets.margin,
                        bottom: bottomSafe + GridLayoutMetrics.bottomExtra,
                      ),
                      sliver: ExactExtentSliverList(
                        table: extentIndex.table,
                        addAutomaticKeepAlives: false,
                        addRepaintBoundaries: true,
                        itemBuilder: (context, index) {
                          if ((index - _firstVisibleRow).abs() > 4) {
                            _firstVisibleRow = index;
                          }
                          final row = rows[index];
                          return switch (row) {
                            DayHeaderRow() => _buildDayHeaderWithFlip(
                              context,
                              row,
                            ),
                            ShotGridRow() => Padding(
                              padding: const EdgeInsets.only(
                                bottom: GridLayoutMetrics.tileGap,
                              ),
                              child: Row(
                                children: [
                                  for (var col = 0; col < 3; col++) ...[
                                    if (col > 0)
                                      const SizedBox(
                                        width: GridLayoutMetrics.tileGap,
                                      ),
                                    Expanded(
                                      child: col < row.shots.length
                                          ? _buildTileWithFlip(
                                              row.shots[col],
                                              row.startIndex + col,
                                            )
                                          : const SizedBox.shrink(),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            GridFooterRow() => _buildFooterWithFlip(
                              context,
                              row,
                            ),
                          };
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );

    final hasExiting =
        (_exitingGhosts.isNotEmpty || _exitingHeaderGhosts.isNotEmpty) &&
        _flipExitCtrl.isAnimating;

    return Stack(
      fit: StackFit.expand,
      children: [
        scrollWidget,
        if (hasExiting)
          IgnorePointer(
            child: AnimatedBuilder(
              animation: _exitCurve,
              builder: (context, _) {
                final t = _exitCurve.value;
                final opacity = (1.0 - t).clamp(0.0, 1.0);
                final tileScale = 1.0 - 0.45 * t;
                final headerScaleY = 1.0 - 0.30 * t;
                return Stack(
                  children: [
                    for (final ghostHeader in _exitingHeaderGhosts)
                      Positioned.fromRect(
                        rect: ghostHeader.viewportRect,
                        child: Opacity(
                          opacity: opacity,
                          child: Transform(
                            alignment: Alignment.topCenter,
                            transform: Matrix4.diagonal3Values(
                              1.0,
                              headerScaleY,
                              1.0,
                            ),
                            child: _buildDayHeaderContent(
                              context,
                              ghostHeader.row,
                            ),
                          ),
                        ),
                      ),
                    for (final ghost in _exitingGhosts)
                      Positioned.fromRect(
                        rect: ghost.viewportRect,
                        child: Opacity(
                          opacity: opacity,
                          child: Transform.scale(
                            scale: tileScale,
                            child: _StaticGhostTile(
                              shot: ghost.shot,
                              thumbPath: ghost.thumbPath,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _buildTileWithFlip(Shot shot, int flatIndex) {
    final path = shot.file.path;
    final tile = _ShotTile(
      key: ValueKey(path),
      shot: shot,
      selecting: widget.selecting,
      selected: widget.selectedNames.contains(shot.name),
      fastFling: _fastFling,
      hiddenNotifier: widget.transitionAnchor?.hiddenTilePath,
      onThumbReady: _recordKnownThumb,
      onTap: () => widget.onTapShot(shot, flatIndex),
    );
    final delta = _flipDeltas[path];
    final entering = _enteringPaths.contains(path);
    if ((delta == null && !entering) || !_isFlipActive) {
      return tile;
    }
    return AnimatedBuilder(
      animation: _flipMoveCtrl,
      child: tile,
      builder: (_, child) {
        Widget current = child!;
        final progress = _flipMoveCtrl.value;
        if (entering) {
          final et = progress.clamp(0.0, 1.0);
          final scale = 0.72 + 0.28 * et;
          current = Opacity(
            opacity: et,
            child: Transform.scale(scale: scale, child: current),
          );
        }
        if (delta != null) {
          final offset = delta * (1.0 - progress);
          current = Transform.translate(offset: offset, child: current);
        }
        return current;
      },
    );
  }
}

class _StaticGhostTile extends StatelessWidget {
  const _StaticGhostTile({required this.shot, this.thumbPath});

  final Shot shot;
  final String? thumbPath;

  @override
  Widget build(BuildContext context) {
    final resolvedThumb =
        thumbPath ?? ThumbnailPipelineScope.maybeOf(context)?.peekReadyPath(shot);
    final ImageProvider provider = resolvedThumb != null
        ? FileImage(File(resolvedThumb))
        : ShotImageProviders.gridFallback(shot.file);
    return ClipRSuperellipse(
      borderRadius: BorderRadius.circular(
        AlbumVisualTokens.gridTileCornerRadius,
      ),
      child: ColoredBox(
        color: context.colorScheme.surfaceContainerHigh,
        child: Image(
          image: provider,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.low,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );
  }
}

class _ShotTile extends StatefulWidget {
  const _ShotTile({
    super.key,
    required this.shot,
    required this.selecting,
    required this.selected,
    required this.onTap,
    this.fastFling,
    this.hiddenNotifier,
    this.onThumbReady,
  });

  final Shot shot;
  final bool selecting;
  final bool selected;
  final VoidCallback onTap;
  final ValueListenable<bool>? fastFling;
  final ValueListenable<String?>? hiddenNotifier;
  final void Function(String shotPath, String thumbPath)? onThumbReady;

  @override
  State<_ShotTile> createState() => _ShotTileState();
}

class _ShotTileState extends State<_ShotTile> {
  String? _thumbPath;
  bool _fallbackDirect = false;
  bool _pendingAcquire = false;
  bool _syncReady = false;
  ThumbnailPipeline? _pipeline;
  String _requestedSrcPath = '';
  String _requestedKey = '';

  @override
  void initState() {
    super.initState();
    final probe = BenchProbe.active;
    if (probe != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          probe.registerViewportTile(widget.shot.file.path, context);
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncThumbnail();
  }

  @override
  void didUpdateWidget(_ShotTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shot != widget.shot ||
        oldWidget.fastFling != widget.fastFling) {
      if (oldWidget.fastFling != widget.fastFling) {
        oldWidget.fastFling?.removeListener(_onFlingChanged);
      }
      final nextKey = ThumbnailPipeline.keyFor(widget.shot);
      if (_pendingAcquire &&
          _requestedKey != nextKey &&
          _requestedSrcPath.isNotEmpty) {
        _pipeline?.cancelPending([_requestedSrcPath]);
        _pendingAcquire = false;
      }
      _thumbPath = null;
      _fallbackDirect = false;
      _syncReady = false;
      _syncThumbnail();
    }
  }

  @override
  void dispose() {
    widget.fastFling?.removeListener(_onFlingChanged);
    if (_pendingAcquire && _requestedSrcPath.isNotEmpty) {
      _pipeline?.cancelPending([_requestedSrcPath]);
    }
    super.dispose();
  }

  void _onFlingChanged() {
    if (mounted && widget.fastFling?.value == false && _thumbPath == null) {
      _syncThumbnail(notify: true);
    }
  }

  void _syncThumbnail({bool notify = false}) {
    final pipeline = _pipeline = ThumbnailPipelineScope.maybeOf(context);
    if (pipeline == null) {
      _fallbackDirect = true;
      _syncReady = false;
      if (notify && mounted) setState(() {});
      return;
    }

    final ready = pipeline.peekReadyPath(widget.shot);
    if (ready != null) {
      _thumbPath = ready;
      widget.onThumbReady?.call(widget.shot.file.path, ready);
      _pendingAcquire = false;
      _syncReady = true;
      if (notify && mounted) setState(() {});
      return;
    }

    if (widget.fastFling?.value == true) {
      widget.fastFling?.removeListener(_onFlingChanged);
      widget.fastFling?.addListener(_onFlingChanged);
      return;
    }

    final targetShot = widget.shot;
    final targetKey = ThumbnailPipeline.keyFor(targetShot);
    if (_pendingAcquire && _requestedKey == targetKey) {
      return;
    }
    _requestedSrcPath = targetShot.file.path;
    _requestedKey = targetKey;
    _pendingAcquire = true;
    _syncReady = false;
    unawaited(
      pipeline.acquire(targetShot, priority: 10).then((resolved) {
        if (!mounted ||
            ThumbnailPipeline.keyFor(widget.shot) != targetKey) {
          return;
        }
        setState(() {
          _pendingAcquire = false;
          _syncReady = false;
          if (resolved != null && resolved.isNotEmpty) {
            _thumbPath = resolved;
            widget.onThumbReady?.call(widget.shot.file.path, resolved);
          } else {
            _fallbackDirect = true;
          }
        });
      }),
    );
  }

  Widget _buildImageContent(ColorScheme colorScheme) {
    final thumbPath = _thumbPath;
    final ImageProvider provider;
    if (thumbPath != null) {
      provider = FileImage(File(thumbPath));
    } else if (_fallbackDirect) {
      provider = ShotImageProviders.gridFallback(widget.shot.file);
    } else {
      return const SizedBox.expand();
    }

    final probe = BenchProbe.active;
    final img = Image(
      image: provider,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.low,
      gaplessPlayback: true,
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        probe?.markTileFramePainted(widget.shot.file.path, frame);
        if (wasSynchronouslyLoaded || _syncReady) {
          return child;
        }
        return AnimatedOpacity(
          opacity: frame == null ? 0.0 : 1.0,
          duration: context.motionDuration(const Duration(milliseconds: 120)),
          curve: Curves.easeOut,
          child: child,
        );
      },
      errorBuilder: (_, _, _) => Center(
        child: GlyphIcon(
          Glyphs.close,
          size: 20,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
    if (probe == null) return img;
    return BenchTileTracker(
      tileKey: widget.shot.file.path,
      provider: provider,
      child: img,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final content = _buildImageContent(colorScheme);

    final inner = Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: colorScheme.surfaceContainerHigh),
        AnimatedScale(
          scale: (widget.selecting && widget.selected) ? 0.94 : 1.0,
          duration: context.motionDuration(const Duration(milliseconds: 140)),
          curve: Curves.easeOutCubic,
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(
              AlbumVisualTokens.gridTileCornerRadius,
            ),
            child: content,
          ),
        ),
        if (widget.selecting && widget.selected)
          const Positioned.fill(
            child: ColoredBox(color: Color(0x45000000)),
          ),
        if (widget.selecting)
          Positioned(
            top: 6,
            right: 6,
            child: widget.selected
                ? const SelectionBadge(size: 22)
                : Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: const Color(0x33000000),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFFFFFFFF),
                        width: 1.6,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x47000000),
                          blurRadius: 3,
                        ),
                      ],
                    ),
                  ),
          ),
      ],
    );

    final child = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(
          AlbumVisualTokens.gridTileCornerRadius,
        ),
        child: inner,
      ),
    );

    return HiddenPathVisibility(
      hiddenPathListenable: widget.hiddenNotifier,
      shotPath: widget.shot.file.path,
      child: child,
    );
  }
}
