// B 站按标题匹配弹幕服务 + 匹配记忆（v2.99.0，AD 批）单元测试：
// - 服务：searchMedia（media_bangumi + media_ft 合并去重、单边失败不阻塞、
//   两边都失败按错误类型给可读原因、空关键词不请求）、fetchPgcSeason 分集
//   映射（cid / 标题拼接 / 脏条目过滤 / 空分集）、fetchDanmaku 拉弹幕
//   （空列表归 empty、异常折成可读错误，永不抛）
// - 存储：prefs `bili_dm_match` 读写往返（cid: / ext: 两种媒体键）、同键覆盖
//   移到最新、上限 300 丢最旧、坏 JSON / 坏条目容错、非法 id 不写
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/api/bilibili_api.dart';
import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/danmaku_settings.dart';
import 'package:bili_whitelist_app/models/media_search_result.dart';
import 'package:bili_whitelist_app/models/search_result.dart';
import 'package:bili_whitelist_app/services/bili_danmaku_match.dart';

MediaSearchResult _media(
  int seasonId,
  String title, {
  String cover = '',
  String typeLabel = '',
  String indexShow = '',
}) =>
    MediaSearchResult(
      seasonId: seasonId,
      title: title,
      cover: cover,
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

SearchResult _videoResult(
  String bvid,
  String title, {
  String author = 'UP主',
  String cover = '',
  int playCount = 100,
}) =>
    SearchResult(
      bvid: bvid,
      title: title,
      cover: cover,
      author: author,
      durationSec: 60,
      playCount: playCount,
      pubDate: 0,
    );

/// 假 BiliApi：只覆盖本批用到的方法，记录调用。
class _FakeBiliApi extends BiliApi {
  final List<String> searchedTypes = [];
  final List<String> searchedKeywords = [];
  final List<int> episodeSeasonIds = [];
  final List<int> danmakuCids = [];
  final List<String> videoSearchKeywords = [];
  final List<String> videoMetaBvids = [];

  Map<String, MediaSearchPageResult> searchResults = {};
  Map<String, Object> searchThrows = {};
  Map<int, PgcSeason> seasons = {};
  Map<int, Object> seasonThrows = {};
  Map<int, List<Danmaku>> comments = {};
  Map<int, Object> commentThrows = {};

  /// 视频回退搜索（searchVideo）：默认空结果；可设结果 / 抛错。
  List<SearchResult> videoResults = const [];
  Object? videoSearchThrows;

  /// 视频信息（fetchVideoMeta）：bvid → data 对象；可设抛错。
  Map<String, Map<String, dynamic>> videoMetas = {};
  Map<String, Object> videoMetaThrows = {};

  @override
  Future<MediaSearchPageResult> searchMedia(
    String keyword, {
    required String searchType,
    int page = 1,
  }) async {
    searchedKeywords.add(keyword);
    searchedTypes.add(searchType);
    final err = searchThrows[searchType];
    if (err != null) throw err;
    return searchResults[searchType] ??
        const MediaSearchPageResult(results: [], totalCount: 0, hasMore: false);
  }

  @override
  Future<SearchPageResult> searchVideo(
    String keyword, {
    int page = 1,
    String order = 'totalrank',
  }) async {
    videoSearchKeywords.add(keyword);
    final err = videoSearchThrows;
    if (err != null) throw err;
    return SearchPageResult(
      results: videoResults,
      totalCount: videoResults.length,
      hasMore: false,
    );
  }

  @override
  Future<Map<String, dynamic>> fetchVideoMeta(String bvid) async {
    videoMetaBvids.add(bvid);
    final err = videoMetaThrows[bvid];
    if (err != null) throw err;
    return videoMetas[bvid] ?? <String, dynamic>{};
  }

  @override
  Future<PgcSeason> fetchPgcSeason({int? epId, int? seasonId}) async {
    episodeSeasonIds.add(seasonId ?? 0);
    final err = seasonThrows[seasonId];
    if (err != null) throw err;
    return seasons[seasonId] ??
        const PgcSeason(title: '', cover: '', seasonId: 0, episodes: []);
  }

  @override
  Future<List<Danmaku>> fetchDanmaku(int cid) async {
    danmakuCids.add(cid);
    final err = commentThrows[cid];
    if (err != null) throw err;
    return comments[cid] ?? const [];
  }
}

BiliDanmakuMatch _match(int seasonId, int cid,
        {String subject = '番组', String ep = '第1话', int at = 0}) =>
    BiliDanmakuMatch(
      seasonId: seasonId,
      episodeCid: cid,
      episodeTitle: ep,
      subjectTitle: subject,
      at: at,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('BiliDanmakuMatchService.searchSubjects', () {
    test('合并 media_bangumi + media_ft，按 seasonId 去重保序，字段映射', () async {
      final api = _FakeBiliApi()
        ..searchResults = {
          MediaSearchTypes.bangumi: MediaSearchPageResult(
            results: [
              _media(100, '进击的巨人',
                  cover: 'https://i0.hdslb.com/a.jpg',
                  typeLabel: '番剧',
                  indexShow: '全25话'),
              _media(200, '重复条目'),
            ],
            totalCount: 2,
            hasMore: false,
          ),
          MediaSearchTypes.film: MediaSearchPageResult(
            results: [
              _media(200, '重复条目'),
              _media(300, '某电影', typeLabel: '电影', indexShow: '2020-01-01上映'),
            ],
            totalCount: 2,
            hasMore: false,
          ),
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.searchSubjects('  进击的巨人  ');

      expect(res.ok, isTrue);
      expect(res.error, BiliDmErrorKind.none);
      expect(api.searchedKeywords, ['进击的巨人', '进击的巨人']);
      expect(api.searchedTypes,
          [MediaSearchTypes.bangumi, MediaSearchTypes.film]);
      final list = res.data!;
      expect(list.map((s) => s.seasonId).toList(), [100, 200, 300]);
      expect(list[0].subjectTitle, '进击的巨人');
      expect(list[0].cover, 'https://i0.hdslb.com/a.jpg');
      expect(list[0].typeLabel, '番剧');
      expect(list[0].indexShow, '全25话');
      expect(list[2].subjectTitle, '某电影');
      expect(list[2].typeLabel, '电影');
    });

    test('单个 searchType 失败不阻塞另一个（只回成功那边的结果）', () async {
      final api = _FakeBiliApi()
        ..searchThrows = {
          MediaSearchTypes.bangumi: const BiliApiException(code: -412, message: '被风控'),
        }
        ..searchResults = {
          MediaSearchTypes.film: MediaSearchPageResult(
            results: [_media(300, '某电影')],
            totalCount: 1,
            hasMore: false,
          ),
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.searchSubjects('电影');

      expect(res.ok, isTrue);
      expect(res.data!.map((s) => s.subjectTitle).toList(), ['某电影']);
    });

    test('两个 searchType 都失败：返回可读错误（api / network 分类）', () async {
      final api = _FakeBiliApi()
        ..searchThrows = {
          MediaSearchTypes.bangumi:
              const BiliApiException(code: -412, message: '搜索接口被风控拦截，请稍后再搜'),
          MediaSearchTypes.film:
              const BiliApiException(code: -1200, message: '被降级过滤'),
        };
      final service = BiliDanmakuMatchService(api: api);
      final res = await service.searchSubjects('x');
      expect(res.ok, isFalse);
      expect(res.error, BiliDmErrorKind.api);
      expect(res.message, '搜索接口被风控拦截，请稍后再搜');

      final api2 = _FakeBiliApi();
      final dio = DioException(
        requestOptions: RequestOptions(path: '/x'),
      );
      api2.searchThrows = {
        MediaSearchTypes.bangumi: dio,
        MediaSearchTypes.film: dio,
      };
      final res2 =
          await BiliDanmakuMatchService(api: api2).searchSubjects('x');
      expect(res2.ok, isFalse);
      expect(res2.error, BiliDmErrorKind.network);
      expect(res2.message, '网络错误，请检查网络后重试');

      // 非接口异常也折成可读错误，不抛
      api2.searchThrows = {
        MediaSearchTypes.bangumi: StateError('boom'),
        MediaSearchTypes.film: StateError('boom'),
      };
      final res3 =
          await BiliDanmakuMatchService(api: api2).searchSubjects('x');
      expect(res3.ok, isFalse);
      expect(res3.message, isNotEmpty);
    });

    test('空关键词不请求接口；两边都空 → empty 错误（新增视频回退后）', () async {
      final api = _FakeBiliApi();
      final service = BiliDanmakuMatchService(api: api);

      final empty = await service.searchSubjects('   ');
      expect(empty.ok, isTrue);
      expect(empty.data, isEmpty);
      expect(api.searchedTypes, isEmpty);
      expect(api.videoSearchKeywords, isEmpty, reason: '空关键词也不走视频回退');

      // AF 批行为变化：media 空后回退视频搜索，两边都空不再返回 ok 空列表，
      // 而是归 empty 错误（弹层把 empty 当空态渲染，文案仍是「没有搜到相关条目」）。
      final none = await service.searchSubjects('不存在的番');
      expect(none.ok, isFalse);
      expect(none.error, BiliDmErrorKind.empty);
      expect(none.message, isNotEmpty);
      expect(api.searchedTypes,
          [MediaSearchTypes.bangumi, MediaSearchTypes.film]);
      expect(api.videoSearchKeywords, ['不存在的番']);
    });

    test('media 搜索为空 → 回退 searchVideo，视频结果映射为视频条目', () async {
      final api = _FakeBiliApi()
        ..videoResults = [
          _videoResult('BV1VIDEO001', '进击的巨人 第一集',
              author: '某UP主', cover: 'https://i0.hdslb.com/v.jpg'),
          _videoResult('', '无 bvid 脏条目'),
        ];
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.searchSubjects('  进击的巨人  ');

      expect(res.ok, isTrue);
      expect(api.searchedTypes,
          [MediaSearchTypes.bangumi, MediaSearchTypes.film]);
      expect(api.videoSearchKeywords, ['进击的巨人']);
      final list = res.data!;
      expect(list, hasLength(1));
      final video = list.single;
      expect(video.isVideo, isTrue);
      expect(video.bvid, 'BV1VIDEO001');
      expect(video.seasonId, 0, reason: '视频条目用 0 哨兵');
      expect(video.subjectTitle, '进击的巨人 第一集');
      expect(video.typeLabel, '视频');
      expect(video.indexShow, '某UP主');
      expect(video.cover, 'https://i0.hdslb.com/v.jpg');
    });

    test('media 有结果时不调 searchVideo（保持原行为）', () async {
      final api = _FakeBiliApi()
        ..searchResults = {
          MediaSearchTypes.bangumi: MediaSearchPageResult(
            results: [_media(100, '进击的巨人')],
            totalCount: 1,
            hasMore: false,
          ),
        }
        ..videoResults = [_videoResult('BV1SHOULDNOT', '不该出现')];
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.searchSubjects('进击的巨人');

      expect(res.ok, isTrue);
      expect(res.data!.map((s) => s.subjectTitle).toList(), ['进击的巨人']);
      expect(res.data!.single.isVideo, isFalse);
      expect(api.videoSearchKeywords, isEmpty, reason: 'media 有结果不回退视频');
    });

    test('media 全失败且视频回退也空 → 仍返回 media 失败原因', () async {
      final api = _FakeBiliApi()
        ..searchThrows = {
          MediaSearchTypes.bangumi:
              const BiliApiException(code: -412, message: '搜索接口被风控拦截，请稍后再搜'),
          MediaSearchTypes.film:
              const BiliApiException(code: -412, message: '搜索接口被风控拦截，请稍后再搜'),
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.searchSubjects('x');

      expect(res.ok, isFalse);
      expect(res.error, BiliDmErrorKind.api);
      expect(res.message, '搜索接口被风控拦截，请稍后再搜');
      expect(api.videoSearchKeywords, ['x'], reason: 'media 空也会回退视频');
    });

    test('media 空且视频回退抛错 → 返回视频失败原因', () async {
      final api = _FakeBiliApi()
        ..videoSearchThrows =
            const BiliApiException(code: -412, message: '搜索接口被风控拦截，请稍后再搜');
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.searchSubjects('x');

      expect(res.ok, isFalse);
      expect(res.error, BiliDmErrorKind.api);
      expect(res.message, '搜索接口被风控拦截，请稍后再搜');
    });
  });

  group('BiliDanmakuMatchService.fetchEpisodes', () {
    test('映射 PgcSeason 分集：cid / 标题拼接 / 序号 / 过滤 cid<=0', () async {
      final api = _FakeBiliApi()
        ..seasons = {
          100: PgcSeason(
            title: '进击的巨人',
            cover: '',
            seasonId: 100,
            episodes: [
              _ep(5001, '1', longTitle: '致两千年后的你'),
              _ep(0, '2', longTitle: '脏条目'),
              _ep(5002, '3'),
              _ep(5003, '', longTitle: '只有副标题'),
              _ep(5004, ''),
            ],
          ),
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.fetchEpisodes(seasonId: 100);

      expect(api.episodeSeasonIds, [100]);
      expect(res.ok, isTrue);
      final eps = res.data!;
      expect(eps.map((e) => e.cid).toList(), [5001, 5002, 5003, 5004]);
      expect(eps[0].title, '1 · 致两千年后的你');
      expect(eps[0].index, 1);
      expect(eps[1].title, '3');
      expect(eps[1].index, 2);
      expect(eps[2].title, '只有副标题');
      expect(eps[2].index, 3);
      expect(eps[3].title, '第 4 集', reason: '标题全空按序号兜底');
    });

    test('没有可用分集 → empty；接口异常 → 可读错误', () async {
      final api = _FakeBiliApi()
        ..seasons = {
          100: const PgcSeason(
              title: '', cover: '', seasonId: 100, episodes: []),
        }
        ..seasonThrows = {
          404: const BiliApiException(code: -404, message: '剧集不存在或已下架'),
        };
      final service = BiliDanmakuMatchService(api: api);

      final empty = await service.fetchEpisodes(seasonId: 100);
      expect(empty.ok, isFalse);
      expect(empty.error, BiliDmErrorKind.empty);
      expect(empty.message, '这个条目没有可用的分集');

      final bad = await service.fetchEpisodes(seasonId: 404);
      expect(bad.ok, isFalse);
      expect(bad.error, BiliDmErrorKind.api);
      expect(bad.message, '剧集不存在或已下架');

      final invalid = await service.fetchEpisodes(seasonId: 0);
      expect(invalid.ok, isFalse);
      expect(invalid.error, BiliDmErrorKind.empty);
      expect(api.episodeSeasonIds, [100, 404], reason: '非法 seasonId 不请求');
    });

    test('视频回退条目（bvid）：fetchVideoMeta 取 cid → 单集；pages[0] 兜底', () async {
      final api = _FakeBiliApi()
        ..videoMetas = {
          'BV1VIDEO001': {
            'cid': 88001,
            'title': '进击的巨人 第一集',
            'pages': [
              {'cid': 88001, 'part': '正片'},
            ],
          },
          'BV1PAGESONLY': {
            'title': '',
            'pages': [
              {'cid': 88002, 'part': ''},
            ],
          },
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.fetchEpisodes(seasonId: 0, bvid: 'BV1VIDEO001');
      expect(res.ok, isTrue);
      expect(api.videoMetaBvids, ['BV1VIDEO001']);
      expect(api.episodeSeasonIds, isEmpty, reason: '视频条目不走 fetchPgcSeason');
      final ep = res.data!.single;
      expect(ep.cid, 88001);
      expect(ep.title, '正片');
      expect(ep.index, 1);

      final fallback =
          await service.fetchEpisodes(seasonId: 0, bvid: 'BV1PAGESONLY');
      expect(fallback.ok, isTrue);
      expect(fallback.data!.single.cid, 88002);
      expect(fallback.data!.single.title, '正片');
    });

    test('视频条目 fetchVideoMeta 失败 / 无 cid → 可读错误，不抛', () async {
      final api = _FakeBiliApi()
        ..videoMetaThrows = {
          'BV1ERR': const BiliApiException(code: -404, message: '视频不存在或已下架'),
        }
        ..videoMetas = {
          'BV1NOCID': {'title': '没有 cid', 'pages': []},
        };
      final service = BiliDanmakuMatchService(api: api);

      final err = await service.fetchEpisodes(seasonId: 0, bvid: 'BV1ERR');
      expect(err.ok, isFalse);
      expect(err.error, BiliDmErrorKind.api);
      expect(err.message, '视频不存在或已下架');

      final noCid = await service.fetchEpisodes(seasonId: 0, bvid: 'BV1NOCID');
      expect(noCid.ok, isFalse);
      expect(noCid.error, BiliDmErrorKind.empty);
      expect(noCid.message, isNotEmpty);
    });
  });

  group('BiliDanmakuMatchService.fetchComments', () {
    test('成功返回弹幕（不可变列表），复用 fetchDanmaku(cid)', () async {
      final api = _FakeBiliApi()
        ..comments = {
          5001: [_dm('第一条'), _dm('第二条')],
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.fetchComments(cid: 5001);

      expect(api.danmakuCids, [5001]);
      expect(res.ok, isTrue);
      expect(res.data!.map((d) => d.text).toList(), ['第一条', '第二条']);
      expect(() => res.data!.add(_dm('x')), throwsUnsupportedError);
    });

    test('空列表 → empty「这一集没有弹幕」；异常 → 可读错误且永不抛', () async {
      final api = _FakeBiliApi()
        ..commentThrows = {
          5002: const BiliApiException(code: -400, message: '弹幕接口拒绝'),
          5003: DioException(requestOptions: RequestOptions(path: '/dm')),
          5004: StateError('boom'),
        };
      final service = BiliDanmakuMatchService(api: api);

      final empty = await service.fetchComments(cid: 5001);
      expect(empty.ok, isFalse);
      expect(empty.error, BiliDmErrorKind.empty);
      expect(empty.message, kBiliDmNoCommentsMessage);

      final apiErr = await service.fetchComments(cid: 5002);
      expect(apiErr.ok, isFalse);
      expect(apiErr.error, BiliDmErrorKind.api);
      expect(apiErr.message, '弹幕接口拒绝');

      final netErr = await service.fetchComments(cid: 5003);
      expect(netErr.ok, isFalse);
      expect(netErr.error, BiliDmErrorKind.network);
      expect(netErr.message, '网络错误，请检查网络后重试');

      final otherErr = await service.fetchComments(cid: 5004);
      expect(otherErr.ok, isFalse);
      expect(otherErr.message, isNotEmpty);

      final badCid = await service.fetchComments(cid: 0);
      expect(badCid.ok, isFalse);
      expect(badCid.error, BiliDmErrorKind.empty);
      expect(api.danmakuCids, [5001, 5002, 5003, 5004],
          reason: '非法 cid 不请求');
    });
  });

  group('匹配记忆（prefs `bili_dm_match`）', () {
    test('保存 → 读回全字段（cid: / ext: 两种媒体键）；原始 JSON 形态正确', () async {
      expect(await loadBiliDanmakuMatch('cid:1001'), isNull);

      final saved = await saveBiliDanmakuMatch(
        'cid:1001',
        _match(253, 1027, subject: '星际牛仔', ep: '1 · 小行星蓝调', at: 1700000000000),
      );
      expect(saved, isTrue);
      final got = await loadBiliDanmakuMatch('cid:1001');
      expect(got, isNotNull);
      expect(got!.seasonId, 253);
      expect(got.episodeCid, 1027);
      expect(got.subjectTitle, '星际牛仔');
      expect(got.episodeTitle, '1 · 小行星蓝调');
      expect(got.at, 1700000000000);

      await saveBiliDanmakuMatch(
        'ext:http://127.0.0.1:8080/play/1',
        _match(99, 2001, subject: '外部番', ep: '第2集'),
      );
      final ext = await loadBiliDanmakuMatch('ext:http://127.0.0.1:8080/play/1');
      expect(ext!.episodeCid, 2001);
      expect(ext.at, greaterThan(0), reason: 'at=0 时保存自动补当前时间');

      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString(kBiliDmMatchPrefsKey)!) as Map;
      expect(raw.keys.toSet(), {
        'cid:1001',
        'ext:http://127.0.0.1:8080/play/1',
      });
      final entry = raw['cid:1001'] as Map;
      expect(entry['seasonId'], 253);
      expect(entry['episodeCid'], 1027);
      expect(entry['subjectTitle'], '星际牛仔');
      expect(entry['episodeTitle'], '1 · 小行星蓝调');
      expect(entry['at'], 1700000000000);
    });

    test('同键覆盖只留一份并移到最后（最新）；空键 / 非法 id 不写入', () async {
      await saveBiliDanmakuMatch('cid:1', _match(1, 10, subject: '旧'));
      await saveBiliDanmakuMatch('cid:2', _match(2, 20, subject: '二'));
      await saveBiliDanmakuMatch('cid:1', _match(3, 30, subject: '新'));

      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString(kBiliDmMatchPrefsKey)!) as Map;
      expect(raw.keys.toList(), ['cid:2', 'cid:1']);
      final got = await loadBiliDanmakuMatch('cid:1');
      expect(got!.seasonId, 3);
      expect(got.episodeCid, 30);
      expect(got.subjectTitle, '新');

      expect(await saveBiliDanmakuMatch('', _match(4, 40)), isFalse);
      expect(await saveBiliDanmakuMatch('cid:9', _match(0, 40)), isFalse);
      expect(await saveBiliDanmakuMatch('cid:9', _match(9, 0)), isFalse);
      expect(await loadBiliDanmakuMatch(''), isNull);
      final still = jsonDecode(prefs.getString(kBiliDmMatchPrefsKey)!) as Map;
      expect(still.keys.toSet(), {'cid:2', 'cid:1'});
    });

    test('上限 300：写入 305 条丢最旧，只留最后 300 条', () async {
      for (var i = 0; i < 305; i++) {
        await saveBiliDanmakuMatch('cid:$i', _match(1000 + i, 2000 + i));
      }
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString(kBiliDmMatchPrefsKey)!) as Map;
      expect(raw.length, kBiliDmMatchMaxEntries);
      for (var i = 0; i < 5; i++) {
        expect(await loadBiliDanmakuMatch('cid:$i'), isNull,
            reason: '最旧的 5 条被淘汰');
      }
      expect(await loadBiliDanmakuMatch('cid:5'), isNotNull);
      expect((await loadBiliDanmakuMatch('cid:304'))!.episodeCid, 2304);
    });

    test('坏 JSON / 非对象 / 坏条目容错；保存时过滤旧坏条目', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        kBiliDmMatchPrefsKey: '{not json',
      });
      expect(await loadBiliDanmakuMatch('cid:1'), isNull);
      expect(await saveBiliDanmakuMatch('cid:1', _match(1, 10)), isTrue);
      expect((await loadBiliDanmakuMatch('cid:1'))!.episodeCid, 10,
          reason: '旧数据损坏时以本次写入为准');

      SharedPreferences.setMockInitialValues(<String, Object>{
        kBiliDmMatchPrefsKey: jsonEncode({
          'cid:good': {
            'seasonId': 1,
            'episodeCid': 2,
            'subjectTitle': '好',
            'episodeTitle': '第1话',
            'at': 123,
          },
          'cid:bad-no-ids': {'subjectTitle': '缺 id'},
          'cid:bad-zero': {'seasonId': 0, 'episodeCid': 5},
          'cid:bad-str': 'not a map',
          'cid:num-str': {
            'seasonId': '7',
            'episodeCid': '8',
            'at': '9',
            'subjectTitle': 123,
          },
          'cid:list': [1, 2, 3],
        }),
      });
      expect((await loadBiliDanmakuMatch('cid:good'))!.episodeCid, 2);
      expect(await loadBiliDanmakuMatch('cid:bad-no-ids'), isNull);
      expect(await loadBiliDanmakuMatch('cid:bad-zero'), isNull);
      expect(await loadBiliDanmakuMatch('cid:bad-str'), isNull);
      expect(await loadBiliDanmakuMatch('cid:list'), isNull);
      final numStr = await loadBiliDanmakuMatch('cid:num-str');
      expect(numStr!.seasonId, 7);
      expect(numStr.episodeCid, 8);
      expect(numStr.at, 9);
      expect(numStr.subjectTitle, '', reason: '非字符串标题归一成空串');

      await saveBiliDanmakuMatch('cid:new', _match(5, 6));
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonDecode(prefs.getString(kBiliDmMatchPrefsKey)!) as Map;
      expect(raw.keys.toSet(), {'cid:good', 'cid:num-str', 'cid:new'},
          reason: '保存时坏条目被过滤掉');
    });

    test('视频回退条目（seasonId=0 + bvid）可保存读回；无 bvid 的 0 仍拒绝', () async {
      const videoMatch = BiliDanmakuMatch(
        seasonId: 0,
        episodeCid: 88001,
        bvid: 'BV1VIDEO001',
        subjectTitle: '视频标题',
        episodeTitle: '正片',
        at: 1700000000000,
      );
      expect(await saveBiliDanmakuMatch('cid:2001', videoMatch), isTrue);
      final got = await loadBiliDanmakuMatch('cid:2001');
      expect(got, isNotNull);
      expect(got!.seasonId, 0);
      expect(got.episodeCid, 88001);
      expect(got.bvid, 'BV1VIDEO001');
      expect(got.subjectTitle, '视频标题');
      expect(got.episodeTitle, '正片');

      expect(
        await saveBiliDanmakuMatch(
            'cid:2002', const BiliDanmakuMatch(seasonId: 0, episodeCid: 1)),
        isFalse,
      );
    });
  });

  // ---- AG 批：自动匹配（标题归一化 / 高置信选择 / autoMatch 服务） ----
  group('normalizeDanmakuTitle / pickBestBiliVideoForDanmaku（AG 批）', () {
    test('标题归一化：去空白 / 全半角 / 小写 / 去装饰，保留中英文数字', () {
      expect(normalizeDanmakuTitle('  《进击的巨人》 第1季 '), '进击的巨人');
      expect(normalizeDanmakuTitle('进击的巨人 Season 2'), '进击的巨人');
      expect(normalizeDanmakuTitle('【官方】某作（全集）'), '某作');
      expect(normalizeDanmakuTitle('Re:ZERO  -Starting Life-'),
          'rezerostartinglife');
      expect(normalizeDanmakuTitle('ＡＢＣ１２３'), 'abc123');
      expect(normalizeDanmakuTitle('第二期 完结'), '', reason: '全是装饰 → 空串');
      expect(normalizeDanmakuTitle('   '), '');
    });

    test('pickBest：完全相等 / 包含且长度比够 / 长度比不够 / 无关 / 空列表', () {
      final equal = _videoResult('BV1EQ', '进击的巨人');
      expect(pickBestBiliVideoForDanmaku([equal], '进击的巨人'), same(equal));
      expect(pickBestBiliVideoForDanmaku(const [], '进击的巨人'), isNull);

      // 包含且长度比 5/8 = 0.625 >= 0.6（剧集号会被归一化去掉，这里用剧场版标签）
      final contains = _videoResult('BV1INC', '进击的巨人剧场版');
      expect(
        pickBestBiliVideoForDanmaku([contains], '进击的巨人'),
        same(contains),
      );

      // 长度比 5/12 ≈ 0.42 < 0.6 → 不算（宁可不配）
      final tooLong = _videoResult('BV1LONG', '进击的巨人超大合集完整版');
      expect(pickBestBiliVideoForDanmaku([tooLong], '进击的巨人'), isNull);

      // 完全无关
      expect(
        pickBestBiliVideoForDanmaku(
            [_videoResult('BV1X', '完全无关的视频')], '进击的巨人'),
        isNull,
      );

      // 空 bvid / 空标题跳过
      expect(
        pickBestBiliVideoForDanmaku([_videoResult('', '进击的巨人')], '进击的巨人'),
        isNull,
      );
      expect(
        pickBestBiliVideoForDanmaku([_videoResult('BV1T', '')], '进击的巨人'),
        isNull,
      );
    });

    test('同分取 playCount 高的；高分（完全相等）压过低分（包含）', () {
      final lowPlays = _videoResult('BV1LOW', '进击的巨人', playCount: 10);
      final highPlays = _videoResult('BV1HIGH', '进击的巨人', playCount: 9000);
      expect(
        pickBestBiliVideoForDanmaku([lowPlays, highPlays], '进击的巨人'),
        same(highPlays),
      );
      final exact = _videoResult('BV1EQ2', '进击的巨人', playCount: 1);
      final partial = _videoResult('BV1PART', '进击的巨人剧场版', playCount: 999999);
      expect(
        pickBestBiliVideoForDanmaku([partial, exact], '进击的巨人'),
        same(exact),
      );
    });
  });

  group('BiliDanmakuMatchService.autoMatch（AG 批）', () {
    test('正常：searchVideo → 高置信条目 → fetchVideoMeta → fetchDanmaku',
        () async {
      final api = _FakeBiliApi()
        ..videoResults = [
          _videoResult('BV1OTHER', '完全无关的视频'),
          _videoResult('BV1AUTO', '进击的巨人'),
        ]
        ..videoMetas = {
          'BV1AUTO': {
            'cid': 70001,
            'title': '进击的巨人',
            'pages': [
              {'cid': 70001, 'part': '正片'},
            ],
          },
        }
        ..comments = {
          70001: [_dm('自动弹幕一'), _dm('自动弹幕二')],
        };
      final service = BiliDanmakuMatchService(api: api);

      final res = await service.autoMatch(workTitle: ' 进击的巨人 ');

      expect(res.ok, isTrue);
      expect(res.error, BiliDmErrorKind.none);
      final m = res.data!;
      expect(m.episodeCid, 70001);
      expect(m.comments.map((d) => d.text), ['自动弹幕一', '自动弹幕二']);
      expect(m.subjectTitle, '进击的巨人');
      expect(m.episodeTitle, '正片');
      expect(m.bvid, 'BV1AUTO');
      expect(m.seasonId, 0);
      expect(m.score, 1.0);
      expect(api.videoSearchKeywords, ['进击的巨人']);
      expect(api.videoMetaBvids, ['BV1AUTO']);
      expect(api.danmakuCids, [70001]);
      expect(() => m.comments.add(_dm('x')), throwsUnsupportedError);
    });

    test('多 P 视频按 episodeIndex 取 pages[i].cid 与 part；越界回退主 cid',
        () async {
      final api = _FakeBiliApi()
        ..videoResults = [_videoResult('BV1MULTI', '某番 第一季')]
        ..videoMetas = {
          'BV1MULTI': {
            'cid': 71001,
            'title': '某番',
            'pages': [
              {'cid': 71001, 'part': '第1集'},
              {'cid': 71002, 'part': '第2集'},
            ],
          },
        }
        ..comments = {
          71002: [_dm('第2集弹幕')],
        };
      final res = await BiliDanmakuMatchService(api: api)
          .autoMatch(workTitle: '某番', episodeIndex: 1);
      expect(res.ok, isTrue);
      expect(res.data!.episodeCid, 71002);
      expect(res.data!.episodeTitle, '第2集');
      expect(api.danmakuCids, [71002]);

      final api2 = _FakeBiliApi()
        ..videoResults = [_videoResult('BV1MULTI2', '某番')]
        ..videoMetas = {
          'BV1MULTI2': {
            'cid': 72001,
            'title': '某番',
            'pages': [
              {'cid': 72001, 'part': '第1集'},
              {'cid': 72002, 'part': '第2集'},
            ],
          },
        }
        ..comments = {
          72001: [_dm('主 cid 弹幕')],
        };
      final res2 = await BiliDanmakuMatchService(api: api2)
          .autoMatch(workTitle: '某番', episodeIndex: 5);
      expect(res2.ok, isTrue);
      expect(res2.data!.episodeCid, 72001);
      expect(res2.data!.episodeTitle, '某番');
    });

    test('无高置信度命中 → empty，不取 meta / 弹幕', () async {
      final api = _FakeBiliApi()
        ..videoResults = [
          _videoResult('BV1UNRELATED', '完全无关的视频'),
          _videoResult('BV1LOWRATIO', '进击的巨人超大合集完整版'),
        ];
      final res = await BiliDanmakuMatchService(api: api)
          .autoMatch(workTitle: '进击的巨人');
      expect(res.ok, isFalse);
      expect(res.error, BiliDmErrorKind.empty);
      expect(res.message, isNotEmpty);
      expect(api.videoMetaBvids, isEmpty);
      expect(api.danmakuCids, isEmpty);
    });

    test('搜索结果为空：最多搜 2 次（装饰标题第二次用归一化短标题）', () async {
      final api = _FakeBiliApi(); // videoResults 空
      final res = await BiliDanmakuMatchService(api: api)
          .autoMatch(workTitle: '《进击的巨人》 第1季');
      expect(res.ok, isFalse);
      expect(res.error, BiliDmErrorKind.empty);
      expect(api.videoSearchKeywords, ['《进击的巨人》 第1季', '进击的巨人']);

      final api2 = _FakeBiliApi();
      final res2 = await BiliDanmakuMatchService(api: api2)
          .autoMatch(workTitle: '进击的巨人');
      expect(res2.ok, isFalse);
      expect(api2.videoSearchKeywords, ['进击的巨人'],
          reason: '归一化结果与原名相同时不重复搜');
    });

    test('fetchDanmaku 空 / 没有 cid → empty；接口异常 → 可读错误且永不抛',
        () async {
      final api = _FakeBiliApi()
        ..videoResults = [_videoResult('BV1EMPTY', '某番')]
        ..videoMetas = {
          'BV1EMPTY': {
            'cid': 73001,
            'title': '某番',
            'pages': <Map<String, dynamic>>[],
          },
        };
      final empty = await BiliDanmakuMatchService(api: api)
          .autoMatch(workTitle: '某番');
      expect(empty.ok, isFalse);
      expect(empty.error, BiliDmErrorKind.empty);
      expect(empty.message, kBiliDmNoCommentsMessage);

      final apiNoCid = _FakeBiliApi()
        ..videoResults = [_videoResult('BV1NOCID', '某番')]
        ..videoMetas = {
          'BV1NOCID': {'title': '某番', 'pages': <Map<String, dynamic>>[]},
        };
      final noCid = await BiliDanmakuMatchService(api: apiNoCid)
          .autoMatch(workTitle: '某番');
      expect(noCid.ok, isFalse);
      expect(noCid.error, BiliDmErrorKind.empty);
      expect(apiNoCid.danmakuCids, isEmpty);

      // 搜索接口抛 BiliApiException → api
      final apiErr = _FakeBiliApi()
        ..videoSearchThrows =
            const BiliApiException(code: -412, message: '搜索接口被风控拦截，请稍后再搜');
      final err = await BiliDanmakuMatchService(api: apiErr)
          .autoMatch(workTitle: '某番');
      expect(err.ok, isFalse);
      expect(err.error, BiliDmErrorKind.api);
      expect(err.message, '搜索接口被风控拦截，请稍后再搜');

      // fetchVideoMeta 抛 DioException → network
      final apiMeta = _FakeBiliApi()
        ..videoResults = [_videoResult('BV1METAERR', '某番')]
        ..videoMetaThrows = {
          'BV1METAERR': DioException(requestOptions: RequestOptions(path: '/x')),
        };
      final metaErr = await BiliDanmakuMatchService(api: apiMeta)
          .autoMatch(workTitle: '某番');
      expect(metaErr.ok, isFalse);
      expect(metaErr.error, BiliDmErrorKind.network);

      // fetchDanmaku 抛错 → api，不抛
      final apiDm = _FakeBiliApi()
        ..videoResults = [_videoResult('BV1DMERR', '某番')]
        ..videoMetas = {
          'BV1DMERR': {
            'cid': 74001,
            'title': '某番',
            'pages': <Map<String, dynamic>>[],
          },
        }
        ..commentThrows = {
          74001: const BiliApiException(code: -400, message: '弹幕接口拒绝'),
        };
      final dmErr = await BiliDanmakuMatchService(api: apiDm)
          .autoMatch(workTitle: '某番');
      expect(dmErr.ok, isFalse);
      expect(dmErr.error, BiliDmErrorKind.api);
      expect(dmErr.message, '弹幕接口拒绝');

      // 空标题不请求
      final apiBlank = _FakeBiliApi();
      final blank = await BiliDanmakuMatchService(api: apiBlank)
          .autoMatch(workTitle: '   ');
      expect(blank.ok, isFalse);
      expect(blank.error, BiliDmErrorKind.empty);
      expect(apiBlank.videoSearchKeywords, isEmpty);
    });
  });

  group('DanmakuSettings.autoMatchDanmaku（AG 批）', () {
    test('默认开；缺字段 / 脏值回默认开；toJson/fromJson 往返与 copyWith', () {
      expect(const DanmakuSettings().autoMatchDanmaku, isTrue);
      expect(DanmakuSettings.fromJson(const {}).autoMatchDanmaku, isTrue);
      expect(
        DanmakuSettings.fromJson(const {'autoMatchDanmaku': 'no'})
            .autoMatchDanmaku,
        isTrue,
      );
      const off = DanmakuSettings(autoMatchDanmaku: false);
      expect(off.autoMatchDanmaku, isFalse);
      expect(off.toJson()['autoMatchDanmaku'], isFalse);
      final back = DanmakuSettings.fromJson(off.toJson());
      expect(back.autoMatchDanmaku, isFalse);
      expect(back, off);
      expect(off.copyWith().autoMatchDanmaku, isFalse);
      expect(off.copyWith(autoMatchDanmaku: true).autoMatchDanmaku, isTrue);
      expect(off == const DanmakuSettings(), isFalse);
    });
  });
}
