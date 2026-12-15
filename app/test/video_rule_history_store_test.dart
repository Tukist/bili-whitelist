// VideoRuleHistoryStore 单元测试（S 批）：
// 往返 / 覆盖去重 / updatedAt 倒序 / 上限裁剪 / 集列表截断 / 脏数据过滤 / 损坏容错。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/services/video_rule_history_store.dart';

VideoRuleHistoryEntry _entry(
  String ruleId,
  String episodeUrl,
  DateTime updatedAt, {
  String ruleName = '测试源',
  String workTitle = '测试番剧',
  String episodeName = '第1集',
  int episodeIndex = 0,
  List<RuleEpisodeRef> episodes = const [],
  int positionMs = 30000,
  int durationMs = 120000,
}) =>
    VideoRuleHistoryEntry(
      ruleId: ruleId,
      ruleName: ruleName,
      workTitle: workTitle,
      episodeName: episodeName,
      episodeIndex: episodeIndex,
      episodeUrl: episodeUrl,
      episodes: episodes,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: updatedAt,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('空历史：getAll 返回空列表', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await VideoRuleHistoryStore.instance.getAll(), isEmpty);
  });

  test('add 后按 updatedAt 倒序返回，JSON 往返保留集列表', () async {
    SharedPreferences.setMockInitialValues({});
    final store = VideoRuleHistoryStore.instance;
    final t1 = DateTime(2026, 12, 1, 10);
    final t2 = DateTime(2026, 12, 2, 10);
    await store.addOrUpdate(_entry(
      'rule_a',
      'https://a/play/1',
      t1,
      episodes: const [
        RuleEpisodeRef(name: '第1集', url: 'https://a/play/1'),
        RuleEpisodeRef(name: '第2集', url: 'https://a/play/2'),
      ],
      episodeIndex: 1,
      episodeName: '第2集',
      positionMs: 42000,
      durationMs: 600000,
    ));
    await store.addOrUpdate(_entry(
      'rule_b',
      'https://b/play/1',
      t2,
      ruleName: '源B',
      workTitle: '另一部',
      positionMs: 1000,
    ));

    final list = await store.getAll();
    expect(list.map((e) => e.ruleId).toList(), ['rule_b', 'rule_a']);
    final a = list.singleWhere((e) => e.ruleId == 'rule_a');
    expect(a.episodes, hasLength(2));
    expect(a.episodes.last.url, 'https://a/play/2');
    expect(a.episodeIndex, 1);
    expect(a.episodeName, '第2集');
    expect(a.positionMs, 42000);
    expect(a.durationMs, 600000);
    expect(a.updatedAt, t1);

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('video_history:list');
    expect(raw, isNotNull);
    expect(raw, contains('episodeUrl'));
    expect(raw, contains('episodes'));
  });

  test('覆盖去重：同 ruleId + episodeUrl 更新而不新增', () async {
    SharedPreferences.setMockInitialValues({});
    final store = VideoRuleHistoryStore.instance;
    await store.addOrUpdate(_entry(
      'rule_a',
      'https://a/play/1',
      DateTime(2026, 12, 1, 10),
      positionMs: 1000,
    ));
    await store.addOrUpdate(_entry(
      'rule_a',
      'https://a/play/1',
      DateTime(2026, 12, 2, 10),
      positionMs: 88000,
    ));
    // 不同集算不同条目
    await store.addOrUpdate(_entry(
      'rule_a',
      'https://a/play/2',
      DateTime(2026, 12, 3, 10),
    ));

    final list = await store.getAll();
    expect(list, hasLength(2));
    final hit = list.singleWhere((e) => e.episodeUrl == 'https://a/play/1');
    expect(hit.positionMs, 88000);
    expect(hit.updatedAt, DateTime(2026, 12, 2, 10));
    expect(list.first.episodeUrl, 'https://a/play/2');
  });

  test('上限裁剪：超过 maxEntries 保留最新 maxEntries 条', () async {
    SharedPreferences.setMockInitialValues({});
    final store = VideoRuleHistoryStore.instance;
    final n = VideoRuleHistoryStore.maxEntries + 5;
    for (var i = 0; i < n; i++) {
      await store.addOrUpdate(_entry(
        'rule_a',
        'https://a/play/$i',
        DateTime(2026, 12, 1).add(Duration(minutes: i)),
        episodeIndex: i,
      ));
    }
    final list = await store.getAll();
    expect(list, hasLength(VideoRuleHistoryStore.maxEntries));
    expect(list.first.episodeUrl, 'https://a/play/${n - 1}');
    expect(list.any((e) => e.episodeUrl == 'https://a/play/0'), isFalse);
    expect(list.any((e) => e.episodeUrl == 'https://a/play/4'), isFalse);
    expect(list.any((e) => e.episodeUrl == 'https://a/play/5'), isTrue);
  });

  test('集列表截断到 maxEpisodesPerEntry（500）条', () async {
    SharedPreferences.setMockInitialValues({});
    final store = VideoRuleHistoryStore.instance;
    final many = [
      for (var i = 0; i < 520; i++)
        RuleEpisodeRef(name: '第${i + 1}集', url: 'https://a/play/$i'),
    ];
    await store.addOrUpdate(_entry(
      'rule_a',
      'https://a/play/0',
      DateTime(2026, 12, 1),
      episodes: many,
    ));
    final list = await store.getAll();
    expect(list.single.episodes,
        hasLength(VideoRuleHistoryStore.maxEpisodesPerEntry));
    expect(list.single.episodes.first.name, '第1集');
    expect(list.single.episodes.last.name, '第500集');
  });

  test('remove 只删指定条；clear 清空并移除 key', () async {
    SharedPreferences.setMockInitialValues({});
    final store = VideoRuleHistoryStore.instance;
    await store.addOrUpdate(
        _entry('rule_a', 'https://a/play/1', DateTime(2026, 12, 1)));
    await store.addOrUpdate(
        _entry('rule_a', 'https://a/play/2', DateTime(2026, 12, 2)));
    await store.addOrUpdate(
        _entry('rule_b', 'https://b/play/1', DateTime(2026, 12, 3)));

    await store.remove('rule_a', 'https://a/play/1');
    final afterRemove = await store.getAll();
    expect(afterRemove.map((e) => e.key).toList(), [
      'rule_b#https://b/play/1',
      'rule_a#https://a/play/2',
    ]);

    await store.clear();
    expect(await store.getAll(), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('video_history:list'), isNull);
  });

  test('数据损坏视为空历史（不崩溃）', () async {
    SharedPreferences.setMockInitialValues({
      'video_history:list': 'not-json{{',
    });
    expect(await VideoRuleHistoryStore.instance.getAll(), isEmpty);
  });

  test('脏条目（空 ruleId / 空 episodeUrl / 非 Map）跳过，脏集过滤', () async {
    SharedPreferences.setMockInitialValues({
      'video_history:list': '['
          '{"ruleId":"","episodeUrl":"https://a/play/1"},'
          '{"ruleId":"rule_a","episodeUrl":""},'
          '{"ruleId":"rule_a","episodeUrl":"https://a/play/2","positionMs":5000,'
          '"updatedAt":"2026-12-01T10:00:00.000",'
          '"episodes":[{"name":"坏集","url":""},{"name":"好集","url":"https://a/play/2"},42]},'
          '42'
          ']',
    });
    final list = await VideoRuleHistoryStore.instance.getAll();
    expect(list, hasLength(1));
    expect(list.single.episodeUrl, 'https://a/play/2');
    expect(list.single.episodes, hasLength(1));
    expect(list.single.episodes.single.name, '好集');
  });
}
