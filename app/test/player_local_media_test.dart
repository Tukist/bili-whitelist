// `PlayerPage(localMedia:)` 的本地媒体分支（v2.80.0）。
//
// 要验的三件事：
// 1. **音视频双轨**：原生 `setDataSource` 收到的是传进来的那两条 URI（不是
//    网络流，也不是 App 内离线缓存的文件路径）；
// 2. **不取流**：整个起播过程只设源一次、没有 http(s) 地址（`playurl` 一次都
//    没打，离线也能播）；
// 3. **本地弹幕预塞进缓存**：`danmaku.xml` 解析出来的弹幕使 `_loadDanmaku()`
//    命中缓存 → 不调用 `fetch_danmaku`；不塞（null / 空）时保持原来的在线回落。
//
// 环境约束与既有 player_* 测试同款：播放器通道 + EventChannel 手工 mock
// （setDataSource 立即回 onPrepared）、DownloadManager 用内存替身。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/cache/download_manager.dart';
import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';

const int _kCid = 164041745;
const String _kVideoUri = 'content://com.android.externalstorage.documents/'
    'tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F'
    '96093419%2Fc_164041745%2F80%2Fvideo.m4s';
const String _kAudioUri = 'content://com.android.externalstorage.documents/'
    'tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F'
    '96093419%2Fc_164041745%2F80%2Faudio.m4s';

WhitelistVideo _video() => WhitelistVideo(
      bvid: 'BV1cE411V7G1',
      cid: _kCid,
      title: '本地缓存测试视频',
      cover: '',
      duration: 84,
      upName: '女装王者',
      addedAt: '2026-12-03',
      // 单元素 pages：cid 钉死（本地缓存页就是这么构造的）
      pages: const [PageInfo(cid: _kCid, part: '第一集', duration: 84)],
    );

class _FakeManager extends DownloadManager {
  _FakeManager() {
    cached.value = const [];
  }
}

/// 只关心「弹幕接口有没有被调用」的假 API。
class _FakeApi extends BiliApi {
  final List<int> danmakuCids = [];

  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async {
    danmakuCids.add(cid);
    return const [];
  }
}

class _PlayerRec {
  final List<Map<Object?, Object?>> dataSources = [];
  Map<Object?, Object?>? get last =>
      dataSources.isEmpty ? null : dataSources.last;
}

void _mockPlayerChannel(WidgetTester tester, _PlayerRec rec) {
  const textureId = 21;
  MockStreamHandlerEventSink? sink;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_dash_player'),
    (call) async {
      switch (call.method) {
        case 'create':
          return textureId;
        case 'getPosition':
          return 0;
        case 'setDataSource':
          final map = call.arguments as Map;
          rec.dataSources.add(map.cast<Object?, Object?>());
          sink?.success({
            'event': 'onPrepared',
            'textureId': map['textureId'],
            'width': 1920,
            'height': 1080,
            'durationMs': 84000,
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
        sink = events; // 块体：箭头会把 sink 当返回值，编码时抛 Invalid argument
      },
    ),
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('bili_dash_player/events'), null));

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

Future<void> _pumpPlayer(
  WidgetTester tester,
  PlayerPage page,
) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(411, 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: page));
  // _init 里 _downloads.init() / PlaybackProgress.load() 各带 500ms 超时兜底，
  // FakeAsync 下必须把时间推过去才会走到 setDataSource
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 300));
}

/// 弹幕设置：开（这样 `_loadDanmakuSettings` 之后会触发 `_loadDanmaku`）。
void _enableDanmaku() {
  SharedPreferences.setMockInitialValues({
    'danmaku:settings': jsonEncode({'enabled': true}),
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DownloadManager.debugOverride(_FakeManager());
    addTearDown(DownloadManager.debugReset);
  });

  testWidgets('音视频双轨：setDataSource 收到两条 content URI，且只设源一次',
      (tester) async {
    final rec = _PlayerRec();
    _mockPlayerChannel(tester, rec);
    final api = _FakeApi();

    await _pumpPlayer(
      tester,
      PlayerPage(
        video: _video(),
        initialPageIndex: 0,
        api: api,
        localMedia: const LocalMedia(
          videoUri: _kVideoUri,
          audioUri: _kAudioUri,
        ),
      ),
    );

    expect(rec.dataSources, hasLength(1), reason: '本地媒体不该触发第二次设源');
    expect(rec.last!['videoUrl'], _kVideoUri);
    expect(rec.last!['audioUrl'], _kAudioUri);
    expect(rec.last!['positionMs'], 0);
    expect(rec.last!['title'], '本地缓存测试视频');
    // 没有 http(s) 地址 = 没有走网络取流
    expect(rec.last!['videoUrl'].toString(), startsWith('content:'));
    expect(rec.last!['audioUrl'].toString(), startsWith('content:'));
  });

  testWidgets('没有 audioUri（老缓存）：退化成单流，audioUrl 是空串',
      (tester) async {
    final rec = _PlayerRec();
    _mockPlayerChannel(tester, rec);

    await _pumpPlayer(
      tester,
      PlayerPage(
        video: _video(),
        initialPageIndex: 0,
        api: _FakeApi(),
        localMedia: const LocalMedia(videoUri: _kVideoUri),
      ),
    );

    expect(rec.last!['videoUrl'], _kVideoUri);
    expect(rec.last!['audioUrl'], '', reason: '空 = 原生只建一条视频源');
  });

  testWidgets('本地弹幕被预塞进缓存：不调用在线弹幕接口，也不提示「暂无弹幕」',
      (tester) async {
    _enableDanmaku(); // 开关开 + 热度曲线默认开 → 进页就会 _loadDanmaku()
    final rec = _PlayerRec();
    _mockPlayerChannel(tester, rec);
    final api = _FakeApi();
    final danmaku = parseDanmakuXml(
      '<i><d p="1.5,1,25,16777215">本地弹幕一</d>'
      '<d p="3.5,5,25,16711680">本地弹幕二</d></i>',
    );

    await _pumpPlayer(
      tester,
      PlayerPage(
        video: _video(),
        initialPageIndex: 0,
        api: api,
        localMedia: LocalMedia(
          videoUri: _kVideoUri,
          audioUri: _kAudioUri,
          danmaku: danmaku,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(danmaku, hasLength(2), reason: '夹具本身先要有弹幕');
    expect(api.danmakuCids, isEmpty,
        reason: '预塞了缓存 → _loadDanmaku 命中，一个网络请求都不发');
    expect(find.text('该视频暂无弹幕'), findsNothing,
        reason: '本地有弹幕，不该报「暂无弹幕」');
  });

  testWidgets('本地没有弹幕（null）→ 保持在线回落：调一次弹幕接口，空则提示一次',
      (tester) async {
    _enableDanmaku();
    final rec = _PlayerRec();
    _mockPlayerChannel(tester, rec);
    final api = _FakeApi();

    await _pumpPlayer(
      tester,
      PlayerPage(
        video: _video(),
        initialPageIndex: 0,
        api: api,
        localMedia: const LocalMedia(videoUri: _kVideoUri),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(api.danmakuCids, [_kCid], reason: '在线回落一次，cid 用钉死的那一集');
    expect(find.text('该视频暂无弹幕'), findsOneWidget);
  });

  testWidgets('空弹幕列表也当「没有」处理（不塞空缓存，避免遮住在线弹幕）',
      (tester) async {
    _enableDanmaku();
    final rec = _PlayerRec();
    _mockPlayerChannel(tester, rec);
    final api = _FakeApi();

    await _pumpPlayer(
      tester,
      PlayerPage(
        video: _video(),
        initialPageIndex: 0,
        api: api,
        localMedia: const LocalMedia(
          videoUri: _kVideoUri,
          danmaku: <Danmaku>[],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(api.danmakuCids, [_kCid], reason: '空列表不预塞 → 走在线');
  });

  testWidgets('不带 localMedia 的既有调用：仍然走网络取流（不回归）',
      (tester) async {
    final rec = _PlayerRec();
    _mockPlayerChannel(tester, rec);

    await _pumpPlayer(
      tester,
      PlayerPage(video: _video(), initialPageIndex: 0, api: _FakeApi()),
    );

    // 走网络取流：测试环境 HTTP 被拦（400），所以不会成功设源；
    // 关键是**没有**把 content:// 当成源（localMedia 为 null 时零影响）
    for (final ds in rec.dataSources) {
      expect(ds['videoUrl'].toString(), isNot(startsWith('content:')));
    }
  });
}
