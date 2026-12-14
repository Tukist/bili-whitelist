/// 视频规则源的本地存储（N1）：`shared_preferences` 单 key 存一整份 JSON。
///
/// 写法照 `services/book_source_store.dart`：
/// - 单 key（[storageKey]）整份读写，天然原子，不做多 key 分片；
/// - 读失败 / 坏 JSON 回空列表，**永不抛异常**；
/// - 脏数据**逐条过滤**（[isUsableVideoRule]：name / baseUrl 缺一个就丢）；
/// - 写失败静默返回 false，由 UI 决定提示；
/// - 上限 [maxRules]：超出时**拒绝整次写入**（不静默截断）。
///
/// 为什么不进 Gist：规则源是用户的私货，跟白名单的同步节拍无关；混进同一条
/// Gist 会让「改一条规则」触发白名单那边的冲突合并。与书源同口径。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_rule.dart';

/// 视频规则源存储。
class VideoRuleStore {
  /// 规则数量上限（超出时整次写入失败，见 [upsertAll]）。
  static const int maxRules = 100;

  /// shared_preferences key（JSON 数组）。
  static const String storageKey = 'video_rules:list';

  /// 全局单例（管理页 / 搜索页共用）。
  static final VideoRuleStore instance = VideoRuleStore();

  /// 公开构造：测试里新建实例模拟「重启后重读同一份存储」。
  VideoRuleStore();

  /// 读取全部规则（保持存储顺序）；空 / 损坏返回空列表。
  Future<List<VideoRule>> getAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return _read(prefs);
    } catch (_) {
      return const [];
    }
  }

  /// 按 id 取一条；不存在返回 null。
  Future<VideoRule?> getById(String id) async {
    final key = id.trim();
    if (key.isEmpty) return null;
    final all = await getAll();
    for (final rule in all) {
      if (rule.id == key) return rule;
    }
    return null;
  }

  /// 批量合并写入：按 [VideoRule.id] 覆盖同名项、新 id 追加；返回是否落盘成功。
  ///
  /// 合并而不是整体替换（导入通常是「再补几条」）；真要清空请用 [clear]。
  Future<bool> upsertAll(List<VideoRule> incoming) async {
    if (incoming.isEmpty) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = _read(prefs);
      final merged = <String, VideoRule>{for (final r in current) r.id: r};
      for (final raw in incoming) {
        final rule = normalizeVideoRule(raw);
        if (!isUsableVideoRule(rule)) continue;
        merged[rule.id] = rule;
      }
      final next = merged.values.toList();
      if (next.length > maxRules) return false;
      return _write(prefs, next);
    } catch (_) {
      return false;
    }
  }

  /// 按 id 删除；不存在也算成功（幂等）。
  Future<bool> remove(String id) async {
    final key = id.trim();
    if (key.isEmpty) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = _read(prefs);
      final next = [
        for (final r in current)
          if (r.id != key) r,
      ];
      if (next.length == current.length) return true;
      return _write(prefs, next);
    } catch (_) {
      return false;
    }
  }

  /// 切换启用状态；不存在返回 false。
  Future<bool> setEnabled(String id, bool enabled) async {
    final key = id.trim();
    if (key.isEmpty) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final current = _read(prefs);
      var hit = false;
      final next = <VideoRule>[];
      for (final r in current) {
        if (r.id == key) {
          hit = true;
          // 只换 enabled，其余字段原样保留（normalize 会把已归一的选择器再走一遍，
          // 是幂等的；这里显式绕开它，免得用户的规则串被二次改写）
          next.add(VideoRule(
            schema: r.schema,
            id: r.id,
            name: r.name,
            enabled: enabled,
            baseUrl: r.baseUrl,
            search: r.search,
            chapters: r.chapters,
            play: r.play,
            headers: r.headers,
          ));
        } else {
          next.add(r);
        }
      }
      if (!hit) return false;
      return _write(prefs, next);
    } catch (_) {
      return false;
    }
  }

  /// 清空全部规则（二次确认由调用方负责）；删 key 不留空数组。
  Future<bool> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!prefs.containsKey(storageKey)) return true;
      return await prefs.remove(storageKey);
    } catch (_) {
      return false;
    }
  }

  // ==================== 内部：读写 / 容错 ====================

  List<VideoRule> _read(SharedPreferences prefs) {
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    final decoded = _decodeLenient(raw);
    if (decoded is! List) return const [];
    final out = <VideoRule>[];
    final seen = <String>{};
    for (final e in decoded) {
      if (e is! Map) continue;
      final rule = parseVideoRule({
        for (final kv in e.entries) kv.key.toString(): kv.value,
      });
      // 脏数据过滤：没名字 / 没 baseUrl 的行留着也没用（见 isUsableVideoRule）。
      if (!isUsableVideoRule(rule)) continue;
      // 存储里理论上不会出现重复 id（upsert 按 id 合并），但手改 / 旧数据
      // 可能有 —— 保留第一条（存储顺序即用户看到的顺序）。
      if (!seen.add(rule.id)) continue;
      out.add(rule);
    }
    return out;
  }

  Object? _decodeLenient(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  Future<bool> _write(SharedPreferences prefs, List<VideoRule> list) async {
    try {
      final encoded = jsonEncode([for (final r in list) r.toJson()]);
      return await prefs.setString(storageKey, encoded);
    } catch (_) {
      return false;
    }
  }
}
