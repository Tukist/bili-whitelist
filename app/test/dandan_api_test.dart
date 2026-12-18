// 弹弹play 弹幕源（v2.97.0，AB 批）单元测试：
// - 签名纯函数：固定 appId/secret/timestamp/path → base64 结果（独立按公式算）
// - 凭据读写：secure storage key（dandan_app_id / dandan_app_secret）+
//   未配置时统一文案
// - parseDandanComments：p 各段（时间 / 模式 / 颜色 / 来源）映射、坏数据跳过、
//   按时间升序、source 正确
// - search / episodes / comments 解析、缓存不重复打接口
// - 错误分类：401/403 签名失败、429 限流、网络、空弹幕、数据异常
// - prefs `dandan:match` 媒体键 → episodeId 映射（写入 / 读回 / 上限裁剪）
//
// 全部走假 Dio adapter，不访问真实弹弹play 接口。
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/services/dandan_api.dart';

const MethodChannel _secureChannel =
    MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

/// 内存版 secure storage（mock 原生通道，同 manage_panel_test）。
Map<String, String> _secure = {};

void _mockSecureStorage() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_secureChannel, (call) async {
    final args = (call.arguments as Map?) ?? const {};
    switch (call.method) {
      case 'read':
        return _secure[args['key'] as String?];
      case 'write':
        final key = args['key'] as String?;
        if (key == null) return false;
        _secure[key] = args['value'] as String? ?? '';
        return true;
      case 'delete':
        _secure.remove(args['key'] as String?);
        return true;
      default:
        return null;
    }
  });
}

/// 假 Dio adapter：按 path 回放响应，记录每次请求。
class _Adapter implements HttpClientAdapter {
  _Adapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  List<RequestOptions> forPath(String path) =>
      requests.where((r) => r.uri.path == path).toList();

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

ResponseBody _jsonOk(Map<String, dynamic> body, {int status = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      'content-type': ['application/json; charset=utf-8'],
    },
  );
}

DandanApi _apiWith(HttpClientAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: kDandanBaseUrl));
  dio.httpClientAdapter = adapter;
  return DandanApi(dio: dio);
}

Future<void> _seedCreds() async {
  _secure['dandan_app_id'] = 'abc';
  _secure['dandan_app_secret'] = 'xyz';
}

void _expectFail<T>(
  DandanResult<T> res,
  DandanErrorKind kind,
  String messagePart,
) {
  expect(res.ok, isFalse, reason: '应当失败：$kind');
  expect(res.error, kind);
  expect(res.message, contains(messagePart));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _secure = {};
    _mockSecureStorage();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_secureChannel, null);
  });

  group('签名纯函数 dandanSignature', () {
    test('固定参数 → 独立按公式算出的 base64 结果', () {
      // 独立算式：base64(sha256('abc' + '1700000000' +
      //   '/api/v2/comment/123' + 'xyz'))（python hashlib 复核）
      const expected = 'ldztaJMD7uPg2pui8b+g5fhLLxCQ9qJmoRl7APJxvWw=';
      final sig = dandanSignature(
        appId: 'abc',
        appSecret: 'xyz',
        timestamp: 1700000000,
        path: '/api/v2/comment/123',
      );
      expect(sig, expected);
    });

    test('path / timestamp / secret 任一变化 → 签名变化；只认 path 不认 query', () {
      final base = dandanSignature(
        appId: 'abc',
        appSecret: 'xyz',
        timestamp: 1700000000,
        path: '/api/v2/comment/123',
      );
      expect(
        dandanSignature(
          appId: 'abc',
          appSecret: 'xyz',
          timestamp: 1700000001,
          path: '/api/v2/comment/123',
        ),
        isNot(base),
      );
      expect(
        dandanSignature(
          appId: 'abc',
          appSecret: 'xyz',
          timestamp: 1700000000,
          path: '/api/v2/comment/124',
        ),
        isNot(base),
      );
      expect(
        dandanSignature(
          appId: 'abc',
          appSecret: 'xyw',
          timestamp: 1700000000,
          path: '/api/v2/comment/123',
        ),
        isNot(base),
      );
    });
  });

  group('凭据读写（secure storage）', () {
    test('保存 → 已配置 + 读出；清除 → 未配置；key 是固定两个', () async {
      final api = DandanApi();
      expect(await api.hasCredentials(), isFalse);
      expect(await api.loadCredentials(), isNull);

      await api.saveCredentials('  my-id  ', ' my-secret ');
      expect(_secure['dandan_app_id'], 'my-id', reason: '应 trim 后存');
      expect(_secure['dandan_app_secret'], 'my-secret');
      expect(await api.hasCredentials(), isTrue);
      final creds = await api.loadCredentials();
      expect(creds!.appId, 'my-id');
      expect(creds.appSecret, 'my-secret');
      // toString 不泄露凭据内容
      expect(creds.toString(), isNot(contains('my-secret')));
      expect(creds.toString(), isNot(contains('my-id')));

      await api.clearCredentials();
      expect(_secure.containsKey('dandan_app_id'), isFalse);
      expect(_secure.containsKey('dandan_app_secret'), isFalse);
      expect(await api.hasCredentials(), isFalse);
    });

    test('只有一半凭据（脏数据）→ 视为未配置', () async {
      _secure['dandan_app_id'] = 'only-id';
      final api = DandanApi();
      expect(await api.loadCredentials(), isNull);
      expect(await api.hasCredentials(), isFalse);
    });

    test('secure storage 读取抛异常 → loadCredentials 给 null、不崩', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_secureChannel, (call) async {
        throw PlatformException(code: 'KeyStoreException');
      });
      final api = DandanApi();
      expect(await api.loadCredentials(), isNull);
      expect(await api.hasCredentials(), isFalse);
    });
  });

  group('parseDandanComments（p 字段口径）', () {
    test('正常 p：时间 / 模式 / 颜色 / 来源 → Danmaku 各字段', () {
      const body = '{"comments":['
          '{"cid":1,"p":"1.5,1,16777215,BiliBili","m":" 你好 "},'
          '{"cid":2,"p":"2.5,4,16711680,Gamer","m":"底部"},'
          '{"cid":3,"p":"3.5,5,255,DanDanPlay","m":"顶部"}'
          ']}';
      final list = parseDandanComments(body);
      expect(list, hasLength(3));

      expect(list[0].timeSec, 1.5);
      expect(list[0].mode, 1);
      expect(list[0].isScroll, isTrue);
      expect(list[0].fontSize, kDandanDanmakuFontSize);
      expect(list[0].fontSize, 25);
      expect(list[0].color, 0xFFFFFFFF);
      expect(list[0].text, '你好');
      expect(list[0].source, 'BiliBili');

      expect(list[1].mode, 4);
      expect(list[1].isBottom, isTrue);
      expect(list[1].color, 0xFFFF0000);
      expect(list[1].source, 'Gamer');

      expect(list[2].mode, 5);
      expect(list[2].isTop, isTrue);
      expect(list[2].color, 0xFF0000FF);
      expect(list[2].source, 'DanDanPlay');
    });

    test('按时间升序排序（输入乱序）', () {
      const body = '{"comments":['
          '{"p":"10,1,255,A","m":"后"},'
          '{"p":"1,1,255,A","m":"先"},'
          '{"p":"5,1,255,A","m":"中"}'
          ']}';
      final list = parseDandanComments(body);
      expect(list.map((d) => d.text).toList(), ['先', '中', '后']);
      expect(list.map((d) => d.timeSec).toList(), [1, 5, 10]);
    });

    test('坏数据跳过不抛：非法 JSON / 非 Map / 缺段 / 类型非法 / 空文本', () {
      expect(parseDandanComments(''), isEmpty);
      expect(parseDandanComments('not json'), isEmpty);
      expect(parseDandanComments('[]'), isEmpty);
      expect(parseDandanComments('{}'), isEmpty);
      expect(parseDandanComments('{"comments":"oops"}'), isEmpty);

      const body = '{"comments":['
          '"not-a-map",'
          '{"p":"1,1,255","m":"p 只有 3 段"},'
          '{"p":"abc,1,255,A","m":"时间非法"},'
          '{"p":"1,x,255,A","m":"模式非法"},'
          '{"p":"1,1,zzz,A","m":"颜色非法"},'
          '{"p":"1,1,255,A","m":"   "},'
          '{"p":"1,1,255,A"},'
          '{"p":"2,1,16777215,BiliBili","m":"唯一有效"},'
          '{"p":"NaN,1,255,A","m":"NaN 时间"}'
          ']}';
      final list = parseDandanComments(body);
      expect(list, hasLength(1));
      expect(list.single.text, '唯一有效');
      expect(list.single.source, 'BiliBili');
    });

    test('source 为空串也保留（不因第 4 段空而丢）', () {
      const body = '{"comments":[{"p":"1,1,255,","m":"无来源"}]}';
      final list = parseDandanComments(body);
      expect(list, hasLength(1));
      expect(list.single.source, '');
    });

    test('B 站 XML 解析的弹幕 source 仍是空串', () {
      final list = parseDanmakuXml(
        '<i><d p="1.5,1,25,16777215">B站弹幕</d></i>',
      );
      expect(list, hasLength(1));
      expect(list.single.source, '');
    });
  });

  group('searchEpisodes / fetchBangumiEpisodes / fetchEpisodeComments', () {
    test('searchEpisodes：请求路径 / 查询 / 鉴权头 + 响应解析', () async {
      await _seedCreds();
      final adapter = _Adapter((options) {
        expect(options.uri.path, kDandanSearchPath);
        expect(options.uri.queryParameters['anime'], '进击的巨人');
        expect(options.uri.queryParameters['v2'], 'true');
        final headers = options.headers;
        expect(headers['X-AppId'], 'abc');
        expect(headers['X-Auth'], 1);
        final ts = int.parse(headers['X-Timestamp'] as String);
        expect(
          headers['X-Signature'],
          dandanSignature(
            appId: 'abc',
            appSecret: 'xyz',
            timestamp: ts,
            path: kDandanSearchPath,
          ),
        );
        return _jsonOk({
          'animes': [
            {
              'animeId': 10,
              'animeTitle': '进击的巨人',
              'typeDescription': 'TV',
              'episodes': [
                {'episodeId': 1},
                {'episodeId': 2},
                {'episodeId': 3},
              ],
            },
            {
              'animeId': 11,
              'animeTitle': '某续作',
              'episodeCount': 12,
            },
            {'animeTitle': '缺 animeId 的脏条目'},
          ],
          'hasMore': false,
        });
      });
      final api = _apiWith(adapter);
      final res = await api.searchEpisodes('  进击的巨人  ');
      expect(res.ok, isTrue);
      expect(res.data, hasLength(2));
      expect(res.data![0].animeId, 10);
      expect(res.data![0].animeTitle, '进击的巨人');
      expect(res.data![0].typeDescription, 'TV');
      expect(res.data![0].episodeCount, 3, reason: '带 episodes 列表时取其长度');
      expect(res.data![1].episodeCount, 12);
      expect(adapter.requests, hasLength(1));
    });

    test('fetchBangumiEpisodes：路径带 animeId + 分集解析 / 缺集号兜底', () async {
      await _seedCreds();
      final adapter = _Adapter((options) {
        expect(options.uri.path, '${kDandanBangumiPath}42');
        return _jsonOk({
          'bangumi': {
            'animeId': 42,
            'episodes': [
              {'episodeId': 101, 'episodeTitle': '第1话', 'episodeNumber': 1},
              {'episodeId': 102, 'episodeTitle': ''},
              {'episodeTitle': '缺 episodeId 的脏条目'},
            ],
          },
          'success': true,
          'errorCode': 0,
          'errorMessage': '',
        });
      });
      final api = _apiWith(adapter);
      final res = await api.fetchBangumiEpisodes(42);
      expect(res.ok, isTrue);
      expect(res.data, hasLength(2));
      expect(res.data![0].episodeId, 101);
      expect(res.data![0].episodeTitle, '第1话');
      expect(res.data![0].episodeNumber, 1);
      expect(res.data![1].episodeId, 102);
      expect(res.data![1].episodeNumber, 2, reason: '缺集号按列表顺序补齐');
      expect(res.data![1].episodeTitle, '第 2 集', reason: '空标题给兜底名');
    });

    test('fetchEpisodeComments：path / query + 解析 + 内存缓存不重复请求', () async {
      await _seedCreds();
      final adapter = _Adapter((options) {
        expect(options.uri.path, '${kDandanCommentPath}123');
        expect(options.uri.queryParameters['withRelated'], 'true');
        expect(options.uri.queryParameters['chConvert'], '0');
        return _jsonOk({
          'comments': [
            {'cid': 1, 'p': '2,1,16777215,BiliBili', 'm': '二'},
            {'cid': 2, 'p': '1,5,255,Gamer', 'm': '一'},
          ],
          'success': true,
          'errorCode': 0,
        });
      });
      final api = _apiWith(adapter);
      final first = await api.fetchEpisodeComments(123);
      expect(first.ok, isTrue);
      expect(first.data, hasLength(2));
      expect(first.data!.map((d) => d.text).toList(), ['一', '二']);
      expect(first.data!.map((d) => d.source).toList(), ['Gamer', 'BiliBili']);
      expect(adapter.requests, hasLength(1));

      // 第二次同 episodeId：内存缓存命中，不再请求
      final second = await api.fetchEpisodeComments(123);
      expect(second.ok, isTrue);
      expect(second.data, hasLength(2));
      expect(adapter.requests, hasLength(1), reason: '同 episodeId 应走缓存');

      // 清缓存后再请求
      api.clearCommentsCache();
      final third = await api.fetchEpisodeComments(123);
      expect(third.ok, isTrue);
      expect(adapter.requests, hasLength(2));
    });

    test('chConvert 透传到 query', () async {
      await _seedCreds();
      String? seen;
      final adapter = _Adapter((options) {
        seen = options.uri.queryParameters['chConvert'];
        return _jsonOk({
          'comments': [
            {'cid': 1, 'p': '1,1,255,A', 'm': 'x'}
          ],
          'success': true,
          'errorCode': 0,
        });
      });
      final api = _apiWith(adapter);
      await api.fetchEpisodeComments(9, chConvert: 1);
      expect(seen, '1');
    });
  });

  group('错误分类（永不抛，统一 DandanResult）', () {
    test('未配置凭据 → notConfigured + 固定文案', () async {
      final adapter = _Adapter((_) => _jsonOk({}));
      final api = _apiWith(adapter);
      final s = await api.searchEpisodes('x');
      _expectFail(s, DandanErrorKind.notConfigured, kDandanNotConfiguredMessage);
      expect(s.message, '请先在设置里填写弹弹play AppId / AppSecret');
      final e = await api.fetchBangumiEpisodes(1);
      _expectFail(e, DandanErrorKind.notConfigured, kDandanNotConfiguredMessage);
      final c = await api.fetchEpisodeComments(1);
      _expectFail(c, DandanErrorKind.notConfigured, kDandanNotConfiguredMessage);
      expect(adapter.requests, isEmpty, reason: '未配置不该发任何请求');
    });

    test('401 / 403 → 签名校验失败（auth）', () async {
      await _seedCreds();
      for (final status in [401, 403]) {
        final adapter = _Adapter(
          (_) => ResponseBody.fromString(
            '{"errorMessage":"unauthorized"}',
            status,
            headers: {
              'content-type': ['application/json'],
            },
          ),
        );
        final api = _apiWith(adapter);
        final res = await api.searchEpisodes('x');
        _expectFail(res, DandanErrorKind.auth, 'AppId / AppSecret');
      }
    });

    test('429 → 限流（rateLimited）', () async {
      await _seedCreds();
      final adapter = _Adapter(
        (_) => ResponseBody.fromString(
          '{"errorMessage":"too many"}',
          429,
          headers: {
            'content-type': ['application/json'],
          },
        ),
      );
      final api = _apiWith(adapter);
      final res = await api.fetchEpisodeComments(1);
      _expectFail(res, DandanErrorKind.rateLimited, '太频繁');
    });

    test('网络异常 / 其它 HTTP 状态 → network', () async {
      await _seedCreds();
      final netApi = _apiWith(_ThrowingAdapter(
          DioExceptionType.connectionError, 'offline'));
      final net = await netApi.searchEpisodes('x');
      _expectFail(net, DandanErrorKind.network, '网络错误');

      final http500 = _apiWith(_Adapter(
        (_) => ResponseBody.fromString(
          '{}',
          500,
          headers: {
            'content-type': ['application/json'],
          },
        ),
      ));
      final res = await http500.searchEpisodes('x');
      _expectFail(res, DandanErrorKind.network, 'HTTP 500');
    });

    test('空弹幕 → noComments + 文案；comments 非列表 → badResponse', () async {
      await _seedCreds();
      final empty = _apiWith(_Adapter((_) => _jsonOk({
            'comments': [],
            'success': true,
            'errorCode': 0,
          })));
      final res = await empty.fetchEpisodeComments(1);
      _expectFail(res, DandanErrorKind.noComments, '这一集没有弹幕');
      expect(res.message, kDandanNoCommentsMessage);

      final bad = _apiWith(_Adapter((_) => _jsonOk({
            'comments': 'oops',
            'success': true,
            'errorCode': 0,
          })));
      final res2 = await bad.fetchEpisodeComments(2);
      _expectFail(res2, DandanErrorKind.badResponse, '无法解析');
    });

    test('业务错误码 / success=false / 响应非 Map → badResponse', () async {
      await _seedCreds();
      final biz = _apiWith(_Adapter((_) => _jsonOk({
            'success': false,
            'errorCode': 10001,
            'errorMessage': '参数错误',
          })));
      final res = await biz.searchEpisodes('x');
      _expectFail(res, DandanErrorKind.badResponse, '参数错误');

      final noMsg = _apiWith(_Adapter((_) => _jsonOk({
            'success': false,
            'errorCode': 20002,
          })));
      final res2 = await noMsg.fetchBangumiEpisodes(1);
      _expectFail(res2, DandanErrorKind.badResponse, '20002');

      final notMap = _apiWith(
          _Adapter((_) => ResponseBody.fromString('not-json', 200, headers: {
                'content-type': ['application/json'],
              })));
      final res3 = await notMap.searchEpisodes('x');
      _expectFail(res3, DandanErrorKind.badResponse, '无法解析');
    });

    test('searchEpisodes 空关键词 → 直接 ok 空列表（不发请求）', () async {
      final adapter = _Adapter((_) => _jsonOk({}));
      final api = _apiWith(adapter);
      final res = await api.searchEpisodes('   ');
      expect(res.ok, isTrue);
      expect(res.data, isEmpty);
      expect(adapter.requests, isEmpty);
    });
  });

  group('dandan:match 映射（prefs）', () {
    test('保存后读回；坏 JSON / 非数字值容错；上限 300 丢最旧', () async {
      expect(await loadDandanMatch('cid:1'), isNull);
      await saveDandanMatch('cid:1', 101);
      await saveDandanMatch('ext:http://a/1', 102);
      expect(await loadDandanMatch('cid:1'), 101);
      expect(await loadDandanMatch('ext:http://a/1'), 102);

      // 重新保存同一 key 会移到最新
      await saveDandanMatch('cid:1', 201);
      expect(await loadDandanMatch('cid:1'), 201);

      // 坏 JSON 不崩
      SharedPreferences.setMockInitialValues({
        kDandanMatchPrefsKey: '{bad json',
      });
      expect(await loadDandanMatch('cid:1'), isNull);
      await saveDandanMatch('cid:2', 202);
      expect(await loadDandanMatch('cid:2'), 202);
      expect(await loadDandanMatch('cid:1'), isNull, reason: '坏数据被丢弃重写');

      // 超上限丢最旧
      SharedPreferences.setMockInitialValues({});
      for (var i = 0; i < kDandanMatchMaxEntries + 5; i++) {
        await saveDandanMatch('k:$i', i);
      }
      expect(await loadDandanMatch('k:0'), isNull, reason: '最旧的被裁掉');
      expect(await loadDandanMatch('k:5'), 5);
      expect(
        await loadDandanMatch('k:${kDandanMatchMaxEntries + 4}'),
        kDandanMatchMaxEntries + 4,
      );
    });
  });
}

/// 每次请求都抛 DioException 的 adapter（模拟断网）。
class _ThrowingAdapter implements HttpClientAdapter {
  _ThrowingAdapter(this.type, this.message);

  final DioExceptionType type;
  final String message;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    throw DioException(
      requestOptions: options,
      type: type,
      message: message,
    );
  }

  @override
  void close({bool force = false}) {}
}
