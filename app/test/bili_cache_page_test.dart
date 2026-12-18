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

/// 真实形状的目录 URI（原生 `buildDocumentUriUsingTree` 的产物）。
const String _kEntryUriP1 =
    'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F96093419%2Fc_164041745';
const String _kEntryUriP2 =
    'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F96093419%2Fc_299371290';
const String _kGroupUri =
    'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F96093419';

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
        entryDirUri: _kEntryUriP1,
        groupDirUri: _kGroupUri,
      )!,
      parseBiliEntry(
        '{"title":"【F大】Morena","owner_name":"女装王者","bvid":"BV1cE411V7G1",'
            '"avid":96093419,"total_time_milli":169133,'
            '"quality_pithy_description":"1080P",'
            '"page_data":{"cid":299371290,"page":2,"part":"第二集"}}',
        videoUri: 'content://x/96093419/c_299371290/80/video.m4s',
        audioUri: 'content://x/96093419/c_299371290/80/audio.m4s',
        dirName: 'c_299371290',
        entryDirUri: _kEntryUriP2,
        groupDirUri: _kGroupUri,
      )!,
    ];

class _FakeService extends BiliCacheService {
  _FakeService({
    BiliCacheStore? store,
    this.pickResult = const BiliCachePickResult.cancelled(),
    this.scanResult = const BiliCacheScanResult(),
    this.danmakuXml,
    this.deleteResult = const BiliCacheDeleteResult(deletedCount: 1),
  }) : super(store: store ?? const BiliCacheStore());

  BiliCachePickResult pickResult;
  BiliCacheScanResult scanResult;
  BiliCacheDeleteResult deleteResult;
  String? danmakuXml;

  int pickCalls = 0;
  int scanCalls = 0;
  int deleteEntryCalls = 0;
  int deleteGroupCalls = 0;
  int deleteDirsCalls = 0;
  int seedCalls = 0;
  final List<String> scanUris = [];
  final List<String> readTextUris = [];
  final List<String> deletedUris = [];
  final List<String> seededUris = [];
  List<String> lastDirs = const [];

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
  Future<int> seedAllowedDeleteUris(List<String> dirUris) async {
    seedCalls++;
    seededUris.addAll(dirUris);
    return dirUris.length;
  }

  @override
  Future<BiliCacheDeleteResult> deleteDirs(List<String> dirUris) async {
    deleteDirsCalls++;
    lastDirs = List.of(dirUris);
    return deleteResult;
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
  Future<BiliCacheDeleteResult> deleteEntry(BiliCacheEntry entry) async {
    deleteEntryCalls++;
    deletedUris.add(entry.entryDirUri ?? '');
    return deleteResult;
  }

  @override
  Future<BiliCacheDeleteResult> deleteGroup(String? groupDirUri) async {
    deleteGroupCalls++;
    deletedUris.add(groupDirUri ?? '');
    return deleteResult;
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
      expect(page.progressScope, '164041745',
          reason: '进度作用域按 cid 隔离（同 bvid 多 P 不共用）');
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
      expect(page.progressScope, '299371290',
          reason: '第二集的进度作用域用自己的 cid，不吃 P1 的进度');

      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      expect(rec.last?['videoUrl'], contains('c_299371290'));
    });

    testWidgets('多 P（同 bvid）：P1 与 P2 打开得到的 progressScope 不同',
        (tester) async {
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

      // 点 P1（cid 164041745）
      await tester.tap(
          find.byKey(const ValueKey('bili-cache-part#c_164041745')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final scopeP1 = tester
          .widget<PlayerPage>(find.byType(PlayerPage))
          .progressScope;

      // 退回去点 P2（cid 299371290）
      Navigator.of(tester.element(find.byType(PlayerPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(PlayerPage), findsNothing);

      await tester.tap(
          find.byKey(const ValueKey('bili-cache-part#c_299371290')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final pageP2 = tester.widget<PlayerPage>(find.byType(PlayerPage));
      final scopeP2 = pageP2.progressScope;

      expect(scopeP1, '164041745');
      expect(scopeP2, '299371290');
      expect(scopeP1, isNot(scopeP2),
          reason: '同一 bvid 的两个缓存分 P 不能共用进度作用域');

      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
    });
  });

  group('删除（v2.81.0）', () {
    CachedBiliScan scanOf(List<BiliCacheEntry> entries) => CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: entries,
          truncated: false,
        );

    Future<void> openMenu(WidgetTester tester, Key key) async {
      await tester.tap(find.byKey(key));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> confirm(WidgetTester tester, String label) async {
      await tester.tap(find.widgetWithText(TextButton, label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    testWidgets('单集：确认弹窗讲清四个文件，确认后只少这一集', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(
          deletedCount: 1,
          freedBytes: 24536678, // ≈ 23.4MB
        ),
      );
      await _pumpPage(tester, service: service, store: store);

      await openMenu(tester, biliCachePartMenuKey('c_299371290'));
      expect(find.text('删除这一集'), findsOneWidget);
      await tester.tap(find.text('删除这一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // 弹窗必须把「会删哪些文件」写全（用户点删除前唯一的信息来源）
      expect(find.textContaining('video.m4s'), findsOneWidget);
      expect(find.textContaining('audio.m4s'), findsOneWidget);
      expect(find.textContaining('entry.json'), findsOneWidget);
      expect(find.textContaining('danmaku.xml'), findsOneWidget);
      expect(find.textContaining('不可恢复'), findsOneWidget);
      expect(find.textContaining('第 2 集'), findsWidgets);

      await confirm(tester, '删除');

      expect(service.deleteEntryCalls, 1);
      expect(service.deletedUris.single, _kEntryUriP2);
      expect(service.seedCalls, greaterThanOrEqualTo(2),
          reason: '进页面播种一次 + 删除前再播种一次（v2.83.0 的提速前提）');
      expect(find.text('第 2 集 · 第二集'), findsNothing);
      // 组里只剩一集 → 组头自己就是点击区（不再挂冗余的分 P 行），条目仍在
      expect(find.byKey(const ValueKey('bili-cache#c_164041745')),
          findsOneWidget);
      expect(find.text('【F大】Morena'), findsOneWidget);
      expect(find.textContaining('已删除 1 集'), findsOneWidget);
      expect(find.textContaining('释放'), findsOneWidget);
      expect(store.savedScans, greaterThan(0),
          reason: '删完要写回 last_scan，否则切页回来又出现');
      expect(store.lastScan!.entries.map((e) => e.dirName), ['c_164041745']);
    });

    testWidgets('整组：确认文案写清「全部分 P（共 2 集）」，确认后整组消失',
        (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(deletedCount: 1),
      );
      await _pumpPage(tester, service: service, store: store);

      await openMenu(tester, biliCacheGroupMenuKey('c_164041745'));
      expect(find.text('删除整个视频'), findsOneWidget);
      await tester.tap(find.text('删除整个视频'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('全部分 P'), findsOneWidget);
      expect(find.textContaining('共 2 集'), findsOneWidget);
      expect(find.textContaining('不可恢复'), findsOneWidget);

      await confirm(tester, '全部删除');

      expect(service.deleteGroupCalls, 1);
      expect(service.deletedUris.single, _kGroupUri, reason: '删的是 avid 目录');
      expect(find.text('第 1 集 · 第一集'), findsNothing);
      expect(find.text('第 2 集 · 第二集'), findsNothing);
      // 删到空 → 回到空态（不是白屏）
      expect(find.text(kBiliCacheEmptyTitle), findsOneWidget);
      expect(find.textContaining('目录已清空'), findsOneWidget);
      expect(store.lastScan!.entries, isEmpty);
    });

    testWidgets('单 P：组头菜单同时给「这一集」与「整个视频」两个动作',
        (tester) async {
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: scanOf([_twoParts().first]),
      );
      await _pumpPage(tester, service: _FakeService(store: store), store: store);

      await openMenu(tester, biliCacheGroupMenuKey('c_164041745'));
      expect(find.text('删除这一集'), findsOneWidget);
      expect(find.text('删除整个视频'), findsOneWidget);
    });

    testWidgets('部分失败：成功的算成功、失败的逐条列原因（不混进成功数）',
        (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(
          deletedCount: 1,
          failures: [
            BiliCacheDeleteFailure(
              uri: _kEntryUriP2,
              code: 'NO_WRITE_PERMISSION',
              message: '这个目录当初只授了只读权限，请重新选择目录（会请求写入权限）',
            ),
          ],
        ),
      );
      await _pumpPage(tester, service: service, store: store);

      await openMenu(tester, biliCachePartMenuKey('c_299371290'));
      await tester.tap(find.text('删除这一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await confirm(tester, '删除');

      expect(find.textContaining('另有 1 项失败'), findsOneWidget);
      expect(find.textContaining('只读权限'), findsOneWidget);
      expect(find.textContaining('已删除 2 集'), findsNothing,
          reason: '失败不能算进成功数');
    });

    testWidgets('无写权限（整次失败）→ 条目还在，提示重新授权', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(
          error: '这个目录当初只授了只读权限，请重新选择目录（会请求写入权限）',
        ),
      );
      await _pumpPage(tester, service: service, store: store);

      await openMenu(tester, biliCachePartMenuKey('c_299371290'));
      await tester.tap(find.text('删除这一集'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await confirm(tester, '删除');

      expect(service.deleteEntryCalls, 1);
      expect(find.textContaining('重新选择目录'), findsOneWidget);
      expect(find.textContaining('已删除'), findsNothing, reason: '失败不能显示成已删除');
      expect(find.text('第 2 集 · 第二集'), findsOneWidget,
          reason: '什么都没删掉，条目必须留在列表上');
      expect(store.savedScans, 0);
    });

    testWidgets('老数据（没有目录 URI）→ 自动重扫一次；重扫失败仍能播，⋮ 里只有「重扫」',
        (tester) async {
      final legacy = parseBiliEntry(
        '{"title":"老缓存","bvid":"BV1x","page_data":{"cid":1,"page":1}}',
        videoUri: 'content://x/video.m4s',
        dirName: 'c_1',
      )!;
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf([legacy]));
      final service = _FakeService(
        store: store,
        // v2.82.0：旧数据进页面自动重扫一次（补删除入口）。这里让重扫失败，
        // 断言「列表照旧留着、能播」这条兜底。
        scanResult: const BiliCacheScanResult(error: '扫描失败'),
      );
      await _pumpPage(tester, service: service, store: store);
      await tester.pump();

      expect(service.scanCalls, 1, reason: '旧 schema 要自动重扫一次补删除入口');
      expect(find.byKey(const ValueKey('bili-cache#c_1')), findsOneWidget,
          reason: '重扫失败也要留着旧列表（文件还在、还能播）');
      // v2.82.0 起 ⋮ 始终渲染：没有可删目录时菜单里是「重新扫描以启用删除」
      await openMenu(tester, biliCacheGroupMenuKey('c_1'));
      expect(find.text(kBiliCacheRescanToDeleteLabel), findsOneWidget);
    });
  });

  group('多选删除（v2.83.0）', () {
    CachedBiliScan scanOf(List<BiliCacheEntry> entries) => CachedBiliScan(
          treeUri: 'tree://x',
          dirName: 'amoTV',
          entries: entries,
          truncated: false,
        );

    BiliCacheEntry third() => parseBiliEntry(
          '{"title":"别的视频","bvid":"BV1other","page_data":{"cid":7,"page":1}}',
          videoUri: 'content://x/7/video.m4s',
          dirName: 'c_7',
          entryDirUri: 'content://x/7',
          groupDirUri: 'content://x/111',
        )!;

    Future<void> enterSelect(WidgetTester tester) async {
      await tester.tap(find.byKey(kBiliCacheManageKey));
      await tester.pump();
    }

    testWidgets('进页面把可删目录播种给原生（App 重启后也不必重扫）', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(store: store);
      await _pumpPage(tester, service: service, store: store);

      expect(service.seedCalls, 1);
      expect(service.seededUris, containsAll([_kEntryUriP1, _kEntryUriP2, _kGroupUri]));
      expect(service.scanCalls, 0, reason: '播种不等于重扫');
    });

    testWidgets('长按分 P 行 → 进选择模式并选中这一行', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(store: store);
      await _pumpPage(tester, service: service, store: store);

      await tester.longPress(
          find.byKey(const ValueKey('bili-cache-part#c_299371290')));
      await tester.pump();

      expect(find.text('已选 1 项'), findsOneWidget);
      expect(find.text('删除选中的 1 集'), findsOneWidget);
      // 复选框在，且选中的就是那一行
      final box = tester.widget<Checkbox>(
          find.byKey(biliCachePartCheckKey('c_299371290')));
      expect(box.value, isTrue);
      expect(
        tester
            .widget<Checkbox>(find.byKey(biliCachePartCheckKey('c_164041745')))
            .value,
        isFalse,
      );
    });

    testWidgets('组头复选框 = 选中该组全部分 P；再点一次取消', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      await _pumpPage(
          tester, service: _FakeService(store: store), store: store);
      await enterSelect(tester);

      await tester.tap(find.byKey(biliCacheGroupCheckKey('c_164041745')));
      await tester.pump();
      expect(find.text('已选 2 项'), findsOneWidget);

      await tester.tap(find.byKey(biliCacheGroupCheckKey('c_164041745')));
      await tester.pump();
      expect(find.text('已选 0 项'), findsOneWidget);
    });

    testWidgets('底部条：0 项时删除按钮禁用，全选后可用', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      await _pumpPage(
          tester, service: _FakeService(store: store), store: store);
      await enterSelect(tester);

      expect(find.text('已选 0 项'), findsOneWidget);
      expect(
        tester.widget<TextButton>(find.byKey(kBiliCacheDeleteSelectedKey)).onPressed,
        isNull,
        reason: '0 项时不能删',
      );

      await tester.tap(find.byKey(kBiliCacheSelectAllKey));
      await tester.pump();
      expect(find.text('已选 2 项'), findsOneWidget);
      expect(
        tester.widget<TextButton>(find.byKey(kBiliCacheDeleteSelectedKey)).onPressed,
        isNotNull,
      );
      expect(find.text('取消全选'), findsOneWidget, reason: '全选后按钮切成取消全选');
    });

    testWidgets('取消 → 退出选择模式，标题回到页名', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      await _pumpPage(
          tester, service: _FakeService(store: store), store: store);
      await enterSelect(tester);
      expect(find.text('已选 0 项'), findsOneWidget);

      await tester.tap(find.byKey(kBiliCacheCancelSelectKey));
      await tester.pump();

      expect(find.text(kBiliCachePageTitle), findsOneWidget);
      expect(find.byKey(kBiliCacheDeleteSelectedKey), findsNothing);
    });

    testWidgets('选择模式下点行 = 切换勾选，**不播放**', (tester) async {
      final spy = _RouteSpy();
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      await _pumpPage(
        tester,
        service: _FakeService(store: store),
        store: store,
        observer: spy,
      );
      await enterSelect(tester);

      await tester.tap(find.byKey(const ValueKey('bili-cache-part#c_164041745')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(spy.pushed, isNot(contains(kPlayerRouteName)));
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.text('已选 1 项'), findsOneWidget);
    });

    testWidgets('多选删除：一次通道调用、条目消失、last_scan 同步', (tester) async {
      final store = _FakeStore(
        treeUri: 'tree://x',
        lastScan: scanOf([..._twoParts(), third()]),
      );
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(
          deletedCount: 3,
          freedBytes: 31457280,
        ),
      );
      await _pumpPage(tester, service: service, store: store);
      await enterSelect(tester);
      await tester.tap(find.byKey(kBiliCacheSelectAllKey));
      await tester.pump();
      expect(find.text('删除选中的 3 集'), findsOneWidget);

      await tester.tap(find.byKey(kBiliCacheDeleteSelectedKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // 确认文案要含集数（用户点下去之前唯一的信息来源）
      expect(find.textContaining('共 3 集'), findsOneWidget);
      expect(find.textContaining('不可恢复'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '全部删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(service.deleteDirsCalls, 1, reason: 'N 集只发一次通道调用');
      expect(service.lastDirs, hasLength(3));
      expect(service.lastDirs, contains(_kEntryUriP1));
      expect(service.lastDirs, contains('content://x/7'));
      expect(find.text('第 1 集 · 第一集'), findsNothing);
      expect(find.text('别的视频'), findsNothing);
      expect(find.text(kBiliCacheEmptyTitle), findsOneWidget);
      expect(store.lastScan!.entries, isEmpty, reason: '删完要写回 last_scan');
      expect(find.textContaining('已删除 3 集'), findsOneWidget);
    });

    testWidgets('删除整组：传 avid 目录，文案写清几集', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(deletedCount: 1),
      );
      await _pumpPage(tester, service: service, store: store);
      await enterSelect(tester);
      await tester.tap(find.byKey(kBiliCacheSelectAllKey));
      await tester.pump();

      expect(find.byKey(kBiliCacheDeleteGroupsKey), findsOneWidget);
      expect(find.text('删除整组（1 个视频）'), findsOneWidget);

      await tester.tap(find.byKey(kBiliCacheDeleteGroupsKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('会整组删除 1 个视频（共 2 集）'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '全部删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(service.deleteDirsCalls, 1);
      expect(service.lastDirs, [_kGroupUri], reason: '整组删传 avid 目录');
      expect(store.lastScan!.entries, isEmpty);
    });

    testWidgets('部分失败：失败的条目留在列表上，成功的消失', (tester) async {
      final store = _FakeStore(treeUri: 'tree://x', lastScan: scanOf(_twoParts()));
      final service = _FakeService(
        store: store,
        deleteResult: const BiliCacheDeleteResult(
          deletedCount: 1,
          failures: [
            BiliCacheDeleteFailure(
              uri: _kEntryUriP2,
              code: 'NO_WRITE_PERMISSION',
              message: '这个目录当初只授了只读权限，请重新选择目录（会请求写入权限）',
            ),
          ],
        ),
      );
      await _pumpPage(tester, service: service, store: store);
      await enterSelect(tester);
      await tester.tap(find.byKey(kBiliCacheSelectAllKey));
      await tester.pump();

      await tester.tap(find.byKey(kBiliCacheDeleteSelectedKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.widgetWithText(TextButton, '全部删除'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('只读权限'), findsOneWidget);
      expect(find.textContaining('已删除 1 集'), findsOneWidget,
          reason: '失败的那条不算进成功数');
      expect(find.textContaining('已删除 2 集'), findsNothing);
      expect(find.byKey(const ValueKey('bili-cache-part#c_299371290')),
          findsNothing,
          reason: '删掉的那一集要立刻消失');
      // 组里只剩第 2 集（删失败的那一集还在）→ 组头自己就是那一集
      expect(find.textContaining('第 2 集 · 第二集'), findsNothing);
      expect(find.text('【F大】Morena'), findsOneWidget);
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
