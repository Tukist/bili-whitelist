// 评论区「刷新失败保留旧数据 + 顶部可重试 banner」（Q 批）widget 测试。
//
// 覆盖：
// - 已有 3 条评论 → 刷新失败（切排序触发 reset 重载）→ 3 条仍在 + 顶部
//   banner（「刷新失败，已保留当前内容」+「重试」），不落整块 AppErrorView；
// - 点 banner 的「重试」再次失败 → banner 仍在、旧数据仍在；
// - 点「重试」成功 → banner 消失、列表按服务端新结果替换；
// - 首次加载（没有数据）失败 → 仍是整块 AppErrorView + 重试（行为不变）。
//
// 全部走 mock HttpClientAdapter（不触网）。
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/config.dart';
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/theme/motion_control.dart';
import 'package:bili_whitelist_app/widgets/app_block.dart';
import 'package:bili_whitelist_app/widgets/app_state_view.dart';
import 'package:bili_whitelist_app/widgets/comment_list.dart';

const String _kSpiPath = '/x/frontend/finger/spi';
const String _kMainPath = '/x/v2/reply/main';
const int kAid = 3003;

WhitelistVideo _video() => const WhitelistVideo(
      bvid: 'BV1REFRESH01',
      cid: 3003,
      title: '刷新失败测试视频',
      cover: '',
      duration: 120,
      upName: 'up',
      addedAt: '2026-01-01',
    );

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.handlers);

  final Map<String, Map<String, dynamic> Function(RequestOptions)> handlers;
  final List<RequestOptions> requests = [];

  List<RequestOptions> forPath(String path) =>
      requests.where((r) => r.path == path).toList();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final h = handlers[options.path];
    if (h == null) {
      return ResponseBody.fromString(
        jsonEncode({'code': -1, 'message': 'no handler: ${options.path}'}),
        404,
        headers: {
          'content-type': ['application/json'],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode(h(options)),
      200,
      headers: {
        'content-type': ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _spiBody() => {
      'code': 0,
      'data': {'b_3': 'buvid3test', 'b_4': 'buvid4test'},
    };

Map<String, dynamic> _replyJson(int rpid, String message) => {
      'rpid': rpid,
      'oid': kAid,
      'root': 0,
      'parent': 0,
      'count': 0,
      'like': 1,
      'ctime': 1700000000,
      'member': {
        'uname': '用户$rpid',
        'avatar': '',
        'level_info': {'current_level': 3},
      },
      'content': {'message': message},
    };

Map<String, dynamic> _mainBody(List<String> messages) => {
      'code': 0,
      'data': {
        'replies': [
          for (var i = 0; i < messages.length; i++)
            _replyJson(5001 + i, messages[i]),
        ],
        'top_replies': <Map<String, dynamic>>[],
        'cursor': {'next': 0, 'is_end': true, 'all_count': messages.length},
      },
    };

BiliApi _api(HttpClientAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: kBiliApi, headers: biliHeaders()));
  dio.httpClientAdapter = adapter;
  return BiliApi(dio: dio);
}

void _mockSecureStorage() {
  const channel = 'plugins.it_nomads.com/flutter_secure_storage';
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(channel), (call) async {
    return null;
  });
}

/// 推进到首屏评论渲染出来（加载态转圈会挂死 pumpAndSettle）。
Future<void> _pumpUntilListed(WidgetTester tester, {int steps = 40}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(AppBlock).evaluate().isNotEmpty) return;
  }
}

Future<void> _pumpUntilError(WidgetTester tester, {int steps = 40}) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(AppErrorView).evaluate().isNotEmpty) return;
  }
}

void main() {
  setUp(() {
    MotionControl.enabled = false;
    _mockSecureStorage();
  });

  tearDown(MotionControl.reset);

  testWidgets('已有 3 条评论 → 刷新失败：3 条仍在 + banner；重试成功 banner 消失',
      (tester) async {
    var fail = false;
    final adapter = _RecordingAdapter({
      _kSpiPath: (_) => _spiBody(),
      _kMainPath: (_) => fail
          ? {'code': -412, 'message': '请求被风控拦截'}
          : _mainBody(['第一条评论', '第二条评论', '第三条评论']),
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CommentListView(
          video: _video(),
          initialAid: kAid,
          showCountHeader: true,
          enableSortSwipe: true,
          api: _api(adapter),
        ),
      ),
    ));
    await _pumpUntilListed(tester);

    expect(find.text('第一条评论'), findsOneWidget);
    expect(find.text('第二条评论'), findsOneWidget);
    expect(find.text('第三条评论'), findsOneWidget);
    expect(find.byKey(kCommentRefreshBannerKey), findsNothing);

    // 切排序触发一次 reset 刷新（真实刷新入口），并让它失败
    fail = true;
    await tester.tap(find.byKey(kCommentSortNewestKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('第一条评论'), findsOneWidget, reason: '失败不清空已有列表');
    expect(find.text('第二条评论'), findsOneWidget);
    expect(find.text('第三条评论'), findsOneWidget);
    expect(find.byKey(kCommentRefreshBannerKey), findsOneWidget);
    expect(find.text('刷新失败，已保留当前内容'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.byType(AppErrorView), findsNothing, reason: '整块错误态不该出现');

    // 再点重试仍然失败 → banner 仍在、数据仍在
    await tester.tap(find.byKey(kCommentRefreshRetryKey));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(kCommentRefreshBannerKey), findsOneWidget,
        reason: '再次失败 banner 仍在');
    expect(find.text('第一条评论'), findsOneWidget);

    // 重试成功 → banner 消失，列表换成服务端最新结果
    fail = false;
    await tester.tap(find.byKey(kCommentRefreshRetryKey));
    await tester.pump();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byKey(kCommentRefreshBannerKey).evaluate().isEmpty &&
          find.text('第一条评论').evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(kCommentRefreshBannerKey), findsNothing,
        reason: '重试成功 banner 消失');
    expect(find.text('第一条评论'), findsOneWidget);
    expect(find.text('第二条评论'), findsOneWidget);
    expect(find.text('第三条评论'), findsOneWidget);
  });

  testWidgets('首次加载失败（没有数据）：仍是整块 AppErrorView + 重试',
      (tester) async {
    final adapter = _RecordingAdapter({
      _kSpiPath: (_) => _spiBody(),
      _kMainPath: (_) => {'code': -412, 'message': '请求被风控拦截'},
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CommentListView(
          video: _video(),
          initialAid: kAid,
          showCountHeader: true,
          enableSortSwipe: true,
          api: _api(adapter),
        ),
      ),
    ));
    await _pumpUntilError(tester);

    expect(find.byType(AppErrorView), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.byKey(kCommentRefreshBannerKey), findsNothing,
        reason: '首屏失败没有旧数据，不显示保留内容 banner');
  });
}
