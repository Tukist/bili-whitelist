/// 视频源搜索页（N2）：在已导入的规则源里搜番剧 → 进详情选线路 / 集。
///
/// ## 与书源搜索页同构，但没有任何 WebView
/// 规则源的搜索是「Dio 抓静态 HTML → 原生 DOM 求值」（见
/// `services/video_rule_service.dart`），所以本页**不需要**隐藏 WebView 宿主，
/// 也不需要引擎初始化 —— 搜索是纯网络 + 纯 Dart。
///
/// ## 状态与取消
/// 每个源一块，标题写「源名 · N 条 · 状态」：`ok` / `无结果` / `不支持` /
/// `失败`。单个源失败不影响其它源（服务层已经把异常折成状态）。
/// 搜索可取消（`_token` 代次），离开页面也令代次 +1 —— 回来的结果直接丢掉。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/video_rule.dart';
import '../services/search_history_store.dart';
import '../services/video_rule_bundle.dart';
import '../services/video_rule_service.dart';
import '../services/video_rule_store.dart';
import '../theme/app_palette.dart';
import '../theme/app_tokens.dart';
import '../widgets/app_snack.dart';
import '../widgets/app_state_view.dart';
import 'rule_detail_page.dart';
import 'video_rule_page.dart';

/// 首页「视频源」入口卡的 key（与 `kBiliCacheEntryKey` 同命名口径，测试用）。
const Key kVideoRuleEntryKey = Key('collections-video-rule-entry');

class RuleSearchPage extends StatefulWidget {
  /// 测试注入：规则存储（默认 [VideoRuleStore.instance]）。
  final VideoRuleStore? ruleStore;

  /// 测试注入：搜索历史（默认 [SearchHistoryStore.instance]）。
  final SearchHistoryStore? historyStore;

  /// 测试注入：搜索服务（默认 Dio + 真嗅探器；测试传假 fetcher）。
  final VideoRuleService? service;

  const RuleSearchPage({
    super.key,
    this.ruleStore,
    this.historyStore,
    this.service,
  });

  @override
  State<RuleSearchPage> createState() => _RuleSearchPageState();
}

class _RuleSearchPageState extends State<RuleSearchPage> {
  final TextEditingController _query = TextEditingController();

  /// null = 还在读规则。
  List<VideoRule>? _rules;
  List<String> _history = const [];

  /// null = 还没搜过。
  List<RuleSearchGroup>? _groups;
  bool _loading = false;
  String _keyword = '';

  /// 搜索代次：回来时对不上就整批丢掉（取消 / 重新搜 / 离开页面）。
  int _token = 0;

  VideoRuleStore get _store => widget.ruleStore ?? VideoRuleStore.instance;
  SearchHistoryStore get _historyStore =>
      widget.historyStore ?? SearchHistoryStore.instance;
  VideoRuleService get _service => widget.service ?? VideoRuleService();

  @override
  void initState() {
    super.initState();
    unawaited(_loadRules());
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    _token++; // 页面走了：还在飞的搜索回来时 token 对不上，结果丢弃
    _query.dispose();
    super.dispose();
  }

  Future<void> _loadRules() async {
    final list = await _store.getAll();
    if (!mounted) return;
    setState(() => _rules = list);
  }

  Future<void> _loadHistory() async {
    final list = await _historyStore.getAll();
    if (!mounted) return;
    setState(() => _history = list);
  }

  Future<void> _remember(String keyword) async {
    final next = await _historyStore.add(keyword);
    if (!mounted) return;
    setState(() => _history = next);
  }

  // ==================== 搜索 ====================

  Future<void> _search(String raw) async {
    final keyword = raw.trim();
    if (keyword.isEmpty) {
      AppSnack.show(context, '先输入番剧名');
      return;
    }
    final rules = _rules;
    if (rules == null) return;
    final active = [
      for (final rule in rules)
        if (rule.enabled) rule,
    ];
    final token = ++_token;
    setState(() {
      _loading = true;
      _groups = null;
      _keyword = keyword;
    });
    _query.text = keyword;
    unawaited(_remember(keyword));

    if (active.isEmpty) {
      // 源全停用：不是错误，空态里说清楚（见 _body 的 render）
      setState(() => _loading = false);
      return;
    }
    try {
      final groups = await _service.searchAll(keyword, rules: active);
      if (!mounted || token != _token) return; // 取消 / 切页：丢弃
      setState(() {
        _groups = groups;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || token != _token) return;
      setState(() {
        _groups = [
          for (final rule in active)
            RuleSearchGroup(
              rule: rule,
              status: RuleSearchStatus.error,
              message: '搜索失败：$e',
            ),
        ];
        _loading = false;
      });
    }
  }

  /// 取消本轮搜索（结果回来时 token 不匹配，会被丢弃）。
  void _cancelSearch() {
    _token++;
    setState(() => _loading = false);
  }

  Future<void> _openRules() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VideoRulePage(store: widget.ruleStore),
      ),
    );
    await _loadRules();
  }

  void _openDetail(VideoRule rule, RuleSearchItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RuleDetailPage(
          rule: rule,
          url: item.url,
          seedTitle: item.name,
          service: widget.service,
        ),
      ),
    );
  }

  // ==================== 构建 ====================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('视频源搜索'),
        actions: [
          IconButton(
            key: const ValueKey('rule-search-manage'),
            tooltip: '视频源管理',
            onPressed: _openRules,
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: Column(
        children: [
          _searchBar(context),
          if (!_loading && _groups == null && _history.isNotEmpty)
            _historyBar(context),
          const Divider(height: 1),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  Widget _searchBar(BuildContext context) {
    final palette = context.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace12, kPagePadH, kSpace8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _query,
              textInputAction: TextInputAction.search,
              onSubmitted: _search,
              decoration: InputDecoration(
                hintText: '番剧名',
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                contentPadding:
                    const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(kRadiusMd),
                ),
              ),
            ),
          ),
          const SizedBox(width: kSpace8),
          FilledButton(
            onPressed: _loading ? _cancelSearch : () => _search(_query.text),
            style: FilledButton.styleFrom(
              backgroundColor: _loading ? palette.accentFill : palette.inkFill,
              foregroundColor: _loading ? palette.onAccent : palette.onInk,
              minimumSize: const Size(64, 48),
            ),
            child: Text(_loading ? '取消' : '搜索'),
          ),
        ],
      ),
    );
  }

  Widget _historyBar(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: kPagePadH),
        itemCount: _history.length,
        separatorBuilder: (_, __) => const SizedBox(width: kSpace8),
        itemBuilder: (context, i) => Center(
          child: ActionChip(
            label: Text(_history[i]),
            onPressed: () => _search(_history[i]),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    final rules = _rules;
    if (rules == null) {
      return const AppStateView(
        kind: AppStateKind.loading,
        title: '正在读取视频源…',
        illustrationSeed: 'rulesearch',
      );
    }
    if (rules.isEmpty) {
      // 内置清单为空时说「你自己导入」；有内置（O1）但本机一条都没有，说明
      // 灌入没成功，得指到管理页去，而不是让用户以为自己该去抄 JSON。
      final bundled = kBundledVideoRules.length;
      return AppStateView(
        kind: AppStateKind.empty,
        title: '还没有视频源规则',
        subtitle: bundled == 0
            ? '规则由你自己导入；本 App 不内置任何视频源。\n'
                '导入规则后，才能在这里搜索番剧。'
            : '本版内置了 $bundled 条规则，但本机一条都没有（灌入可能失败了）。\n'
                '去视频源管理页看看，或在那里「从索引地址更新…」。',
        actionLabel: '去管理视频源',
        onAction: _openRules,
        illustrationSeed: 'rulesearch',
      );
    }
    if (_loading) {
      return Column(
        children: [
          Expanded(
            child: AppStateView(
              kind: AppStateKind.loading,
              title: '正在搜索「$_keyword」…',
              illustrationSeed: 'rulesearch',
            ),
          ),
          Padding(
            padding: EdgeInsets.only(bottom: kSpace16 + bottomInset),
            child: TextButton(
              onPressed: _cancelSearch,
              child: const Text('取消搜索'),
            ),
          ),
        ],
      );
    }

    final groups = _groups;
    if (groups == null) {
      final enabled = rules.where((r) => r.enabled).length;
      if (enabled == 0) {
        return AppStateView(
          kind: AppStateKind.empty,
          title: '所有视频源都停用了',
          subtitle: '去视频源管理里启用至少一个，才能搜索。',
          actionLabel: '视频源管理',
          onAction: _openRules,
          illustrationSeed: 'rulesearch',
        );
      }
      return AppStateView(
        kind: AppStateKind.empty,
        title: '搜一部番剧',
        subtitle: '输入番剧名，在 $enabled 个已启用的视频源里查找',
        illustrationSeed: 'rulesearch',
      );
    }

    final total = groups.fold<int>(0, (n, g) => n + g.items.length);
    if (total == 0) {
      final allFailed = groups.isNotEmpty &&
          groups.every((g) =>
              g.status != RuleSearchStatus.ok &&
              g.status != RuleSearchStatus.noResult);
      final reasons = [
        for (final group in groups)
          if ((group.message ?? '').trim().isNotEmpty)
            '${group.sourceName}：${group.message}',
      ];
      return AppStateView(
        kind: AppStateKind.empty,
        title: allFailed ? '所有视频源都失败了' : '没有找到「$_keyword」',
        subtitle: reasons.take(3).join('\n'),
        actionLabel: '视频源管理',
        onAction: _openRules,
        illustrationSeed: 'rulesearch',
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: kSpace24),
      itemCount: groups.length,
      itemBuilder: (context, i) => _groupBlock(context, groups[i]),
    );
  }

  /// 一个源一块：标题「源名 · N 条 · 状态」+（有结果时）条目列表 /（无结果时）原因。
  Widget _groupBlock(BuildContext context, RuleSearchGroup group) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.only(top: kSpace8),
          padding: const EdgeInsets.fromLTRB(kPagePadH, 6, kPagePadH, 6),
          color: kPaperCool.withValues(alpha: .5),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${group.sourceName} · ${group.items.length} 条'
                  ' · ${ruleSearchStatusLabel(group.status)}',
                  style: kTypeTitleS.copyWith(color: kInkBlack),
                ),
              ),
            ],
          ),
        ),
        if (group.items.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace8, kPagePadH, kSpace8),
            child: Text(
              group.message ?? '没有结果',
              style: kTypeBodyS.copyWith(
                color: group.status == RuleSearchStatus.error
                    ? kError
                    : kInkGray50,
              ),
            ),
          )
        else
          for (final item in group.items) _itemTile(context, group.rule, item),
      ],
    );
  }

  Widget _itemTile(BuildContext context, VideoRule rule, RuleSearchItem item) {
    final host = Uri.tryParse(item.url)?.host ?? '';
    return InkWell(
      onTap: () => _openDetail(rule, item),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kPagePadH,
          vertical: kSpace8,
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: kPaperCool,
                borderRadius: BorderRadius.circular(kRadiusSm),
              ),
              child: Icon(Icons.movie_outlined,
                  size: 20, color: context.palette.inkText),
            ),
            const SizedBox(width: kSpace12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: kTypeTitleS.copyWith(color: kInkBlack),
                  ),
                  if (host.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      host,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: kTypeBodyS.copyWith(color: kInkGray50),
                    ),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: kInkGray50),
          ],
        ),
      ),
    );
  }
}

/// 搜索状态 → 一句中文（分组标题与状态行共用）。
String ruleSearchStatusLabel(RuleSearchStatus status) => switch (status) {
      RuleSearchStatus.ok => '正常',
      RuleSearchStatus.noResult => '无结果',
      RuleSearchStatus.unsupported => '不支持',
      RuleSearchStatus.error => '失败',
    };
