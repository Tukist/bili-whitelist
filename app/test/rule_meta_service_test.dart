// 规则搜索元数据服务（AJ2 批）单元测试：
// - 解析 Bangumi large 响应（评分 / 排名 / 集数 / 播出日期 / 封面）与缺字段容错
// - pickBestBgmSubject：归一相等 / 包含且长度比 ≥ 0.6 / 不够或无关 → null
// - 缓存：命中不发请求、TTL 7 天过期重发、上限 500 按 at 淘汰、坏缓存 / 脏条目容错
// - 失败静默（404 / 500 / 坏 JSON / 空列表 / 异常 / 空标题）永不抛
// - enrichTitles：去重归一、并发 ≤ 2、渐进回调、可取消
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/services/bgm_api.dart';
import 'package:bili_whitelist_app/services/rule_meta_service.dart';

/// 假 Dio adapter：按请求回放响应，记录每次请求。
class _Adapter implements HttpClientAdapter {
  _Adapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBytes(Object body, {int status = 200}) {
  return _rawBytes(utf8.encode(jsonEncode(body)), status: status);
}

ResponseBody _rawBytes(List<int> bytes, {int status = 200}) {
  return ResponseBody(
    Stream<Uint8List>.fromIterable(<Uint8List>[Uint8List.fromList(bytes)]),
    status,
    headers: const <String, List<String>>{
      'content-type': <String>['application/json; charset=utf-8'],
    },
  );
}

ResponseBody _badJson({int status = 200}) =>
    _rawBytes(utf8.encode('{not json'), status: status);

RuleMetaService _serviceWith(HttpClientAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: kBgmApiBaseUrl));
  dio.httpClientAdapter = adapter;
  return RuleMetaService(api: BgmApi(dio: dio));
}

Map<String, dynamic> _subjectJson({
  int id = 55770,
  String name = '進撃の巨人',
  String nameCn = '进击的巨人',
  Object? score = 8.2,
  Object? rank = 113,
  Object? eps = 25,
  String? airDate = '2013-04-07',
  String? image = '//lain.bgm.tv/pic/cover/l/abc.jpg',
}) =>
    <String, dynamic>{
      'id': id,
      'name': name,
      'name_cn': nameCn,
      if (score != null) 'rating': <String, dynamic>{'score': score, 'total': 32448},
      if (rank != null) 'rank': rank,
      if (eps != null) 'eps': eps,
      if (airDate != null) 'air_date': airDate,
      if (image != null)
        'images': <String, dynamic>{'large': image, 'small': '//x/s.jpg'},
    };

String? _uaOf(RequestOptions o) {
  for (final e in o.headers.entries) {
    if (e.key.toLowerCase() == 'user-agent') return '${e.value}';
  }
  return null;
}

Map<String, dynamic> _cacheOf(SharedPreferences prefs) {
  final raw = prefs.getString(kRuleMetaCacheKey);
  if (raw == null || raw.isEmpty) return <String, dynamic>{};
  return Map<String, dynamic>.from(jsonDecode(raw) as Map);
}

Map<String, dynamic> _metaMap({
  int subjectId = 1,
  Object? score = 8.2,
  Object? rank = 113,
  Object? eps = 25,
  Object? airDate = '2013-04-07',
  Object? cover = 'https://lain.bgm.tv/pic/cover/l/x.jpg',
  int at = 0,
}) =>
    <String, dynamic>{
      'cover': cover,
      'score': score,
      'rank': rank,
      'eps': eps,
      'airDate': airDate,
      'subjectId': subjectId,
      'at': at > 0 ? at : DateTime.now().millisecondsSinceEpoch,
    };

/// 假 lookup：控制延迟 / 并发计数 / 任意返回值（不碰网络）。
class _FakeLookupService extends RuleMetaService {
  _FakeLookupService(this.handler);

  final Future<RuleSearchMeta?> Function(String title) handler;
  final List<String> lookups = [];
  int inFlight = 0;
  int maxInFlight = 0;

  @override
  Future<RuleSearchMeta?> lookup(String title) async {
    lookups.add(title);
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      return await handler(title);
    } finally {
      inFlight--;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('parseBgmSearch large 字段', () {
    test('解析评分 / 排名 / 集数 / 播出日期 / 封面（https 归一）', () {
      final json = jsonEncode({
        'list': [_subjectJson()],
      });
      final list = parseBgmSearch(json);
      expect(list, hasLength(1));
      final s = list.single;
      expect(s.id, 55770);
      expect(s.name, '進撃の巨人');
      expect(s.nameCn, '进击的巨人');
      expect(s.score, 8.2);
      expect(s.rank, 113);
      expect(s.eps, 25);
      expect(s.airDate, '2013-04-07');
      expect(s.cover, 'https://lain.bgm.tv/pic/cover/l/abc.jpg');
    });

    test('缺字段 / 脏值容错：缺 rating/rank/eps/air_date → null / 空串；eps_count 兜底', () {
      final json = jsonEncode({
        'list': [
          {'id': 1, 'name': '只有名字', 'name_cn': ''},
          {
            'id': 2,
            'name': 'eps_count 兜底',
            'name_cn': '',
            'eps_count': 12,
            'rating': <String, dynamic>{'score': '7.3'},
            'rank': '5',
            'air_date': '2020-01-02',
          },
          {
            'id': 3,
            'name': '脏值',
            'name_cn': '',
            'rating': 'oops',
            'rank': 0,
            'eps': -1,
            'air_date': 123,
          },
        ],
      });
      final list = parseBgmSearch(json);
      expect(list, hasLength(3));
      expect(list[0].score, isNull);
      expect(list[0].rank, isNull);
      expect(list[0].eps, isNull);
      expect(list[0].airDate, '');
      expect(list[1].score, 7.3, reason: '数字字符串容错');
      expect(list[1].rank, 5);
      expect(list[1].eps, 12, reason: 'eps 缺省取 eps_count');
      expect(list[1].airDate, '2020-01-02');
      expect(list[2].score, isNull);
      expect(list[2].rank, isNull);
      expect(list[2].eps, isNull);
      expect(list[2].airDate, '');
    });
  });

  group('pickBestBgmSubject 纯函数', () {
    test('归一相等优先（name / name_cn 都算，装饰/全角差异归一后相等）', () {
      final list = [
        const BgmSubject(id: 1, name: 'OTHER'),
        const BgmSubject(id: 2, name: '進撃の巨人', nameCn: '进击的巨人'),
        const BgmSubject(id: 3, name: '进击的巨人 剧场版'),
      ];
      expect(pickBestBgmSubject(list, '进击的巨人')?.id, 2);
      expect(pickBestBgmSubject(list, '进击的巨人 全集 完结')?.id, 2);
      expect(
        pickBestBgmSubject(
          const [BgmSubject(id: 4, name: 'Steins;Gate', nameCn: '命运石之门')],
          'STEINS GATE',
        )?.id,
        4,
        reason: '标点/大小写归一后相等',
      );
    });

    test('包含且短/长 ≥ 0.6 取最高分；不足 0.6 或无关 → null', () {
      const contain = BgmSubject(id: 10, name: '', nameCn: '进击的巨人剧场版');
      // 「进击的巨人」5 字 / 「进击的巨人剧场版」8 字 = 0.625 ≥ 0.6
      expect(pickBestBgmSubject(const [contain], '进击的巨人')?.id, 10);

      const short = BgmSubject(id: 11, name: '', nameCn: '巨人');
      // 「巨人」2 / 「进击的巨人」5 = 0.4 < 0.6 → 宁缺毋滥
      expect(pickBestBgmSubject(const [short], '进击的巨人'), isNull);

      const unrelated = BgmSubject(id: 12, name: '别的番', nameCn: '完全无关');
      expect(pickBestBgmSubject(const [unrelated], '进击的巨人'), isNull);

      expect(pickBestBgmSubject(const [], '进击的巨人'), isNull);
      expect(pickBestBgmSubject(const [contain], '   '), isNull);
      expect(pickBestBgmSubject(const [contain], '全集 完结'), isNull,
          reason: '归一化为空');
    });

    test('同候选 name / name_cn 取高分；id 非法跳过；同分保留先出现的', () {
      const candidates = [
        BgmSubject(id: 0, name: '进击的巨人', nameCn: '进击的巨人'),
        BgmSubject(id: 20, name: '无关', nameCn: '进击的巨人'),
        BgmSubject(id: 21, name: '进击的巨人', nameCn: ''),
      ];
      expect(pickBestBgmSubject(candidates, '进击的巨人')?.id, 20,
          reason: '同分保留先出现的合法候选');
    });
  });

  group('lookup 请求与缓存', () {
    test('large 请求：路径 / type=2 / responseGroup=large / max_results=3 / UA / bytes；结果写缓存', () async {
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [_subjectJson()],
          }));
      final service = _serviceWith(adapter);

      final meta = await service.lookup('进击的巨人');
      expect(meta, isNotNull);
      expect(meta!.subjectId, 55770);
      expect(meta.score, 8.2);
      expect(meta.rank, 113);
      expect(meta.eps, 25);
      expect(meta.airDate, '2013-04-07');
      expect(meta.cover, 'https://lain.bgm.tv/pic/cover/l/abc.jpg');

      final req = adapter.requests.single;
      expect(req.uri.path, '/search/subject/${Uri.encodeComponent('进击的巨人')}');
      expect(req.uri.queryParameters['type'], '2');
      expect(req.uri.queryParameters['responseGroup'], 'large');
      expect(req.uri.queryParameters['max_results'], '3');
      expect(_uaOf(req), kBgmUserAgent);
      expect(req.responseType, ResponseType.bytes);

      final prefs = await SharedPreferences.getInstance();
      final cache = _cacheOf(prefs);
      expect(cache.keys, contains('进击的巨人'));
      final entry = Map<String, dynamic>.from(cache['进击的巨人'] as Map);
      expect(entry['subjectId'], 55770);
      expect(entry['score'], 8.2);
      expect(entry['at'], isA<int>());
      expect(entry['at'] as int, greaterThan(0));
    });

    test('缓存命中：同标题（装饰不同归一相同）二次 lookup 不再请求', () async {
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [_subjectJson(nameCn: '进击的巨人')],
          }));
      final service = _serviceWith(adapter);
      final first = await service.lookup('进击的巨人 全集');
      expect(first, isNotNull);
      expect(adapter.requests, hasLength(1));

      final second = await service.lookup('进击的巨人');
      expect(second, isNotNull);
      expect(second!.subjectId, first!.subjectId);
      expect(adapter.requests, hasLength(1), reason: 'TTL 内命中缓存，不发请求');
    });

    test('跨实例读 prefs 缓存：未过期直接命中不发请求', () async {
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [_subjectJson()],
          }));
      // 先让第一个实例写缓存
      await _serviceWith(adapter).lookup('进击的巨人');
      expect(adapter.requests, hasLength(1));

      final secondAdapter = _Adapter((o) => _jsonBytes({'list': <Object>[]}));
      final meta = await _serviceWith(secondAdapter).lookup('进击的巨人');
      expect(meta, isNotNull);
      expect(meta!.score, 8.2);
      expect(secondAdapter.requests, isEmpty);
    });

    test('缓存过期（TTL 7 天）：重新请求并更新 at / 数据', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final oldAt = now - kRuleMetaTtlMs - 60000;
      SharedPreferences.setMockInitialValues({
        kRuleMetaCacheKey: jsonEncode({
          '进击的巨人': _metaMap(
            subjectId: 1,
            score: 5.0,
            eps: 1,
            cover: 'https://old.example/old.jpg',
            at: oldAt,
          ),
        }),
      });
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [_subjectJson()],
          }));
      final meta = await _serviceWith(adapter).lookup('进击的巨人');
      expect(adapter.requests, hasLength(1), reason: '过期必须重发');
      expect(meta!.subjectId, 55770);
      expect(meta.score, 8.2);
      expect(meta.eps, 25);
      expect(meta.cover, 'https://lain.bgm.tv/pic/cover/l/abc.jpg');

      final prefs = await SharedPreferences.getInstance();
      final entry = Map<String, dynamic>.from(
          _cacheOf(prefs)['进击的巨人'] as Map);
      expect(entry['at'] as int, greaterThan(oldAt));
      expect(entry['subjectId'], 55770);
    });

    test('空标题 / 归一化为空 → null 且不发请求', () async {
      final adapter = _Adapter((o) => _jsonBytes({'list': <Object>[]}));
      final service = _serviceWith(adapter);
      expect(await service.lookup('   '), isNull);
      expect(await service.lookup('全集 完结 官方'), isNull);
      expect(adapter.requests, isEmpty);
    });
  });

  group('缓存容错与上限', () {
    test('坏缓存 JSON / 非对象根 → 当空表，照常请求并覆盖', () async {
      for (final bad in ['{not json', '[]', '"str"', '123']) {
        SharedPreferences.setMockInitialValues({kRuleMetaCacheKey: bad});
        final adapter = _Adapter((o) => _jsonBytes({
              'list': [_subjectJson()],
            }));
        final meta = await _serviceWith(adapter).lookup('进击的巨人');
        expect(meta, isNotNull, reason: '坏缓存不应让 lookup 失败：$bad');
        expect(adapter.requests, hasLength(1));
      }
    });

    test('脏条目过滤：好条目照常命中；缺 subjectId / 缺 at / 类型全错 → 忽略后重查', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      SharedPreferences.setMockInitialValues({
        kRuleMetaCacheKey: jsonEncode({
          '好番': <String, dynamic>{
            'cover': 123,
            'score': '8.2',
            'rank': '5',
            'eps': '12',
            'airDate': 456,
            'subjectId': '7',
            'at': '$now',
          },
          '坏1': 'x',
          '坏2': <String, dynamic>{'subjectId': 0, 'at': now},
          '坏3': <String, dynamic>{'subjectId': 'abc', 'at': now},
          '坏4': <String, dynamic>{'subjectId': 8},
          '坏5': <String, dynamic>{'subjectId': 9, 'at': 'oops'},
        }),
      });
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [_subjectJson(id: 77, name: '坏1', nameCn: '坏1')],
          }));
      final service = _serviceWith(adapter);

      final good = await service.lookup('好番');
      expect(good, isNotNull);
      expect(good!.subjectId, 7);
      expect(good.score, 8.2, reason: '数字字符串容错');
      expect(good.rank, 5);
      expect(good.eps, 12);
      expect(good.cover, '', reason: '非字符串封面回落空串');
      expect(good.airDate, '', reason: '非字符串日期回落空串');
      expect(adapter.requests, isEmpty, reason: '好条目直接命中');

      final bad = await service.lookup('坏1');
      expect(bad, isNotNull);
      expect(bad!.subjectId, 77, reason: '脏条目被忽略 → 重新请求');
      expect(adapter.requests, hasLength(1));
    });

    test('上限 500 条：超过后按 at 最旧淘汰最旧条目，保留最近的仍可命中', () async {
      var nextId = 1;
      final adapter = _Adapter((o) {
        // path 是编码后的，取最后一段解码（pathSegments 已解码，不能再 decode）
        final rawSeg = o.uri.path.split('/').last;
        final kw = Uri.decodeComponent(rawSeg);
        return _jsonBytes({
          'list': [
            _subjectJson(
              id: nextId++,
              name: kw,
              nameCn: kw,
              score: 7.0,
              rank: 1,
              eps: 12,
              airDate: '2020-01-01',
              image: null,
            ),
          ],
        });
      });
      final service = _serviceWith(adapter);
      for (var i = 0; i <= kRuleMetaMaxEntries; i++) {
        final meta = await service.lookup('番剧$i');
        expect(meta, isNotNull, reason: 'i=$i');
      }
      expect(adapter.requests, hasLength(kRuleMetaMaxEntries + 1));

      final prefs = await SharedPreferences.getInstance();
      final cache = _cacheOf(prefs);
      expect(cache, hasLength(kRuleMetaMaxEntries));
      expect(cache.containsKey('番剧0'), isFalse, reason: '最旧（at 相同按插入先后）被淘汰');
      expect(cache.containsKey('番剧1'), isTrue);
      expect(cache.containsKey('番剧$kRuleMetaMaxEntries'), isTrue);

      final before = adapter.requests.length;
      await service.lookup('番剧$kRuleMetaMaxEntries');
      expect(adapter.requests, hasLength(before), reason: '留下的仍命中缓存');
      await service.lookup('番剧0');
      expect(adapter.requests, hasLength(before + 1), reason: '被淘汰的重新请求');
    });
  });

  group('失败静默', () {
    test('404 / 500 / 坏 JSON / 空列表 / 异常 → null 且不抛、不写缓存', () async {
      final cases = <String, _Adapter>{
        '404': _Adapter((o) => _jsonBytes({'error': 'x'}, status: 404)),
        '500': _Adapter((o) => _rawBytes(utf8.encode('err'), status: 500)),
        '坏JSON': _Adapter((o) => _badJson()),
        '空列表': _Adapter((o) => _jsonBytes({'list': <Object>[]})),
        '网络异常': _Adapter((o) => throw DioException(
              requestOptions: o,
              type: DioExceptionType.connectionError,
            )),
      };
      for (final entry in cases.entries) {
        SharedPreferences.setMockInitialValues({});
        final service = _serviceWith(entry.value);
        final meta = await service.lookup('进击的巨人');
        expect(meta, isNull, reason: entry.key);
        expect(entry.value.requests, hasLength(1), reason: entry.key);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(kRuleMetaCacheKey), isNull,
            reason: '${entry.key} 不该写缓存');
      }
    });

    test('有结果但没有标题匹配的条目 → null（不贴错评分、不写缓存）', () async {
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [
              _subjectJson(id: 99, name: '完全别的番', nameCn: '别的番'),
            ],
          }));
      final service = _serviceWith(adapter);
      expect(await service.lookup('进击的巨人'), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kRuleMetaCacheKey), isNull);
    });
  });

  group('enrichTitles', () {
    test('归一化去重保序 + 并发上限 2 + 每条即回调；无匹配不进结果', () async {
      final metaByTitle = <String, RuleSearchMeta>{
        '番剧0': const RuleSearchMeta(score: 8.0, eps: 12, subjectId: 1),
        '番剧1': const RuleSearchMeta(score: 7.0, eps: 12, subjectId: 2),
        '番剧2': const RuleSearchMeta(score: 6.0, eps: 12, subjectId: 3),
        '番剧4': const RuleSearchMeta(score: 5.0, eps: 12, subjectId: 4),
      };
      final callbacks = <String, RuleSearchMeta>{};
      final fake = _FakeLookupService((title) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return metaByTitle[title];
      });
      final result = await fake.enrichTitles(
        <String>[
          '番剧0',
          '番剧0 全集', // 归一后重复，跳过
          '   ', // 空，跳过
          '番剧1',
          '番剧2',
          '番剧3', // 无匹配
          '番剧4',
          '全集', // 归一化为空，跳过
        ],
        concurrency: 2,
        onResult: (norm, meta) => callbacks[norm] = meta,
      );

      expect(fake.lookups, ['番剧0', '番剧1', '番剧2', '番剧3', '番剧4'],
          reason: '去重归一保序，空标题不查');
      expect(fake.maxInFlight, lessThanOrEqualTo(2), reason: '并发上限 2');
      expect(result.keys.toSet(), {'番剧0', '番剧1', '番剧2', '番剧4'});
      expect(result['番剧0']!.subjectId, 1);
      expect(result.containsKey('番剧3'), isFalse);
      expect(callbacks.keys.toSet(), result.keys.toSet());
      expect(callbacks['番剧4']!.score, 5.0);
    });

    test('空标题列表不发请求；单条先到即先回调', () async {
      final fake = _FakeLookupService((title) async =>
          const RuleSearchMeta(score: 8.0, subjectId: 1));
      expect(await fake.enrichTitles(const []), isEmpty);
      expect(fake.lookups, isEmpty);

      final slow = Completer<void>();
      final fake2 = _FakeLookupService((title) async {
        if (title == '慢番') {
          await slow.future;
          return const RuleSearchMeta(score: 6.0, subjectId: 2);
        }
        return const RuleSearchMeta(score: 8.0, subjectId: 1);
      });
      final seen = <String>[];
      final future = fake2.enrichTitles(
        const ['快番', '慢番'],
        concurrency: 2,
        onResult: (norm, _) => seen.add(norm),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(seen, ['快番'], reason: '快番到达即回调，不等慢番');
      slow.complete();
      final all = await future;
      expect(all.keys.toSet(), {'快番', '慢番'});
      expect(seen, containsAll(<String>['快番', '慢番']));
    });

    test('可取消：isCancelled 返回非 null 后不再派发新查询、不回调', () async {
      final fake = _FakeLookupService((title) async =>
          RuleSearchMeta(score: 8.0, subjectId: title.hashCode));
      final seen = <String>[];
      String? isCancelled() => seen.isEmpty ? null : 'stop';
      final result = await fake.enrichTitles(
        const ['番剧0', '番剧1', '番剧2', '番剧3'],
        concurrency: 1,
        isCancelled: isCancelled,
        onResult: (norm, _) => seen.add(norm),
      );
      expect(fake.lookups, ['番剧0'], reason: '拿到第一条回调后取消，不再派发');
      expect(result.keys, ['番剧0']);
      expect(seen, ['番剧0']);
    });

    test('回调抛异常不拖垮整批（永不抛）', () async {
      final fake = _FakeLookupService((title) async =>
          const RuleSearchMeta(score: 8.0, subjectId: 1));
      final result = await fake.enrichTitles(
        const ['番剧0', '番剧1'],
        concurrency: 1,
        onResult: (_, __) => throw StateError('ui boom'),
      );
      expect(result.keys.toSet(), {'番剧0', '番剧1'});
    });
  });
}
