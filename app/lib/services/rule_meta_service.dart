/// 规则源搜索结果的 Bangumi 条目元数据（AJ2 批）：封面 + 评分 / 排名 /
/// 集数 / 播出日期。
///
/// ## 为什么单独一个服务
/// 规则源（第三方站）搜索结果只有标题和链接；用户常要靠「是不是这部番、
/// 多少分、几集、哪年播出」来认。Bangumi 匿名搜索接口（`responseGroup=large`）
/// 正好有这些字段，但每个条目一次请求 —— 只能当**附加信息**异步补：
/// - 永不抛（失败 / 无匹配只是没有元数据，列表照常显示）；
/// - 结果落 prefs 单 key [kRuleMetaCacheKey]（TTL 7 天，上限 500 条按 `at`
///   最旧淘汰，读失败回空、写失败静默、脏数据过滤）；
/// - 标题归一化复用 [normalizeDanmakuTitle]，挑选复用 [biliVideoTitleScore]
///   （「宁缺毋滥」：归一后相等或包含且长度比 ≥ 0.6 才认，不把别的番的
///   评分贴上去）。
///
/// ## 缓存格式
/// `rule_meta:cache` = `{归一化标题: {cover, score, rank, eps, airDate,
/// subjectId, at}}`（`at` 毫秒时间戳；不进 Gist）。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'bgm_api.dart';
import 'bili_danmaku_match.dart';

/// prefs 存储 key（`{归一化标题: {cover, score, rank, eps, airDate,
/// subjectId, at}}`）。
const String kRuleMetaCacheKey = 'rule_meta:cache';

/// 最多保留多少条元数据缓存（超限按 `at` 最旧淘汰）。
const int kRuleMetaMaxEntries = 500;

/// 缓存有效期（7 天；过期重新查 Bangumi）。
const Duration kRuleMetaTtl = Duration(days: 7);

/// 缓存有效期（毫秒）。
const int kRuleMetaTtlMs = 7 * 24 * 60 * 60 * 1000;

/// 批量补元数据的默认并发上限（别把接口打烦）。
const int kRuleMetaConcurrency = 2;

/// 标题匹配的最低长度比（与弹幕自动匹配同口径：一方包含另一方时短/长
/// 至少 0.6 才算同一部，防错评分）。
const double kRuleMetaTitleMinLengthRatio = 0.6;

// ---------------------------------------------------------------------------
// 数据模型
// ---------------------------------------------------------------------------

/// 一条搜索结果的 Bangumi 元数据（封面 / 评分 / 排名 / 集数 / 播出日期）。
class RuleSearchMeta {
  /// 封面 URL（已归一成 https；可能为空串）。
  final String cover;

  /// Bangumi 评分（如 8.2；缺省 null）。
  final double? score;

  /// 排名（缺省 null）。
  final int? rank;

  /// 集数（缺省 null）。
  final int? eps;

  /// 播出日期原文（如 `2013-04-07`；缺省空串）。
  final String airDate;

  /// Bangumi 条目 id（> 0 才有效）。
  final int subjectId;

  const RuleSearchMeta({
    this.cover = '',
    this.score,
    this.rank,
    this.eps,
    this.airDate = '',
    required this.subjectId,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'cover': cover,
        'score': score,
        'rank': rank,
        'eps': eps,
        'airDate': airDate,
        'subjectId': subjectId,
      };

  /// 容错解析（非对象 / `subjectId` 非法 → null；其余脏字段回落缺省）。
  static RuleSearchMeta? fromJson(dynamic raw) {
    final map = _asMap(raw);
    if (map == null) return null;
    final subjectId = _asInt(map['subjectId']);
    if (subjectId == null || subjectId <= 0) return null;
    final scoreRaw = _asDouble(map['score']);
    final score = (scoreRaw != null && scoreRaw.isFinite && scoreRaw > 0)
        ? scoreRaw
        : null;
    final rankRaw = _asInt(map['rank']);
    final rank = (rankRaw != null && rankRaw > 0) ? rankRaw : null;
    final epsRaw = _asInt(map['eps']);
    final eps = (epsRaw != null && epsRaw > 0) ? epsRaw : null;
    final coverRaw = map['cover'];
    final cover = coverRaw is String ? normalizeBgmImageUrl(coverRaw) : '';
    final airRaw = map['airDate'];
    final airDate = airRaw is String ? airRaw.trim() : '';
    return RuleSearchMeta(
      cover: cover,
      score: score,
      rank: rank,
      eps: eps,
      airDate: airDate,
      subjectId: subjectId,
    );
  }
}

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

/// 任意 JSON 值容错转 `Map<String, dynamic>`（不是对象返回 null）。
Map<String, dynamic>? _asMap(dynamic raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) {
    try {
      return Map<String, dynamic>.from(raw);
    } catch (_) {
      return null;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// 纯函数（可单测）
// ---------------------------------------------------------------------------

/// 标题归一化：直接复用弹幕匹配的 [normalizeDanmakuTitle]（全角转半角 /
/// 小写 / 去「第 N 季」「全集」「完结」等装饰与标点，只留中英文数字）。
String normalizeMetaTitle(String raw) => normalizeDanmakuTitle(raw);

/// 从 Bangumi 候选里挑与目标标题最匹配的一部（**宁缺毋滥**）。
///
/// 用 [biliVideoTitleScore] 打分：归一后相等 = 1.0；一方包含另一方且
/// 短/长比 ≥ [kRuleMetaTitleMinLengthRatio]（0.6）取比值；否则 0。
/// 每条候选取 `name` / `name_cn` 两者较高分；最高分（同分保留先出现的）
/// 且 > 0 才返回，否则 null（不把别的番的评分贴上去）。
BgmSubject? pickBestBgmSubject(List<BgmSubject> list, String title) {
  if (list.isEmpty) return null;
  final target = normalizeMetaTitle(title);
  if (target.isEmpty) return null;
  BgmSubject? best;
  var bestScore = 0.0;
  for (final s in list) {
    if (s.id <= 0) continue;
    var score = 0.0;
    for (final candidate in <String>[s.name, s.nameCn]) {
      final cur = biliVideoTitleScore(candidate, title);
      if (cur > score) score = cur;
    }
    if (score + 1e-9 < kRuleMetaTitleMinLengthRatio) continue;
    if (best == null || score > bestScore + 1e-9) {
      best = s;
      bestScore = score;
    }
  }
  return best;
}

// ---------------------------------------------------------------------------
// 元数据服务
// ---------------------------------------------------------------------------

/// 元数据缓存条目（带写入时间 `at`）。
class _RuleMetaCacheEntry {
  final RuleSearchMeta meta;
  final int at;

  const _RuleMetaCacheEntry(this.meta, this.at);
}

/// Bangumi 条目元数据服务：查缓存 → 查接口 → 挑匹配 → 写缓存。
///
/// 所有方法永不抛：失败 / 无匹配返回 null（或空表），页面照常显示结果。
class RuleMetaService {
  /// 测试注入：Bangumi 客户端（默认懒建 [BgmApi]）。
  final BgmApi? _apiOverride;

  RuleMetaService({BgmApi? api}) : _apiOverride = api;

  late final BgmApi _api = _apiOverride ?? BgmApi();

  /// 内存缓存（首次使用时从 prefs 读入，之后就地改 + 串行落盘）。
  Map<String, _RuleMetaCacheEntry>? _cache;

  /// 写盘串行尾（并发补元数据时两次落盘不能互相覆盖）。
  Future<void> _writeTail = Future<void>.value();

  /// 取某个标题的元数据（TTL 内直接走缓存；过期 / 没有才查 Bangumi）。
  ///
  /// 空标题 / 归一化为空 → null（不发请求）；网络 / 解析失败 / 没有匹配
  /// 条目 → null（不写缓存，下次可重试）；永不抛。
  Future<RuleSearchMeta?> lookup(String title) async {
    final trimmed = title.trim();
    final norm = normalizeMetaTitle(trimmed);
    if (trimmed.isEmpty || norm.isEmpty) return null;
    try {
      final cache = await _ensureCache();
      final now = DateTime.now().millisecondsSinceEpoch;
      final cached = cache[norm];
      if (cached != null && _isFresh(cached.at, now)) return cached.meta;

      final res = await _api.searchSubjectsLarge(trimmed);
      if (!res.ok) return null;
      final picked = pickBestBgmSubject(res.data ?? const <BgmSubject>[], trimmed);
      if (picked == null) return null;
      final meta = RuleSearchMeta(
        cover: picked.cover,
        score: picked.score,
        rank: picked.rank,
        eps: picked.eps,
        airDate: picked.airDate,
        subjectId: picked.id,
      );
      await _remember(norm, meta, now);
      return meta;
    } catch (_) {
      return null;
    }
  }

  /// 批量补元数据：标题按归一化去重保序，并发 [concurrency]（默认 2），
  /// 可取消（[isCancelled] 返回非 null 即停止，已拿到的结果保留）。
  ///
  /// 每拿到一条立即回调 `onResult(norm, meta)`（页面据此渐进刷新）；返回
  /// `{归一化标题: meta}`（没找到的不在表里）。永不抛。
  Future<Map<String, RuleSearchMeta>> enrichTitles(
    Iterable<String> titles, {
    int concurrency = kRuleMetaConcurrency,
    String? Function()? isCancelled,
    void Function(String norm, RuleSearchMeta meta)? onResult,
  }) async {
    // 归一化去重保序；保留第一次出现的原始标题做查询词。
    final normToRaw = <String, String>{};
    for (final raw in titles) {
      final t = raw.trim();
      if (t.isEmpty) continue;
      final norm = normalizeMetaTitle(t);
      if (norm.isEmpty) continue;
      normToRaw.putIfAbsent(norm, () => t);
    }
    if (normToRaw.isEmpty) return <String, RuleSearchMeta>{};
    final norms = normToRaw.keys.toList(growable: false);
    final limit = concurrency < 1 ? 1 : concurrency;
    final results = <String, RuleSearchMeta>{};
    var next = 0;
    var cancelled = false;

    bool stop() {
      if (cancelled) return true;
      try {
        if (isCancelled?.call() != null) cancelled = true;
      } catch (_) {
        cancelled = true;
      }
      return cancelled;
    }

    Future<void> worker() async {
      while (true) {
        if (stop()) return;
        final index = next++;
        if (index >= norms.length) return;
        final norm = norms[index];
        RuleSearchMeta? meta;
        try {
          meta = await lookup(normToRaw[norm]!);
        } catch (_) {
          meta = null;
        }
        if (meta == null) continue;
        if (stop()) return;
        results[norm] = meta;
        try {
          onResult?.call(norm, meta);
        } catch (_) {
          // 回调是 UI 刷新，异常不拖垮整批
        }
      }
    }

    final workers = limit < norms.length ? limit : norms.length;
    await Future.wait(<Future<void>>[
      for (var i = 0; i < workers; i++) worker(),
    ]);
    return results;
  }

  // ==================== 缓存 ====================

  /// 缓存是否还在 TTL 内（`at` 非法 / 0 视为过期）。
  bool _isFresh(int at, int now) {
    if (at <= 0) return false;
    return now - at < kRuleMetaTtlMs;
  }

  Future<Map<String, _RuleMetaCacheEntry>> _ensureCache() async {
    final cached = _cache;
    if (cached != null) return cached;
    final loaded = await _loadCache();
    return _cache ??= loaded;
  }

  /// 从 prefs 读缓存：坏 JSON / 非对象 → 空表；脏条目逐条跳过。
  Future<Map<String, _RuleMetaCacheEntry>> _loadCache() async {
    final out = <String, _RuleMetaCacheEntry>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kRuleMetaCacheKey);
      if (raw == null || raw.trim().isEmpty) return out;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return out;
      for (final e in decoded.entries) {
        final key = e.key.toString().trim();
        if (key.isEmpty) continue;
        final map = _asMap(e.value);
        if (map == null) continue;
        final meta = RuleSearchMeta.fromJson(map);
        if (meta == null) continue;
        final at = _asInt(map['at']);
        if (at == null || at <= 0) continue;
        out[key] = _RuleMetaCacheEntry(meta, at);
      }
    } catch (_) {
      return <String, _RuleMetaCacheEntry>{};
    }
    return out;
  }

  /// 记一条元数据：写内存 → 超上限按 `at` 最旧淘汰 → 串行落盘（写失败静默）。
  Future<void> _remember(String norm, RuleSearchMeta meta, int at) async {
    try {
      final cache = await _ensureCache();
      cache[norm] = _RuleMetaCacheEntry(meta, at);
      while (cache.length > kRuleMetaMaxEntries) {
        String? oldestKey;
        var oldestAt = 0;
        for (final e in cache.entries) {
          if (oldestKey == null || e.value.at < oldestAt) {
            oldestKey = e.key;
            oldestAt = e.value.at;
          }
        }
        if (oldestKey == null) break;
        cache.remove(oldestKey);
      }
      await _persist(cache);
    } catch (_) {
      // 写失败静默：元数据是附加信息，丢了下次重新查即可
    }
  }

  /// 落盘（串行尾；失败静默）。
  Future<void> _persist(Map<String, _RuleMetaCacheEntry> cache) {
    final encoded = jsonEncode(<String, dynamic>{
      for (final e in cache.entries)
        e.key: <String, dynamic>{
          ...e.value.meta.toJson(),
          'at': e.value.at,
        },
    });
    final task = _writeTail.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(kRuleMetaCacheKey, encoded);
      } catch (_) {
        // 写失败静默（同上）
      }
    });
    _writeTail = task;
    return task;
  }
}
