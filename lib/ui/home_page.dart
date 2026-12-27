import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/album_controller.dart';
import '../domain/app_icon_pipeline.dart';
import '../domain/app_search.dart';
import '../domain/app_sort.dart';
import '../domain/shot_catalog.dart';
import 'album_glyphs.dart';
import 'album_visual_tokens.dart';
import 'app_icon_scope.dart';
import 'exact_extent_sliver.dart';
import 'glass_bar.dart';
import 'grid_page.dart';
import 'home_search_bar.dart';
import 'trash_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.controller});

  final AlbumController controller;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _scrollController = ScrollController();
  final _searchController = HomeSearchController();
  final _appsSliverKey = GlobalKey();
  final _sectionResolver = HysteresisSectionResolver();
  late Listenable _bodyListenable;

  int _cachedRevision = -1;
  AppSortOrder? _cachedSortOrder;
  int _cachedRefYear = -1;
  int _cachedAppCount = -1;
  bool _wasFiltering = false;
  double _lastAppRowExtent = -1.0;
  List<({String label, int startIndex, int endIndex})> _appSections = const [];

  @override
  void initState() {
    super.initState();
    _bodyListenable = Listenable.merge([widget.controller, _searchController]);
  }

  @override
  void didUpdateWidget(HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _bodyListenable = Listenable.merge([widget.controller, _searchController]);
      _cachedRevision = -1;
      _sectionResolver.reset();
    }
  }

  double _computeAppRowExtent(BuildContext context) {
    final measure = MeasureScope.of(context);
    final textScale = ListTextScope.of(context);
    return math.max(
      math.max(
        listRowExtent(titleHeight: measure.listTitleHeight(textScale)),
        Card.tapTargetOf(context).height,
      ),
      AlbumVisualTokens.appIconSize,
    );
  }

  double _readAppsPrecedingExtent(double fallback) {
    final renderObj = _appsSliverKey.currentContext?.findRenderObject();
    if (renderObj is RenderSliver && renderObj.geometry != null) {
      final preceding = renderObj.constraints.precedingScrollExtent;
      if (preceding.isFinite && preceding >= 0.0) {
        return preceding;
      }
    }
    return fallback;
  }

  List<({String label, int startIndex, int endIndex})> _ensureAppSections(
    AlbumController controller,
    List<String> apps,
    int refYear,
  ) {
    if (_cachedRevision == controller.revision &&
        _cachedSortOrder == controller.sortOrder &&
        _cachedRefYear == refYear &&
        _cachedAppCount == apps.length) {
      return _appSections;
    }
    _cachedRevision = controller.revision;
    _cachedSortOrder = controller.sortOrder;
    _cachedRefYear = refYear;
    _cachedAppCount = apps.length;
    _sectionResolver.reset();

    if (apps.isEmpty) {
      _appSections = const [];
      return _appSections;
    }

    final sortOrder = controller.sortOrder;
    final sections = <({String label, int startIndex, int endIndex})>[];
    String? currentLabel;
    var currentStart = 0;

    for (var i = 0; i < apps.length; i++) {
      final app = apps[i];
      String label;
      if (sortOrder == AppSortOrder.name) {
        label = controller.collationKeyForApp(app).sectionBucket;
      } else {
        label = ShotCatalog.formatScrollbarDateFromEpochMs(
          controller.latestModifiedMsForApp(app),
          referenceYear: refYear,
        );
        if (label.isEmpty) {
          final shots = controller.shotsForApp(app);
          if (shots.isNotEmpty) {
            label = ShotCatalog.formatScrollbarDateLabel(
              shots.first.day,
              referenceYear: refYear,
            );
          }
        }
      }
      if (currentLabel == null) {
        currentLabel = label;
        currentStart = i;
      } else if (label != currentLabel) {
        sections.add((
          label: currentLabel,
          startIndex: currentStart,
          endIndex: i,
        ));
        currentLabel = label;
        currentStart = i;
      }
    }
    if (currentLabel != null) {
      sections.add((
        label: currentLabel,
        startIndex: currentStart,
        endIndex: apps.length,
      ));
    }
    _appSections = List.unmodifiable(sections);
    return _appSections;
  }

  int _sectionIndexForItem(
    List<({String label, int startIndex, int endIndex})> sections,
    int itemIndex,
  ) {
    if (sections.length <= 1 || itemIndex <= 0) return 0;
    if (itemIndex >= sections.last.startIndex) return sections.length - 1;
    var lo = 0;
    var hi = sections.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (sections[mid].endIndex <= itemIndex) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  String _resolveHomeScrollbarHint({
    required double fraction,
    required bool isFiltering,
    required int itemCount,
    required AlbumController controller,
    required List<String> apps,
    required double appRowExtent,
    required double topPad,
    required double bottomSafe,
  }) {
    if (isFiltering) {
      return '$itemCount 个应用';
    }
    if (apps.isEmpty) return '';
    final sections = _ensureAppSections(controller, apps, DateTime.now().year);
    if (sections.isEmpty) return '';

    final preceding = _readAppsPrecedingExtent(topPad);
    final double anchorY;
    final double resolvedFraction;
    if (_scrollController.hasClients) {
      final pos = _scrollController.position;
      final scrollable = pos.maxScrollExtent - pos.minScrollExtent;
      resolvedFraction = scrollable > 0.0
          ? ((pos.pixels - pos.minScrollExtent) / scrollable).clamp(0.0, 1.0)
          : fraction.clamp(0.0, 1.0);
      anchorY = computeReadingAnchorY(
        pixels: pos.pixels,
        minScrollExtent: pos.minScrollExtent,
        maxScrollExtent: pos.maxScrollExtent,
        viewportDimension: pos.viewportDimension,
        topClearance: topPad,
        bottomClearance: bottomSafe,
      );
    } else {
      resolvedFraction = fraction.clamp(0.0, 1.0);
      anchorY = preceding + resolvedFraction * (apps.length * appRowExtent);
    }

    int rawSectionForY(double y) {
      if (y < preceding) return 0;
      final itemIdx = appRowExtent > 0.0
          ? ((y - preceding) / appRowExtent).floor().clamp(0, apps.length - 1)
          : 0;
      return _sectionIndexForItem(sections, itemIdx);
    }

    final secIdx = _sectionResolver.resolve(
      anchorY: anchorY,
      fraction: resolvedFraction,
      sectionCount: sections.length,
      boundsOf: (i) {
        final sec = sections[i];
        return (
          startY: i == 0 ? 0.0 : preceding + sec.startIndex * appRowExtent,
          endY: preceding + sec.endIndex * appRowExtent,
        );
      },
      rawIndexForY: rawSectionForY,
    );
    return sections[secIdx].label;
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _openGrid(String? appName) {
    if (_searchController.isSearching) {
      _searchController.unfocus();
    }
    unawaited(
      BaseNavigator.push<void>(
        context,
        GridPage(controller: widget.controller, appName: appName),
      ),
    );
  }

  void _openTrash() {
    if (_searchController.isSearching) {
      _searchController.unfocus();
    }
    unawaited(
      BaseNavigator.push<void>(
        context,
        TrashPage(controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return PrismScaffold(
      bar: HomeSearchBar(
        controller: _searchController,
        listenable: controller,
        canSearchOf: () =>
            (controller.hasPermission || !controller.loaded) &&
            controller.apps.isNotEmpty,
        sortActionOf: (_) => IconButtonData(
          glyph: Glyphs.sort,
          tooltip: '排序',
          onPressed: null,
          menuItems: () {
            final current = controller.sortOrder;
            return [
              PopupMenuItem(
                label: '按修改时间',
                checked: current == AppSortOrder.modifiedTime,
                onPressed: () =>
                    controller.setSortOrder(AppSortOrder.modifiedTime),
              ),
              PopupMenuItem(
                label: '按名称',
                checked: current == AppSortOrder.name,
                onPressed: () => controller.setSortOrder(AppSortOrder.name),
              ),
            ];
          },
        ),
      ),
      body: ListenableBuilder(
        listenable: _bodyListenable,
        builder: (context, _) {
          final colorScheme = context.colorScheme;
          final insets = context.listInsets;
          final rowPadding = EdgeInsetsDirectional.only(
            start: insets.leading,
            end: insets.trailing - 6.0,
          );
          final totalCount = controller.all.length;
          final trashCount = controller.trashCount;
          final apps = controller.apps;
          final counts = controller.appCounts;
          final needsPermission = !controller.hasPermission && controller.loaded;
          final isEmpty =
              controller.hasPermission &&
              controller.loaded &&
              totalCount == 0 &&
              trashCount == 0;

          final isFiltering = _searchController.isFiltering;
          if (isFiltering != _wasFiltering) {
            _wasFiltering = isFiltering;
            _sectionResolver.reset();
          }
          final matches = isFiltering
              ? controller.searchApps(_searchController.query)
              : null;
          final itemCount = isFiltering ? matches!.length : apps.length;
          final noSearchMatches = isFiltering && itemCount == 0;
          final topPad = context.contentTopPadding;
          final bottomSafe = context.bottomInset;
          final appRowExtent = _computeAppRowExtent(context);
          if (appRowExtent != _lastAppRowExtent) {
            _lastAppRowExtent = appRowExtent;
            _sectionResolver.reset();
          }

          return NullStatusSwitcher(
            isLoading: false,
            isEmpty: needsPermission || isEmpty || noSearchMatches,
            nullStatus: needsPermission
                ? NullStatus(
                    illustration: const GlyphIllustration(AlbumGlyphs.photo),
                    label: '需要存储权限',
                    description: '请开启「所有文件访问」权限，以便按来源整理截图目录并支持移入回收站。',
                    action: FilledButton(
                      onPressed: () => unawaited(controller.requestPermission()),
                      child: const Text('去授权'),
                    ),
                  )
                : noSearchMatches
                ? const NullStatus(
                    illustration: GlyphIllustration(Glyphs.search),
                    label: '没有匹配的应用',
                  )
                : NullStatus(
                    illustration: const GlyphIllustration(AlbumGlyphs.photo),
                    label: '没有找到截图',
                    description: '已检查 DCIM/Screenshots 与 Pictures/Screenshots 等常见目录。',
                    action: FilledButton(
                      onPressed: () => unawaited(controller.refresh()),
                      child: const Text('重新扫描'),
                    ),
                  ),
            child: FloatingScrollbar(
              controller: _scrollController,
              hintBuilder: (fraction) => _resolveHomeScrollbarHint(
                fraction: fraction,
                isFiltering: isFiltering,
                itemCount: itemCount,
                controller: controller,
                apps: apps,
                appRowExtent: appRowExtent,
                topPad: topPad,
                bottomSafe: bottomSafe,
              ),
              child: CustomScrollView(
                controller: _scrollController,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.only(
                      top: topPad,
                      left: insets.margin,
                      right: insets.margin,
                      bottom: bottomSafe + 20,
                    ),
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        if (!isFiltering)
                          SliverToBoxAdapter(
                            child: generateSection(
                              atTop: true,
                              items: [
                                DecorationListItem(
                                  contentPadding: rowPadding,
                                  leading: const GlyphIcon(AlbumGlyphs.photo),
                                  title: const Text('全部来源'),
                                  trailing: _CountTrailing(count: totalCount),
                                  onPressed: () => _openGrid(null),
                                ),
                                DecorationListItem(
                                  contentPadding: rowPadding,
                                  leading: const GlyphIcon(AlbumGlyphs.trash),
                                  title: const Text('回收站'),
                                  trailing: _CountTrailing(count: trashCount),
                                  onPressed: _openTrash,
                                ),
                              ],
                            ),
                          ),
                        if (itemCount > 0)
                          SliverToBoxAdapter(
                            child: ListHeader(
                              title: '按来源 ($itemCount)',
                              padding: EdgeInsets.only(
                                left: insets.leading - insets.margin,
                                top: isFiltering
                                    ? 4
                                    : listHeaderPaddingOf(context).top,
                                right: insets.trailing - insets.margin,
                                bottom: listHeaderGap,
                              ),
                              atTop: isFiltering,
                            ),
                          ),
                        if (itemCount > 0)
                          SliverPrismList(
                            key: _appsSliverKey,
                            itemCount: itemCount,
                            itemExtent: appRowExtent,
                            addAutomaticKeepAlives: false,
                            itemBuilder: (_, index) {
                              final match = isFiltering ? matches![index] : null;
                              final app = match?.appName ?? apps[index];
                              final count = match?.count ?? (counts[app] ?? 0);
                              final highlights =
                                  match?.highlights ?? const <HighlightSpan>[];
                              return ItemPositionProvider(
                                position: ItemPosition.get(index, itemCount),
                                child: DecorationListItem(
                                  contentPadding: rowPadding,
                                  leading: _AppSourceIcon(
                                    appName: app,
                                    packages: controller.packagesForApp(app),
                                    fallbackColor: colorScheme.onSurfaceVariant,
                                  ),
                                  title: _HighlightedAppTitle(
                                    title: app,
                                    highlights: highlights,
                                  ),
                                  trailing: _CountTrailing(count: count),
                                  onPressed: () => _openGrid(app),
                                ),
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _HighlightedAppTitle extends StatelessWidget {
  const _HighlightedAppTitle({
    required this.title,
    required this.highlights,
  });

  final String title;
  final List<HighlightSpan> highlights;

  @override
  Widget build(BuildContext context) {
    if (highlights.isEmpty) {
      return Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    final baseStyle = DefaultTextStyle.of(context).style;
    final boldStyle = baseStyle.copyWith(fontWeight: FontWeight.w700);
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final span in highlights) {
      final start = span.start.clamp(0, title.length);
      final end = span.end.clamp(start, title.length);
      if (start > cursor) {
        spans.add(TextSpan(text: title.substring(cursor, start)));
      }
      if (end > start) {
        spans.add(
          TextSpan(
            text: title.substring(start, end),
            style: boldStyle,
          ),
        );
      }
      cursor = end;
    }
    if (cursor < title.length) {
      spans.add(TextSpan(text: title.substring(cursor)));
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

class _CountTrailing extends StatelessWidget {
  const _CountTrailing({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Text(
          '$count',
          style: context.listValueStyle.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const GlyphIcon(Glyphs.chevronForward),
      ],
    );
  }
}

class _AppSourceIcon extends StatefulWidget {
  const _AppSourceIcon({
    required this.appName,
    required this.packages,
    required this.fallbackColor,
  });

  final String appName;
  final List<String> packages;
  final Color fallbackColor;

  @override
  State<_AppSourceIcon> createState() => _AppSourceIconState();
}

class _AppSourceIconState extends State<_AppSourceIcon> {
  AppIconPipeline? _pipeline;
  String? _iconPath;
  bool _resolved = false;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextPipeline = AppIconPipelineScope.maybeOf(context);
    if (_pipeline != nextPipeline) {
      _pipeline?.removeListener(_onPipelineUpdated);
      _pipeline = nextPipeline;
      _pipeline?.addListener(_onPipelineUpdated);
    }
    _resolve();
  }

  @override
  void didUpdateWidget(_AppSourceIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.appName != widget.appName ||
        !listEquals(oldWidget.packages, widget.packages)) {
      _resolve();
    }
  }

  @override
  void dispose() {
    _pipeline?.removeListener(_onPipelineUpdated);
    super.dispose();
  }

  void _onPipelineUpdated() {
    final pipeline = _pipeline;
    if (!mounted || pipeline == null || widget.packages.isEmpty) return;
    final found = pipeline.lookup(
      widget.appName,
      widget.packages,
      sizePx: AlbumVisualTokens.appIconRenderPx,
    );
    if (found.hit && found.path != _iconPath) {
      setState(() {
        _iconPath = found.path;
        _resolved = true;
      });
    }
  }

  void _resolve() {
    final generation = ++_generation;
    final pipeline = _pipeline;
    if (widget.packages.isEmpty || pipeline == null) {
      _iconPath = null;
      _resolved = true;
      return;
    }
    final found = pipeline.lookup(
      widget.appName,
      widget.packages,
      sizePx: AlbumVisualTokens.appIconRenderPx,
    );
    if (found.hit) {
      _iconPath = found.path;
      _resolved = true;
      return;
    }
    _iconPath = null;
    _resolved = false;
    unawaited(
      pipeline
          .acquire(
            widget.appName,
            widget.packages,
            sizePx: AlbumVisualTokens.appIconRenderPx,
          )
          .then((path) {
            if (!mounted || generation != _generation) return;
            setState(() {
              _iconPath = path;
              _resolved = true;
            });
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    const size = AlbumVisualTokens.appIconSize;
    final path = _iconPath;
    if (path != null) {
      final colorScheme = context.colorScheme;
      final borderColor = colorScheme.outlineVariant.withValues(alpha: 0.35);
      return SizedBox.square(
        dimension: size,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(AlbumVisualTokens.appIconRadius),
              side: BorderSide(color: borderColor, width: 0.5),
            ),
          ),
          child: ClipRSuperellipse(
            borderRadius: BorderRadius.circular(AlbumVisualTokens.appIconRadius),
            child: Image.file(
              File(path),
              width: size,
              height: size,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => Center(
                child: GlyphIcon(
                  AlbumGlyphs.appSource,
                  size: 22,
                  color: widget.fallbackColor,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox.square(
      dimension: size,
      child: _resolved
          ? Center(
              child: GlyphIcon(
                AlbumGlyphs.appSource,
                size: 22,
                color: widget.fallbackColor,
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}
