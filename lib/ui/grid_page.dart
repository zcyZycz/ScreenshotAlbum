import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/album_controller.dart';
import '../domain/shot.dart';
import '../domain/shot_catalog.dart';
import '../domain/shot_grid_model.dart';
import 'album_glyphs.dart';
import 'date_range_dialog.dart';
import 'glass_bar.dart';
import 'selectable_shot_grid.dart';

class GridPage extends StatefulWidget {
  const GridPage({
    super.key,
    required this.controller,
    this.appName,
  });

  final AlbumController controller;
  final String? appName;

  @override
  State<GridPage> createState() => _GridPageState();
}

class _GridPageState extends State<GridPage> {
  final _filterNotifier = ValueNotifier<DateRangeFilter>(
    const DateRangeFilter(),
  );

  List<Shot>? _cachedBase;
  DateRangeFilter? _cachedFilter;
  List<Shot> _cachedShots = const [];
  GridLayoutData _cachedLayout = GridLayoutData.empty;

  DateRangeFilter get _filter => _filterNotifier.value;

  void _ensureMemoized(AlbumController controller) {
    final base = controller.shotsForApp(widget.appName);
    final filter = _filter;
    if (identical(base, _cachedBase) && filter == _cachedFilter) {
      return;
    }
    _cachedBase = base;
    _cachedFilter = filter;
    if (!filter.isActive) {
      _cachedShots = base;
      _cachedLayout = controller.layoutForApp(widget.appName);
      return;
    }
    final filtered = [
      for (final shot in base)
        if (filter.matches(shot.day)) shot,
    ];
    _cachedShots = filtered;
    _cachedLayout = buildGridRows(filtered);
  }

  List<Shot> _shotsFor(AlbumController controller) {
    _ensureMemoized(controller);
    return _cachedShots;
  }

  GridLayoutData _layoutFor(AlbumController controller) {
    _ensureMemoized(controller);
    return _cachedLayout;
  }

  Future<void> _openFilterDialog() async {
    final next = await showDateRangeFilterDialog(
      context: context,
      current: _filter,
      availableDays: widget.controller.availableDaysForApp(widget.appName),
    );
    if (next == null || !mounted) return;
    _filterNotifier.value = next;
  }

  void _clearFilter() {
    if (_filter.isActive) {
      _filterNotifier.value = const DateRangeFilter();
    }
  }

  Future<void> _moveSelectedToTrash(SelectableGridSession session) async {
    if (session.selectedNames.isEmpty) {
      BannerHost.maybeOf(context)?.show('请先选择截图');
      return;
    }
    await session.runExclusive(() async {
      final names = Set<String>.of(session.selectedNames);
      session.exitSelection();
      final moved = await widget.controller.moveToTrash(names);
      if (!mounted) return;
      BannerHost.maybeOf(context)?.show(
        moved.isEmpty ? '移入回收站失败' : '已移入回收站 ${moved.length} 张',
        level: moved.isEmpty ? BannerLevel.error : BannerLevel.info,
      );
    });
  }

  @override
  void dispose() {
    _filterNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SelectableShotGrid(
      controller: widget.controller,
      shotsOf: _shotsFor,
      layoutOf: _layoutFor,
      normalTitle: widget.appName ?? '全部来源',
      trashMode: false,
      filterAppName: widget.appName,
      filterDateRange: () => _filter.isActive ? _filter : null,
      headerListenable: _filterNotifier,
      headerBuilder: (context) {
        if (!_filter.isActive) return null;
        return Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 12),
          child: SizedBox(
            height: TonalButtonSize.section.button,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: context.listInsets.margin,
                ),
                child: Chip(
                  label: _filter.displayLabel,
                  onDeleted: _clearFilter,
                ),
              ),
            ),
          ),
        );
      },
      nullStatusBuilder: (_) => NullStatus(
        illustration: const GlyphIllustration(AlbumGlyphs.photo),
        label: _filter.isActive ? '当前日期范围没有截图' : '暂无截图',
        description: _filter.isActive
            ? '范围 ${_filter.displayLabel} 内没有匹配图片。'
            : '该来源下暂时没有图片。',
        action: _filter.isActive
            ? FilledButton(
                onPressed: _clearFilter,
                child: const Text('清除筛选'),
              )
            : null,
      ),
      normalActionsBuilder: (_, session, _) => [
        albumBarIconButton(
          IconButtonData(
            glyph: AlbumGlyphs.calendarFilter,
            tooltip: '时间范围筛选',
            isSelected: _filter.isActive,
            onPressed: session.acting
                ? null
                : () => unawaited(_openFilterDialog()),
          ),
        ),
      ],
      selectionActionsBuilder: (_, session, visible) => [
        TonalButtonGroup(
          children: [
            AppBarActionButton(
              data: IconButtonData(
                glyph: Glyphs.selectAll,
                tooltip: '全选',
                isSelected:
                    visible.isNotEmpty &&
                    session.selectedNames.length >= visible.length,
                onPressed: session.acting
                    ? null
                    : () => session.selectAll(visible),
              ),
            ),
            AppBarActionButton(
              data: IconButtonData(
                glyph: AlbumGlyphs.trash,
                tooltip: '移入回收站',
                onPressed: session.acting || session.selectedNames.isEmpty
                    ? null
                    : () => unawaited(_moveSelectedToTrash(session)),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
