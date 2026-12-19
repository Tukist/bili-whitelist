// 播放页「全屏右侧抽屉（选集 / 评论）」（Q 批）widget 测试。
//
// 覆盖：
// - 全屏点「评论」→ 打开右侧抽屉并显示评论区（复用 CommentListView）；
// - 抽屉尺寸：宽 = min(0.9w, clamp(w/3, 320, 420))、贴右、占满高；
// - 点左侧遮罩（视频区）关闭抽屉；
// - 全屏「更多」→「选集」→ 打开同一抽屉并切到选集页签；
// 抽屉页签切换（选集 ↔ 评论）与左右滑动切页签（PageView，页序 [评论, 选集]：
// 选集页右滑 → 评论、评论页左滑 → 选集）——含边界不越界、
// 抽屉外滑动不切页签、评论页懒建保持；
// - 抽屉打开期间播放未暂停（假 player 记录的 pause 调用为空）；
// - 系统返回键：先关抽屉（仍留在全屏），再按一次才退全屏；
// - 非全屏布局不变（退出全屏后内嵌评论区仍在，且没有抽屉）。
//
// 环境与既有播放页 widget 测试同款：mock 播放器通道（setDataSource →
// onPrepared）+ 假 HTTP（view/reply/playurl 给合法体）。一律显式 pump。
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

const String _kBvid = 'BV1DRAWER0001';
const int _kAid = 1001;

const Key _kDrawer = ValueKey('player-fullscreen-drawer');
const Key _kTabEpisodes = ValueKey('player-drawer-tab-episodes');
const Key _kTabComments = ValueKey('player-drawer-tab-comments');
const Key _kEpisode0 = ValueKey('player-drawer-episode-0');
const Key _kEpisode1 = ValueKey('player-drawer-episode-1');
const Key _kMoreBtn = ValueKey('player-more-button');
const Key _kMoreEpisodes = ValueKey('player-more-episodes');
const Key _kCommentsBtn = ValueKey('player-comments-button');

/// 假 HTTP 里 `/x/v2/reply/main` 被请求的次数（验证懒建：开选集不拉评论）。
int _replyRequests = 0;

WhitelistVideo _video() => const WhitelistVideo(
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
    _replyRequests++;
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

/// 等抽屉 PageView 的切页动画/手势回弹彻底停稳（点标签走 animateToPage 200ms、
/// 手势走 PageScrollPhysics 弹簧）。不用 pumpAndSettle：播放页有周期计时器。
Future<void> _settleDrawerPage(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('全屏右侧抽屉：评论/选集页签、遮罩关闭、返回键先关抽屉、播放不暂停',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    _replyRequests = 0;
    final oldOverrides = HttpOverrides.current;
    HttpOverrides.global = _FakeHttpOverrides();
    addTearDown(() => HttpOverrides.global = oldOverrides);

    // 播放器通道：记录所有方法调用（含 pause），setDataSource 触发 onPrepared。
    final playerCalls = <String>[];
    var texId = 0;
    MockStreamHandlerEventSink? eventSink;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('bili_dash_player'),
      (call) async {
        if (call.method == 'create') return ++texId;
        playerCalls.add(call.method);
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
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockStreamHandler(
        const EventChannel('bili_dash_player/events'), null));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async => null,
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        null));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => null,
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(home: PlayerPage(video: _video())));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 300));

    // ① 进全屏 → 横屏 800×400；全屏初始无抽屉、无内嵌评论区
    await tester.tap(find.byKey(const ValueKey('player-seek-fullscreen')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    tester.view.physicalSize = const Size(800, 400);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byKey(_kDrawer), findsNothing);
    expect(find.byKey(const ValueKey('player-comments')), findsNothing);

    // ② 点「评论」→ 右侧抽屉打开，里面是 CommentListView + 评论内容
    await tester.tap(find.byKey(_kCommentsBtn));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('抽屉里的评论正文').evaluate().isNotEmpty) break;
    }
    expect(find.byKey(_kDrawer), findsOneWidget, reason: '评论按钮打开右侧抽屉');
    final drawerRect = tester.getRect(find.byKey(_kDrawer));
    // 800×400 横屏：w/3=266.7 → clamp 320；0.9w=720 → 取 320
    expect(drawerRect.width, closeTo(320, 0.5), reason: '抽屉宽 min(0.9w, clamp(w/3,320,420))');
    expect(drawerRect.right, closeTo(800, 0.5), reason: '贴右侧');
    expect(drawerRect.top, closeTo(0, 0.5));
    expect(drawerRect.bottom, closeTo(400, 0.5));
    expect(
      find.descendant(
          of: find.byKey(_kDrawer), matching: find.byType(CommentListView)),
      findsOneWidget,
      reason: '抽屉内复用 CommentListView',
    );
    expect(find.text('抽屉里的评论正文'), findsOneWidget);
    expect(playerCalls.contains('pause'), isFalse,
        reason: '抽屉打开期间视频继续播放，不暂停');

    // ③ 点左侧遮罩（视频区）→ 抽屉关闭
    await tester.tapAt(const Offset(20, 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kDrawer), findsNothing, reason: '点遮罩关闭抽屉');
    expect(playerCalls.contains('pause'), isFalse);

    // ④ 全屏「更多」→「选集」→ 同一抽屉打开并停在选集页签
    await tester.tap(find.byKey(_kMoreBtn));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kMoreEpisodes), findsOneWidget);
    await tester.tap(find.byKey(_kMoreEpisodes));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kDrawer), findsOneWidget, reason: '选集走同一个抽屉');
    expect(find.byKey(_kEpisode0), findsOneWidget);
    expect(find.byKey(_kEpisode1), findsOneWidget);
    expect(find.text('抽屉里的评论正文'), findsNothing,
        reason: '当前在选集页签（评论内容 offstage）');

    // ⑤ 抽屉顶栏页签切换：选集 → 评论 → 选集
    await tester.tap(find.byKey(_kTabComments));
    await tester.pump();
    // 点标签走 PageView.animateToPage（200ms）：推进到停稳再断言
    await _settleDrawerPage(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('抽屉里的评论正文').evaluate().isNotEmpty) break;
    }
    expect(find.text('抽屉里的评论正文'), findsOneWidget, reason: '切到评论页签');
    expect(find.byKey(_kEpisode0), findsNothing);
    await tester.tap(find.byKey(_kTabEpisodes));
    await tester.pump();
    // 同上：等 animateToPage 完成后选集页才挂回树
    await _settleDrawerPage(tester);
    expect(find.byKey(_kEpisode0), findsOneWidget, reason: '切回选集页签');
    expect(playerCalls.contains('pause'), isFalse,
        reason: '切换页签期间播放未暂停');

    // ⑤b 抽屉内容区左右滑切页签（页序 [评论, 选集]）：选集列表上右滑 → 评论，
    // 评论页左滑 → 选集
    final episodesList = find.byKey(const ValueKey('player-drawer-episodes'));
    expect(episodesList, findsOneWidget);
    await tester.drag(episodesList, const Offset(220, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('抽屉里的评论正文').evaluate().isNotEmpty) break;
    }
    expect(find.byKey(_kDrawer), findsOneWidget);
    expect(
      find.descendant(
          of: find.byKey(_kDrawer), matching: find.byType(CommentListView)),
      findsOneWidget,
      reason: '抽屉内容区选集页右滑切到评论页签',
    );
    expect(find.text('抽屉里的评论正文'), findsOneWidget);
    expect(find.byKey(_kEpisode0), findsNothing, reason: '已滑离选集页');

    // 评论页内左滑 → 回到选集
    await tester.drag(find.byType(CommentListView), const Offset(-220, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byKey(_kEpisode0), findsOneWidget, reason: '评论页左滑回到选集');
    expect(find.text('抽屉里的评论正文'), findsNothing,
        reason: '已滑离评论页');
    expect(find.byKey(_kDrawer), findsOneWidget);

    // ⑤c 边界不越界、不关抽屉：选集（末页 1）左滑 / 评论（首页 0）右滑
    await tester.dragFrom(const Offset(760, 240), const Offset(-220, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byKey(_kDrawer), findsOneWidget,
        reason: '选集页左滑到边界不关闭抽屉');
    expect(find.byKey(_kEpisode0), findsOneWidget,
        reason: '选集页左滑到边界仍停在选集');
    expect(find.text('抽屉里的评论正文'), findsNothing);

    // 选集页右滑到评论页，再在评论页（首页边界）继续右滑 → 仍停在评论、抽屉不关
    await tester.drag(episodesList, const Offset(220, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byType(CommentListView), findsOneWidget);
    await tester.dragFrom(const Offset(520, 240), const Offset(220, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byKey(_kDrawer), findsOneWidget,
        reason: '评论页右滑到边界不关闭抽屉');
    expect(find.byType(CommentListView), findsOneWidget,
        reason: '评论页右滑到边界仍停在评论');
    expect(find.text('已切到「最新」'), findsNothing,
        reason: '抽屉 PageView 接管横滑，边界右滑不会误触评论排序切换');

    // ⑤d 抽屉外（左侧遮罩 / 视频区）横滑不切页签、也不关抽屉
    await tester.dragFrom(const Offset(180, 200), const Offset(-140, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byKey(_kDrawer), findsOneWidget,
        reason: '抽屉外横滑不关闭抽屉');
    expect(find.byType(CommentListView), findsOneWidget,
        reason: '抽屉外左滑不把评论页切走');
    // 切到选集页（1），再从抽屉外右滑（危险方向：页内右滑会回到评论）
    await tester.tap(find.byKey(_kTabEpisodes));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byKey(_kEpisode0), findsOneWidget, reason: '切回选集页');
    await tester.dragFrom(const Offset(80, 200), const Offset(140, 0));
    await tester.pump();
    await _settleDrawerPage(tester);
    expect(find.byKey(_kEpisode0), findsOneWidget,
        reason: '抽屉外右滑不切页签');
    expect(find.byKey(_kDrawer), findsOneWidget,
        reason: '抽屉外右滑不关闭抽屉');

    // ⑤e 懒建保持：关闭抽屉后从「更多 → 选集」重开，评论未访问 →
    // 不构建 CommentListView、不发评论请求
    await tester.tapAt(const Offset(20, 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kDrawer), findsNothing, reason: '点遮罩关闭抽屉');
    _replyRequests = 0;
    await tester.tap(find.byKey(_kMoreBtn));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(_kMoreEpisodes));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kDrawer), findsOneWidget);
    expect(find.byKey(_kEpisode0), findsOneWidget);
    expect(
      find.descendant(
          of: find.byKey(_kDrawer), matching: find.byType(CommentListView)),
      findsNothing,
      reason: '未访问评论页签时打开选集不构建 CommentListView（懒建）',
    );
    expect(_replyRequests, 0, reason: '打开选集不拉评论请求');
    expect(find.text('抽屉里的评论正文'), findsNothing);
    expect(playerCalls.contains('pause'), isFalse);

    // ⑥ 返回键：先关抽屉（仍留在全屏），再按一次才退全屏
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(_kDrawer), findsNothing, reason: '返回键先关抽屉');
    expect(find.byType(PlayerPage), findsOneWidget, reason: '不离开播放页');
    expect(find.byKey(const ValueKey('player-comments')), findsNothing,
        reason: '仍在全屏（未退回置顶+评论）');
    expect(playerCalls.contains('pause'), isFalse);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(PlayerPage), findsOneWidget, reason: '第二次返回退全屏不离开页面');
    expect(find.byKey(const ValueKey('player-comments')), findsOneWidget,
        reason: '退出全屏回到置顶+评论区');
    expect(find.byKey(_kDrawer), findsNothing, reason: '非全屏没有抽屉');
  });
}
