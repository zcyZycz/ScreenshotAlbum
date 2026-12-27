import 'dart:io';
import 'dart:math' as math;

import 'shot.dart';

final RegExp _trashStampRegex = RegExp(
  r'^(?:\d{4}-\d{2}-\d{2}|(?=[0-9a-zA-Z]*\d)[0-9a-zA-Z]+)-(.+)$',
);

String formatYmd(DateTime dt) =>
    '${dt.year.toString().padLeft(4, '0')}-'
    '${dt.month.toString().padLeft(2, '0')}-'
    '${dt.day.toString().padLeft(2, '0')}';

DateTime? parseYmd(String? ymd) {
  if (ymd == null) return null;
  final parts = ymd.split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  final dt = DateTime(y, m, d);
  if (dt.year != y || dt.month != m || dt.day != d) return null;
  return dt;
}

String basename(String path) {
  final sep = path.lastIndexOf(Platform.pathSeparator);
  final slash = path.lastIndexOf('/');
  final index = math.max(sep, slash);
  return index >= 0 ? path.substring(index + 1) : path;
}

String joinPath(String dirPath, String child) {
  final sep = Platform.pathSeparator;
  final clean = dirPath.endsWith(sep)
      ? dirPath.substring(0, dirPath.length - 1)
      : dirPath;
  return '$clean$sep$child';
}

Directory joinSubdir(Directory root, String relative) {
  final normalized = relative.replaceAll('/', Platform.pathSeparator);
  return Directory(joinPath(root.path, normalized));
}

bool isSingleFileName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains('\\');

bool isSupportedImageName(String lowerName) =>
    lowerName.endsWith('.jpg') ||
    lowerName.endsWith('.jpeg') ||
    lowerName.endsWith('.png') ||
    lowerName.endsWith('.webp');

String stripTrashStamp(String trashName) {
  final match = _trashStampRegex.firstMatch(trashName);
  return match?.group(1) ?? trashName;
}

void sortShotsNewestFirst(List<Shot> items) {
  items.sort((a, b) {
    final byTs = b.ts.compareTo(a.ts);
    return byTs != 0 ? byTs : a.name.compareTo(b.name);
  });
}
