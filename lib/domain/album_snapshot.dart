import 'dart:convert';
import 'dart:io';

import 'album_index.dart';
import 'path_utils.dart';
import 'shot.dart';

final class AlbumSnapshot {
  const AlbumSnapshot({
    required this.sourceDirPath,
    required this.trashDirPath,
    required this.sourceSig,
    required this.trashSig,
    required this.labels,
    required this.all,
    required this.trash,
  });

  final String sourceDirPath;
  final String trashDirPath;
  final String sourceSig;
  final String trashSig;
  final Map<String, String> labels;
  final List<Shot> all;
  final List<Shot> trash;
}

abstract final class AlbumSnapshotStore {
  static const int schemaVersion = 1;
  static const String fileName = 'album_snapshot_v1.json';

  static String defaultPathFor(String cacheDirPath) =>
      joinPath(cacheDirPath, fileName);

  static AlbumSnapshot? readSync(String path) {
    final file = File(path);
    if (!file.existsSync()) return null;
    try {
      final raw = file.readAsStringSync();
      if (raw.isEmpty) {
        _deleteQuietly(file);
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        _deleteQuietly(file);
        return null;
      }
      if (decoded['v'] != schemaVersion) {
        _deleteQuietly(file);
        return null;
      }
      final src = decoded['src'];
      final sSig = decoded['sSig'];
      final tSig = decoded['tSig'];
      final rawLabels = decoded['labels'];
      final rawAll = decoded['all'];
      final rawTrash = decoded['trash'];
      final trashDirPath = decoded['tDir'];
      if (src is! String ||
          src.isEmpty ||
          sSig is! String ||
          tSig is! String ||
          trashDirPath is! String ||
          trashDirPath.isEmpty ||
          rawLabels is! Map ||
          rawAll is! List ||
          rawTrash is! List) {
        _deleteQuietly(file);
        return null;
      }

      final labels = <String, String>{};
      for (final entry in rawLabels.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is String && value is String && value.isNotEmpty) {
          labels[key] = value;
        }
      }

      final all = _decodeShots(rawAll, src, isTrash: false);
      final trash = _decodeShots(rawTrash, trashDirPath, isTrash: true);
      if (all == null || trash == null) {
        _deleteQuietly(file);
        return null;
      }

      if (sSig != sigFromShots(all) || tSig != sigFromShots(trash)) {
        _deleteQuietly(file);
        return null;
      }

      return AlbumSnapshot(
        sourceDirPath: src,
        trashDirPath: trashDirPath,
        sourceSig: sSig,
        trashSig: tSig,
        labels: labels,
        all: all,
        trash: trash,
      );
    } catch (_) {
      _deleteQuietly(file);
      return null;
    }
  }

  static bool writeAtomicSync(
    String path,
    AlbumSnapshot snapshot, {
    int seq = 0,
  }) {
    final target = File(path);
    File? tmp;
    try {
      final parent = target.parent;
      if (!parent.existsSync()) {
        parent.createSync(recursive: true);
      }
      final payload = <String, Object?>{
        'v': schemaVersion,
        'src': snapshot.sourceDirPath,
        'tDir': snapshot.trashDirPath,
        'sSig': snapshot.sourceSig,
        'tSig': snapshot.trashSig,
        'labels': {
          for (final entry in snapshot.labels.entries)
            if (entry.value.isNotEmpty) entry.key: entry.value,
        },
        'all': _encodeShots(snapshot.all),
        'trash': _encodeShots(snapshot.trash),
      };
      final encoded = jsonEncode(payload);
      final stamp = '${pid}_${seq}_${DateTime.now().microsecondsSinceEpoch}';
      tmp = File('$path.tmp.$stamp');
      tmp.writeAsStringSync(encoded, flush: true);
      tmp.renameSync(path);
      tmp = null;
      return true;
    } catch (_) {
      return false;
    } finally {
      if (tmp != null) {
        _deleteQuietly(tmp);
      }
    }
  }

  static List<List<Object?>> _encodeShots(List<Shot> shots) => [
    for (final s in shots)
      <Object?>[
        s.name,
        s.app,
        s.day,
        s.ts,
        s.packageName,
        s.fileSize,
        s.fileMtimeMs,
      ],
  ];

  static List<Shot>? _decodeShots(
    List<Object?> raw,
    String dirPath, {
    required bool isTrash,
  }) {
    final shots = <Shot>[];
    for (final item in raw) {
      if (item is! List || item.length < 7) return null;
      final name = item[0];
      final app = item[1];
      final day = item[2];
      final ts = item[3];
      final pkg = item[4];
      final size = item[5];
      final mtime = item[6];
      if (name is! String ||
          app is! String ||
          day is! String ||
          ts is! int ||
          (pkg != null && pkg is! String) ||
          size is! int ||
          mtime is! int) {
        return null;
      }
      shots.add(
        Shot(
          name: name,
          app: app,
          day: day,
          dateText: isTrash ? stripTrashStamp(name) : day,
          ts: ts,
          dirPath: dirPath,
          packageName: pkg,
          fileSize: size,
          fileMtimeMs: mtime,
        ),
      );
    }
    return shots;
  }

  static void _deleteQuietly(File file) {
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (_) {}
  }
}
