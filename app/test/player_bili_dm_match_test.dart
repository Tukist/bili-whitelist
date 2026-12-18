// 播放页 B 站按标题匹配弹幕（v2.99.0，AD 批）widget 测试：
// - 弹幕设置面板「播放」分区有「B站匹配弹幕…」入口；不需要弹弹play 凭据，
//   点按直接打开匹配弹层（按当前作品标题自动搜一次）
// - 匹配成功：搜索 → 选条目 → 选分集 → `_danmaku` 变为弹幕 + 提示
//   「已匹配 N 条弹幕（来自 B 站）」+ 记住 prefs `bili_dm_match`
// - 再次进入同一集（B 站无弹幕）自动用映射命中 B 站弹幕
// - B 站已有弹幕时不被 `bili_dm_match` 映射覆盖（不另外拉匹配 cid）
//
// 走本地媒体分支进页（不取流 / 不碰网络），播放器通道手工 mock（onPrepared）。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/cache/download_manager.dart';
import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/media_search_result.dart';
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/services/bili_danmaku_match.dart';
import 'package:bili_whitelist_app/services/dandan_api.dart';
import 'package:bili_whitelist_app/widgets/bili_danmaku_match_sheet.dart';
import 'package:bili_whitelist_app/widgets/danmaku_overlay.dart';

const int _kCid = 777;
const String _kTitle = '进击的巨人';
const String _kVideoUri = 'file:///tmp/bili_dm_test.mp4';

WhitelistVideo _video() => const WhitelistVideo(
      bvid: 'BV1BILIDM001',
      cid: _kCid,
      title: _kTitle,
      cover: '',
      duration: 100,
      upName: '',
      addedAt: '2026-12-18',
    );

Danmaku _dm(String text, {String source = 'BiliBili', double time = 1}) =>
    Danmaku(
      timeSec: time,
      mode: 1,
      fontSize: 25,
      color: 0xFFFFFFFF,
      text: text,
      source: source,
    );

class _FakeBiliApi extends BiliApi {
  _FakeBiliApi({this.videoComments = const []});

  /// 视频自身 cid 的弹幕（B 站正常弹幕）。
  List<Danmaku> videoComments;

  /// 匹配条目的分集 cid（5001）弹幕。
  List<Danmaku> matchedComments = [
    _dm('B站匹配一', source: 'BiliBili'),
    _dm('B站匹配二', source: ''),
  ];

  final List<String> searched = [];
  int seasonsCalls = 0;
  final List<int> danmakuCids = [];

  @override
  Future<MediaSearchPageResult> searchMedia(
    String keyword, {
    required String searchType,
    int page = 1,
  }) async {
    searched.add('$searchType:$keyword');
    if (searchType == MediaSearchTypes.bangumi) {
      return MediaSearchPageResult(
        results: const [
          MediaSearchResult(
            seasonId: 100,
            title: _kTitle,
            cover: '',
            typeLabel: '番剧',
            badge: '',
            styles: '',
            indexShow: '全12话',
          ),
        ],
        totalCount: 1,
        hasMore: false,
      );
    }
    return const MediaSearchPageResult(
      results: [],
      totalCount: 0,
      hasMore: false,
    );
  }

  @override
  Future<PgcSeason> fetchPgcSeason({int? epId, int? seasonId}) async {
    seasonsCalls++;
    return PgcSeason(
      title: _kTitle,
      cover: '',
      seasonId: seasonId ?? 0,
      episodes: const [
        PgcEpisode(
          epId: 1001,
          aid: 1,
          cid: 5001,
          bvid: 'BV1EP1',
          title: '1',
          longTitle: '致两千年后的你',
          cover: '',
          durationSec: 100,
          pubTimeSec: 0,
          badge: '',
        ),
      ],
    );
  }

  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async {
    danmakuCids.add(cid);
    if (cid == _kCid) return videoComments;
    if (cid == 5001) return matchedComments;
    return const [];
  }
}

class _FakeDandanApi extends DandanApi {
  _FakeDandanApi({this.configured = false});

  bool configured;

  @override
  Future<bool> hasCredentials() async => configured;
}

class _FakeManager extends DownloadManager {
  _FakeManager() {
    cached.value = const [];
  }
}

void _mockPlayerChannel(WidgetTester tester) {
  const textureId = 31;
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
          sink?.success({
            'event': 'onPrepared',
            'textureId': map['textureId'],
            'width': 1920,
            'height': 1080,
            'durationMs': 100000,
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

Future<void> _pumpPlayer(WidgetTester tester, _FakeBiliApi bili) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(411, 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: PlayerPage(
      video: _video(),
      api: bili,
      localMedia: const LocalMedia(videoUri: _kVideoUri),
      // 故意传未配置的弹弹play：证明 B 站匹配不需要任何凭据
      dandanApi: _FakeDandanApi(configured: false),
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

Future<void> _frames(WidgetTester tester, {int n = 8}) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

List<Danmaku> _rendered(WidgetTester tester) {
  final finder = find.byType(DanmakuOverlay);
  if (finder.evaluate().isEmpty) return const [];
  return tester.widget<DanmakuOverlay>(finder).danmaku;
}

Future<void> _openBiliMatchFromSettings(WidgetTester tester) async {
  // 长按底栏「弹幕」→ 弹幕设置面板
  await tester.longPress(find.text('弹幕'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  // 入口在「播放」分区
  await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
  await tester.pump();
  final tile = find.byKey(const ValueKey('danmaku-bili-dm-match'));
  expect(tile, findsOneWidget);
  expect(find.text('B站匹配弹幕…'), findsOneWidget);
  await tester.ensureVisible(tile);
  await tester.pump();
  await tester.tap(tile);
  await _frames(tester, n: 10);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DownloadManager.debugOverride(_FakeManager());
    addTearDown(DownloadManager.debugReset);
  });

  testWidgets('弹幕设置面板有「B站匹配弹幕…」入口；未配置弹弹play 也能直接打开',
      (tester) async {
    _mockPlayerChannel(tester);
    final bili = _FakeBiliApi();
    await _pumpPlayer(tester, bili);
    await _frames(tester, n: 2);

    await _openBiliMatchFromSettings(tester);

    expect(find.byType(BiliDanmakuMatchSheet), findsOneWidget);
    expect(
      find.textContaining('填写 AppId'),
      findsNothing,
      reason: 'B 站匹配不需要凭据，不该弹弹弹play 去设置提示',
    );
    // 首帧后按当前作品标题自动搜一次（番剧 + 电影两个 searchType）
    expect(bili.searched, [
      'media_bangumi:$_kTitle',
      'media_ft:$_kTitle',
    ]);
    expect(find.byKey(const ValueKey('bili-dm-subject-0')), findsOneWidget);
  });

  testWidgets('匹配成功：选条目 → 选分集 → `_danmaku` 变为弹幕 + 提示 + 记映射',
      (tester) async {
    _mockPlayerChannel(tester);
    final bili = _FakeBiliApi();
    await _pumpPlayer(tester, bili);
    await _frames(tester, n: 2);

    await _openBiliMatchFromSettings(tester);
    expect(find.byType(BiliDanmakuMatchSheet), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
    await _frames(tester, n: 4);
    final epTile = find.byKey(const ValueKey('bili-dm-episode-0'));
    expect(epTile, findsOneWidget);
    expect(find.text('1 · 致两千年后的你'), findsOneWidget);

    await tester.tap(epTile);
    await _frames(tester, n: 8);

    expect(bili.danmakuCids.last, 5001,
        reason: '用匹配分集的 cid 调 fetchDanmaku');
    expect(bili.danmakuCids, [777, 5001]);
    expect(find.byType(BiliDanmakuMatchSheet), findsNothing,
        reason: '成功后关闭弹层');
    expect(find.textContaining('已匹配 2 条弹幕（来自 B 站）'), findsOneWidget);
    expect(_rendered(tester).map((d) => d.text).toList(), ['B站匹配一', 'B站匹配二']);

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kBiliDmMatchPrefsKey);
    expect(raw, isNotNull);
    final entry =
        (jsonDecode(raw!) as Map)['cid:$_kCid'] as Map<String, dynamic>;
    expect(entry['seasonId'], 100);
    expect(entry['episodeCid'], 5001);
    expect(entry['subjectTitle'], _kTitle);
    expect(entry['episodeTitle'], '1 · 致两千年后的你');
    expect(entry['at'], isA<int>());
  });

  testWidgets('再次进入同一集：B 站无弹幕 → 用 bili_dm_match 自动命中',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kBiliDmMatchPrefsKey: jsonEncode({
        'cid:$_kCid': {
          'seasonId': 100,
          'episodeCid': 5001,
          'subjectTitle': _kTitle,
          'episodeTitle': '1 · 致两千年后的你',
          'at': 1700000000000,
        },
      }),
      'danmaku:settings': jsonEncode({'enabled': true}),
    });
    _mockPlayerChannel(tester);
    final bili = _FakeBiliApi(); // videoComments 为空
    await _pumpPlayer(tester, bili);
    await _frames(tester, n: 8);

    expect(bili.danmakuCids, [_kCid, 5001],
        reason: '先正常拉 B 站弹幕（为空），再按映射拉匹配 cid');
    expect(_rendered(tester).map((d) => d.text).toList(),
        ['B站匹配一', 'B站匹配二']);
  });

  testWidgets('B 站已有弹幕不被 bili_dm_match 映射覆盖', (tester) async {
    SharedPreferences.setMockInitialValues({
      kBiliDmMatchPrefsKey: jsonEncode({
        'cid:$_kCid': {
          'seasonId': 100,
          'episodeCid': 5001,
          'subjectTitle': _kTitle,
          'episodeTitle': '1 · 致两千年后的你',
          'at': 1700000000000,
        },
      }),
      'danmaku:settings': jsonEncode({'enabled': true}),
    });
    _mockPlayerChannel(tester);
    final bili = _FakeBiliApi(videoComments: [_dm('B站原弹幕')]);
    await _pumpPlayer(tester, bili);
    await _frames(tester, n: 8);

    expect(bili.danmakuCids, [_kCid], reason: 'B 站已有弹幕不拉匹配 cid');
    expect(_rendered(tester).map((d) => d.text).toList(), ['B站原弹幕']);
  });
}
