// `PlayerPage(externalStream:)` 的外部流分支（N2）。
//
// 要钉住的四条：
// 1. **起播参数**：原生 `setDataSource` 收到规则源给的 url / format / headers，
//    且**一个 B 站请求都不发**（这条路径根本不走 playurl / view / 弹幕）；
// 2. **自动连播**：`onCompleted` → 嗅探讨下一集 → 换源（不是重播同一集）；
// 3. **错误恢复**：`onError` → 重新嗅探同一集**一次**（本集预算一集一次）；
// 4. **B 站入口收掉**：底栏只有「源 · 线路」，没有弹幕 / 评论；点开面板能
//    看到集列表与「重新解析本集」，点集可切。
//
// 环境与既有 player_* 测试同款：mock 播放器通道（setDataSource 立即
// onPrepared）+ 假 HTTP（一旦发请求就失败）+ DownloadManager 内存替身 +
// mock 嗅探通道（`bili_whitelist/rule_stream`）。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/cache/download_manager.dart';
import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';

const String _kSource = '本地 Mock 源';
const String _kTitle = '测试番剧';
const String _kEpisode1 = 'http://127.0.0.1:8080/play/1';
const String _kEpisode2 = 'http://127.0.0.1:8080/play/2';
const String _kEpisode3 = 'http://127.0.0.1:8080/play/3';
const String _kMedia1 = 'http://127.0.0.1:8080/media/ep1.mp4';
const String _kMedia2 = 'http://127.0.0.1:8080/media/ep2.mp4';
const String _kMedia3 = 'http://127.0.0.1:8080/media/ep3.mp4';

const Key _kSourceButton = ValueKey('player-source-button');
const Key _kReparseItem = ValueKey('player-ext-reparse');
const Key _kEpisode3Item = ValueKey('player-ext-episode-2');

WhitelistVideo _video() => const WhitelistVideo(
      bvid: 'BV1EXT00001',
      cid: 1,
      title: _kTitle,
      cover: '',
      duration: 0,
      upName: '',
      addedAt: '2026-12-14',
    );

VideoRule _rule() => parseVideoRule({
      'name': _kSource,
      'baseUrl': 'http://127.0.0.1:8080/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
      'headers': {'userAgent': 'MockUA/1.0', 'referer': 'http://127.0.0.1:8080/'},
    });

ExternalStream _stream({int index = 0}) => ExternalStream(
      url: index == 0
          ? _kMedia1
          : (index == 1 ? _kMedia2 : _kMedia3),
      format: 'progressive',
      headers: const {
        'userAgent': 'MockUA/1.0',
        'referer': 'http://127.0.0.1:8080/',
      },
      episodes: const [
        RuleEpisodeRef(name: '第1集', url: _kEpisode1),
        RuleEpisodeRef(name: '第2集', url: _kEpisode2),
        RuleEpisodeRef(name: '第3集', url: _kEpisode3),
      ],
      episodeIndex: index,
      sourceName: _kSource,
      title: _kTitle,
      roadName: '线路 1',
      rule: _rule(),
      episodeUrl: index == 0
          ? _kEpisode1
          : (index == 1 ? _kEpisode2 : _kEpisode3),
      timeoutMs: 5000,
    );

/// 播放器通道收到的 setDataSource 参数。
class _PlayerRec {
  final List<Map<Object?, Object?>> dataSources = [];

  Map<Object?, Object?>? get last =>
      dataSources.isEmpty ? null : dataSources.last;
}

/// 嗅探通道记录（episodeUrl → 次数）。
class _SniffRec {
  final List<String> urls = [];
  final Map<String, String> media = {
    _kEpisode1: _kMedia1,
    _kEpisode2: _kMedia2,
    _kEpisode3: _kMedia3,
  };

  /// 置真 → 嗅探一律 NOT_FOUND（模拟源改版 / 地址彻底取不到）。
  bool failing = false;
  int get calls => urls.length;
}

/// 一旦有 HTTP 请求就记数（外部流不该发任何 B 站请求）。
class _NoHttp extends HttpOverrides {
  int calls = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _NoHttpClient(this);
}

class _NoHttpClient implements HttpClient {
  _NoHttpClient(this.owner);

  final _NoHttp owner;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    owner.calls++;
    throw StateError('外部流分支不该发 HTTP 请求：$url');
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    owner.calls++;
    throw StateError('外部流分支不该发 HTTP 请求：$url');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('外部流分支不该碰 HttpClient（${invocation.memberName}）');
}

/// 假 API：把「非外部流」用例会碰到的几条 B 站接口全部拦在本地
/// （弹幕 / view 元数据 / 稍后再看 / 关注关系），否则 widget 测试会真的
/// 去连网，留下 10s 的 dio 超时定时器把用例挂死。
class _FakeApi extends BiliApi {
  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async => const [];

  @override
  Future<Map<String, dynamic>> fetchVideoMeta(String bvid) async => {
        'bvid': bvid,
        'aid': 1,
        'cid': 1,
        'title': _kTitle,
        'pic': '',
        'duration': 0,
        'owner': {'mid': 1, 'name': '', 'face': ''},
        'desc': '',
        'pubdate': 0,
        'pages': <Map<String, dynamic>>[],
      };

  @override
  Future<Map<String, dynamic>> fetchToViewList() async => {
        'count': 0,
        'list': <Map<String, dynamic>>[],
      };

  @override
  Future<VideoRelation?> fetchVideoRelation(String bvid) async => null;
}

class _FakeManager extends DownloadManager {
  _FakeManager() {
    cached.value = const [];
  }
}

void _installPlayer(WidgetTester tester, _PlayerRec rec) {
  MockStreamHandlerEventSink? sink;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_dash_player'),
    (call) async {
      switch (call.method) {
        case 'create':
          return 7;
        case 'getPosition':
          return 0;
        case 'setDataSource':
          final map = (call.arguments as Map).cast<Object?, Object?>();
          rec.dataSources.add(map);
          sink?.success({
            'event': 'onPrepared',
            'textureId': map['textureId'],
            'width': 1280,
            'height': 720,
            'durationMs': 3000,
            'playWhenReady': true,
          });
        default:
          break;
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
        _lastSink = events;
      },
    ),
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('bili_dash_player/events'), null));
}

MockStreamHandlerEventSink? _lastSink;

/// 推一条原生事件（onCompleted / onError / onUrlExpired）。
void _emit(String event, {int code = -1, String message = 'mock'}) {
  _lastSink?.success({
    'event': event,
    'textureId': 7,
    'code': code,
    'message': message,
  });
}

void _installSniffer(WidgetTester tester, _SniffRec rec) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_whitelist/rule_stream'),
    (call) async {
      if (call.method == 'sniff') {
        final args = (call.arguments as Map).cast<Object?, Object?>();
        final url = args['url'] as String? ?? '';
        rec.urls.add(url);
        final media = rec.failing ? null : rec.media[url];
        if (media == null) throw PlatformException(code: 'NOT_FOUND');
        return {'url': media, 'kind': 'progressive'};
      }
      return null;
    },
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('bili_whitelist/rule_stream'), null));
}

void _installBaseChannels(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, null));

  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      null));
}

Future<void> _pump(WidgetTester tester, PlayerPage page) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(411, 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: page));
  // _downloads.init() / PlaybackProgress.load() 各带 500ms 超时兜底
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _lastSink = null;
  });

  Future<(WidgetTester, _PlayerRec, _SniffRec, _NoHttp)> mount(
    WidgetTester tester, {
    int index = 0,
  }) async {
    final rec = _PlayerRec();
    final sniff = _SniffRec();
    final http = _NoHttp();
    HttpOverrides.global = http;
    addTearDown(() => HttpOverrides.global = null);
    DownloadManager.debugOverride(_FakeManager());
    _installPlayer(tester, rec);
    _installSniffer(tester, sniff);
    _installBaseChannels(tester);
    await _pump(
      tester,
      PlayerPage(video: _video(), externalStream: _stream(index: index)),
    );
    return (tester, rec, sniff, http);
  }

  group('既有路径零变化', () {
    testWidgets('不传 externalStream 时底栏仍是 5 格（弹幕 / 评论都在）',
        (tester) async {
      final rec = _PlayerRec();
      final sniff = _SniffRec();
      DownloadManager.debugOverride(_FakeManager());
      _installPlayer(tester, rec);
      _installSniffer(tester, sniff);
      _installBaseChannels(tester);
      // 没有 externalStream：用本地媒体分支进页（不碰网络，底栏与网络播放
      // 那条路径同构：弹幕 / 评论 / 清晰度都在）
      await tester.pumpWidget(MaterialApp(
        home: PlayerPage(
          video: _video(),
          api: _FakeApi(),
          localMedia: const LocalMedia(videoUri: 'file:///tmp/x.mp4'),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('player-danmaku-button')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('player-comments-button')),
          findsOneWidget);
      expect(find.byKey(_kSourceButton), findsNothing);
      expect(sniff.calls, 0);
      expect(tester.takeException(), isNull);
    });
  });

  group('起播', () {
    testWidgets('setDataSource 收到 url / format / headers，且不发任何 B 站请求',
        (tester) async {
      final (_, rec, _, http) = await mount(tester);

      expect(rec.dataSources, hasLength(1));
      final args = rec.last!;
      expect(args['videoUrl'], _kMedia1, reason: '播的是规则源给的地址');
      expect(args['format'], 'progressive', reason: '单文件 mp4 → progressive');
      expect((args['headers'] as Map)['userAgent'], 'MockUA/1.0');
      expect((args['headers'] as Map)['referer'], 'http://127.0.0.1:8080/');
      expect(http.calls, 0, reason: '外部流整段跳过 B 站取流 / view / 弹幕');
      expect(find.text('源 · 线路'), findsOneWidget);
    });

    testWidgets('B 站专有入口直接隐藏：弹幕 / 评论 / 清晰度都不在底栏',
        (tester) async {
      await mount(tester);
      expect(find.byKey(const ValueKey('player-danmaku-button')), findsNothing);
      expect(find.byKey(const ValueKey('player-comments-button')), findsNothing);
      expect(find.byKey(const ValueKey('player-quality-button')), findsNothing);
      expect(find.byKey(_kSourceButton), findsOneWidget);
      // 内嵌评论区（按 bvid 拉）也被集列表替代
      expect(find.byKey(const ValueKey('player-comments')), findsNothing);
      expect(find.byKey(const ValueKey('player-external-episodes')),
          findsOneWidget);
    });
  });

  group('自动连播与错误恢复', () {
    testWidgets('播完 → 嗅探第 2 集并换源', (tester) async {
      final (_, rec, sniff, _) = await mount(tester);
      expect(sniff.urls, isEmpty, reason: '起播用的是详情页已经拿到的地址');

      _emit('onCompleted');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode2], reason: '只嗅探下一集');
      expect(rec.dataSources, hasLength(2));
      expect(rec.last!['videoUrl'], _kMedia2);
    });

    testWidgets('最后一集播完不自动换源（停在已播完）', (tester) async {
      final (_, rec, sniff, _) = await mount(tester, index: 2);
      _emit('onCompleted');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(sniff.urls, isEmpty);
      expect(rec.dataSources, hasLength(1));
    });

    testWidgets('onError → 重新嗅探同一集；重解析也失败就落错误态', (tester) async {
      final (_, rec, sniff, _) = await mount(tester);

      _emit('onError', code: 4003, message: '解码失败');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode1], reason: '重解析的是当前这一集');
      expect(rec.dataSources, hasLength(2));
      expect(rec.last!['videoUrl'], _kMedia1);

      // 再报错且嗅探这次彻底失败（源改版）→ 错误态，不再无限重试
      sniff.failing = true;
      rec.dataSources.clear();
      _emit('onError', code: 4003, message: '解码失败');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode1, _kEpisode1]);
      expect(rec.dataSources, isEmpty, reason: '拿不到流就不该再 setDataSource');
      expect(find.textContaining('重新解析也没拿到'), findsWidgets);
    });

    testWidgets('onUrlExpired 同样走重解析', (tester) async {
      final (_, rec, sniff, _) = await mount(tester);
      _emit('onUrlExpired');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode1]);
      expect(rec.last!['videoUrl'], _kMedia1);
    });
  });

  group('源 · 线路面板', () {
    testWidgets('面板列出集与「重新解析本集」，点第 3 集切过去', (tester) async {
      final (_, rec, sniff, _) = await mount(tester);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('$_kSource · 线路 1'), findsOneWidget);
      expect(find.textContaining('共 3 集'), findsOneWidget);
      expect(find.byKey(_kReparseItem), findsOneWidget);

      await tester.tap(find.byKey(_kEpisode3Item));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode3]);
      expect(rec.last!['videoUrl'], _kMedia3);
      // 信息条跟着集号走
      expect(find.textContaining('第 3/3 集'), findsOneWidget);
    });

    testWidgets('「重新解析本集」发一次嗅探并续播', (tester) async {
      final (_, rec, sniff, _) = await mount(tester);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_kReparseItem));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode1]);
      expect(rec.dataSources, hasLength(2));
    });
  });

}
