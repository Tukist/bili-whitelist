// 规则源离线下载服务（T 批）单测：
// - 纯函数：episodeKey 稳定 hash / m3u8 解析 / 本地改写；
// - progressive：成功落盘 / 失败清理 / 取消清理 / 4GB 上限；
// - hls：分片 + AES-128 密钥下载与改写 / 缺分片失败 / 分片数上限 /
//   SAMPLE-AES 与 BYTERANGE 明确拒绝；
// - 索引：写入 / 排序 / 脏数据过滤 / remove 连带删目录 / clear / localStreamOf。
//
// 用假 Dio adapter（不发真实网络）+ 临时目录作 rootDir（不依赖 path_provider）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/rule_download_service.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';

class _Route {
  final List<int>? bytes;
  final String? text;
  final Stream<Uint8List>? stream;
  final String? contentType;
  final String? contentLengthOverride;

  const _Route({
    this.bytes,
    this.text,
    this.stream,
    this.contentType,
    this.contentLengthOverride,
  });
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.routes);

  final Map<String, _Route> routes;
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
    final route = routes[options.uri.path];
    if (route == null) {
      return ResponseBody.fromString('not found', 404);
    }
    final headers = <String, List<String>>{
      Headers.contentTypeHeader: [route.contentType ?? 'application/octet-stream'],
    };
    if (route.contentLengthOverride != null) {
      headers[Headers.contentLengthHeader] = [route.contentLengthOverride!];
    }
    if (route.stream != null) {
      return ResponseBody(route.stream!, 200, headers: headers);
    }
    final bytes = route.bytes ?? utf8.encode(route.text ?? '');
    if (route.contentLengthOverride == null) {
      headers[Headers.contentLengthHeader] = ['${bytes.length}'];
    }
    return ResponseBody.fromBytes(bytes, 200, headers: headers);
  }

  @override
  void close({bool force = false}) {}
}

Dio _dio(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 5),
  ));
  dio.httpClientAdapter = adapter;
  return dio;
}

VideoRule _rule() => parseVideoRule({
      'id': 'rule_test',
      'name': '测试源',
      'baseUrl': 'http://example.test/',
      'headers': {
        'userAgent': 'MockUA/1.0',
        'referer': 'http://example.test/',
      },
    });

RuleStream _progressive(String path) => RuleStream(
      url: 'http://example.test$path',
      kind: 'progressive',
      headers: const {},
    );

RuleStream _hls(String path) => RuleStream(
      url: 'http://example.test$path',
      kind: 'hls',
      headers: const {},
    );

Future<bool> _exists(String path) => Directory(path).exists();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('rule_dl_test_');
  });

  tearDown(() async {
    try {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结论
    }
  });

  group('纯函数', () {
    test('ruleCacheEpisodeKey：稳定、只含十六进制、不同 URL 不同', () {
      final a = ruleCacheEpisodeKey('http://127.0.0.1:8080/play/1');
      final b = ruleCacheEpisodeKey('http://127.0.0.1:8080/play/1');
      final c = ruleCacheEpisodeKey('http://127.0.0.1:8080/play/2');
      expect(a, b);
      expect(a, isNot(c));
      expect(a, hasLength(16));
      expect(RegExp(r'^[0-9a-f]+$').hasMatch(a), isTrue);
    });

    test('parseHlsPlaylist：分片 URI / 忽略注释 / 解析 key / 标记不支持', () {
      const text = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXT-X-KEY:METHOD=AES-128,URI="keys/ep.key",IV=0x01
#EXTINF:10,
seg0.ts
#EXTINF:10,
/abs/seg1.ts
#EXTINF:10,
https://cdn.example/seg2.ts
#EXT-X-ENDLIST
''';
      final parsed = parseHlsPlaylist(text);
      expect(parsed.segments, [
        'seg0.ts',
        '/abs/seg1.ts',
        'https://cdn.example/seg2.ts',
      ]);
      expect(parsed.keyMethod, 'AES-128');
      expect(parsed.keyUri, 'keys/ep.key');
      expect(parsed.hasByteRange, isFalse);
      expect(parsed.isMaster, isFalse);
      expect(parsed.unsupportedReason, isNull);
      expect(parsed.supported, isTrue);

      final sampleAes = parseHlsPlaylist('''
#EXTM3U
#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"
#EXTINF:10,
a.ts
''');
      expect(sampleAes.unsupportedReason, contains('SAMPLE-AES'));

      final byteRange = parseHlsPlaylist('''
#EXTM3U
#EXT-X-BYTERANGE:100@0
#EXTINF:10,
a.ts
''');
      expect(byteRange.hasByteRange, isTrue);

      final master = parseHlsPlaylist('''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000
low/index.m3u8
''');
      expect(master.isMaster, isTrue);
      expect(master.segments, ['low/index.m3u8']);
    });

    test('rewriteM3u8Local：替换分片 / key URI / 去掉 BYTERANGE', () {
      const text = '''
#EXTM3U
#EXT-X-TARGETDURATION:10
#EXT-X-KEY:METHOD=AES-128,URI="keys/ep.key",IV=0x01
#EXT-X-BYTERANGE:100@0
#EXTINF:10,
http://example.test/media/a.ts
#EXTINF:10,
/abs/b.ts
#EXT-X-ENDLIST
''';
      final out = rewriteM3u8Local(
        text,
        segmentFileNames: ['seg_00000.ts', 'seg_00001.ts'],
        localKeyName: 'key.bin',
      );
      expect(out, contains('#EXTM3U'));
      expect(out, contains('URI="key.bin"'));
      expect(out, isNot(contains('keys/ep.key')));
      expect(out, isNot(contains('#EXT-X-BYTERANGE')));
      expect(out, contains('seg_00000.ts'));
      expect(out, contains('seg_00001.ts'));
      expect(out, isNot(contains('example.test')));
      expect(out, isNot(contains('/abs/b.ts')));
      expect(out, contains('#EXTINF:10,'));
      expect(out, contains('#EXT-X-ENDLIST'));

      expect(
        () => rewriteM3u8Local(
          text,
          segmentFileNames: ['seg_00000.ts'],
          localKeyName: 'key.bin',
        ),
        throwsArgumentError,
      );
    });
  });

  group('progressive（mp4 直链）', () {
    test('流式下载成功：落 video.mp4、写索引、带 UA/Referer、无 .part 残留',
        () async {
      final payload = List<int>.filled(1000, 7);
      final adapter = _FakeAdapter({
        '/media/ep1.mp4': _Route(
          bytes: payload,
          contentType: 'video/mp4',
        ),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final progress = <String>[];
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _progressive('/media/ep1.mp4'),
        title: '测试番剧',
        episodeName: '第1集',
        onProgress: (received, total) {
          progress.add('$received/$total');
        },
      );

      expect(result.ok, isTrue, reason: result.error ?? '');
      final entry = result.entry!;
      expect(entry.kind, 'progressive');
      expect(entry.workTitle, '测试番剧');
      expect(entry.episodeName, '第1集');
      expect(entry.sizeBytes, 1000);
      expect(entry.filePath, endsWith('video.mp4'));
      expect(await File(entry.filePath).length(), 1000);
      expect(await File('${entry.filePath}.part').exists(), isFalse);
      expect(progress, isNotEmpty);
      expect(progress.last, '1000/1000');

      // 请求头带规则 UA / Referer
      final req = adapter.forPath('/media/ep1.mp4').single;
      expect(req.headers['User-Agent'], 'MockUA/1.0');
      expect(req.headers['Referer'], 'http://example.test/');

      // 索引可读回
      final all = await service.getAll();
      expect(all, hasLength(1));
      expect(all.single.id, entry.id);
      expect(all.single.filePath, entry.filePath);
    });

    test('下载失败（HTTP 404）：返回 error、清理临时目录、不写索引', () async {
      final adapter = _FakeAdapter({});
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      const url = 'http://example.test/media/missing.mp4';
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _progressive('/media/missing.mp4'),
        title: '测试番剧',
        episodeName: '第1集',
      );
      expect(result.ok, isFalse);
      expect(result.cancelled, isFalse);
      expect(result.error, contains('404'));
      expect(await service.getAll(), isEmpty);
      final key = ruleCacheEpisodeKey(url);
      final base = '${tmp.path}/rule_cache/rule_test';
      expect(await _exists('$base/$key'), isFalse);
      expect(await _exists('$base/$key.tmp'), isFalse);
    });

    test('取消：中断下载并清理临时目录，不写索引', () async {
      final controller = StreamController<Uint8List>();
      controller.add(Uint8List.fromList(List<int>.filled(100, 1)));
      controller.add(Uint8List.fromList(List<int>.filled(100, 2)));
      controller.close();
      final adapter = _FakeAdapter({
        '/media/ep1.mp4': _Route(
          stream: controller.stream,
          contentType: 'video/mp4',
          contentLengthOverride: '200',
        ),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      var cancel = false;
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _progressive('/media/ep1.mp4'),
        title: '测试番剧',
        episodeName: '第1集',
        onProgress: (received, total) {
          if (received > 0) cancel = true;
        },
        isCancelled: () => cancel,
      );
      expect(result.cancelled, isTrue);
      expect(result.ok, isFalse);
      expect(await service.getAll(), isEmpty);
      final key = ruleCacheEpisodeKey('http://example.test/media/ep1.mp4');
      final base = '${tmp.path}/rule_cache/rule_test';
      expect(await _exists('$base/$key'), isFalse);
      expect(await _exists('$base/$key.tmp'), isFalse);
    });

    test('单集 4GB 上限：Content-Length 超限直接拒绝', () async {
      final adapter = _FakeAdapter({
        '/media/huge.mp4': _Route(
          bytes: const [1, 2, 3],
          contentLengthOverride: '${5 * 1024 * 1024 * 1024}',
        ),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _progressive('/media/huge.mp4'),
        title: '大文件',
        episodeName: '第1集',
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('4GB'));
      expect(await service.getAll(), isEmpty);
    });
  });

  group('hls（m3u8 分片）', () {
    String playlist() => '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:10
#EXT-X-KEY:METHOD=AES-128,URI="keys/ep.key",IV=0x00000000000000000000000000000001
#EXTINF:10,
seg0.ts
#EXTINF:10,
/abs/seg1.ts
#EXTINF:10,
https://cdn.example/seg2.ts
#EXT-X-ENDLIST
''';

    Map<String, _Route> routes() => {
          '/media/ep1.m3u8': _Route(
            text: playlist(),
            contentType: 'application/vnd.apple.mpegurl',
          ),
          '/media/keys/ep.key': _Route(bytes: List<int>.filled(16, 9)),
          '/media/seg0.ts': _Route(bytes: List<int>.filled(100, 1)),
          '/abs/seg1.ts': _Route(bytes: List<int>.filled(100, 2)),
          '/seg2.ts': _Route(bytes: List<int>.filled(100, 3)),
        };

    test('下载分片 + AES-128 密钥并改写 index.m3u8', () async {
      final adapter = _FakeAdapter(routes());
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final totals = <int?>[];
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _hls('/media/ep1.m3u8'),
        title: '测试番剧',
        episodeName: '第1集',
        episodeUrl: 'http://example.test/play/1',
        onProgress: (received, total) => totals.add(total),
      );

      expect(result.ok, isTrue, reason: result.error ?? '');
      final entry = result.entry!;
      expect(entry.kind, 'hls');
      expect(entry.filePath, endsWith('index.m3u8'));
      final dir = File(entry.filePath).parent.path;

      expect(await File('$dir/index.m3u8').exists(), isTrue);
      expect(await File('$dir/seg_00000.ts').length(), 100);
      expect(await File('$dir/seg_00001.ts').length(), 100);
      expect(await File('$dir/seg_00002.ts').length(), 100);
      expect(await File('$dir/key.bin').length(), 16);
      expect(await File('$dir/seg_00000.ts.part').exists(), isFalse);
      expect(await File('$dir/key.bin.part').exists(), isFalse);

      final indexText = await File(entry.filePath).readAsString();
      expect(indexText, contains('seg_00000.ts'));
      expect(indexText, contains('seg_00001.ts'));
      expect(indexText, contains('seg_00002.ts'));
      expect(indexText, contains('URI="key.bin"'));
      expect(indexText, isNot(contains('keys/ep.key')));
      expect(indexText, isNot(contains('http://example.test')));
      expect(indexText, isNot(contains('cdn.example')));

      expect(entry.sizeBytes,
          16 + 300 + await File(entry.filePath).length());
      expect(totals, isNotEmpty);
      expect(totals.last, 300, reason: '进度总字节 = 全部分片 Content-Length 之和');

      // 每个请求都带规则 UA / Referer
      for (final req in adapter.requests) {
        expect(req.headers['User-Agent'], 'MockUA/1.0');
        expect(req.headers['Referer'], 'http://example.test/');
      }
      // 索引写入
      final all = await service.getAll();
      expect(all.single.id, entry.id);
    });

    test('缺分片（404）：整集失败、清理临时目录、不写索引', () async {
      final map = routes()..remove('/abs/seg1.ts');
      final adapter = _FakeAdapter(map);
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _hls('/media/ep1.m3u8'),
        title: '测试番剧',
        episodeName: '第1集',
        episodeUrl: 'http://example.test/play/1',
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('404'));
      expect(await service.getAll(), isEmpty);
      final key = ruleCacheEpisodeKey('http://example.test/play/1');
      final base = '${tmp.path}/rule_cache/rule_test';
      expect(await _exists('$base/$key'), isFalse);
      expect(await _exists('$base/$key.tmp'), isFalse);
    });

    test('SAMPLE-AES 明确拒绝（不下载任何分片）', () async {
      final adapter = _FakeAdapter({
        '/media/ep1.m3u8': _Route(
          text: '''
#EXTM3U
#EXT-X-KEY:METHOD=SAMPLE-AES,URI="k"
#EXTINF:10,
seg0.ts
''',
        ),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _hls('/media/ep1.m3u8'),
        title: '测试番剧',
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('SAMPLE-AES'));
      expect(adapter.requests, hasLength(1), reason: '只拉了播放列表');
    });

    test('BYTERANGE 明确拒绝', () async {
      final adapter = _FakeAdapter({
        '/media/ep1.m3u8': _Route(
          text: '''
#EXTM3U
#EXT-X-BYTERANGE:100@0
#EXTINF:10,
seg0.ts
''',
        ),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _hls('/media/ep1.m3u8'),
        title: '测试番剧',
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('BYTERANGE'));
    });

    test('分片数超过 5000 上限：拒绝下载', () async {
      final buffer = StringBuffer('#EXTM3U\n');
      for (var i = 0; i < 5001; i++) {
        buffer.write('#EXTINF:1,\nseg$i.ts\n');
      }
      final adapter = _FakeAdapter({
        '/media/ep1.m3u8': _Route(text: buffer.toString()),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _hls('/media/ep1.m3u8'),
        title: '超长列表',
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('5000'));
      expect(adapter.requests, hasLength(1));
    });

    test('master 播放列表：取第一条子列表继续', () async {
      final adapter = _FakeAdapter({
        '/media/master.m3u8': _Route(
          text: '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=800000
low/index.m3u8
''',
        ),
        '/media/low/index.m3u8': _Route(
          text: '''
#EXTM3U
#EXTINF:10,
a.ts
#EXT-X-ENDLIST
''',
        ),
        '/media/low/a.ts': _Route(bytes: List<int>.filled(50, 1)),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _hls('/media/master.m3u8'),
        title: '测试番剧',
      );
      expect(result.ok, isTrue, reason: result.error ?? '');
      final dir = File(result.entry!.filePath).parent.path;
      expect(await File('$dir/seg_00000.ts').length(), 50);
    });
  });

  group('索引存储', () {
    RuleDownloadEntry entry({
      String id = 'rule_test#k',
      String filePath = '/tmp/none/video.mp4',
      DateTime? savedAt,
      List<RuleEpisodeRef> episodes = const [],
    }) =>
        RuleDownloadEntry(
          id: id,
          ruleId: 'rule_test',
          ruleName: '测试源',
          workTitle: '测试番剧',
          episodeName: '第1集',
          episodeIndex: 0,
          kind: 'progressive',
          filePath: filePath,
          sizeBytes: 1000,
          durationMs: 3000,
          savedAt: savedAt ?? DateTime(2026, 12, 15, 10),
          episodes: episodes,
        );

    test('坏 JSON / 脏条目 / 集列表截断 / 按时间倒序', () async {
      SharedPreferences.setMockInitialValues({
        RuleDownloadService.storageKey: '{bad json',
      });
      final service = RuleDownloadService(rootDir: tmp);
      expect(await service.getAll(), isEmpty);

      final episodes = List.generate(501, (i) => RuleEpisodeRef(name: '$i', url: 'u$i'));
      SharedPreferences.setMockInitialValues({
        RuleDownloadService.storageKey: jsonEncode([
          entry(id: 'old', savedAt: DateTime(2026, 12, 14)).toJson(),
          {'id': '', 'ruleId': 'x', 'filePath': '/x'},
          entry(
            id: 'new',
            savedAt: DateTime(2026, 12, 15, 12),
            episodes: episodes,
          ).toJson(),
        ]),
      });
      final all = await service.getAll();
      expect(all.map((e) => e.id).toList(), ['new', 'old']);
      expect(all.first.episodes, hasLength(RuleDownloadService.maxEpisodesPerEntry));
    });

    test('remove：删索引条目并删除整个集目录', () async {
      final adapter = _FakeAdapter({
        '/media/ep1.mp4': _Route(bytes: const [1, 2, 3, 4]),
      });
      final service = RuleDownloadService(dio: _dio(adapter), rootDir: tmp);
      final result = await service.downloadEpisode(
        rule: _rule(),
        stream: _progressive('/media/ep1.mp4'),
        title: '测试番剧',
        episodeName: '第1集',
      );
      final entry = result.entry!;
      final dir = File(entry.filePath).parent.path;
      expect(await _exists(dir), isTrue);

      await service.remove(entry.id);
      expect(await service.getAll(), isEmpty);
      expect(await _exists(dir), isFalse);
    });

    test('clear：清空索引并删除 rule_cache 目录', () async {
      final cacheDir = Directory('${tmp.path}/rule_cache/rule_test/abc');
      await cacheDir.create(recursive: true);
      await File('${cacheDir.path}/video.mp4').writeAsBytes([1, 2, 3]);
      SharedPreferences.setMockInitialValues({
        RuleDownloadService.storageKey: jsonEncode([
          entry(filePath: '${cacheDir.path}/video.mp4').toJson(),
        ]),
      });
      final service = RuleDownloadService(rootDir: tmp);
      await service.clear();
      expect(await service.getAll(), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(RuleDownloadService.storageKey), isNull);
      expect(await _exists('${tmp.path}/rule_cache'), isFalse);
    });

    test('localStreamOf：hls 指向 file:// index.m3u8，mp4 指向 file:// mp4，headers 为空',
        () {
      final service = RuleDownloadService(rootDir: tmp);
      final hls = service.localStreamOf(RuleDownloadEntry(
        id: 'rule_test#a',
        ruleId: 'rule_test',
        ruleName: '测试源',
        workTitle: '测试番剧',
        episodeName: '第1集',
        episodeIndex: 0,
        kind: 'hls',
        filePath: '${tmp.path}/rule_cache/rule_test/a/index.m3u8',
        sizeBytes: 10,
        durationMs: 0,
        savedAt: DateTime(2026, 12, 15),
      ));
      expect(hls.ok, isTrue);
      expect(hls.url, startsWith('file://'));
      expect(hls.url, endsWith('/index.m3u8'));
      expect(hls.kind, 'hlsLocal');
      expect(hls.isHls, isTrue);
      expect(hls.headers, isEmpty);

      final mp4 = service.localStreamOf(entry(
        filePath: '${tmp.path}/rule_cache/rule_test/b/video.mp4',
      ));
      expect(mp4.ok, isTrue);
      expect(mp4.url, startsWith('file://'));
      expect(mp4.url, endsWith('/video.mp4'));
      expect(mp4.kind, 'progressive');
      expect(mp4.headers, isEmpty);

      final bad = service.localStreamOf(entry(filePath: ''));
      expect(bad.ok, isFalse);
    });
  });
}
