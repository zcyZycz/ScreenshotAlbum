import 'dart:typed_data';

final class HighlightSpan {
  const HighlightSpan(this.start, this.end);

  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is HighlightSpan && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'HighlightSpan($start, $end)';
}

final class CompactText {
  const CompactText({
    required this.text,
    required this.origStart,
    required this.origEnd,
    required this.isBoundary,
    required this.boundaryStarts,
  });

  final String text;
  final Int32List origStart;
  final Int32List origEnd;
  final Uint8List isBoundary;
  final Int32List boundaryStarts;
}

final class CharUnit {
  const CharUnit({
    required this.origStart,
    required this.origEnd,
    required this.normalized,
    required this.syllables,
    required this.isHan,
    required this.isBoundary,
  });

  final int origStart;
  final int origEnd;
  final String normalized;
  final List<String> syllables;
  final bool isHan;
  final bool isBoundary;
}

final class NormalizedQuery {
  const NormalizedQuery({
    required this.normalized,
    required this.compact,
    required this.terms,
  });

  final String normalized;
  final String compact;
  final List<String> terms;
}

const Map<int, String> _nfkcCompatMap = {
  0x00B2: '2',
  0x00B3: '3',
  0x00B9: '1',
  0x2070: '0',
  0x2074: '4',
  0x2075: '5',
  0x2076: '6',
  0x2077: '7',
  0x2078: '8',
  0x2079: '9',
  0x2080: '0',
  0x2081: '1',
  0x2082: '2',
  0x2083: '3',
  0x2084: '4',
  0x2085: '5',
  0x2086: '6',
  0x2087: '7',
  0x2088: '8',
  0x2089: '9',
  0xFB00: 'ff',
  0xFB01: 'fi',
  0xFB02: 'fl',
  0xFB03: 'ffi',
  0xFB04: 'ffl',
  0xFB05: 'st',
  0xFB06: 'st',
  0x2122: 'tm',
};

bool isHighSurrogate(int codeUnit) => codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

bool isLowSurrogate(int codeUnit) => codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

bool isSearchWhitespace(int codePoint) =>
    codePoint == 0x20 ||
    codePoint == 0x09 ||
    codePoint == 0x0A ||
    codePoint == 0x0D ||
    codePoint == 0x00A0 ||
    codePoint == 0x1680 ||
    (codePoint >= 0x2000 && codePoint <= 0x200A) ||
    codePoint == 0x202F ||
    codePoint == 0x205F ||
    codePoint == 0x3000;

bool isImeSeparator(int codePoint) =>
    codePoint == 0x27 ||
    codePoint == 0x2019 ||
    codePoint == 0x200B ||
    codePoint == 0xFEFF;

bool isPunctuationSeparator(int codePoint) =>
    codePoint == 0x2D ||
    codePoint == 0x5F ||
    codePoint == 0x2E ||
    codePoint == 0x2F;

bool isHanCodePoint(int codePoint) =>
    (codePoint >= 0x3400 && codePoint <= 0x4DBF) ||
    (codePoint >= 0x4E00 && codePoint <= 0x9FFF) ||
    (codePoint >= 0xF900 && codePoint <= 0xFAFF) ||
    (codePoint >= 0x20000 && codePoint <= 0x2FA1F);

String foldCodePoint(int codePoint) {
  if (isSearchWhitespace(codePoint)) return ' ';
  final compat = _nfkcCompatMap[codePoint];
  if (compat != null) return compat;
  if (codePoint >= 0xFF01 && codePoint <= 0xFF5E) {
    final ascii = codePoint - 0xFEE0;
    if (ascii >= 0x41 && ascii <= 0x5A) {
      return String.fromCharCode(ascii + 32);
    }
    return String.fromCharCode(ascii);
  }
  if (codePoint >= 0x41 && codePoint <= 0x5A) {
    return String.fromCharCode(codePoint + 32);
  }
  if (codePoint < 0x80) {
    return String.fromCharCode(codePoint);
  }
  return String.fromCharCode(codePoint).toLowerCase();
}

({int codePoint, int nextIndex}) readCodePoint(String text, int index) {
  final first = text.codeUnitAt(index);
  if (isHighSurrogate(first) && index + 1 < text.length) {
    final second = text.codeUnitAt(index + 1);
    if (isLowSurrogate(second)) {
      final cp = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00);
      return (codePoint: cp, nextIndex: index + 2);
    }
  }
  return (codePoint: first, nextIndex: index + 1);
}

NormalizedQuery normalizeSearchQuery(String raw) {
  final normBuf = StringBuffer();
  final compactBuf = StringBuffer();
  final terms = <String>[];
  final termBuf = StringBuffer();

  var i = 0;
  while (i < raw.length) {
    final step = readCodePoint(raw, i);
    final cp = step.codePoint;
    i = step.nextIndex;
    if (isImeSeparator(cp)) continue;
    if (isSearchWhitespace(cp)) {
      normBuf.write(' ');
      if (termBuf.isNotEmpty) {
        terms.add(termBuf.toString());
        termBuf.clear();
      }
      continue;
    }
    final folded = foldCodePoint(cp);
    normBuf.write(folded);
    compactBuf.write(folded);
    termBuf.write(folded);
  }
  if (termBuf.isNotEmpty) {
    terms.add(termBuf.toString());
  }
  return NormalizedQuery(
    normalized: normBuf.toString().trim(),
    compact: compactBuf.toString(),
    terms: terms,
  );
}

int _alignStartToCodePoint(String source, int index) {
  final clamped = index.clamp(0, source.length);
  if (clamped > 0 &&
      clamped < source.length &&
      isLowSurrogate(source.codeUnitAt(clamped)) &&
      isHighSurrogate(source.codeUnitAt(clamped - 1))) {
    return clamped - 1;
  }
  return clamped;
}

int _alignEndToCodePoint(String source, int index) {
  final clamped = index.clamp(0, source.length);
  if (clamped > 0 &&
      clamped < source.length &&
      isLowSurrogate(source.codeUnitAt(clamped)) &&
      isHighSurrogate(source.codeUnitAt(clamped - 1))) {
    return clamped + 1;
  }
  return clamped;
}

List<HighlightSpan> mergeHighlightSpans(
  List<HighlightSpan> raw,
  String source,
) {
  if (raw.isEmpty || source.isEmpty) return const [];
  final clamped = <HighlightSpan>[];
  for (final s in raw) {
    final a = _alignStartToCodePoint(source, s.start);
    final b = _alignEndToCodePoint(source, s.end);
    if (b > a) {
      clamped.add(HighlightSpan(a, b));
    }
  }
  if (clamped.isEmpty) return const [];
  clamped.sort((a, b) {
    final diff = a.start.compareTo(b.start);
    return diff != 0 ? diff : a.end.compareTo(b.end);
  });
  final merged = <HighlightSpan>[clamped.first];
  for (var i = 1; i < clamped.length; i++) {
    final next = clamped[i];
    final last = merged.last;
    if (next.start <= last.end) {
      if (next.end > last.end) {
        merged[merged.length - 1] = HighlightSpan(last.start, next.end);
      }
    } else {
      merged.add(next);
    }
  }
  return List<HighlightSpan>.unmodifiable(merged);
}

List<HighlightSpan> spansFromRange(
  Int32List origStart,
  Int32List origEnd,
  int start,
  int end,
  String source,
) {
  final raw = <HighlightSpan>[
    for (var i = start; i < end && i < origStart.length; i++)
      HighlightSpan(origStart[i], origEnd[i]),
  ];
  return mergeHighlightSpans(raw, source);
}
