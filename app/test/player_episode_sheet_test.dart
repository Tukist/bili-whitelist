// 播放页非全屏（竖屏 / 横屏置顶）「选集」底部弹层（AJ1 批：选集页右滑评论）
// widget 测试。
//
// 覆盖：
// - 「更多」→「选集」打开底部弹层：高约屏高 65%，默认停在选集页，选集项照旧；
// - 顶栏页签「评论 / 选集」可点切换；选集页右滑 → 评论页（复用评论来源切换 +
//   CommentListView）；
// - 评论页懒建：未访问评论前打开弹层不构建 CommentListView、不发评论请求；
// - 边界：选集（末页）左滑 / 评论（首页）右滑不越界、不关闭弹层；
// - 选集项点击仍切换并按原行为关闭弹层；
// - 多 P 判定不变：单 P 视频「更多」里没有「选集」入口。
//
// 环境与既有播放页 widget 测试同款：mock 播放器通道 + 假 HTTP（view/reply/playurl
// 给合法体）。一律显式 pump。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/widgets/comment_list.dart';

const String _kBvid = 'BV1SHEET0001';
const int _kAid = 1001;

const Key _kMoreBtn = ValueKey('player-more-button');
const Key _kMoreEpisodes = ValueKey('player-more-episodes');
const Key _kSheet = ValueKey('player-episode-sheet');
const Key _kSheetEpisodes = ValueKey('player-episode-sheet-episodes');
const Key _kEpisode0 = ValueKey('player-episode-sheet-episode-0');
const Key _kEpisode1 = ValueKey('player-episode-sheet-episode-1');
const Key _kTabComments = ValueKey('player-episode-sheet-tab-comments');
const Key _kTabEpisodes = ValueKey('player-episode-sheet-tab-episodes');
const Key _kClose = ValueKey('player-episode-sheet-close');
const Key _kCommentsColumn = ValueKey('player-drawer-comments-column');

/// 假 HTTP 里 `/x/v2/reply/main` 被请求的次数（验证懒建：开选集不拉评论）。
int _replyRequests = 0;

WhitelistVideo _video({List<PageInfo>? pages}) => WhitelistVideo(
      bvid: _kBvid,
      cid: 1001,
      title: '选集弹层测试视频',
      cover: '',
      duration: 600,
      upName: '测试UP主',
      addedAt: '2026-01-01',
      pages: pages ??
          const [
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
        'title': '选集弹层测试视频',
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
    _replyRequests++;
    return {
      'code': 0,
      'data': {
        'replies': [_replyJson(5001, '弹层里的评论正文')],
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
          'video': [{'baseUrl': 'https://x.bilivideo.com/v.m4s'}],
          'audio': [{'baseUrl': 'https://x.bilivideo.com/a.m4s'}],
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
  Future<HttpClientResponse> close() async =>
      _FakeHttpResponse(_router(requestUri));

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

Future<void> _installPlayerChannels(WidgetTester tester) async {
  var texId = 0;
  MockStreamHandlerEventSink? eventSink;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_dash_player'),
    (call) async {
      if (call.method == 'create') return ++texId;
      if (call.method == 'setDataSource') {
        final map = call.arguments as Map;
        eventSink?.success({
          'event': 'onPrepared',
          'textureId': map['textureId'],
          'width': 1280,
          'height': 720,
          'durationMs': 200000,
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
        eventSink = events;
      },
    ),
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockStreamHandler(const EventChannel('bili_dash_player/events'), null));
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
    (call) async => null,
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), null));
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async => null,
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, null));
}

Future<void> _pumpPlayer(WidgetTester tester, WhitelistVideo video) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  _replyRequests = 0;
  final oldOverrides = HttpOverrides.current;
  HttpOverrides.global = _FakeHttpOverrides();
  addTearDown(() => HttpOverrides.global = oldOverrides);
  await _installPlayerChannels(tester);
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(400, 800);
  addTearDown(tester.view.reset);

  await tester.pumpWidget(MaterialApp(home: PlayerPage(video: video)));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _openMore(WidgetTester tester) async {
  await tester.tap(find.byKey(_kMoreBtn));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _openEpisodeSheet(WidgetTester tester) async {
  await _openMore(tester);
  await tester.tap(find.byKey(_kMoreEpisodes));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 300));
}

/// 等 PageView 的切页动画 / 手势回弹停稳（点页签走 animateToPage 200ms、
/// 手势走 PageScrollPhysics 弹簧）。不用 pumpAndSettle：播放页有周期计时器。
Future<void> _settlePage(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 弹层内部查找（非全屏页面上还有内嵌评论区，不能全局找 CommentListView /
/// 评论文本）。
Finder _inSheet(Finder matching) =>
    find.descendant(of: find.byKey(_kSheet), matching: matching);

Future<void> _pumpUntilFound(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) break;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('非全屏选集弹层：默认选集页、评论懒建、选集页右滑到评论、页签可切',
      (tester) async {
    await _pumpPlayer(tester, _video());
    // 非全屏页面自带内嵌评论区（进页已拉一次评论）：从这里清零，只统计弹层
    // 自己有没有触发评论请求。
    _replyRequests = 0;
    await _openEpisodeSheet(tester);

    expect(find.byKey(_kSheet), findsOneWidget, reason: '更多 → 选集打开选集弹层');
    expect(tester.getSize(find.byKey(_kSheet)).height, closeTo(800 * 0.65, 1),
        reason: '弹层高度约屏高 65%');
    expect(find.byKey(_kEpisode0), findsOneWidget, reason: '默认停在选集页');
    expect(find.byKey(_kEpisode1), findsOneWidget);
    expect(_inSheet(find.text('第2集')), findsOneWidget);
    // 顶栏页签与关闭键
    expect(find.byKey(_kTabComments), findsOneWidget);
    expect(find.byKey(_kTabEpisodes), findsOneWidget);
    expect(find.byKey(_kClose), findsOneWidget);
    expect(_inSheet(find.text('评论')), findsOneWidget);
    expect(_inSheet(find.text('选集')), findsOneWidget);

    // 懒建：未访问评论前弹层内不构建评论页、不发起新的评论请求
    expect(find.byKey(_kCommentsColumn), findsNothing);
    expect(_inSheet(find.byType(CommentListView)), findsNothing);
    expect(_replyRequests, 0);

    // 选集页右滑 → 评论页（timedDrag 带手势速度，等同真手指右滑）
    await tester.timedDrag(find.byKey(_kSheetEpisodes),
        const Offset(200, 0), const Duration(milliseconds: 300));
    await tester.pump();
    await _settlePage(tester);
    await _pumpUntilFound(tester, _inSheet(find.text('弹层里的评论正文')));
    expect(find.byKey(_kSheet), findsOneWidget, reason: '右滑不关闭弹层');
    expect(find.byKey(_kCommentsColumn), findsOneWidget);
    expect(
      _inSheet(find.byType(CommentListView)),
      findsOneWidget,
      reason: '选集页右滑切到评论页',
    );
    expect(_inSheet(find.text('弹层里的评论正文')), findsOneWidget);
    expect(find.byKey(_kEpisode0), findsNothing, reason: '已滑离选集页');
    expect(_replyRequests, greaterThan(0), reason: '滑到评论页才发评论请求');

    // 评论页左滑 → 回选集页
    await tester.timedDrag(
        _inSheet(find.byType(CommentListView)),
        const Offset(-200, 0),
        const Duration(milliseconds: 300));
    await tester.pump();
    await _settlePage(tester);
    expect(find.byKey(_kEpisode0), findsOneWidget, reason: '评论页左滑回到选集');
    expect(_inSheet(find.text('弹层里的评论正文')), findsNothing);
    expect(find.byKey(_kSheet), findsOneWidget);

    // 页签可点：选集 → 评论 → 选集
    await tester.tap(find.byKey(_kTabComments));
    await tester.pump();
    await _settlePage(tester);
    await _pumpUntilFound(tester, _inSheet(find.text('弹层里的评论正文')));
    expect(find.byKey(_kCommentsColumn), findsOneWidget,
        reason: '点评论页签切到评论');
    expect(_inSheet(find.byType(CommentListView)), findsOneWidget);
    await tester.tap(find.byKey(_kTabEpisodes));
    await tester.pump();
    await _settlePage(tester);
    expect(find.byKey(_kEpisode0), findsOneWidget, reason: '点选集页签切回选集');
    expect(_inSheet(find.text('弹层里的评论正文')), findsNothing);

    // 边界不越界、不关弹层：选集（末页 1）左滑
    await tester.timedDrag(find.byKey(_kSheetEpisodes),
        const Offset(-200, 0), const Duration(milliseconds: 300));
    await tester.pump();
    await _settlePage(tester);
    expect(find.byKey(_kSheet), findsOneWidget,
        reason: '选集页左滑到边界不关闭弹层');
    expect(find.byKey(_kEpisode0), findsOneWidget,
        reason: '选集页左滑到边界仍停在选集');
    expect(_inSheet(find.text('弹层里的评论正文')), findsNothing);

    // 点页签进评论页，再在评论（首页 0）右滑到边界
    await tester.tap(find.byKey(_kTabComments));
    await tester.pump();
    await _settlePage(tester);
    await _pumpUntilFound(tester, _inSheet(find.text('弹层里的评论正文')));
    expect(_inSheet(find.byType(CommentListView)), findsOneWidget);
    await tester.timedDrag(
        _inSheet(find.byType(CommentListView)),
        const Offset(200, 0),
        const Duration(milliseconds: 300));
    await tester.pump();
    await _settlePage(tester);
    expect(find.byKey(_kSheet), findsOneWidget,
        reason: '评论页右滑到边界不关闭弹层');
    expect(_inSheet(find.byType(CommentListView)), findsOneWidget,
        reason: '评论页右滑到边界仍停在评论');

    // 关闭键关弹层（弹层自己的 PageController 随 State.dispose 释放）
    await tester.tap(find.byKey(_kClose));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(_kSheet), findsNothing, reason: '关闭键关闭弹层');
    expect(tester.takeException(), isNull);
  });

  testWidgets('选集弹层：点选集项仍切集并关闭弹层', (tester) async {
    await _pumpPlayer(tester, _video());
    await _openEpisodeSheet(tester);
    expect(find.byKey(_kSheet), findsOneWidget);

    await tester.tap(find.text('第2集'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kSheet), findsNothing, reason: '点选集项关闭弹层');
    expect(tester.takeException(), isNull);

    await _openMore(tester);
    expect(find.text('选集 2/2'), findsOneWidget,
        reason: '切集成功（选集标签跟着当前集号走）');
    expect(tester.takeException(), isNull);
  });

  testWidgets('单 P 视频：「更多」里没有选集入口（多 P 才出现）', (tester) async {
    await _pumpPlayer(
      tester,
      _video(pages: const [
        PageInfo(cid: 1001, part: '第1集', duration: 200),
      ]),
    );
    await _openMore(tester);
    expect(find.text('更多功能'), findsOneWidget, reason: '更多弹层已打开');
    expect(find.byKey(_kMoreEpisodes), findsNothing,
        reason: '单 P 视频没有选集入口');
    expect(tester.takeException(), isNull);
  });
}
