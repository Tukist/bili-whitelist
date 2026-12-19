// Bangumi 匿名接口客户端（v2.98.0，AC 批）单元测试：
// - 三段解析纯函数（搜索 / 分集 / 评论）：正常数据、空列表、坏 JSON、坏条目跳过
// - API 层走假 Dio adapter（不访问真实接口）：请求路径与 query、UA 头、
//   响应字节走 decodeTextBytes（带 BOM 也能解）、分页取到 total、表情上限 500
// - 错误分类：404 未找到 / 空列表 / 坏 JSON 解析失败 / 500 与网络异常
// - 评论按 episodeId 内存缓存（二次命中不再请求；空结果不缓存）
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/services/bgm_api.dart';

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

BgmApi _apiWith(HttpClientAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: kBgmApiBaseUrl));
  dio.httpClientAdapter = adapter;
  return BgmApi(dio: dio);
}

String? _uaOf(RequestOptions o) {
  for (final e in o.headers.entries) {
    if (e.key.toLowerCase() == 'user-agent') return '${e.value}';
  }
  return null;
}

void main() {
  group('parseBgmSearch 纯函数', () {
    test('正常搜索 JSON：取 id / name / name_cn / images.large，坏条目跳过', () {
      final json = jsonEncode({
        'list': [
          {
            'id': 253,
            'name': 'Cowboy Bebop',
            'name_cn': '星际牛仔',
            'images': {
              'large': '//lain.bgm.tv/pic/cover/l/1.jpg',
              'small': 'http://lain.bgm.tv/pic/cover/s/1.jpg',
            },
          },
          {
            'id': 302,
            'name': '攻壳机动队',
            'name_cn': '',
            'images': {'medium': 'https://lain.bgm.tv/pic/cover/m/2.jpg'},
          },
          {'name': '缺 id 的脏条目'},
          'not a map',
          {'id': 0, 'name': 'id 非法'},
        ],
      });
      final list = parseBgmSearch(json);
      expect(list, hasLength(2));
      expect(list[0].id, 253);
      expect(list[0].name, 'Cowboy Bebop');
      expect(list[0].nameCn, '星际牛仔');
      expect(list[0].displayName, '星际牛仔');
      expect(list[0].cover, 'https://lain.bgm.tv/pic/cover/l/1.jpg',
          reason: '// 补 https');
      expect(list[1].displayName, '攻壳机动队', reason: 'name_cn 为空回退原名');
      expect(list[1].cover, 'https://lain.bgm.tv/pic/cover/m/2.jpg');
    });

    test('空列表 → []；坏 JSON / 根不是对象 / list 不是数组 → FormatException', () {
      expect(parseBgmSearch('{"list":[]}'), isEmpty);
      expect(() => parseBgmSearch('not json'), throwsFormatException);
      expect(() => parseBgmSearch('[]'), throwsFormatException);
      expect(() => parseBgmSearch('{"list":123}'), throwsFormatException);
    });
  });

  group('parseBgmEpisodes 纯函数', () {
    test('正常分集 JSON：ep / sort / title 回退与坏条目跳过', () {
      final json = jsonEncode({
        'data': [
          {
            'id': 1001,
            'ep': 1,
            'sort': 1,
            'name': 'Beginning',
            'name_cn': '第一话',
          },
          {
            'id': 1002,
            'ep': 2.5,
            'sort': 2.5,
            'name': 'Special',
            'name_cn': '',
          },
          {'id': 1003, 'ep': 3, 'sort': 3, 'name': '', 'name_cn': ''},
          {'ep': 9},
        ],
        'total': 3,
      });
      final list = parseBgmEpisodes(json);
      expect(list, hasLength(3));
      expect(list[0].title, '第一话');
      expect(list[0].ep, 1.0);
      expect(list[0].sort, 1.0);
      expect(list[1].title, 'Special');
      expect(list[1].ep, 2.5);
      expect(list[2].title, '第 3 集', reason: 'name / name_cn 都空按集号兜底');
    });

    test('空 data → []；坏 JSON / data 不是数组 / 根不是对象 → FormatException', () {
      expect(parseBgmEpisodes('{"data":[],"total":0}'), isEmpty);
      expect(() => parseBgmEpisodes('{bad'), throwsFormatException);
      expect(() => parseBgmEpisodes('[]'), throwsFormatException);
      expect(() => parseBgmEpisodes('{"data":{}}'), throwsFormatException);
    });
  });

  group('parseBgmComments 纯函数', () {
    test('正常评论数组：昵称 / 头像 / 时间 / BBCode 原样 / replies 嵌套解析', () {
      final json = jsonEncode([
        {
          'id': 9001,
          'createdAt': 1700000000,
          'content': '[b]好[/b] (bgm38)\n[img]https://lain.bgm.tv/a.png[/img]',
          'user': {
            'id': 7,
            'username': 'alice_u',
            'nickname': '爱丽丝',
            'avatar': {'large': '//lain.bgm.tv/avatar/7.jpg'},
          },
          'replies': [
            {
              'id': 9101,
              'createdAt': 1700000100,
              'content': '回复正文',
              'user': {'username': 'bob_u', 'nickname': ''},
            },
            {'id': 0, 'content': '缺 id 的回复'},
          ],
        },
        {
          'id': 9002,
          'createdAt': 1700000200,
          'content': '第二条',
          'user': {'username': 'only_user'},
          'replies': null,
        },
        {'content': '缺 id 的评论'},
        'bad',
      ]);
      final list = parseBgmComments(json);
      expect(list, hasLength(2));
      expect(list[0].id, 9001);
      expect(list[0].userId, 7);
      expect(list[0].nickname, '爱丽丝');
      expect(list[0].avatar, 'https://lain.bgm.tv/avatar/7.jpg');
      expect(list[0].createdAtSec, 1700000000);
      expect(list[0].content, '[b]好[/b] (bgm38)\n[img]https://lain.bgm.tv/a.png[/img]',
          reason: 'BBCode 原文原样保留，由 UI 解析');
      expect(list[0].replies, hasLength(1));
      expect(list[0].replies[0].id, 9101);
      expect(list[0].replies[0].nickname, 'bob_u', reason: 'nickname 空回退 username');
      expect(list[0].replies[0].content, '回复正文');
      expect(list[0].replies[0].createdAtSec, 1700000100);
      expect(list[1].nickname, 'only_user');
      expect(list[1].replies, isEmpty);
    });

    test('空数组 → []；坏 JSON / 根不是数组 → FormatException', () {
      expect(parseBgmComments('[]'), isEmpty);
      expect(() => parseBgmComments('{bad'), throwsFormatException);
      expect(() => parseBgmComments('{}'), throwsFormatException);
    });
  });

  group('searchSubjects API', () {
    test('请求路径 / query / UA 正确，响应字节可解（带 UTF-8 BOM 也行）', () async {
      final body = jsonEncode({
        'list': [
          {'id': 253, 'name': 'Cowboy Bebop', 'name_cn': '星际牛仔'},
        ],
      });
      // 前置 UTF-8 BOM：decodeTextBytes 会剥掉，jsonDecode 才认
      final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(body)];
      final adapter = _Adapter((o) => _rawBytes(bytes));
      final api = _apiWith(adapter);

      final res = await api.searchSubjects('星际牛仔');
      expect(res.ok, isTrue);
      expect(res.data, hasLength(1));
      expect(res.data!.first.displayName, '星际牛仔');

      final req = adapter.requests.single;
      expect(req.uri.path,
          '/search/subject/${Uri.encodeComponent('星际牛仔')}');
      expect(req.uri.queryParameters['type'], '2');
      expect(req.uri.queryParameters['responseGroup'], 'small');
      expect(req.uri.queryParameters['max_results'], '10');
      expect(_uaOf(req), kBgmUserAgent);
      expect(req.responseType, ResponseType.bytes,
          reason: '按字节收再走 decodeTextBytes');
    });

    test('空关键词不发请求；404 → notFound；空列表 → notFound；坏 JSON → parse', () async {
      final adapter = _Adapter((o) => _jsonBytes({'list': <Object>[]}));
      final api = _apiWith(adapter);

      final emptyKw = await api.searchSubjects('  ');
      expect(emptyKw.ok, isTrue);
      expect(emptyKw.data, isEmpty);
      expect(adapter.requests, isEmpty, reason: '空关键词不发请求');

      final none = await api.searchSubjects('不存在的番');
      expect(none.ok, isFalse);
      expect(none.error, BgmErrorKind.notFound);
      expect(none.message, contains('没有搜到'));

      final adapter404 = _Adapter((o) => _jsonBytes({'error': 'not found'}, status: 404));
      final api404 = _apiWith(adapter404);
      final r404 = await api404.searchSubjects('x');
      expect(r404.error, BgmErrorKind.notFound);

      final adapterBad = _Adapter((o) => _badJson());
      final apiBad = _apiWith(adapterBad);
      final bad = await apiBad.searchSubjects('x');
      expect(bad.ok, isFalse);
      expect(bad.error, BgmErrorKind.parse);
      expect(bad.message, kBgmParseErrorMessage);
    });

    test('HTTP 500 / 网络异常 → network（永不抛）', () async {
      final adapter500 = _Adapter((o) => _jsonBytes({'error': 'x'}, status: 500));
      final r500 = await _apiWith(adapter500).searchSubjects('x');
      expect(r500.ok, isFalse);
      expect(r500.error, BgmErrorKind.network);
      expect(r500.message, contains('HTTP 500'));

      final adapterErr = _Adapter((o) => throw DioException(
            requestOptions: o,
            type: DioExceptionType.connectionError,
          ));
      final rErr = await _apiWith(adapterErr).searchSubjects('x');
      expect(rErr.ok, isFalse);
      expect(rErr.error, BgmErrorKind.network);
      expect(rErr.message, kBgmNetworkErrorMessage);
    });
  });

  group('fetchEpisodes API', () {
    test('按 total 翻页取全：offset 0 → 2，共 3 集，query 带 subject_id/type/limit', () async {
      final adapter = _Adapter((o) {
        final offset = int.parse(o.uri.queryParameters['offset']!);
        if (offset == 0) {
          return _jsonBytes({
            'data': [
              {'id': 11, 'ep': 1, 'sort': 1, 'name': '第一话'},
              {'id': 12, 'ep': 2, 'sort': 2, 'name': '第二话'},
            ],
            'total': 3,
          });
        }
        return _jsonBytes({
          'data': [
            {'id': 13, 'ep': 3, 'sort': 3, 'name': '第三话'},
          ],
          'total': 3,
        });
      });
      final api = _apiWith(adapter);
      final res = await api.fetchEpisodes(42);
      expect(res.ok, isTrue);
      expect(res.data!.map((e) => e.id), [11, 12, 13]);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests[0].uri.queryParameters['subject_id'], '42');
      expect(adapter.requests[0].uri.queryParameters['type'], '0');
      expect(adapter.requests[0].uri.queryParameters['limit'], '100');
      expect(adapter.requests[0].uri.queryParameters['offset'], '0');
      expect(adapter.requests[1].uri.queryParameters['offset'], '2');
      expect(_uaOf(adapter.requests[0]), kBgmUserAgent);
    });

    test('分集上限 500：total=600 每页 100 条 → 5 次请求、返回 500 条', () async {
      final adapter = _Adapter((o) {
        final offset = int.parse(o.uri.queryParameters['offset']!);
        final data = List<Map<String, dynamic>>.generate(
          100,
          (i) => {
            'id': offset + i + 1,
            'ep': offset + i + 1,
            'sort': offset + i + 1,
            'name': '第${offset + i + 1}话',
          },
        );
        return _jsonBytes({'data': data, 'total': 600});
      });
      final api = _apiWith(adapter);
      final res = await api.fetchEpisodes(1);
      expect(res.ok, isTrue);
      expect(res.data, hasLength(kBgmMaxEpisodes));
      expect(res.data!.first.id, 1);
      expect(res.data!.last.id, 500);
      expect(adapter.requests, hasLength(5));
      expect(
        adapter.requests.map((r) => r.uri.queryParameters['offset']),
        ['0', '100', '200', '300', '400'],
      );
    });

    test('空 data → empty；404 → notFound；坏 JSON → parse', () async {
      final emptyApi = _apiWith(_Adapter((o) => _jsonBytes({'data': [], 'total': 0})));
      final empty = await emptyApi.fetchEpisodes(1);
      expect(empty.ok, isFalse);
      expect(empty.error, BgmErrorKind.empty);
      expect(empty.message, kBgmNoEpisodesMessage);

      final api404 = _apiWith(_Adapter((o) => _jsonBytes({}, status: 404)));
      final nf = await api404.fetchEpisodes(1);
      expect(nf.error, BgmErrorKind.notFound);

      final apiBad = _apiWith(_Adapter((o) => _badJson()));
      final bad = await apiBad.fetchEpisodes(1);
      expect(bad.error, BgmErrorKind.parse);
    });
  });

  group('fetchComments API', () {
    test('请求 next.bgm.tv 路径 + UA，解析评论；二次命中内存缓存不再请求', () async {
      final adapter = _Adapter((o) => _jsonBytes([
            {
              'id': 9001,
              'createdAt': 1700000000,
              'content': '第一条评论',
              'user': {'id': 1, 'nickname': '甲'},
              'replies': <Object>[],
            },
          ]));
      final api = _apiWith(adapter);
      final first = await api.fetchComments(1027);
      expect(first.ok, isTrue);
      expect(first.data!.single.content, '第一条评论');

      final req = adapter.requests.single;
      expect(req.uri.toString(),
          'https://next.bgm.tv/p1/episodes/1027/comments');
      expect(_uaOf(req), kBgmUserAgent);

      final second = await api.fetchComments(1027);
      expect(second.ok, isTrue);
      expect(second.data, same(first.data));
      expect(adapter.requests, hasLength(1), reason: '同 episodeId 内存缓存复用');
    });

    test('空数组 → empty 且不缓存（重试会再请求）；坏 JSON/非数组 → parse；404 → notFound', () async {
      final adapterEmpty = _Adapter((o) => _jsonBytes(<Object>[]));
      final apiEmpty = _apiWith(adapterEmpty);
      final empty = await apiEmpty.fetchComments(5);
      expect(empty.ok, isFalse);
      expect(empty.error, BgmErrorKind.empty);
      expect(empty.message, kBgmNoCommentsMessage);
      await apiEmpty.fetchComments(5);
      expect(adapterEmpty.requests, hasLength(2), reason: '空结果不缓存');

      final badApi = _apiWith(_Adapter((o) => _jsonBytes({'not': 'array'})));
      final bad = await badApi.fetchComments(5);
      expect(bad.error, BgmErrorKind.parse);

      final nfApi = _apiWith(_Adapter((o) => _jsonBytes({}, status: 404)));
      final nf = await nfApi.fetchComments(5);
      expect(nf.error, BgmErrorKind.notFound);
    });

    test('网络异常 → network（永不抛）', () async {
      final adapter = _Adapter((o) => throw DioException(
            requestOptions: o,
            type: DioExceptionType.receiveTimeout,
          ));
      final res = await _apiWith(adapter).fetchComments(5);
      expect(res.ok, isFalse);
      expect(res.error, BgmErrorKind.network);
    });
  });

  group('searchSubjectsLarge API（AJ2 批）', () {
    test('responseGroup=large / max_results=3 / UA；解析评分 / 排名 / 集数 / 日期 / 封面',
        () async {
      final adapter = _Adapter((o) => _jsonBytes({
            'list': [
              {
                'id': 55770,
                'name': '進撃の巨人',
                'name_cn': '进击的巨人',
                'rating': {'score': 8.2, 'total': 32448},
                'rank': 113,
                'eps': 25,
                'air_date': '2013-04-07',
                'images': {'large': '//lain.bgm.tv/pic/cover/l/abc.jpg'},
              },
            ],
          }));
      final api = _apiWith(adapter);
      final res = await api.searchSubjectsLarge('进击的巨人');
      expect(res.ok, isTrue);
      final s = res.data!.single;
      expect(s.id, 55770);
      expect(s.score, 8.2);
      expect(s.rank, 113);
      expect(s.eps, 25);
      expect(s.airDate, '2013-04-07');
      expect(s.cover, 'https://lain.bgm.tv/pic/cover/l/abc.jpg');

      final req = adapter.requests.single;
      expect(req.uri.path,
          '/search/subject/${Uri.encodeComponent('进击的巨人')}');
      expect(req.uri.queryParameters['type'], '2');
      expect(req.uri.queryParameters['responseGroup'], 'large');
      expect(req.uri.queryParameters['max_results'], '3');
      expect(_uaOf(req), kBgmUserAgent);
    });

    test('空关键词不发请求；空列表 / 404 → notFound；坏 JSON → parse', () async {
      final adapter = _Adapter((o) => _jsonBytes({'list': <Object>[]}));
      final api = _apiWith(adapter);
      final emptyKw = await api.searchSubjectsLarge('  ');
      expect(emptyKw.ok, isTrue);
      expect(emptyKw.data, isEmpty);
      expect(adapter.requests, isEmpty);

      final none = await api.searchSubjectsLarge('不存在的番');
      expect(none.ok, isFalse);
      expect(none.error, BgmErrorKind.notFound);

      final nf = await _apiWith(
              _Adapter((o) => _jsonBytes({}, status: 404)))
          .searchSubjectsLarge('x');
      expect(nf.error, BgmErrorKind.notFound);

      final bad = await _apiWith(_Adapter((o) => _badJson()))
          .searchSubjectsLarge('x');
      expect(bad.error, BgmErrorKind.parse);
      expect(bad.message, kBgmParseErrorMessage);
    });
  });
}
