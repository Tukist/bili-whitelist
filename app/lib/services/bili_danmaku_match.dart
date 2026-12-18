/// B 站按标题匹配弹幕源（v2.99.0，AD 批）。
///
/// 背景：弹弹play 开放平台需要用户自填 AppId / AppSecret，拿不到凭据时
/// 就没有第二个弹幕源。B 站自己的接口不需要额外凭据，于是用「按番剧/影视
/// 标题搜条目 → 取整季分集 → 拿分集 cid → fetchDanmaku(cid)」补上第二条
/// 不需要凭据的弹幕来源（给外部规则源、或 B 站无弹幕的视频补弹幕）。
///
/// 三件事：
/// 1. 调既有 [BiliApi]（**只调用，不改红线文件**）：
///    - `searchMedia(keyword, searchType: media_bangumi / media_ft)`
///    - `fetchPgcSeason(seasonId:)` → `PgcSeason.episodes[].cid`
///    - `fetchDanmaku(cid)` → `List<Danmaku>`
/// 2. 匹配记忆落 SharedPreferences 单 key [kBiliDmMatchPrefsKey]
///    （`{媒体键: {seasonId, episodeCid, episodeTitle, subjectTitle, at}}`，
///    上限 [kBiliDmMatchMaxEntries]，坏数据容错，读失败回 null，写失败静默）。
///    媒体键口径与 `dandan:match` / `bgm:match` 一致：B 站视频 `cid:<cid>`、
///    外部流 `ext:<episodeUrl>`（由宿主拼好传入）。
/// 3. 所有服务方法**永不抛**：统一折成 [BiliDmResult]（`empty` / `network` /
///    `api`），UI 直接展示 `message`。
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/bilibili_api.dart';
import '../models/danmaku.dart';

/// 匹配记忆的 SharedPreferences key：`{媒体键: {…}}`（JSON 对象）。
const String kBiliDmMatchPrefsKey = 'bili_dm_match';

/// 匹配映射最多保留多少条（超限按写入顺序丢最旧的）。
const int kBiliDmMatchMaxEntries = 300;

/// 无弹幕时的统一文案。
const String kBiliDmNoCommentsMessage = '这一集没有弹幕';

// ---------------------------------------------------------------------------
// 数据模型
// ---------------------------------------------------------------------------

/// 搜索命中的条目（B 站番剧 / 影视 / 视频）。
///
/// 番剧 / 影视来自 `searchMedia`（[seasonId] > 0）；media 搜索被风控返回空时
/// 回退到普通视频搜索 `searchVideo`，此时 [seasonId] 为 **0 哨兵**
/// （没有番剧季 id），靠 [bvid] 区分是视频条目（[isVideo]）。
class BiliDmSubject {
  final int seasonId;
  final String subjectTitle;
  final String cover;

  /// 类型标签（番剧 / 电影 / 电视剧 / 纪录片；视频回退条目为「视频」；
  /// 接口未给为空串）。
  final String typeLabel;

  /// 简介行（如「全14话」/「2010-12-16上映」；视频条目放 UP 主名；
  /// 接口未给为空串）。
  final String indexShow;

  /// 视频条目的 BV 号（`searchVideo` 回退命中时非空；番剧 / 影视为空串）。
  final String bvid;

  const BiliDmSubject({
    required this.seasonId,
    required this.subjectTitle,
    this.cover = '',
    this.typeLabel = '',
    this.indexShow = '',
    this.bvid = '',
  });

  /// 是否视频搜索回退得到的条目（有 bvid、无番剧季 id）。
  bool get isVideo => bvid.trim().isNotEmpty;
}

/// 分集条目（cid 用于拉弹幕）。
class BiliDmEpisode {
  /// 该集的 B 站 cid（拉弹幕的钥匙）。
  final int cid;

  /// 展示标题（集号文本 + 副标题，拿不到回退「第 N 集」）。
  final String title;

  /// 列表里的集序号（1 基）。
  final int index;

  const BiliDmEpisode({
    required this.cid,
    required this.title,
    this.index = 0,
  });
}

/// 媒体键 → B 站分集 cid 的匹配记忆（prefs `bili_dm_match` 的值）。
///
/// 视频回退条目没有番剧季 id：[seasonId] = 0 哨兵（此时 [bvid] 非空），
/// 序列化只在有 bvid 时才写 `bvid` 字段；旧数据（seasonId=0 且无 bvid）
/// 仍按坏条目丢弃。
class BiliDanmakuMatch {
  final int seasonId;
  final int episodeCid;
  final String episodeTitle;
  final String subjectTitle;

  /// 视频回退条目的 BV 号（番剧 / 影视条目为空串）。
  final String bvid;

  /// 记录时间（毫秒时间戳；0 = 保存时自动补当前时间）。
  final int at;

  const BiliDanmakuMatch({
    required this.seasonId,
    required this.episodeCid,
    this.episodeTitle = '',
    this.subjectTitle = '',
    this.bvid = '',
    this.at = 0,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'seasonId': seasonId,
        'episodeCid': episodeCid,
        'episodeTitle': episodeTitle,
        'subjectTitle': subjectTitle,
        if (bvid.trim().isNotEmpty) 'bvid': bvid.trim(),
        'at': at,
      };
}

// ---------------------------------------------------------------------------
// 错误分类与结果包装
// ---------------------------------------------------------------------------

/// B 站匹配弹幕的错误分类（UI 按它区分文案，不靠解析错误字符串）。
enum BiliDmErrorKind {
  /// 没有错误。
  none,

  /// 接口成功但没有可用数据（搜索无结果 / 没有分集 / 这一集没有弹幕）。
  empty,

  /// 网络错误 / 超时。
  network,

  /// B 站接口业务错误（风控、参数等，带接口 message）。
  api,
}

/// 统一结果包装：成功带 [data]，失败带 [error] + 可读 [message]。
class BiliDmResult<T> {
  final T? data;
  final BiliDmErrorKind error;
  final String message;

  const BiliDmResult._(this.data, this.error, this.message);

  const BiliDmResult.ok(T data) : this._(data, BiliDmErrorKind.none, '');

  const BiliDmResult.fail(BiliDmErrorKind error, String message)
      : this._(null, error, message);

  bool get ok => error == BiliDmErrorKind.none;
}

// ---------------------------------------------------------------------------
// 匹配记忆（prefs `bili_dm_match`）
// ---------------------------------------------------------------------------

/// 数字 / 数字字符串容错转 int（脏数据返回 null）。
int? _asInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

Map<String, dynamic>? _asMap(dynamic raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return null;
}

BiliDanmakuMatch? _parseMatchValue(dynamic raw) {
  final map = _asMap(raw);
  if (map == null) return null;
  final seasonId = _asInt(map['seasonId']);
  final episodeCid = _asInt(map['episodeCid']);
  if (seasonId == null || seasonId < 0) return null;
  if (episodeCid == null || episodeCid <= 0) return null;
  final bvidRaw = map['bvid'];
  final bvid = bvidRaw is String ? bvidRaw.trim() : '';
  // seasonId=0 只对视频回退条目（带 bvid）有效；旧坏数据仍丢弃
  if (seasonId == 0 && bvid.isEmpty) return null;
  final episodeTitle = map['episodeTitle'];
  final subjectTitle = map['subjectTitle'];
  return BiliDanmakuMatch(
    seasonId: seasonId,
    episodeCid: episodeCid,
    episodeTitle: episodeTitle is String ? episodeTitle.trim() : '',
    subjectTitle: subjectTitle is String ? subjectTitle.trim() : '',
    bvid: bvid,
    at: _asInt(map['at']) ?? 0,
  );
}

/// 读取某个媒体键的匹配记忆（读失败 / 坏 JSON / 缺键 / 坏条目 → null）。
Future<BiliDanmakuMatch?> loadBiliDanmakuMatch(String mediaKey) async {
  final key = mediaKey.trim();
  if (key.isEmpty) return null;
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kBiliDmMatchPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    final map = _asMap(jsonDecode(raw));
    if (map == null) return null;
    return _parseMatchValue(map[key]);
  } catch (_) {
    return null;
  }
}

/// 写入媒体键 → B 站匹配记忆（成功返回 true；写失败静默返回 false，
/// 只是下次要重新匹配一次，不影响播放）。
///
/// 超过 [kBiliDmMatchMaxEntries] 条时丢最旧的（按写入顺序）；同一个键重复
/// 写入会移到最新。坏条目读取时自动过滤。
Future<bool> saveBiliDanmakuMatch(
  String mediaKey,
  BiliDanmakuMatch match,
) async {
  final key = mediaKey.trim();
  if (key.isEmpty) return false;
  final bv = match.bvid.trim();
  // 番剧/影视要求 seasonId>0；视频回退条目允许 seasonId=0 但必须有 bvid
  if (match.seasonId < 0 || (match.seasonId == 0 && bv.isEmpty)) return false;
  if (match.episodeCid <= 0) return false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final next = <String, Map<String, dynamic>>{};
    final raw = prefs.getString(kBiliDmMatchPrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final old = _asMap(jsonDecode(raw));
        if (old != null) {
          for (final e in old.entries) {
            final parsed = _parseMatchValue(e.value);
            if (parsed == null) continue;
            next[e.key] = parsed.toJson();
          }
        }
      } catch (_) {
        // 旧数据损坏：忽略，直接以本次为准
      }
    }
    next.remove(key);
    final stored = BiliDanmakuMatch(
      seasonId: match.seasonId,
      episodeCid: match.episodeCid,
      episodeTitle: match.episodeTitle,
      subjectTitle: match.subjectTitle,
      bvid: bv,
      at: match.at > 0 ? match.at : DateTime.now().millisecondsSinceEpoch,
    );
    next[key] = stored.toJson();
    while (next.length > kBiliDmMatchMaxEntries) {
      next.remove(next.keys.first);
    }
    await prefs.setString(kBiliDmMatchPrefsKey, jsonEncode(next));
    return true;
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------------------------
// 匹配服务
// ---------------------------------------------------------------------------

/// B 站按标题匹配弹幕服务：搜索条目 / 取分集 / 拉弹幕。
///
/// [api] 注入既有 [BiliApi]（测试可传假实现）；本类只调用它，不改其行为。
class BiliDanmakuMatchService {
  final BiliApi api;

  BiliDanmakuMatchService({BiliApi? api}) : api = api ?? BiliApi();

  /// 把底层异常折成统一的 [BiliDmResult]（带可读文案，永不抛）。
  static BiliDmResult<T> _failFrom<T>(Object e) {
    if (e is BiliApiException) {
      final msg = e.message.trim();
      return BiliDmResult.fail(
        BiliDmErrorKind.api,
        msg.isEmpty ? 'B 站接口返回错误（${e.code}）' : msg,
      );
    }
    if (e is DioException) {
      return const BiliDmResult.fail(
        BiliDmErrorKind.network,
        '网络错误，请检查网络后重试',
      );
    }
    return const BiliDmResult.fail(
      BiliDmErrorKind.api,
      '请求 B 站接口失败，请稍后重试',
    );
  }

  /// 按标题搜索番剧 / 影视条目（`media_bangumi` + `media_ft` 合并）。
  ///
  /// 两个 searchType 各自独立 try-catch：单个失败不阻塞另一个；
  /// 两个都失败才记录第一条失败原因。结果按 seasonId 去重保序。
  ///
  /// **视频回退**：匿名环境 media 搜索常被风控（`v_voucher` 空结果），
  /// 所以 media 一条都没有时再调 `searchVideo(keyword)`，把普通视频映射成
  /// 视频条目（seasonId=0 哨兵 + bvid，typeLabel=「视频」，作者放 indexShow）。
  /// media 有结果时**不调** video。两边都空归 `empty`；media 全失败给
  /// media 失败原因（既有行为）。
  Future<BiliDmResult<List<BiliDmSubject>>> searchSubjects(
    String keyword,
  ) async {
    final kw = keyword.trim();
    if (kw.isEmpty) {
      return const BiliDmResult.ok(<BiliDmSubject>[]);
    }
    final out = <BiliDmSubject>[];
    final seen = <int>{};
    BiliDmResult<List<BiliDmSubject>>? firstFailure;
    var anyMediaOk = false;
    for (final searchType in const [
      MediaSearchTypes.bangumi,
      MediaSearchTypes.film,
    ]) {
      try {
        final page = await api.searchMedia(kw, searchType: searchType);
        anyMediaOk = true;
        for (final m in page.results) {
          if (m.seasonId <= 0 || m.title.isEmpty) continue;
          if (!seen.add(m.seasonId)) continue;
          out.add(BiliDmSubject(
            seasonId: m.seasonId,
            subjectTitle: m.title,
            cover: m.cover,
            typeLabel: m.typeLabel,
            indexShow: m.indexShow,
          ));
        }
      } catch (e) {
        firstFailure ??= _failFrom<List<BiliDmSubject>>(e);
      }
    }
    if (out.isNotEmpty) {
      return BiliDmResult.ok(out);
    }
    // media 空 → 回退普通视频搜索
    BiliDmResult<List<BiliDmSubject>>? videoFailure;
    try {
      final page = await api.searchVideo(kw);
      final seenBvid = <String>{};
      for (final r in page.results) {
        if (r.bvid.isEmpty || r.title.isEmpty) continue;
        if (!seenBvid.add(r.bvid)) continue;
        out.add(BiliDmSubject(
          seasonId: 0,
          subjectTitle: r.title,
          cover: r.cover,
          typeLabel: '视频',
          indexShow: r.author,
          bvid: r.bvid,
        ));
      }
    } catch (e) {
      videoFailure = _failFrom<List<BiliDmSubject>>(e);
    }
    if (out.isNotEmpty) {
      return BiliDmResult.ok(out);
    }
    if (!anyMediaOk && firstFailure != null) return firstFailure;
    if (videoFailure != null) return videoFailure;
    return const BiliDmResult.fail(
      BiliDmErrorKind.empty,
      '没有搜到相关条目',
    );
  }

  /// 取某个番剧 / 影视条目（整季）的分集 → cid 列表；视频回退条目
  /// （[bvid] 非空）走 `fetchVideoMeta(bvid)` 取单集 cid。
  ///
  /// 过滤 cid <= 0 的脏条目；没有可用分集归 `empty`。
  Future<BiliDmResult<List<BiliDmEpisode>>> fetchEpisodes({
    required int seasonId,
    String bvid = '',
  }) async {
    final bv = bvid.trim();
    if (bv.isNotEmpty) return _fetchVideoEpisodes(bv);
    if (seasonId <= 0) {
      return const BiliDmResult.fail(
        BiliDmErrorKind.empty,
        '条目信息无效，请重新搜索',
      );
    }
    try {
      final season = await api.fetchPgcSeason(seasonId: seasonId);
      final out = <BiliDmEpisode>[];
      for (final e in season.episodes) {
        if (e.cid <= 0) continue;
        final index = out.length + 1;
        out.add(BiliDmEpisode(
          cid: e.cid,
          title: _episodeTitle(e, index),
          index: index,
        ));
      }
      if (out.isEmpty) {
        return const BiliDmResult.fail(
          BiliDmErrorKind.empty,
          '这个条目没有可用的分集',
        );
      }
      return BiliDmResult.ok(out);
    } catch (e) {
      return _failFrom(e);
    }
  }

  /// 取某一集的弹幕（复用 B 站 `fetchDanmaku(cid)`，HTTP 非流式）。
  ///
  /// 空列表 → `empty`（文案「这一集没有弹幕」）；网络 / 接口异常 →
  /// 可读错误。**永不抛**。
  Future<BiliDmResult<List<Danmaku>>> fetchComments({required int cid}) async {
    if (cid <= 0) {
      return const BiliDmResult.fail(
        BiliDmErrorKind.empty,
        kBiliDmNoCommentsMessage,
      );
    }
    try {
      final list = await api.fetchDanmaku(cid);
      if (list.isEmpty) {
        return const BiliDmResult.fail(
          BiliDmErrorKind.empty,
          kBiliDmNoCommentsMessage,
        );
      }
      return BiliDmResult.ok(List<Danmaku>.unmodifiable(list));
    } catch (e) {
      return _failFrom(e);
    }
  }

  /// 视频回退条目取分集：`fetchVideoMeta(bvid)` → 单集 `cid`（`data.cid`，
  /// 缺失时退 `pages[0].cid`）+ 标题（`pages[0].part` 优先，其次视频标题）。
  /// 失败折成可读错误，永不抛。
  Future<BiliDmResult<List<BiliDmEpisode>>> _fetchVideoEpisodes(
    String bvid,
  ) async {
    try {
      final info = await api.fetchVideoMeta(bvid);
      var cid = (info['cid'] as num?)?.toInt() ?? 0;
      var pageTitle = '';
      final pages = info['pages'];
      if (pages is List && pages.isNotEmpty) {
        final first = pages.first;
        if (first is Map) {
          if (cid <= 0) cid = (first['cid'] as num?)?.toInt() ?? 0;
          final part = first['part'];
          if (part is String) pageTitle = part.trim();
        }
      }
      if (cid <= 0) {
        return const BiliDmResult.fail(
          BiliDmErrorKind.empty,
          '这个视频没有可用的弹幕分集',
        );
      }
      final videoTitle = (info['title'] as String? ?? '').trim();
      final title = pageTitle.isNotEmpty
          ? pageTitle
          : (videoTitle.isNotEmpty ? videoTitle : '正片');
      return BiliDmResult.ok(<BiliDmEpisode>[
        BiliDmEpisode(cid: cid, title: title, index: 1),
      ]);
    } catch (e) {
      return _failFrom(e);
    }
  }

  /// 分集展示标题：`title`（集号文本）与 `longTitle`（副标题）拼起来；
  /// 都为空回退「第 N 集」。
  static String _episodeTitle(PgcEpisode e, int index) {
    final t = e.title.trim();
    final lt = e.longTitle.trim();
    if (t.isNotEmpty && lt.isNotEmpty) return '$t · $lt';
    if (lt.isNotEmpty) return lt;
    if (t.isNotEmpty) return t;
    return '第 $index 集';
  }
}
