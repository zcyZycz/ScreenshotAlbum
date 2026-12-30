import 'package:flutter_test/flutter_test.dart';
import 'package:screenshot_album/domain/app_search.dart';

AppSearchIndex _buildRealWorldCorpus() {
  final apps = <String, (int count, List<String> pkgs)>{
    'B站': (278, ['tv.danmaku.bili']),
    'BlueArchive': (238, ['com.RoamingStar.BlueArchive']),
    '其他图片': (201, []),
    '微博': (187, ['com.sina.weibo', 'com.sina.weibolite']),
    '小红书': (117, ['com.xingin.xhs']),
    'Chrome': (111, ['com.android.chrome']),
    '微信': (76, ['com.tencent.mm']),
    'QQ': (70, ['com.tencent.mobileqq']),
    '桌面': (69, ['com.miui.home']),
    '酷安': (62, ['com.coolapk.market']),
    'Settings': (62, ['com.android.settings']),
    'Phigros': (59, ['com.PigeonGames.Phigros']),
    '手机管家': (52, ['com.miui.securitycenter']),
    '相册': (41, ['com.miui.gallery']),
    'ChatGPT': (36, ['com.openai.chatgpt']),
    '椒盐音乐': (35, ['com.salt.music']),
    '闲鱼': (26, ['com.taobao.idlefish']),
    '网易云音乐': (24, ['com.netease.cloudmusic']),
    '淘宝': (24, ['com.taobao.taobao']),
    '支付宝': (21, ['com.eg.android.AlipayGphone']),
    'X': (20, ['com.twitter.android']),
    '原神': (18, ['com.miHoYo.Yuanshen']),
    '明日方舟': (16, ['com.hypergryph.arknights']),
    '抖音': (15, ['com.ss.android.ugc.aweme']),
    '京东': (14, ['com.jingdong.app.mall']),
    '拼多多': (13, ['com.xunmeng.pinduoduo']),
    'Edge': (12, ['com.microsoft.emmx']),
    '夸克': (11, ['com.quark.browser']),
    '贴吧': (10, ['com.baidu.tieba']),
    '酷狗音乐': (9, ['com.kugou.android']),
    'DeepSeek': (8, ['com.deepseek.chat']),
    '新加坡地铁': (7, ['sg.mrt.guide']),
    '重庆银行': (6, ['cn.cqbank.mobile']),
    '中国银行': (5, ['com.chinamworld.bocmbci']),
    '长途客运': (4, ['com.example.coach']),
    '音乐播放器': (3, ['com.example.musicplayer']),
    '绿色守护': (2, ['com.oasisfeng.greenify']),
    'MDGram': (25, ['app.mdgram.android', 'org.telegram.mdgram']),
  };

  for (var i = 0; i < 205; i++) {
    apps['测试应用_$i'] = (1, ['com.vendor$i.sampleapp$i']);
  }

  final order = apps.keys.toList()
    ..sort((a, b) => apps[b]!.$1.compareTo(apps[a]!.$1));
  return AppSearchIndex.build(
    apps: order,
    appCounts: {for (final k in order) k: apps[k]!.$1},
    packagesByApp: {for (final k in order) k: apps[k]!.$2},
  );
}

void main() {
  late AppSearchIndex index;

  setUpAll(() {
    index = _buildRealWorldCorpus();
  });

  test('corpus has 240+ apps and empty query returns full list without highlights', () {
    expect(index.length, greaterThanOrEqualTo(240));
    final all = index.search('   ');
    expect(all.length, index.length);
    expect(all.first.appName, 'B站');
    expect(all.first.highlights, isEmpty);
  });

  test('normalization handles extra/missing spaces, case, and full-width characters', () {
    final spaceBlue = index.search('Blue Archive');
    expect(spaceBlue.first.appName, 'BlueArchive');
    expect(spaceBlue.first.tier, 0);
    expect(spaceBlue.first.highlights, const [HighlightSpan(0, 11)]);

    final spaceB = index.search('b 站');
    expect(spaceB.first.appName, 'B站');
    expect(spaceB.first.tier, 0);
    expect(spaceB.first.highlights, const [HighlightSpan(0, 2)]);

    final fullWidth = index.search('Ｂ站');
    expect(fullWidth.first.appName, 'B站');
    expect(fullWidth.first.tier, 0);
  });

  test('pinyin full, prefix, initials, mixed Hanzi+pinyin, polyphones, and IME composing apostrophes', () {
    final wx = index.search('wx');
    expect(wx.first.appName, '微信');
    expect(wx.first.highlights, const [HighlightSpan(0, 2)]);

    final weixinIme = index.search("wei'xin");
    expect(weixinIme.first.appName, '微信');
    expect(weixinIme.first.highlights, const [HighlightSpan(0, 2)]);

    final xhs = index.search('xhs');
    expect(xhs.first.appName, '小红书');
    expect(xhs.first.highlights, const [HighlightSpan(0, 3)]);

    final xiaoPartial = index.search("xiao'hong");
    expect(xiaoPartial.first.appName, '小红书');
    expect(xiaoPartial.first.highlights, const [HighlightSpan(0, 2)]);

    final bzhan = index.search('bzhan');
    expect(bzhan.first.appName, 'B站');
    expect(bzhan.first.highlights, const [HighlightSpan(0, 2)]);

    final mixed = index.search('微x');
    expect(mixed.first.appName, '微信');
    expect(mixed.first.highlights, const [HighlightSpan(0, 2)]);

    final subPinyin = index.search('hongshu');
    expect(subPinyin.first.appName, '小红书');
    expect(subPinyin.first.highlights, const [HighlightSpan(1, 3)]);

    final chongqing = index.search('chongqing');
    expect(chongqing.first.appName, '重庆银行');
    expect(chongqing.first.highlights, const [HighlightSpan(0, 2)]);

    final zhongqing = index.search('zhongqing');
    expect(zhongqing.first.appName, '重庆银行');

    final yinhang = index.search('yinhang');
    expect(yinhang.any((m) => m.appName == '重庆银行'), isTrue);
    expect(yinhang.any((m) => m.appName == '中国银行'), isTrue);

    final yinyue = index.search('yinyue');
    expect(yinyue.first.appName, '音乐播放器');

    final lvse = index.search('lvse');
    expect(lvse.first.appName, '绿色守护');
    final luse = index.search('luse');
    expect(luse.first.appName, '绿色守护');
  });

  test('subsequence alignment and Damerau-Levenshtein typo tolerance with transposition', () {
    final xinjaipo = index.search('Xinjaipo');
    expect(xinjaipo.first.appName, '新加坡地铁');
    expect(xinjaipo.first.highlights, const [HighlightSpan(0, 3)]);

    final weixni = index.search('weixni');
    expect(weixni.first.appName, '微信');

    final bluarc = index.search('bluarc');
    expect(bluarc.first.appName, 'BlueArchive');
    expect(bluarc.first.highlights, isNotEmpty);

    final ba = index.search('ba');
    expect(ba.any((m) => m.appName == 'BlueArchive'), isTrue);

    final archTypo = index.search('BlueArchvie');
    expect(archTypo.first.appName, 'BlueArchive');
  });

  test('denoised package tokens and brand aliases rank below display name and pinyin', () {
    final bili = index.search('bilibili');
    expect(bili.first.appName, 'B站');
    expect(bili.first.highlights, isEmpty);

    final wechat = index.search('wechat');
    expect(wechat.first.appName, '微信');

    final tencent = index.search('tencent');
    expect(tencent.map((m) => m.appName), containsAll(['微信', 'QQ']));

    final twitter = index.search('twitter');
    expect(twitter.first.appName, 'X');

    final openai = index.search('openai');
    expect(openai.first.appName, 'ChatGPT');

    expect(index.search('com'), isEmpty);
    expect(index.search('android'), isEmpty);
    expect(index.search('hhh'), isEmpty);
    expect(index.search('zzzzz'), isEmpty);
  });

  test('P99 query latency stays under 2ms across 240+ apps', () {
    const queries = [
      'wx',
      'weixin',
      'weixni',
      'Xinjaipo',
      'Blue Archive',
      'bluarc',
      'bilibili',
      'wechat',
      'xhs',
      'bzhan',
      'chongqing',
      'hongshu',
      'twitter',
      'hhh',
    ];
    for (final q in queries) {
      index.search(q);
    }

    final samplesUs = <int>[];
    final sw = Stopwatch();
    for (var round = 0; round < 20; round++) {
      for (final q in queries) {
        sw
          ..reset()
          ..start();
        index.search(q);
        sw.stop();
        samplesUs.add(sw.elapsedMicroseconds);
      }
    }
    samplesUs.sort();
    final p99Us = samplesUs[(samplesUs.length * 0.99).floor().clamp(0, samplesUs.length - 1)];
    expect(
      p99Us,
      lessThan(2000),
      reason: 'P99 fuzzy search latency was ${p99Us}us (limit 2000us)',
    );
  });

  test('surrogate pairs, NFKC/non-ASCII folding, polyphone typos, and adversarial backtracking stay safe and fast', () {
    bool hasValidUtf16Bounds(String s, List<HighlightSpan> spans) {
      bool isHigh(int u) => u >= 0xD800 && u <= 0xDBFF;
      bool isLow(int u) => u >= 0xDC00 && u <= 0xDFFF;
      for (final span in spans) {
        if (span.start < 0 || span.end > s.length || span.start >= span.end) {
          return false;
        }
        if (span.start > 0 &&
            isHigh(s.codeUnitAt(span.start - 1)) &&
            isLow(s.codeUnitAt(span.start))) {
          return false;
        }
        if (span.end < s.length &&
            isHigh(s.codeUnitAt(span.end - 1)) &&
            isLow(s.codeUnitAt(span.end))) {
          return false;
        }
      }
      return true;
    }

    final emojiIndex = AppSearchIndex.build(
      apps: const ['Test😀', '微信😀', 'A 🚀😀'],
      appCounts: const {'Test😀': 3, '微信😀': 2, 'A 🚀😀': 1},
      packagesByApp: const {'Test😀': [], '微信😀': [], 'A 🚀😀': []},
    );
    for (final (q, expectedApp) in [
      ('testz', 'Test😀'),
      ('weixiz', '微信😀'),
      ('a🚀😀', 'A 🚀😀'),
    ]) {
      final hits = emojiIndex.search(q);
      expect(hits, isNotEmpty);
      expect(hits.first.appName, expectedApp);
      expect(hasValidUtf16Bounds(hits.first.appName, hits.first.highlights), isTrue);
    }

    final unicodeIndex = AppSearchIndex.build(
      apps: const ['ÜBER', 'Éclair', 'Яндекс', 'Google\u00A0Play', 'ﬁle', 'A²'],
      appCounts: const {
        'ÜBER': 1,
        'Éclair': 1,
        'Яндекс': 1,
        'Google\u00A0Play': 1,
        'ﬁle': 1,
        'A²': 1,
      },
      packagesByApp: const {},
    );
    expect(unicodeIndex.search('über').first.appName, 'ÜBER');
    expect(unicodeIndex.search('éclair').first.appName, 'Éclair');
    expect(unicodeIndex.search('яндекс').first.appName, 'Яндекс');
    expect(unicodeIndex.search('file').first.appName, 'ﬁle');
    expect(unicodeIndex.search('a2').first.appName, 'A²');
    expect(unicodeIndex.search('google play').first.tier, 0);
    expect(unicodeIndex.search('googleplay').first.tier, 0);

    final polyIndex = AppSearchIndex.build(
      apps: const ['重庆银行音乐'],
      appCounts: const {'重庆银行音乐': 5},
      packagesByApp: const {},
    );
    expect(polyIndex.search('chongqingyinhangyinyux').first.appName, '重庆银行音乐');
    expect(polyIndex.search('zhongqingyinhangyinyux').first.appName, '重庆银行音乐');

    final advApps = <String>[
      '阿阿阿阿阿阿阿阿阿阿阿阿阿阿阿阿阿阿阿阿',
      '和和和和和和和和和和和和和和',
      for (var i = 0; i < 240; i++) '测试应用_$i',
    ];
    final advIndex = AppSearchIndex.build(
      apps: advApps,
      appCounts: {for (final a in advApps) a: 1},
      packagesByApp: const {},
    );
    advIndex.search('aaaaaaaaaaaaaaaaaaaaz');
    advIndex.search('hhhhhhhhhhhhhhz');

    final sw = Stopwatch()..start();
    advIndex.search('aaaaaaaaaaaaaaaaaaaaz');
    sw.stop();
    expect(sw.elapsedMicroseconds, lessThan(2000));

    sw
      ..reset()
      ..start();
    advIndex.search('hhhhhhhhhhhhhhz');
    sw.stop();
    expect(sw.elapsedMicroseconds, lessThan(2000));
  });
}
