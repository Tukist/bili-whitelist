// 视频源管理页（N2）：空态 / 两种导入 / 启停 / 删除 / JSON 查看 / 360dp。
//
// 存储用真 [VideoRuleStore]（SharedPreferences mock），导入通道用 mock
// method channel（与 book_source_page_test 同一套写法）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/cache/download_manager.dart';
import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/video_rule_page.dart';
import 'package:bili_whitelist_app/services/file_import_service.dart';
import 'package:bili_whitelist_app/services/rule_download_service.dart';
import 'package:bili_whitelist_app/services/share_service.dart';
import 'package:bili_whitelist_app/services/video_rule_health_service.dart';
import 'package:bili_whitelist_app/services/video_rule_index_core.dart';
import 'package:bili_whitelist_app/services/video_rule_index_service.dart';
import 'package:bili_whitelist_app/services/video_rule_store.dart';

Map<String, dynamic> _ruleJson({
  String name = '测试源',
  String baseUrl = 'http://127.0.0.1:8080/',
  String id = '',
  bool enabled = true,
}) =>
    {
      if (id.isNotEmpty) 'id': id,
      'name': name,
      'baseUrl': baseUrl,
      'enabled': enabled,
      'search': {
        'url': '/search?q=@keyword',
        'list': 'css:.item',
        'name': 'css:.title@text',
        'href': 'css:a@href',
      },
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
    };

void _mockClipboard(String? text) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.getData') {
      return text == null ? null : {'text': text};
    }
    return null;
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, null));
}

void _mockFilePicker(Object? payload) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(FileImportService.channel, (call) async => payload);
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(FileImportService.channel, null));
}

Future<void> _pump(
  WidgetTester tester, {
  bool narrow = false,
  VideoRuleIndexService? indexService,
  RuleDownloadService? downloadService,
  VideoRuleHealthService? healthService,
  Directory? exportDir,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(narrow ? 360 : 411, narrow ? 640 : 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: VideoRulePage(
      indexService: indexService,
      downloadService: downloadService,
      healthService: healthService,
      exportDir: exportDir,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

/// 假健康检查服务：内存表，不碰网络；可闸门等待以测进度 / 取消。
class _FakeHealthService extends VideoRuleHealthService {
  _FakeHealthService({Map<String, VideoRuleHealth>? initial})
      : map = {...?initial};

  final Map<String, VideoRuleHealth> map;
  Completer<void>? gate;
  int checkCalls = 0;
  final List<String> checkedIds = [];
  final List<String> checkAllIds = [];
  bool Function()? lastIsCancelled;

  /// 最近一次 check / checkAll 实际传进来的 keyword（X 批关键词测试用）。
  String? lastCheckKeyword;
  String? lastCheckAllKeyword;

  @override
  Future<Map<String, VideoRuleHealth>> loadAll() async => Map.of(map);

  @override
  Future<VideoRuleHealth?> getHealth(String ruleId) async => map[ruleId.trim()];

  @override
  Future<VideoRuleHealth> check(
    VideoRule rule, {
    String? keyword,
  }) async {
    checkCalls++;
    checkedIds.add(rule.id);
    lastCheckKeyword = keyword;
    final word = keyword ?? await loadKeyword();
    final health = VideoRuleHealth(
      ruleId: rule.id,
      status: VideoRuleHealthStatus.ok,
      count: 5,
      message: '搜到 5 条（关键词「$word」）',
      at: DateTime(2026, 12, 15, 10),
    );
    map[rule.id] = health;
    return health;
  }

  @override
  Future<List<VideoRuleHealth>> checkAll(
    List<VideoRule> rules, {
    String? keyword,
    int concurrency = kVideoRuleHealthConcurrency,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    checkAllIds
      ..clear()
      ..addAll(rules.map((r) => r.id));
    lastIsCancelled = isCancelled;
    lastCheckAllKeyword = keyword;
    final word = keyword ?? await loadKeyword();
    if (gate != null) await gate!.future;
    final out = <VideoRuleHealth>[];
    for (var i = 0; i < rules.length; i++) {
      final first = i == 0;
      final health = VideoRuleHealth(
        ruleId: rules[i].id,
        status: first
            ? VideoRuleHealthStatus.ok
            : VideoRuleHealthStatus.noResult,
        count: first ? 3 : 0,
        message: first ? '搜到 3 条（关键词「$word」）' : '规则没匹配到结果',
        at: DateTime(2026, 12, 15, 10),
      );
      map[rules[i].id] = health;
      out.add(health);
      onProgress?.call(i + 1, rules.length);
    }
    return out;
  }
}

/// 假下载服务：内存索引，不碰文件 / 网络。
class _FakeDownloads extends RuleDownloadService {
  _FakeDownloads(List<RuleDownloadEntry> initial) : entries = List.of(initial);

  final List<RuleDownloadEntry> entries;
  final List<String> removed = [];

  @override
  Future<List<RuleDownloadEntry>> getAll() async => List.of(entries);

  @override
  Future<void> remove(String id) async {
    removed.add(id);
    entries.removeWhere((e) => e.id == id);
  }
}

/// 播放页用的内存 DownloadManager 替身（外部流路径不碰 B 站缓存）。
class _FakeManager extends DownloadManager {
  _FakeManager() {
    cached.value = const [];
  }
}

RuleDownloadEntry _downloadEntry({
  String id = 'rule_test#abc',
  String workTitle = '测试番剧',
  String episodeName = '第1集',
  String kind = 'hls',
  String filePath = '/tmp/rule_cache/rule_test/abc/index.m3u8',
  int sizeBytes = 2 * 1024 * 1024,
  DateTime? savedAt,
}) =>
    RuleDownloadEntry(
      id: id,
      ruleId: 'rule_test',
      ruleName: '测试源',
      workTitle: workTitle,
      episodeName: episodeName,
      episodeIndex: 0,
      kind: kind,
      filePath: filePath,
      sizeBytes: sizeBytes,
      durationMs: 3000,
      savedAt: savedAt ?? DateTime.now().subtract(const Duration(minutes: 5)),
      episodes: const [
        RuleEpisodeRef(name: '第1集', url: 'http://127.0.0.1:8080/play/1'),
      ],
    );

/// 假索引服务：页面只负责「预填地址 → 调服务 → 显示结果」这一层接线。
///
/// 真实抓取 / 合并逻辑在 `video_rule_index_service_test.dart` 里用假
/// `HttpClientAdapter` 测（那里没有 widget 的 fake-async 干扰）。
class _FakeIndexService extends VideoRuleIndexService {
  _FakeIndexService({
    this.savedUrl = '',
    this.result = const VideoRuleIndexResult(),
    this.onFetch,
  });

  final String savedUrl;
  VideoRuleIndexResult result;
  final Future<void> Function(String url)? onFetch;

  /// 页面实际调了几次、用的什么地址。
  final List<String> fetchedUrls = [];

  /// 播种调用次数 + 当前「上次失败」记录（页面顶部失败行用）。
  int seedCalls = 0;
  ({String at, String message})? lastError;

  @override
  Future<bool> seedDefaultIndexUrlIfNeeded() async {
    seedCalls++;
    return super.seedDefaultIndexUrlIfNeeded();
  }

  @override
  Future<String> loadSavedUrl() async => savedUrl;

  @override
  Future<({String at, String summary})?> loadLastSync() async => null;

  @override
  Future<({String at, String message})?> loadLastError() async => lastError;

  @override
  Future<VideoRuleIndexResult> fetchIndex({
    required String url,
    String mirrorPrefix = '',
    int maxRules = VideoRuleStore.maxRules,
    VideoRuleStore? store,
  }) async {
    fetchedUrls.add(url);
    await onFetch?.call(url);
    if (result.fatalError != null) {
      lastError = (
        at: DateTime.now().toIso8601String(),
        message: result.fatalError!,
      );
    } else {
      lastError = null;
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('空态写清「不内置任何视频源」，并给出导入按钮', (tester) async {
    await _pump(tester, narrow: true);

    expect(find.text('还没有视频源规则'), findsOneWidget);
    expect(find.textContaining('本 App 不内置任何视频源'), findsOneWidget);
    expect(find.text('从剪贴板导入'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');
  });

  testWidgets('从剪贴板导入：数组落库、提示条数', (tester) async {
    _mockClipboard(jsonEncode([
      _ruleJson(name: '源 A'),
      _ruleJson(name: '源 B', baseUrl: 'https://b.example/'),
    ]));
    await _pump(tester);

    await tester.tap(find.byKey(const ValueKey('video-rule-import-clipboard')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final rules = await VideoRuleStore.instance.getAll();
    expect(rules.map((r) => r.name).toSet(), {'源 A', '源 B'});
    expect(find.textContaining('已导入 2 个规则'), findsOneWidget);
    expect(find.textContaining('本 App 不内置任何视频源'), findsOneWidget,
        reason: '列表上方的说明行');
  });

  testWidgets('单个对象也能导入；跳过坏条目并给出原因', (tester) async {
    _mockClipboard(jsonEncode(_ruleJson(name: '单个源')));
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('video-rule-import-clipboard')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect((await VideoRuleStore.instance.getAll()).single.name, '单个源');

    // 再来一次：坏数据（缺 baseUrl）
    _mockClipboard(jsonEncode([
      {'name': '没地址的源'},
      _ruleJson(name: '好源', baseUrl: 'https://c.example/'),
    ]));
    await tester.tap(find.byKey(const ValueKey('video-rule-import-clipboard')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('已导入 1 个（跳过 1 个'), findsOneWidget);
    expect(find.textContaining('缺少 baseUrl'), findsOneWidget);
  });

  testWidgets('同名（id 相同）覆盖但保留原来的停用状态', (tester) async {
    final old = parseVideoRule(_ruleJson(name: '同名源', enabled: false));
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: jsonEncode([old.toJson()]),
    });
    _mockClipboard(jsonEncode([_ruleJson(name: '同名源')])); // enabled=true
    await _pump(tester);

    await tester.tap(find.byKey(const ValueKey('video-rule-import-clipboard')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final rules = await VideoRuleStore.instance.getAll();
    expect(rules, hasLength(1), reason: 'id 相同 → 覆盖不追加');
    expect(rules.single.enabled, isFalse,
        reason: '用户手动停用的源不该因重新导入而自己打开');
  });

  testWidgets('从文件导入：走 FileImportService 通道', (tester) async {
    _mockFilePicker({
      'name': 'rules.json',
      'content': jsonEncode(_ruleJson(name: '文件源')),
      'sizeBytes': 100,
    });
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('video-rule-import-file')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final rules = await VideoRuleStore.instance.getAll();
    expect(rules.single.name, '文件源');
    expect(find.textContaining('已导入 1 个规则'), findsOneWidget);
  });

  testWidgets('文件选择失败：中文提示，不崩', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      FileImportService.channel,
      (call) async => throw PlatformException(code: 'BUSY'),
    );
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(FileImportService.channel, null));
    await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('video-rule-import-file')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('上一次选择还没结束'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('列表：源名 / baseUrl / 开关可切 / 长按看 JSON / 删除', (tester) async {
    final rule = parseVideoRule(_ruleJson(name: '列表源'));
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: jsonEncode([rule.toJson()]),
    });
    await _pump(tester, narrow: true);

    expect(find.text('列表源'), findsOneWidget);
    expect(find.text('http://127.0.0.1:8080/'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');

    // 关掉开关 → 落库
    await tester.tap(find.byKey(ValueKey('video-rule-toggle-${rule.id}')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect((await VideoRuleStore.instance.getAll()).single.enabled, isFalse);

    // 长按 → JSON 对话框
    await tester.longPress(find.text('列表源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('"baseUrl"'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 删除（二次确认）
    await tester.tap(find.byKey(ValueKey('video-rule-delete-${rule.id}')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('删除这个视频源？'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(await VideoRuleStore.instance.getAll(), isEmpty);
    expect(find.text('还没有视频源规则'), findsOneWidget);
  });

  group('导入解析（纯函数）', () {
    test('坏 JSON / 空内容 / 非对象', () {
      expect(parseVideoRuleImport(jsonText: '').skipped.single, '内容是空的');
      expect(parseVideoRuleImport(jsonText: '{bad').skipped.single,
          '不是有效的 JSON');
      expect(parseVideoRuleImport(decoded: 'x').skipped.single,
          'JSON 顶层应该是对象或数组');
      expect(parseVideoRuleImport(decoded: ['x']).skipped.single,
          '第 1 条不是对象');
    });

    test('整包导出 {"rules":[…]}/ 兼容', () {
      final result = parseVideoRuleImport(
        decoded: {
          'rules': [_ruleJson(name: '包里的源')],
        },
      );
      expect(result.rules.single.name, '包里的源');
      expect(result.skipped, isEmpty);
    });
  });

  // ==================== O1：内置包信息 + 远程索引 ====================

  group('内置规则信息（O1）', () {
    test('版本号格式化：yyyyMMddHHmm → 人看的日期', () {
      expect(videoRuleBundleVersionLabel(202612142131), '2026-12-14 21:31');
      expect(videoRuleBundleVersionLabel(3), '3', reason: '不是 12 位就原样返回');
      expect(videoRuleBundleVersionLabel(20261214213), '20261214213');
    });

    test('顶部文案：0 条给说明，有内置时给条数与版本', () {
      expect(
        videoRuleBundleStripText(ruleCount: 0, version: 202612142131),
        contains('本版未内置规则'),
      );
      expect(
        videoRuleBundleStripText(ruleCount: 0, version: 202612142131),
        contains('从索引地址更新'),
      );
      expect(
        videoRuleBundleStripText(ruleCount: 3, version: 202612142131),
        '内置规则 3 条 · 版本 2026-12-14 21:31',
      );
    });

    test('列表头：有内置说「其中内置 M 条」，没有时保留原句', () {
      expect(videoRuleListHeaderText(total: 2, bundled: 0),
          '共 2 个源 · 本 App 不内置任何视频源');
      expect(videoRuleListHeaderText(total: 5, bundled: 2),
          '共 5 个源 · 其中内置 2 条');
    });

    testWidgets('仓库内置清单为空：页面顶部显示「本版未内置规则」说明', (tester) async {
      await _pump(tester, narrow: true);

      expect(find.byKey(const ValueKey('video-rule-bundle-info')), findsOneWidget);
      expect(find.textContaining('本版未内置规则'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');
    });
  });

  testWidgets('⋮ → 从索引地址更新：预填地址、调服务、结果显示四项计数', (tester) async {
    final fake = _FakeIndexService(
      savedUrl: 'https://index.example/index.json',
      result: const VideoRuleIndexResult(added: 1, total: 1),
      onFetch: (url) async {
        // 服务真的落库时页面要能重读出来（这里用假服务模拟落库）
        await VideoRuleStore().upsertAll([
          parseVideoRule(_ruleJson(
            name: '索引源',
            baseUrl: 'https://index.example/',
          )),
        ]);
      },
    );
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从索引地址更新…'));
    await tester.pumpAndSettle();

    expect(find.text('从索引地址更新'), findsOneWidget);
    expect(find.text('https://index.example/index.json'), findsOneWidget,
        reason: 'URL 预填上次存的那份');

    await tester.tap(find.byKey(const ValueKey('video-rule-index-apply')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(fake.fetchedUrls, ['https://index.example/index.json']);
    expect(find.textContaining('新增 1 / 更新 0 / 跳过 0 / 失败 0'), findsOneWidget);
    expect(find.text('索引源'), findsOneWidget, reason: '更新后列表要重读');
    expect(tester.takeException(), isNull);
  });

  testWidgets('索引更新失败：错误类提示条带原因', (tester) async {
    final fake = _FakeIndexService(
      savedUrl: 'https://index.example/index.json',
      result: const VideoRuleIndexResult(fatalError: '服务器返回 HTTP 500'),
    );
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从索引地址更新…'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('video-rule-index-apply')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.textContaining('更新失败：服务器返回 HTTP 500'), findsOneWidget);
  });

  testWidgets('没填索引地址就点更新：先拦住，不调服务', (tester) async {
    final fake = _FakeIndexService();
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从索引地址更新…'));
    await tester.pumpAndSettle();
    // O2 起对话框会预填内置默认仓库，所以要先把输入框清空才能测「空地址」这条
    await tester.enterText(
      find.byKey(const ValueKey('video-rule-index-url')),
      '',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('video-rule-index-apply')));
    await tester.pumpAndSettle();

    expect(find.text('先填一个索引地址'), findsOneWidget);
    expect(fake.fetchedUrls, isEmpty);
  });

  // ==================== O2：内置默认仓库 ====================

  testWidgets('没存过地址：对话框预填内置默认仓库，并标出「默认仓库」', (tester) async {
    final fake = _FakeIndexService();
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从索引地址更新…'));
    await tester.pumpAndSettle();

    expect(find.text(kDefaultVideoRuleIndexUrl), findsOneWidget);
    expect(
      find.byKey(const ValueKey('video-rule-index-default-hint')),
      findsOneWidget,
    );
    expect(find.textContaining('默认仓库'), findsWidgets);
  });

  testWidgets('存过地址：预填用户那份，不显示「默认仓库」小字', (tester) async {
    final fake = _FakeIndexService(savedUrl: 'https://mine.example/i.json');
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从索引地址更新…'));
    await tester.pumpAndSettle();

    expect(find.text('https://mine.example/i.json'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('video-rule-index-default-hint')),
      findsNothing,
    );
  });

  test('页面顶部：内置 N 条 / 仓库 M 条（仓库数 = 总数 − 内置数）', () {
    expect(videoRuleInventoryText(total: 13, bundled: 0), '内置 0 条 / 仓库 13 条');
    expect(videoRuleInventoryText(total: 5, bundled: 2), '内置 2 条 / 仓库 3 条');
    expect(
      videoRuleInventoryText(total: 1, bundled: 2),
      '内置 2 条 / 仓库 0 条',
      reason: '内置比总数还大时不出现负数',
    );
  });

  testWidgets('规则列表上方显示「内置 / 仓库」与「上次同步」', (tester) async {
    await VideoRuleStore().upsertAll([
      parseVideoRule(_ruleJson(name: '甲')),
      parseVideoRule(_ruleJson(name: '乙', baseUrl: 'http://127.0.0.1:8081/')),
    ]);
    await _pump(tester);

    final text = tester
        .widget<Text>(find.byKey(const ValueKey('video-rule-inventory')))
        .data!;
    expect(text, contains('内置 0 条 / 仓库 2 条'));
    expect(text, contains('上次同步：未同步'));
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');
  });

  // ==================== v2.87.0：一键同步 + 失败可见 ====================

  testWidgets('AppBar 一键同步：空地址先播种默认仓库，成功提示新增/更新/跳过',
      (tester) async {
    final fake = _FakeIndexService(
      savedUrl: '',
      result: const VideoRuleIndexResult(
        added: 2,
        updated: 1,
        skipped: 3,
        total: 4,
      ),
      onFetch: (url) async {
        await VideoRuleStore().upsertAll([
          parseVideoRule(_ruleJson(
            name: '同步源',
            baseUrl: 'https://sync.example/',
          )),
        ]);
      },
    );
    await _pump(tester, indexService: fake, narrow: true);

    expect(find.byKey(const ValueKey('video-rule-sync')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('video-rule-sync')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(fake.seedCalls, 1);
    expect(fake.fetchedUrls, [kDefaultVideoRuleIndexUrl]);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kVideoRuleIndexUrlKey), kDefaultVideoRuleIndexUrl);
    expect(prefs.getBool(kVideoRuleIndexSeededV2Key), isTrue);
    expect(
      find.textContaining('规则已同步：新增 2 / 更新 1 / 跳过 3'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');
  });

  testWidgets('同步中禁用重复点击，并显示「正在同步…」', (tester) async {
    final gate = Completer<void>();
    final fake = _FakeIndexService(
      savedUrl: 'https://index.example/index.json',
      result: const VideoRuleIndexResult(added: 1, total: 1),
      onFetch: (url) async {
        await gate.future;
      },
    );
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-sync')));
    await tester.pump();

    expect(find.text('正在同步…'), findsOneWidget);
    final button = tester.widget<IconButton>(
      find.byKey(const ValueKey('video-rule-sync')),
    );
    expect(button.onPressed, isNull, reason: '同步中按钮禁用');
    await tester.tap(
      find.byKey(const ValueKey('video-rule-sync')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(fake.fetchedUrls, hasLength(1), reason: '重复点击不会发第二次请求');

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('正在同步…'), findsNothing);
    expect(fake.fetchedUrls, hasLength(1));
  });

  testWidgets('同步失败：SnackBar 带原因与重试，顶部失败行可点重试', (tester) async {
    final fake = _FakeIndexService(
      savedUrl: 'https://index.example/index.json',
      result: const VideoRuleIndexResult(
        fatalError: '直连与镜像均失败：服务器返回 HTTP 404',
      ),
    );
    await _pump(tester, indexService: fake);

    await tester.tap(find.byKey(const ValueKey('video-rule-sync')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      find.text('同步失败：直连与镜像均失败：服务器返回 HTTP 404'),
      findsOneWidget,
    );
    expect(find.widgetWithText(SnackBarAction, '重试'), findsOneWidget);
    expect(find.byKey(const ValueKey('video-rule-last-error')), findsOneWidget);
    expect(
      find.textContaining('上次同步失败：直连与镜像均失败：服务器返回 HTTP 404（点此重试）'),
      findsOneWidget,
    );

    // 点顶部失败行重试 → 这次成功
    fake.result = const VideoRuleIndexResult(added: 5, total: 5);
    await tester.tap(find.byKey(const ValueKey('video-rule-last-error')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(fake.fetchedUrls, hasLength(2));
    expect(find.textContaining('规则已同步：新增 5 / 更新 0 / 跳过 0'), findsOneWidget);
    expect(find.byKey(const ValueKey('video-rule-last-error')), findsNothing);
  });

  // ==================== T 批：已下载列表 ====================

  group('已下载（T 批）', () {
    testWidgets('空态：切到已下载显示「还没有下载」', (tester) async {
      final fake = _FakeDownloads([]);
      await _pump(tester, downloadService: fake, narrow: true);

      await tester.tap(find.text('已下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('还没有下载'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');
    });

    testWidgets('已下载分段渲染：作品名 / 集名 / 大小 / 时间', (tester) async {
      final fake = _FakeDownloads([
        _downloadEntry(
          id: 'rule_test#a',
          workTitle: '测试番剧 A',
          episodeName: '第1集',
          sizeBytes: 2 * 1024 * 1024,
        ),
        _downloadEntry(
          id: 'rule_test#b',
          workTitle: '测试番剧 B',
          episodeName: '第2集',
          filePath: '/tmp/rule_cache/rule_test/b/video.mp4',
          kind: 'progressive',
          sizeBytes: 512 * 1024,
        ),
      ]);
      await _pump(tester, downloadService: fake, narrow: true);

      await tester.tap(find.text('已下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('测试番剧 A'), findsOneWidget);
      expect(find.text('测试番剧 B'), findsOneWidget);
      expect(find.textContaining('第1集 · 2.0 MB'), findsOneWidget);
      expect(find.textContaining('第2集 · 512.0 KB'), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-download-delete-rule_test#a')),
          findsOneWidget);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');
    });

    testWidgets('单条删除：二次确认后调 remove，条目消失', (tester) async {
      final fake = _FakeDownloads([
        _downloadEntry(id: 'rule_test#a', workTitle: '测试番剧 A'),
      ]);
      await _pump(tester, downloadService: fake);

      await tester.tap(find.text('已下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byKey(const ValueKey('rule-download-delete-rule_test#a')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('删除这个下载？'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(fake.removed, ['rule_test#a']);
      expect(find.text('测试番剧 A'), findsNothing);
      expect(find.text('还没有下载'), findsOneWidget);
      expect(find.text('已删除下载'), findsOneWidget);
    });

    testWidgets('点已下载条目：直接播本地 file://，format=hls，不发嗅探',
        (tester) async {
      DownloadManager.debugOverride(_FakeManager());
      addTearDown(DownloadManager.debugReset);
      final dataSources = <Map<Object?, Object?>>[];
      MockStreamHandlerEventSink? sink;
      var sniffCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('bili_dash_player'),
        (call) async {
          switch (call.method) {
            case 'create':
              return 9;
            case 'getPosition':
              return 0;
            case 'setDataSource':
              final map = (call.arguments as Map).cast<Object?, Object?>();
              dataSources.add(map);
              sink?.success({
                'event': 'onPrepared',
                'textureId': map['textureId'],
                'width': 1280,
                'height': 720,
                'durationMs': 3000,
                'playWhenReady': true,
              });
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('bili_dash_player'), null));
      tester.binding.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel('bili_dash_player/events'),
        MockStreamHandler.inline(
          onListen: (arguments, events) {
            sink = events;
          },
        ),
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockStreamHandler(
          const EventChannel('bili_dash_player/events'), null));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('bili_whitelist/rule_stream'),
        (call) async {
          sniffCalls++;
          throw PlatformException(code: 'NOT_FOUND');
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('bili_whitelist/rule_stream'), null));
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async => null,
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
              null));

      final entry = _downloadEntry(id: 'rule_test#local');
      final fake = _FakeDownloads([entry]);
      await _pump(tester, downloadService: fake);
      await tester.tap(find.text('已下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey('rule-download-rule_test#local')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));

      expect(dataSources, hasLength(1));
      expect(dataSources.single['videoUrl'], Uri.file(entry.filePath).toString());
      expect(dataSources.single['format'], 'hls');
      final headers = dataSources.single['headers'];
      expect(headers == null || (headers as Map).isEmpty, isTrue);
      expect(sniffCalls, 0, reason: '本地已下载文件不该再嗅探');
      expect(tester.takeException(), isNull);
    });
  });

  // ==================== U 批：API 模式源 ====================

  test('videoRuleTileSubtitle：xpath 源保持 baseUrl，API 源标出模式', () {
    expect(
      videoRuleTileSubtitle(parseVideoRule(_ruleJson())),
      'http://127.0.0.1:8080/',
    );
    final api = parseVideoRule({
      'name': 'API源',
      'baseUrl': 'https://api.example/',
      'searchMode': 'api',
      'chapterMode': 'api',
    });
    expect(
      videoRuleTileSubtitle(api),
      'https://api.example/ · 搜索 API / 章节 API',
    );
    final apiSearchOnly = parseVideoRule({
      'name': 'API搜索源',
      'baseUrl': 'https://api.example/',
      'searchMode': 'api',
    });
    expect(videoRuleTileSubtitle(apiSearchOnly), 'https://api.example/ · 搜索 API');
  });

  testWidgets('索引同步 API 模式源：字段不丢，列表标出模式且不出现「不支持」',
      (tester) async {
    final apiJson = <String, dynamic>{
      'name': 'cyfz',
      'baseURL': 'https://www.cyfz.org',
      'version': '1.1',
      'searchMode': 'api',
      'chapterMode': 'api',
      'searchApiConfig': {
        'request': {
          'method': 'GET',
          'url': 'https://www.cyfz.org/index.php/ajax/suggest',
          'query': {'wd': '@keyword'},
        },
        'listPath': r'$.list[*]',
        'namePath': r'$.name',
        'sourcePath': r'$.id',
      },
      'chapterApiConfig': {
        'request': {
          'method': 'GET',
          'url': 'https://www.cyfz.org/api.php/app/video_detail',
          'query': {'id': '@source'},
        },
        'format': 'delimited',
        'roadNamesPath': r'$.data.vod_play_from',
        'roadEpisodesPath': r'$.data.vod_play_url',
      },
    };
    final fake = _FakeIndexService(
      savedUrl: 'https://index.example/index.json',
      result: const VideoRuleIndexResult(added: 1, total: 1),
      onFetch: (url) async {
        // 与真实索引服务同一条链路：Kazumi 字段映射 → parseVideoRule → 落库
        final normalized = normalizeVideoRuleSourceEntry(apiJson);
        await VideoRuleStore().upsertAll([parseVideoRule(normalized)]);
      },
    );
    await _pump(tester, indexService: fake, narrow: true);
    await tester.tap(find.byKey(const ValueKey('video-rule-sync')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final stored = await VideoRuleStore().getAll();
    expect(stored, hasLength(1));
    expect(stored.single.searchMode, 'api');
    expect(stored.single.chapterMode, 'api');
    expect(stored.single.searchApiConfig?['listPath'], r'$.list[*]');
    expect(
      (stored.single.chapterApiConfig?['request'] as Map)['url'],
      'https://www.cyfz.org/api.php/app/video_detail',
    );
    expect(
      find.text('https://www.cyfz.org · 搜索 API / 章节 API'),
      findsOneWidget,
    );
    expect(find.textContaining('不支持'), findsNothing);
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');
  });

  // ==================== V 批：健康检查与规则编辑 ====================

  group('健康检查（V 批）', () {
    testWidgets('每行显示健康角标：可用 N 条 / 失败 / 未检查', (tester) async {
      final a = parseVideoRule(_ruleJson(name: '健康源A'));
      final b = parseVideoRule(
        _ruleJson(name: '健康源B', baseUrl: 'http://127.0.0.1:8081/'),
      );
      final c = parseVideoRule(
        _ruleJson(name: '健康源C', baseUrl: 'http://127.0.0.1:8082/'),
      );
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([
          a.toJson(),
          b.toJson(),
          c.toJson(),
        ]),
      });
      final fake = _FakeHealthService(initial: {
        a.id: VideoRuleHealth(
          ruleId: a.id,
          status: VideoRuleHealthStatus.ok,
          count: 12,
          message: '搜到 12 条（关键词「test」）',
          at: DateTime(2026, 12, 15, 10),
        ),
        b.id: VideoRuleHealth(
          ruleId: b.id,
          status: VideoRuleHealthStatus.error,
          message: '站点返回 HTTP 500',
          at: DateTime(2026, 12, 15, 10),
        ),
      });
      await _pump(tester, healthService: fake, narrow: true);

      expect(find.text('可用 12 条'), findsOneWidget);
      expect(find.text('失败'), findsOneWidget);
      expect(find.text('未检查'), findsOneWidget);
      expect(find.byKey(ValueKey('video-rule-health-${a.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('video-rule-health-${b.id}')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');
    });

    testWidgets('检查全部规则：显示进度 / 可取消，完成后刷新角标并汇总',
        (tester) async {
      final a = parseVideoRule(_ruleJson(name: '源一'));
      final b = parseVideoRule(
        _ruleJson(name: '源二', baseUrl: 'http://127.0.0.1:8081/'),
      );
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([a.toJson(), b.toJson()]),
      });
      final fake = _FakeHealthService()..gate = Completer<void>();
      await _pump(tester, healthService: fake);

      await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查全部规则'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(fake.checkAllIds, [a.id, b.id]);
      expect(find.byKey(const ValueKey('video-rule-health-progress')),
          findsOneWidget);
      expect(find.textContaining('正在检查规则'), findsOneWidget);
      final cancel = find.byKey(const ValueKey('video-rule-health-cancel'));
      expect(cancel, findsOneWidget);
      await tester.tap(cancel);
      await tester.pump();
      expect(fake.lastIsCancelled?.call(), isTrue, reason: '取消标记传给服务');

      fake.gate!.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const ValueKey('video-rule-health-progress')),
          findsNothing);
      expect(find.text('可用 3 条'), findsOneWidget);
      expect(find.text('无结果'), findsOneWidget);
      expect(find.textContaining('检查完成'), findsOneWidget);
      expect(find.textContaining('已取消'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');
    });

    testWidgets('行菜单「检查这个源」：调一次 check 并更新角标', (tester) async {
      final rule = parseVideoRule(_ruleJson(name: '单查源'));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([rule.toJson()]),
      });
      final fake = _FakeHealthService();
      await _pump(tester, healthService: fake);

      await tester.tap(find.byKey(ValueKey('video-rule-row-menu-${rule.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查这个源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(fake.checkedIds, [rule.id]);
      expect(find.text('可用 5 条'), findsOneWidget);
      expect(find.textContaining('「单查源」可用 5 条'), findsOneWidget);
    });
  });

  group('编辑 JSON（V 批）', () {
    testWidgets('点一行打开编辑框：预填 JSON，保存后改写并保留停用状态',
        (tester) async {
      final rule = parseVideoRule(_ruleJson(name: '待改源', enabled: false));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([rule.toJson()]),
      });
      await _pump(tester);

      await tester.tap(find.text('待改源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('编辑 JSON'), findsOneWidget);
      final field = find.byKey(const ValueKey('video-rule-edit-text'));
      expect(field, findsOneWidget);
      final initial = tester.widget<TextField>(field).controller!.text;
      expect(initial, contains('"name": "待改源"'));
      expect(initial, contains('"enabled": false'));

      await tester.enterText(
        field,
        jsonEncode({
          ...rule.toJson(),
          'baseUrl': 'https://edited.example/',
        }),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('video-rule-edit-save')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final stored = await VideoRuleStore().getAll();
      expect(stored, hasLength(1));
      expect(stored.single.baseUrl, 'https://edited.example/');
      expect(stored.single.enabled, isFalse, reason: '编辑后启用状态保持');
      expect(find.textContaining('已保存「待改源」'), findsOneWidget);
      expect(find.text('编辑 JSON'), findsNothing);
    });

    testWidgets('非法 JSON / 缺字段：对话框里显示原因，不关窗不落库',
        (tester) async {
      final rule = parseVideoRule(_ruleJson(name: '原样源'));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([rule.toJson()]),
      });
      await _pump(tester);

      await tester.tap(find.text('原样源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final field = find.byKey(const ValueKey('video-rule-edit-text'));

      // 不是合法 JSON
      await tester.enterText(field, '{bad');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('video-rule-edit-save')));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-rule-edit-error')), findsOneWidget);
      expect(find.text('不是有效的 JSON'), findsOneWidget);
      expect(find.text('编辑 JSON'), findsOneWidget, reason: '校验失败不关弹窗');

      // 缺 baseUrl
      await tester.enterText(field, jsonEncode({'name': '缺地址'}));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('video-rule-edit-save')));
      await tester.pump();
      expect(find.text('缺少 baseUrl'), findsOneWidget);
      expect(find.text('编辑 JSON'), findsOneWidget);

      // 取消：原规则一个字段都不改
      await tester.tap(find.byKey(const ValueKey('video-rule-edit-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final stored = await VideoRuleStore().getAll();
      expect(stored, hasLength(1));
      expect(stored.single.name, '原样源');
      expect(stored.single.baseUrl, 'http://127.0.0.1:8080/');
    });

    testWidgets('名称（id）变更：提示会作为新规则加入，保存后原规则保留',
        (tester) async {
      final rule = parseVideoRule(_ruleJson(name: '旧源'));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([rule.toJson()]),
      });
      await _pump(tester);

      await tester.tap(find.text('旧源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final field = find.byKey(const ValueKey('video-rule-edit-text'));
      await tester.enterText(
        field,
        jsonEncode({
          ...rule.toJson(),
          'id': 'rule_new_id',
          'name': '新源',
        }),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('video-rule-edit-rename-hint')),
        findsOneWidget,
      );
      expect(find.textContaining('作为新规则加入'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-rule-edit-save')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final stored = await VideoRuleStore().getAll();
      expect(stored.map((r) => r.id).toSet(), {rule.id, 'rule_new_id'});
      expect(find.textContaining('已保存为新规则「新源」'), findsOneWidget);
    });
  });

  // ==================== X 批：检查关键词 / 导出规则 ====================

  group('检查关键词（X 批）', () {
    testWidgets('顶部显示当前关键词；弹框改名保存进 prefs，检查全部传入新关键词',
        (tester) async {
      final rule = parseVideoRule(_ruleJson(name: '关键词源'));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([rule.toJson()]),
      });
      final fake = _FakeHealthService();
      await _pump(tester, healthService: fake, narrow: true);

      expect(find.text('检查关键词：「test」（点此修改）'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-rule-health-keyword')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('检查用的关键词'), findsOneWidget);
      final field =
          find.byKey(const ValueKey('video-rule-health-keyword-input'));
      expect(tester.widget<TextField>(field).controller!.text, 'test',
          reason: '预填当前值');

      await tester.enterText(field, '火影');
      await tester.tap(find.byKey(const ValueKey('video-rule-health-keyword-save')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleHealthKeywordKey), '火影');
      expect(find.text('检查关键词：「火影」（点此修改）'), findsOneWidget);
      expect(find.textContaining('检查关键词已保存'), findsOneWidget);

      // 之后的检查全部用新关键词
      await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查全部规则'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(fake.lastCheckAllKeyword, '火影');

      // 单条检查同样带新关键词
      await tester.tap(find.byKey(ValueKey('video-rule-row-menu-${rule.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('检查这个源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(fake.lastCheckKeyword, '火影');
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');
    });

    testWidgets('取消弹框：关键词不变，prefs 不写', (tester) async {
      await _pump(tester);
      expect(find.text('检查关键词：「test」（点此修改）'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-rule-health-keyword')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.enterText(
        find.byKey(const ValueKey('video-rule-health-keyword-input')),
        '不要保存',
      );
      await tester.tap(find.byKey(const ValueKey('video-rule-health-keyword-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleHealthKeywordKey), isNull);
      expect(find.text('检查关键词：「test」（点此修改）'), findsOneWidget);
    });

    testWidgets('已存过关键词：进页面就显示保存的那份', (tester) async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthKeywordKey: '进击',
      });
      await _pump(tester);
      expect(find.text('检查关键词：「进击」（点此修改）'), findsOneWidget);
    });
  });

  group('导出规则（X 批）', () {
    test('纯函数：导出 JSON 是合法数组、字段完整、不含凭据类字段；文件名带时间',
        () {
      final rules = [
        parseVideoRule(_ruleJson(name: '导出A')),
        parseVideoRule(
          _ruleJson(name: '导出B', baseUrl: 'https://b.example/'),
        ),
      ];
      final text = videoRuleExportJson(rules);
      final decoded = jsonDecode(text) as List;
      expect(decoded, hasLength(2));
      expect(decoded.map((e) => (e as Map)['name']).toSet(), {'导出A', '导出B'});
      expect((decoded.first as Map)['baseUrl'], 'http://127.0.0.1:8080/');
      expect((decoded.first as Map).containsKey('headers'), isTrue);

      // 规则本就没有凭据：导出文本里不该出现这些词
      final lower = text.toLowerCase();
      for (final word in [
        'cookie',
        'token',
        'secret',
        'password',
        'sessdata',
        'authorization',
      ]) {
        expect(lower.contains(word), isFalse, reason: '导出不该含 $word');
      }

      expect(
        videoRuleExportFileName(DateTime(2026, 12, 17, 5, 6, 7)),
        'amoTV-rules-20261217-050607.json',
      );
    });

    testWidgets('空列表点导出：提示一句，不写文件也不调分享通道', (tester) async {
      var shareCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(kShareChannel),
        (call) async {
          shareCalls++;
          return true;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(kShareChannel), null));
      // widget 测试的 fake-async 时钟推不动真实 IO → 用同步 API 建临时目录
      final dir = Directory.systemTemp.createTempSync('rule_export_empty_');
      addTearDown(() {
        try {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        } catch (_) {
          // 清理失败忽略
        }
      });
      await _pump(tester, exportDir: dir);

      await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出规则'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('还没有视频规则可导出'), findsOneWidget);
      expect(shareCalls, 0);
      expect(dir.existsSync() && dir.listSync().isNotEmpty, isFalse,
          reason: '空列表不生成文件');
    });

    testWidgets('有规则点导出：写合法 JSON 数组文件并调 shareFile', (tester) async {
      final a = parseVideoRule(_ruleJson(name: '导出源A'));
      final b = parseVideoRule(
        _ruleJson(name: '导出源B', baseUrl: 'https://b.example/'),
      );
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([a.toJson(), b.toJson()]),
      });
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(kShareChannel),
        (call) async {
          calls.add(call);
          return true;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(kShareChannel), null));
      final dir = Directory.systemTemp.createTempSync('rule_export_');
      addTearDown(() {
        try {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        } catch (_) {
          // 清理失败忽略
        }
      });
      await _pump(tester, exportDir: dir);

      await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出规则'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 200));

      expect(calls, hasLength(1), reason: '一次点击只该有一次分享调用');
      expect(calls.single.method, 'shareFile');
      final args = calls.single.arguments as Map<Object?, Object?>;
      expect(args['mimeType'], 'application/json');
      expect('${args['subject']}', contains('规则'));
      final path = '${args['path']}';
      expect(path, endsWith('.json'));
      final file = File(path);
      expect(file.existsSync(), isTrue, reason: '先写文件再分享');
      final decoded = jsonDecode(file.readAsStringSync()) as List;
      expect(decoded, hasLength(2));
      expect(decoded.map((e) => (e as Map)['name']).toSet(), {'导出源A', '导出源B'});
      expect(file.readAsStringSync(), contains('"baseUrl"'));
    });

    testWidgets('分享失败：SnackBar 给可读原因，不崩', (tester) async {
      final a = parseVideoRule(_ruleJson(name: '导出源'));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([a.toJson()]),
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(kShareChannel),
        (call) async => false,
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(kShareChannel), null));
      final dir = Directory.systemTemp.createTempSync('rule_export_fail_');
      addTearDown(() {
        try {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        } catch (_) {
          // 清理失败忽略
        }
      });
      await _pump(tester, exportDir: dir);

      await tester.tap(find.byKey(const ValueKey('video-rule-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导出规则'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.textContaining('分享失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('从文件导入（X 批）：数组 / 单对象都支持', () {
    testWidgets('文件里是数组：导入 2 条', (tester) async {
      _mockFilePicker({
        'name': 'rules.json',
        'content': jsonEncode([
          _ruleJson(name: '文件数组源A'),
          _ruleJson(name: '文件数组源B', baseUrl: 'https://b.example/'),
        ]),
        'sizeBytes': 200,
      });
      await _pump(tester);

      await tester.tap(find.byKey(const ValueKey('video-rule-import-file')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final rules = await VideoRuleStore().getAll();
      expect(rules.map((r) => r.name).toSet(), {'文件数组源A', '文件数组源B'});
      expect(find.textContaining('已导入 2 个规则'), findsOneWidget);
    });

    testWidgets('文件里是单个对象：导入 1 条', (tester) async {
      _mockFilePicker({
        'name': 'one.json',
        'content': jsonEncode(_ruleJson(name: '文件单对象源')),
        'sizeBytes': 100,
      });
      await _pump(tester);

      await tester.tap(find.byKey(const ValueKey('video-rule-import-file')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final rules = await VideoRuleStore().getAll();
      expect(rules.single.name, '文件单对象源');
      expect(find.textContaining('已导入 1 个规则'), findsOneWidget);
    });
  });
}
