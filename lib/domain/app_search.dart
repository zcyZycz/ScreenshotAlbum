import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pinyin/pinyin.dart';

import 'search/fuzzy_matcher.dart';
import 'search/search_text.dart';

export 'search/search_text.dart' show HighlightSpan;

final class AppSearchMatch {
  const AppSearchMatch({
    required this.appName,
    required this.count,
    required this.tier,
    required this.score,
    required this.highlights,
  });

  final String appName;
  final int count;
  final int tier;
  final int score;
  final List<HighlightSpan> highlights;
}

final class _SearchEntry {
  _SearchEntry({
    required this.appName,
    required this.count,
    required this.normalized,
    required this.normOrigStart,
    required this.normOrigEnd,
    required this.compact,
    required this.units,
    required this.hasHan,
    required this.maxPinyinLen,
    required this.asciiMask,
    required this.packageTokens,
  });

  final String appName;
  final int count;
  final String normalized;
  final Int32List normOrigStart;
  final Int32List normOrigEnd;
  final CompactText compact;
  final List<CharUnit> units;
  final bool hasHan;
  final int maxPinyinLen;
  final int asciiMask;
  final List<String> packageTokens;
  List<PinyinProjection>? _pinyinForms;

  List<PinyinProjection> get pinyinForms {
    if (!hasHan) return const [];
    return _pinyinForms ??= buildPinyinProjections(units);
  }
}

final class AppSearchIndex {
  AppSearchIndex._(this._entries);

  static final AppSearchIndex empty = AppSearchIndex._(const []);

  final List<_SearchEntry> _entries;

  static const Set<String> _packageStopwords = {
    'com',
    'cn',
    'org',
    'net',
    'io',
    'tv',
    'me',
    'app',
    'android',
    'mobile',
    'client',
    'hd',
    'lite',
    'free',
    'pro',
    'patch',
    'asia',
    'global',
    'china',
    'google',
    'miui',
    'xiaomi',
    'huawei',
    'oppo',
    'vivo',
    'samsung',
    'sec',
    'sys',
    'system',
    'service',
    'services',
    'provider',
    'ui',
    'core',
    'base',
    'main',
    'pkg',
    'apk',
    'beta',
    'alpha',
    'release',
    'debug',
    'official',
    'inc',
    'ltd',
    'co',
    'www',
    'api',
    'sdk',
    'lib',
    'ext',
    'plus',
    'mini',
    'new',
    'gp',
    'intl',
    'game',
    'games',
    'eg',
    'ss',
    'ugc',
    'mm',
  };

  static const Map<String, List<String>> _nonDerivableAliases = {
    'com.tencent.mm': ['wechat'],
    'tv.danmaku.bili': ['bilibili'],
    'com.ss.android.ugc.aweme': ['douyin', 'tiktok'],
    'com.xingin.xhs': ['rednote'],
    'com.taobao.idlefish': ['xianyu'],
    'com.tencent.mobileqq': ['qq'],
    'com.miHoYo.Yuanshen': ['genshin'],
    'com.jingdong.app.mall': ['jd'],
    'com.xunmeng.pinduoduo': ['pdd'],
    'com.microsoft.emmx': ['edge'],
    'com.miui.home': ['launcher'],
  };

  factory AppSearchIndex.build({
    required List<String> apps,
    required Map<String, int> appCounts,
    required Map<String, List<String>> packagesByApp,
  }) {
    final hanCache = <int, List<String>>{};
    final entries = <_SearchEntry>[
      for (final app in apps)
        _buildEntry(
          appName: app,
          count: appCounts[app] ?? 0,
          packages: packagesByApp[app] ?? const [],
          hanCache: hanCache,
        ),
    ];
    return AppSearchIndex._(entries);
  }

  int get length => _entries.length;

  List<AppSearchMatch> search(String rawQuery, {Map<String, int>? appOrder}) {
    final cleaned = normalizeSearchQuery(rawQuery);
    if (cleaned.compact.isEmpty) {
      final all = [
        for (final entry in _entries)
          AppSearchMatch(
            appName: entry.appName,
            count: entry.count,
            tier: 0,
            score: 0,
            highlights: const [],
          ),
      ];
      if (appOrder != null) {
        all.sort((a, b) {
          final rankA = appOrder[a.appName] ?? 1 << 30;
          final rankB = appOrder[b.appName] ?? 1 << 30;
          final rankDiff = rankA.compareTo(rankB);
          return rankDiff != 0 ? rankDiff : a.appName.compareTo(b.appName);
        });
      }
      return all;
    }

    final hits = <AppSearchMatch>[];
    for (final entry in _entries) {
      final match = _matchEntry(entry, cleaned);
      if (match != null) {
        hits.add(
          AppSearchMatch(
            appName: entry.appName,
            count: entry.count,
            tier: match.tier,
            score: match.score,
            highlights: match.highlights,
          ),
        );
      }
    }

    hits.sort((a, b) {
      final tierDiff = a.tier.compareTo(b.tier);
      if (tierDiff != 0) return tierDiff;
      if (appOrder != null) {
        final rankA = appOrder[a.appName] ?? 1 << 30;
        final rankB = appOrder[b.appName] ?? 1 << 30;
        final rankDiff = rankA.compareTo(rankB);
        if (rankDiff != 0) return rankDiff;
      }
      final scoreDiff = b.score.compareTo(a.score);
      if (scoreDiff != 0) return scoreDiff;
      final countDiff = b.count.compareTo(a.count);
      if (countDiff != 0) return countDiff;
      return a.appName.compareTo(b.appName);
    });
    return hits;
  }

  static _SearchEntry _buildEntry({
    required String appName,
    required int count,
    required List<String> packages,
    required Map<int, List<String>> hanCache,
  }) {
    final normBuf = StringBuffer();
    final normStart = <int>[];
    final normEnd = <int>[];
    final compactBuf = StringBuffer();
    final compactStart = <int>[];
    final compactEnd = <int>[];
    final compactBound = <int>[];
    final boundaryStarts = <int>[];
    final units = <CharUnit>[];

    var prevWasSpaceOrSep = true;
    var prevWasLower = false;
    var prevWasDigit = false;
    var prevWasHan = false;
    var hasHan = false;
    var maxPinyinLen = 0;
    var asciiMask = 0;

    int bitFor(int code) =>
        (code >= 0x61 && code <= 0x7A) ? (1 << (code - 0x61)) : 0;

    var i = 0;
    while (i < appName.length) {
      final origStart = i;
      final step = readCodePoint(appName, i);
      final cp = step.codePoint;
      final origEnd = step.nextIndex;
      i = origEnd;

      final folded = foldCodePoint(cp);
      for (var k = 0; k < folded.length; k++) {
        normBuf.writeCharCode(folded.codeUnitAt(k));
        normStart.add(origStart);
        normEnd.add(origEnd);
      }

      if (isSearchWhitespace(cp) || isImeSeparator(cp)) {
        prevWasSpaceOrSep = true;
        prevWasLower = false;
        prevWasDigit = false;
        prevWasHan = false;
        continue;
      }

      final isUpperOrig = cp >= 0x41 && cp <= 0x5A;
      final isLowerOrig = cp >= 0x61 && cp <= 0x7A;
      final isDigit = cp >= 0x30 && cp <= 0x39;
      final isHan = isHanCodePoint(cp);
      final isSep = isPunctuationSeparator(cp);

      final boundary =
          prevWasSpaceOrSep ||
          isHan ||
          prevWasHan ||
          (isUpperOrig && prevWasLower) ||
          (isDigit != prevWasDigit && !isSep);

      if (boundary || compactBuf.isEmpty) {
        boundaryStarts.add(compactBuf.length);
      }

      for (var k = 0; k < folded.length; k++) {
        final cu = folded.codeUnitAt(k);
        compactBuf.writeCharCode(cu);
        asciiMask |= bitFor(cu);
        compactStart.add(origStart);
        compactEnd.add(origEnd);
        compactBound.add(k == 0 && boundary ? 1 : 0);
      }

      final syllables = isHan ? _hanSyllables(cp, hanCache) : const <String>[];
      if (isHan && syllables.isNotEmpty) {
        hasHan = true;
        var longest = 0;
        for (final syl in syllables) {
          if (syl.length > longest) longest = syl.length;
          for (var k = 0; k < syl.length; k++) {
            asciiMask |= bitFor(syl.codeUnitAt(k));
          }
        }
        maxPinyinLen += longest;
      } else {
        maxPinyinLen += folded.length;
      }
      units.add(
        CharUnit(
          origStart: origStart,
          origEnd: origEnd,
          normalized: folded,
          syllables: syllables,
          isHan: isHan,
          isBoundary: boundary,
        ),
      );

      prevWasSpaceOrSep = isSep;
      prevWasLower = isLowerOrig;
      prevWasDigit = isDigit;
      prevWasHan = isHan;
    }

    return _SearchEntry(
      appName: appName,
      count: count,
      normalized: normBuf.toString(),
      normOrigStart: Int32List.fromList(normStart),
      normOrigEnd: Int32List.fromList(normEnd),
      compact: CompactText(
        text: compactBuf.toString(),
        origStart: Int32List.fromList(compactStart),
        origEnd: Int32List.fromList(compactEnd),
        isBoundary: Uint8List.fromList(compactBound),
        boundaryStarts: Int32List.fromList(boundaryStarts),
      ),
      units: units,
      hasHan: hasHan,
      maxPinyinLen: maxPinyinLen,
      asciiMask: asciiMask,
      packageTokens: _extractPackageTokens(packages),
    );
  }

  static List<String> _hanSyllables(
    int codePoint,
    Map<int, List<String>> hanCache,
  ) {
    final cached = hanCache[codePoint];
    if (cached != null) return cached;
    final raw = PinyinHelper.convertToPinyinArray(
      String.fromCharCode(codePoint),
      PinyinFormat.WITHOUT_TONE,
    );
    if (raw.isEmpty) {
      hanCache[codePoint] = const [];
      return const [];
    }
    final dedup = <String>[];
    for (final item in raw) {
      final clean = item.toLowerCase().trim();
      if (clean.isEmpty) continue;
      if (!dedup.contains(clean)) {
        dedup.add(clean);
      }
      if (clean.contains('v')) {
        final uVariant = clean.replaceAll('v', 'u');
        if (!dedup.contains(uVariant)) {
          dedup.add(uVariant);
        }
      }
      if (dedup.length >= 4) break;
    }
    final result = List<String>.unmodifiable(dedup);
    hanCache[codePoint] = result;
    return result;
  }

  static List<String> _extractPackageTokens(List<String> packages) {
    final tokens = <String>{};
    for (final pkg in packages) {
      final aliases = _nonDerivableAliases[pkg];
      if (aliases != null) {
        tokens.addAll(aliases);
      }
      for (final part in pkg.split(RegExp(r'[._-]+'))) {
        if (part.isEmpty) continue;
        final lower = part.toLowerCase();
        if (lower.length >= 2 && !_packageStopwords.contains(lower)) {
          tokens.add(lower);
        }
        for (final sub in _splitCamelCase(part)) {
          if (sub.length >= 2 && !_packageStopwords.contains(sub)) {
            tokens.add(sub);
          }
        }
      }
    }
    return tokens.toList(growable: false);
  }

  static List<String> _splitCamelCase(String token) {
    final out = <String>[];
    var start = 0;
    for (var i = 1; i < token.length; i++) {
      final prev = token.codeUnitAt(i - 1);
      final cur = token.codeUnitAt(i);
      if (prev >= 0x61 && prev <= 0x7A && cur >= 0x41 && cur <= 0x5A) {
        out.add(token.substring(start, i).toLowerCase());
        start = i;
      }
    }
    if (start > 0 && start < token.length) {
      out.add(token.substring(start).toLowerCase());
    }
    return out;
  }

  static MatchCandidate? _matchEntry(_SearchEntry entry, NormalizedQuery q) {
    final single = _matchSingleQuery(entry, q.normalized, q.compact);
    if (q.terms.length <= 1) return single;
    if (single != null && single.tier <= 4) return single;

    var worstTier = 0;
    var totalScore = 0;
    final allSpans = <HighlightSpan>[];
    for (final term in q.terms) {
      final part = _matchSingleQuery(entry, term, term);
      if (part == null) return single;
      if (part.tier > worstTier) worstTier = part.tier;
      totalScore += part.score;
      allSpans.addAll(part.highlights);
    }
    final multi = MatchCandidate(
      tier: worstTier,
      score: totalScore ~/ q.terms.length,
      highlights: mergeHighlightSpans(allSpans, entry.appName),
    );
    if (single == null) return multi;
    if (multi.tier < single.tier ||
        (multi.tier == single.tier && multi.score > single.score)) {
      return multi;
    }
    return single;
  }

  static MatchCandidate? _matchSingleQuery(
    _SearchEntry entry,
    String qNorm,
    String qCompact,
  ) {
    if (qCompact.isEmpty) return null;

    if (entry.normalized == qNorm || entry.compact.text == qCompact) {
      return MatchCandidate(
        tier: 0,
        score: 1000,
        highlights: [HighlightSpan(0, entry.appName.length)],
      );
    }

    if (entry.normalized.startsWith(qNorm)) {
      return MatchCandidate(
        tier: 1,
        score: 900 - (entry.normalized.length - qNorm.length).clamp(0, 100),
        highlights: spansFromRange(
          entry.normOrigStart,
          entry.normOrigEnd,
          0,
          qNorm.length,
          entry.appName,
        ),
      );
    }
    if (entry.compact.text.startsWith(qCompact)) {
      return MatchCandidate(
        tier: 1,
        score: 880 - (entry.compact.text.length - qCompact.length).clamp(0, 100),
        highlights: spansFromRange(
          entry.compact.origStart,
          entry.compact.origEnd,
          0,
          qCompact.length,
          entry.appName,
        ),
      );
    }

    final directIdx = entry.normalized.indexOf(qNorm);
    if (directIdx >= 0) {
      final boundaryBonus =
          directIdx == 0 ||
              isSearchWhitespace(entry.normalized.codeUnitAt(directIdx - 1))
          ? 40
          : 0;
      return MatchCandidate(
        tier: 2,
        score: 800 + boundaryBonus - directIdx * 4,
        highlights: spansFromRange(
          entry.normOrigStart,
          entry.normOrigEnd,
          directIdx,
          directIdx + qNorm.length,
          entry.appName,
        ),
      );
    }
    final compactIdx = entry.compact.text.indexOf(qCompact);
    if (compactIdx >= 0) {
      final boundaryBonus = entry.compact.isBoundary[compactIdx] == 1 ? 35 : 0;
      return MatchCandidate(
        tier: 2,
        score: 780 + boundaryBonus - compactIdx * 4,
        highlights: spansFromRange(
          entry.compact.origStart,
          entry.compact.origEnd,
          compactIdx,
          compactIdx + qCompact.length,
          entry.appName,
        ),
      );
    }

    if (entry.hasHan && qCompact.length <= entry.maxPinyinLen) {
      final pinyinMatch = matchSyllableAligned(
        appName: entry.appName,
        units: entry.units,
        qCompact: qCompact,
      );
      if (pinyinMatch != null) return pinyinMatch;
    }

    final subseqMatch = matchSubsequence(
      appName: entry.appName,
      compact: entry.compact,
      qCompact: qCompact,
    );
    if (subseqMatch != null) return subseqMatch;

    final typoMatch = matchTypo(
      appName: entry.appName,
      compact: entry.compact,
      units: entry.units,
      maxPinyinLen: entry.maxPinyinLen,
      asciiMask: entry.asciiMask,
      pinyinFormsOf: () => entry.pinyinForms,
      qCompact: qCompact,
    );
    if (typoMatch != null) return typoMatch;

    return _matchPackageTokens(entry, qCompact);
  }

  static MatchCandidate? _matchPackageTokens(
    _SearchEntry entry,
    String qCompact,
  ) {
    if (entry.packageTokens.isEmpty || qCompact.length < 2) return null;
    if (_packageStopwords.contains(qCompact)) return null;

    var bestScore = -1;
    final maxEdits = qCompact.length >= 5
        ? typoBudgetForLength(qCompact.length)
        : 0;

    for (final token in entry.packageTokens) {
      if (token == qCompact) {
        bestScore = math.max(bestScore, 300);
      } else if (token.startsWith(qCompact)) {
        bestScore = math.max(
          bestScore,
          260 - (token.length - qCompact.length).clamp(0, 40),
        );
      } else if (qCompact.length >= 3 && token.contains(qCompact)) {
        final idx = token.indexOf(qCompact);
        bestScore = math.max(bestScore, 200 - idx * 4);
      } else if (maxEdits > 0 && token.length + maxEdits >= qCompact.length) {
        final res = prefixDamerauLevenshtein(qCompact, token, 0, maxEdits);
        if (res != null) {
          bestScore = math.max(bestScore, 140 - res.edits * 45);
        }
      }
    }

    if (bestScore < 0) return null;
    return MatchCandidate(
      tier: 7,
      score: bestScore,
      highlights: const [],
    );
  }
}
