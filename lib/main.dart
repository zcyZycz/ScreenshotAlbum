import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'app.dart';
import 'domain/album_index.dart';
import 'domain/album_snapshot.dart';
import 'domain/app_sort.dart';
import 'domain/platform_bridge.dart';
import 'theme/album_theme_config.dart';
import 'ui/album_visual_tokens.dart';
import 'ui/edge_to_edge.dart';

Future<void> _prewarmTopIconBitmaps(
  AlbumSnapshot snapshot,
  Map<String, String> cachedIcons, {
  required AppSortOrder sortOrder,
}) async {
  if (cachedIcons.isEmpty || snapshot.all.isEmpty) return;
  final paths = <String>[];
  for (final pkg in orderedPackagesForPrewarm(
    snapshot.all,
    sortOrder: sortOrder,
  )) {
    final path = cachedIcons[pkg];
    if (path != null && path.isNotEmpty) {
      paths.add(path);
      if (paths.length >= 14) break;
    }
  }
  if (paths.isEmpty) return;
  final futures = <Future<void>>[];
  for (final path in paths) {
    final completer = Completer<void>();
    final stream = FileImage(File(path)).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo image, _) {
        image.dispose();
        stream.removeListener(listener);
        if (!completer.isCompleted) completer.complete();
      },
      onError: (_, _) {
        stream.removeListener(listener);
        if (!completer.isCompleted) completer.complete();
      },
    );
    stream.addListener(listener);
    futures.add(completer.future);
  }
  await Future.wait(futures).timeout(
    const Duration(milliseconds: 45),
    onTimeout: () => const <void>[],
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  configureAlbumImageCache();

  final bridge = MethodChannelPlatformBridge();
  final bootstrapFuture = bridge.bootstrapStartup(
    iconSizePx: AlbumVisualTokens.appIconRenderPx,
  );
  await Future.wait<void>([
    SystemChrome.setPreferredOrientations(const [DeviceOrientation.portraitUp]),
    EdgeToEdgeOverlay.enableSystemMode(),
  ]);
  final bootstrap = await bootstrapFuture;

  var initialSortOrder = AppSortOrder.modifiedTime;
  if (bootstrap != null && bootstrap.prefsDirPath.isNotEmpty) {
    initialSortOrder = AlbumPrefsStore.readSync(
      AlbumPrefsStore.defaultPathFor(bootstrap.prefsDirPath),
    );
  }

  AlbumSnapshot? snapshot;
  if (bootstrap != null &&
      bootstrap.hasStoragePermission &&
      bootstrap.cacheDirPath.isNotEmpty) {
    snapshot = AlbumSnapshotStore.readSync(
      AlbumSnapshotStore.defaultPathFor(bootstrap.cacheDirPath),
    );
    if (snapshot != null && bootstrap.cachedIcons.isNotEmpty) {
      await _prewarmTopIconBitmaps(
        snapshot,
        bootstrap.cachedIcons,
        sortOrder: initialSortOrder,
      );
    }
  }

  runApp(
    ScreenshotAlbumApp(
      themeConfig: const AlbumThemeConfig(),
      platform: bridge,
      initialBootstrap: bootstrap,
      initialSnapshot: snapshot,
      initialSortOrder: initialSortOrder,
    ),
  );
}
