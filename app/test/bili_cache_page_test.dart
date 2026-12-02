// 本地缓存视频页（v2.80.0）widget 测试。
//
// 覆盖：
// 1. **空态文案三条路**都写清楚（Android 11 限制 / 复制到 Download/amoTV /
//    adb pull）——用户第一反应是「App 没权限」，这句解释是这页的关键交付；
// 2. 注入假服务 + 假 store：上次扫描结果直接渲染（**不重扫**），多 P 出分组行，
//    单 P 单行；
// 3. 点条目 → 跳播放页（假 Navigator observer 记路由名 + 断言 PlayerPage 拿到
//    的 LocalMedia URI 是 `content://` 那两条）；
// 4. 「选择缓存目录」成功 → 自动扫描并显示，目录名出现在顶部；
// 5. 扫描失败 → AppErrorView 显示原因（不是白屏）。
//
// 环境约束（与既有 player_* 测试同款）：跳播放页要 mock 播放器通道 + EventChannel
// （`setDataSource` 立即回 onPrepared），DownloadManager 用内存替身（真实现要读真
// 文件，FakeAsync 里真实 IO 永不完成），secure storage / 系统通道也统一 mock。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/cache/download_manager.dart';
import 'package:bili_whitelist_app/pages/bili_cache_page.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/services/bili_cache_service.dart';

/// 两条真实形状的条目（同 bvid 的两个分 P，字段取自真实 entry.json）。
List<BiliCacheEntry> _twoParts() => [
      parseBiliEntry(
        '{"title":"【F大】Morena","owner_name":"女装王者","bvid":"BV1cE411V7G1",'
            '"avid":96093419,"total_time_milli":83124,'
            '"quality_pithy_description":"1080P",'
            '"page_data":{"cid":164041745,"page":1,"part":"第一集"}}',
        videoUri: 'content://x/96093419/c_164041745/80/video.m4s',
        audioUri: 'content://x/96093419/c_164041745/80/audio.m4s',
        danmakuUri: 'content://x/96093419/c_164041745/danmaku.xml',
        dirName: 'c_164041745',
      )!,
      parseBiliEntry(
        '{"title":"【F大】Morena","owner_name":"女装王者","bvid":"BV1cE411V7G1",'
            '"avid":96093419,"total_time_milli":169133,'
            '"quality_pithy_description":"1080P",'
            '"page_data":{"cid":299371290,"page":2,"part":"第二集"}}',
        videoUri: 'content://x/96093419/c_299371290/80/video.m4s',
        audioUri: 'content://x/96093419/c_299371290/80/audio.m4s',
        dirName: 'c_299371290',
      )!,
    ];

class _FakeService extends BiliCacheService {
  _FakeService({
    this.pickResult = const BiliCachePickResult.cancelled(),
    this.scanResult = const BiliCacheScanResult(),
    this.danmakuXml,
  });

  BiliCachePickResult pickResult;
  BiliCacheScanResult scanResult;
  String? danmakuXml;

  int pickCalls = 0;
  int scanCalls = 0;
  final List<String> scanUris = [];
  final List<String> readTextUris = [];

  @override
  Future<BiliCachePickResult> pickDir() async {
    pickCalls++;
    return pickResult;
  }

  @override
  Future<BiliCacheScanResult> scan(String treeUri) async {
    scanCalls++;
    scanUris.add(treeUri);
    return scanResult;
  }

  @override
  Future<String?> readText(
    String uri, {
    int maxBytes = kBiliCacheMaxTextBytes,
  }) async {
    readTextUris.add(uri);
    return danmakuXml;
  }

  @override
  Future<void> forget([String? treeUri]) async {}
}

class _FakeStore extends BiliCacheStore {
  _FakeStore({this.treeUri, this.lastScan});

  String? treeUri;
  CachedBiliScan? lastScan;
  int savedScans = 0;

  @override
  Future<String?> loadTreeUri() async => treeUri;

  @override
  Future<CachedBiliScan?> loadLastScan() async => lastScan;

  @override
  Future<void> saveTreeUri(String? uri) async => treeUri = uri;

  @override
  Future<void> saveLastScan({
    required String treeUri,
    required String dirName,
    required List<BiliCacheEntry> entries,
    bool truncated = false,
  }) async {
    savedScans++;
    lastScan = CachedBiliScan(
      treeUri: treeUri,
      dirName: dirName,
      entries: entries,
      truncated: truncated,
    );
  }

  @override
  Future<void> clear() async {
    treeUri = null;
    lastScan = null;
  }
}

class _FakeManager extends DownloadManager {
  _FakeManager() {
    cached.value = const [];
  }
}

/// 记录播放器 `setDataSource` 参数的替身。
class _PlayerRec {
  final List<Map<Object?, Object?>> dataSources = [];
  Map<Object?, Object?>? get last =>
      dataSources.isEmpty ? null : dataSources.last;
}

void _mockPlayerChannel(WidgetTester tester, _PlayerRec rec) {
  const textureId = 11;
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
            'durationMs': 600000,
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
        // 块体（不是箭头）：箭头会把 events 当返回值回给通道，
        // MockStreamHandler 编码返回值时抛 "Invalid argument: Instance of …"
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

/// 记录 push 的路由名。
class _RouteSpy extends NavigatorObserver {
  final List<String?> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route.settings.name);
    super.didPush(route, previousRoute);
  }
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required BiliCacheService service,
  required BiliCacheStore store,
  NavigatorObserver? observer,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(411, 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    navigatorObservers: [if (observer != null) observer],
    home: BiliCachePage(service: service, store: store),
  ));
  // _restore 读两次 store（都是同步完成的 Future）→ 两帧就够；不用
  // pumpAndSettle（加载态里转圈是无限动画）
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DownloadManager.debugOverride(_FakeManager());
    addTearDown(DownloadManager.debugReset);
  });

  group('空态：三条路都写清楚', () {
    testWidgets('没有目录授权时给出「为什么读不到 + 两条绕法」', (tester) async {
      await _pumpPage(
        tester,
        service: _FakeService(),
        store: _FakeStore(),
      );

      expect(find.text(kBiliCacheEmptyTitle), findsOneWidget);
      // 路 1：系统限制（不是本 App 权限问题）
      expect(
        find.textContaining('Android/data/tv.danmaku.bili/download'),
        findsOneWidget,
      );
      expect(find.textContaining('Android 11 起系统限制'), findsOneWidget);
      // 路 2：复制到 Download/amoTV 再选子目录
      expect(find.textContaining('Download/amoTV'), findsOneWidget);
      // 路 3：adb pull
      expect(find.textContaining('adb pull'), findsOneWidget);
      // 空态也给了行动按钮（不用先猜按钮在上面）
      expect(find.text('选择缓存目录'), findsNWidgets(2));
    });

    testWidgets('扫描失败 → AppErrorView 显示原因（不是白屏）', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x');
      final service = _FakeService(
        scanResult: const BiliCacheScanResult(error: '没有读取这个目录的权限，请重新选择缓存目录'),
      );
      await _pumpPage(tester, service: service, store: store);
      // _restore 里「有授权但没结果」会自动静默扫一次 → 失败落到 _error
      await tester.pump();

      expect(find.textContaining('没有读取这个目录的权限'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    });
  });

  group('列表渲染', () {
    testWidgets('上次扫描结果直接显示：不重扫、多 P 出分组行', (tester) async {
      final entries = _twoParts();
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: entries,
          truncated: false,
        ),
      );
      final service = _FakeService();
      await _pumpPage(tester, service: service, store: store);

      expect(service.scanCalls, 0, reason: '有上次结果就不该重扫（进页要快）');
      // 组头：标题 + UP · 时长 · 1080P · N 个分 P
      expect(find.text('【F大】Morena'), findsOneWidget);
      expect(find.textContaining('女装王者 · 1:24 · 1080P'), findsOneWidget);
      expect(find.textContaining('2 个分 P'), findsOneWidget);
      // 两条分 P 行
      expect(find.text('第 1 集 · 第一集'), findsOneWidget);
      expect(find.text('第 2 集 · 第二集'), findsOneWidget);
      // 顶部显示已选目录与条数
      expect(find.textContaining('已选目录：amoTV'), findsOneWidget);
    });

    testWidgets('单 P 条目：组头自己就是点击区（不多挂一条冗余分 P 行）',
        (tester) async {
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: [_twoParts().first],
          truncated: false,
        ),
      );
      await _pumpPage(tester, service: _FakeService(), store: store);

      expect(find.text('【F大】Morena'), findsOneWidget);
      expect(find.textContaining('第 1 集 · 第一集'), findsNothing,
          reason: '单 P 不该再列一条一模一样的分 P 行');
      expect(find.byKey(const ValueKey('bili-cache#c_164041745')),
          findsOneWidget);
    });

    testWidgets('超过上限：顶部如实写「只显示前 500 个」', (tester) async {
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: [_twoParts().first],
          truncated: true,
        ),
      );
      await _pumpPage(tester, service: _FakeService(), store: store);
      expect(find.textContaining('只显示前 $kBiliCacheMaxEntries 个'), findsOneWidget);
    });
  });

  group('选目录 / 重新扫描', () {
    testWidgets('选目录成功 → 存 URI、自动扫描、显示条目', (tester) async {
      final store = _FakeStore();
      final service = _FakeService(
        pickResult: const BiliCachePickResult(
          treeUri: 'tree://picked',
          displayName: 'amoTV',
        ),
        scanResult: BiliCacheScanResult(entries: _twoParts()),
      );
      await _pumpPage(tester, service: service, store: store);

      await tester.tap(find.byKey(kBiliCachePickDirKey));
      await tester.pump();
      await tester.pump();

      expect(service.pickCalls, 1);
      expect(service.scanCalls, 1);
      expect(service.scanUris.single, 'tree://picked');
      expect(store.treeUri, 'tree://picked', reason: '授权要落盘（下次免选）');
      expect(store.savedScans, 1, reason: '扫描结果要落盘（下次秒显）');
      expect(find.text('【F大】Morena'), findsOneWidget);
      expect(find.textContaining('已选目录：amoTV'), findsOneWidget);
    });

    testWidgets('选目录取消 → 什么都不发生（不弹错、不扫描）', (tester) async {
      final store = _FakeStore();
      final service = _FakeService(); // 默认 cancelled
      await _pumpPage(tester, service: service, store: store);

      await tester.tap(find.byKey(kBiliCachePickDirKey));
      await tester.pump();
      await tester.pump();

      expect(service.pickCalls, 1);
      expect(service.scanCalls, 0);
      expect(store.treeUri, isNull);
      expect(find.text(kBiliCacheEmptyTitle), findsOneWidget);
    });

    testWidgets('重新扫描（已有授权）→ 只扫不选', (tester) async {
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: _twoParts(),
          truncated: false,
        ),
      );
      final service = _FakeService(
        scanResult: BiliCacheScanResult(entries: _twoParts()),
      );
      await _pumpPage(tester, service: service, store: store);

      await tester.tap(find.byKey(kBiliCacheRescanKey));
      await tester.pump();
      await tester.pump();

      expect(service.pickCalls, 0);
      expect(service.scanCalls, 1);
    });
  });

  group('点条目 → 播放页', () {
    testWidgets('单 P：带上两条 content URI + 本地弹幕，跳 kPlayerRouteName',
        (tester) async {
      final rec = _PlayerRec();
      _mockPlayerChannel(tester, rec);
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: [_twoParts().first],
          truncated: false,
        ),
      );
      final service = _FakeService(
        danmakuXml:
            '<i><d p="1.5,1,25,16777215">本地弹幕</d><d p="2.5,5,25,16711680">顶部弹幕</d></i>',
      );
      final spy = _RouteSpy();
      await _pumpPage(tester, service: service, store: store, observer: spy);

      await tester.tap(find.byKey(const ValueKey('bili-cache#c_164041745')));
      await tester.pump(); // 关掉 busy
      await tester.pump(); // push 路由
      await tester.pump(const Duration(milliseconds: 400)); // 页面转场

      expect(spy.pushed, contains(kPlayerRouteName));
      expect(find.byType(PlayerPage), findsOneWidget);

      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.localMedia, isNotNull);
      expect(page.localMedia!.videoUri,
          'content://x/96093419/c_164041745/80/video.m4s');
      expect(page.localMedia!.audioUri,
          'content://x/96093419/c_164041745/80/audio.m4s');
      expect(page.localMedia!.danmaku, hasLength(2),
          reason: 'danmaku.xml 里的两条本地弹幕都解析出来了');
      // cid 被单元素 pages 钉死（防 view 请求串成 P1）
      expect(page.video.cid, 164041745);
      expect(page.video.pages, hasLength(1));
      expect(page.video.pages!.single.cid, 164041745);
      // 读弹幕只读那一个 URI
      expect(service.readTextUris, ['content://x/96093419/c_164041745/danmaku.xml']);

      // 播放页 _init 里两处 500ms 超时兜底（DownloadManager / PlaybackProgress，
      // 测试宿主没有 path_provider 实现）必须推过去才会走到 setDataSource
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));

      // 原生侧拿到的就是这两条本地 URI（音视频双轨）
      expect(rec.last?['videoUrl'],
          'content://x/96093419/c_164041745/80/video.m4s');
      expect(rec.last?['audioUrl'],
          'content://x/96093419/c_164041745/80/audio.m4s');
    });

    testWidgets('多 P：点第二集 → 播放页用的是第二集的 cid 与 URI', (tester) async {
      final rec = _PlayerRec();
      _mockPlayerChannel(tester, rec);
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: _twoParts(),
          truncated: false,
        ),
      );
      await _pumpPage(tester, service: _FakeService(), store: store);

      await tester.tap(find.byKey(const ValueKey('bili-cache-part#c_299371290')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final page = tester.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.video.cid, 299371290);
      expect(page.localMedia!.videoUri, contains('c_299371290'));

      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(rec.last?['videoUrl'], contains('c_299371290'));
    });
  });

  group('groupBiliCacheEntries（纯函数）', () {
    test('同 bvid 归一组、按 pageIndex 升序；不同 bvid 各自成组', () {
      final a = _twoParts();
      final other = parseBiliEntry(
        '{"title":"别的视频","bvid":"BV1other","page_data":{"cid":7,"page":1}}',
        videoUri: 'content://x/o/video.m4s',
        dirName: 'c_7',
      )!;
      final groups = groupBiliCacheEntries([a[1], a[0], other]);
      expect(groups, hasLength(2));
      expect(groups[0].first.bvid, 'BV1cE411V7G1');
      expect(groups[0].isMulti, isTrue);
      expect(groups[0].parts.map((e) => e.pageIndex), [0, 1]);
      expect(groups[1].first.bvid, 'BV1other');
      expect(groups[1].isMulti, isFalse);
    });

    test('没有 bvid 的条目按目录名各自成组（不硬凑到同一组）', () {
      final x = parseBiliEntry(
        '{"title":"x"}',
        videoUri: 'content://x/a/video.m4s',
        dirName: 'a',
      )!;
      final y = parseBiliEntry(
        '{"title":"y"}',
        videoUri: 'content://x/b/video.m4s',
        dirName: 'b',
      )!;
      expect(groupBiliCacheEntries([x, y]), hasLength(2));
    });
  });
}
