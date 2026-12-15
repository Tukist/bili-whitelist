/// 第三方视频规则源的观看历史存储（S 批）。
///
/// 写法照 [HistoryStore]（`history_store.dart`）：
/// - shared_preferences 单 key [storageKey] 存整表 JSON（**不进 Gist**）；
/// - 读失败 / 坏 JSON → 空列表，**永不抛**；
/// - 写失败静默（不影响播放主流程）；
/// - 脏条目逐条过滤（`ruleId` / `episodeUrl` 为空的跳过）。
///
/// 与 B 站历史分开存的原因：规则源没有 bvid / cid，续播需要的是「规则 + 集
/// URL + 集列表」，塞进 `history_store:entries` 会把 B 站历史页的合并、同步、
/// 来源标记全部污染。历史页用分段切换分别展示两张表。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/external_stream.dart';

/// 一条规则源观看历史。
///
/// [episodes] 存下整条集列表是为了「点历史直接续播」：播放页的源面板 /
/// 自动连播需要完整的集列表与当前集下标，缺了就只能重抓一次详情页。
/// 上限 [VideoRuleHistoryStore.maxEpisodesPerEntry] 集，防单条记录膨胀。
class VideoRuleHistoryEntry {
  /// 规则稳定 id（`VideoRule.id`）。
  final String ruleId;

  /// 规则显示名（规则被删后历史里仍能显示是哪个源）。
  final String ruleName;

  /// 作品名（标题栏 / 历史卡标题）。
  final String workTitle;

  /// 当前集名。
  final String episodeName;

  /// 当前集在 [episodes] 里的下标（0 起）。
  final int episodeIndex;

  /// 当前集页面地址（重新嗅探 / 续播用）。
  final String episodeUrl;

  /// 整条集列表（截断到上限）。
  final List<RuleEpisodeRef> episodes;

  /// 上次播放位置（毫秒）。
  final int positionMs;

  /// 总时长（毫秒；未知为 0）。
  final int durationMs;

  /// 最近一次观看时间（本地时间）。
  final DateTime updatedAt;

  const VideoRuleHistoryEntry({
    required this.ruleId,
    required this.ruleName,
    required this.workTitle,
    required this.episodeName,
    required this.episodeIndex,
    required this.episodeUrl,
    this.episodes = const [],
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
  });

  /// 去重主键：同一条规则的同一集视为同一条记录（覆盖更新）。
  String get key => '$ruleId#$episodeUrl';

  /// 是否是可以用的条目（缺规则 id 或集地址的脏数据丢弃）。
  bool get isValid =>
      ruleId.trim().isNotEmpty && episodeUrl.trim().isNotEmpty;

  factory VideoRuleHistoryEntry.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    final episodes = <RuleEpisodeRef>[];
    if (rawEpisodes is List) {
      for (final item in rawEpisodes) {
        if (item is! Map) continue;
        final name = item['name'] as String? ?? '';
        final url = item['url'] as String? ?? '';
        if (url.trim().isEmpty) continue;
        episodes.add(RuleEpisodeRef(name: name, url: url));
      }
    }
    return VideoRuleHistoryEntry(
      ruleId: json['ruleId'] as String? ?? '',
      ruleName: json['ruleName'] as String? ?? '',
      workTitle: json['workTitle'] as String? ?? '',
      episodeName: json['episodeName'] as String? ?? '',
      episodeIndex: (json['episodeIndex'] as num?)?.toInt() ?? 0,
      episodeUrl: json['episodeUrl'] as String? ?? '',
      episodes: episodes,
      positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      updatedAt: DateTime.tryParse(json['updatedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }

  Map<String, dynamic> toJson() => {
        'ruleId': ruleId,
        'ruleName': ruleName,
        'workTitle': workTitle,
        'episodeName': episodeName,
        'episodeIndex': episodeIndex,
        'episodeUrl': episodeUrl,
        'episodes': [
          for (final episode in episodes)
            {'name': episode.name, 'url': episode.url},
        ],
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt.toIso8601String(),
      };
}

/// 规则源观看历史存储（单例）。
class VideoRuleHistoryStore {
  /// 历史记录条数上限（超出按 updatedAt 倒序裁剪最早的）。
  static const int maxEntries = 200;

  /// 单条记录里存下的集列表上限（防一部长番把整条历史撑爆）。
  static const int maxEpisodesPerEntry = 500;

  /// shared_preferences key（JSON 数组）。
  static const String storageKey = 'video_history:list';

  static final VideoRuleHistoryStore instance = VideoRuleHistoryStore();

  VideoRuleHistoryStore();

  /// 读取全部记录，按 updatedAt 倒序（最近的在前）。
  Future<List<VideoRuleHistoryEntry>> getAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List;
      final entries = list
          .whereType<Map<String, dynamic>>()
          .map(VideoRuleHistoryEntry.fromJson)
          .where((e) => e.isValid)
          .map(_clampEpisodes)
          .toList();
      entries.sort(_compareUpdatedAtDesc);
      return entries;
    } catch (_) {
      // 数据损坏 / 读取失败：视为空历史（不崩溃、不影响播放）
      return const [];
    }
  }

  /// 新增 / 更新一条历史：同 `(ruleId, episodeUrl)` 覆盖；
  /// 按 updatedAt 倒序；超出 [maxEntries] 裁剪最早的。
  Future<void> addOrUpdate(VideoRuleHistoryEntry entry) async {
    if (!entry.isValid) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = await getAll();
      final normalized = _clampEpisodes(entry);
      final next = <VideoRuleHistoryEntry>[
        normalized,
        ...list.where((e) => e.key != normalized.key),
      ];
      next.sort(_compareUpdatedAtDesc);
      final trimmed =
          next.length > maxEntries ? next.sublist(0, maxEntries) : next;
      await prefs.setString(
        storageKey,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    } catch (_) {
      // 写入失败（存储异常等）：静默跳过，不影响播放主流程
    }
  }

  /// 删除单条历史（按 ruleId + episodeUrl）。
  Future<void> remove(String ruleId, String episodeUrl) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '$ruleId#$episodeUrl';
      final list = await getAll();
      final next = list.where((e) => e.key != key).toList();
      await prefs.setString(
        storageKey,
        jsonEncode(next.map((e) => e.toJson()).toList()),
      );
    } catch (_) {
      // 删除失败静默
    }
  }

  /// 清空全部规则源历史。
  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    } catch (_) {
      // 清空失败静默
    }
  }

  /// 集列表截断到上限（保留前 [maxEpisodesPerEntry] 集）。
  static VideoRuleHistoryEntry _clampEpisodes(VideoRuleHistoryEntry entry) {
    if (entry.episodes.length <= maxEpisodesPerEntry) return entry;
    return VideoRuleHistoryEntry(
      ruleId: entry.ruleId,
      ruleName: entry.ruleName,
      workTitle: entry.workTitle,
      episodeName: entry.episodeName,
      episodeIndex: entry.episodeIndex,
      episodeUrl: entry.episodeUrl,
      episodes: entry.episodes.sublist(0, maxEpisodesPerEntry),
      positionMs: entry.positionMs,
      durationMs: entry.durationMs,
      updatedAt: entry.updatedAt,
    );
  }

  /// updatedAt 倒序比较：解析失败（脏数据）视为最旧，排最后。
  static int _compareUpdatedAtDesc(
    VideoRuleHistoryEntry a,
    VideoRuleHistoryEntry b,
  ) =>
      b.updatedAt.compareTo(a.updatedAt);
}
