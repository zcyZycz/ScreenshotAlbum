import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:pinyin/pinyin.dart';

import 'path_utils.dart';
import 'search/search_text.dart';

enum AppSortOrder {
  modifiedTime('modified_time'),
  name('name');

  const AppSortOrder(this.storageKey);

  final String storageKey;

  static AppSortOrder fromStorageKey(Object? raw) {
    if (raw == name.storageKey) return AppSortOrder.name;
    return AppSortOrder.modifiedTime;
  }
}

final class AppCollationKey implements Comparable<AppCollationKey> {
  const AppCollationKey({
    required this.primary,
    required this.folded,
    required this.raw,
  });

  final String primary;
  final String folded;
  final String raw;

  bool get isAsciiLetterBucket {
    if (primary.isEmpty) return false;
    final first = primary.codeUnitAt(0);
    return first >= 0x61 && first <= 0x7A;
  }

  String get sectionBucket {
    if (!isAsciiLetterBucket) return '#';
    return String.fromCharCode(primary.codeUnitAt(0) - 32);
  }

  @override
  int compareTo(AppCollationKey other) {
    final thisRank = isAsciiLetterBucket ? 0 : 1;
    final otherRank = other.isAsciiLetterBucket ? 0 : 1;
    if (thisRank != otherRank) return thisRank.compareTo(otherRank);
    final byPrimary = primary.compareTo(other.primary);
    if (byPrimary != 0) return byPrimary;
    final byFolded = folded.compareTo(other.folded);
    if (byFolded != 0) return byFolded;
    return raw.compareTo(other.raw);
  }

  @override
  bool operator ==(Object other) =>
      other is AppCollationKey &&
      other.primary == primary &&
      other.folded == folded &&
      other.raw == raw;

  @override
  int get hashCode => Object.hash(primary, folded, raw);
}

final Map<String, AppCollationKey> _collationKeyCache = {};
const int _maxCollationCacheEntries = 2048;

AppCollationKey buildAppCollationKey(
  String appName, {
  Map<int, String>? hanSingleCache,
}) {
  final cached = _collationKeyCache[appName];
  if (cached != null) return cached;
  final trimmed = appName.trim();
  if (trimmed.isEmpty) {
    final emptyKey = AppCollationKey(primary: '', folded: '', raw: appName);
    if (_collationKeyCache.length >= _maxCollationCacheEntries) {
      _collationKeyCache.clear();
    }
    _collationKeyCache[appName] = emptyKey;
    return emptyKey;
  }

  final primaryBuf = StringBuffer();
  final foldedBuf = StringBuffer();
  final codePoints = <int>[];
  var i = 0;
  while (i < trimmed.length) {
    final step = readCodePoint(trimmed, i);
    if (!isImeSeparator(step.codePoint)) {
      codePoints.add(step.codePoint);
    }
    i = step.nextIndex;
  }

  var pendingSpace = false;
  var idx = 0;
  while (idx < codePoints.length) {
    final cp = codePoints[idx];
    if (isSearchWhitespace(cp)) {
      if (primaryBuf.isNotEmpty) {
        pendingSpace = true;
      }
      idx++;
      continue;
    }
    if (pendingSpace) {
      primaryBuf.write(' ');
      foldedBuf.write(' ');
      pendingSpace = false;
    }
    if (isHanCodePoint(cp)) {
      var runEnd = idx + 1;
      while (runEnd < codePoints.length && isHanCodePoint(codePoints[runEnd])) {
        runEnd++;
      }
      _appendHanRunPinyin(
        codePoints,
        idx,
        runEnd,
        primaryBuf,
        foldedBuf,
        hanSingleCache,
      );
      idx = runEnd;
      continue;
    }
    final folded = foldCodePoint(cp);
    primaryBuf.write(folded);
    foldedBuf.write(folded);
    idx++;
  }

  final built = AppCollationKey(
    primary: primaryBuf.toString(),
    folded: foldedBuf.toString(),
    raw: appName,
  );
  if (_collationKeyCache.length >= _maxCollationCacheEntries) {
    _collationKeyCache.clear();
  }
  _collationKeyCache[appName] = built;
  return built;
}

void _appendHanRunPinyin(
  List<int> codePoints,
  int start,
  int end,
  StringBuffer primaryBuf,
  StringBuffer foldedBuf,
  Map<int, String>? hanSingleCache,
) {
  for (var k = start; k < end; k++) {
    foldedBuf.writeCharCode(codePoints[k]);
  }
  var cursor = start;
  while (cursor < end) {
    final remaining = end - cursor;
    PhraseConvert? phrase;
    if (remaining >= 2) {
      final sliceEnd = math.min(end, cursor + 8);
      final sub = String.fromCharCodes(codePoints.sublist(cursor, sliceEnd));
      phrase = PinyinHelper.convertToPinyinForPhrase(
        sub,
        '',
        PinyinFormat.WITHOUT_TONE,
      );
    }
    final phraseWord = phrase?.word;
    final phraseResult = phrase?.result?.trim();
    if (phraseWord != null &&
        phraseResult != null &&
        phraseResult.isNotEmpty) {
      final matchedRunes = phraseWord.runes.length;
      if (matchedRunes > 0 && cursor + matchedRunes <= end) {
        primaryBuf.write(_normalizePinyinSyllable(phraseResult));
        cursor += matchedRunes;
        continue;
      }
    }

    final cp = codePoints[cursor];
    final single = _singleHanPinyin(cp, hanSingleCache);
    primaryBuf.write(single);
    cursor++;
  }
}

String _singleHanPinyin(int codePoint, Map<int, String>? cache) {
  final cached = cache?[codePoint];
  if (cached != null) return cached;
  final char = String.fromCharCode(codePoint);
  final raw = PinyinHelper.convertToPinyinArray(
    char,
    PinyinFormat.WITHOUT_TONE,
  );
  final resolved = raw.isNotEmpty && raw.first.trim().isNotEmpty
      ? _normalizePinyinSyllable(raw.first)
      : foldCodePoint(codePoint);
  if (cache != null) {
    cache[codePoint] = resolved;
  }
  return resolved;
}

String _normalizePinyinSyllable(String raw) =>
    raw.trim().toLowerCase().replaceAll('v', 'u');

abstract final class AlbumPrefsStore {
  static const int schemaVersion = 1;
  static const String fileName = 'album_prefs_v1.json';

  static String defaultPathFor(String dirPath) => joinPath(dirPath, fileName);

  static AppSortOrder readSync(String path) {
    final file = File(path);
    if (!file.existsSync()) return AppSortOrder.modifiedTime;
    try {
      final raw = file.readAsStringSync();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?> || decoded['v'] != schemaVersion) {
        _deleteQuietly(file);
        return AppSortOrder.modifiedTime;
      }
      return AppSortOrder.fromStorageKey(decoded['sort']);
    } catch (_) {
      _deleteQuietly(file);
      return AppSortOrder.modifiedTime;
    }
  }

  static bool writeAtomicSync(
    String path,
    AppSortOrder sortOrder, {
    int seq = 0,
  }) {
    final target = File(path);
    File? tmp;
    try {
      final parent = target.parent;
      if (!parent.existsSync()) {
        parent.createSync(recursive: true);
      }
      final encoded = jsonEncode(<String, Object?>{
        'v': schemaVersion,
        'sort': sortOrder.storageKey,
      });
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

  static void _deleteQuietly(File file) {
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (_) {}
  }
}
