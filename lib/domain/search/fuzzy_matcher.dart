import 'dart:math' as math;
import 'dart:typed_data';

import 'search_text.dart';

final class MatchCandidate {
  const MatchCandidate({
    required this.tier,
    required this.score,
    required this.highlights,
  });

  final int tier;
  final int score;
  final List<HighlightSpan> highlights;
}

final class PinyinProjection {
  const PinyinProjection({
    required this.full,
    required this.origStart,
    required this.origEnd,
    required this.syllableStarts,
  });

  final String full;
  final Int32List origStart;
  final Int32List origEnd;
  final Int32List syllableStarts;
}

List<PinyinProjection> buildPinyinProjections(List<CharUnit> units) {
  if (units.isEmpty) return const [];
  var polyCount = 0;
  for (final u in units) {
    if (u.isHan && u.syllables.length > 1) polyCount++;
  }
  final maxPerUnit = polyCount <= 1 ? 4 : (polyCount <= 4 ? 2 : 1);
  const maxForms = 24;

  var combos = <List<({String text, int start, int end, bool isStart})>>[
    const [],
  ];
  for (final unit in units) {
    final List<String> choices;
    if (unit.isHan && unit.syllables.isNotEmpty) {
      choices = unit.syllables.length > maxPerUnit
          ? unit.syllables.sublist(0, maxPerUnit)
          : unit.syllables;
    } else {
      choices = <String>[unit.normalized];
    }
    final next = <List<({String text, int start, int end, bool isStart})>>[];
    for (final prefix in combos) {
      for (final choice in choices) {
        next.add([
          ...prefix,
          (
            text: choice,
            start: unit.origStart,
            end: unit.origEnd,
            isStart: unit.isBoundary,
          ),
        ]);
        if (next.length >= maxForms) break;
      }
      if (next.length >= maxForms) break;
    }
    combos = next;
  }

  final projections = <PinyinProjection>[];
  final seenFull = <String>{};
  for (final combo in combos) {
    final buf = StringBuffer();
    final startsOut = <int>[];
    final endsOut = <int>[];
    final sylStarts = <int>[];
    for (final piece in combo) {
      if (piece.isStart) {
        sylStarts.add(buf.length);
      }
      buf.write(piece.text);
      for (var k = 0; k < piece.text.length; k++) {
        startsOut.add(piece.start);
        endsOut.add(piece.end);
      }
    }
    final full = buf.toString();
    if (seenFull.add(full)) {
      projections.add(
        PinyinProjection(
          full: full,
          origStart: Int32List.fromList(startsOut),
          origEnd: Int32List.fromList(endsOut),
          syllableStarts: Int32List.fromList(sylStarts),
        ),
      );
    }
  }
  return projections;
}

MatchCandidate? matchSyllableAligned({
  required String appName,
  required List<CharUnit> units,
  required String qCompact,
}) {
  final uLen = units.length;
  final qLen = qCompact.length;
  if (uLen == 0 || qLen == 0) return null;

  final firstCode = qCompact.codeUnitAt(0);
  var hasCandidateStart = false;
  for (var i = 0; i < uLen; i++) {
    final unit = units[i];
    if (unit.normalized.isNotEmpty && unit.normalized.codeUnitAt(0) == firstCode) {
      hasCandidateStart = true;
      break;
    }
    if (unit.isHan) {
      for (final syl in unit.syllables) {
        if (syl.isNotEmpty && syl.codeUnitAt(0) == firstCode) {
          hasCandidateStart = true;
          break;
        }
      }
      if (hasCandidateStart) break;
    }
  }
  if (!hasCandidateStart) return null;

  final memo = Int32List(uLen * qLen)..fillRange(0, uLen * qLen, -1);

  int solve(int uIdx, int qIdx) {
    if (qIdx == qLen) return uIdx << 12;
    if (uIdx >= uLen) return -2;
    final key = uIdx * qLen + qIdx;
    final cached = memo[key];
    if (cached != -1) return cached;

    final unit = units[uIdx];
    final rem = qLen - qIdx;
    var best = -2;

    void consider(int candidate) {
      if (candidate < 0) return;
      if (best < 0 || (candidate & 0xFFF) > (best & 0xFFF)) {
        best = candidate;
      }
    }

    if (qCompact.startsWith(unit.normalized, qIdx)) {
      final next = solve(uIdx + 1, qIdx + unit.normalized.length);
      if (next >= 0) {
        consider(next + 1);
      }
    }

    if (unit.isHan && unit.syllables.isNotEmpty) {
      final firstCode = qCompact.codeUnitAt(qIdx);
      var anyInitialMatched = false;

      for (final syl in unit.syllables) {
        if (syl.isEmpty || syl.codeUnitAt(0) != firstCode) continue;
        anyInitialMatched = true;

        if (rem >= syl.length && qCompact.startsWith(syl, qIdx)) {
          final next = solve(uIdx + 1, qIdx + syl.length);
          if (next >= 0) {
            consider(next + 1);
          }
        }
        if (rem <= syl.length && _startsWithSlice(syl, qCompact, qIdx, rem)) {
          final endEncoded = ((uIdx + 1) << 12) | (rem == syl.length ? 1 : 0);
          consider(endEncoded);
        }
      }

      if (anyInitialMatched && rem > 1) {
        final next = solve(uIdx + 1, qIdx + 1);
        if (next >= 0) {
          consider(next);
        }
      }
    }

    memo[key] = best;
    return best;
  }

  MatchCandidate? bestMatch;
  for (var start = 0; start < uLen; start++) {
    final encoded = solve(start, 0);
    if (encoded < 0) continue;
    final endUnit = encoded >> 12;
    final fullSyllables = encoded & 0xFFF;
    final tier = start == 0 ? 3 : 4;
    final score =
        (start == 0 ? 700 : 620) +
        fullSyllables * 30 -
        start * 12 -
        (endUnit - start) * 4;
    if (bestMatch == null ||
        tier < bestMatch.tier ||
        (tier == bestMatch.tier && score > bestMatch.score)) {
      final spans = [
        for (var u = start; u < endUnit; u++)
          HighlightSpan(units[u].origStart, units[u].origEnd),
      ];
      bestMatch = MatchCandidate(
        tier: tier,
        score: score,
        highlights: mergeHighlightSpans(spans, appName),
      );
    }
  }
  return bestMatch;
}

bool _startsWithSlice(String target, String query, int qOffset, int len) {
  if (target.length < len) return false;
  for (var i = 0; i < len; i++) {
    if (target.codeUnitAt(i) != query.codeUnitAt(qOffset + i)) return false;
  }
  return true;
}

MatchCandidate? matchSubsequence({
  required String appName,
  required CompactText compact,
  required String qCompact,
}) {
  final qLen = qCompact.length;
  if (qLen < 2) return null;
  final text = compact.text;
  final tLen = text.length;
  if (qLen > tLen) return null;

  var qi = 0;
  for (var ti = 0; ti < tLen && qi < qLen; ti++) {
    if (text.codeUnitAt(ti) == qCompact.codeUnitAt(qi)) qi++;
  }
  if (qi < qLen) return null;

  const negInf = -1000000;
  final dp = Int32List(qLen * tLen)..fillRange(0, qLen * tLen, negInf);
  final prev = Int32List(qLen * tLen)..fillRange(0, qLen * tLen, -1);

  for (var ti = 0; ti < tLen; ti++) {
    if (text.codeUnitAt(ti) == qCompact.codeUnitAt(0)) {
      var score = 16;
      if (ti == 0) score += 28;
      if (compact.isBoundary[ti] == 1) score += 22;
      score -= ti * 2;
      dp[ti] = score;
    }
  }

  for (var r = 1; r < qLen; r++) {
    final qCode = qCompact.codeUnitAt(r);
    final prevRow = (r - 1) * tLen;
    final currRow = r * tLen;
    var bestPrevScore = negInf;
    var bestPrevCol = -1;
    for (var ti = r; ti < tLen; ti++) {
      final prevVal = dp[prevRow + ti - 1];
      if (prevVal > negInf) {
        final carried = prevVal - 2;
        if (carried > bestPrevScore) {
          bestPrevScore = carried;
          bestPrevCol = ti - 1;
        }
      }
      if (bestPrevScore > negInf) {
        bestPrevScore -= 2;
      }
      if (text.codeUnitAt(ti) != qCode) continue;

      var bestHere = negInf;
      var parent = -1;
      if (prevVal > negInf) {
        final consecutive = prevVal + 20;
        if (consecutive > bestHere) {
          bestHere = consecutive;
          parent = ti - 1;
        }
      }
      if (bestPrevScore > bestHere && bestPrevCol >= 0) {
        bestHere = bestPrevScore;
        parent = bestPrevCol;
      }
      if (bestHere > negInf) {
        var bonus = 14;
        if (compact.isBoundary[ti] == 1) bonus += 20;
        dp[currRow + ti] = bestHere + bonus;
        prev[currRow + ti] = parent;
      }
    }
  }

  final lastRow = (qLen - 1) * tLen;
  var bestEnd = -1;
  var bestScore = negInf;
  for (var ti = qLen - 1; ti < tLen; ti++) {
    final v = dp[lastRow + ti];
    if (v > bestScore) {
      bestScore = v;
      bestEnd = ti;
    }
  }
  if (bestEnd < 0) return null;

  final matchedCols = Int32List(qLen);
  var col = bestEnd;
  for (var r = qLen - 1; r >= 0; r--) {
    matchedCols[r] = col;
    col = prev[r * tLen + col];
  }

  var boundaryHits = 0;
  for (var i = 0; i < qLen; i++) {
    if (compact.isBoundary[matchedCols[i]] == 1) boundaryHits++;
  }
  final span = matchedCols[qLen - 1] - matchedCols[0] + 1;

  if (qLen == 2) {
    if (boundaryHits < 2) return null;
  } else if (qLen == 3) {
    final hasTwoCharPrefix =
        matchedCols[0] == 0 && matchedCols[1] == 1 && span <= 5;
    if (boundaryHits < 2 && !hasTwoCharPrefix) return null;
  } else {
    if (boundaryHits == 0 && span > qLen * 2 + 2) return null;
  }

  final spans = <HighlightSpan>[
    for (var i = 0; i < qLen; i++)
      HighlightSpan(
        compact.origStart[matchedCols[i]],
        compact.origEnd[matchedCols[i]],
      ),
  ];
  return MatchCandidate(
    tier: 5,
    score: 500 + bestScore - span * 3,
    highlights: mergeHighlightSpans(spans, appName),
  );
}

int typoBudgetForLength(int len) {
  if (len < 4) return 0;
  if (len <= 7) return 1;
  return 2;
}

MatchCandidate? matchTypo({
  required String appName,
  required CompactText compact,
  required List<CharUnit> units,
  required int maxPinyinLen,
  required int asciiMask,
  required List<PinyinProjection> Function() pinyinFormsOf,
  required String qCompact,
}) {
  final qLen = qCompact.length;
  final maxEdits = typoBudgetForLength(qLen);
  if (maxEdits == 0) return null;

  final q0 = qCompact.codeUnitAt(0);
  final q1 = qLen > 1 ? qCompact.codeUnitAt(1) : -1;
  var qPrefixMask = 0;
  if (q0 >= 0x61 && q0 <= 0x7A) qPrefixMask |= 1 << (q0 - 0x61);
  if (q1 >= 0x61 && q1 <= 0x7A) qPrefixMask |= 1 << (q1 - 0x61);
  if (qPrefixMask != 0 && (asciiMask & qPrefixMask) == 0) {
    return null;
  }

  var canMatchCompact = false;
  if (compact.text.length + maxEdits >= qLen) {
    for (var s = 0; s < compact.boundaryStarts.length; s++) {
      final idx = compact.boundaryStarts[s];
      final c0 = compact.text.codeUnitAt(idx);
      final c1 = idx + 1 < compact.text.length
          ? compact.text.codeUnitAt(idx + 1)
          : -1;
      if (c0 == q0 ||
          (q1 != -1 && (c0 == q1 || (maxEdits >= 2 && c1 == q1)))) {
        canMatchCompact = true;
        break;
      }
    }
  }

  var canMatchPinyin = false;
  if (maxPinyinLen + maxEdits >= qLen) {
    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      if (!unit.isHan) continue;
      for (final syl in unit.syllables) {
        if (syl.isEmpty) continue;
        final c0 = syl.codeUnitAt(0);
        final c1 = syl.length > 1 ? syl.codeUnitAt(1) : -1;
        if (c0 == q0 ||
            (q1 != -1 &&
                (c0 == q1 ||
                    (maxEdits >= 2 &&
                        c1 == q1 &&
                        (qLen <= 2 ||
                            syl.length <= 2 ||
                            syl.codeUnitAt(2) == qCompact.codeUnitAt(2)))))) {
          canMatchPinyin = true;
          break;
        }
      }
      if (canMatchPinyin) break;
    }
  }
  if (!canMatchCompact && !canMatchPinyin) return null;

  MatchCandidate? best;

  void considerTarget(
    String target,
    Int32List origStart,
    Int32List origEnd,
    Int32List startOffsets,
    int baseBonus,
  ) {
    if (target.isEmpty) return;
    for (var s = 0; s < startOffsets.length; s++) {
      final start = startOffsets[s];
      if (target.length - start + maxEdits < qLen) continue;
      final res = prefixDamerauLevenshtein(qCompact, target, start, maxEdits);
      if (res == null) continue;
      final score =
          400 +
          baseBonus -
          res.edits * 90 -
          start * 8 -
          (res.matchedLen - qLen).abs() * 6;
      if (best == null || score > best!.score) {
        best = MatchCandidate(
          tier: 6,
          score: score,
          highlights: spansFromRange(
            origStart,
            origEnd,
            start,
            start + res.matchedLen,
            appName,
          ),
        );
      }
    }
  }

  if (canMatchCompact) {
    considerTarget(
      compact.text,
      compact.origStart,
      compact.origEnd,
      compact.boundaryStarts,
      30,
    );
  }

  if (canMatchPinyin) {
    for (final form in pinyinFormsOf()) {
      final starts = form.syllableStarts.isNotEmpty
          ? form.syllableStarts
          : Int32List.fromList(const [0]);
      considerTarget(form.full, form.origStart, form.origEnd, starts, 15);
    }
  }

  return best;
}

({int edits, int matchedLen})? prefixDamerauLevenshtein(
  String query,
  String target,
  int targetStart,
  int maxEdits,
) {
  final m = query.length;
  final rem = target.length - targetStart;
  if (m == 0 || rem <= 0) return null;

  final firstMatches = query.codeUnitAt(0) == target.codeUnitAt(targetStart);
  final firstTwoSwapped =
      m >= 2 &&
      rem >= 2 &&
      query.codeUnitAt(0) == target.codeUnitAt(targetStart + 1) &&
      query.codeUnitAt(1) == target.codeUnitAt(targetStart);
  final effectiveBudget = (firstMatches || firstTwoSwapped)
      ? maxEdits
      : maxEdits - 1;
  if (effectiveBudget <= 0) return null;

  final maxN = math.min(rem, m + effectiveBudget);
  final minN = math.max(1, m - effectiveBudget);
  if (maxN < minN) return null;

  final cols = maxN + 1;
  var prev2 = Int32List(cols);
  var prev1 = Int32List(cols);
  var curr = Int32List(cols);
  for (var j = 0; j < cols; j++) {
    prev1[j] = j;
  }

  for (var i = 1; i <= m; i++) {
    curr[0] = i;
    final qCode = query.codeUnitAt(i - 1);
    var rowMin = i;
    for (var j = 1; j <= maxN; j++) {
      final tCode = target.codeUnitAt(targetStart + j - 1);
      final cost = qCode == tCode ? 0 : 1;
      var val = prev1[j] + 1;
      final ins = curr[j - 1] + 1;
      if (ins < val) val = ins;
      final sub = prev1[j - 1] + cost;
      if (sub < val) val = sub;
      if (i > 1 &&
          j > 1 &&
          qCode == target.codeUnitAt(targetStart + j - 2) &&
          query.codeUnitAt(i - 2) == tCode) {
        final trans = prev2[j - 2] + 1;
        if (trans < val) val = trans;
      }
      curr[j] = val;
      if (val < rowMin) rowMin = val;
    }
    if (rowMin > effectiveBudget) {
      return null;
    }
    final tmp = prev2;
    prev2 = prev1;
    prev1 = curr;
    curr = tmp;
  }

  var bestEdits = effectiveBudget + 1;
  var bestLen = 0;
  for (var j = minN; j <= maxN; j++) {
    final d = prev1[j];
    if (d < bestEdits ||
        (d == bestEdits && (j - m).abs() < (bestLen - m).abs())) {
      bestEdits = d;
      bestLen = j;
    }
  }
  if (bestEdits > effectiveBudget) return null;
  final totalCost = (firstMatches || firstTwoSwapped)
      ? bestEdits
      : bestEdits + 1;
  if (totalCost > maxEdits) return null;
  return (edits: totalCost, matchedLen: bestLen);
}
