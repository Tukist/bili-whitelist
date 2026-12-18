// B 站按标题匹配弹幕弹层（v2.99.0，AD 批）widget 测试：
// - 自动按默认关键词搜索 → 条目列表 → 点条目看分集 → 点分集拉弹幕 →
//   onMatched 收到条目 / 分集 / 弹幕；底部来源说明可见；返回按钮回条目列表
// - 关闭（取消）不触发 onMatched
// - 空关键词给校验提示；搜索无结果 / 搜索失败 / 分集加载失败走深底状态视图
//   （失败可重试）；拉弹幕失败保留分集列表并给原因
//
// 全部走假 BiliApi，不访问真实 B 站网络。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/media_search_result.dart';
import 'package:bili_whitelist_app/models/search_result.dart';
import 'package:bili_whitelist_app/services/bili_danmaku_match.dart';
import 'package:bili_whitelist_app/theme/app_tokens.dart';
import 'package:bili_whitelist_app/widgets/bili_danmaku_match_sheet.dart';

class _FakeBiliApi extends BiliApi {
  final List<String> searchedKeywords = [];
  final List<String> videoSearched = [];
  final List<String> videoMetaBvids = [];
  int seasonsCalls = 0;
  final List<int> danmakuCids = [];

  List<MediaSearchResult> bangumi = const [];
  List<MediaSearchResult> film = const [];
  Object? searchThrows;

  /// 视频回退搜索（media 空时调用）：默认空结果。
  List<SearchResult> videos = const [];
  Object? videoSearchThrows;

  /// 视频信息（fetchVideoMeta，视频条目取单集 cid）。
  Map<String, Map<String, dynamic>> videoMetas = {};
  Object? videoMetaThrows;

  List<PgcEpisode> episodes = const [];
  Object? seasonThrows;

  List<Danmaku> comments = const [];
  Object? commentsThrows;

  @override
  Future<MediaSearchPageResult> searchMedia(
    String keyword, {
    required String searchType,
    int page = 1,
  }) async {
    searchedKeywords.add(keyword);
    final err = searchThrows;
    if (err != null) throw err;
    final list = searchType == MediaSearchTypes.bangumi ? bangumi : film;
    return MediaSearchPageResult(
      results: list,
      totalCount: list.length,
      hasMore: false,
    );
  }

  @override
  Future<SearchPageResult> searchVideo(
    String keyword, {
    int page = 1,
    String order = 'totalrank',
  }) async {
    videoSearched.add(keyword);
    final err = videoSearchThrows;
    if (err != null) throw err;
    return SearchPageResult(
      results: videos,
      totalCount: videos.length,
      hasMore: false,
    );
  }

  @override
  Future<Map<String, dynamic>> fetchVideoMeta(String bvid) async {
    videoMetaBvids.add(bvid);
    final err = videoMetaThrows;
    if (err != null) throw err;
    return videoMetas[bvid] ?? <String, dynamic>{};
  }

  @override
  Future<PgcSeason> fetchPgcSeason({int? epId, int? seasonId}) async {
    seasonsCalls++;
    final err = seasonThrows;
    if (err != null) throw err;
    return PgcSeason(
      title: '进击的巨人',
      cover: '',
      seasonId: seasonId ?? 0,
      episodes: episodes,
    );
  }

  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async {
    danmakuCids.add(cid);
    final err = commentsThrows;
    if (err != null) throw err;
    return comments;
  }
}

MediaSearchResult _subject(int seasonId, String title,
        {String typeLabel = '番剧', String indexShow = '全25话'}) =>
    MediaSearchResult(
      seasonId: seasonId,
      title: title,
      cover: '',
      typeLabel: typeLabel,
      badge: '',
      styles: '',
      indexShow: indexShow,
    );

PgcEpisode _ep(int cid, String title, {String longTitle = ''}) => PgcEpisode(
      epId: 1000 + cid,
      aid: 1,
      cid: cid,
      bvid: 'BV1TEST$cid',
      title: title,
      longTitle: longTitle,
      cover: '',
      durationSec: 120,
      pubTimeSec: 0,
      badge: '',
    );

Danmaku _dm(String text) => Danmaku(
      timeSec: 1,
      mode: 1,
      fontSize: 25,
      color: 0xFFFFFFFF,
      text: text,
    );

_FakeBiliApi _defaultApi() => _FakeBiliApi()
  ..bangumi = [_subject(100, '进击的巨人')]
  ..episodes = [
    _ep(5001, '1', longTitle: '致两千年后的你'),
    _ep(5002, '2', longTitle: '那一天'),
  ]
  ..comments = [_dm('弹幕一'), _dm('弹幕二')];

Future<void> _frames(WidgetTester tester, {int n = 8}) async {
  for (var i = 0; i < n; i++) {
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

/// 直接把弹层当页面挂载（不依赖 modal 路由；取消用例单独用 _openViaModal）。
Future<void> _pumpSheet(
  WidgetTester tester,
  _FakeBiliApi api, {
  String initialKeyword = '进击的巨人',
  required void Function(BiliDmSubject, BiliDmEpisode, List<Danmaku>) onMatched,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: BiliDanmakuMatchSheet(
          service: BiliDanmakuMatchService(api: api),
          initialKeyword: initialKeyword,
          onMatched: onMatched,
        ),
      ),
    ),
  ));
  await tester.pump();
  await _frames(tester, n: 4);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('三步流程：自动搜索 → 条目 → 分集 → 拉弹幕回调；来源说明可见', (tester) async {
    final api = _defaultApi();
    final matched = <String>[];
    await _pumpSheet(tester, api, onMatched: (s, e, c) {
      matched.add('${s.seasonId}/${e.cid}/${c.length}');
    });

    // 自动按默认关键词搜一次（条目已出；番剧 + 电影两个 searchType 各一次）
    expect(api.searchedKeywords, ['进击的巨人', '进击的巨人']);
    expect(find.byKey(const ValueKey('bili-dm-subject-0')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bili-dm-subject-0')),
        matching: find.text('进击的巨人'),
      ),
      findsOneWidget,
    );
    expect(find.text('番剧 · 全25话'), findsOneWidget);
    expect(find.byKey(kBiliDmMatchNoteKey), findsOneWidget);
    expect(find.text(kBiliDmMatchNoteText), findsOneWidget);

    // 点条目 → 分集列表
    await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
    await _pumpUntil(
        tester, () => find.byKey(const ValueKey('bili-dm-episode-0')).evaluate().isNotEmpty);
    expect(api.seasonsCalls, 1);
    expect(find.byKey(const ValueKey('bili-dm-episode-0')), findsOneWidget);
    expect(find.text('1 · 致两千年后的你'), findsOneWidget);
    expect(find.text('2 · 那一天'), findsOneWidget);

    // 点第 1 集 → 拉弹幕成功回调
    await tester.tap(find.byKey(const ValueKey('bili-dm-episode-0')));
    await _frames(tester, n: 6);

    expect(api.danmakuCids, [5001]);
    expect(matched, ['100/5001/2']);
  });

  testWidgets('返回按钮回到条目列表，可改关键词重新搜索（合并电影条目）', (tester) async {
    final api = _defaultApi()
      ..film = [_subject(300, '某电影', typeLabel: '电影', indexShow: '2020-01-01上映')];
    final matched = <String>[];
    await _pumpSheet(tester, api, onMatched: (s, e, c) {
      matched.add('${e.cid}');
    });

    await tester.enterText(
        find.byKey(kBiliDmMatchKeywordKey), '某电影');
    await tester.tap(find.byKey(kBiliDmMatchSearchKey));
    await _frames(tester, n: 4);

    expect(api.searchedKeywords,
        ['进击的巨人', '进击的巨人', '某电影', '某电影']);
    expect(find.byKey(const ValueKey('bili-dm-subject-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('bili-dm-subject-1')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bili-dm-subject-1')),
        matching: find.text('某电影'),
      ),
      findsOneWidget,
    );

    // 进分集再返回条目列表
    await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('bili-dm-episode-0')).evaluate().isNotEmpty);
    await tester.tap(find.byKey(kBiliDmMatchBackKey));
    await _frames(tester, n: 2);
    expect(find.byKey(const ValueKey('bili-dm-subject-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('bili-dm-episode-0')), findsNothing);
    expect(matched, isEmpty);
  });

  testWidgets('关闭（取消）弹层：不触发 onMatched', (tester) async {
    final api = _defaultApi();
    var called = false;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              key: const ValueKey('open-sheet'),
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => BiliDanmakuMatchSheet(
                    service: BiliDanmakuMatchService(api: api),
                    initialKeyword: '进击的巨人',
                    onMatched: (s, e, c) => called = true,
                  ),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('open-sheet')));
    await _frames(tester, n: 6);
    expect(find.byType(BiliDanmakuMatchSheet), findsOneWidget);

    await tester.tap(find.byKey(kBiliDmMatchCloseKey));
    await _frames(tester, n: 6);

    expect(find.byType(BiliDanmakuMatchSheet), findsNothing);
    expect(called, isFalse);
    expect(api.danmakuCids, isEmpty);
  });

  testWidgets('搜索空关键词 → 校验提示且不请求；搜索无结果 → 空态', (tester) async {
    final api = _defaultApi();
    await _pumpSheet(tester, api, initialKeyword: '', onMatched: (_, __, ___) {});

    // 初始关键词为空：不自动搜索，显示引导空态
    expect(api.searchedKeywords, isEmpty);
    expect(find.text('输入番剧或影视名称搜索'), findsOneWidget);

    // 空关键词点搜索 → 行内校验提示
    await tester.tap(find.byKey(kBiliDmMatchSearchKey));
    await _frames(tester, n: 2);
    expect(find.byKey(const ValueKey('bili-dm-match-hint')), findsOneWidget);
    expect(find.text('请输入番剧或影视名称'), findsOneWidget);
    expect(api.searchedKeywords, isEmpty);

    // 搜一个不存在的关键词 → 空态（media 空后回退视频搜索，仍为空 → 空态）
    api.bangumi = const [];
    await tester.enterText(find.byKey(kBiliDmMatchKeywordKey), '不存在');
    await tester.tap(find.byKey(kBiliDmMatchSearchKey));
    await _labels(tester, '没有搜到相关条目');
    expect(find.text('没有搜到相关条目'), findsOneWidget);
    expect(api.videoSearched, contains('不存在'));
  });

  testWidgets('media 搜不到时回退视频搜索：条目带「视频」标识 → 单集 → 回调',
      (tester) async {
    final api = _FakeBiliApi()
      ..bangumi = const []
      ..videos = const [
        SearchResult(
          bvid: 'BV1VIDEO001',
          title: '进击的巨人 解说',
          cover: '',
          author: '某UP主',
          durationSec: 300,
          playCount: 1000,
          pubDate: 0,
        ),
      ]
      ..videoMetas = {
        'BV1VIDEO001': {
          'cid': 88001,
          'title': '进击的巨人 解说',
          'pages': [
            {'cid': 88001, 'part': '正片'},
          ],
        },
      }
      ..comments = [_dm('视频弹幕一')];
    final matched = <String>[];
    await _pumpSheet(tester, api, onMatched: (s, e, c) {
      matched.add('${s.isVideo}/${s.seasonId}/${e.cid}/${e.title}/${c.length}');
    });

    expect(api.videoSearched, ['进击的巨人']);
    expect(find.byKey(const ValueKey('bili-dm-subject-0')), findsOneWidget);
    expect(find.text('进击的巨人 解说'), findsOneWidget);
    expect(find.text('视频 · 某UP主'), findsOneWidget, reason: '视频来源有「视频」标识');

    // 点条目 → 走 fetchVideoMeta 取单集
    await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('bili-dm-episode-0')).evaluate().isNotEmpty);
    expect(api.videoMetaBvids, ['BV1VIDEO001']);
    expect(api.seasonsCalls, 0, reason: '视频条目不走 fetchPgcSeason');
    expect(find.text('正片'), findsOneWidget);

    // 点单集 → 拉弹幕回调
    await tester.tap(find.byKey(const ValueKey('bili-dm-episode-0')));
    await _frames(tester, n: 6);
    expect(api.danmakuCids, [88001]);
    expect(matched, ['true/0/88001/正片/1']);
  });

  testWidgets('搜索失败 → AppErrorView 错误原因；重试后可恢复', (tester) async {
    final api = _defaultApi()
      ..searchThrows =
          const BiliApiException(code: -412, message: '搜索接口被风控拦截，请稍后再搜');
    await _pumpSheet(tester, api, onMatched: (_, __, ___) {});

    expect(find.byKey(kBiliDmMatchErrorKey), findsOneWidget);
    expect(find.text('搜索接口被风控拦截，请稍后再搜'), findsOneWidget);

    // 恢复后点重试
    api.searchThrows = null;
    await tester.tap(find.text('重试'));
    await _frames(tester, n: 6);
    expect(find.byKey(const ValueKey('bili-dm-subject-0')), findsOneWidget);
  });

  testWidgets('分集加载失败 → AppErrorView；重试成功显示分集', (tester) async {
    final api = _defaultApi()
      ..seasonThrows =
          const BiliApiException(code: -404, message: '剧集不存在或已下架');
    await _pumpSheet(tester, api, onMatched: (_, __, ___) {});

    await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
    await _labels(tester, '剧集不存在或已下架');
    expect(find.byKey(kBiliDmMatchErrorKey), findsOneWidget);
    expect(find.text('剧集不存在或已下架'), findsOneWidget);

    api.seasonThrows = null;
    await tester.tap(find.text('重试'));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('bili-dm-episode-0')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('bili-dm-episode-0')), findsOneWidget);
  });

  testWidgets('拉弹幕为空 / 失败：保留分集列表并显示原因，不回调 onMatched', (tester) async {
    final api = _defaultApi()..comments = const [];
    var called = false;
    await _pumpSheet(tester, api, onMatched: (_, __, ___) => called = true);

    await tester.tap(find.byKey(const ValueKey('bili-dm-subject-0')));
    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('bili-dm-episode-0')).evaluate().isNotEmpty);
    await tester.tap(find.byKey(const ValueKey('bili-dm-episode-0')));
    await _frames(tester, n: 6);

    expect(called, isFalse);
    expect(find.byKey(kBiliDmMatchErrorKey), findsOneWidget);
    expect(find.text(kBiliDmNoCommentsMessage), findsOneWidget);
    expect(find.byKey(const ValueKey('bili-dm-episode-0')), findsOneWidget,
        reason: '失败后仍留在分集列表，可换一集再试');

    // 换成网络异常 → 可读网络文案
    api.commentsThrows =
        BiliApiException(code: -500, message: 'B 站弹幕接口异常，请稍后再试');
    await tester.tap(find.byKey(const ValueKey('bili-dm-episode-1')));
    await _frames(tester, n: 6);
    expect(find.text('B 站弹幕接口异常，请稍后再试'), findsOneWidget);
    expect(called, isFalse);
  });

  testWidgets('弹层背景是播放页深色（与 dandan 匹配弹层一致），文字用浅墨', (tester) async {
    final api = _defaultApi();
    await _pumpSheet(tester, api, onMatched: (_, __, ___) {});

    // 根 Material 底色 == dandan 宿主弹层的 0xFF202023（不随浅色主题变白）
    final material =
        tester.widget<Material>(find.byKey(kBiliDmMatchSheetKey));
    expect(material.color, kBiliDmMatchSheetBg);
    expect(material.color, const Color(0xFF202023));

    // 深底上的标题 / 条目文字 = 纸白（kPlayerOn），不是浅色墨
    final title = tester.widget<Text>(find.text('从 B 站匹配弹幕'));
    expect(title.style?.color, kPlayerOn);
    final subject = tester.widget<Text>(find.descendant(
      of: find.byKey(const ValueKey('bili-dm-subject-0')),
      matching: find.text('进击的巨人'),
    ));
    expect(subject.style?.color, kPlayerOn);
  });
}

/// 等某段文案出现（深底状态视图首帧后渲染）。
Future<void> _labels(WidgetTester tester, String text) async {
  await _pumpUntil(tester, () => find.text(text).evaluate().isNotEmpty);
  await _frames(tester, n: 2);
}
