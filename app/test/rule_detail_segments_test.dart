// W 批：长番剧分段选集（参考 Kazumi EpisodeRangeStrip）。
//
// 覆盖：
// - 2018 集 → 21 个分段 chip（1-100 … 2001-2018）；
// - 切段后列表只渲染该段集（懒加载 ListView.builder）；
// - ≤200 集不显示分段条（保持原样）；
// - 点第 150 集（0 基下标 150）→ 跳播放页且 episodeIndex = 150。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/pages/rule_detail_page.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';

VideoRule _rule() => parseVideoRule({
      'name': '测试源',
      'baseUrl': 'http://127.0.0.1:8080/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
      'play': {'timeoutMs': 3000},
    });

String _detailHtml(int episodeCount) {
  final buf = StringBuffer('<html><body><h1>长番剧</h1><div class="road">');
  for (var i = 0; i < episodeCount; i++) {
    buf.write('<a href="/play/${i + 1}">第${i + 1}集</a>');
  }
  buf.write('</div></body></html>');
  return buf.toString();
}

RulePageFetcher _fetcher(String html) {
  return (uri, headers) async => RulePage(url: uri.toString(), body: html);
}

Future<void> _pump(
  WidgetTester tester, {
  required int episodes,
  RuleStreamResolver? resolver,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(411, 914);
  addTearDown(tester.view.reset);
  final service = VideoRuleService(
    fetcher: _fetcher(_detailHtml(episodes)),
    resolver: resolver,
  );
  await tester.pumpWidget(MaterialApp(
    home: RuleDetailPage(
      rule: _rule(),
      url: '/detail',
      seedTitle: '长番剧',
      service: service,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('分段纯逻辑', () {
    test('分段数 / 标签：2018 集 → 21 段，末段 2001-2018', () {
      expect(ruleEpisodeSegmentCount(0), 0);
      expect(ruleEpisodeSegmentCount(100), 1);
      expect(ruleEpisodeSegmentCount(101), 2);
      expect(ruleEpisodeSegmentCount(2018), 21);
      expect(ruleEpisodeSegmentLabel(0, 2018), '1-100');
      expect(ruleEpisodeSegmentLabel(1, 2018), '101-200');
      expect(ruleEpisodeSegmentLabel(20, 2018), '2001-2018');
      expect(ruleEpisodeSegmentLabel(1, 150), '101-150');
    });
  });

  testWidgets('2018 集出现 21 个分段 chip；切段后渲染该段集', (tester) async {
    await _pump(tester, episodes: 2018);

    // 21 个分段 chip 都在（横向 SingleChildScrollView 一次建完）
    expect(find.byKey(const ValueKey('rule-segment-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('rule-segment-20')), findsOneWidget);
    var chipCount = 0;
    for (var i = 0; i < 21; i++) {
      if (find.byKey(ValueKey('rule-segment-$i')).evaluate().isNotEmpty) {
        chipCount++;
      }
    }
    expect(chipCount, 21);
    expect(find.text('1-100'), findsOneWidget);
    expect(find.text('2001-2018'), findsOneWidget);
    // 首段显示第 1 集，不显示第 101 集
    expect(find.byKey(const ValueKey('rule-episode-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('rule-episode-100')), findsNothing);

    // 切到第 2 段（101-200）
    await tester.ensureVisible(find.byKey(const ValueKey('rule-segment-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('rule-segment-1')));
    await tester.pump();
    expect(find.byKey(const ValueKey('rule-episode-100')), findsOneWidget);
    expect(find.byKey(const ValueKey('rule-episode-0')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('≤200 集不显示分段条（保持原样）', (tester) async {
    await _pump(tester, episodes: 150);
    expect(find.byKey(const ValueKey('rule-segment-0')), findsNothing);
    expect(find.text('1-100'), findsNothing);
    expect(find.byKey(const ValueKey('rule-episode-0')), findsOneWidget);
    // 单列表承接全部 150 集（懒加载只建可见项，按 delegate 计数断言）
    final list = tester.widget<ListView>(find.byType(ListView));
    // ListView.separated 的 delegate 计数 = 条目数 + 分隔线数 = 2N - 1
    final estimated = list.childrenDelegate.estimatedChildCount!;
    expect((estimated + 1) ~/ 2, 150);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击第 150 集（下标 150）→ 跳播放页 episodeIndex=150', (tester) async {
    SharedPreferences.setMockInitialValues({});
    // 嗅探通道：返回一条可播流
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('bili_whitelist/rule_stream'),
      (call) async => {
        'url': 'http://127.0.0.1:8080/media/ep151.mp4',
        'kind': 'progressive',
      },
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('bili_whitelist/rule_stream'), null));

    // 播放页起播所需的最小通道 mock（不真起播放器、不发网络）
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('bili_dash_player'),
      (call) async {
        if (call.method == 'create') return 7;
        if (call.method == 'getPosition') return 0;
        return null;
      },
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('bili_dash_player'), null));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      const EventChannel('bili_dash_player/events'),
      MockStreamHandler.inline(onListen: (arguments, events) {}),
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockStreamHandler(
            const EventChannel('bili_dash_player/events'), null));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel(
                'plugins.it_nomads.com/flutter_secure_storage'),
            null));

    await _pump(
      tester,
      episodes: 2018,
      resolver: RuleStreamResolver(
        channel: const MethodChannel('bili_whitelist/rule_stream'),
      ),
    );

    // 切到第 2 段找第 151 集（下标 150）
    await tester.ensureVisible(find.byKey(const ValueKey('rule-segment-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('rule-segment-1')));
    await tester.pump();

    final tile = find.byKey(const ValueKey('rule-episode-150'));
    // 懒加载列表：滚动到下标 150 那一项（段内第 51 项）
    await tester.scrollUntilVisible(
      tile,
      300,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('rule-episode-list-0-1')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(tile, findsOneWidget);
    await tester.tap(tile);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    final player = tester.widget<PlayerPage>(find.byType(PlayerPage));
    final ext = player.externalStream!;
    expect(ext.episodeIndex, 150, reason: '点击第 150 集（下标 150）带对 episodeIndex');
    expect(ext.episodeUrl, 'http://127.0.0.1:8080/play/151');
    expect(ext.episodes, hasLength(2018));
    expect(tester.takeException(), isNull);
  });
}
