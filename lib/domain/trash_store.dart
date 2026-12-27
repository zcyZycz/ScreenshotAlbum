import 'dart:io';

import 'path_utils.dart';
import 'shot.dart';

final class TrashStore {
  TrashStore(this.dir);

  final Directory dir;

  static Directory defaultDirFor(Directory externalRoot) {
    final relative = ['Download', '截图相册', '回收站'].join(Platform.pathSeparator);
    return Directory(joinPath(externalRoot.path, relative));
  }

  int count() {
    if (!dir.existsSync()) return 0;
    var n = 0;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = basename(entity.path);
        if (!name.startsWith('.') && isSupportedImageName(name.toLowerCase())) {
          n++;
        }
      }
    } catch (_) {}
    return n;
  }

  List<Shot> list() {
    final items = <Shot>[];
    if (!dir.existsSync()) return items;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = basename(entity.path);
        if (name.startsWith('.') || !isSupportedImageName(name.toLowerCase())) {
          continue;
        }
        final original = stripTrashStamp(name);
        final stat = entity.statSync();
        final modified = stat.modified;
        items.add(
          Shot(
            name: name,
            app: '回收站',
            day: formatYmd(modified),
            dateText: original,
            ts: modified.millisecondsSinceEpoch,
            dirPath: dir.path,
            fileSize: stat.size,
            fileMtimeMs: modified.millisecondsSinceEpoch,
          ),
        );
      }
    } catch (_) {}
    sortShotsNewestFirst(items);
    return items;
  }

  bool moveToTrash(File srcFile, String stamp) {
    final name = basename(srcFile.path);
    if (!isSingleFileName(name) || !isSupportedImageName(name.toLowerCase())) {
      return false;
    }
    if (FileSystemEntity.typeSync(srcFile.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    _ensureReady();
    return _moveFile(srcFile, joinPath(dir.path, '$stamp-$name'));
  }

  Set<String> moveAllToTrash(
    Directory srcDir,
    Iterable<String> names,
    String stamp,
  ) {
    _ensureReady();
    final moved = <String>{};
    for (final name in names) {
      if (!isSingleFileName(name) || !isSupportedImageName(name.toLowerCase())) {
        continue;
      }
      final srcPath = joinPath(srcDir.path, name);
      if (FileSystemEntity.typeSync(srcPath, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      if (_moveFile(File(srcPath), joinPath(dir.path, '$stamp-$name'))) {
        moved.add(name);
      }
    }
    return moved;
  }

  static File resolveUniqueTarget(Directory destDir, String original) {
    var target = File(joinPath(destDir.path, original));
    var i = 1;
    while (FileSystemEntity.typeSync(target.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      final dot = original.lastIndexOf('.');
      final base = dot > 0 ? original.substring(0, dot) : original;
      final ext = dot > 0 ? original.substring(dot) : '';
      target = File(joinPath(destDir.path, '${base}_$i$ext'));
      i++;
    }
    return target;
  }

  Map<String, String> restoreWithPaths(
    Directory destDir,
    Iterable<String> trashNames,
  ) {
    if (!destDir.existsSync()) {
      destDir.createSync(recursive: true);
    }
    final restored = <String, String>{};
    for (final name in trashNames) {
      if (!isSingleFileName(name)) continue;
      final srcPath = joinPath(dir.path, name);
      if (FileSystemEntity.typeSync(srcPath, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      final original = stripTrashStamp(name);
      if (!isSingleFileName(original)) continue;
      final target = resolveUniqueTarget(destDir, original);
      if (_moveFile(File(srcPath), target.path)) {
        restored[name] = target.path;
      }
    }
    return restored;
  }

  Set<String> restore(Directory destDir, Iterable<String> trashNames) =>
      restoreWithPaths(destDir, trashNames).keys.toSet();

  Set<String> purge(Iterable<String> trashNames) {
    final deleted = <String>{};
    for (final name in trashNames) {
      if (!isSingleFileName(name)) continue;
      final filePath = joinPath(dir.path, name);
      if (FileSystemEntity.typeSync(filePath, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      try {
        File(filePath).deleteSync();
        deleted.add(name);
      } catch (_) {}
    }
    return deleted;
  }

  int purgeAll() {
    if (!dir.existsSync()) return 0;
    var deleted = 0;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = basename(entity.path);
        if (name.startsWith('.') || !isSupportedImageName(name.toLowerCase())) {
          continue;
        }
        try {
          entity.deleteSync();
          deleted++;
        } catch (_) {}
      }
    } catch (_) {}
    return deleted;
  }

  void _ensureReady() {
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final nomedia = File(joinPath(dir.path, '.nomedia'));
    if (!nomedia.existsSync()) {
      try {
        nomedia.createSync();
      } catch (_) {}
    }
  }

  bool _moveFile(File src, String dstPath) {
    if (FileSystemEntity.typeSync(dstPath, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return false;
    }
    try {
      src.renameSync(dstPath);
      return true;
    } on FileSystemException catch (e) {
      // Cross-device rename (EXDEV = 18 on POSIX/Android): copy then unlink.
      if (e.osError?.errorCode == 18) {
        try {
          src.copySync(dstPath);
          src.deleteSync();
          return true;
        } catch (_) {
          try {
            final partial = File(dstPath);
            if (partial.existsSync()) partial.deleteSync();
          } catch (_) {}
        }
      }
      return false;
    }
  }
}
