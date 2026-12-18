// 视频源搜索页（N2）：空态 / 分组渲染 / 取消 / 进详情 / 360dp。
//
// 搜索服务注入假 fetcher（不起网络），规则存 SharedPreferences。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/rule_search_page.dart';
import 'package:bili_whitelist_app/services/video_rule_health_service.dart';
import 'package:bili_whitelist_app/services/video_rule_index_service.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';
import 'package:bili_whitelist_app/services/video_rule_store.dart';

Map<String, dynamic> _ruleJson({
  String name = '测试源',
  String baseUrl = 'http://127.0.0.1:8080/',
  String searchUrl = '/search?q=@keyword',
  bool enabled = true,
}) =>
    {
      'name': name,
      'baseUrl': baseUrl,
      'enabled': enabled,
      'search': {
        'url': searchUrl,
        'list': 'css:.result-item',
        'name': 'css:.title@text',
        'href': 'css:a@href',
      },
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
    };

const String _kSearchHtml = '''
<html><body>
  <ul>
    <li class="result-item"><a href="/detail"><span class="title">测试番剧</span></a></li>
    <li class="result-item"><a href="/detail2"><span class="title">第二部</span></a></li>
  </ul>
</body></html>
''';

const String _kDetailHtml = '''
<html><body><h1>测试番剧</h1>
  <div class="road"><a href="/play/1">第1集</a><a href="/play/2">第2集</a></div>
</div></body></html>
''';

VideoRule _rule({String name = '测试源', String searchUrl = '/search?q=@keyword'}) =>
    parseVideoRule(_ruleJson(name: name, searchUrl: searchUrl));

void _seed(List<VideoRule> rules) {
  SharedPreferences.setMockInitialValues({
    if (rules.isNotEmpty)
      VideoRuleStore.storageKey: jsonEncode([for (final r in rules) r.toJson()]),
  });
}

RulePageFetcher _fetcher({
  bool failSecondSource = false,
  Completer<void>? gate,
}) {
  return (uri, headers) async {
    if (gate != null) await gate.future;
    if (failSecondSource && uri.path == '/broken') {
      throw const RuleFetchException('站点返回 HTTP 500');
    }
    if (uri.path == '/detail' || uri.path == '/detail2') {
      return RulePage(url: uri.toString(), body: _kDetailHtml);
    }
    return RulePage(url: uri.toString(), body: _kSearchHtml);
  };
}

class _FakeIndexService extends VideoRuleIndexService {
  _FakeIndexService({this.result = const VideoRuleIndexResult(), this.onFetch});

  VideoRuleIndexResult result;
  final Future<void> Function(String url)? onFetch;
  final List<String> fetchedUrls = [];
  int seedCalls = 0;

  @override
  Future<bool> seedDefaultIndexUrlIfNeeded() async {
    seedCalls++;
    return super.seedDefaultIndexUrlIfNeeded();
  }

  @override
  Future<VideoRuleIndexResult> fetchIndex({
    required String url,
    String mirrorPrefix = '',
    int maxRules = VideoRuleStore.maxRules,
    VideoRuleStore? store,
  }) async {
    fetchedUrls.add(url);
    await onFetch?.call(url);
    return result;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  VideoRuleService? service,
  VideoRuleIndexService? indexService,
  bool narrow = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(narrow ? 360 : 411, narrow ? 640 : 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: RuleSearchPage(service: service, indexService: indexService),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

Future<void> _search(WidgetTester tester, String keyword) async {
  await tester.enterText(find.byType(TextField), keyword);
  await tester.tap(find.text('搜索'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('没有规则：空态 + 「去管理视频源」（360dp 不溢出）', (tester) async {
    await _pump(tester, narrow: true);
    expect(find.text('还没有视频源规则'), findsOneWidget);
    expect(find.textContaining('本 App 不内置任何视频源'), findsOneWidget);
    expect(find.text('去管理视频源'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('结果按源分组：标题带「源名 · N 条 · 状态」，失败的源不影响好源',
      (tester) async {
    _seed([
      _rule(name: '好源'),
      _rule(name: '坏源', searchUrl: '/broken?q=@keyword'),
    ]);
    await _pump(
      tester,
      service: VideoRuleService(fetcher: _fetcher(failSecondSource: true)),
    );
    await _search(tester, '测试');

    expect(find.textContaining('好源 · 2 条 · 正常'), findsOneWidget);
    expect(find.textContaining('坏源 · 0 条 · 失败'), findsOneWidget);
    expect(find.text('测试番剧'), findsOneWidget);
    expect(find.text('第二部'), findsOneWidget);
    expect(find.textContaining('500'), findsOneWidget, reason: '失败原因写清楚');
    expect(tester.takeException(), isNull);
  });

  testWidgets('点一条结果 → 进详情页（标题 = 番剧名）', (tester) async {
    _seed([_rule()]);
    await _pump(tester, service: VideoRuleService(fetcher: _fetcher()));
    await _search(tester, '测试');

    await tester.tap(find.text('测试番剧'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('共 1 条线路 · 2 集'), findsOneWidget);
    expect(find.text('线路 1 (2 集)'), findsOneWidget);
  });

  testWidgets('搜索中可取消：回来的结果被丢弃', (tester) async {
    _seed([_rule()]);
    final gate = Completer<void>();
    await _pump(
      tester,
      service: VideoRuleService(fetcher: _fetcher(gate: gate)),
    );

    await tester.enterText(find.byType(TextField), '测试');
    await tester.tap(find.text('搜索'));
    await tester.pump();
    expect(find.text('取消'), findsOneWidget, reason: '搜索中按钮变「取消」');

    await tester.tap(find.text('取消'));
    await tester.pump();
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('测试番剧'), findsNothing, reason: '取消后结果整批丢弃');
    expect(find.text('搜一部番剧'), findsOneWidget, reason: '回到未搜索空态');
    expect(tester.takeException(), isNull);
  });

  testWidgets('所有源都没结果时说明原因，而不是干说「没找到」', (tester) async {
    _seed([_rule()]);
    await _pump(
      tester,
      service: VideoRuleService(
        fetcher: (uri, headers) async => RulePage(
          url: uri.toString(),
          body: '<html><body><div class="nothing"></div></body></html>',
        ),
      ),
    );
    await _search(tester, '查不到');

    expect(find.text('没有找到「查不到」'), findsOneWidget);
    expect(find.textContaining('规则没匹配到结果'), findsOneWidget);
  });

  // ==================== v2.87.0：空态一键同步 ====================

  testWidgets('空态有「同步规则」按钮：点击走服务，成功后刷新列表', (tester) async {
    final fake = _FakeIndexService(
      result: const VideoRuleIndexResult(added: 1, total: 1),
      onFetch: (url) async {
        await VideoRuleStore().upsertAll([_rule(name: '同步源')]);
      },
    );
    await _pump(tester, indexService: fake, narrow: true);

    expect(find.text('同步规则'), findsOneWidget);
    expect(find.text('去管理视频源'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('同步规则'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(fake.seedCalls, 1);
    expect(fake.fetchedUrls, [kDefaultVideoRuleIndexUrl]);
    expect(find.textContaining('规则已同步：新增 1'), findsOneWidget);
    expect(find.text('搜一部番剧'), findsOneWidget, reason: '同步后重读规则，空态消失');
  });

  // ==================== U 批：API 模式源 ====================

  testWidgets('API 模式源能正常出结果：标题状态是「正常」不是「不支持」', (tester) async {
    _seed([parseVideoRule(_apiRuleJson(name: 'API源'))]);
    final service = VideoRuleService(
      apiFetcher: (request) async => RulePage(
        url: request.url.toString(),
        body: jsonEncode({
          'list': [
            {'name': '测试番剧', 'id': 12},
            {'name': '第二部', 'id': 13},
          ],
        }),
      ),
    );
    await _pump(tester, service: service);
    await _search(tester, '测试');

    expect(find.textContaining('API源 · 2 条 · 正常'), findsOneWidget);
    expect(find.text('测试番剧'), findsOneWidget);
    expect(find.text('第二部'), findsOneWidget);
    expect(find.textContaining('不支持'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('API 源用了不支持的 JSONPath：提示「规则用了本版不支持的写法：<原因>」',
      (tester) async {
    _seed([
      parseVideoRule(_apiRuleJson(
        name: 'API坏源',
        searchConfig: {
          'request': {
            'method': 'GET',
            'url': 'http://127.0.0.1:8080/api/search',
          },
          'listPath': r'$..list',
        },
      )),
      // 配一个好源，让结果页走列表分支（分组标题 + 原因行都能渲染）
      _rule(name: '好源'),
    ]);
    var calls = 0;
    final service = VideoRuleService(
      fetcher: _fetcher(),
      apiFetcher: (request) async {
        calls++;
        return RulePage(url: request.url.toString(), body: '{"list":[]}');
      },
    );
    await _pump(tester, service: service);
    await _search(tester, '测试');

    expect(calls, 0, reason: '静态不支持的规则不该发请求');
    expect(find.textContaining('API坏源 · 0 条 · 不支持'), findsOneWidget);
    expect(find.textContaining('规则用了本版不支持的写法'), findsOneWidget);
    expect(find.textContaining('..'), findsWidgets);
    expect(find.textContaining('好源 · 2 条 · 正常'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ==================== V 批：分组标题旁的健康状态 ====================

  testWidgets('分组标题旁显示该源上次的健康状态（已检查时）', (tester) async {
    final good = _rule(name: '好源');
    final bad = parseVideoRule(_ruleJson(
      name: '坏源',
      baseUrl: 'http://127.0.0.1:8081/',
    ));
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey:
          jsonEncode([good.toJson(), bad.toJson()]),
      kVideoRuleHealthStorageKey: jsonEncode({
        good.id: {
          'status': 'ok',
          'count': 12,
          'message': '',
          'at': 123,
        },
        bad.id: {
          'status': 'error',
          'count': 0,
          'message': '站点返回 HTTP 500',
          'at': 123,
        },
      }),
    });
    await _pump(tester, service: VideoRuleService(fetcher: _fetcher()));
    await _search(tester, '测试');

    expect(find.byKey(ValueKey('rule-search-health-${good.id}')),
        findsOneWidget);
    expect(find.text('上次：可用 12 条'), findsOneWidget);
    expect(find.byKey(ValueKey('rule-search-health-${bad.id}')), findsOneWidget);
    expect(find.text('上次：失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('0 结果时区分「没搜到」与「不支持 / 失败」', (tester) async {
    _seed([
      _rule(name: '空源'),
      parseVideoRule(_apiRuleJson(
        name: '不支持源',
        searchConfig: {
          'request': {
            'method': 'GET',
            'url': 'http://127.0.0.1:8080/api/search',
          },
          'listPath': r'$..list',
        },
      )),
    ]);
    var apiCalls = 0;
    await _pump(
      tester,
      service: VideoRuleService(
        fetcher: (uri, headers) async => RulePage(
          url: uri.toString(),
          body: '<html><body><div class="nothing"></div></body></html>',
        ),
        apiFetcher: (request) async {
          apiCalls++;
          return RulePage(url: request.url.toString(), body: '{}');
        },
      ),
    );
    await _search(tester, '测试');

    expect(apiCalls, 0, reason: '不支持的规则不该发请求');
    expect(
      find.text('没有找到「测试」（部分源不可用）'),
      findsOneWidget,
      reason: '不是干巴巴一句「没找到」',
    );
    expect(find.textContaining('空源（无结果）'), findsOneWidget);
    expect(find.textContaining('不支持源（不支持）'), findsOneWidget);
    expect(find.textContaining('规则用了本版不支持的写法'), findsOneWidget);
    expect(find.textContaining('规则没匹配到结果'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('规则还在异步读盘时立刻点搜索：等读完照常搜（不再静默丢弃首次点击）',
      (tester) async {
    final gate = Completer<void>();
    final store = _SlowRuleStore([_rule(name: '延迟源')], gate);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(411, 914);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: RuleSearchPage(
        ruleStore: store,
        service: VideoRuleService(fetcher: _fetcher()),
      ),
    ));
    await tester.pump(); // 首帧：_rules 还是 null（getAll 卡在 gate）

    await tester.enterText(find.byType(TextField), '测试');
    await tester.tap(find.text('搜索'));
    await tester.pump();
    expect(find.text('测试番剧'), findsNothing, reason: '规则没读完，搜索还在等');

    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('延迟源 · 2 条 · 正常'), findsOneWidget);
    expect(find.text('测试番剧'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// 假 store：getAll 等 gate 放行才返回（模拟进页面瞬间规则还在异步读盘）。
class _SlowRuleStore extends VideoRuleStore {
  _SlowRuleStore(this.rules, this.gate);

  final List<VideoRule> rules;
  final Completer<void> gate;

  @override
  Future<List<VideoRule>> getAll() async {
    await gate.future;
    return rules;
  }
}

Map<String, dynamic> _apiRuleJson({
  String name = 'API源',
  String baseUrl = 'http://127.0.0.1:8080/',
  Map<String, dynamic>? searchConfig,
  Map<String, dynamic>? chapterConfig,
}) =>
    {
      'name': name,
      'baseUrl': baseUrl,
      'enabled': true,
      'searchMode': 'api',
      'chapterMode': 'api',
      'searchApiConfig': searchConfig ??
          {
            'request': {
              'method': 'GET',
              'url': 'http://127.0.0.1:8080/api/search',
              'query': {'wd': '@keyword'},
            },
            'listPath': r'$.list[*]',
            'namePath': r'$.name',
            'sourcePath': r'$.id',
            'sourceTemplate': 'http://127.0.0.1:8080/anime/@source.html',
          },
      if (chapterConfig != null) 'chapterApiConfig': chapterConfig,
    };
