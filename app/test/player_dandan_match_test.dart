// 播放页弹幕来源过滤 + 弹弹play 手动匹配（v2.97.0，AB 批）widget 测试：
// - 来源开关生效：关掉 Gamer 后对应弹幕不进渲染列表；默认全开三条都渲染
// - 弹幕设置面板有「从弹弹play匹配弹幕…」入口；未配置凭据点按给
//   「请先在 个人 → 设置 → 弹幕源 填写 AppId / AppSecret」
// - 注入假 DandanApi：搜索 → 选番剧 → 选集 → 拉弹幕成功后 `_danmaku` 变为
//   弹幕列表（DanmakuOverlay 收到 2 条）+ 提示「已匹配 N 条弹幕（来自弹弹play）」
//   + 记住 prefs `dandan:match` 的 cid 映射
// - 再次进入同一集（B 站无弹幕）自动用映射命中弹弹play 弹幕，不再手动点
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
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/services/dandan_api.dart';
import 'package:bili_whitelist_app/widgets/dandan_match_sheet.dart';
import 'package:bili_whitelist_app/widgets/danmaku_overlay.dart';

const int _kCid = 777;
const String _kTitle = '弹弹测试番剧';
const String _kVideoUri = 'file:///tmp/dandan_test.mp4';

WhitelistVideo _video() => const WhitelistVideo(
      bvid: 'BV1DANDAN001',
      cid: _kCid,
      title: _kTitle,
      cover: '',
      duration: 100,
      upName: '',
      addedAt: '2026-12-18',
    );

Danmaku _dm(String text, {String source = '', double time = 1}) => Danmaku(
      timeSec: time,
      mode: 1,
      fontSize: 25,
      color: 0xFFFFFFFF,
      text: text,
      source: source,
    );

class _FakeBiliApi extends BiliApi {
  _FakeBiliApi(this.comments);

  List<Danmaku> comments;
  final List<int> cids = [];

  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async {
    cids.add(cid);
    return comments;
  }
}

class _FakeDandanApi extends DandanApi {
  _FakeDandanApi({this.configured = true});

  bool configured;
  List<DandanAnime> animes = const [
    DandanAnime(
      animeId: 10,
      animeTitle: _kTitle,
      typeDescription: 'TV',
      episodeCount: 1,
    ),
  ];
  List<DandanEpisode> episodes = const [
    DandanEpisode(episodeId: 501, episodeTitle: '第1话', episodeNumber: 1),
  ];
  List<Danmaku> comments = const [
    Danmaku(
      timeSec: 1,
      mode: 1,
      fontSize: 25,
      color: 0xFFFFFFFF,
      text: '弹弹一',
      source: 'DanDanPlay',
    ),
    Danmaku(
      timeSec: 2,
      mode: 1,
      fontSize: 25,
      color: 0xFFFFFFFF,
      text: '弹弹二',
      source: 'BiliBili',
    ),
  ];
  DandanErrorKind failKind = DandanErrorKind.none;
  String failMessage = '';

  final List<String> searched = [];
  int commentsCalls = 0;

  @override
  Future<bool> hasCredentials() async => configured;

  @override
  Future<DandanResult<List<DandanAnime>>> searchEpisodes(String anime) async {
    searched.add(anime);
    return DandanResult.ok(animes);
  }

  @override
  Future<DandanResult<List<DandanEpisode>>> fetchBangumiEpisodes(
    int animeId,
  ) async =>
      DandanResult.ok(episodes);

  @override
  Future<DandanResult<List<Danmaku>>> fetchEpisodeComments(
    int episodeId, {
    int chConvert = 0,
  }) async {
    commentsCalls++;
    if (failKind != DandanErrorKind.none) {
      return DandanResult.fail(failKind, failMessage);
    }
    return DandanResult.ok(comments);
  }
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

Future<void> _pumpPlayer(
  WidgetTester tester, {
  required _FakeBiliApi bili,
  required _FakeDandanApi dandan,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(411, 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: PlayerPage(
      video: _video(),
      api: bili,
      localMedia: const LocalMedia(videoUri: _kVideoUri),
      dandanApi: dandan,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

/// 推若干帧（避免 pumpAndSettle 被常驻 Ticker 挂住）。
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

void _enableDanmakuPrefs({Map<String, Object?> extra = const {}}) {
  SharedPreferences.setMockInitialValues({
    'danmaku:settings': jsonEncode({'enabled': true, ...extra}),
  });
}

Future<void> _openMatchFromSettings(WidgetTester tester) async {
  // 长按底栏「弹幕」→ 弹幕设置面板
  await tester.longPress(find.text('弹幕'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  // W 批起分「外观 / 播放」两分区，手动匹配入口在「播放」分区
  await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
  await tester.pump();
  final tile = find.byKey(const ValueKey('danmaku-dandan-match'));
  expect(tile, findsOneWidget);
  expect(find.text('从弹弹play匹配弹幕…'), findsOneWidget);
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

  group('弹幕来源过滤（渲染列表）', () {
    testWidgets('默认三个来源全开 → 三类来源弹幕都渲染', (tester) async {
      _enableDanmakuPrefs();
      _mockPlayerChannel(tester);
      final bili = _FakeBiliApi([
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'DanDanPlay'),
      ]);
      await _pumpPlayer(
        tester,
        bili: bili,
        dandan: _FakeDandanApi(configured: false),
      );
      await _frames(tester, n: 4);

      expect(_rendered(tester).map((d) => d.text).toList(), ['b', 'g', 'o']);
    });

    testWidgets('关掉 Gamer 来源 → 只渲染非 Gamer 弹幕', (tester) async {
      _enableDanmakuPrefs(extra: {'sourceGamer': false});
      _mockPlayerChannel(tester);
      final bili = _FakeBiliApi([
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'DanDanPlay'),
      ]);
      await _pumpPlayer(
        tester,
        bili: bili,
        dandan: _FakeDandanApi(configured: false),
      );
      await _frames(tester, n: 4);

      final rendered = _rendered(tester).map((d) => d.text).toList();
      expect(rendered, ['b', 'o']);
      expect(rendered, isNot(contains('g')));
    });

    testWidgets('面板里关「其它聚合来源」→ 只留 BiliBili / Gamer', (tester) async {
      _enableDanmakuPrefs();
      _mockPlayerChannel(tester);
      final bili = _FakeBiliApi([
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'DanDanPlay'),
      ]);
      await _pumpPlayer(
        tester,
        bili: bili,
        dandan: _FakeDandanApi(configured: false),
      );
      await _frames(tester, n: 4);
      expect(_rendered(tester), hasLength(3));

      await tester.longPress(find.text('弹幕'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
      await tester.pump();
      final other = find.byKey(const ValueKey('danmaku-source-other'));
      await tester.ensureVisible(other);
      await tester.pump();
      await tester.tap(other);
      await _frames(tester, n: 2);

      expect(
        _rendered(tester).map((d) => d.text).toList(),
        ['b', 'g'],
        reason: '关掉其它聚合来源后弹弹play（非 BiliBili / Gamer）应被过滤',
      );
    });
  });

  group('手动匹配弹弹play', () {
    testWidgets('未配置凭据：入口可见，点按提示去设置（不弹匹配弹层）', (tester) async {
      _mockPlayerChannel(tester);
      final dandan = _FakeDandanApi(configured: false);
      await _pumpPlayer(
        tester,
        bili: _FakeBiliApi(const []),
        dandan: dandan,
      );
      await _frames(tester, n: 2);

      await _openMatchFromSettings(tester);

      expect(find.byType(DandanMatchSheet), findsNothing);
      expect(
        find.textContaining('请先在 个人 → 设置 → 弹幕源 填写 AppId / AppSecret'),
        findsOneWidget,
      );
      expect(dandan.searched, isEmpty);
      expect(dandan.commentsCalls, 0);
    });

    testWidgets('匹配成功：搜索 → 选番剧 → 选集 → `_danmaku` 变为弹幕 + 提示 + 记映射',
        (tester) async {
      _mockPlayerChannel(tester);
      final dandan = _FakeDandanApi(configured: true);
      await _pumpPlayer(
        tester,
        bili: _FakeBiliApi(const []),
        dandan: dandan,
      );
      await _frames(tester, n: 2);

      await _openMatchFromSettings(tester);

      // 匹配弹层已打开，首帧后自动按当前作品名搜一次
      expect(find.byType(DandanMatchSheet), findsOneWidget);
      expect(dandan.searched, [_kTitle]);
      final animeTile = find.byKey(const ValueKey('dandan-anime-0'));
      expect(animeTile, findsOneWidget);
      expect(find.text(_kTitle), findsWidgets);

      // 点番剧 → 分集列表
      await tester.tap(animeTile);
      await _frames(tester, n: 4);
      final epTile = find.byKey(const ValueKey('dandan-episode-0'));
      expect(epTile, findsOneWidget);
      expect(find.text('第1话'), findsOneWidget);

      // 点某一集 → 拉弹幕成功
      await tester.tap(epTile);
      await _frames(tester, n: 8);

      expect(dandan.commentsCalls, 1);
      expect(find.byType(DandanMatchSheet), findsNothing, reason: '成功后关闭弹层');
      expect(find.textContaining('已匹配 2 条弹幕（来自弹弹play）'), findsOneWidget);
      final rendered = _rendered(tester);
      expect(rendered.map((d) => d.text).toList(), ['弹弹一', '弹弹二']);
      expect(rendered.map((d) => d.source).toList(), ['DanDanPlay', 'BiliBili']);

      // prefs `dandan:match`：cid → episodeId
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kDandanMatchPrefsKey);
      expect(raw, isNotNull);
      expect(jsonDecode(raw!), {'cid:$_kCid': 501});
    });

    testWidgets('再次进入同一集：B 站无弹幕 → 用 dandan:match 自动命中，不用再手动点',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'dandan:match': jsonEncode({'cid:$_kCid': 501}),
        'danmaku:settings': jsonEncode({'enabled': true}),
      });
      _mockPlayerChannel(tester);
      final dandan = _FakeDandanApi(configured: true);
      final bili = _FakeBiliApi(const []);
      await _pumpPlayer(tester, bili: bili, dandan: dandan);
      await _frames(tester, n: 6);

      expect(bili.cids, [_kCid], reason: '先正常拉 B 站弹幕（为空）');
      expect(dandan.commentsCalls, 1, reason: '映射命中 → 自动拉弹弹play 弹幕');
      final rendered = _rendered(tester);
      expect(rendered.map((d) => d.text).toList(), ['弹弹一', '弹弹二']);
    });
  });
}
