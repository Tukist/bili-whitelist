// 播放页全屏抽屉「评论区来源」切换（v2.98.0，AC 批）widget 测试：
// 1. B 站视频：评论页签顶部有「B站评论 / Bangumi 评论」切换；默认 B站评论
//    仍渲染 CommentListView；切到 Bangumi 评论显示 BangumiCommentsView 空态
//    （无映射不发 Bangumi 请求）；切回 B站评论仍渲染 CommentListView。
// 2. 外部流：底栏无「评论」键（B 站专有入口收掉，既有断言不变），从源面板
//    「Bangumi 评论」进全屏抽屉评论页签；默认 Bangumi 来源、无 cid 时
//    「B站评论」不可选（disabled）；点它不会切回 CommentListView。
//
// 环境与既有播放页 widget 测试同款：mock 播放器通道 + 假 HTTP（B 站路径）/
// 不许 HTTP（外部流路径）。不访问真实 Bangumi 接口。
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
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/widgets/bangumi_comments_view.dart';
import 'package:bili_whitelist_app/widgets/comment_list.dart';

const String _kBvid = 'BV1BGM000001';
const int _kAid = 1001;
const Key _kDrawer = ValueKey('player-fullscreen-drawer');
const Key _kCommentsBtn = ValueKey('player-comments-button');
const Key _kSourceBtn = ValueKey('player-source-button');
const Key _kSourceSwitch = ValueKey('player-drawer-comment-source');

WhitelistVideo _biliVideo() => const WhitelistVideo(
      bvid: _kBvid,
      cid: 1001,
      title: '抽屉测试视频',
      cover: '',
      duration: 600,
      upName: '测试UP主',
      addedAt: '2026-01-01',
      pages: [
        PageInfo(cid: 1001, part: '第1集', duration: 200),
        PageInfo(cid: 1002, part: '第2集', duration: 200),
      ],
    );

Map<String, dynamic> _replyJson(int rpid, String message) => {
      'rpid': rpid,
      'oid': _kAid,
      'root': 0,
      'parent': 0,
      'count': 0,
      'like': 1,
      'ctime': 1700000000,
      'member': {
        'uname': '评论者',
        'avatar': '',
        'level_info': {'current_level': 3},
      },
      'content': {'message': message},
    };

/// B 站测试路径用到的假 HTTP 路由（与 player_fullscreen_drawer_test 同款）。
final List<String> _httpHosts = [];

Map<String, dynamic> _router(Uri uri) {
  final path = uri.path;
  if (path.endsWith('/x/frontend/finger/spi')) {
    return {
      'code': 0,
      'data': {'b_3': 'buvid3x', 'b_4': 'buvid4x'},
    };
  }
  if (path.endsWith('/x/web-interface/nav')) {
    return {
      'code': 0,
      'data': {
        'wbi_img': {
          'img_url':
              'https://i0.hdslb.com/bfs/wbi/11a8a4f1a25f41b4e05e02d6f2b4b3a3.png',
          'sub_url':
              'https://i0.hdslb.com/bfs/wbi/0e146c531c4e43e20a7cfb1a3d4f5a5b.png',
        },
      },
    };
  }
  if (path.endsWith('/x/web-interface/view')) {
    return {
      'code': 0,
      'data': {
        'bvid': _kBvid,
        'aid': _kAid,
        'cid': 1001,
        'title': '抽屉测试视频',
        'pic': '',
        'duration': 600,
        'owner': {'mid': 1001, 'name': '测试UP主', 'face': ''},
        'desc': '',
        'pubdate': 1700000000,
        'pages': [
          {'cid': 1001, 'part': '第1集', 'duration': 200},
          {'cid': 1002, 'part': '第2集', 'duration': 200},
        ],
      },
    };
  }
  if (path.endsWith('/x/v2/reply/main')) {
    return {
      'code': 0,
      'data': {
        'replies': [_replyJson(5001, '抽屉里的评论正文')],
        'top_replies': <Map<String, dynamic>>[],
        'cursor': {'next': 0, 'is_end': true, 'all_count': 1},
      },
    };
  }
  if (path.contains('playurl')) {
    return {
      'code': 0,
      'data': {
        'quality': 80,
        'wbi_img': {
          'img_url':
              'https://i0.hdslb.com/bfs/wbi/11a8a4f1a25f41b4e05e02d6f2b4b3a3.png',
          'sub_url':
              'https://i0.hdslb.com/bfs/wbi/0e146c531c4e43e20a7cfb1a3d4f5a5b.png',
        },
        'dash': {
          'video': [
            {'baseUrl': 'https://x.bilivideo.com/v.m4s'}
          ],
          'audio': [
            {'baseUrl': 'https://x.bilivideo.com/a.m4s'}
          ],
        },
      },
    };
  }
  return {'code': 0, 'data': <String, dynamic>{}};
}

class _FakeHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _FakeHttpClient();
}

class _FakeHttpClient implements HttpClient {
  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _FakeHttpRequest(url);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _FakeHttpRequest(url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpRequest implements HttpClientRequest {
  final Uri requestUri;
  final List<int> _body = [];
  _FakeHttpRequest(this.requestUri);

  @override
  HttpHeaders get headers => _FakeHttpHeaders();

  @override
  int get contentLength => _body.length;
  @override
  set contentLength(int value) {}

  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  bool persistentConnection = true;

  @override
  void add(List<int> data) => _body.addAll(data);

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    await for (final chunk in stream) {
      _body.addAll(chunk);
    }
  }

  @override
  void write(Object? obj) => _body.addAll(utf8.encode(obj.toString()));

  @override
  void writeAll(Iterable objects, [String separator = '']) {
    _body.addAll(utf8.encode(objects.join(separator)));
  }

  @override
  void writeCharCode(int charCode) => _body.add(charCode);

  @override
  void writeln([Object? obj = '']) {
    _body.addAll(utf8.encode(obj.toString()));
    _body.add(0x0A);
  }

  @override
  Future<HttpClientResponse> close() async {
    _httpHosts.add(requestUri.host);
    return _FakeHttpResponse(_router(requestUri));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpResponse implements HttpClientResponse {
  final Map<String, dynamic> body;
  _FakeHttpResponse(this.body);

  @override
  int get statusCode => 200;
  @override
  String get reasonPhrase => 'OK';
  @override
  int get contentLength => 0;
  @override
  bool get isRedirect => false;
  @override
  List<RedirectInfo> get redirects => const [];

  @override
  HttpHeaders get headers {
    final h = _FakeHttpHeaders();
    h.add('content-type', 'application/json; charset=utf-8');
    return h;
  }

  Stream<List<int>> get handle => Stream<List<int>>.fromIterable(
      [utf8.encode(jsonEncode(body))]);

  @override
  Stream<R> cast<R>() => handle.cast<R>();

  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      handle.listen(onData,
          onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, List<String>> _map = {};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) =>
      _map[name.toLowerCase()] = [value.toString()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) =>
      add(name, value);

  @override
  List<String>? operator [](String name) => _map[name.toLowerCase()];

  @override
  String? value(String name) => _map[name.toLowerCase()]?.first;

  @override
  void forEach(void Function(String name, List<String> values) action) =>
      _map.forEach(action);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 外部流测试用：一旦有 HTTP 请求就记数并抛错。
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
    throw StateError('不该发 HTTP 请求：$url');
  }

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    owner.calls++;
    throw StateError('不该发 HTTP 请求：$url');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不该碰 HttpClient（${invocation.memberName}）');
}

class _FakeManager extends DownloadManager {
  _FakeManager() {
    cached.value = const [];
  }
}

Future<void> _installPlayerChannels(WidgetTester tester) async {
  MockStreamHandlerEventSink? sink;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_dash_player'),
    (call) async {
      if (call.method == 'create') return 7;
      if (call.method == 'getPosition') return 0;
      if (call.method == 'setDataSource') {
        final map = (call.arguments as Map).cast<Object?, Object?>();
        sink?.success({
          'event': 'onPrepared',
          'textureId': map['textureId'],
          'width': 1280,
          'height': 720,
          'durationMs': 200000,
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
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockStreamHandler(const EventChannel('bili_dash_player/events'), null));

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
}

Future<void> _settle(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxFrames = 40,
}) async {
  for (var i = 0; i < maxFrames && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

// ------------------------- 外部流夹具 -------------------------

const String _kSource = '本地 Mock 源';
const String _kTitle = '测试番剧';
const String _kEpisode1 = 'http://127.0.0.1:8080/play/1';
const String _kMedia1 = 'http://127.0.0.1:8080/media/ep1.mp4';

VideoRule _rule() => parseVideoRule({
      'name': _kSource,
      'baseUrl': 'http://127.0.0.1:8080/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
      'headers': {'userAgent': 'MockUA/1.0', 'referer': 'http://127.0.0.1:8080/'},
    });

ExternalStream _extStream() => ExternalStream(
      url: _kMedia1,
      format: 'progressive',
      headers: const {
        'userAgent': 'MockUA/1.0',
        'referer': 'http://127.0.0.1:8080/',
      },
      episodes: const [
        RuleEpisodeRef(name: '第1集', url: _kEpisode1),
      ],
      episodeIndex: 0,
      sourceName: _kSource,
      title: _kTitle,
      roadName: '线路 1',
      rule: _rule(),
      episodeUrl: _kEpisode1,
      timeoutMs: 5000,
    );

void _installSniffer(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_whitelist/rule_stream'),
    (call) async {
      if (call.method == 'sniff') {
        return {'url': _kMedia1, 'kind': 'progressive'};
      }
      return null;
    },
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('bili_whitelist/rule_stream'), null));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('B 站视频：评论页签顶部可切「B站评论 / Bangumi 评论」，切回仍渲染 CommentListView',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _httpHosts.clear();
    DownloadManager.debugOverride(_FakeManager());
    final oldOverrides = HttpOverrides.current;
    HttpOverrides.global = _FakeHttpOverrides();
    addTearDown(() => HttpOverrides.global = oldOverrides);
    await _installPlayerChannels(tester);

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(home: PlayerPage(video: _biliVideo())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const ValueKey('player-seek-fullscreen')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.view.physicalSize = const Size(800, 400);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    await tester.tap(find.byKey(_kCommentsBtn));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _pumpUntil(
      tester,
      () => find.text('抽屉里的评论正文').evaluate().isNotEmpty,
    );
    expect(find.byKey(_kDrawer), findsOneWidget);
    expect(find.byKey(_kSourceSwitch), findsOneWidget,
        reason: '评论页签顶部有来源切换');
    expect(find.text('B站评论'), findsOneWidget);
    expect(find.text('Bangumi 评论'), findsOneWidget);
    expect(
      find.descendant(
          of: find.byKey(_kDrawer), matching: find.byType(CommentListView)),
      findsOneWidget,
      reason: '默认 B站评论仍是现有 CommentListView',
    );
    expect(find.byType(BangumiCommentsView), findsNothing);

    // 切到 Bangumi 评论：无映射 → 空态 + 匹配按钮；不发 Bangumi 请求
    await tester.tap(find.text('Bangumi 评论'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.byType(BangumiCommentsView).evaluate().isNotEmpty,
    );
    await _settle(tester, frames: 4);
    expect(find.byType(BangumiCommentsView), findsOneWidget);
    expect(find.byType(CommentListView), findsNothing);
    expect(find.text(kBgmNoMatchTitle), findsOneWidget);
    expect(find.text(kBgmMatchActionLabel), findsOneWidget);
    expect(_httpHosts.where((h) => h.contains('bgm.tv')), isEmpty,
        reason: '无映射不访问 Bangumi 接口');

    // 切回 B站评论：CommentListView 仍在（重新渲染）
    await tester.tap(find.text('B站评论'));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.text('抽屉里的评论正文').evaluate().isNotEmpty,
    );
    expect(find.byType(BangumiCommentsView), findsNothing);
    expect(
      find.descendant(
          of: find.byKey(_kDrawer), matching: find.byType(CommentListView)),
      findsOneWidget,
      reason: '切回 B站评论仍渲染 CommentListView',
    );
  });

  testWidgets('外部流：源面板进全屏抽屉评论页签，默认 Bangumi 且 B站评论不可选',
      (tester) async {
    // AG 批：外部流默认会自动搜 B 站标题匹配弹幕；这条用例只测评论源切换，
    // 关掉自动匹配以免触发 B 站请求（保持下方 noHttp.calls == 0 的口径）。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'danmaku:settings': jsonEncode({'autoMatchDanmaku': false}),
    });
    DownloadManager.debugOverride(_FakeManager());
    final noHttp = _NoHttp();
    final oldOverrides = HttpOverrides.current;
    HttpOverrides.global = noHttp;
    addTearDown(() => HttpOverrides.global = oldOverrides);
    await _installPlayerChannels(tester);
    _installSniffer(tester);

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(411, 914);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: PlayerPage(
        video: const WhitelistVideo(
          bvid: 'BV1EXT00001',
          cid: 1,
          title: _kTitle,
          cover: '',
          duration: 0,
          upName: '',
          addedAt: '2026-12-18',
        ),
        externalStream: _extStream(),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));

    // 外部流底栏没有 B 站评论键（既有行为不变）
    expect(find.byKey(_kCommentsBtn), findsNothing);
    expect(find.byKey(_kSourceBtn), findsOneWidget);

    // 源面板有「Bangumi 评论」入口
    await tester.tap(find.byKey(_kSourceBtn));
    await _settle(tester, frames: 6);
    expect(find.byKey(const ValueKey('player-ext-comments')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('player-ext-comments')));
    await tester.pump();
    await _pumpUntil(
      tester,
      () => find.byKey(_kDrawer).evaluate().isNotEmpty,
    );
    await _settle(tester, frames: 4);

    expect(find.byKey(_kDrawer), findsOneWidget, reason: '从源面板进全屏抽屉');
    await _pumpUntil(
      tester,
      () => find.byType(BangumiCommentsView).evaluate().isNotEmpty,
    );
    await _settle(tester, frames: 4);
    expect(find.byType(BangumiCommentsView), findsOneWidget,
        reason: '外部流默认 Bangumi 评论来源');
    expect(find.byType(CommentListView), findsNothing);
    expect(find.text(kBgmNoMatchTitle), findsOneWidget);

    // B站评论选项 disabled
    final seg = tester.widget<SegmentedButton<dynamic>>(
      find.byKey(_kSourceSwitch),
    );
    expect(seg.segments[0].enabled, isFalse, reason: '无 cid 时 B站评论不可选');
    expect(seg.segments[1].enabled, isTrue);
    expect(seg.selected.contains(seg.segments[1].value), isTrue);

    // 点 disabled 的 B站评论：不切走、不渲染 CommentListView
    await tester.tap(find.text('B站评论'), warnIfMissed: false);
    await tester.pump();
    await _settle(tester, frames: 3);
    expect(find.byType(BangumiCommentsView), findsOneWidget);
    expect(find.byType(CommentListView), findsNothing);
    expect(noHttp.calls, 0, reason: '无映射不访问 Bangumi 接口 / 不发 B 站请求');
  });
}
