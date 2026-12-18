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
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/cache/download_manager.dart';
import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/media_search_result.dart';
import 'package:bili_whitelist_app/models/search_result.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/models/whitelist_video.dart';
import 'package:bili_whitelist_app/pages/player_page.dart';
import 'package:bili_whitelist_app/services/bili_danmaku_match.dart';
import 'package:bili_whitelist_app/services/dandan_api.dart';
import 'package:bili_whitelist_app/services/rule_download_service.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';
import 'package:bili_whitelist_app/services/video_rule_history_store.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';
import 'package:bili_whitelist_app/widgets/bili_danmaku_match_sheet.dart';
import 'package:bili_whitelist_app/widgets/dandan_match_sheet.dart';
import 'package:bili_whitelist_app/widgets/danmaku_overlay.dart';

const String _kSource = '本地 Mock 源';
const String _kAltSource = '备用 Mock 源';
const String _kTitle = '测试番剧';
const String _kEpisode1 = 'http://127.0.0.1:8080/play/1';
const String _kEpisode2 = 'http://127.0.0.1:8080/play/2';
const String _kEpisode3 = 'http://127.0.0.1:8080/play/3';
const String _kMedia1 = 'http://127.0.0.1:8080/media/ep1.mp4';
const String _kMedia2 = 'http://127.0.0.1:8080/media/ep2.mp4';
const String _kMedia3 = 'http://127.0.0.1:8080/media/ep3.mp4';
const String _kAltEpisode1 = 'http://127.0.0.1:8081/play/1';
const String _kAltMedia1 = 'http://127.0.0.1:8081/media/ep1.mp4';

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

VideoRule _altRule() => parseVideoRule({
      'name': _kAltSource,
      'baseUrl': 'http://127.0.0.1:8081/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
      'headers': {'userAgent': 'MockUA/2.0', 'referer': 'http://127.0.0.1:8081/'},
    });

/// 跨源命中的那一条（源 B 的第 1 集）。
RuleSourceMatch _altMatch() {
  const episode = RuleEpisode(name: '第1集', url: _kAltEpisode1);
  return RuleSourceMatch(
    rule: _altRule(),
    searchItem: const RuleSearchItem(
      name: _kTitle,
      url: 'http://127.0.0.1:8081/detail',
      ruleId: 'alt',
      sourceName: _kAltSource,
    ),
    road: const RuleRoad(name: '线路 1', episodes: [episode]),
    episode: episode,
    episodeIndex: 0,
  );
}

/// 假跨源服务：不搜索、不抓页，直接返回给定结果。
class _FakeAltService extends VideoRuleService {
  _FakeAltService(this.matches);

  final List<RuleSourceMatch> matches;
  final List<String> workTitles = [];

  @override
  Future<List<RuleSourceMatch>> findAlternativeSources({
    required VideoRule current,
    required String workTitle,
    required String episodeName,
    required int episodeIndex,
    required List<VideoRule> candidates,
    int budgetMs = 8000,
  }) async {
    workTitles.add(workTitle);
    return matches;
  }
}

/// 假下载服务：不碰文件 / 网络，记录调用并立即返回成功（或按闸门等待）。
class _FakeRuleDownloads extends RuleDownloadService {
  _FakeRuleDownloads({this.gated = false});

  final bool gated;
  final List<RuleDownloadEntry> entries = [];
  final List<String> episodeUrls = [];
  final List<String> streamUrls = [];
  bool? cancelledAtCall;
  Completer<RuleDownloadResult>? gate;
  int downloadCalls = 0;

  @override
  Future<List<RuleDownloadEntry>> getAll() async => List.of(entries);

  @override
  Future<void> remove(String id) async {
    entries.removeWhere((e) => e.id == id);
  }

  @override
  Future<RuleDownloadResult> downloadEpisode({
    required VideoRule rule,
    required RuleStream stream,
    required String title,
    String? episodeName,
    String? episodeUrl,
    int episodeIndex = 0,
    List<RuleEpisodeRef> episodes = const [],
    int durationMs = 0,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    downloadCalls++;
    episodeUrls.add(episodeUrl ?? stream.url);
    streamUrls.add(stream.url);
    onProgress?.call(50, 100);
    if (gated) {
      gate ??= Completer<RuleDownloadResult>();
      final result = await gate!.future;
      cancelledAtCall = isCancelled?.call();
      return result;
    }
    final entry = RuleDownloadEntry(
      id: ruleDownloadEntryId(rule.id, episodeUrl ?? stream.url),
      ruleId: rule.id,
      ruleName: rule.name,
      workTitle: title,
      episodeName: episodeName ?? '',
      episodeIndex: episodeIndex,
      kind: stream.isHls ? 'hls' : 'progressive',
      filePath:
          '/tmp/rule_cache/${rule.id}/${ruleCacheEpisodeKey(episodeUrl ?? stream.url)}/video.mp4',
      sizeBytes: 100,
      durationMs: durationMs,
      savedAt: DateTime(2026, 12, 15, 10),
      episodes: episodes,
    );
    entries.add(entry);
    return RuleDownloadResult.success(entry);
  }
}

ExternalStream _localStream(RuleDownloadEntry entry) {
  final stream = RuleDownloadService().localStreamOf(entry);
  return ExternalStream(
    url: stream.url,
    format: stream.isHls ? 'hls' : 'progressive',
    headers: stream.headers,
    episodes: [
      RuleEpisodeRef(name: entry.episodeName, url: entry.filePath),
    ],
    episodeIndex: 0,
    sourceName: entry.ruleName,
    title: entry.workTitle,
    roadName: '本地',
    rule: _rule(),
    episodeUrl: entry.filePath,
    timeoutMs: 5000,
  );
}

ExternalStream _stream({int index = 0, int positionMs = 0}) => ExternalStream(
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
      positionMs: positionMs,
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

  /// 只让这些集地址失败（跨源测试：当前源失败、目标源正常）。
  final Set<String> failingUrls = {};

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
  final List<String> searched = [];
  final List<String> videoSearched = [];
  final List<String> videoMetaBvids = [];
  final List<int> danmakuCids = [];
  final Map<int, List<Danmaku>> dmByCid = {};

  /// 自动匹配弹幕（AG 批）用：`searchVideo` 返回的条目 / `fetchVideoMeta` 覆盖。
  List<SearchResult> videoResults = const [];
  final Map<String, Map<String, dynamic>> videoMetas = {};

  @override
  Future<SearchPageResult> searchVideo(
    String keyword, {
    int page = 1,
    String order = 'totalrank',
  }) async {
    videoSearched.add(keyword);
    return SearchPageResult(
      results: videoResults,
      totalCount: videoResults.length,
      hasMore: false,
    );
  }

  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async {
    danmakuCids.add(cid);
    return dmByCid[cid] ?? const [];
  }

  @override
  Future<MediaSearchPageResult> searchMedia(
    String keyword, {
    required String searchType,
    int page = 1,
  }) async {
    searched.add('$searchType:$keyword');
    if (searchType != MediaSearchTypes.bangumi) {
      return const MediaSearchPageResult(
        results: [],
        totalCount: 0,
        hasMore: false,
      );
    }
    return const MediaSearchPageResult(
      results: [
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

  @override
  Future<PgcSeason> fetchPgcSeason({int? epId, int? seasonId}) async {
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
          longTitle: '第一集',
          cover: '',
          durationSec: 100,
          pubTimeSec: 0,
          badge: '',
        ),
      ],
    );
  }

  @override
  Future<Map<String, dynamic>> fetchVideoMeta(String bvid) async {
    videoMetaBvids.add(bvid);
    final custom = videoMetas[bvid];
    if (custom != null) return custom;
    return {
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
  }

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

/// 假弹弹play 客户端（v2.97.0）：不碰网络 / secure storage。
class _FakeDandanApi extends DandanApi {
  _FakeDandanApi({this.configured = true});

  bool configured;
  final List<String> searched = [];
  int commentsCalls = 0;

  @override
  Future<bool> hasCredentials() async => configured;

  @override
  Future<DandanResult<List<DandanAnime>>> searchEpisodes(String anime) async {
    searched.add(anime);
    return const DandanResult.ok([
      DandanAnime(
        animeId: 10,
        animeTitle: _kTitle,
        typeDescription: 'TV',
        episodeCount: 1,
      ),
    ]);
  }

  @override
  Future<DandanResult<List<DandanEpisode>>> fetchBangumiEpisodes(
    int animeId,
  ) async =>
      const DandanResult.ok([
        DandanEpisode(episodeId: 501, episodeTitle: '第1话', episodeNumber: 1),
      ]);

  @override
  Future<DandanResult<List<Danmaku>>> fetchEpisodeComments(
    int episodeId, {
    int chConvert = 0,
  }) async {
    commentsCalls++;
    return const DandanResult.ok([
      Danmaku(
        timeSec: 1,
        mode: 1,
        fontSize: 25,
        color: 0xFFFFFFFF,
        text: '外部流弹幕',
        source: 'DanDanPlay',
      ),
    ]);
  }
}

void _installPlayer(WidgetTester tester, _PlayerRec rec, {int positionMs = 0}) {
  MockStreamHandlerEventSink? sink;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('bili_dash_player'),
    (call) async {
      switch (call.method) {
        case 'create':
          return 7;
        case 'getPosition':
          return positionMs;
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
        final media = (rec.failing || rec.failingUrls.contains(url))
            ? null
            : rec.media[url];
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
    VideoRuleService? ruleService,
    RuleDownloadService? downloads,
    ExternalStream? externalStream,
    int positionMs = 0,
    int streamPositionMs = 0,
    DandanApi? dandanApi,
    BiliApi? api,
  }) async {
    final rec = _PlayerRec();
    final sniff = _SniffRec();
    final http = _NoHttp();
    HttpOverrides.global = http;
    addTearDown(() => HttpOverrides.global = null);
    DownloadManager.debugOverride(_FakeManager());
    _installPlayer(tester, rec, positionMs: positionMs);
    _installSniffer(tester, sniff);
    _installBaseChannels(tester);
    await _pump(
      tester,
      PlayerPage(
        video: _video(),
        externalStream:
            externalStream ?? _stream(index: index, positionMs: streamPositionMs),
        ruleService: ruleService,
        ruleDownloads: downloads,
        dandanApi: dandanApi,
        // 假 API 默认拦下 searchVideo（自动匹配弹幕）等接口，不真的联网；
        // 外部流不该发任何真实 HTTP（http.calls 断言照旧）。
        api: api ?? _FakeApi(),
      ),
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

  // ==================== O2：跨源自动切换 ====================

  group('跨源自动切换（O2）', () {
    testWidgets('重嗅失败 → 跨源成功：切到目标源并保留位置', (tester) async {
      final fake = _FakeAltService([_altMatch()]);
      final (_, rec, sniff, http) = await mount(
        tester,
        ruleService: fake,
        positionMs: 42000,
      );
      sniff.failingUrls.add(_kEpisode1);
      sniff.media[_kAltEpisode1] = _kAltMedia1;

      _emit('onError', code: 4003, message: '解码失败');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode1, _kAltEpisode1],
          reason: '先重嗅当前集，失败后才嗅目标源那一集');
      expect(fake.workTitles, [_kTitle], reason: '用作品名搜其它源');
      expect(rec.dataSources, hasLength(2));
      expect(rec.last!['videoUrl'], _kAltMedia1);
      expect(rec.last!['positionMs'], 42000,
          reason: '跨源切换必须带当前 positionMs 续播');
      expect(http.calls, 0, reason: '假跨源服务不发网络请求');

      expect(find.textContaining('已自动切换到 $_kAltSource'), findsOneWidget);
      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('$_kAltSource · 线路 1'), findsOneWidget,
          reason: '源面板里的当前源名要更新');
    });

    testWidgets('跨源也失败 → 终局错误，不再尝试', (tester) async {
      final fake = _FakeAltService(const []);
      final (_, rec, sniff, _) = await mount(tester, ruleService: fake);
      sniff.failing = true;

      _emit('onError', code: 4003, message: '解码失败');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kEpisode1], reason: '跨源没有命中，就不该再嗅探');
      expect(fake.workTitles, hasLength(1), reason: '跨源只问一次，不无限重试');
      expect(rec.dataSources, hasLength(1), reason: '拿不到流就不再 setDataSource');
      expect(find.textContaining('重新解析也没拿到'), findsWidgets);
    });

    testWidgets('「换源…」列出候选源（名字 + 集数），点了就切', (tester) async {
      final fake = _FakeAltService([_altMatch()]);
      final (_, rec, sniff, _) = await mount(
        tester,
        ruleService: fake,
        positionMs: 9000,
      );
      sniff.failingUrls.add(_kEpisode1);
      sniff.media[_kAltEpisode1] = _kAltMedia1;

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('player-ext-switch-source')),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('player-ext-switch-source')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text(_kAltSource), findsOneWidget);
      expect(find.textContaining('1 集'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('player-ext-alternative-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(sniff.urls, [_kAltEpisode1]);
      expect(rec.dataSources, hasLength(2));
      expect(rec.last!['videoUrl'], _kAltMedia1);
      expect(rec.last!['positionMs'], 9000);
      expect(find.textContaining('已切换到 $_kAltSource'), findsOneWidget);
    });

    testWidgets('「换源…」没有候选时显示「没找到其它可用的源」', (tester) async {
      final fake = _FakeAltService(const []);
      await mount(tester, ruleService: fake);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('player-ext-switch-source')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('player-ext-no-alternative')),
          findsOneWidget);
      expect(find.text('没找到其它可用的源'), findsOneWidget);
      expect(fake.workTitles, [_kTitle]);
    });
  });

  // ==================== S 批：规则源观看历史 ====================

  group('规则源观看历史（S 批）', () {
    testWidgets('ExternalStream.positionMs 作为起播位置传给 setDataSource',
        (tester) async {
      final (_, rec, _, _) = await mount(tester, streamPositionMs: 42000);
      expect(rec.dataSources, hasLength(1));
      expect(rec.last!['positionMs'], 42000,
          reason: '从历史续播要按记录的 positionMs 起播');
    });

    testWidgets('退出播放页写入规则源历史（带 positionMs / durationMs / 集列表）',
        (tester) async {
      final (_, rec, _, _) = await mount(tester, positionMs: 42000);
      expect(rec.dataSources, hasLength(1));
      // onPrepared 报的 durationMs = 3000 已写进页面状态
      await tester.pump(const Duration(milliseconds: 50));

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final entries = await VideoRuleHistoryStore.instance.getAll();
      expect(entries, hasLength(1));
      final e = entries.single;
      expect(e.ruleId, _rule().id);
      expect(e.ruleName, _kSource);
      expect(e.workTitle, _kTitle);
      expect(e.episodeName, '第1集');
      expect(e.episodeIndex, 0);
      expect(e.episodeUrl, _kEpisode1);
      expect(e.episodes, hasLength(3));
      expect(e.episodes.last.url, _kEpisode3);
      expect(e.positionMs, 42000);
      expect(e.durationMs, 3000);
    });

    testWidgets('切集前保存旧集的观看位置', (tester) async {
      final (_, rec, _, _) = await mount(tester, positionMs: 33000);
      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_kEpisode3Item));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));
      expect(rec.last!['videoUrl'], _kMedia3);

      final entries = await VideoRuleHistoryStore.instance.getAll();
      final old = entries.where((e) => e.episodeUrl == _kEpisode1);
      expect(old, hasLength(1), reason: '切集前应把旧集写进历史');
      expect(old.single.positionMs, 33000);
      expect(old.single.episodeIndex, 0);
    });
  });

  // ==================== T 批：规则源离线下载 ====================

  group('规则源离线下载（T 批）', () {
    testWidgets('源面板有「下载本集」：点下载完成后提示「已下载：第1集」，再开显示已下载',
        (tester) async {
      final fake = _FakeRuleDownloads();
      final (_, _, sniff, http) = await mount(tester, downloads: fake);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('player-ext-download')), findsOneWidget);
      expect(find.text('下载本集'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('player-ext-download')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(fake.downloadCalls, 1);
      expect(fake.episodeUrls, [_kEpisode1]);
      expect(fake.streamUrls, [_kMedia1], reason: '下载用的就是当前正在播的流');
      expect(find.text('已下载：第1集'), findsOneWidget);
      expect(sniff.calls, 0, reason: '下载走播放页已掌握的直链，不重新嗅探');
      expect(http.calls, 0);

      // 再开源面板：入口文案变成「已下载」
      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('已下载'), findsOneWidget);
      expect(find.text('下载本集'), findsNothing);
    });

    testWidgets('切到第 2 集后再下载：用第 2 集当前流（不是首集残留地址）',
        (tester) async {
      final fake = _FakeRuleDownloads();
      await mount(tester, downloads: fake);

      // 源面板 → 点第 3 集（index 2，对应媒体 ep3.mp4）
      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(_kEpisode3Item));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('player-ext-download')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 300));

      expect(fake.downloadCalls, 1);
      expect(fake.episodeUrls, [_kEpisode3]);
      expect(fake.streamUrls, [_kMedia3],
          reason: '切集后下载必须用切过去的媒体地址');
      expect(find.text('已下载：第3集'), findsOneWidget);
    });

    testWidgets('下载中显示进度与取消；点取消后提示已取消', (tester) async {
      final fake = _FakeRuleDownloads(gated: true);
      await mount(tester, downloads: fake);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('player-ext-download')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.textContaining('下载中'), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, '取消'), findsOneWidget);

      await tester.tap(find.widgetWithText(SnackBarAction, '取消'));
      await tester.pump();
      fake.gate!.complete(RuleDownloadResult.cancelled());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(fake.cancelledAtCall, isTrue, reason: '取消按钮要透传到 isCancelled');
      expect(find.text('已取消下载'), findsOneWidget);
    });

    testWidgets('本地已下载 hls：直接播 file://，format=hls，headers 空，不发嗅探',
        (tester) async {
      final entry = RuleDownloadEntry(
        id: ruleDownloadEntryId(_rule().id, _kEpisode1),
        ruleId: _rule().id,
        ruleName: _kSource,
        workTitle: _kTitle,
        episodeName: '第1集',
        episodeIndex: 0,
        kind: 'hls',
        filePath: '/tmp/rule_cache/${_rule().id}/abc/index.m3u8',
        sizeBytes: 1024,
        durationMs: 3000,
        savedAt: DateTime(2026, 12, 15, 10),
        episodes: const [RuleEpisodeRef(name: '第1集', url: _kEpisode1)],
      );
      final (_, rec, sniff, http) =
          await mount(tester, externalStream: _localStream(entry));

      expect(rec.dataSources, hasLength(1));
      final args = rec.last!;
      expect(args['videoUrl'], Uri.file(entry.filePath).toString());
      expect(args['format'], 'hls');
      final headers = args['headers'];
      expect(headers == null || (headers as Map).isEmpty, isTrue,
          reason: '本地文件不带防盗链头');
      expect(sniff.calls, 0, reason: '本地播不该调用 RuleStreamResolver');
      expect(http.calls, 0);
    });
  });

  // ---- 弹弹play 弹幕源（v2.97.0）：外部流也能手动匹配弹幕 ----
  group('弹弹play 弹幕匹配（外部流）', () {
    testWidgets('源面板有「弹幕源：弹弹play 匹配…」入口；未配置凭据点按给提示',
        (tester) async {
      final dandan = _FakeDandanApi(configured: false);
      final (_, rec, _, http) = await mount(tester, dandanApi: dandan);
      expect(rec.dataSources, hasLength(1));

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final entry = find.byKey(const ValueKey('player-ext-dandan-match'));
      expect(entry, findsOneWidget);
      expect(find.text('弹幕源：弹弹play 匹配…'), findsOneWidget);

      await tester.ensureVisible(entry);
      await tester.pump();
      await tester.tap(entry);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(find.byType(DandanMatchSheet), findsNothing);
      expect(
        find.textContaining('请先在 个人 → 设置 → 弹幕源 填写 AppId / AppSecret'),
        findsOneWidget,
      );
      expect(dandan.searched, isEmpty);
      expect(dandan.commentsCalls, 0);
      expect(http.calls, 0, reason: '整个流程不该碰 B 站 HTTP');
    });

    testWidgets('匹配成功：弹幕写入 _danmaku 并显示，提示 + 记 ext 映射', (tester) async {
      final dandan = _FakeDandanApi(configured: true);
      final (_, _, _, http) = await mount(tester, dandanApi: dandan);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final entry = find.byKey(const ValueKey('player-ext-dandan-match'));
      await tester.ensureVisible(entry);
      await tester.pump();
      await tester.tap(entry);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // 自动按外部流作品标题搜一次
      expect(find.byType(DandanMatchSheet), findsOneWidget);
      expect(dandan.searched, [_kTitle]);
      await tester.tap(find.byKey(const ValueKey('dandan-anime-0')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byKey(const ValueKey('dandan-episode-0')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(dandan.commentsCalls, 1);
      expect(find.byType(DandanMatchSheet), findsNothing);
      expect(find.textContaining('已匹配 1 条弹幕（来自弹弹play）'), findsOneWidget);
      final overlay = tester.widget<DanmakuOverlay>(find.byType(DanmakuOverlay));
      expect(overlay.danmaku.map((d) => d.text).toList(), ['外部流弹幕']);
      expect(overlay.danmaku.single.source, 'DanDanPlay');

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kDandanMatchPrefsKey);
      expect(raw, isNotNull);
      expect(jsonDecode(raw!), {'ext:$_kEpisode1': 501});
      expect(http.calls, 0, reason: '弹弹play 走假服务，不发 B 站 HTTP');
    });
  });

  // ---- B 站按标题匹配弹幕（v2.99.0，AD 批）：不需要凭据的第二个弹幕源 ----
  group('B 站按标题匹配弹幕（外部流）', () {
    testWidgets('源面板有入口；不需要凭据直接打开，匹配成功写 ext 映射并显示',
        (tester) async {
      final api = _FakeApi()
        ..dmByCid[5001] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: 'B站匹配外部流弹幕',
            source: 'BiliBili',
          ),
        ];
      final (_, _, _, http) = await mount(tester, api: api);

      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final entry = find.byKey(const ValueKey('player-ext-bili-dm-match'));
      expect(entry, findsOneWidget);
      expect(find.text('弹幕源：B站匹配…'), findsOneWidget);
      expect(find.textContaining('填写 AppId'), findsNothing);

      await tester.ensureVisible(entry);
      await tester.pump();
      await tester.tap(entry);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      // 直接打开匹配弹层（不需要任何凭据），按外部流作品标题自动搜
      expect(find.byType(BiliDanmakuMatchSheet), findsOneWidget);
      expect(api.searched, ['media_bangumi:$_kTitle', 'media_ft:$_kTitle']);
      await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.tap(find.byKey(const ValueKey('bili-dm-episode-0')));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(api.danmakuCids, [5001]);
      expect(find.byType(BiliDanmakuMatchSheet), findsNothing);
      expect(find.textContaining('已匹配 1 条弹幕（来自 B 站）'), findsOneWidget);
      final overlay =
          tester.widget<DanmakuOverlay>(find.byType(DanmakuOverlay));
      expect(overlay.danmaku.map((d) => d.text).toList(), ['B站匹配外部流弹幕']);

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kBiliDmMatchPrefsKey);
      expect(raw, isNotNull);
      final saved =
          ((jsonDecode(raw!) as Map)['ext:$_kEpisode1'] as Map);
      expect(saved['seasonId'], 100);
      expect(saved['episodeCid'], 5001);
      expect(saved['subjectTitle'], _kTitle);
      expect(saved['episodeTitle'], '1 · 第一集');
      expect(http.calls, 0, reason: 'B 站匹配走假 API，不发真实 HTTP');
    });

    testWidgets('再次进入外部流同一集：bili_dm_match 映射自动命中', (tester) async {
      SharedPreferences.setMockInitialValues({
        kBiliDmMatchPrefsKey: jsonEncode({
          'ext:$_kEpisode1': {
            'seasonId': 100,
            'episodeCid': 5001,
            'subjectTitle': _kTitle,
            'episodeTitle': '1 · 第一集',
            'at': 1700000000000,
          },
        }),
        'danmaku:settings': jsonEncode({'enabled': true}),
      });
      final api = _FakeApi()
        ..dmByCid[5001] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: '外部流命中B站弹幕',
            source: 'BiliBili',
          ),
        ];
      final (_, _, _, http) = await mount(tester, api: api);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(api.danmakuCids, [5001],
          reason: '外部流没有 cid，直接用 bili_dm_match 映射的 episodeCid');
      final overlay =
          tester.widget<DanmakuOverlay>(find.byType(DanmakuOverlay));
      expect(overlay.danmaku.map((d) => d.text).toList(), ['外部流命中B站弹幕']);
      expect(http.calls, 0);
    });
  });

  // ---- AG 批：规则源外部流起播自动匹配弹幕 ----
  group('外部流自动匹配弹幕（AG 批）', () {
    testWidgets('默认开启 + 无映射：自动搜标题→取 cid→挂弹幕+存映射+提示',
        (tester) async {
      final api = _FakeApi()
        ..videoResults = const [
          SearchResult(
            bvid: 'BV1AUTODM01',
            title: _kTitle,
            cover: '',
            author: 'UP主',
            durationSec: 60,
            playCount: 9999,
            pubDate: 0,
          ),
        ]
        ..videoMetas['BV1AUTODM01'] = {
          'cid': 90001,
          'title': _kTitle,
          'pages': [
            {'cid': 90001, 'part': '正片'},
          ],
        }
        ..dmByCid[90001] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: '自动匹配弹幕',
            source: 'BiliBili',
          ),
        ];
      final (_, _, _, http) = await mount(tester, api: api);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(api.videoSearched, [_kTitle]);
      expect(api.videoMetaBvids, ['BV1AUTODM01']);
      expect(api.danmakuCids, [90001]);
      expect(http.calls, 0);
      expect(find.textContaining('已自动匹配弹幕（来自 B 站 · $_kTitle）'),
          findsOneWidget);
      final overlay =
          tester.widget<DanmakuOverlay>(find.byType(DanmakuOverlay));
      expect(overlay.danmaku.map((d) => d.text).toList(), ['自动匹配弹幕']);

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kBiliDmMatchPrefsKey);
      expect(raw, isNotNull);
      final saved = ((jsonDecode(raw!) as Map)['ext:$_kEpisode1'] as Map);
      expect(saved['seasonId'], 0);
      expect(saved['episodeCid'], 90001);
      expect(saved['subjectTitle'], _kTitle);
      expect(saved['episodeTitle'], '正片');
      expect(saved['bvid'], 'BV1AUTODM01');

      // 再多等一会儿不会重复自动匹配（每集只尝试一次）
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(api.videoSearched, [_kTitle]);
    });

    testWidgets('开关关 → 不自动搜、不挂弹幕', (tester) async {
      SharedPreferences.setMockInitialValues({
        'danmaku:settings': jsonEncode({'autoMatchDanmaku': false}),
      });
      final api = _FakeApi()
        ..videoResults = const [
          SearchResult(
            bvid: 'BV1AUTODM02',
            title: _kTitle,
            cover: '',
            author: 'UP主',
            durationSec: 60,
            playCount: 9999,
            pubDate: 0,
          ),
        ]
        ..videoMetas['BV1AUTODM02'] = {
          'cid': 90002,
          'title': _kTitle,
          'pages': [
            {'cid': 90002, 'part': '正片'},
          ],
        }
        ..dmByCid[90002] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: '不该自动挂的弹幕',
          ),
        ];
      await mount(tester, api: api);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(api.videoSearched, isEmpty, reason: '关掉开关不自动搜');
      expect(api.videoMetaBvids, isEmpty);
      expect(api.danmakuCids, isEmpty);
      expect(find.textContaining('已自动匹配弹幕'), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kBiliDmMatchPrefsKey), isNull);
    });

    testWidgets('已有 bili_dm_match 映射 → 不自动搜，按映射命中', (tester) async {
      SharedPreferences.setMockInitialValues({
        kBiliDmMatchPrefsKey: jsonEncode({
          'ext:$_kEpisode1': {
            'seasonId': 0,
            'episodeCid': 5001,
            'bvid': 'BV1OLD',
            'subjectTitle': _kTitle,
            'episodeTitle': '1 · 第一集',
            'at': 1700000000000,
          },
        }),
        'danmaku:settings': jsonEncode({'enabled': true}),
      });
      final api = _FakeApi()
        ..videoResults = const [
          SearchResult(
            bvid: 'BV1SHOULDNOT',
            title: _kTitle,
            cover: '',
            author: 'UP主',
            durationSec: 60,
            playCount: 9999,
            pubDate: 0,
          ),
        ]
        ..dmByCid[5001] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: '映射命中的弹幕',
          ),
        ];
      await mount(tester, api: api);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      expect(api.videoSearched, isEmpty, reason: '已有映射不自动搜');
      expect(api.videoMetaBvids, isEmpty);
      expect(api.danmakuCids, [5001]);
      final overlay =
          tester.widget<DanmakuOverlay>(find.byType(DanmakuOverlay));
      expect(overlay.danmaku.map((d) => d.text).toList(), ['映射命中的弹幕']);
      expect(find.textContaining('已自动匹配弹幕'), findsNothing);
    });

    testWidgets('切到下一集各自动匹配一次；切回来按映射命中不重复搜',
        (tester) async {
      final api = _FakeApi()
        ..videoResults = const [
          SearchResult(
            bvid: 'BV1TWOPAGE',
            title: _kTitle,
            cover: '',
            author: 'UP主',
            durationSec: 120,
            playCount: 9999,
            pubDate: 0,
          ),
        ]
        ..videoMetas['BV1TWOPAGE'] = {
          'cid': 91001,
          'title': _kTitle,
          'pages': [
            {'cid': 91001, 'part': '第1集'},
            {'cid': 91002, 'part': '第2集'},
          ],
        }
        ..dmByCid[91001] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: '第1集自动弹幕',
          ),
        ]
        ..dmByCid[91002] = const [
          Danmaku(
            timeSec: 1,
            mode: 1,
            fontSize: 25,
            color: 0xFFFFFFFF,
            text: '第2集自动弹幕',
          ),
        ];
      await mount(tester, api: api);
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(api.videoSearched, [_kTitle]);
      expect(api.danmakuCids, [91001]);
      expect(
        tester
            .widget<DanmakuOverlay>(find.byType(DanmakuOverlay))
            .danmaku
            .map((d) => d.text),
        ['第1集自动弹幕'],
      );

      // 切到第 2 集：按 pages[1].cid 再自动匹配一次
      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('player-ext-episode-1')));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(api.videoSearched, [_kTitle, _kTitle]);
      expect(api.danmakuCids, [91001, 91002]);
      expect(
        tester
            .widget<DanmakuOverlay>(find.byType(DanmakuOverlay))
            .danmaku
            .map((d) => d.text),
        ['第2集自动弹幕'],
      );

      // 切回第 1 集：已有 ext 映射 → 不重复搜，按映射拉 91001
      await tester.tap(find.byKey(_kSourceButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('player-ext-episode-0')));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(api.videoSearched, [_kTitle, _kTitle],
          reason: '切回第 1 集命中已有映射，不重复自动搜');
      expect(api.danmakuCids, [91001, 91002, 91001]);
      expect(
        tester
            .widget<DanmakuOverlay>(find.byType(DanmakuOverlay))
            .danmaku
            .map((d) => d.text),
        ['第1集自动弹幕'],
      );
    });
  });
}
