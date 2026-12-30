import 'dart:io';
import 'dart:math' as math;

import 'path_utils.dart';
import 'shot.dart';

typedef AppLabelResolver = String? Function(String pkg);

final class DateRangeFilter {
  const DateRangeFilter({this.from, this.to});

  final String? from;
  final String? to;

  bool get isActive => from != null || to != null;

  bool matches(String day) {
    final start = from;
    if (start != null && day.compareTo(start) < 0) return false;
    final end = to;
    if (end != null && day.compareTo(end) > 0) return false;
    return true;
  }

  String get displayLabel {
    final start = from;
    final end = to;
    if (start != null && end != null) {
      return start == end ? start : '$start 至 $end';
    }
    if (start != null) return '$start 起';
    if (end != null) return '截至 $end';
    return '全部日期';
  }

  @override
  bool operator ==(Object other) =>
      other is DateRangeFilter && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

final class ShotDay {
  ShotDay({required this.day, required this.items});

  final String day;
  final List<Shot> items;
}

abstract final class ShotCatalog {
  static const Map<String, String> knownAppNames = {
    'com.tencent.mm': '微信',
    'tv.danmaku.bili': 'B站',
    'com.bilibili.star.bili': 'B站',
    'com.miHoYo.Yuanshen': '原神',
    'com.tencent.mobileqq': 'QQ',
    'com.able.wisdomtree': '智慧树',
    'com.hypergryph.arknights': '明日方舟',
    'com.sina.weibo': '微博',
    'com.microsoft.emmx': 'Edge',
    'com.quark.browser': '夸克',
    'com.kugou.android': '酷狗音乐',
    'com.baidu.tieba': '贴吧',
    'com.taobao.taobao': '淘宝',
    'com.ss.android.ugc.aweme': '抖音',
    'com.jingdong.app.mall': '京东',
    'com.xunmeng.pinduoduo': '拼多多',
    'com.eg.android.AlipayGphone': '支付宝',
    'com.xingin.xhs': '小红书',
    'com.deepseek.chat': 'DeepSeek',
    'io.github.ccch1mneyyy.dsh_app': 'DSH',
    'com.miui.home': '桌面',
    'lockscreen': '锁屏',
    'com.android.mms': '短信',
    'com.miui.gallery': '相册',
  };

  static final RegExp _pkgRegex = RegExp(
    r'((?:com|cn|org|io|tv|net|me|app)\.[A-Za-z0-9_.]+)',
  );
  static final RegExp _trailingSepRegex = RegExp(r'[-_]+$');
  static final RegExp _collisionSuffixRegex = RegExp(r'_\d+$');
  static final RegExp _editSuffixRegex = RegExp(
    r'[-_]?\d{9,}edit$',
    caseSensitive: false,
  );
  static final RegExp _dateRegex = RegExp(
    r'(\d{4})-?(\d{2})-?(\d{2})[-_ ]?(\d{2})[-:]?(\d{2})[-:]?(\d{2})',
  );

  static const List<String> _knownDirs = [
    'DCIM/Screenshots',
    'DCIM/ScreenShots',
    'DCIM/screenshots',
    'DCIM/截屏',
    'DCIM/截图',
    'Pictures/Screenshots',
    'Pictures/ScreenShots',
    'Pictures/截屏',
    'Pictures/截图',
    'Screenshots',
    '截图',
  ];

  static const List<String> _parentDirs = ['DCIM', 'Pictures'];
  static const List<String> _weekdays = ['日', '一', '二', '三', '四', '五', '六'];

  static String fallbackAppLabel(String pkg) =>
      pkg.contains('.') ? pkg.substring(pkg.lastIndexOf('.') + 1) : pkg;

  static String resolveAppLabel(String pkg, [AppLabelResolver? resolver]) {
    final mapped = knownAppNames[pkg];
    if (mapped != null) return mapped;
    if (resolver != null) {
      try {
        final label = resolver(pkg);
        if (label != null && label.isNotEmpty) return label;
      } catch (_) {}
    }
    return fallbackAppLabel(pkg);
  }

  static bool isSupportedImage(String lowerName) =>
      isSupportedImageName(lowerName);

  static bool hasScreenshots(Directory? dir) {
    if (dir == null || !dir.existsSync()) return false;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final lower = basename(entity.path).toLowerCase();
        if (isSupportedImage(lower) && lower.startsWith('screenshot')) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  static Directory pickSourceDir(Directory currentDir, Directory externalRoot) {
    if (hasScreenshots(currentDir)) return currentDir;
    for (final known in _knownDirs) {
      final dir = joinSubdir(externalRoot, known);
      if (hasScreenshots(dir)) return dir;
    }
    for (final parentName in _parentDirs) {
      final parent = joinSubdir(externalRoot, parentName);
      if (!parent.existsSync()) continue;
      try {
        for (final entity in parent.listSync(followLinks: false)) {
          if (entity is! Directory) continue;
          final name = basename(entity.path);
          final lower = name.toLowerCase();
          if ((lower.contains('screen') || name.contains('截')) &&
              hasScreenshots(entity)) {
            return entity;
          }
        }
      } catch (_) {}
    }
    return currentDir;
  }

  static String? extractPackageNameFromBase(String base) {
    final pm = _pkgRegex.firstMatch(base);
    if (pm == null) return null;
    var pkg = pm.group(1)!.replaceAll(_trailingSepRegex, '');
    pkg = pkg.replaceAll(_collisionSuffixRegex, '');
    pkg = pkg.replaceAll(_editSuffixRegex, '');
    pkg = pkg.replaceAll(_trailingSepRegex, '');
    return pkg;
  }

  static ({int ts, String day}) parseTimestampAndDay(
    String base,
    int fallbackMtimeMs,
  ) {
    final dm = _dateRegex.firstMatch(base);
    final parsed = dm == null ? null : _parseTimestamp(dm);
    if (dm != null && parsed != null) {
      return (
        ts: parsed,
        day: '${dm.group(1)}-${dm.group(2)}-${dm.group(3)}',
      );
    }
    return (
      ts: fallbackMtimeMs,
      day: formatYmd(DateTime.fromMillisecondsSinceEpoch(fallbackMtimeMs)),
    );
  }

  static List<Shot> scanDirectory(Directory dir, {AppLabelResolver? resolver}) {
    final found = <Shot>[];
    if (!dir.existsSync()) return found;
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        final name = basename(entity.path);
        if (!isSupportedImage(name.toLowerCase())) continue;
        final stat = entity.statSync();
        final mtimeMs = stat.modified.millisecondsSinceEpoch;
        final dot = name.lastIndexOf('.');
        final base = dot > 0 ? name.substring(0, dot) : name;
        final pkg = extractPackageNameFromBase(base);
        final parsed = parseTimestampAndDay(base, mtimeMs);
        final app = pkg == null ? '其他图片' : resolveAppLabel(pkg, resolver);
        found.add(
          Shot(
            name: name,
            app: app,
            day: parsed.day,
            dateText: parsed.day,
            ts: parsed.ts,
            dirPath: dir.path,
            packageName: pkg,
            fileSize: stat.size,
            fileMtimeMs: mtimeMs,
          ),
        );
      }
    } catch (_) {}
    sortShotsNewestFirst(found);
    return found;
  }

  static Map<String, int> countByApp(List<Shot> shots) {
    final counts = <String, int>{};
    for (final shot in shots) {
      counts[shot.app] = (counts[shot.app] ?? 0) + 1;
    }
    final order = counts.keys.toList()
      ..sort((a, b) {
        final diff = counts[b]! - counts[a]!;
        return diff != 0 ? diff : a.compareTo(b);
      });
    return {for (final app in order) app: counts[app]!};
  }

  static List<ShotDay> groupByDay(
    List<Shot> all, {
    String? appName,
    DateRangeFilter? filter,
  }) {
    final days = <ShotDay>[];
    ShotDay? current;
    for (final shot in all) {
      if (appName != null && shot.app != appName) continue;
      if (filter != null && !filter.matches(shot.day)) continue;
      if (current == null || current.day != shot.day) {
        current = ShotDay(day: shot.day, items: <Shot>[]);
        days.add(current);
      }
      current.items.add(shot);
    }
    return days;
  }

  static String formatDayLabel(String ymd) {
    final dt = parseYmd(ymd);
    if (dt == null) return ymd;
    return '${dt.month}月${dt.day}日 周${_weekdays[dt.weekday % 7]}';
  }

  static String formatScrollbarDateLabel(String ymd, {int? referenceYear}) {
    final dt = parseYmd(ymd);
    if (dt == null) return ymd;
    return _formatScrollbarDate(dt, referenceYear: referenceYear);
  }

  static String formatScrollbarDateFromEpochMs(
    int epochMs, {
    int? referenceYear,
  }) {
    if (epochMs <= 0) return '';
    return _formatScrollbarDate(
      DateTime.fromMillisecondsSinceEpoch(epochMs),
      referenceYear: referenceYear,
    );
  }

  static String _formatScrollbarDate(DateTime dt, {int? referenceYear}) {
    final refYear = referenceYear ?? DateTime.now().year;
    if (dt.year == refYear) {
      return '${dt.month}月${dt.day}日';
    }
    return '${dt.year}年${dt.month}月${dt.day}日';
  }

  static int daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

  static ({int? cacheWidth, int? cacheHeight}) computeDecodeDimensions(
    int rawWidth,
    int rawHeight, {
    required int maxSide,
    required int maxPixels,
  }) {
    if (rawWidth <= 0 || rawHeight <= 0) {
      return (cacheWidth: null, cacheHeight: null);
    }
    final longest = math.max(rawWidth, rawHeight).toDouble();
    final sideScale = longest > maxSide ? maxSide / longest : 1.0;
    final totalPixels = rawWidth.toDouble() * rawHeight.toDouble();
    final pixelScale = totalPixels > maxPixels
        ? math.sqrt(maxPixels / totalPixels)
        : 1.0;
    final scale = math.min(sideScale, pixelScale);
    if (scale >= 1.0) {
      return (cacheWidth: rawWidth, cacheHeight: rawHeight);
    }
    return (
      cacheWidth: math.max(1, (rawWidth * scale).round()),
      cacheHeight: math.max(1, (rawHeight * scale).round()),
    );
  }

  static int? _parseTimestamp(RegExpMatch dm) {
    final y = int.tryParse(dm.group(1)!);
    final m = int.tryParse(dm.group(2)!);
    final d = int.tryParse(dm.group(3)!);
    final hh = int.tryParse(dm.group(4)!);
    final mm = int.tryParse(dm.group(5)!);
    final ss = int.tryParse(dm.group(6)!);
    if (y == null ||
        m == null ||
        d == null ||
        hh == null ||
        mm == null ||
        ss == null) {
      return null;
    }
    if (m < 1 || m > 12 || d < 1 || d > 31 || hh > 23 || mm > 59 || ss > 59) {
      return null;
    }
    final dt = DateTime(y, m, d, hh, mm, ss);
    if (dt.year != y || dt.month != m || dt.day != d) {
      return null;
    }
    return dt.millisecondsSinceEpoch;
  }
}
