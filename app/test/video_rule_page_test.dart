// 视频源管理页（N2）：空态 / 两种导入 / 启停 / 删除 / JSON 查看 / 360dp。
//
// 存储用真 [VideoRuleStore]（SharedPreferences mock），导入通道用 mock
// method channel（与 book_source_page_test 同一套写法）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/video_rule_page.dart';
import 'package:bili_whitelist_app/services/file_import_service.dart';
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

Future<void> _pump(WidgetTester tester, {bool narrow = false}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(narrow ? 360 : 411, narrow ? 640 : 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const MaterialApp(home: VideoRulePage()));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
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
}
