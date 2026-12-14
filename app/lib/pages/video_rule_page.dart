/// 视频源管理页（N2）：规则列表 + 导入 / 启停 / 删除 / 查看 JSON。
///
/// ## 这个 App **不内置任何视频源**
/// 规则全部由用户自己导入（剪贴板 / 文件）。页面上这句话是空态的主文案，
/// 不是装饰：内置规则意味着替用户决定看哪个站，也意味着站点一改版 App 就
/// 「坏了」，维护成本与合规风险都不该由客户端承担。
///
/// ## 导入口径
/// - 支持**单个对象**或**数组**；同名（id 相同）覆盖，但**保留原来的启用态**
///   （用户手动停用的源不会因为重新导入又自己打开）；
/// - 缺 name / baseUrl 的条目跳过并给出原因；坏 JSON 直接说「不是有效的 JSON」；
/// - 数量上限由 [VideoRuleStore.maxRules] 把关，超限整次写入失败（不静默截断）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/video_rule.dart';
import '../services/file_import_service.dart';
import '../services/video_rule_store.dart';
import '../theme/app_palette.dart';
import '../theme/app_tokens.dart';
import '../widgets/app_snack.dart';
import '../widgets/app_state_view.dart';

/// 一次 JSON 解析的结果（纯函数 [parseVideoRuleImport] 的返回值）。
class VideoRuleImportResult {
  /// 可入库的规则（已归一）。
  final List<VideoRule> rules;

  /// 被跳过的条目及原因（`缺少 name` / `不是对象` …）。
  final List<String> skipped;

  const VideoRuleImportResult({this.rules = const [], this.skipped = const []});

  bool get isEmpty => rules.isEmpty && skipped.isEmpty;
}

/// 解析导入文本里的规则（**永不抛**）。
///
/// [jsonText] 是剪贴板 / 文件里的原文；[decoded] 是已 `jsonDecode` 的结果
/// （测试可直接传对象，省一层文本包装）。两者都给时以 [decoded] 为准。
VideoRuleImportResult parseVideoRuleImport({
  String? jsonText,
  Object? decoded,
}) {
  Object? data = decoded;
  if (data == null) {
    final text = (jsonText ?? '').trim();
    if (text.isEmpty) {
      return const VideoRuleImportResult(skipped: ['内容是空的']);
    }
    try {
      data = jsonDecode(text);
    } catch (_) {
      return const VideoRuleImportResult(skipped: ['不是有效的 JSON']);
    }
  }
  final list = <Object?>[];
  if (data is List) {
    list.addAll(data);
  } else if (data is Map) {
    // 兼容「整包导出」：`{"rules":[...]}` 这种一层包装也认
    final nested = data['rules'];
    if (nested is List) {
      list.addAll(nested);
    } else {
      list.add(data);
    }
  } else {
    return const VideoRuleImportResult(skipped: ['JSON 顶层应该是对象或数组']);
  }

  final rules = <VideoRule>[];
  final skipped = <String>[];
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    if (item is! Map) {
      skipped.add('第 ${i + 1} 条不是对象');
      continue;
    }
    final rule = parseVideoRule({
      for (final entry in item.entries) entry.key.toString(): entry.value,
    });
    final name = rule.name.trim();
    if (name.isEmpty) {
      skipped.add('第 ${i + 1} 条缺少 name');
      continue;
    }
    if (rule.baseUrl.trim().isEmpty) {
      skipped.add('「$name」缺少 baseUrl');
      continue;
    }
    rules.add(rule);
  }
  return VideoRuleImportResult(rules: rules, skipped: skipped);
}

/// 只换 enabled、其余字段原样（导入覆盖时保留用户手动停用的状态）。
VideoRule videoRuleWithEnabled(VideoRule rule, bool enabled) => VideoRule(
      schema: rule.schema,
      id: rule.id,
      name: rule.name,
      enabled: enabled,
      baseUrl: rule.baseUrl,
      search: rule.search,
      chapters: rule.chapters,
      play: rule.play,
      headers: rule.headers,
    );

/// 视频源管理页。
class VideoRulePage extends StatefulWidget {
  /// 测试注入：规则存储（默认 [VideoRuleStore.instance]）。
  final VideoRuleStore? store;

  /// 测试注入：选文件（默认 [FileImportService]）。
  final FileImportService? fileImport;

  const VideoRulePage({super.key, this.store, this.fileImport});

  @override
  State<VideoRulePage> createState() => _VideoRulePageState();
}

class _VideoRulePageState extends State<VideoRulePage> {
  /// null = 还在读。
  List<VideoRule>? _rules;
  bool _importing = false;

  VideoRuleStore get _store => widget.store ?? VideoRuleStore.instance;
  FileImportService get _file => widget.fileImport ?? const FileImportService();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final list = await _store.getAll();
    if (!mounted) return;
    setState(() => _rules = list);
  }

  // ==================== 导入 ====================

  Future<void> _importFromClipboard() async {
    if (_importing) return;
    String? text;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text;
    } catch (_) {
      text = null;
    }
    if (!mounted) return;
    if (text == null || text.trim().isEmpty) {
      AppSnack.show(context, '剪贴板里没有文字', kind: SnackKind.error);
      return;
    }
    await _applyImport(parseVideoRuleImport(jsonText: text), source: '剪贴板');
  }

  Future<void> _importFromFile() async {
    if (_importing) return;
    final result = await _file.pickTextFile();
    if (!mounted) return;
    if (result.isCancelled) return;
    if (result.error != null) {
      AppSnack.show(context, result.error!, kind: SnackKind.error);
      return;
    }
    final file = result.file!;
    if (file.isBlank) {
      AppSnack.show(context, '这个文件是空的', kind: SnackKind.error);
      return;
    }
    await _applyImport(parseVideoRuleImport(jsonText: file.content), source: file.name);
  }

  Future<void> _applyImport(
    VideoRuleImportResult parsed, {
    required String source,
  }) async {
    if (!mounted) return;
    if (parsed.isEmpty) {
      AppSnack.show(context, '「$source」里没有可导入的规则', kind: SnackKind.error);
      return;
    }
    setState(() => _importing = true);
    try {
      final existing = _rules ?? await _store.getAll();
      final enabledById = {for (final rule in existing) rule.id: rule.enabled};
      final incoming = [
        for (final rule in parsed.rules)
          enabledById.containsKey(rule.id)
              ? videoRuleWithEnabled(rule, enabledById[rule.id]!)
              : rule,
      ];
      final ok = await _store.upsertAll(incoming);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      if (!ok) {
        AppSnack.show(
          context,
          '写入失败：规则超过 ${VideoRuleStore.maxRules} 条或存储不可用',
          kind: SnackKind.error,
        );
        return;
      }
      final skipped = parsed.skipped;
      final message = skipped.isEmpty
          ? '已导入 ${incoming.length} 个规则'
          : '已导入 ${incoming.length} 个（跳过 ${skipped.length} 个：'
              '${skipped.take(3).join('；')}${skipped.length > 3 ? '…' : ''}）';
      AppSnack.show(context, message);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  // ==================== 操作 ====================

  Future<void> _toggle(VideoRule rule, bool enabled) async {
    final ok = await _store.setEnabled(rule.id, enabled);
    if (!mounted) return;
    if (!ok) {
      AppSnack.show(context, '保存失败：规则可能已被删除', kind: SnackKind.error);
      return;
    }
    await _load();
  }

  Future<void> _delete(VideoRule rule) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个视频源？'),
        content: Text('「${rule.name}」的规则会从本机删除，不影响其它源。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    final ok = await _store.remove(rule.id);
    if (!mounted) return;
    if (!ok) {
      AppSnack.show(context, '删除失败', kind: SnackKind.error);
      return;
    }
    await _load();
  }

  void _showJson(VideoRule rule) {
    final text = const JsonEncoder.withIndent('  ').convert(rule.toJson());
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(rule.name),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              text,
              style: kTypeBodyS.copyWith(fontFamily: 'monospace'),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
              Navigator.of(ctx).pop();
            },
            child: const Text('复制'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  // ==================== 构建 ====================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('视频源'),
        actions: [
          IconButton(
            key: const ValueKey('video-rule-import-clipboard'),
            tooltip: '从剪贴板导入',
            onPressed: _importing ? null : _importFromClipboard,
            icon: const Icon(Icons.content_paste_go),
          ),
          IconButton(
            key: const ValueKey('video-rule-import-file'),
            tooltip: '从文件导入',
            onPressed: _importing ? null : _importFromFile,
            icon: const Icon(Icons.folder_open),
          ),
        ],
      ),
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    final rules = _rules;
    if (rules == null) {
      return const AppLoadingHero(title: '正在读取视频源…', seed: 'videorule');
    }
    if (rules.isEmpty) {
      return AppStateView(
        kind: AppStateKind.empty,
        title: '还没有视频源规则',
        subtitle: '规则由你自己导入；本 App 不内置任何视频源。\n'
            '可以粘贴一段规则 JSON，或从文件导入。',
        actionLabel: '从剪贴板导入',
        onAction: _importFromClipboard,
        illustrationSeed: 'videorule',
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace8, kPagePadH, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '共 ${rules.length} 个源 · 本 App 不内置任何视频源',
                  style: kTypeBodyS.copyWith(color: kInkGray50),
                ),
              ),
              if (_importing)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.only(top: kSpace8, bottom: kSpace24),
            itemCount: rules.length,
            separatorBuilder: (_, __) => const Divider(height: 1, indent: kPagePadH),
            itemBuilder: (context, i) => _ruleTile(context, rules[i]),
          ),
        ),
      ],
    );
  }

  Widget _ruleTile(BuildContext context, VideoRule rule) {
    final palette = context.palette;
    return ListTile(
      key: ValueKey('video-rule-${rule.id}'),
      title: Text(
        rule.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kTypeTitleS.copyWith(color: kInkBlack),
      ),
      subtitle: Text(
        rule.baseUrl,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kTypeBodyS.copyWith(color: kInkGray50),
      ),
      onLongPress: () => _showJson(rule),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(
            key: ValueKey('video-rule-toggle-${rule.id}'),
            value: rule.enabled,
            onChanged: (value) => unawaited(_toggle(rule, value)),
          ),
          IconButton(
            key: ValueKey('video-rule-delete-${rule.id}'),
            tooltip: '删除',
            visualDensity: VisualDensity.compact,
            onPressed: () => unawaited(_delete(rule)),
            icon: Icon(Icons.delete_outline, color: palette.inkText),
          ),
        ],
      ),
    );
  }
}
