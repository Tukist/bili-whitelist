// 视频源管理页（N2）：空态 / 两种导入 / 启停 / 删除 / JSON 查看 / 360dp。
//
// 存储用真 [VideoRuleStore]（SharedPreferences mock），导入通道用 mock
// method channel（与 book_source_page_test 同一套写法）。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/video_rule_page.dart';
import 'package:bili_whitelist_app/services/file_import_service.dart';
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
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(narrow ? 360 : 411, narrow ? 640 : 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: VideoRulePage(indexService: indexService),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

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
}
