/// 视频源管理页（N2 / O1 / O2）：规则列表 + 导入 / 启停 / 删除 / 查看 JSON +
/// 远程索引更新。
///
/// ## 规则从哪来（三条路）
/// 1. **随包内置**（O1）：`services/video_rule_bundle.dart` 是
///    `app/tools/build_video_rules.dart` 生成的常量文件，首次启动 / 升级时由
///    `video_rule_bundle_loader.dart` 合并进本机。仓库里这份清单**初始为空**
///    —— 内置哪些站由发布方给一个索引地址生成，工具本身不认识任何具体站点。
/// 2. **用户自己导入**：剪贴板 / 文件（单个对象、数组、`{"rules":[…]}` 都认）。
/// 3. **远程索引（O2 起有默认值）**：本页 ⋮ →「从索引地址更新…」，地址框
///    预填「上次存的那份 → 否则内置默认仓库」（`kDefaultVideoRuleIndexUrl`，
///    与 Kazumi 同一个仓库），用默认值时多一行「默认仓库」小字；同一个地址
///    可以反复更新。首次启动时地址由 `seedDefaultIndexUrlIfNeeded` 自动写入，
///    启动 8 秒后还会静默检查一次（见 `playlist_page` 的启动序列）。
///
/// 后两条与内置包共用同一套合并语义（`video_rule_merge.dart`）：同 id 的规则
/// 只有 `version` 更高才替换字段，`enabled` **永远保留用户的选择**。
///
/// ## 导入口径
/// - 支持**单个对象**或**数组**；同名（id 相同）覆盖，但**保留原来的启用态**
///   （用户手动停用的源不会因为重新导入又自己打开）；
/// - 缺 name / baseUrl 的条目跳过并给出原因；坏 JSON 直接说「不是有效的 JSON」；
/// - 数量上限由 [VideoRuleStore.maxRules] 把关，超限整次写入失败（不静默截断）。
///
/// ## 导出规则（X 批）
/// ⋮ →「导出规则」：全部规则 `toJson()` 数组写进
/// `<应用支持目录>/rule_export/amoTV-rules-<时间>.json` 再走
/// `ShareService.shareFile`（系统分享）。规则里没有账号 / cookie / token
/// 之类凭据（只有 URL / 选择器 / headers 的 UA、Referer），导出不做额外脱敏。
///
/// ## 检查关键词（X 批）
/// 顶部一行「检查关键词：「…」（点此修改）」→ 弹框预填当前值 → 保存写 prefs
/// `video_rules:health_keyword`；单条检查 / 检查全部都读它（默认 `test`）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../cache/download_manager.dart' show fmtBytes;
import '../models/external_stream.dart';
import '../models/video_rule.dart';
import '../models/whitelist_video.dart';
import '../services/file_import_service.dart';
import '../services/rule_download_service.dart';
import '../services/share_service.dart';
import '../services/video_rule_bundle.dart';
import '../services/video_rule_health_service.dart';
import '../services/video_rule_index_service.dart';
import '../services/video_rule_store.dart';
import '../theme/app_palette.dart';
import '../theme/app_tokens.dart';
import '../utils/relative_time.dart';
import '../widgets/app_snack.dart';
import '../widgets/app_state_view.dart';
import 'player_page.dart';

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
///
/// 走模型的 [rebuildVideoRule]：以后 `VideoRule` 再加字段时这里不用跟着改
/// （O1 的 `version` 就是靠这一条没被丢掉）。
VideoRule videoRuleWithEnabled(VideoRule rule, bool enabled) =>
    rebuildVideoRule(rule, enabled: enabled);

/// 内置包版本号（`yyyyMMddHHmm`）→ 人看的 `2026-12-14 21:31`。
///
/// 不是 12 位数字就原样返回：手改过生成文件、或以后换了编号方式时，
/// 宁可显示原值也不要编一个日期出来。
String videoRuleBundleVersionLabel(int version) {
  final digits = version.toString();
  if (digits.length != 12) return digits;
  final year = digits.substring(0, 4);
  final month = digits.substring(4, 6);
  final day = digits.substring(6, 8);
  final hour = digits.substring(8, 10);
  final minute = digits.substring(10, 12);
  for (final part in [month, day, hour, minute]) {
    if (int.tryParse(part) == null) return digits;
  }
  return '$year-$month-$day $hour:$minute';
}

/// 页面顶部那行字（纯函数，单测直接钉文案）。
///
/// N=0 时不编一个「0 条」出来，而是直接说清「这版没内置，你可以填自己的
/// 索引」—— 否则用户只看到一行 0，不知道该做什么。
String videoRuleBundleStripText({int? ruleCount, int? version}) {
  final count = ruleCount ?? kBundledVideoRules.length;
  if (count <= 0) {
    return '本版未内置规则，可在「从索引地址更新…」里填你自己的索引';
  }
  final v = version ?? kBundledVideoRuleVersion;
  return '内置规则 $count 条 · 版本 ${videoRuleBundleVersionLabel(v)}';
}

/// 列表上方那行「共 N 个源 · …」。
///
/// 有内置规则时说「其中内置 M 条」；一条都没有时保留原来那句
/// 「本 App 不内置任何视频源」（那正是空包版本的实情）。
String videoRuleListHeaderText({required int total, int? bundled}) {
  final count = bundled ?? kBundledVideoRules.length;
  if (count <= 0) return '共 $total 个源 · 本 App 不内置任何视频源';
  return '共 $total 个源 · 其中内置 $count 条';
}

/// 「内置 N 条 / 仓库 M 条」（O2，页面顶部那行）。
///
/// 仓库数 = 本机总数 − 内置数：本机不按「来源」分账（导入 / 索引同步 / 内置
/// 混在一张表里），而内置的那几条是能精确知道的，所以用减法算来自仓库（索引 /
/// 手抄）的条数。内置比总数还大时按 0 处理，不出现负数。
String videoRuleInventoryText({required int total, int? bundled}) {
  final inner = bundled ?? kBundledVideoRules.length;
  final fromRepo = total - inner;
  return '内置 $inner 条 / 仓库 ${fromRepo < 0 ? 0 : fromRepo} 条';
}

/// 索引对话框里 URL 的初始值（O2）：优先上次存的那份，其次内置默认仓库。
///
/// 为什么清空之后对话框还会预填默认值、而启动时不会：对话框预填只是**给个
/// 起步值**，用户不想要直接清空再点更新即可；启动时的自动填回才是真正会
/// 「用户的选择被覆盖」的地方，那里有 `index_seeded` 把关。
String videoRuleIndexDialogUrl(String saved) {
  final value = saved.trim();
  return value.isEmpty ? kDefaultVideoRuleIndexUrl : value;
}

/// 索引对话框里那行「上次同步：…」（纯函数，单测直接钉文案）。
///
/// 没有记录时明确说「未同步」而不是留空 —— 空行会让人以为读取失败。
String videoRuleLastSyncText(String? atIso) {
  final raw = (atIso ?? '').trim();
  if (raw.isEmpty) return '上次同步：未同步';
  final at = DateTime.tryParse(raw)?.toLocal();
  if (at == null) return '上次同步：$raw';
  String two(int n) => n.toString().padLeft(2, '0');
  return '上次同步：${at.year}-${two(at.month)}-${two(at.day)} '
      '${two(at.hour)}:${two(at.minute)}';
}

/// 规则行副标题：xpath 源仍是 baseUrl（既有页面文案不变）；API 模式源在
/// 后面标出用到的模式（U 批：这类源现在能真跑，不再被当成「不支持」）。
String videoRuleTileSubtitle(VideoRule rule) {
  final tags = <String>[
    if (rule.searchMode == 'api') '搜索 API',
    if (rule.chapterMode == 'api') '章节 API',
  ];
  if (tags.isEmpty) return rule.baseUrl;
  return '${rule.baseUrl} · ${tags.join(' / ')}';
}

/// 导出规则用文件名：`amoTV-rules-YYYYMMDD-HHmmss.json`（X 批）。
String videoRuleExportFileName(DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return 'amoTV-rules-${at.year}${two(at.month)}${two(at.day)}-'
      '${two(at.hour)}${two(at.minute)}${two(at.second)}.json';
}

/// 导出文件内容：规则 `toJson()` 的**数组**（格式化 JSON）。
///
/// 规则模型里只有 URL / 选择器 / 播放参数与 headers 的 UA、Referer ——
/// 没有账号、cookie、token 之类凭据（规则本来就不存这些），导出不做额外
/// 脱敏，也不附带任何本机数据。
String videoRuleExportJson(List<VideoRule> rules) =>
    const JsonEncoder.withIndent('  ').convert([
      for (final rule in rules) rule.toJson(),
    ]);

/// 把规则写成导出文件，返回文件路径；失败返回 null（**永不抛**）。
///
/// 目录：`<应用支持目录>/rule_export/`（与备份同口径：FileProvider 只映射
/// `getFilesDir()`，不能写缓存目录，否则 `ShareService.shareFile` 起不来）。
Future<String?> writeVideoRuleExportFile(
  List<VideoRule> rules, {
  Directory? root,
  DateTime? now,
}) async {
  try {
    final base = root ??
        await getApplicationSupportDirectory()
            .timeout(const Duration(seconds: 2));
    final dir = Directory('${base.path}/rule_export');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final file = File(
      '${dir.path}/${videoRuleExportFileName(now ?? DateTime.now())}',
    );
    file.writeAsStringSync(videoRuleExportJson(rules), flush: true);
    return file.path;
  } catch (_) {
    return null;
  }
}

/// 视频源管理页。
class VideoRulePage extends StatefulWidget {
  /// 测试注入：规则存储（默认 [VideoRuleStore.instance]）。
  final VideoRuleStore? store;

  /// 测试注入：选文件（默认 [FileImportService]）。
  final FileImportService? fileImport;

  /// 测试注入：远程索引服务（默认真 Dio；单测注入假适配器）。
  final VideoRuleIndexService? indexService;

  /// 测试注入：规则源离线下载服务（默认单例）。
  final RuleDownloadService? downloadService;

  /// 测试注入：规则健康检查服务（默认新建一份，只读 prefs / 检查时走搜索服务）。
  final VideoRuleHealthService? healthService;

  /// 测试注入：导出规则写到哪个目录（null → `<应用支持目录>/rule_export/`）。
  final Directory? exportDir;

  const VideoRulePage({
    super.key,
    this.store,
    this.fileImport,
    this.indexService,
    this.downloadService,
    this.healthService,
    this.exportDir,
  });

  @override
  State<VideoRulePage> createState() => _VideoRulePageState();
}

class _VideoRulePageState extends State<VideoRulePage> {
  /// null = 还在读。
  List<VideoRule>? _rules;
  bool _importing = false;

  /// 一键同步是否在跑（同步中按钮转圈 + 禁用重复点击）。
  bool _syncing = false;

  /// 上次填过的索引地址（对话框预填；读不到就是空串）。
  String _savedIndexUrl = '';

  /// 上次索引同步时间（ISO；null = 没同步过，对话框里显示「未同步」）。
  String? _lastSyncAt;

  /// 上次同步失败的原因（v2.87.0；null = 没有失败记录）。
  ({String at, String message})? _lastError;

  /// 顶部分段：0 = 规则，1 = 已下载（T 批）。
  int _segment = 0;

  /// 已下载列表（null = 还在读）。
  List<RuleDownloadEntry>? _downloadEntries;

  /// 规则健康结果（ruleId → 上次检查结果；空 = 都没检查过）。
  Map<String, VideoRuleHealth> _health = const {};

  /// 「检查全部规则」是否在跑 + 进度 + 取消标记（V 批）。
  bool _checkingAll = false;
  bool _checkCancel = false;
  int _checkDone = 0;
  int _checkTotal = 0;

  /// 正在单条检查的规则 id（null = 没有）。
  String? _checkingRuleId;

  /// 检查用的关键词（X 批；读自 prefs，默认 `test`）。
  String _healthKeyword = kVideoRuleHealthDefaultKeyword;

  /// 「导出规则」是否在跑（写文件 + 调系统分享）。
  bool _exporting = false;

  VideoRuleStore get _store => widget.store ?? VideoRuleStore.instance;
  FileImportService get _file => widget.fileImport ?? const FileImportService();
  VideoRuleIndexService get _index =>
      widget.indexService ?? _defaultIndexService;
  RuleDownloadService get _downloads =>
      widget.downloadService ?? RuleDownloadService.instance;
  VideoRuleHealthService get _healthService =>
      widget.healthService ?? _defaultHealthService;

  /// 页面自己造一份（每帧 new 一个 Dio 没必要，但也不要放全局单例：
  /// 单测注入的假适配器必须优先）。
  late final VideoRuleIndexService _defaultIndexService =
      VideoRuleIndexService();
  late final VideoRuleHealthService _defaultHealthService =
      VideoRuleHealthService();

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final list = await _store.getAll();
    final savedUrl = await _index.loadSavedUrl();
    final lastSync = await _index.loadLastSync();
    final lastError = await _index.loadLastError();
    final downloads = await _downloads.getAll();
    final health = await _healthService.loadAll();
    final healthKeyword = await _healthService.loadKeyword();
    if (!mounted) return;
    setState(() {
      _rules = list;
      _savedIndexUrl = savedUrl;
      _lastSyncAt = lastSync?.at;
      _lastError = lastError;
      _downloadEntries = downloads;
      _health = health;
      _healthKeyword = healthKeyword;
    });
  }

  /// 只重读健康结果（检查完一条 / 一批后调用；不动规则列表）。
  Future<void> _loadHealth() async {
    final health = await _healthService.loadAll();
    if (!mounted) return;
    setState(() => _health = health);
  }

  /// 重新读一次「已下载」索引（切到已下载段 / 删除后）。
  Future<void> _reloadDownloads() async {
    final list = await _downloads.getAll();
    if (!mounted) return;
    setState(() => _downloadEntries = list);
  }

  // ==================== 一键同步（v2.87.0） ====================

  /// 显眼的一键同步：AppBar 按钮 / 顶部失败行共用这一条路径。
  ///
  /// - 地址为空（老用户 / 刚升级 / 手动清空）→ 先播种默认地址（内置仓库）；
  /// - 同步中禁用重复点击；
  /// - 成功 SnackBar「规则已同步：新增 X / 更新 Y / 跳过 Z」；
  /// - 失败 SnackBar 带原因 + 「重试」，同时顶部常驻失败行（失败不静默）。
  Future<void> _syncNow() async {
    if (_syncing || _importing) return;
    var url = _savedIndexUrl.trim();
    if (url.isEmpty) {
      try {
        await _index.seedDefaultIndexUrlIfNeeded();
        url = (await _index.loadSavedUrl()).trim();
      } catch (_) {
        url = '';
      }
      if (url.isEmpty) url = kDefaultVideoRuleIndexUrl;
      if (mounted) setState(() => _savedIndexUrl = url);
    }
    if (!mounted) return;
    setState(() => _syncing = true);
    try {
      final result = await _index.fetchIndex(url: url);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      if (result.ok) {
        AppSnack.show(
          context,
          '规则已同步：新增 ${result.added} / 更新 ${result.updated} / '
          '跳过 ${result.skipped}',
        );
      } else {
        AppSnack.show(
          context,
          '同步失败：${result.fatalError ?? '未知错误'}',
          kind: SnackKind.error,
          action: SnackBarAction(
            label: '重试',
            onPressed: () => unawaited(_syncNow()),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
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

  // ==================== 远程索引（O1） ====================

  /// ⋮ →「从索引地址更新…」：填地址 → 立即更新 → 结果一句话。
  ///
  /// 地址预填上次存的那份（`video_rules:index_url`），更新成功后服务自己会
  /// 把它再写一遍；结果文案固定是「新增 X / 更新 Y / 跳过 Z / 失败 N（原因）」。
  Future<void> _updateFromIndex() async {
    if (_importing) return;
    final usingDefault = _savedIndexUrl.trim().isEmpty;
    final url = await showDialog<String>(
      context: context,
      builder: (_) => _IndexUrlDialog(
        initialUrl: videoRuleIndexDialogUrl(_savedIndexUrl),
        lastSyncAt: _lastSyncAt,
        isDefaultRepository: usingDefault,
      ),
    );
    if (!mounted) return;
    if (url == null) return; // 取消
    if (url.isEmpty) {
      AppSnack.show(context, '先填一个索引地址', kind: SnackKind.error);
      return;
    }

    setState(() => _importing = true);
    try {
      final result = await _index.fetchIndex(url: url);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      AppSnack.show(
        context,
        result.summary,
        kind: result.ok ? SnackKind.info : SnackKind.error,
      );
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

  // ==================== 健康检查（V 批） ====================

  /// 检查单条规则（行菜单「检查这个源」）：跑一次搜索 → 写 prefs → 刷新角标。
  ///
  /// [VideoRuleHealthService.check] 本身永不抛；这里再兜一层，网络再差也只变成
  /// 「失败：<原因>」而不是把页面打崩。
  Future<void> _checkOne(VideoRule rule) async {
    if (_checkingAll || _checkingRuleId != null) return;
    setState(() => _checkingRuleId = rule.id);
    VideoRuleHealth health;
    try {
      health = await _healthService.check(rule, keyword: _healthKeyword);
    } catch (e) {
      health = VideoRuleHealth(
        ruleId: rule.id,
        status: VideoRuleHealthStatus.error,
        message: '检查失败：$e',
        at: DateTime.now(),
      );
    }
    if (!mounted) return;
    await _loadHealth();
    if (!mounted) return;
    setState(() => _checkingRuleId = null);
    AppSnack.show(context, '「${rule.name}」${health.describe}');
  }

  /// 检查全部规则（⋮「检查全部规则」）：并发 2、可取消、顶部显示进度。
  Future<void> _checkAllRules() async {
    if (_checkingAll || _importing || _syncing) return;
    final rules = _rules ?? await _store.getAll();
    if (!mounted) return;
    if (rules.isEmpty) {
      AppSnack.show(context, '还没有视频规则可检查');
      return;
    }
    setState(() {
      _checkingAll = true;
      _checkCancel = false;
      _checkDone = 0;
      _checkTotal = rules.length;
    });
    List<VideoRuleHealth> results = const [];
    try {
      results = await _healthService.checkAll(
        rules,
        keyword: _healthKeyword,
        onProgress: (done, total) {
          if (mounted) {
            setState(() {
              _checkDone = done;
              _checkTotal = total;
            });
          }
        },
        isCancelled: () => _checkCancel,
      );
    } finally {
      if (mounted) setState(() => _checkingAll = false);
    }
    if (!mounted) return;
    await _loadHealth();
    if (!mounted) return;
    final counts = <VideoRuleHealthStatus, int>{};
    for (final health in results) {
      counts[health.status] = (counts[health.status] ?? 0) + 1;
    }
    final parts = [
      for (final status in VideoRuleHealthStatus.values)
        if ((counts[status] ?? 0) > 0) '${status.label} ${counts[status]}',
    ];
    final body = parts.isEmpty ? '没有结果' : parts.join('、');
    final tail = _checkCancel
        ? '（已取消，检查了 ${results.length} / ${rules.length} 个）'
        : '';
    AppSnack.show(context, '检查完成：$body$tail');
  }

  /// 改检查用的关键词（X 批）：弹框预填当前值，保存即记住（写 prefs）。
  ///
  /// 默认关键词 `test` 对某些站搜不到东西，所以允许换成站点上常见的词；
  /// 之后的单条检查 / 检查全部都会用它。
  Future<void> _editHealthKeyword() async {
    if (_importing || _syncing || _checkingAll) return;
    final input = await showDialog<String>(
      context: context,
      builder: (_) => _HealthKeywordDialog(initial: _healthKeyword),
    );
    if (!mounted || input == null) return;
    final ok = await _healthService.setKeyword(input);
    if (!mounted) return;
    final saved = await _healthService.loadKeyword();
    if (!mounted) return;
    setState(() => _healthKeyword = saved);
    if (!ok) {
      AppSnack.show(context, '保存失败：关键词没写进去', kind: SnackKind.error);
      return;
    }
    AppSnack.show(context, '检查关键词已保存：「$saved」');
  }

  // ==================== 导出规则（X 批） ====================

  /// ⋮ →「导出规则」：全部规则 `toJson()` 数组写 JSON 文件 → 系统分享。
  ///
  /// 与「导出日志 / 导出备份」同口径：**先写文件再分享**；没有规则时给
  /// 一句提示，不调分享通道；分享成功不弹提示（系统面板本身就是反馈）。
  Future<void> _exportRules() async {
    if (_exporting || _importing || _syncing) return;
    final rules = _rules ?? await _store.getAll();
    if (!mounted) return;
    if (rules.isEmpty) {
      AppSnack.show(context, '还没有视频规则可导出');
      return;
    }
    setState(() => _exporting = true);
    try {
      final path = await writeVideoRuleExportFile(rules, root: widget.exportDir);
      if (!mounted) return;
      if (path == null) {
        AppSnack.show(context, '导出失败：写不了导出文件', kind: SnackKind.error);
        return;
      }
      final result = await ShareService.shareFile(
        path: path,
        mimeType: 'application/json',
        subject: 'amoTV 视频规则',
      );
      if (!mounted) return;
      if (!result.ok) {
        AppSnack.show(context, result.message, kind: SnackKind.error);
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  // ==================== 编辑 JSON（V 批） ====================

  /// 点一行（或行菜单「编辑 JSON」）打开编辑对话框；合法才 upsert 回存储。
  ///
  /// 校验失败在对话框里给原因、**不关弹窗也不静默丢弃**；取消不改任何东西。
  /// 名称（id）改了就按新 id 追加（原规则保留），成功台账里明说一句 ——
  /// 不做「改名即覆盖旧 id」这种会悄悄丢数据的操作。
  Future<void> _editRule(VideoRule rule) async {
    if (_importing || _syncing) return;
    final edited = await showDialog<VideoRule>(
      context: context,
      builder: (_) => _RuleEditDialog(rule: rule),
    );
    if (!mounted || edited == null) return;
    final ok = await _store.upsertAll([edited]);
    if (!mounted) return;
    if (!ok) {
      AppSnack.show(
        context,
        '保存失败：规则超过 ${VideoRuleStore.maxRules} 条或存储不可用',
        kind: SnackKind.error,
      );
      return;
    }
    await _load();
    if (!mounted) return;
    if (edited.id != rule.id) {
      AppSnack.show(
        context,
        '已保存为新规则「${edited.name}」（原规则「${rule.name}」保留）',
      );
    } else {
      AppSnack.show(context, '已保存「${edited.name}」');
    }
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
            key: const ValueKey('video-rule-sync'),
            tooltip: '同步规则',
            onPressed: (_syncing || _importing) ? null : () => unawaited(_syncNow()),
            icon: _syncing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
          IconButton(
            key: const ValueKey('video-rule-import-clipboard'),
            tooltip: '从剪贴板导入',
            onPressed: (_importing || _syncing) ? null : _importFromClipboard,
            icon: const Icon(Icons.content_paste_go),
          ),
          IconButton(
            key: const ValueKey('video-rule-import-file'),
            tooltip: '从文件导入',
            onPressed: (_importing || _syncing) ? null : _importFromFile,
            icon: const Icon(Icons.folder_open),
          ),
          PopupMenuButton<String>(
            key: const ValueKey('video-rule-menu'),
            tooltip: '更多',
            enabled: !_importing && !_syncing && !_checkingAll && !_exporting,
            onSelected: (value) {
              if (value == 'index') unawaited(_updateFromIndex());
              if (value == 'check_all') unawaited(_checkAllRules());
              if (value == 'export') unawaited(_exportRules());
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'index',
                child: Text('从索引地址更新…'),
              ),
              PopupMenuItem(
                value: 'check_all',
                child: Text('检查全部规则'),
              ),
              PopupMenuItem(
                value: 'export',
                child: Text('导出规则'),
              ),
            ],
          ),
        ],
      ),
      body: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    return Column(
      children: [
        _segmentSwitch(context),
        Expanded(
          child: _segment == 1 ? _downloadsBody(context) : _rulesBody(context),
        ),
      ],
    );
  }

  /// 顶部分段切换：规则 / 已下载（与历史页「B 站历史 / 视频源」同款）。
  Widget _segmentSwitch(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace8, kPagePadH, 0),
      child: SegmentedButton<int>(
        key: const ValueKey('video-rule-segment'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 0, label: Text('规则')),
          ButtonSegment(value: 1, label: Text('已下载')),
        ],
        selected: {_segment},
        onSelectionChanged: (set) {
          final next = set.first;
          if (next == _segment) return;
          setState(() => _segment = next);
          if (next == 1) unawaited(_reloadDownloads());
        },
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: theme.colorScheme.secondaryContainer,
          selectedForegroundColor: theme.colorScheme.onSecondaryContainer,
          foregroundColor: theme.colorScheme.onSurfaceVariant,
          textStyle: theme.textTheme.bodySmall,
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  Widget _rulesBody(BuildContext context) {
    final rules = _rules;
    if (rules == null) {
      return const AppLoadingHero(title: '正在读取视频源…', seed: 'videorule');
    }
    if (rules.isEmpty) {
      return Column(
        children: [
          _statusStrip(total: 0),
          Expanded(
            child: AppStateView(
              kind: AppStateKind.empty,
              title: '还没有视频源规则',
              subtitle: '规则由你自己导入；本 App 不内置任何视频源。\n'
                  '首次启动会自动填好内置仓库地址，也可以粘贴一段规则 JSON 导入。',
              actionLabel: '从剪贴板导入',
              onAction: _importFromClipboard,
              illustrationSeed: 'videorule',
            ),
          ),
        ],
      );
    }
    final bundled = kBundledVideoRules.length;
    return Column(
      children: [
        _statusStrip(total: rules.length),
        Padding(
          padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace8, kPagePadH, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  videoRuleListHeaderText(
                    total: rules.length,
                    bundled: bundled,
                  ),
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
            padding: EdgeInsets.only(
              top: kSpace8,
              bottom: kSpace24 + MediaQuery.viewPaddingOf(context).bottom,
            ),
            itemCount: rules.length,
            separatorBuilder: (_, __) => const Divider(height: 1, indent: kPagePadH),
            itemBuilder: (context, i) => _ruleTile(context, rules[i]),
          ),
        ),
      ],
    );
  }

  // ==================== 已下载（T 批） ====================

  Widget _downloadsBody(BuildContext context) {
    final entries = _downloadEntries;
    if (entries == null) {
      return const AppLoadingHero(title: '正在读取已下载…', seed: 'ruledownload');
    }
    if (entries.isEmpty) {
      return const AppStateView(
        kind: AppStateKind.empty,
        title: '还没有下载',
        subtitle: '在规则源播放页的「源 · 线路」面板里点「下载本集」，\n'
            '下载完成后断网也能在这里播放。',
        illustrationSeed: 'ruledownload',
      );
    }
    return ListView.separated(
      padding: EdgeInsets.only(
        top: kSpace8,
        bottom: kSpace24 + MediaQuery.viewPaddingOf(context).bottom,
      ),
      itemCount: entries.length,
      separatorBuilder: (_, __) => const Divider(height: 1, indent: kPagePadH),
      itemBuilder: (context, i) => _downloadTile(context, entries[i]),
    );
  }

  Widget _downloadTile(BuildContext context, RuleDownloadEntry entry) {
    final palette = context.palette;
    final title =
        entry.workTitle.trim().isEmpty ? entry.ruleName : entry.workTitle;
    final parts = <String>[
      if (entry.episodeName.trim().isNotEmpty) entry.episodeName.trim(),
      fmtBytes(entry.sizeBytes),
      fmtRelativeTime(entry.savedAt),
    ];
    return ListTile(
      key: ValueKey('rule-download-${entry.id}'),
      leading: Container(
        width: 56,
        height: 40,
        decoration: BoxDecoration(
          color: palette.inkWash,
          borderRadius: BorderRadius.circular(kRadiusSm),
        ),
        child: Icon(Icons.movie_outlined, color: palette.inkText, size: 22),
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kTypeTitleS.copyWith(color: kInkBlack),
      ),
      subtitle: Text(
        parts.join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kTypeBodyS.copyWith(color: kInkGray50),
      ),
      onTap: () => _playDownload(entry),
      trailing: IconButton(
        key: ValueKey('rule-download-delete-${entry.id}'),
        tooltip: '删除下载',
        visualDensity: VisualDensity.compact,
        onPressed: () => unawaited(_deleteDownload(entry)),
        icon: Icon(Icons.delete_outline, color: palette.inkText),
      ),
    );
  }

  Future<void> _deleteDownload(RuleDownloadEntry entry) async {
    final title = entry.workTitle.trim().isEmpty
        ? entry.ruleName
        : entry.workTitle;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个下载？'),
        content: Text(
          '「$title」${entry.episodeName.trim().isEmpty ? '' : ' · ${entry.episodeName.trim()}'}'
          ' 的本地离线文件会一起删除（释放 ${fmtBytes(entry.sizeBytes)}），不可恢复。',
        ),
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
    await _downloads.remove(entry.id);
    if (!mounted) return;
    await _reloadDownloads();
    if (!mounted) return;
    AppSnack.show(context, '已删除下载');
  }

  /// 点已下载条目：直接用本地 `file://` 打开播放页（不发嗅探请求）。
  void _playDownload(RuleDownloadEntry entry) {
    final stream = _downloads.localStreamOf(entry);
    if (!stream.ok) {
      AppSnack.show(context, '这个下载找不到了，请重新下载', kind: SnackKind.error);
      return;
    }
    final rule = VideoRule(id: entry.ruleId, name: entry.ruleName, baseUrl: '');
    final episodes = entry.episodes.isNotEmpty
        ? entry.episodes
        : [
            RuleEpisodeRef(
              name: entry.episodeName,
              url: entry.filePath,
            ),
          ];
    final index = (entry.episodeIndex >= 0 &&
            entry.episodeIndex < episodes.length)
        ? entry.episodeIndex
        : 0;
    final ext = ExternalStream(
      url: stream.url,
      format: stream.isHls ? 'hls' : 'progressive',
      headers: stream.headers,
      episodes: episodes,
      episodeIndex: index,
      sourceName: entry.ruleName,
      title:
          entry.workTitle.trim().isEmpty ? entry.ruleName : entry.workTitle,
      roadName: '本地',
      rule: rule,
      episodeUrl: episodes[index].url,
    );
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => PlayerPage(
        video: WhitelistVideo(
          bvid: 'local:${entry.id}',
          cid: 0,
          title: entry.workTitle,
          cover: '',
          duration: entry.durationMs ~/ 1000,
          upName: entry.ruleName,
          addedAt: entry.savedAt.toIso8601String(),
        ),
        externalStream: ext,
        ruleDownloads: widget.downloadService,
      ),
    ));
  }

  /// 页面顶部那几行：内置包信息（O1）+ 本机/仓库条数 + 上次同步（O2）。
  ///
  /// [total] 为 null 表示规则列表还在读（那时只显示内置包那行）。
  Widget _statusStrip({int? total}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace8, kPagePadH, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            videoRuleBundleStripText(),
            key: const ValueKey('video-rule-bundle-info'),
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          if (total != null) ...[
            const SizedBox(height: kSpace4),
            Text(
              '${videoRuleInventoryText(total: total)} · '
              '${videoRuleLastSyncText(_lastSyncAt)}',
              key: const ValueKey('video-rule-inventory'),
              style: kTypeBodyS.copyWith(color: kInkGray50),
            ),
          ],
          const SizedBox(height: kSpace4),
          Text(
            '首次启动会自动填入内置仓库，并在启动时每天检查一次更新；'
            '清空地址后不再联网。',
            key: const ValueKey('video-rule-auto-sync-hint'),
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          // 检查用的关键词（X 批）：点一下改，保存即记住
          InkWell(
            key: const ValueKey('video-rule-health-keyword'),
            onTap: (_importing || _syncing || _checkingAll)
                ? null
                : () => unawaited(_editHealthKeyword()),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '检查关键词：「$_healthKeyword」（点此修改）',
                key: const ValueKey('video-rule-health-keyword-text'),
                style: kTypeBodyS.copyWith(color: kInkGray50),
              ),
            ),
          ),
          if (_syncing) ...[
            const SizedBox(height: kSpace4),
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: kSpace8),
                Text(
                  '正在同步…',
                  key: const ValueKey('video-rule-syncing'),
                  style: kTypeBodyS.copyWith(color: kInkGray50),
                ),
              ],
            ),
          ],
          if (_checkingAll) ...[
            const SizedBox(height: kSpace4),
            Row(
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: kSpace8),
                Expanded(
                  child: Text(
                    '正在检查规则 $_checkDone/$_checkTotal…',
                    key: const ValueKey('video-rule-health-progress'),
                    style: kTypeBodyS.copyWith(color: kInkGray50),
                  ),
                ),
                TextButton(
                  key: const ValueKey('video-rule-health-cancel'),
                  onPressed: _checkCancel
                      ? null
                      : () => setState(() => _checkCancel = true),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(48, 32),
                  ),
                  child: const Text('取消'),
                ),
              ],
            ),
          ],
          if (_lastError != null) ...[
            const SizedBox(height: kSpace4),
            InkWell(
              key: const ValueKey('video-rule-last-error'),
              onTap: _syncing ? null : () => unawaited(_syncNow()),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '上次同步失败：${_lastError!.message}（点此重试）',
                  style: kTypeBodyS.copyWith(color: kError),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 健康状态角标：绿「可用 N 条」/ 灰「无结果」/ 黄「不支持」/ 红「失败」/ 灰「未检查」。
  ///
  /// 颜色只用主题里的语义色（[kSuccess] / [kError] / [kInkGray50] / accent），
  /// 不写字面量 —— 换配色配方时角标会自己跟着变（与书源管理页同款）。
  Widget _healthBadge(BuildContext context, VideoRule rule) {
    final palette = context.palette;
    if (_checkingRuleId == rule.id) {
      return Text(
        '检查中…',
        key: ValueKey('video-rule-health-${rule.id}'),
        style: kTypeBodyS.copyWith(color: kInkGray50, fontSize: 11),
      );
    }
    final health = _health[rule.id];
    final (label, color) = switch (health?.status) {
      null => ('未检查', kInkGray50),
      VideoRuleHealthStatus.ok => (health!.label, kSuccess),
      VideoRuleHealthStatus.noResult => (health!.label, kInkGray70),
      VideoRuleHealthStatus.unsupported => (health!.label, palette.accent),
      VideoRuleHealthStatus.error => (health!.label, kError),
    };
    return Container(
      key: ValueKey('video-rule-health-${rule.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(kRadiusSm),
        border: Border.all(color: color.withValues(alpha: .45)),
        color: color.withValues(alpha: .08),
      ),
      child: Text(
        label,
        style: kTypeBodyS.copyWith(color: color, fontSize: 11),
      ),
    );
  }

  /// 行菜单：检查这个源 / 编辑 JSON / 查看 JSON（长按仍直接看 JSON，保持旧习惯）。
  Widget _ruleTile(BuildContext context, VideoRule rule) {
    final palette = context.palette;
    final busy = _importing || _syncing || _checkingAll;
    return ListTile(
      key: ValueKey('video-rule-${rule.id}'),
      title: Text(
        rule.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kTypeTitleS.copyWith(color: kInkBlack),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            videoRuleTileSubtitle(rule),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          const SizedBox(height: 2),
          _healthBadge(context, rule),
        ],
      ),
      onTap: busy ? null : () => unawaited(_editRule(rule)),
      onLongPress: () => _showJson(rule),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Switch(
            key: ValueKey('video-rule-toggle-${rule.id}'),
            value: rule.enabled,
            onChanged: (value) => unawaited(_toggle(rule, value)),
          ),
          PopupMenuButton<String>(
            key: ValueKey('video-rule-row-menu-${rule.id}'),
            tooltip: '更多',
            enabled: !busy && _checkingRuleId == null,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 140),
            onSelected: (value) {
              if (value == 'check') unawaited(_checkOne(rule));
              if (value == 'edit') unawaited(_editRule(rule));
              if (value == 'json') _showJson(rule);
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'check', child: Text('检查这个源')),
              PopupMenuItem(value: 'edit', child: Text('编辑 JSON')),
              PopupMenuItem(value: 'json', child: Text('查看 JSON')),
            ],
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

/// 「从索引地址更新」的输入框。
///
/// 为什么单独一个 StatefulWidget：`TextEditingController` 必须活到**弹层退场
/// 动画结束**，如果在 `showDialog` 的 Future 返回后立刻 dispose，退场那一帧
/// 重建 TextField 就会撞上「used after being disposed」。让弹层自己管生命周期
/// 是最省事也最不容易再犯的写法。
class _IndexUrlDialog extends StatefulWidget {
  final String initialUrl;

  /// 上次同步时间（ISO；null = 未同步）。
  final String? lastSyncAt;

  /// 预填的是不是**内置默认仓库**（不是用户上次存的那份）。
  ///
  /// 是的话在输入框下面补一行小字，否则用户会以为这个地址是自己填过的。
  final bool isDefaultRepository;

  const _IndexUrlDialog({
    required this.initialUrl,
    this.lastSyncAt,
    this.isDefaultRepository = false,
  });

  @override
  State<_IndexUrlDialog> createState() => _IndexUrlDialogState();
}

class _IndexUrlDialogState extends State<_IndexUrlDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialUrl);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('从索引地址更新'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '填一个规则索引地址（.json）。支持规则数组、{"rules":[…]} 与 '
            '{"index":[…]} 三种写法；同一条规则只有版本更高才会覆盖，'
            '启停状态保持你现在的选择。\n'
            '填一次地址后，启动时会自动检查更新（每天最多一次）。',
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          const SizedBox(height: kSpace8),
          Text(
            videoRuleLastSyncText(widget.lastSyncAt),
            key: const ValueKey('video-rule-index-last-sync'),
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          const SizedBox(height: kSpace12),
          TextField(
            key: const ValueKey('video-rule-index-url'),
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              hintText: 'https://…/index.json',
              isDense: true,
            ),
          ),
          if (widget.isDefaultRepository) ...[
            const SizedBox(height: kSpace4),
            Text(
              '默认仓库（与 Kazumi 同一个规则仓库），可以直接用；'
              '不想要就清空这里。',
              key: const ValueKey('video-rule-index-default-hint'),
              style: kTypeBodyS.copyWith(color: kInkGray50),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('video-rule-index-apply'),
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('立即更新'),
        ),
      ],
    );
  }
}

/// 「编辑 JSON」对话框（V 批）。
///
/// 预填规则 `toJson()` 的格式化 JSON；「保存」时先 jsonDecode → parseVideoRule →
/// isUsableVideoRule 校验，不合法就在对话框里写原因（不关弹窗、不静默丢弃）；
/// 「取消」原样返回 null，页面不改任何东西。
///
/// 名称（id）变更：**允许改，但按新规则加入**（旧规则保留），输入时实时提示；
/// 预填里带着 `enabled`，没改它保存后启用状态就保持原样。
class _RuleEditDialog extends StatefulWidget {
  final VideoRule rule;

  const _RuleEditDialog({required this.rule});

  @override
  State<_RuleEditDialog> createState() => _RuleEditDialogState();
}

class _RuleEditDialogState extends State<_RuleEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: const JsonEncoder.withIndent('  ').convert(widget.rule.toJson()),
  );

  /// 校验失败原因（null = 没有错误）。
  String? _error;

  /// 名称 / id 变更提示（null = id 未变）。
  String? _renameHint;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onTextChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    _controller.dispose();
    super.dispose();
  }

  /// 实时看 id 有没有变（解析失败时只清提示，不打断输入）。
  void _onTextChanged() {
    String? hint;
    final text = _controller.text.trim();
    if (text.isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          final parsed = parseVideoRule({
            for (final e in decoded.entries) e.key.toString(): e.value,
          });
          if (parsed.id != widget.rule.id) {
            hint = '名称（id）已变更：保存后会作为新规则加入，'
                '原规则「${widget.rule.name}」保留';
          }
        }
      } catch (_) {
        // 输入到一半 JSON 不完整是常态，提示先清掉，保存时再报错
      }
    }
    if (hint != _renameHint || _error != null) {
      setState(() {
        _renameHint = hint;
        _error = null;
      });
    }
  }

  /// 校验并关闭：合法返回解析后的规则，不合法在对话框里给原因。
  void _save() {
    final text = _controller.text.trim();
    if (text.isEmpty) {
      setState(() => _error = '内容是空的');
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      setState(() => _error = '不是有效的 JSON');
      return;
    }
    if (decoded is! Map) {
      setState(() => _error = 'JSON 顶层应该是一个规则对象');
      return;
    }
    final parsed = parseVideoRule({
      for (final e in decoded.entries) e.key.toString(): e.value,
    });
    if (!isUsableVideoRule(parsed)) {
      final reason = parsed.name.trim().isEmpty
          ? '缺少 name'
          : (parsed.baseUrl.trim().isEmpty ? '缺少 baseUrl' : '缺少 name 或 baseUrl');
      setState(() => _error = reason);
      return;
    }
    Navigator.of(context).pop(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      title: const Text('编辑 JSON'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 280,
              child: TextField(
                key: const ValueKey('video-rule-edit-text'),
                controller: _controller,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                style: kTypeBodyS.copyWith(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(kRadiusSm),
                  ),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: kSpace8),
              Text(
                _error!,
                key: const ValueKey('video-rule-edit-error'),
                style: kTypeBodyS.copyWith(color: kError),
              ),
            ],
            if (_renameHint != null) ...[
              const SizedBox(height: kSpace8),
              Text(
                _renameHint!,
                key: const ValueKey('video-rule-edit-rename-hint'),
                style: kTypeBodyS.copyWith(color: palette.accentDeep),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('video-rule-edit-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('video-rule-edit-save'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 「检查用的关键词」输入框（X 批）。
///
/// 为什么单独一个 StatefulWidget：与 `_IndexUrlDialog` 同一条理由 ——
/// `TextEditingController` 必须活到弹层退场动画结束，不能在外面提前 dispose。
class _HealthKeywordDialog extends StatefulWidget {
  /// 预填的当前关键词。
  final String initial;

  const _HealthKeywordDialog({required this.initial});

  @override
  State<_HealthKeywordDialog> createState() => _HealthKeywordDialogState();
}

class _HealthKeywordDialogState extends State<_HealthKeywordDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('检查用的关键词'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '检查规则时用这个关键词搜一次（默认 test）。某些站搜不到 test，'
            '可以换成站点上常见的词。留空恢复默认。',
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          const SizedBox(height: kSpace12),
          TextField(
            key: const ValueKey('video-rule-health-keyword-input'),
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: kVideoRuleHealthDefaultKeyword,
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('video-rule-health-keyword-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('video-rule-health-keyword-save'),
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('保存'),
        ),
      ],
    );
  }
}
