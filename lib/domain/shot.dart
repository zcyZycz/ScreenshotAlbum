import 'dart:io';

import 'path_utils.dart';

final class Shot {
  const Shot({
    required this.name,
    required this.app,
    required this.day,
    required this.dateText,
    required this.ts,
    required this.dirPath,
    this.packageName,
    this.fileSize = 0,
    this.fileMtimeMs = 0,
  });

  final String name;
  final String app;
  final String day;
  final String dateText;
  final int ts;
  final String dirPath;
  final String? packageName;
  final int fileSize;
  final int fileMtimeMs;

  File get file => File(joinPath(dirPath, name));

  @override
  bool operator ==(Object other) =>
      other is Shot &&
      other.name == name &&
      other.app == app &&
      other.day == day &&
      other.dateText == dateText &&
      other.ts == ts &&
      other.dirPath == dirPath &&
      other.packageName == packageName &&
      other.fileSize == fileSize &&
      other.fileMtimeMs == fileMtimeMs;

  @override
  int get hashCode => Object.hash(
    name,
    app,
    day,
    dateText,
    ts,
    dirPath,
    packageName,
    fileSize,
    fileMtimeMs,
  );
}
