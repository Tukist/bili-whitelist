/// Bangumi（bgm.tv）匿名只读接口客户端（v2.98.0，AC 批）。
///
/// 用途：给评论区增加第二个来源「Bangumi 评论」——番剧分集讨论串。
/// 三个公开匿名接口（实测可用，都**不需要登录 / 凭据**）：
/// - 搜条目：`GET https://api.bgm.tv/search/subject/<urlencoded keyword>?type=2&responseGroup=small&max_results=10`
///   → `{list:[{id, name, name_cn, images:{small,medium,large}}]}`；
/// - 条目分集：`GET https://api.bgm.tv/v0/episodes?subject_id=<id>&type=0&limit=100&offset=0`
///   → `{data:[{id, ep, sort, name, name_cn}], total}`（按 total 翻页，上限 500 集）；
/// - 单集评论：`GET https://next.bgm.tv/p1/episodes/<episodeId>/comments`
///   → JSON 数组，每条 `{id, createdAt(秒), content(BBCode 原文),
///   user:{id, username, nickname, avatar:{small,medium,large}},
///   replies:[{id, createdAt, content, user:{...}}]}`。
///
/// 约定：
/// - Dio 用**干净实例**（不继承 B 站定制头），只带本文件的 User-Agent：
///   [kBgmUserAgent]；连接 / 收发超时 [kBgmTimeout]（15s）；响应按字节收，
///   统一走 [decodeTextBytes] 解码（与本地 TXT / 书源同一套容错）。
/// - 所有 API 方法**永不抛**：统一折成 [BgmResult]（错误分类：未找到 /
///   网络 / 解析 / 空），UI 直接展示 `message`。
/// - 评论按 episodeId 做内存缓存：同一集本次会话只拉一次（空结果不缓存，
///   方便重试）。
/// - 手动匹配的「媒体键 → Bangumi 分集」映射落 SharedPreferences 单 key
///   [kBgmMatchPrefsKey]（`{媒体键: {subjectId, episodeId, subjectName,
///   episodeTitle, at}}`，上限 [kBgmMatchMaxEntries] 条，坏数据容错），
///   媒体键口径与 `dandan:match` 一致：B 站视频 `cid:<cid>`、外部流
///   `ext:<episodeUrl>`。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/text_decoding.dart';

/// Bangumi 主站 API 域名（搜索 / 分集）。
const String kBgmApiBaseUrl = 'https://api.bgm.tv';

/// Bangumi 新版接口域名（单集评论）。
const String kBgmNextApiBaseUrl = 'https://next.bgm.tv';

/// 请求 User-Agent（匿名接口必须带，别用默认的 Dio UA）。
const String kBgmUserAgent = 'amoTV/1.0 (https://github.com/Tukist/bili-whitelist)';

/// Bangumi 接口超时（连接 / 接收 / 发送统一 15s）。
const Duration kBgmTimeout = Duration(seconds: 15);

/// 分集翻页每页条数（接口上限 100）。
const int kBgmEpisodePageSize = 100;

/// 分集上限（超过不再翻页）。
const int kBgmMaxEpisodes = 500;

/// 解析失败时的统一文案。
const String kBgmParseErrorMessage = 'Bangumi 返回的数据无法解析';

/// 网络失败时的统一文案。
const String kBgmNetworkErrorMessage = '网络错误，请检查网络后重试';

/// 搜索无结果文案。
const String kBgmSearchNoResultMessage = '没有搜到相关条目';

/// 分集为空文案。
const String kBgmNoEpisodesMessage = '这个条目没有分集';

/// 评论为空文案。
const String kBgmNoCommentsMessage = '这一集还没有评论';

/// 手动匹配映射的 SharedPreferences key：`{媒体键: {subjectId, episodeId,
/// subjectName, episodeTitle, at}}`（JSON 对象）。
const String kBgmMatchPrefsKey = 'bgm:match';

/// 匹配映射最多保留多少条（超限按写入顺序丢最旧的）。
const int kBgmMatchMaxEntries = 300;

// ---------------------------------------------------------------------------
// 数据模型
// ---------------------------------------------------------------------------

/// 搜索命中的条目的一个条目（番剧 / 动画）。
///
/// 评分 / 排名 / 集数 / 播出日期只在 `responseGroup=large` 时有值（旧
/// `responseGroup=small` 解析时全为缺省 null / 空串，构造兼容旧调用）。
class BgmSubject {
  final int id;
  final String name;
  final String nameCn;
  final String cover;

  /// `rating.score`（如 8.2；缺省 / 脏值 null）。
  final double? score;

  /// 排名（`rank`；缺省 / ≤0 为 null）。
  final int? rank;

  /// 集数（`eps`，缺失时取 `eps_count`；缺省 / ≤0 为 null）。
  final int? eps;

  /// 播出日期（`air_date` 原文，如 `2013-04-07`；缺省空串）。
  final String airDate;

  const BgmSubject({
    required this.id,
    required this.name,
    this.nameCn = '',
    this.cover = '',
    this.score,
    this.rank,
    this.eps,
    this.airDate = '',
  });

  /// 展示名：优先中文名，其次原名，都没有给占位。
  String get displayName {
    final cn = nameCn.trim();
    if (cn.isNotEmpty) return cn;
    final n = name.trim();
    if (n.isNotEmpty) return n;
    return '未命名条目';
  }
}

/// 条目下的一集（`ep` / `sort` 按接口保留浮点：特别篇可能是 .5）。
class BgmEpisode {
  final int id;
  final double ep;
  final double sort;
  final String title;

  const BgmEpisode({
    required this.id,
    required this.ep,
    required this.sort,
    required this.title,
  });

  /// 展示标题（解析阶段已尽量填好，这里兜底脏数据）。
  String get displayTitle {
    final t = title.trim();
    if (t.isNotEmpty) return t;
    if (ep > 0) return '第 ${formatBgmEpisodeNumber(ep)} 集';
    return '未命名分集';
  }
}

/// 单集下的一条评论（BBCode 原文，由 UI 解析渲染）。
class BgmComment {
  final int id;
  final int userId;
  final String nickname;
  final String avatar;
  final int createdAtSec;
  final String content;
  final List<BgmReply> replies;

  const BgmComment({
    required this.id,
    required this.userId,
    required this.nickname,
    required this.avatar,
    required this.createdAtSec,
    required this.content,
    this.replies = const <BgmReply>[],
  });
}

/// 评论下的一条回复。
class BgmReply {
  final int id;
  final String nickname;
  final String content;
  final int createdAtSec;

  const BgmReply({
    required this.id,
    required this.nickname,
    required this.content,
    required this.createdAtSec,
  });
}

/// 媒体键 → Bangumi 分集的匹配记忆（prefs `bgm:match` 的值）。
class BgmMatch {
  final int subjectId;
  final int episodeId;
  final String subjectName;
  final String episodeTitle;

  /// 记录时间（毫秒时间戳；0 = 保存时自动补当前时间）。
  final int at;

  const BgmMatch({
    required this.subjectId,
    required this.episodeId,
    this.subjectName = '',
    this.episodeTitle = '',
    this.at = 0,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'subjectId': subjectId,
        'episodeId': episodeId,
        'subjectName': subjectName,
        'episodeTitle': episodeTitle,
        'at': at,
      };
}

// ---------------------------------------------------------------------------
// 错误分类与结果包装
// ---------------------------------------------------------------------------

/// Bangumi 接口错误分类（UI 按它区分文案，不靠解析错误字符串）。
enum BgmErrorKind {
  /// 没有错误。
  none,

  /// 未找到（HTTP 404 / 搜索无结果）。
  notFound,

  /// 网络错误 / 非 2xx HTTP 状态 / 超时。
  network,

  /// 响应结构不符合预期（坏 JSON / 缺字段）。
  parse,

  /// 接口成功返回但列表为空（分集为空 / 这一集没有评论）。
  empty,
}

/// 统一结果包装：成功带 [data]，失败带 [error] + 可读 [message]。
class BgmResult<T> {
  final T? data;
  final BgmErrorKind error;
  final String message;

  const BgmResult._(this.data, this.error, this.message);

  const BgmResult.ok(T data) : this._(data, BgmErrorKind.none, '');

  const BgmResult.fail(BgmErrorKind error, String message)
      : this._(null, error, message);

  bool get ok => error == BgmErrorKind.none;
}

// ---------------------------------------------------------------------------
// 纯解析函数（可单测；坏 JSON / 结构不符抛 FormatException，坏条目跳过）
// ---------------------------------------------------------------------------

/// 数字 / 数字字符串容错转 int（脏数据返回 null）。
int? _asInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}

/// 数字 / 数字字符串容错转 double（脏数据返回 null）。
double? _asDouble(dynamic v) {
  if (v is double) return v;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v.trim());
  return null;
}

/// 任意 JSON 值容错转 `Map<String, dynamic>`。
Map<String, dynamic>? _asMap(dynamic v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) {
    try {
      return Map<String, dynamic>.from(v);
    } catch (_) {
      return null;
    }
  }
  return null;
}

/// 字符串字段容错（非字符串返回空串）。
String _asString(dynamic v) => v is String ? v : '';

/// 图片地址归一：`//` → `https:`，`http://` → `https://`（其余原样）。
String normalizeBgmImageUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('//')) return 'https:$s';
  if (s.startsWith('http://')) return 'https://${s.substring(7)}';
  return s;
}

/// 集号格式化：整数不带 `.0`，小数保留（如 `12.5`）。
String formatBgmEpisodeNumber(double v) {
  if (!v.isFinite) return '';
  if (v == v.roundToDouble()) return v.toInt().toString();
  return v.toString();
}

/// 解析条目搜索结果（`/search/subject/<kw>`）。
///
/// 根必须是 JSON 对象且带 `list` 数组，否则抛 [FormatException]
/// （由 API 归到「解析」错误）。坏条目跳过。
List<BgmSubject> parseBgmSearch(String json) {
  final root = _asMap(jsonDecode(json));
  if (root == null) {
    throw const FormatException('bgm search: root is not an object');
  }
  final raw = root['list'];
  if (raw is! List) {
    throw const FormatException('bgm search: list is not an array');
  }
  final out = <BgmSubject>[];
  for (final item in raw) {
    final map = _asMap(item);
    if (map == null) continue;
    final id = _asInt(map['id']);
    if (id == null || id <= 0) continue;
    final name = _asString(map['name']).trim();
    final nameCn = _asString(map['name_cn']).trim();
    var cover = '';
    final images = _asMap(map['images']);
    if (images != null) {
      for (final k in const ['large', 'medium', 'small', 'common']) {
        final candidate = _asString(images[k]).trim();
        if (candidate.isNotEmpty) {
          cover = candidate;
          break;
        }
      }
    }
    // large 响应组才有的字段（small 缺省 → null / 空串；脏值一律当缺省）。
    double? score;
    final rating = _asMap(map['rating']);
    if (rating != null) {
      final s = _asDouble(rating['score']);
      if (s != null && s.isFinite && s > 0) score = s;
    }
    final rankRaw = _asInt(map['rank']);
    final rank = (rankRaw != null && rankRaw > 0) ? rankRaw : null;
    final epsRaw = _asInt(map['eps']) ?? _asInt(map['eps_count']);
    final eps = (epsRaw != null && epsRaw > 0) ? epsRaw : null;
    final airDate = _asString(map['air_date']).trim();
    out.add(BgmSubject(
      id: id,
      name: name,
      nameCn: nameCn,
      cover: normalizeBgmImageUrl(cover),
      score: score,
      rank: rank,
      eps: eps,
      airDate: airDate,
    ));
  }
  return out;
}

/// 一页分集解析结果（`episodes` 是过滤后的列表，`fetched` 是原始条数，
/// `total` 是接口给的 total）。
class _BgmEpisodePage {
  final List<BgmEpisode> episodes;
  final int fetched;
  final int total;

  const _BgmEpisodePage(this.episodes, this.fetched, this.total);
}

_BgmEpisodePage _parseBgmEpisodePage(String json) {
  final root = _asMap(jsonDecode(json));
  if (root == null) {
    throw const FormatException('bgm episodes: root is not an object');
  }
  final raw = root['data'];
  if (raw is! List) {
    throw const FormatException('bgm episodes: data is not an array');
  }
  final out = <BgmEpisode>[];
  for (final item in raw) {
    final map = _asMap(item);
    if (map == null) continue;
    final id = _asInt(map['id']);
    if (id == null || id <= 0) continue;
    final ep = _asDouble(map['ep']) ?? _asDouble(map['sort']) ?? 0;
    final sort = _asDouble(map['sort']) ?? ep;
    final name = _asString(map['name']).trim();
    final nameCn = _asString(map['name_cn']).trim();
    var title = nameCn.isNotEmpty ? nameCn : name;
    if (title.isEmpty) {
      title = ep > 0 ? '第 ${formatBgmEpisodeNumber(ep)} 集' : '未命名分集';
    }
    out.add(BgmEpisode(id: id, ep: ep, sort: sort, title: title));
  }
  return _BgmEpisodePage(out, raw.length, _asInt(root['total']) ?? 0);
}

/// 解析条目分集（`/v0/episodes` 单页）。根 / `data` 结构不符抛
/// [FormatException]；坏条目跳过。
List<BgmEpisode> parseBgmEpisodes(String json) =>
    _parseBgmEpisodePage(json).episodes;

/// 解析单集评论（`next.bgm.tv/p1/episodes/<id>/comments`）。
///
/// 根必须是 JSON 数组，否则抛 [FormatException]；坏条目跳过；`content`
/// 原样保留 BBCode 文本（不在这里转义 / 清洗）。
List<BgmComment> parseBgmComments(String json) {
  final decoded = jsonDecode(json);
  if (decoded is! List) {
    throw const FormatException('bgm comments: root is not an array');
  }
  final out = <BgmComment>[];
  for (final item in decoded) {
    final map = _asMap(item);
    if (map == null) continue;
    final id = _asInt(map['id']);
    if (id == null || id <= 0) continue;
    final user = _asMap(map['user']);
    final username = _asString(user?['username']).trim();
    final nick = _asString(user?['nickname']).trim();
    final nickname = nick.isNotEmpty
        ? nick
        : (username.isNotEmpty ? username : '匿名用户');
    var avatarUrl = '';
    final avatar = _asMap(user?['avatar']);
    if (avatar != null) {
      for (final k in const ['large', 'medium', 'small']) {
        final s = _asString(avatar[k]).trim();
        if (s.isNotEmpty) {
          avatarUrl = s;
          break;
        }
      }
    }
    final replies = <BgmReply>[];
    final rawReplies = map['replies'];
    if (rawReplies is List) {
      for (final r in rawReplies) {
        final rm = _asMap(r);
        if (rm == null) continue;
        final rid = _asInt(rm['id']);
        if (rid == null || rid <= 0) continue;
        final ru = _asMap(rm['user']);
        final rName = _asString(ru?['nickname']).trim();
        final rUser = _asString(ru?['username']).trim();
        replies.add(BgmReply(
          id: rid,
          nickname: rName.isNotEmpty
              ? rName
              : (rUser.isNotEmpty ? rUser : '匿名用户'),
          content: _asString(rm['content']),
          createdAtSec: _asInt(rm['createdAt']) ?? 0,
        ));
      }
    }
    out.add(BgmComment(
      id: id,
      userId: _asInt(user?['id']) ?? 0,
      nickname: nickname,
      avatar: normalizeBgmImageUrl(avatarUrl),
      createdAtSec: _asInt(map['createdAt']) ?? 0,
      content: _asString(map['content']),
      replies: List<BgmReply>.unmodifiable(replies),
    ));
  }
  return out;
}

// ---------------------------------------------------------------------------
// 匹配记忆（prefs `bgm:match`）
// ---------------------------------------------------------------------------

BgmMatch? _parseBgmMatchValue(dynamic raw) {
  final map = _asMap(raw);
  if (map == null) return null;
  final subjectId = _asInt(map['subjectId']);
  final episodeId = _asInt(map['episodeId']);
  if (subjectId == null || subjectId <= 0) return null;
  if (episodeId == null || episodeId <= 0) return null;
  return BgmMatch(
    subjectId: subjectId,
    episodeId: episodeId,
    subjectName: _asString(map['subjectName']).trim(),
    episodeTitle: _asString(map['episodeTitle']).trim(),
    at: _asInt(map['at']) ?? 0,
  );
}

/// 读取某个媒体键的匹配记忆（读失败 / 坏 JSON / 缺键 / 坏条目 → null）。
Future<BgmMatch?> loadBgmMatch(String mediaKey) async {
  final key = mediaKey.trim();
  if (key.isEmpty) return null;
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kBgmMatchPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    final map = _asMap(jsonDecode(raw));
    if (map == null) return null;
    return _parseBgmMatchValue(map[key]);
  } catch (_) {
    return null;
  }
}

/// 写入媒体键 → Bangumi 匹配（成功返回 true；写失败静默返回 false，
/// 只是下次要重新匹配一次，不影响播放）。
///
/// 超过 [kBgmMatchMaxEntries] 条时丢最旧的（按写入顺序）；同一个键重复
/// 写入会移到最新。坏条目读取时自动过滤。
Future<bool> saveBgmMatch(String mediaKey, BgmMatch match) async {
  final key = mediaKey.trim();
  if (key.isEmpty) return false;
  if (match.subjectId <= 0 || match.episodeId <= 0) return false;
  try {
    final prefs = await SharedPreferences.getInstance();
    final next = <String, Map<String, dynamic>>{};
    final raw = prefs.getString(kBgmMatchPrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final old = _asMap(jsonDecode(raw));
        if (old != null) {
          for (final e in old.entries) {
            final parsed = _parseBgmMatchValue(e.value);
            if (parsed == null) continue;
            next[e.key] = parsed.toJson();
          }
        }
      } catch (_) {
        // 旧数据损坏：忽略，直接以本次为准
      }
    }
    next.remove(key);
    final stored = BgmMatch(
      subjectId: match.subjectId,
      episodeId: match.episodeId,
      subjectName: match.subjectName,
      episodeTitle: match.episodeTitle,
      at: match.at > 0 ? match.at : DateTime.now().millisecondsSinceEpoch,
    );
    next[key] = stored.toJson();
    while (next.length > kBgmMatchMaxEntries) {
      next.remove(next.keys.first);
    }
    await prefs.setString(kBgmMatchPrefsKey, jsonEncode(next));
    return true;
  } catch (_) {
    return false;
  }
}

// ---------------------------------------------------------------------------
// API 客户端
// ---------------------------------------------------------------------------

/// Bangumi 匿名接口客户端（搜索条目 / 取分集 / 取评论 + 内存缓存）。
class BgmApi {
  BgmApi({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: kBgmTimeout,
              receiveTimeout: kBgmTimeout,
              sendTimeout: kBgmTimeout,
              headers: const <String, String>{
                'User-Agent': kBgmUserAgent,
                'Accept': 'application/json',
              },
            ));

  final Dio _dio;

  /// 评论内存缓存（episodeId → 已解析评论，不可变）。
  final Map<int, List<BgmComment>> _commentCache = {};

  /// 清空评论内存缓存（测试 / 手动刷新用）。
  void clearCommentsCache() => _commentCache.clear();

  /// 响应体按字节解码（复用 [decodeTextBytes]，兼容注入 Dio 已转好的字符串）。
  String _decodeBody(dynamic data) {
    if (data is List<int>) {
      if (data.isEmpty) return '';
      return decodeTextBytes(data).text;
    }
    if (data is ByteBuffer) {
      return _decodeBody(data.asUint8List());
    }
    if (data is String) return data;
    return '';
  }

  /// 发一次 GET，返回响应文本；所有异常折成 [BgmResult]（网络 / 未找到）。
  Future<BgmResult<String>> _getText(
    Uri uri, {
    String notFoundMessage = '没有找到相关内容',
  }) async {
    try {
      final resp = await _dio.get<dynamic>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.bytes,
          headers: const <String, String>{
            'User-Agent': kBgmUserAgent,
            'Accept': 'application/json',
          },
          receiveTimeout: kBgmTimeout,
          sendTimeout: kBgmTimeout,
        ),
      );
      final text = _decodeBody(resp.data);
      if (text.trim().isEmpty) {
        return const BgmResult.fail(BgmErrorKind.parse, kBgmParseErrorMessage);
      }
      return BgmResult.ok(text);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 404) {
        return BgmResult.fail(BgmErrorKind.notFound, notFoundMessage);
      }
      if (status != null) {
        return BgmResult.fail(
          BgmErrorKind.network,
          'Bangumi 接口返回 HTTP $status，请稍后重试',
        );
      }
      return const BgmResult.fail(
        BgmErrorKind.network,
        kBgmNetworkErrorMessage,
      );
    } catch (_) {
      return const BgmResult.fail(
        BgmErrorKind.network,
        kBgmNetworkErrorMessage,
      );
    }
  }

  /// 搜番剧条目（`/search/subject/<关键词>?type=2&responseGroup=small&max_results=10`）。
  ///
  /// - 关键词为空 → 不发请求，返回 `ok([])`；
  /// - 没有结果（空列表 / 404）→ `notFound`；
  /// - 结构不符 → `parse`；网络 / 超时 → `network`。永不抛。
  Future<BgmResult<List<BgmSubject>>> searchSubjects(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const BgmResult.ok(<BgmSubject>[]);
    final uri = Uri.parse(
      '$kBgmApiBaseUrl/search/subject/${Uri.encodeComponent(kw)}',
    ).replace(queryParameters: const <String, String>{
      'type': '2',
      'responseGroup': 'small',
      'max_results': '10',
    });
    final textRes = await _getText(
      uri,
      notFoundMessage: kBgmSearchNoResultMessage,
    );
    if (!textRes.ok) return BgmResult.fail(textRes.error, textRes.message);
    final List<BgmSubject> list;
    try {
      list = parseBgmSearch(textRes.data!);
    } catch (_) {
      return const BgmResult.fail(BgmErrorKind.parse, kBgmParseErrorMessage);
    }
    if (list.isEmpty) {
      return const BgmResult.fail(
        BgmErrorKind.notFound,
        kBgmSearchNoResultMessage,
      );
    }
    return BgmResult.ok(List<BgmSubject>.unmodifiable(list));
  }

  /// 搜番剧条目（large 响应组）：`responseGroup=large`，`max_results=3`。
  ///
  /// 与 [searchSubjects] 的区别只是响应组：large 带评分 / 排名 / 集数 /
  /// 播出日期（规则搜索结果补元数据用）；错误分类与 [searchSubjects] 一致。
  /// - 关键词为空 → 不发请求，返回 `ok([])`；
  /// - 没有结果（空列表 / 404）→ `notFound`；
  /// - 结构不符 → `parse`；网络 / 超时 → `network`。永不抛。
  Future<BgmResult<List<BgmSubject>>> searchSubjectsLarge(String keyword) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const BgmResult.ok(<BgmSubject>[]);
    final uri = Uri.parse(
      '$kBgmApiBaseUrl/search/subject/${Uri.encodeComponent(kw)}',
    ).replace(queryParameters: const <String, String>{
      'type': '2',
      'responseGroup': 'large',
      'max_results': '3',
    });
    final textRes = await _getText(
      uri,
      notFoundMessage: kBgmSearchNoResultMessage,
    );
    if (!textRes.ok) return BgmResult.fail(textRes.error, textRes.message);
    final List<BgmSubject> list;
    try {
      list = parseBgmSearch(textRes.data!);
    } catch (_) {
      return const BgmResult.fail(BgmErrorKind.parse, kBgmParseErrorMessage);
    }
    if (list.isEmpty) {
      return const BgmResult.fail(
        BgmErrorKind.notFound,
        kBgmSearchNoResultMessage,
      );
    }
    return BgmResult.ok(List<BgmSubject>.unmodifiable(list));
  }

  /// 取条目分集（`/v0/episodes?subject_id=<id>&type=0&limit=100&offset=0`）。
  ///
  /// 按接口返回的 `total` 继续翻页直到取完，总集数上限 [kBgmMaxEpisodes]
  /// （500）。空列表 / 404 → `notFound`；有响应但没分集 → `empty`；
  /// 解析失败 → `parse`；网络 / 超时 → `network`。永不抛。
  Future<BgmResult<List<BgmEpisode>>> fetchEpisodes(int subjectId) async {
    if (subjectId <= 0) {
      return const BgmResult.fail(BgmErrorKind.notFound, '没有找到这个条目');
    }
    final out = <BgmEpisode>[];
    var offset = 0;
    var pages = 0;
    while (out.length < kBgmMaxEpisodes && pages < 10) {
      pages++;
      final uri = Uri.parse('$kBgmApiBaseUrl/v0/episodes')
          .replace(queryParameters: <String, String>{
        'subject_id': '$subjectId',
        'type': '0',
        'limit': '$kBgmEpisodePageSize',
        'offset': '$offset',
      });
      final textRes = await _getText(uri, notFoundMessage: '没有找到这个条目');
      if (!textRes.ok) return BgmResult.fail(textRes.error, textRes.message);
      final _BgmEpisodePage page;
      try {
        page = _parseBgmEpisodePage(textRes.data!);
      } catch (_) {
        return const BgmResult.fail(BgmErrorKind.parse, kBgmParseErrorMessage);
      }
      out.addAll(page.episodes);
      if (page.fetched <= 0) break;
      offset += page.fetched;
      if (page.total > 0) {
        if (offset >= page.total) break;
      } else if (page.fetched < kBgmEpisodePageSize) {
        break;
      }
      if (out.length >= kBgmMaxEpisodes) break;
    }
    if (out.isEmpty) {
      return const BgmResult.fail(BgmErrorKind.empty, kBgmNoEpisodesMessage);
    }
    final capped = out.length > kBgmMaxEpisodes
        ? out.sublist(0, kBgmMaxEpisodes)
        : out;
    return BgmResult.ok(List<BgmEpisode>.unmodifiable(capped));
  }

  /// 取某一集的评论（`next.bgm.tv/p1/episodes/<episodeId>/comments`）。
  ///
  /// - 命中内存缓存 → 直接返回，不再打接口；
  /// - 空数组 → `empty`（文案「这一集还没有评论」，不缓存，便于重试）；
  /// - 404 → `notFound`；解析失败 → `parse`；网络 → `network`。永不抛。
  Future<BgmResult<List<BgmComment>>> fetchComments(int episodeId) async {
    if (episodeId <= 0) {
      return const BgmResult.fail(BgmErrorKind.notFound, '没有找到这一集');
    }
    final cached = _commentCache[episodeId];
    if (cached != null) return BgmResult.ok(cached);
    final uri =
        Uri.parse('$kBgmNextApiBaseUrl/p1/episodes/$episodeId/comments');
    final textRes = await _getText(uri, notFoundMessage: '没有找到这一集');
    if (!textRes.ok) return BgmResult.fail(textRes.error, textRes.message);
    final List<BgmComment> list;
    try {
      list = parseBgmComments(textRes.data!);
    } catch (_) {
      return const BgmResult.fail(BgmErrorKind.parse, kBgmParseErrorMessage);
    }
    if (list.isEmpty) {
      return const BgmResult.fail(BgmErrorKind.empty, kBgmNoCommentsMessage);
    }
    final frozen = List<BgmComment>.unmodifiable(list);
    _commentCache[episodeId] = frozen;
    return BgmResult.ok(frozen);
  }
}
