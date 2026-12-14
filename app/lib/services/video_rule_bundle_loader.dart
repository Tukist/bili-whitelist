/// 内置视频规则包的灌入（O1）：首次启动 / App 升级后用一次。
///
/// ## 它解决什么
/// 规则以前只能靠用户从剪贴板 / 文件一条条导入。现在规则清单可以由开发侧
/// 生成一个 Dart 常量（`video_rule_bundle.dart`，见
/// `app/tools/build_video_rules.dart`）随包发布；本文件负责在**升级后第一次
/// 启动时**把它合并进本机存储，用户什么都不用做。
///
/// ## 三条硬约定
/// 1. **只在版本变大时做一次**：`video_rules:bundle_version` 记着上次灌入的
///    包版本，`>=` 当前包版本就直接跳过 —— 否则每次启动都要重写一遍存储。
/// 2. **不覆盖用户的启用态**：同 id 的规则只有「内置版本更高」才替换字段，
///    `enabled` 永远保留本地的（用户手动停掉的源不该自己开回来）。
/// 3. **永不抛**：这里是启动路径，任何异常都不能冒到 UI；坏条目跳过并计数，
///    写盘失败只返回错误，下次启动再来一次（幂等）。
///
/// 合并本身的语义在 `video_rule_merge.dart`（与远程索引共用一份）。
library;

import 'package:shared_preferences/shared_preferences.dart';

import 'video_rule_bundle.dart';
import 'video_rule_merge.dart';
import 'video_rule_store.dart';

/// 上次灌入的内置包版本（`int`，见 `kBundledVideoRuleVersion`）。
const String kVideoRuleBundleVersionKey = 'video_rules:bundle_version';

/// 一次灌入的结果（也用于 `flutter test` 断言各种分支）。
class BundledSeedResult {
  /// 真的处理过了（存储写入成功 + 版本号已落盘）。
  final bool seeded;

  /// 版本没变，什么都没做。
  final bool skipped;

  /// 这次用的内置包版本。
  final int bundleVersion;

  /// 新增条数。
  final int added;

  /// 因内置版本更高而替换的条数。
  final int updated;

  /// 内置条目里版本不更高、保持本地的条数。
  final int unchanged;

  /// 坏条目条数（不是对象 / 缺 name / 缺 baseUrl）。
  final int badEntries;

  /// 超出存储上限被丢掉的内置条目数。
  final int truncated;

  /// 灌入后本机总条数（`skipped` 时是 null：没读存储，不编数字）。
  final int? total;

  /// 失败原因（非空时 [seeded] 为假）。
  final String? error;

  const BundledSeedResult({
    this.seeded = false,
    this.skipped = false,
    this.bundleVersion = 0,
    this.added = 0,
    this.updated = 0,
    this.unchanged = 0,
    this.badEntries = 0,
    this.truncated = 0,
    this.total,
    this.error,
  });

  bool get ok => error == null;

  /// 一句话（日志 / 测试断言用；UI 自己拼更细的文案）。
  String get summary {
    if (skipped) return '内置规则已是最新（版本 $bundleVersion），跳过';
    if (error != null) return '内置规则灌入失败：$error';
    final buffer = StringBuffer('内置规则：新增 $added / 更新 $updated');
    if (unchanged > 0) buffer.write(' / 未变 $unchanged');
    if (badEntries > 0) buffer.write(' / 坏条目 $badEntries');
    if (truncated > 0) buffer.write(' / 超限丢弃 $truncated');
    if (total != null) buffer.write('，本机共 $total 条');
    return buffer.toString();
  }

  @override
  String toString() => 'BundledSeedResult($summary)';
}

/// 需要时把内置规则灌进本机（**永不抛**）。
///
/// [store] / [bundle] / [bundleVersion] 只是给测试注入用的，正常运行不传：
/// 存储用全局单例、清单用生成出来的常量。
Future<BundledSeedResult> seedBundledVideoRulesIfNeeded({
  VideoRuleStore? store,
  List<Object?>? bundle,
  int? bundleVersion,
}) async {
  final version = bundleVersion ?? kBundledVideoRuleVersion;
  final entries = bundle ?? kBundledVideoRules;
  try {
    final prefs = await SharedPreferences.getInstance();
    final applied = prefs.getInt(kVideoRuleBundleVersionKey) ?? 0;
    if (applied >= version) {
      return BundledSeedResult(
        skipped: true,
        bundleVersion: version,
      );
    }

    // 空清单也要把版本号落下：否则每次启动都会重新走一遍（无害但白干活）
    if (entries.isEmpty) {
      final written = await prefs.setInt(kVideoRuleBundleVersionKey, version);
      return BundledSeedResult(
        seeded: written,
        bundleVersion: version,
        error: written ? null : '版本号写入失败',
      );
    }

    final batch = parseVideoRuleEntries(entries);
    final target = store ?? VideoRuleStore.instance;
    final local = await target.getAll();
    final plan = mergeVideoRuleBundle(
      local: local,
      incoming: batch.rules,
      maxRules: VideoRuleStore.maxRules,
    );

    if (plan.changed) {
      // 一次 upsertAll 写完（不逐条写：逐条会让「写一半崩了」留下半套规则）
      final ok = await target.upsertAll(plan.rules);
      if (!ok) {
        return BundledSeedResult(
          bundleVersion: version,
          added: plan.added,
          updated: plan.updated,
          unchanged: plan.unchanged,
          badEntries: batch.badEntries,
          truncated: plan.truncated,
          total: local.length,
          error: '规则写入失败（本机已有 ${local.length} 条，上限 '
              '${VideoRuleStore.maxRules} 条）',
        );
      }
    }

    final written = await prefs.setInt(kVideoRuleBundleVersionKey, version);
    return BundledSeedResult(
      seeded: written,
      bundleVersion: version,
      added: plan.added,
      updated: plan.updated,
      unchanged: plan.unchanged,
      badEntries: batch.badEntries,
      truncated: plan.truncated,
      total: plan.rules.length,
      error: written ? null : '版本号写入失败（下次启动会再试一次）',
    );
  } catch (e) {
    // 启动路径：读不到 prefs / 存储异常都只报告，不冒异常
    return BundledSeedResult(bundleVersion: version, error: '$e');
  }
}
