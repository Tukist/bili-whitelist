// 历史页「视频源」段（S 批）widget 测试：
// 分段切换 / 不触发 B 站同步 / 点击续播参数 / 单条删除 / 清空 / 360dp 不溢出。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/history_page.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/services/bili_history_api.dart';
import 'package:bili_whitelist_app/services/history_store.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';
import 'package:bili_whitelist_app/services/video_rule_history_store.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';
import 'package:bili_whitelist_app/services/video_rule_store.dart';

const String _kRuleId = 'rule_test';

VideoRule _rule() => parseVideoRule({
      'id': _kRuleId,
      'name': '测试源',
      'baseUrl': 'https://site.example/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
    });

List<RuleEpisodeRef> _episodes() => const [
      RuleEpisodeRef(name: '第1集', url: 'https://site.example/play/1'),
      RuleEpisodeRef(name: '第2集', url: 'https://site.example/play/2'),
      RuleEpisodeRef(name: '第3集', url: 'https://site.example/play/3'),
    ];

VideoRuleHistoryEntry _videoEntry({
  String episodeUrl = 'https://site.example/play/1',
  String episodeName = '第1集',
  int episodeIndex = 0,
  int positionMs = 45000,
  int durationMs = 300000,
  String workTitle = '作品甲',
  String ruleName = '测试源',
  DateTime? updatedAt,
}) =>
    VideoRuleHistoryEntry(
      ruleId: _kRuleId,
      ruleName: ruleName,
      workTitle: workTitle,
      episodeName: episodeName,
      episodeIndex: episodeIndex,
      episodeUrl: episodeUrl,
      episodes: _episodes(),
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: updatedAt ?? DateTime(2026, 12, 15, 12),
    );

class _FakeRuleService extends VideoRuleService {
  int sniffCalls = 0;
  final List<String> episodeUrls = [];

  @override
  Future<RuleStream> resolveStream(VideoRule rule, String episodeUrl) async {
    sniffCalls++;
    episodeUrls.add(episodeUrl);
    return const RuleStream(
      url: 'https://media.example/ep.mp4',
      kind: 'progressive',
      headers: {'userAgent': 'UA/1.0'},
    );
  }
}

BiliHistorySyncService _syncService(List<int> calls) => BiliHistorySyncService(
      fetchPage: ({max, viewAt, business, ps = 30}) async {
        calls.add(1);
        return {'cursor': null, 'list': <dynamic>[]};
      },
      whitelist: () async => const WhitelistData(
        version: 4,
        updatedAt: '2026-01-01T00:00:00.000Z',
        videos: [],
      ),
      store: HistoryStore.instance,
      now: () => DateTime(2026, 12, 15, 12),
    );

HistoryEntry _biliEntry(String bvid, {String title = 'B站视频'}) => HistoryEntry(
      bvid: bvid,
      pageIndex: 0,
      cid: 111,
      title: title,
      cover: '',
      upName: 'UP主',
      durationMs: 120000,
      positionMs: 30000,
      watchedAt: DateTime(2026, 12, 15, 11),
    );

Future<void> _pump(
  WidgetTester tester, {
  VideoRuleService? ruleService,
  VideoRuleStore? ruleStore,
  BiliHistorySyncService? sync,
  Future<bool> Function()? loggedIn,
  Size size = const Size(411, 914),
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: HistoryPage(
          ruleService: ruleService,
          ruleStore: ruleStore,
          sync: sync,
          loggedIn: loggedIn ?? () async => false,
          now: () => DateTime(2026, 12, 15, 12),
        ),
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('分段切换：默认 B 站段；切到视频源段展示历史且不触发 B 站同步',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await VideoRuleHistoryStore.instance.addOrUpdate(_videoEntry());

    final calls = <int>[];
    final sync = _syncService(calls);
    await _pump(tester, sync: sync, loggedIn: () async => true);

    expect(find.text('B 站历史'), findsOneWidget);
    expect(find.text('视频源'), findsOneWidget);
    expect(find.text('作品甲'), findsNothing, reason: '默认是 B 站历史段');
    expect(calls, hasLength(1), reason: '进页面自动同步一次 B 站历史');

    await tester.tap(find.text('视频源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('作品甲'), findsOneWidget);
    expect(find.text('测试源 · 第1集'), findsOneWidget);
    expect(find.textContaining('上次看到 0:45 / 5:00'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(calls, hasLength(1), reason: '切到视频源段不应触发 B 站同步');
  });

  testWidgets('点击视频源历史 → 嗅探并打开 PlayerPage，带 episodes/episodeIndex/positionMs',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final ruleStore = VideoRuleStore();
    await ruleStore.upsertAll([_rule()]);
    final episodeUrl = 'https://site.example/play/2';
    await VideoRuleHistoryStore.instance.addOrUpdate(_videoEntry(
      episodeUrl: episodeUrl,
      episodeName: '第2集',
      episodeIndex: 1,
      positionMs: 45000,
    ));

    final service = _FakeRuleService();
    await _pump(tester, ruleService: service, ruleStore: ruleStore);
    await tester.tap(find.text('视频源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.text('作品甲'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 700));

    final finder = find.byType(PlayerPage);
    expect(finder, findsOneWidget);
    final player = tester.widget<PlayerPage>(finder);
    expect(player.video.bvid, 'rule_$_kRuleId');
    expect(player.video.title, '作品甲');
    final ext = player.externalStream;
    expect(ext, isNotNull);
    expect(ext!.url, 'https://media.example/ep.mp4');
    expect(ext.format, 'progressive');
    expect(ext.episodes, hasLength(3));
    expect(ext.episodeIndex, 1);
    expect(ext.positionMs, 45000);
    expect(ext.episodeUrl, episodeUrl);
    expect(ext.title, '作品甲');
    expect(ext.sourceName, '测试源');
    expect(service.episodeUrls, [episodeUrl]);
  });

  testWidgets('单条删除与清空（与 B 站历史一致的确认交互）', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await VideoRuleHistoryStore.instance.addOrUpdate(
      _videoEntry(
        workTitle: '作品甲',
        updatedAt: DateTime(2026, 12, 15, 12),
      ),
    );
    await VideoRuleHistoryStore.instance.addOrUpdate(
      _videoEntry(
        episodeUrl: 'https://site.example/play/2',
        episodeName: '第2集',
        episodeIndex: 1,
        workTitle: '作品乙',
        updatedAt: DateTime(2026, 12, 15, 11),
      ),
    );
    await _pump(tester);
    await tester.tap(find.text('视频源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('作品甲'), findsOneWidget);
    expect(find.text('作品乙'), findsOneWidget);

    // 删除第一条（倒序，作品甲在前）
    await tester.tap(find.byIcon(Icons.delete_outline).first);
    await tester.pumpAndSettle();
    expect(find.text('删除这条历史？'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('作品甲'), findsNothing);
    expect(find.text('作品乙'), findsOneWidget);
    expect(await VideoRuleHistoryStore.instance.getAll(), hasLength(1));

    // 清空
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();

    expect(find.text('作品乙'), findsNothing);
    expect(find.text('暂无视频源历史'), findsOneWidget);
    expect(await VideoRuleHistoryStore.instance.getAll(), isEmpty);
  });

  testWidgets('360dp 窄屏两段列表都不溢出', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await HistoryStore.instance.addOrUpdate(_biliEntry(
      'BV1long',
      title: '一个非常非常长的 B 站视频标题用来测试窄屏下两行截断不会撑破布局',
    ));
    await VideoRuleHistoryStore.instance.addOrUpdate(_videoEntry(
      workTitle: '一个非常非常长的作品名用来测试窄屏下两行截断不会撑破布局',
      ruleName: '一个名字特别长的视频规则源',
      episodeName: '第 123456789 集（特别篇）',
      positionMs: 45000,
      durationMs: 300000,
    ));
    await _pump(tester, size: const Size(360, 800));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('视频源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('一个非常非常长的作品名'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
