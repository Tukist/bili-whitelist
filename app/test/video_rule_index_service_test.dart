// 远程视频规则索引（O1）的单测。
//
// 分两层：
// 1. **纯函数**：三种索引形态的识别（与生成工具共用一份）、版本比较、
//    相对地址归一、镜像前缀；
// 2. **服务**（假 `HttpClientAdapter`，不访问网络）：按 id 合并、只更新更高
//    版本、保留 enabled、坏 JSON / 超限 / 部分失败、地址与摘要落 prefs。
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/video_rule_index_core.dart';
import 'package:bili_whitelist_app/services/video_rule_index_service.dart';
import 'package:bili_whitelist_app/services/video_rule_store.dart';

/// 按完整 URL 找 handler；没配的 URL 一律 404。
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.routes);

  final Map<String, Future<ResponseBody> Function(RequestOptions)> routes;
  final List<String> requested = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final url = options.uri.toString();
    requested.add(url);
    final handler = routes[url];
    if (handler == null) {
      return Future.value(ResponseBody.fromString('not found', 404));
    }
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

Future<ResponseBody> _json(Object data) async {
  final bytes = utf8.encode(jsonEncode(data));
  return ResponseBody.fromBytes(
    bytes,
    200,
    headers: {
      'content-type': ['application/json; charset=utf-8'],
      Headers.contentLengthHeader: ['${bytes.length}'],
    },
  );
}

Future<ResponseBody> _rawText(String text) async {
  final bytes = utf8.encode(text);
  return ResponseBody.fromBytes(
    bytes,
    200,
    headers: {
      'content-type': ['text/plain; charset=utf-8'],
      Headers.contentLengthHeader: ['${bytes.length}'],
    },
  );
}

VideoRuleIndexService _service(_FakeAdapter adapter, {int? maxBytes}) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return VideoRuleIndexService(
    dio: dio,
    maxBytes: maxBytes ?? kVideoRuleIndexMaxBytes,
  );
}

Map<String, dynamic> _ruleJson({
  String name = '索引源',
  String baseUrl = 'https://index.example/',
  String version = '',
  bool enabled = true,
  String list = 'css:.item',
}) =>
    {
      'name': name,
      'baseUrl': baseUrl,
      'version': version,
      'enabled': enabled,
      'search': {
        'url': '/search?q=@keyword',
        'list': list,
        'name': 'css:.title@text',
        'href': 'css:a@href',
      },
      'chapters': {'roads': '', 'episodes': 'css:a'},
    };

const String _kIndexUrl = 'https://index.example/index.json';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('纯函数：索引形态', () {
    test('规则数组', () {
      final doc = parseVideoRuleIndexDocument([
        _ruleJson(name: '甲'),
        'not-a-map',
      ]);
      expect(doc.shape, 'inline');
      expect(doc.rules.single['name'], '甲');
      expect(doc.problems.single, contains('第 2 条不是对象'));
      expect(doc.error, isNull);
    });

    test('{"rules":[…]}（含大小写不敏感的键名）', () {
      final doc = parseVideoRuleIndexDocument({
        'Rules': [_ruleJson(name: '乙')],
      });
      expect(doc.shape, 'inline');
      expect(doc.rules.single['name'], '乙');
    });

    test('{"index":[…]} 引用列表', () {
      final doc = parseVideoRuleIndexDocument({
        'index': [
          {'name': 'X', 'url': 'https://x.example/x.json'},
          {'name': '缺地址'},
        ],
      });
      expect(doc.shape, 'refs');
      expect(doc.refs.single.name, 'X');
      expect(doc.refs.single.url, 'https://x.example/x.json');
      expect(doc.problems.single, contains('缺少 url'));
    });

    test('单条规则文件（引用列表里每个 url 指向的就是它）', () {
      final doc = parseVideoRuleIndexDocument(_ruleJson(name: '单条'));
      expect(doc.shape, 'inline');
      expect(doc.rules.single['name'], '单条');
    });

    test('不像索引的输入只给一句 error，不抛', () {
      expect(parseVideoRuleIndexDocument('x').error, isNotNull);
      expect(parseVideoRuleIndexDocument(42).error, isNotNull);
      expect(parseVideoRuleIndexDocument({'foo': 1}).error, isNotNull);
      expect(parseVideoRuleIndexDocument({'rules': 'x'}).error, isNotNull);
    });

    test('相对地址按索引地址归一', () {
      expect(
        resolveVideoRuleIndexRef('a.json', 'https://h.example/dir/index.json'),
        'https://h.example/dir/a.json',
      );
      expect(
        resolveVideoRuleIndexRef('/a.html', 'https://h.example/dir/index.json'),
        'https://h.example/a.html',
      );
      expect(
        resolveVideoRuleIndexRef('ftp://x/a', 'https://h.example/i.json'),
        isEmpty,
      );
    });

    test('镜像前缀：<url> 占位 / 前缀拼接 / 空串直连', () {
      expect(
        applyVideoRuleIndexMirror('https://a/b.json', ''),
        'https://a/b.json',
      );
      expect(
        applyVideoRuleIndexMirror('https://a/b.json', 'https://m.example'),
        'https://m.example/https://a/b.json',
      );
      expect(
        applyVideoRuleIndexMirror(
          'https://a/b.json',
          'https://m.example/?u=<url>',
        ),
        'https://m.example/?u=https://a/b.json',
      );
    });
  });

  group('纯函数：版本比较（按数字段）', () {
    test('1.2 < 1.10（不是字典序）', () {
      expect(compareVideoRuleVersion('1.2', '1.10'), lessThan(0));
      expect(compareVideoRuleVersion('1.10', '1.2'), greaterThan(0));
    });

    test('相等 / 缺段 / 前缀 / 空版本', () {
      expect(compareVideoRuleVersion('1.0', '1'), 0);
      expect(compareVideoRuleVersion('v2', '2.0.0'), 0);
      expect(compareVideoRuleVersion('2', '1.9.9'), greaterThan(0));
      expect(compareVideoRuleVersion('', ''), 0);
      expect(compareVideoRuleVersion('1', ''), greaterThan(0));
    });
  });

  group('服务：拉取与合并', () {
    test('规则数组：新增两条并记住地址 / 摘要', () async {
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json([
              _ruleJson(name: '甲', version: '1.0'),
              _ruleJson(name: '乙', baseUrl: 'https://b.example/'),
            ]),
      });

      final result = await _service(adapter).fetchIndex(url: _kIndexUrl);

      expect(result.ok, isTrue);
      expect(result.added, 2);
      expect(result.updated, 0);
      expect(result.skipped, 0);
      expect(result.errors, isEmpty);
      final stored = await VideoRuleStore().getAll();
      expect(stored.map((r) => r.name), ['甲', '乙']);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleIndexUrlKey), _kIndexUrl);
      final sync = prefs.getString(kVideoRuleIndexLastSyncKey);
      expect(sync, contains('新增 2'));
    });

    test('{"rules":[…]} 形态同样能拉', () async {
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json({
              'rules': [_ruleJson(name: '包里的源')],
            }),
      });
      final result = await _service(adapter).fetchIndex(url: _kIndexUrl);
      expect(result.added, 1);
      expect((await VideoRuleStore().getAll()).single.name, '包里的源');
    });

    test('引用列表：逐个拉规则文件；坏引用只记错误', () async {
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json({
              'index': [
                {'name': 'X', 'url': 'https://index.example/x.json'},
                {'name': 'Y', 'url': 'https://index.example/y.json'},
                {'name': '缺的', 'url': 'https://index.example/missing.json'},
              ],
            }),
        'https://index.example/x.json': (_) => _json(_ruleJson(name: 'X 源')),
        'https://index.example/y.json': (_) => _json(_ruleJson(name: 'Y 源')),
      });

      final result = await _service(adapter).fetchIndex(url: _kIndexUrl);

      expect(result.added, 2);
      expect(result.errors, hasLength(1));
      expect(result.errors.single, contains('HTTP 404'));
      expect(
        (await VideoRuleStore().getAll()).map((r) => r.name).toSet(),
        {'X 源', 'Y 源'},
      );
    });

    test('已存在且版本更高 → 替换字段、保留本地 enabled', () async {
      final local = parseVideoRule(
        _ruleJson(name: '同名源', version: '1.0', enabled: false),
      );
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
      });
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json([
              _ruleJson(
                name: '同名源',
                version: '1.1',
                enabled: true,
                list: 'css:.new',
              ),
            ]),
      });

      final result = await _service(adapter).fetchIndex(url: _kIndexUrl);

      expect(result.updated, 1);
      expect(result.added, 0);
      final stored = (await VideoRuleStore().getAll()).single;
      expect(stored.enabled, isFalse);
      expect(stored.version, '1.1');
      expect(stored.search.list, 'css:.new');
    });

    test('版本不更高（1.2 vs 1.10）→ 跳过，本地不动', () async {
      final local = parseVideoRule(
        _ruleJson(name: '同名源', version: '1.10', list: 'css:.mine'),
      );
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
      });
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json([
              _ruleJson(name: '同名源', version: '1.2', list: 'css:.theirs'),
            ]),
      });

      final result = await _service(adapter).fetchIndex(url: _kIndexUrl);

      expect(result.skipped, 1);
      expect(result.updated, 0);
      final stored = (await VideoRuleStore().getAll()).single;
      expect(stored.version, '1.10');
      expect(stored.search.list, 'css:.mine');
    });

    test('坏 JSON → fatalError，不写存储也不写同步记录', () async {
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _rawText('{not json'),
      });

      final result = await _service(adapter).fetchIndex(url: _kIndexUrl);

      expect(result.ok, isFalse);
      expect(result.fatalError, contains('不是合法 JSON'));
      expect(await VideoRuleStore().getAll(), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleIndexLastSyncKey), isNull);
    });

    test('不是 http(s) 地址 → fatalError，不发请求', () async {
      final adapter = _FakeAdapter(const {});
      final result =
          await _service(adapter).fetchIndex(url: 'file:///tmp/a.json');
      expect(result.ok, isFalse);
      expect(result.fatalError, contains('http(s)'));
      expect(adapter.requested, isEmpty);
    });

    test('超限：只补到上限，其余计入跳过', () async {
      final local = parseVideoRule(_ruleJson(name: '本地源'));
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
      });
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json([
              _ruleJson(name: '新增一', baseUrl: 'https://a.example/'),
              _ruleJson(name: '新增二', baseUrl: 'https://b.example/'),
            ]),
      });

      final result =
          await _service(adapter).fetchIndex(url: _kIndexUrl, maxRules: 2);

      expect(result.added, 1);
      expect(result.skipped, 1, reason: '超上限的那条算跳过');
      expect(result.total, 2);
      expect(await VideoRuleStore().getAll(), hasLength(2));
    });

    test('镜像前缀会改写索引与规则文件的下载地址', () async {
      const mirror = 'https://m.example/';
      final adapter = _FakeAdapter({
        '$mirror$_kIndexUrl': (_) => _json({
              'index': [
                {'name': 'X', 'url': 'https://index.example/x.json'},
              ],
            }),
        '${mirror}https://index.example/x.json': (_) =>
            _json(_ruleJson(name: 'X 源')),
      });

      final result = await _service(adapter)
          .fetchIndex(url: _kIndexUrl, mirrorPrefix: mirror);

      expect(result.added, 1);
      expect(adapter.requested, everyElement(startsWith(mirror)));
    });
  });

  group('启动自动同步（O2：24 小时节流、无地址不联网）', () {
    String isoAgo(Duration ago) => DateTime.now().subtract(ago).toIso8601String();

    test('纯函数：空 / 坏记录 → 该同步；不足 24h → 不该；未来时间 → 该', () {
      final now = DateTime(2026, 12, 14, 12);
      expect(isVideoRuleIndexSyncDue(lastSyncAt: null, now: now), isTrue);
      expect(isVideoRuleIndexSyncDue(lastSyncAt: '', now: now), isTrue);
      expect(isVideoRuleIndexSyncDue(lastSyncAt: '不是时间', now: now), isTrue);
      expect(
        isVideoRuleIndexSyncDue(
          lastSyncAt: now.subtract(const Duration(hours: 23)).toIso8601String(),
          now: now,
        ),
        isFalse,
      );
      expect(
        isVideoRuleIndexSyncDue(
          lastSyncAt: now.subtract(const Duration(hours: 25)).toIso8601String(),
          now: now,
        ),
        isTrue,
      );
      expect(
        isVideoRuleIndexSyncDue(
          lastSyncAt: now.add(const Duration(hours: 3)).toIso8601String(),
          now: now,
        ),
        isTrue,
        reason: '时钟被改过也不该永久挡住自动更新',
      );
    });

    test('没填过索引地址：完全不联网', () async {
      final adapter = _FakeAdapter(const {});
      await _service(adapter).autoUpdateIfDue();
      expect(adapter.requested, isEmpty);
      expect(await VideoRuleStore().getAll(), isEmpty);
    });

    test('距上次同步不足 24 小时：离线返回', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexUrlKey: _kIndexUrl,
        kVideoRuleIndexLastSyncKey: jsonEncode({
          'at': isoAgo(const Duration(hours: 2)),
          'summary': '上次',
        }),
      });
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json([_ruleJson(name: '不该被拉')]),
      });
      await _service(adapter).autoUpdateIfDue();
      expect(adapter.requested, isEmpty);
      expect(await VideoRuleStore().getAll(), isEmpty);
    });

    test('超过 24 小时：联网合并并写新的同步时间', () async {
      final oldAt = isoAgo(const Duration(hours: 25));
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexUrlKey: _kIndexUrl,
        kVideoRuleIndexLastSyncKey: jsonEncode({'at': oldAt, 'summary': '旧'}),
      });
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) =>
            _json([_ruleJson(name: '自动同步源', version: '1.0')]),
      });

      await _service(adapter).autoUpdateIfDue();

      expect(adapter.requested, [_kIndexUrl]);
      expect((await VideoRuleStore().getAll()).single.name, '自动同步源');
      final sync = await _service(adapter).loadLastSync();
      expect(sync, isNotNull);
      expect(sync!.at, isNot(oldAt));
      final at = DateTime.parse(sync.at);
      expect(DateTime.now().difference(at).inMinutes.abs(), lessThan(2));
    });

    test('失败不抛、不写同步时间（下次启动还会重试）', () async {
      final oldAt = isoAgo(const Duration(hours: 25));
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexUrlKey: _kIndexUrl,
        kVideoRuleIndexLastSyncKey: jsonEncode({'at': oldAt, 'summary': '旧'}),
      });
      final adapter = _FakeAdapter(const {}); // 404

      await expectLater(_service(adapter).autoUpdateIfDue(), completes);
      expect(adapter.requested, [_kIndexUrl]);
      final sync = await _service(adapter).loadLastSync();
      expect(sync?.at, oldAt);
      expect(await VideoRuleStore().getAll(), isEmpty);
    });

    test('自动同步也保留本地 enabled（与手动更新同一套合并语义）', () async {
      final local = parseVideoRule(
        _ruleJson(name: '停用源', version: '1.0', enabled: false),
      );
      SharedPreferences.setMockInitialValues({
        VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
        kVideoRuleIndexUrlKey: _kIndexUrl,
        kVideoRuleIndexLastSyncKey: jsonEncode({
          'at': isoAgo(const Duration(hours: 25)),
          'summary': '旧',
        }),
      });
      final adapter = _FakeAdapter({
        _kIndexUrl: (_) => _json([
              _ruleJson(name: '停用源', version: '1.1', list: 'css:.new'),
            ]),
      });

      await _service(adapter).autoUpdateIfDue();

      final stored = (await VideoRuleStore().getAll()).single;
      expect(stored.version, '1.1');
      expect(stored.search.list, 'css:.new');
      expect(stored.enabled, isFalse, reason: '用户手动停用的源不该被自动打开');
    });
  });

  // ==================== O2：内置默认仓库 ====================
  group('内置默认仓库（O2：播种一次、清空不回填）', () {
    test('默认地址就是 KazumiRules 的 raw 索引（与 Kazumi 同仓库）', () {
      expect(
        kDefaultVideoRuleIndexUrl,
        'https://raw.githubusercontent.com/Predidit/KazumiRules/main/index.json',
      );
    });

    test('首次启动：地址为空 → 写入默认地址并记 seeded', () async {
      SharedPreferences.setMockInitialValues({});
      final service = VideoRuleIndexService();

      final seeded = await service.seedDefaultIndexUrlIfNeeded();

      expect(seeded, isTrue);
      expect(await service.loadSavedUrl(), kDefaultVideoRuleIndexUrl);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kVideoRuleIndexSeededKey), isTrue);
    });

    test('用户已填过自己的地址：不覆盖，但照样记 seeded', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexUrlKey: 'https://mine.example/index.json',
      });
      final service = VideoRuleIndexService();

      expect(await service.seedDefaultIndexUrlIfNeeded(), isFalse);
      expect(await service.loadSavedUrl(), 'https://mine.example/index.json');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kVideoRuleIndexSeededKey), isTrue);
    });

    test('播种之后用户清空地址：不再填回，也不会联网', () async {
      SharedPreferences.setMockInitialValues({});
      final service = VideoRuleIndexService();
      await service.seedDefaultIndexUrlIfNeeded();

      // 用户把地址清空（清空是有效选择：不想用内置仓库）
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kVideoRuleIndexUrlKey, '');

      expect(await service.seedDefaultIndexUrlIfNeeded(), isFalse);
      expect(await service.loadSavedUrl(), isEmpty);

      final adapter = _FakeAdapter(const {});
      await _service(adapter).autoUpdateIfDue();
      expect(adapter.requested, isEmpty);
      expect(await VideoRuleStore().getAll(), isEmpty);
    });

    test('首次启动的播种 + 自动同步：一次启动就能把仓库规则拉下来', () async {
      SharedPreferences.setMockInitialValues({});
      final adapter = _FakeAdapter({
        kDefaultVideoRuleIndexUrl: (_) => _json([
              {'name': 'AGE', 'version': '1.6', 'useNativePlayer': true},
            ]),
        'https://raw.githubusercontent.com/Predidit/KazumiRules/main/AGE.json':
            (_) => _json({
                  'name': 'AGE',
                  'version': '1.6',
                  'baseURL': 'https://www.agedm.io/',
                  'searchURL': 'https://www.agedm.io/search?query=@keyword',
                  'searchList': '//section/div',
                  'searchName': '//h5/a',
                  'searchResult': '//h5/a',
                  'chapterRoads': '//div[@id="play"]',
                  'chapterResult': '//ul/li/a',
                }),
      });
      final service = _service(adapter);

      await service.seedDefaultIndexUrlIfNeeded();
      await service.autoUpdateIfDue();

      final stored = (await VideoRuleStore().getAll()).single;
      expect(stored.name, 'AGE');
      expect(stored.baseUrl, 'https://www.agedm.io/');
      expect(stored.search.list, '//section/div');
      expect(stored.search.href, '//h5/a@href');
      expect(stored.chapters.episodes, '//ul/li/a');
      final sync = await service.loadLastSync();
      expect(sync, isNotNull);
    });
  });

  // ==================== O2：目录形态 + Kazumi 字段名 ====================
  group('目录形态与 Kazumi 字段名（O2）', () {
    test('目录形态识别成引用，地址是 <name>.json', () {
      final doc = parseVideoRuleIndexDocument([
        {'name': 'AGE', 'version': '1.6', 'useNativePlayer': true},
        {'name': 'DM84', 'version': '1.5', 'lastUpdate': 1797000000000},
      ]);
      expect(doc.shape, 'refs');
      expect([for (final ref in doc.refs) ref.url], ['AGE.json', 'DM84.json']);
      expect(
        resolveVideoRuleIndexRef(doc.refs.first.url, _kIndexUrl),
        'https://index.example/AGE.json',
      );
    });

    test('只要有一条带规则正文，就不是目录形态（仍是规则数组）', () {
      final doc = parseVideoRuleIndexDocument([
        {'name': 'AGE', 'version': '1.6'},
        _ruleJson(name: '正常规则'),
      ]);
      expect(doc.shape, 'inline');
      expect(doc.rules, hasLength(2));
    });

    test('Kazumi 字段名翻译成我们的字段名（且幂等）', () {
      final raw = <String, dynamic>{
        'name': 'AGE',
        'version': '1.6',
        'baseURL': 'https://www.agedm.io/',
        'searchURL': 'https://www.agedm.io/search?query=@keyword',
        'searchList': '//section/div',
        'searchName': '//h5/a/text()',
        'searchResult': '//h5/a',
        'chapterRoads': '//div[@id="play"]',
        'chapterResult': '//ul/li/a',
        'userAgent': 'Kazumi/1.0',
      };

      final once = normalizeVideoRuleSourceEntry(raw);
      final rule = parseVideoRule(once);

      expect(rule.baseUrl, 'https://www.agedm.io/');
      expect(rule.version, '1.6');
      expect(rule.search.url, 'https://www.agedm.io/search?query=@keyword');
      expect(rule.search.list, '//section/div');
      expect(rule.search.name, '//h5/a',
          reason: '末尾的 /text() 去掉（取文字是默认行为）');
      expect(rule.search.href, '//h5/a@href', reason: 'Kazumi 取的是 href 属性');
      expect(rule.chapters.roads, '//div[@id="play"]');
      expect(rule.chapters.episodes, '//ul/li/a');
      expect(rule.headers.userAgent, 'Kazumi/1.0');

      final twice = normalizeVideoRuleSourceEntry(once);
      expect(twice['search'], once['search'],
          reason: '幂等：再来一遍不该再补 @href');
      expect(twice['baseUrl'], 'https://www.agedm.io/');
    });

    test('已经是本项目字段的条目一个字节都不改', () {
      final raw = _ruleJson(name: '本项目规则');
      expect(normalizeVideoRuleSourceEntry(raw), raw);
    });

    test('单条 Kazumi 规则文件（baseURL 而不是 baseUrl）也认', () {
      final doc = parseVideoRuleIndexDocument({
        'name': '单条 Kazumi',
        'baseURL': 'https://x.example/',
        'searchURL': 'https://x.example/s?wd=@keyword',
        'searchList': '//li',
        'searchResult': '//a',
      });
      expect(doc.shape, 'inline');
      expect(doc.rules.single['baseUrl'], 'https://x.example/');
    });
  });

  // ==================== v2.87.0：镜像回退 / 失败可见 / 升级重植 ====================
  group('镜像回退与失败记录（v2.87.0）', () {
    const githubIndex = kDefaultVideoRuleIndexUrl;
    const ghProxy = 'https://gh-proxy.com/<url>';
    const ghfast = 'https://ghfast.top/<url>';
    const ghproxyNet = 'https://ghproxy.net/<url>';

    test('只有 github.com / githubusercontent.com 域才套镜像', () {
      expect(isVideoRuleMirrorableUrl(githubIndex), isTrue);
      expect(isVideoRuleMirrorableUrl('https://github.com/a/b'), isTrue);
      expect(isVideoRuleMirrorableUrl('https://gist.githubusercontent.com/x'), isTrue);
      expect(isVideoRuleMirrorableUrl('https://index.example/index.json'), isFalse);
      expect(isVideoRuleMirrorableUrl('https://evil-github.com/a/b'), isFalse);
      expect(
        videoRuleIndexCandidates(
          'https://index.example/index.json',
          selected: ghProxy,
        ),
        ['https://index.example/index.json'],
        reason: '普通域名绝不套镜像，只有直连',
      );
    });

    test('候选顺序与上限：选中 → 上次成功 → 公共镜像 → 直连兜底（最多 3 个）', () {
      expect(
        videoRuleIndexCandidates(githubIndex),
        [
          'https://gh-proxy.com/$githubIndex',
          'https://ghfast.top/$githubIndex',
          githubIndex,
        ],
      );
      expect(
        videoRuleIndexCandidates(githubIndex, last: ghfast),
        [
          'https://ghfast.top/$githubIndex',
          'https://gh-proxy.com/$githubIndex',
          githubIndex,
        ],
        reason: '上次成功的镜像优先',
      );
      expect(
        videoRuleIndexCandidates(githubIndex, selected: ghproxyNet),
        [
          'https://ghproxy.net/$githubIndex',
          'https://gh-proxy.com/$githubIndex',
          githubIndex,
        ],
        reason: '用户选的排最前，直连永远兜底',
      );
      for (final list in [
        videoRuleIndexCandidates(githubIndex),
        videoRuleIndexCandidates(githubIndex, selected: ghproxyNet, last: ghfast),
      ]) {
        expect(list.length, lessThanOrEqualTo(kMaxVideoRuleIndexAttempts));
        expect(list.last, githubIndex, reason: '直连永远是最后一个候选');
      }
    });

    test('镜像失败自动回退到下一个，最后直连成功；全失败才报错', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexLastMirrorKey: ghfast,
      });
      final adapter = _FakeAdapter({
        githubIndex: (_) => _json([_ruleJson(name: '直连源')]),
      });
      final result = await _service(adapter).fetchIndex(url: githubIndex);

      expect(result.ok, isTrue);
      expect(result.added, 1);
      expect(adapter.requested, [
        'https://ghfast.top/$githubIndex',
        'https://gh-proxy.com/$githubIndex',
        githubIndex,
      ]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleIndexLastMirrorKey), isNull,
          reason: '直连成功 → 删掉上次镜像，下次不再先试坏镜像');
      expect(prefs.getString(kVideoRuleIndexLastErrorKey), isNull);
    });

    test('直连与镜像全部失败：错误文案写明原因，写 index_last_error', () async {
      final adapter = _FakeAdapter(const {});
      final service = _service(adapter);
      final result = await service.fetchIndex(url: githubIndex);

      expect(result.ok, isFalse);
      expect(result.fatalError, startsWith('直连与镜像均失败：'));
      expect(result.fatalError, contains('HTTP 404'));
      expect(adapter.requested, hasLength(kMaxVideoRuleIndexAttempts));

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kVideoRuleIndexLastErrorKey);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map;
      expect(decoded['message'], result.fatalError);
      expect(DateTime.tryParse(decoded['at'].toString()), isNotNull);
      expect(prefs.getString(kVideoRuleIndexLastMirrorKey), isNull);
      final lastError = await service.loadLastError();
      expect(lastError?.message, result.fatalError);
    });

    test('成功用的镜像记到 index_last_mirror，下次优先用它；成功清失败记录',
        () async {
      const customMirror = 'https://mirror.example/<url>';
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexMirrorKey: customMirror,
        kVideoRuleIndexLastErrorKey: jsonEncode({
          'at': '2026-01-01T00:00:00.000',
          'message': '旧错误',
        }),
      });
      final adapter = _FakeAdapter({
        'https://mirror.example/$githubIndex': (_) =>
            _json([_ruleJson(name: '镜像源')]),
      });
      final service = _service(adapter);
      final result = await service.fetchIndex(url: githubIndex);

      expect(result.ok, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleIndexLastMirrorKey), customMirror);
      expect(prefs.getString(kVideoRuleIndexLastErrorKey), isNull);
      expect(adapter.requested, ['https://mirror.example/$githubIndex']);

      // 用户清掉自己选的镜像后，上次成功的镜像仍优先于公共镜像
      await prefs.remove(kVideoRuleIndexMirrorKey);
      adapter.requested.clear();
      final again = await _service(adapter).fetchIndex(url: githubIndex);
      expect(again.ok, isTrue);
      expect(adapter.requested, ['https://mirror.example/$githubIndex']);
    });

    test('失败写 index_last_error；之后成功会清掉', () async {
      final failing = _FakeAdapter(const {});
      final service = _service(failing);
      final bad = await service.fetchIndex(url: _kIndexUrl);
      expect(bad.ok, isFalse);
      expect((await service.loadLastError())?.message, bad.fatalError);

      final good = _FakeAdapter({
        _kIndexUrl: (_) => _json([_ruleJson(name: '好了')]),
      });
      final ok = await _service(good).fetchIndex(url: _kIndexUrl);
      expect(ok.ok, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleIndexLastErrorKey), isNull);
      expect(await _service(good).loadLastError(), isNull);
    });

    test('规则文件（GitHub 域）沿用成功镜像；普通域引用不套镜像', () async {
      const ruleUrl =
          'https://raw.githubusercontent.com/Predidit/KazumiRules/main/AGE.json';
      const otherUrl = 'https://index.example/x.json';
      final adapter = _FakeAdapter({
        'https://gh-proxy.com/$githubIndex': (_) => _json({
              'index': [
                {'name': 'AGE', 'url': ruleUrl},
                {'name': 'X', 'url': otherUrl},
              ],
            }),
        'https://gh-proxy.com/$ruleUrl': (_) =>
            _json(_ruleJson(name: 'AGE', baseUrl: 'https://age.example/')),
        otherUrl: (_) => _json(_ruleJson(name: 'X', baseUrl: 'https://x.example/')),
      });

      final result = await _service(adapter).fetchIndex(url: githubIndex);

      expect(result.ok, isTrue);
      expect(result.added, 2);
      expect(adapter.requested, contains('https://gh-proxy.com/$ruleUrl'));
      expect(adapter.requested, contains(otherUrl));
      expect(adapter.requested, isNot(contains('https://gh-proxy.com/$otherUrl')));
    });

    test('升级重植（seeded_v2）：老用户空地址重填一次，再清空不回填', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexSeededKey: true,
        kVideoRuleIndexUrlKey: '',
      });
      final service = VideoRuleIndexService();
      expect(await service.seedDefaultIndexUrlIfNeeded(), isTrue);
      expect(await service.loadSavedUrl(), kDefaultVideoRuleIndexUrl);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kVideoRuleIndexSeededV2Key), isTrue);

      await prefs.setString(kVideoRuleIndexUrlKey, '');
      expect(await service.seedDefaultIndexUrlIfNeeded(), isFalse);
      expect(await service.loadSavedUrl(), isEmpty);
    });

    test('seeded_v2 已设且地址为空：不再回填', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleIndexSeededV2Key: true,
        kVideoRuleIndexUrlKey: '',
      });
      final service = VideoRuleIndexService();
      expect(await service.seedDefaultIndexUrlIfNeeded(), isFalse);
      expect(await service.loadSavedUrl(), isEmpty);
    });
  });
}
