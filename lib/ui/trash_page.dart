import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

import '../domain/album_controller.dart';
import 'album_glyphs.dart';
import 'glass_bar.dart';
import 'selectable_shot_grid.dart';

class TrashPage extends StatefulWidget {
  const TrashPage({super.key, required this.controller});

  final AlbumController controller;

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  Future<void> _restoreAll(SelectableGridSession session, int count) async {
    if (count == 0) {
      BannerHost.maybeOf(context)?.show('回收站是空的');
      return;
    }
    await session.runExclusive(() async {
      final confirmed = await confirmActionDialog(
        context: context,
        title: '全部恢复',
        message: '将把回收站内全部 $count 张图片恢复到原相册。',
        confirmLabel: '全部恢复',
      );
      if (!confirmed || !mounted) return;
      final restored = await widget.controller.restoreAllFromTrash();
      if (!mounted) return;
      session.exitSelection();
      BannerHost.maybeOf(context)?.show('已恢复 ${restored.length} 张');
    });
  }

  Future<void> _restoreSelected(SelectableGridSession session) async {
    if (session.selectedNames.isEmpty) return;
    await session.runExclusive(() async {
      final names = Set<String>.of(session.selectedNames);
      session.exitSelection();
      final restored = await widget.controller.restoreFromTrash(names);
      if (!mounted) return;
      BannerHost.maybeOf(context)?.show('已恢复 ${restored.length} 张');
    });
  }

  Future<void> _confirmPurgeAll(
    SelectableGridSession session,
    int count,
  ) async {
    if (count == 0) {
      BannerHost.maybeOf(context)?.show('回收站是空的');
      return;
    }
    await session.runExclusive(() async {
      final confirmed = await confirmDestructiveDialog(
        context: context,
        title: '清空回收站',
        message: '将永久删除回收站内全部 $count 张图片，此操作无法恢复。',
        confirmLabel: '清空',
      );
      if (!confirmed || !mounted) return;
      final deleted = await widget.controller.purgeAllTrash();
      if (!mounted) return;
      session.exitSelection();
      BannerHost.maybeOf(context)?.show('已彻底删除 $deleted 张');
    });
  }

  Future<void> _confirmPurgeSelected(SelectableGridSession session) async {
    if (session.selectedNames.isEmpty) return;
    await session.runExclusive(() async {
      final names = Set<String>.of(session.selectedNames);
      final confirmed = await confirmDestructiveDialog(
        context: context,
        title: '彻底删除',
        message: '将永久删除所选 ${names.length} 张图片，此操作无法恢复。',
        confirmLabel: '彻底删除',
      );
      if (!confirmed || !mounted) return;
      session.exitSelection();
      final deleted = await widget.controller.purgeFromTrash(names);
      if (!mounted) return;
      BannerHost.maybeOf(context)?.show('已彻底删除 ${deleted.length} 张');
    });
  }

  @override
  Widget build(BuildContext context) {
    return SelectableShotGrid(
      controller: widget.controller,
      shotsOf: (c) => c.trash,
      layoutOf: (c) => c.trashLayout,
      normalTitle: '回收站',
      trashMode: true,
      nullStatusBuilder: (_) => const NullStatus(
        illustration: GlyphIllustration(AlbumGlyphs.trash),
        label: '回收站是空的',
        description: '长按截图选择删除后，图片会暂存在此处，可随时恢复或彻底删除。',
      ),
      normalActionsBuilder: (_, session, visible) => [
        AlbumBarTextButton(
          label: '全部恢复',
          onPressed: session.acting || visible.isEmpty
              ? null
              : () => unawaited(_restoreAll(session, visible.length)),
        ),
        AlbumBarTextButton(
          label: '清空',
          destructive: true,
          onPressed: session.acting || visible.isEmpty
              ? null
              : () => unawaited(_confirmPurgeAll(session, visible.length)),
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
                glyph: AlbumGlyphs.restore,
                tooltip: '恢复',
                onPressed: session.acting || session.selectedNames.isEmpty
                    ? null
                    : () => unawaited(_restoreSelected(session)),
              ),
            ),
          ],
        ),
        AlbumBarTextButton(
          label: '彻底删除',
          destructive: true,
          onPressed: session.acting || session.selectedNames.isEmpty
              ? null
              : () => unawaited(_confirmPurgeSelected(session)),
        ),
      ],
    );
  }
}
