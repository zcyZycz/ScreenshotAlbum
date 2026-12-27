import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../bench/bench_probe.dart';
import '../domain/album_controller.dart';
import '../domain/shot.dart';
import '../domain/shot_catalog.dart';
import '../domain/shot_grid_model.dart';
import 'album_visual_tokens.dart';
import 'card_flow_backdrop.dart';
import 'card_flow_page.dart';
import 'gallery_transition.dart';
import 'glass_bar.dart';
import 'grid_flip_animator.dart';
import 'shot_grid_body.dart';
import 'viewer_page.dart';

typedef ShotActionBuilder = List<Widget> Function(
  BuildContext context,
  SelectableGridSession session,
  List<Shot> visibleShots,
);

final class SelectableGridSession {
  const SelectableGridSession({
    required this.selecting,
    required this.selectedNames,
    required this.acting,
    required this.selectAll,
    required this.exitSelection,
    required this.runExclusive,
  });

  final bool selecting;
  final Set<String> selectedNames;
  final bool acting;
  final void Function(List<Shot> visible) selectAll;
  final VoidCallback exitSelection;
  final Future<void> Function(Future<void> Function() task) runExclusive;
}

class SelectableShotGrid extends StatefulWidget {
  const SelectableShotGrid({
    super.key,
    required this.controller,
    required this.shotsOf,
    required this.layoutOf,
    required this.normalTitle,
    required this.trashMode,
    required this.nullStatusBuilder,
    required this.normalActionsBuilder,
    required this.selectionActionsBuilder,
    this.filterAppName,
    this.filterDateRange,
    this.headerListenable,
    this.headerBuilder,
  });

  final AlbumController controller;
  final List<Shot> Function(AlbumController controller) shotsOf;
  final GridLayoutData Function(AlbumController controller) layoutOf;
  final String normalTitle;
  final bool trashMode;
  final String? filterAppName;
  final DateRangeFilter? Function()? filterDateRange;
  final NullStatus Function(BuildContext context) nullStatusBuilder;
  final ShotActionBuilder normalActionsBuilder;
  final ShotActionBuilder selectionActionsBuilder;
  final Listenable? headerListenable;
  final Widget? Function(BuildContext context)? headerBuilder;

  @override
  State<SelectableShotGrid> createState() => _SelectableShotGridState();
}

class _SelectableShotGridState extends State<SelectableShotGrid>
    with RouteMotionHoldMixin<SelectableShotGrid> {
  final _scrollController = AlbumScrollController();
  final _selectionChanges = ValueNotifier<int>(0);
  final _controllerTicks = ValueNotifier<int>(0);
  final _transitionAnchor = GridTransitionAnchor();
  final _backdropController = CardFlowBackdropController();

  bool _selecting = false;
  bool _acting = false;
  int _viewerSessionSeq = 0;
  GalleryTransitionRoute<void>? _activeCardFlowRoute;
  GalleryTransitionRoute<void>? _activeTrashViewerRoute;
  final Set<String> _selected = <String>{};

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    BenchProbe.active?.onGridMounted(
      label: widget.normalTitle,
      totalCount: widget.shotsOf(widget.controller).length,
      context: context,
    );
  }

  @override
  void didUpdateWidget(SelectableShotGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
    if (_selecting) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _pruneSelection();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _backdropController.onBrightnessMaybeChanged(context);
  }

  @override
  void dispose() {
    _activeCardFlowRoute?.finishClosingImmediately();
    _activeCardFlowRoute = null;
    _activeTrashViewerRoute?.finishClosingImmediately();
    _activeTrashViewerRoute = null;
    widget.controller.removeListener(_onControllerChanged);
    _scrollController.dispose();
    _selectionChanges.dispose();
    _controllerTicks.dispose();
    _backdropController.dispose();
    _transitionAnchor.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (_backdropController.isOpen) {
      if (!mounted) return;
      _pruneSelection();
      _controllerTicks.value++;
      _backdropController.notifyLiveGridChanged(context);
      return;
    }
    updateWhenRouteSettled(() {
      if (!mounted) return;
      _pruneSelection();
      _controllerTicks.value++;
    });
  }

  void _bumpSelection() => _selectionChanges.value++;

  void _pruneSelection() {
    if (!_selecting) return;
    final available = {
      for (final s in widget.shotsOf(widget.controller)) s.name,
    };
    final beforeCount = _selected.length;
    _selected.removeWhere((name) => !available.contains(name));
    if (available.isEmpty) {
      _selecting = false;
      _selected.clear();
      _bumpSelection();
    } else if (_selected.length != beforeCount) {
      _bumpSelection();
    }
  }

  void _replaceSelection(Set<String> next, {bool ensureSelecting = false}) {
    var changed = false;
    if (ensureSelecting && !_selecting) {
      _selecting = true;
      changed = true;
    }
    if (_selected.length != next.length || !_selected.containsAll(next)) {
      _selected
        ..clear()
        ..addAll(next);
      changed = true;
    }
    if (changed) {
      _bumpSelection();
    }
  }

  void _exitSelection() {
    if (!_selecting) return;
    _selecting = false;
    _selected.clear();
    _bumpSelection();
  }

  void _toggleShot(Shot shot) {
    if (!_selected.remove(shot.name)) {
      _selected.add(shot.name);
    }
    _bumpSelection();
  }

  void _selectAllVisible(List<Shot> visible) {
    final allNames = {for (final s in visible) s.name};
    if (allNames.isNotEmpty && _selected.length >= allNames.length) {
      _selected.clear();
    } else {
      _selected
        ..clear()
        ..addAll(allNames);
    }
    _bumpSelection();
  }

  Future<void> _runExclusive(Future<void> Function() task) async {
    if (_acting) return;
    _acting = true;
    _bumpSelection();
    try {
      await task();
    } finally {
      if (mounted) {
        _acting = false;
        _bumpSelection();
      }
    }
  }

  void _setInteractiveHiddenTile(String? shotPath) {
    if (!mounted) return;
    if (shotPath != null) {
      _transitionAnchor.resolveTileRect(shotPath, ensureVisible: true);
    }
    _transitionAnchor.setHiddenTile(shotPath);
  }

  void _openTrashViewer(List<Shot> visible, int index) {
    if (visible.isEmpty || index < 0 || index >= visible.length) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final shot = visible[index];
    GalleryFlightSnapshot? reclaimed;
    final existing = _activeTrashViewerRoute;
    if (existing != null) {
      if (existing.isClosing) {
        if (existing.flightShot?.file.path == shot.file.path) {
          reclaimed = existing.claimClosingFlight();
        } else {
          existing.finishClosingImmediately();
        }
      } else {
        return;
      }
    }

    final viewerSession = ++_viewerSessionSeq;
    final sourceRect =
        reclaimed?.rect ??
        _transitionAnchor.resolveTileRect(
          shot.file.path,
          ensureVisible: false,
        );

    late final GalleryTransitionRoute<void> route;
    route = buildViewerTransitionRoute(
      controller: widget.controller,
      initialShots: visible,
      initialIndex: index,
      trashMode: true,
      appName: widget.filterAppName,
      dateFilter: widget.filterDateRange?.call(),
      beginRadius: AlbumVisualTokens.gridTileCornerRadius,
      initialOpenRadius: reclaimed?.radius,
      beginShadowStrength: 0.0,
      initialBackdropProgress: reclaimed?.backdropProgress ?? 0.0,
      initialSourceRect: sourceRect,
      targetChangeListenable: _scrollController,
      ownerRoute: ModalRoute.of(context),
      sourceRectResolver: _transitionAnchor.resolveTileRect,
      onUnderlyingHiddenChanged: (path) {
        if (viewerSession == _viewerSessionSeq) {
          _setInteractiveHiddenTile(path);
        }
      },
      onDisposed: () {
        if (identical(_activeTrashViewerRoute, route)) {
          _activeTrashViewerRoute = null;
        }
      },
    );
    _activeTrashViewerRoute = route;

    unawaited(Navigator.of(context).push<void>(route));
  }

  void _openCardFlow(List<Shot> visible, int index) {
    if (visible.isEmpty || index < 0 || index >= visible.length) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final shot = visible[index];
    GalleryFlightSnapshot? reclaimed;
    final existing = _activeCardFlowRoute;
    if (existing != null) {
      if (existing.isClosing) {
        if (existing.flightShot?.file.path == shot.file.path) {
          reclaimed = existing.claimClosingFlight();
        } else {
          existing.finishClosingImmediately();
        }
      } else {
        return;
      }
    } else if (_backdropController.isOpen) {
      return;
    }

    final flowController = CardFlowController();
    final sourceRect =
        reclaimed?.rect ??
        _transitionAnchor.resolveTileRect(
          shot.file.path,
          ensureVisible: false,
        );
    final sessionId = _backdropController.beginSession(context);

    late final GalleryTransitionRoute<void> route;
    route = GalleryTransitionRoute<void>(
      initialShot: shot,
      initialSourceRect: sourceRect,
      beginRadius: AlbumVisualTokens.gridTileCornerRadius,
      initialOpenRadius: reclaimed?.radius,
      endRadius: AlbumVisualTokens.cardCornerRadius,
      endRadiusResolver: (viewport, padding, s) =>
          CardFlowGeometry.cardCornerRadiusFor(
            CardFlowGeometry.computeCardRect(viewport, padding, s).size,
          ),
      beginShadowStrength: 0.0,
      initialOpenShadowStrength: reclaimed?.shadowStrength,
      endShadowStrength: 1.0,
      initialBackdropProgress: reclaimed?.backdropProgress ?? 0.0,
      targetChangeListenable: _scrollController,
      ownerRoute: ModalRoute.of(context),
      backdropWidgetBuilder: (ctx, progress) => buildCardFlowBackdrop(
        ctx,
        progress,
        controller: _backdropController,
      ),
      sourceRectResolver: _transitionAnchor.resolveTileRect,
      targetRectBuilder: CardFlowGeometry.computeCardRect,
      shuttleDecodeSizeBuilder: (targetSize, _, dpr) =>
          CardFlowGeometry.cardDecodeSize(targetSize, dpr),
      activeShotResolver: () => flowController.activeShot,
      onFlightChanged: (flying, hiddenPath) {
        if (!mounted) return;
        flowController.setHiddenCard(flying ? hiddenPath : null);
        _backdropController.onFlightChanged(flying);
      },
      onUnderlyingOcclusionChanged: (path) {
        if (!mounted) return;
        if (identical(_activeCardFlowRoute, route)) {
          _transitionAnchor.setHiddenTile(path);
        }
      },
      onRouteDismissed: () {
        if (identical(_activeCardFlowRoute, route)) {
          _activeCardFlowRoute = null;
          if (mounted) {
            _transitionAnchor.setHiddenTile(null);
          }
        }
        _backdropController.endSession(sessionId: sessionId);
      },
      onRouteDisposed: () {
        if (identical(_activeCardFlowRoute, route)) {
          _activeCardFlowRoute = null;
          if (mounted) {
            _transitionAnchor.setHiddenTile(null);
          }
        }
        _backdropController.endSession(sessionId: sessionId);
        flowController.dispose();
      },
      builder: (_) => CardFlowPage(
        controller: widget.controller,
        flowController: flowController,
        initialShots: visible,
        initialIndex: index,
        appName: widget.filterAppName,
        dateFilter: widget.filterDateRange?.call(),
        onActiveShotChanged: (activeShot) {
          if (mounted && identical(_activeCardFlowRoute, route)) {
            route.syncUnderlyingOcclusion(activeShot?.file.path);
          }
        },
        onInteractiveDismissFactor: (factor) {
          if (!mounted) return;
          _backdropController.setInteractiveDismissFactor(factor);
        },
        onInteractiveHiddenTile: _setInteractiveHiddenTile,
        onRequestInteractivePop: route.popInteractively,
        onClaimOpeningFlight: route.claimOpeningFlight,
        onOptimisticMutation: () {
          if (!mounted) return;
          _backdropController.notifyLiveGridChanged(context);
        },
      ),
    );
    _activeCardFlowRoute = route;

    unawaited(Navigator.of(context).push<void>(route));
    _backdropController.attachRouteAnimation(route.animation);
  }

  SelectableGridSession _session() => SelectableGridSession(
    selecting: _selecting,
    selectedNames: Set<String>.unmodifiable(_selected),
    acting: _acting,
    selectAll: _selectAllVisible,
    exitSelection: _exitSelection,
    runExclusive: _runExclusive,
  );

  @override
  Widget build(BuildContext context) {
    final merged = Listenable.merge([
      _controllerTicks,
      _selectionChanges,
      ?widget.headerListenable,
    ]);

    final scaffold = PrismScaffold(
      headerListenable: widget.headerListenable,
      headerBuilder: widget.headerBuilder,
      bar: buildAlbumScaffoldBar(
        listenable: merged,
        animateLeadingGlyph: true,
        actionsKeyOf: (_) => _selecting,
        leadingDataOf: (context) => _selecting
            ? IconButtonData(
                glyph: Glyphs.close,
                tooltip: '取消选择',
                onPressed: _acting ? null : _exitSelection,
              )
            : IconButtonData(
                glyph: Glyphs.backFor(defaultTargetPlatform),
                tooltip: '返回',
                onPressed: () => Navigator.of(context).maybePop(),
              ),
        titleOf: (_) =>
            _selecting ? '已选 ${_selected.length} 项' : widget.normalTitle,
        actionsOf: (context) {
          final visible = widget.shotsOf(widget.controller);
          final session = _session();
          return _selecting
              ? widget.selectionActionsBuilder(context, session, visible)
              : widget.normalActionsBuilder(context, session, visible);
        },
      ),
      body: ListenableBuilder(
        listenable: merged,
        builder: (context, _) {
          final visible = widget.shotsOf(widget.controller);
          final layout = widget.layoutOf(widget.controller);
          return NullStatusSwitcher(
            isLoading: false,
            isEmpty: layout.isEmpty,
            nullStatus: widget.nullStatusBuilder(context),
            child: ShotGridBody(
              layout: layout,
              shots: visible,
              scrollController: _scrollController,
              selecting: _selecting,
              selectedNames: _selected,
              transitionAnchor: _transitionAnchor,
              onTapShot: (shot, flatIndex) {
                if (_selecting) {
                  _toggleShot(shot);
                } else if (widget.trashMode) {
                  _openTrashViewer(visible, flatIndex);
                } else {
                  _openCardFlow(visible, flatIndex);
                }
              },
              onSelectionChanged: (next, {bool enterSelection = false}) {
                _replaceSelection(next, ensureSelecting: enterSelection);
              },
            ),
          );
        },
      ),
    );

    final hosted = CardFlowBackdropHost(
      controller: _backdropController,
      child: scaffold,
    );

    return ListenableBuilder(
      listenable: _selectionChanges,
      child: hosted,
      builder: (_, child) => PopScope(
        canPop: !_selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _selecting && !_acting) {
            _exitSelection();
          }
        },
        child: child!,
      ),
    );
  }
}
