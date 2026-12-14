// 由 app/tools/build_video_rules.dart 生成，勿手改。
// 来源：（没有 --index，内置清单为空）；生成时间：2026-12-14T13:31:27.842751Z；条数：0
//
// 重新生成：dart run app/tools/build_video_rules.dart --index <索引地址> [--limit 200]
// 清空内置清单：dart run app/tools/build_video_rules.dart
//
// 为什么是 Dart 常量而不是 assets：`app/pubspec.yaml` 由发布脚本
// 维护（不能手改），所以走与 `utils/gbk_table.dart` 相同的做法 ——
// 生成源码随包编译，运行时零 IO。
library;

/// 内置规则包版本（`yyyyMMddHHmm`，每次生成都更大）。
///
/// `video_rules:bundle_version` 记着上次灌入的版本；相等即跳过，
/// 所以「重新生成但内容没变」也会触发一次（幂等的）合并。
const int kBundledVideoRuleVersion = 202612142131;

/// 随包内置的规则（首次 / 升级时由 `video_rule_bundle_loader.dart`
/// 合并进本机，不覆盖用户手动停用的状态）。
const List<Map<String, dynamic>> kBundledVideoRules = [];
