/// 视频规则源健康检查（V 批）。
///
/// ## 它回答的是哪个问题
/// 「这条规则现在还能搜到东西吗？」—— 规则页里一排源，哪条挂了、哪条本版跑不了，
/// 用户原本只能逐条点进搜索页试。这里对**单条规则跑一次真实搜索**并归类，结果落到
/// 本机 prefs，管理页 / 搜索页直接显示角标的来源。
///
/// ## 为什么复用 [VideoRuleService.searchAll] 而不自己写抓取
/// 「按模式拼请求 → 抓页 / 抓 JSON → 跑选择器 / JSONPath → 归类成状态 + 一句原因」
/// 全在 `video_rule_service.dart` 里（含 API 模式、超时、静态不支持判定、永不抛）。
/// 本文件**只做编排**：给它一条规则，拿到分组后翻译成健康状态；抓取代码一行不复制。
///
/// ## 状态（判据都写在 [videoRuleHealthFromGroup] 里）
/// | 状态 | 判据 |
/// |---|---|
/// | [VideoRuleHealthStatus.ok] | 分组 `ok`，`count` = 命中条数 |
/// | [VideoRuleHealthStatus.noResult] | 请求成功但列表规则 / JSONPath 命中 0 条 |
/// | [VideoRuleHealthStatus.unsupported] | 本版跑不了这条规则（JS / 不认识的写法 / 缺配置），含原因 |
/// | [VideoRuleHealthStatus.error] | 网络 / 超时 / HTTP 状态 / 解析失败，含原因 |
///
/// ## 存储
/// 单 key [kVideoRuleHealthStorageKey]：`{ruleId: {status, count, message, at}}`，
/// 只留最近 [kVideoRuleHealthMaxEntries] 条；**不存原始 HTML**（几百 KB 的正文
/// 会把 prefs 撑爆，而且排查也用不上）。读失败 / 坏 JSON / 脏条目一律当没有 ——
/// 健康结果是辅助信息，坏掉不该让管理页打不开。
///
/// 检测是「批量打别人站点」的行为，[checkAll] 并发固定上限 2，可取消，永不抛。
///
/// ## 检查关键词（X 批）
/// 默认 `test` 对某些站搜不到东西，所以关键词存在 prefs
/// [kVideoRuleHealthKeywordKey]（`video_rules:health_keyword`）里可改：
/// [loadKeyword] / [setKeyword]；[check] / [checkAll] 不传 `keyword` 时读它
/// （显式传了就以传的为准；空串一律回落到默认 `test`）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_rule.dart';
import 'video_rule_service.dart';

/// prefs 存储 key（`{ruleId: 结果}`）。
const String kVideoRuleHealthStorageKey = 'video_rules:health';

/// 最多保留多少条检测结果（按检测时间裁最旧的）。
const int kVideoRuleHealthMaxEntries = 200;

/// 批量检测的并发上限（与书源健康检测同档，别把站点打烦）。
const int kVideoRuleHealthConcurrency = 2;

/// 默认探测关键词（中性词：不偏任何题材）。
const String kVideoRuleHealthDefaultKeyword = 'test';

/// prefs key：检查用的关键词（X 批；没设 / 空串 / 读失败 → 默认 `test`）。
const String kVideoRuleHealthKeywordKey = 'video_rules:health_keyword';

/// 健康状态（UI 按这个上色）。
enum VideoRuleHealthStatus {
  /// 能搜到东西。
  ok,

  /// 通了，但这个关键词一条都没搜到。
  noResult,

  /// 本版跑不了这条规则（JS 规则 / 不支持的 JSONPath / 缺配置）。
  unsupported,

  /// 网络 / 超时 / HTTP 状态 / 解析失败。
  error,
}

/// 状态的中文短语（角标与汇总文案共用）。
extension VideoRuleHealthStatusLabel on VideoRuleHealthStatus {
  /// 角标用的短词（`ok` 由 [VideoRuleHealth.label] 带上条数）。
  String get label => switch (this) {
        VideoRuleHealthStatus.ok => '可用',
        VideoRuleHealthStatus.noResult => '无结果',
        VideoRuleHealthStatus.unsupported => '不支持',
        VideoRuleHealthStatus.error => '失败',
      };
}

/// 一条规则的检测结果。
class VideoRuleHealth {
  /// 规则 id（[VideoRule.id]；空 id 的历史数据按名字派生）。
  final String ruleId;

  final VideoRuleHealthStatus status;

  /// 命中条数（只有 [VideoRuleHealthStatus.ok] 有意义，其余为 0）。
  final int count;

  /// 给人看的一句话（失败 / 不支持时是原因）。
  final String message;

  /// 检测时间。
  final DateTime at;

  const VideoRuleHealth({
    required this.ruleId,
    required this.status,
    required this.at,
    this.count = 0,
    this.message = '',
  });

  bool get isOk => status == VideoRuleHealthStatus.ok;

  /// 角标 / 分组标题上的一句话（「可用 12 条」「无结果」…）。
  String get label {
    if (status == VideoRuleHealthStatus.ok && count > 0) {
      return '可用 $count 条';
    }
    return status.label;
  }

  /// 完整说法（带原因）；没有 message 时退回 [label]。
  String get describe =>
      message.trim().isEmpty ? label : '$label：${message.trim()}';

  Map<String, dynamic> toJson() => {
        'status': status.name,
        'count': count,
        'message': message,
        'at': at.millisecondsSinceEpoch,
      };

  /// 解析一条；坏数据返回 null（调用方跳过，不崩）。
  static VideoRuleHealth? fromJson(String ruleId, Object? json) {
    final id = ruleId.trim();
    if (id.isEmpty || json is! Map) return null;
    final statusName = json['status'];
    VideoRuleHealthStatus? status;
    for (final s in VideoRuleHealthStatus.values) {
      if (s.name == statusName) status = s;
    }
    if (status == null) return null;
    final rawCount = json['count'];
    final count = rawCount is int ? (rawCount < 0 ? 0 : rawCount) : 0;
    final rawAt = json['at'];
    DateTime at;
    if (rawAt is int) {
      at = DateTime.fromMillisecondsSinceEpoch(rawAt);
    } else if (rawAt is String) {
      at = DateTime.tryParse(rawAt) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    } else {
      at = DateTime.fromMillisecondsSinceEpoch(0);
    }
    final rawMessage = json['message'];
    return VideoRuleHealth(
      ruleId: id,
      status: status,
      count: count,
      message: rawMessage is String ? rawMessage : '',
      at: at,
    );
  }

  @override
  String toString() => 'VideoRuleHealth($ruleId, ${status.name}, $count)';
}

/// 把一次搜索分组翻译成健康状态（**纯函数**，不碰网络）。
///
/// 搜索服务已经把「不支持 / 网络失败 / 没结果」分好了类，这里只做映射 +
/// 为空 message 补一句人话。API 规则的「规则用了本版不支持的写法：…」原样带出。
VideoRuleHealth videoRuleHealthFromGroup(
  RuleSearchGroup group, {
  required String ruleId,
  String keyword = '',
  DateTime? at,
}) {
  final what = keyword.trim().isEmpty ? kVideoRuleHealthDefaultKeyword : keyword.trim();
  final rawMessage = (group.message ?? '').trim();
  switch (group.status) {
    case RuleSearchStatus.ok:
      final count = group.items.length;
      return VideoRuleHealth(
        ruleId: ruleId,
        status: VideoRuleHealthStatus.ok,
        count: count,
        message: rawMessage.isEmpty ? '搜到 $count 条（关键词「$what」）' : rawMessage,
        at: at ?? DateTime.now(),
      );
    case RuleSearchStatus.noResult:
      return VideoRuleHealth(
        ruleId: ruleId,
        status: VideoRuleHealthStatus.noResult,
        message: rawMessage.isEmpty ? '规则没匹配到结果（站点改版或关键词不合适）' : rawMessage,
        at: at ?? DateTime.now(),
      );
    case RuleSearchStatus.unsupported:
      return VideoRuleHealth(
        ruleId: ruleId,
        status: VideoRuleHealthStatus.unsupported,
        message: rawMessage.isEmpty ? '本版不支持这条规则的写法' : rawMessage,
        at: at ?? DateTime.now(),
      );
    case RuleSearchStatus.error:
      return VideoRuleHealth(
        ruleId: ruleId,
        status: VideoRuleHealthStatus.error,
        message: rawMessage.isEmpty ? '请求失败' : rawMessage,
        at: at ?? DateTime.now(),
      );
  }
}

/// 视频规则源健康检查服务。
class VideoRuleHealthService {
  /// 搜索服务（默认新建一份 [VideoRuleService]；单测注入假实现）。
  final VideoRuleService? service;

  VideoRuleHealthService({this.service});

  VideoRuleService get _service => service ?? _defaultService;

  /// 默认服务懒建：只读 prefs（[loadAll] / [getHealth]）时不必 new 一个 Dio 客户端。
  late final VideoRuleService _defaultService = VideoRuleService();

  /// 内存副本（读一次 prefs，之后就地改 + 回写）。
  Map<String, VideoRuleHealth>? _cache;

  /// 写盘串行尾（两次探测同时落盘时不能互相覆盖）。
  Future<void> _writeTail = Future<void>.value();

  // ==================== 读 ====================

  /// 读回全部检测结果（坏数据跳过；读失败返回空表）。
  Future<Map<String, VideoRuleHealth>> loadAll() async {
    final map = await _ensureCache();
    return Map<String, VideoRuleHealth>.from(map);
  }

  /// 取某条规则的结果（没有 = 从没检查过）。
  Future<VideoRuleHealth?> getHealth(String ruleId) async {
    final map = await _ensureCache();
    return map[ruleId.trim()];
  }

  // ==================== 检查关键词（X 批） ====================

  /// 读检查用的关键词：prefs [kVideoRuleHealthKeywordKey] → 没设 / 空串 /
  /// 读失败一律回默认 [kVideoRuleHealthDefaultKeyword]（`test`）。
  Future<String> loadKeyword() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kVideoRuleHealthKeywordKey)?.trim() ?? '';
      return raw.isEmpty ? kVideoRuleHealthDefaultKeyword : raw;
    } catch (_) {
      return kVideoRuleHealthDefaultKeyword;
    }
  }

  /// 保存检查用的关键词（去首尾空白；空串归一成默认值 `test`）。
  /// 返回是否落盘成功（写失败不抛）。
  Future<bool> setKeyword(String keyword) async {
    final trimmed = keyword.trim();
    final word =
        trimmed.isEmpty ? kVideoRuleHealthDefaultKeyword : trimmed;
    try {
      final prefs = await SharedPreferences.getInstance();
      return await prefs.setString(kVideoRuleHealthKeywordKey, word);
    } catch (_) {
      return false;
    }
  }

  // ==================== 检查 ====================

  /// 对单条规则跑一次真实搜索并记录结果（**永不抛**）。
  ///
  /// 停用的规则也会被检查（用户正是在判断「要不要删它 / 重新打开它」），
  /// 所以传进 `searchAll` 之前显式把 `enabled` 翻成 true（与书源健康检测同口径）。
  /// 结果只留状态 / 条数 / 一句原因 / 时间 —— **不存原始 HTML**。
  ///
  /// [keyword] 不传 = 读 prefs 里保存的关键词（[loadKeyword]，默认 `test`）；
  /// 显式传了就以传的为准（空串回落到默认值）。
  Future<VideoRuleHealth> check(
    VideoRule rule, {
    String? keyword,
  }) async {
    final rawKeyword = keyword ?? await loadKeyword();
    final word = rawKeyword.trim().isEmpty
        ? kVideoRuleHealthDefaultKeyword
        : rawKeyword.trim();
    final id = rule.id.trim().isEmpty ? videoRuleIdFor(rule.name) : rule.id.trim();
    VideoRuleHealth health;
    try {
      final groups = await _service.searchAll(
        word,
        rules: [rebuildVideoRule(rule, enabled: true)],
        concurrency: 1,
      );
      if (groups.isEmpty) {
        health = VideoRuleHealth(
          ruleId: id,
          status: VideoRuleHealthStatus.error,
          message: '搜索没有返回结果（内部错误）',
          at: DateTime.now(),
        );
      } else {
        health = videoRuleHealthFromGroup(
          groups.first,
          ruleId: id,
          keyword: word,
        );
      }
    } catch (e) {
      // searchAll 契约上永不抛；这里兜住假实现 / 未来改动，检查失败不该炸页面
      health = VideoRuleHealth(
        ruleId: id,
        status: VideoRuleHealthStatus.error,
        message: '检查失败：$e',
        at: DateTime.now(),
      );
    }
    await _remember(health);
    return health;
  }

  /// 批量检查（并发 [concurrency]，可取消，带进度回调）。
  ///
  /// 返回**已完成**的那些（按入参顺序）；取消后没轮到的规则不返回、也不写盘 ——
  /// 它们还是上次的结果，用户能一眼看出「这次没检查到它」。
  ///
  /// [keyword] 不传 = 读 prefs 里保存的关键词（整批只读一次；默认 `test`）。
  Future<List<VideoRuleHealth>> checkAll(
    List<VideoRule> rules, {
    String? keyword,
    int concurrency = kVideoRuleHealthConcurrency,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (rules.isEmpty) return const [];
    final rawKeyword = keyword ?? await loadKeyword();
    final resolved = rawKeyword.trim().isEmpty
        ? kVideoRuleHealthDefaultKeyword
        : rawKeyword.trim();
    final limit = concurrency < 1 ? 1 : concurrency;
    final slots = List<VideoRuleHealth?>.filled(rules.length, null);
    var next = 0;
    var done = 0;
    var cancelled = false;

    Future<void> worker() async {
      while (true) {
        if (cancelled) return;
        final index = next++;
        if (index >= rules.length) return;
        if (isCancelled?.call() ?? false) {
          cancelled = true;
          return;
        }
        slots[index] = await check(rules[index], keyword: resolved);
        done++;
        onProgress?.call(done, rules.length);
      }
    }

    await Future.wait([
      for (var i = 0; i < (limit < rules.length ? limit : rules.length); i++)
        worker(),
    ]);
    return [for (final h in slots) if (h != null) h];
  }

  // ==================== 存储 ====================

  Future<Map<String, VideoRuleHealth>> _ensureCache() async {
    final cached = _cache;
    if (cached != null) return cached;
    final loaded = await _readFromPrefs();
    _cache ??= loaded;
    return _cache!;
  }

  Future<Map<String, VideoRuleHealth>> _readFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kVideoRuleHealthStorageKey);
      if (raw == null || raw.trim().isEmpty) return <String, VideoRuleHealth>{};
      final decoded = _decodeLenient(raw);
      if (decoded is! Map) return <String, VideoRuleHealth>{};
      final out = <String, VideoRuleHealth>{};
      for (final entry in decoded.entries) {
        final health = VideoRuleHealth.fromJson(
          entry.key.toString(),
          entry.value,
        );
        if (health != null) out[health.ruleId] = health;
      }
      return out;
    } catch (_) {
      // 存储异常：当作没检查过（不是让管理页打不开的理由）
      return <String, VideoRuleHealth>{};
    }
  }

  Object? _decodeLenient(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  /// 记一条结果：写内存 → 裁剪到 [kVideoRuleHealthMaxEntries] → 串行落盘。
  Future<void> _remember(VideoRuleHealth health) async {
    try {
      final map = await _ensureCache();
      map[health.ruleId] = health;
      if (map.length > kVideoRuleHealthMaxEntries) {
        // 按检测时间留最近的（同一时刻的按 ruleId 稳定排序，保证测试可预期）
        final entries = map.entries.toList()
          ..sort((a, b) {
            final byTime = b.value.at.compareTo(a.value.at);
            return byTime != 0 ? byTime : a.key.compareTo(b.key);
          });
        final kept = <String, VideoRuleHealth>{
          for (final e in entries.take(kVideoRuleHealthMaxEntries)) e.key: e.value,
        };
        map
          ..clear()
          ..addAll(kept);
      }
      await _persist(map);
    } catch (e) {
      // 写失败静默：健康结果是辅助信息，丢了下次再检查一遍就行
      debugPrint('[video_rule] 健康结果保存失败：$e');
    }
  }

  Future<void> _persist(Map<String, VideoRuleHealth> map) {
    final encoded = jsonEncode({
      for (final entry in map.entries) entry.key: entry.value.toJson(),
    });
    final task = _writeTail.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(kVideoRuleHealthStorageKey, encoded);
      } catch (_) {
        // 写失败静默（同上）
      }
    });
    _writeTail = task;
    return task;
  }

  /// 清空全部检测结果。
  Future<bool> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _cache = <String, VideoRuleHealth>{};
      if (!prefs.containsKey(kVideoRuleHealthStorageKey)) return true;
      return await prefs.remove(kVideoRuleHealthStorageKey);
    } catch (_) {
      return false;
    }
  }
}
