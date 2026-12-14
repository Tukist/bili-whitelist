// 视频详情 / 选集页（N2）：线路 chips / 切线路 / 规则失效与网络错误分开 /
// 点集嗅探失败给可读提示 / 360dp 不溢出。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/rule_detail_page.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';

VideoRule _rule({String episodes = 'css:a', String roads = 'css:.road'}) =>
    parseVideoRule({
      'name': '测试源',
      'baseUrl': 'http://127.0.0.1:8080/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': roads, 'episodes': episodes},
      'play': {'timeoutMs': 3000},
    });

const String _kDetailHtml = '''
<html><body><h1>测试番剧</h1>
  <div class="road"><a href="/play/1">第1集</a><a href="/play/2">第2集</a></div>
  <div class="road">
    <a href="/play/1?line=2">线路二 第1集</a>
    <a href="/play/1?line=2">线路二 第1集（重复）</a>
    <a href="/play/2?line=2">线路二 第2集</a>
    <a href="/play/3?line=2">线路二 第3集</a>
  </div>
</body></html>
''';

const String _kEmptyHtml = '<html><body><div class="nothing"></div></body></html>';

RulePageFetcher _fetcher({String html = _kDetailHtml, bool fail = false}) {
  return (uri, headers) async {
    if (fail) throw const RuleFetchException('连不上站点（域名解析或网络不可用）');
    return RulePage(url: uri.toString(), body: html);
  };
}

/// 嗅探通道：默认 NOT_FOUND（点集时给可读提示，不真起播放器）。
void _mockSniff({String code = 'NOT_FOUND'}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('bili_whitelist/rule_stream'),
    (call) async => throw PlatformException(code: code),
  );
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('bili_whitelist/rule_stream'), null));
}

Future<void> _pump(
  WidgetTester tester, {
  required VideoRuleService service,
  VideoRule? rule,
  bool narrow = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(narrow ? 360 : 411, narrow ? 640 : 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: RuleDetailPage(
      rule: rule ?? _rule(),
      url: '/detail',
      seedTitle: '测试番剧',
      service: service,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('线路 chips + 集列表；切线路后集跟着换（360dp 不溢出）', (tester) async {
    final service = VideoRuleService(fetcher: _fetcher());
    await _pump(tester, service: service, narrow: true);

    expect(find.text('测试番剧'), findsWidgets);
    expect(find.text('线路 1 (2 集)'), findsOneWidget);
    expect(find.text('线路 2 (3 集)'), findsOneWidget);
    expect(find.text('共 2 条线路 · 5 集'), findsOneWidget);
    // 默认线路 1
    expect(find.text('第1集'), findsOneWidget);
    expect(find.text('第2集'), findsOneWidget);

    await tester.tap(find.text('线路 2 (3 集)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('线路二 第1集'), findsOneWidget);
    expect(find.text('线路二 第3集'), findsOneWidget);
    expect(find.text('第2集'), findsNothing);
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');
  });

  testWidgets('规则失效：说「规则可能已失效」而不是网络错误', (tester) async {
    final service = VideoRuleService(fetcher: _fetcher(html: _kEmptyHtml));
    await _pump(tester, service: service);

    expect(find.textContaining('规则可能已失效'), findsWidgets);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('抓取失败：说明不是规则问题（给重试）', (tester) async {
    final service = VideoRuleService(fetcher: _fetcher(fail: true));
    await _pump(tester, service: service);

    expect(find.textContaining('打开详情页失败'), findsOneWidget);
    expect(find.textContaining('规则取不到目录'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('点某一集：嗅探失败给可读提示（不跳页、不崩）', (tester) async {
    _mockSniff(code: 'NOT_FOUND');
    final service = VideoRuleService(
      fetcher: _fetcher(),
      resolver: RuleStreamResolver(
        channel: const MethodChannel('bili_whitelist/rule_stream'),
      ),
    );
    await _pump(tester, service: service);

    await tester.tap(find.byKey(const ValueKey('rule-episode-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('取不到可播放的流'), findsOneWidget);
    expect(find.textContaining('规则可能已失效'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('失败分类文案', () {
    test('四类各一句，空 / 未知落到网络错误', () {
      expect(ruleStreamFailureText('timeout'), contains('超时'));
      expect(ruleStreamFailureText('cancelled'), contains('取消'));
      expect(ruleStreamFailureText('notFound'), contains('规则可能已失效'));
      expect(ruleStreamFailureText('network'), contains('网络错误'));
      expect(ruleStreamFailureText(null), contains('网络错误'));
    });
  });
}
