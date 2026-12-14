/// 内置包 / 远程索引 → 本机规则表的**合并策略**（O1，纯函数）。
///
/// 灌入（`video_rule_bundle_loader.dart`）与远程索引
/// （`video_rule_index_service.dart`）走的是同一套语义，所以只写这一份：
///
/// | 情况 | 结果 |
/// |------|------|
/// | 本机没有这个 id | 新增（`enabled` 取条目自己的值，缺省 true） |
/// | 本机有、来件 `version` **更高** | 替换规则字段，**保留本地 `enabled`** |
/// | 本机有、来件版本不更高（含相等 / 都为空） | 完全不动 |
/// | 合并后超过上限 | 优先保留本地已有，再按来件顺序补，其余丢弃并计数 |
///
/// 「保留本地 `enabled`」是硬要求：用户手动停掉的源不该因为一次索引更新又
/// 自己打开（与 `video_rule_page.dart` 导入时的口径一致）。
///
/// 本文件只依赖 `models/video_rule.dart`（纯 Dart，没有 Flutter / 网络）。
library;

import '../models/video_rule.dart';

/// 合并结果（整表 + 各类计数，UI 直接拿去拼一句话）。
class VideoRuleMergePlan {
  /// 合并后的整表（顺序 = 本地原有顺序 + 新增条目按来件顺序）。
  final List<VideoRule> rules;

  /// 新增条数（实际写进去的）。
  final int added;

  /// 因版本更高而替换的条数。
  final int updated;

  /// 来件里有、但版本不更高所以没动的条数。
  final int unchanged;

  /// 超出上限被丢掉的条数。
  final int truncated;

  const VideoRuleMergePlan({
    required this.rules,
    this.added = 0,
    this.updated = 0,
    this.unchanged = 0,
    this.truncated = 0,
  });

  /// 这次有没有真的改动（只影响「要不要写盘」，不决定版本号要不要落）。
  bool get changed => added > 0 || updated > 0;

  @override
  String toString() => 'VideoRuleMergePlan(+$added ~$updated =$unchanged '
      '截断$truncated, 共 ${rules.length})';
}

/// 把 [incoming] 合并进 [local]。
///
/// [maxRules] 由调用方传（`VideoRuleStore.maxRules`），这里不 import 存储层
/// —— 那个文件会牵进 `shared_preferences`，纯函数不该有这层依赖。
VideoRuleMergePlan mergeVideoRuleBundle({
  required List<VideoRule> local,
  required List<VideoRule> incoming,
  required int maxRules,
}) {
  final out = List<VideoRule>.of(local);
  final localIndex = <String, int>{};
  for (var i = 0; i < out.length; i++) {
    // 本地理论上不会重复 id（存储读入时已按 id 去重），保险起见取第一条
    localIndex.putIfAbsent(out[i].id, () => i);
  }

  // 待新增：用 Map 记住插入顺序，又允许同 id 后出现的条目覆盖前一条
  final pending = <String, VideoRule>{};
  var updated = 0;
  var unchanged = 0;

  for (final rule in incoming) {
    final at = localIndex[rule.id];
    if (at != null) {
      if (compareVideoRuleVersion(rule.version, out[at].version) > 0) {
        out[at] = rebuildVideoRule(rule, enabled: out[at].enabled);
        updated++;
      } else {
        unchanged++;
      }
      continue;
    }
    final prior = pending[rule.id];
    if (prior == null) {
      pending[rule.id] = rule;
    } else if (compareVideoRuleVersion(rule.version, prior.version) >= 0) {
      // 同一份索引里重复 id：版本不更低的那个胜（相等时后者覆盖，与生成
      // 工具的「后者覆盖前者」同口径）
      pending[rule.id] = rule;
    } else {
      unchanged++;
    }
  }

  final capacity = maxRules - out.length;
  final all = pending.values.toList();
  final take = capacity <= 0 ? 0 : (all.length <= capacity ? all.length : capacity);
  final taken = all.sublist(0, take);
  return VideoRuleMergePlan(
    rules: [...out, ...taken],
    added: taken.length,
    updated: updated,
    unchanged: unchanged,
    truncated: all.length - taken.length,
  );
}

/// 一批原始条目 → 规则列表（**永不抛**；坏条目只计数不阻断）。
///
/// 口径与 `video_rule_page.dart` 的导入一致：非对象 / 缺 `name` / 缺 `baseUrl`
/// 的条目丢掉并记一条原因；同一批里 id 重复时**后者覆盖前者**（版本不更低才覆盖）。
class VideoRuleParseBatch {
  final List<VideoRule> rules;
  final int badEntries;
  final List<String> problems;

  const VideoRuleParseBatch({
    this.rules = const [],
    this.badEntries = 0,
    this.problems = const [],
  });
}

VideoRuleParseBatch parseVideoRuleEntries(List<Object?> raw) {
  final byId = <String, VideoRule>{};
  final problems = <String>[];
  var bad = 0;
  for (var i = 0; i < raw.length; i++) {
    final item = raw[i];
    if (item is! Map) {
      bad++;
      problems.add('第 ${i + 1} 条不是对象');
      continue;
    }
    final VideoRule rule;
    try {
      rule = parseVideoRule({
        for (final entry in item.entries) entry.key.toString(): entry.value,
      });
    } catch (e) {
      bad++;
      problems.add('第 ${i + 1} 条解析失败：$e');
      continue;
    }
    if (rule.name.trim().isEmpty) {
      bad++;
      problems.add('第 ${i + 1} 条缺少 name');
      continue;
    }
    if (rule.baseUrl.trim().isEmpty) {
      bad++;
      problems.add('「${rule.name}」缺少 baseUrl');
      continue;
    }
    final prior = byId[rule.id];
    if (prior == null ||
        compareVideoRuleVersion(rule.version, prior.version) >= 0) {
      byId[rule.id] = rule;
    }
  }
  return VideoRuleParseBatch(
    rules: byId.values.toList(),
    badEntries: bad,
    problems: problems,
  );
}
