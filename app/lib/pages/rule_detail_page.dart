/// 视频详情 / 选集页（N2）：线路 chips + 该线路的集列表 → 播放。
///
/// ## 两次网络动作分开放
/// - 进页面先 `loadDetail`（抓一张详情页，纯 HTML 解析）——失败给「重试」；
/// - **点某一集**才做嗅探（`resolveStream`，原生无头 WebView）——这一步慢，
///   所以放在点击时而不是进页面时：用户可能只想看目录，不该为没点的集
///   等三秒。
///
/// ## 「规则失效」与「网络错误」要分开说
/// 抓到了页面但目录规则一条都没匹配到（站点改版 / 选择器写错）时，错误文案
/// 是「这个源的规则可能已失效」，而不是让用户以为网络不好、反复点重试。
///
/// ## 批量下载（X 批）
/// 长按任一集（或右上角「批量下载」）进选择模式 → 勾选多集 → 底部
/// 「下载选中的 N 集」一次排进 [RuleDownloadQueue]。队列是服务层单例
/// （[RuleDownloadQueue.instance]），入队后离开页面仍继续下；页面只挂监听，
/// dispose 时摘掉，销毁后不会再 setState。选择模式下点集 = 切换勾选、不播放。
///
/// ## 队列持久化提示 + 失败重试（Y 批）
/// 进页面读一次 `rule_download_queue:pending`（只读，**不自动恢复**）：
/// 记录存在且 ruleId 匹配时顶部挂 banner「上次下载中断：还剩 N 集（失败 M 集）」+
/// 「继续下载」/「忽略」。队列结束时若有失败集，SnackBar 给「重试失败的 M 集」
/// （[RuleDownloadQueue.retryFailed]）。
///
/// ## 下载整部（Z 批）
/// 右上角「下载整部」（key `rule-download-all`）：确认后把**当前线路**全部集
/// 按 `[0, episodes.length)` 一次排进 [RuleDownloadQueue]（复用串行 / 跳过已下载 /
/// 失败不阻塞 / 可取消）；确认文案带上已下载数 M；全部已下载只提示不入队；
/// 队列在跑时按钮禁用。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/external_stream.dart';
import '../models/video_rule.dart';
import '../models/whitelist_video.dart';
import '../services/rule_download_service.dart';
import '../services/video_rule_service.dart';
import '../theme/app_palette.dart';
import '../theme/app_tokens.dart';
import '../widgets/app_snack.dart';
import '../widgets/app_state_view.dart';
import 'player_page.dart';

/// 长番剧分段选集（W 批，参考 Kazumi 的 EpisodeRangeStrip）：每段 100 集。
const int kRuleEpisodeSegmentSize = 100;

/// 超过该集数才显示分段条；≤200 集保持原来的单列表样子。
const int kRuleEpisodeSegmentThreshold = 200;

/// 分段条段数（每 [kRuleEpisodeSegmentSize] 集一段；空列表 → 0）。
int ruleEpisodeSegmentCount(int totalEpisodes) {
  if (totalEpisodes <= 0) return 0;
  return (totalEpisodes + kRuleEpisodeSegmentSize - 1) ~/
      kRuleEpisodeSegmentSize;
}

/// 第 [segment] 段的标题（`1-100` / `101-200` …，末段按实际集数收尾）。
String ruleEpisodeSegmentLabel(int segment, int totalEpisodes) {
  final start = segment * kRuleEpisodeSegmentSize;
  final end = math.min(start + kRuleEpisodeSegmentSize, totalEpisodes);
  return '${start + 1}-$end';
}

class RuleDetailPage extends StatefulWidget {
  /// 规则（搜索命中时的那一条）。
  final VideoRule rule;

  /// 详情页地址（搜索结果里已归一成绝对地址）。
  final String url;

  /// API 模式搜索出来的原始 source 值（章节接口 `@source` 要用；U 批）。
  final String? source;

  /// 搜索结果里的标题（详情页取不到标题时兜底）。
  final String seedTitle;

  /// 测试注入：服务（默认 Dio + 真嗅探器）。
  final VideoRuleService? service;

  /// 测试注入：批量下载队列（默认 [RuleDownloadQueue.instance] 单例）。
  final RuleDownloadQueue? downloadQueue;

  const RuleDetailPage({
    super.key,
    required this.rule,
    required this.url,
    this.source,
    this.seedTitle = '',
    this.service,
    this.downloadQueue,
  });

  @override
  State<RuleDetailPage> createState() => _RuleDetailPageState();
}

class _RuleDetailPageState extends State<RuleDetailPage> {
  RuleDetailResult? _result;
  String? _error;
  bool _ruleLikelyBroken = false;
  bool _loading = true;
  int _roadIndex = 0;

  /// 当前分段下标（长番剧每 100 集一段；短番剧恒为 0）。
  int _segmentIndex = 0;

  /// 正在嗅探的集下标（-1 = 没有；挡连点，并在那一行显示进度）。
  int _resolvingIndex = -1;

  /// 批量下载队列（默认服务层单例：离开页面后队列照常跑）。
  RuleDownloadQueue get _queue =>
      widget.downloadQueue ?? RuleDownloadQueue.instance;

  /// 选择模式（长按集 / 右上角「批量下载」进入）；进入后点集不播放。
  bool _selecting = false;

  /// 已勾选的集下标（对应当前线路的集列表）。
  final Set<int> _selected = {};

  /// 队列最新状态快照（监听回调里更新）。
  RuleDownloadQueueSnapshot _queueSnapshot = const RuleDownloadQueueSnapshot();

  /// 上次中断留下的下载进度（Y 批；null = 没有 / 已忽略 / 已点继续）。
  RuleDownloadPending? _pending;

  VideoRuleService get _service => widget.service ?? VideoRuleService();

  String get _title {
    final fromPage = _result?.title.trim() ?? '';
    if (fromPage.isNotEmpty) return fromPage;
    final seed = widget.seedTitle.trim();
    return seed.isEmpty ? '选集' : seed;
  }

  @override
  void initState() {
    super.initState();
    _queue.addListener(_onQueueChanged);
    _queueSnapshot = _queue.snapshot;
    unawaited(_load());
    unawaited(_loadPending());
  }

  @override
  void dispose() {
    // 页面销毁后队列继续跑，但不再回调这里（避免对已销毁 State setState）
    _queue.removeListener(_onQueueChanged);
    super.dispose();
  }

  /// 只读一次 pending 挂 banner（**不自动恢复**：开跑会耗流量 / 起 WebView）。
  Future<void> _loadPending() async {
    final pending = await _queue.loadPending(ruleDownloadRuleId(widget.rule));
    if (!mounted || pending == null) return;
    setState(() => _pending = pending);
  }

  /// 「继续下载」：把 pending 里没跑到的 + 失败的集重新排队。
  Future<void> _resumePending() async {
    if (_pending == null) return;
    setState(() => _pending = null);
    final summary = await _queue.resumePending(widget.rule);
    if (!mounted) return;
    if (summary.busy) {
      AppSnack.show(context, '队列正在下载中，请稍候');
    }
  }

  /// 「忽略」：删掉 pending key，不再提示。
  Future<void> _dismissPending() async {
    setState(() => _pending = null);
    await _queue.clearPending();
  }

  void _onQueueChanged(RuleDownloadQueueSnapshot snapshot) {
    if (!mounted) return;
    final wasRunning = _queueSnapshot.isRunning;
    setState(() => _queueSnapshot = snapshot);
    if (wasRunning && !snapshot.isRunning && snapshot.failed > 0) {
      final m = snapshot.failed;
      AppSnack.show(
        context,
        '下载结束：$m 集失败',
        kind: SnackKind.error,
        action: SnackBarAction(
          label: '重试失败的 $m 集',
          onPressed: () => unawaited(_queue.retryFailed()),
        ),
      );
    }
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final result = await _service.loadDetail(
      widget.rule,
      widget.url,
      source: widget.source,
    );
    if (!mounted) return;
    setState(() {
      _result = result;
      _error = result.error;
      _ruleLikelyBroken = result.ruleLikelyBroken;
      _loading = false;
      _roadIndex = 0;
      _segmentIndex = 0;
    });
  }

  List<RuleRoad> get _roads => _result?.roads ?? const [];

  RuleRoad? get _currentRoad {
    if (_roads.isEmpty) return null;
    final index = _roadIndex < 0 || _roadIndex >= _roads.length ? 0 : _roadIndex;
    return _roads[index];
  }

  // ==================== 播放 ====================

  Future<void> _playEpisode(int index) async {
    final road = _currentRoad;
    if (road == null || _resolvingIndex >= 0) return;
    if (index < 0 || index >= road.episodes.length) return;
    final episode = road.episodes[index];
    setState(() {
      _resolvingIndex = index;
      // 当前集所在段自动对齐高亮（分段条）
      _segmentIndex = index ~/ kRuleEpisodeSegmentSize;
    });
    final stream = await _service.resolveStream(widget.rule, episode.url);
    if (!mounted) return;
    setState(() => _resolvingIndex = -1);
    if (!stream.ok) {
      AppSnack.show(
        context,
        '这一集取不到可播放的流：${ruleStreamFailureText(stream.error)}',
        kind: SnackKind.error,
      );
      return;
    }
    final refs = [
      for (final item in road.episodes)
        RuleEpisodeRef(name: item.name, url: item.url),
    ];
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerPage(
          // 外部流不读写 B 站数据；这个 video 只用来满足既有构造函数
          // （标题 / 时长等展示字段），bvid 用一个不会与真实视频撞的串。
          video: WhitelistVideo(
            bvid: 'rule_${widget.rule.id}',
            cid: index + 1,
            title: _title,
            cover: '',
            duration: 0,
            upName: widget.rule.name,
            addedAt: '',
          ),
          externalStream: ExternalStream(
            url: stream.url,
            audioUrl: null,
            format: stream.isHls ? 'hls' : 'progressive',
            headers: stream.headers.isEmpty
                ? widget.rule.headers.toRequestHeaders()
                : stream.headers,
            episodes: refs,
            episodeIndex: index,
            sourceName: widget.rule.name,
            title: _title,
            roadName: road.name,
            rule: widget.rule,
            episodeUrl: episode.url,
            timeoutMs: widget.rule.play.timeoutMs,
          ),
        ),
      ),
    );
  }

  // ==================== 批量下载（X 批） ====================

  /// 进选择模式并选中这一集（长按 / 右上角按钮进入）。
  void _enterSelecting([int? index]) {
    setState(() {
      _selecting = true;
      if (index != null) {
        _selected.add(index);
      }
    });
  }

  /// 退出选择模式并清空勾选。
  void _exitSelecting() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggleSelected(int index) {
    setState(() {
      if (!_selected.remove(index)) _selected.add(index);
    });
  }

  /// 全选 / 取消全选（对当前线路的全部集）。
  void _toggleSelectAll() {
    final road = _currentRoad;
    if (road == null) return;
    final total = road.episodes.length;
    setState(() {
      if (_selected.length >= total) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll([for (var i = 0; i < total; i++) i]);
      }
    });
  }

  /// 长按某一集：非选择模式 = 进入选择模式并选中它；已在选择模式 = 切换勾选。
  void _handleLongPress(int index) {
    if (!_selecting) {
      _enterSelecting(index);
      return;
    }
    _toggleSelected(index);
  }

  /// 确认批量下载：把选中的集一次排进队列（队列是服务层单例，页面可离开）。
  void _startBatchDownload() {
    final road = _currentRoad;
    if (road == null || _selected.isEmpty || _queue.isRunning) return;
    final refs = [
      for (final item in road.episodes) RuleEpisodeRef(name: item.name, url: item.url),
    ];
    final indices = _selected.toList()..sort();
    final rule = widget.rule;
    final title = _title;
    setState(() {
      _selecting = false;
      _selected.clear();
      // 新批次开跑会覆盖 pending key，旧的中断提示作废
      _pending = null;
    });
    unawaited(_queue.enqueueBatch(
      rule: rule,
      episodes: refs,
      startIndex: 0,
      endIndex: refs.length,
      selectedIndices: indices,
      workTitle: title,
    ));
  }

  /// 「下载整部」按钮能不能点（与「批量下载」一致：加载中 / 无线路 /
  /// 队列在跑时禁用）。
  bool get _downloadAllEnabled {
    final road = _currentRoad;
    if (_loading || _roads.isEmpty || road == null) return false;
    if (road.episodes.isEmpty) return false;
    return !_queueSnapshot.isRunning;
  }

  /// 「下载整部」：确认后把**当前线路**的全部集一次排进队列。
  ///
  /// 只复用现有队列能力（串行、跳过已下载、失败不阻塞、可取消）；这里只做
  /// 已下载数 M 的确认文案、全部已下载提示、退出选择模式与入队调用。
  Future<void> _startDownloadAll() async {
    final road = _currentRoad;
    if (road == null || road.episodes.isEmpty || _queueSnapshot.isRunning) {
      return;
    }
    final refs = [
      for (final item in road.episodes) RuleEpisodeRef(name: item.name, url: item.url),
    ];
    final total = refs.length;
    final downloaded = await _queue.downloadedIndices(widget.rule, refs);
    if (!mounted) return;
    final skipped = downloaded.length;
    if (skipped >= total) {
      AppSnack.show(context, '当前线路的集都已下载');
      return;
    }
    final message = skipped > 0
        ? '下载当前线路的全部 $total 集（已下载的 $skipped 集会跳过）？'
        : '下载当前线路的全部 $total 集？';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const ValueKey('rule-download-all-dialog'),
        title: const Text('下载整部'),
        content: Text(message),
        actions: [
          TextButton(
            key: const ValueKey('rule-download-all-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('rule-download-all-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('开始下载'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // 弹窗期间队列可能已经开跑：再挡一次，不打断当前批次
    if (_queueSnapshot.isRunning || _queue.isRunning) return;
    final rule = widget.rule;
    final title = _title;
    setState(() {
      // 与「批量下载」一致：先退出选择模式再入队
      _selecting = false;
      _selected.clear();
      // 新批次开跑会覆盖 pending key，旧的中断提示作废
      _pending = null;
    });
    unawaited(_queue.enqueueBatch(
      rule: rule,
      episodes: refs,
      startIndex: 0,
      endIndex: refs.length,
      workTitle: title,
    ));
  }

  // ==================== 构建 ====================

  @override
  Widget build(BuildContext context) {
    final road = _currentRoad;
    final total = road?.episodes.length ?? 0;
    final allSelected = total > 0 && _selected.length >= total;
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        leading: _selecting
            ? IconButton(
                key: const ValueKey('rule-select-exit'),
                tooltip: '退出选择',
                onPressed: _exitSelecting,
                icon: const Icon(Icons.close),
              )
            : null,
        actions: _selecting
            ? [
                TextButton(
                  key: const ValueKey('rule-select-all'),
                  onPressed: total == 0 ? null : _toggleSelectAll,
                  child: Text(allSelected ? '取消全选' : '全选'),
                ),
              ]
            : [
                IconButton(
                  key: const ValueKey('rule-batch-download'),
                  tooltip: '批量下载',
                  onPressed: (_roads.isEmpty || _loading)
                      ? null
                      : () => _enterSelecting(),
                  icon: const Icon(Icons.download_for_offline_outlined),
                ),
                IconButton(
                  key: const ValueKey('rule-download-all'),
                  tooltip: '下载整部',
                  onPressed: _downloadAllEnabled
                      ? () => unawaited(_startDownloadAll())
                      : null,
                  icon: const Icon(Icons.download),
                ),
              ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_pending != null) _pendingBanner(context),
          Expanded(child: _body(context)),
        ],
      ),
    );
  }

  /// 顶部「上次下载中断」banner（Y 批）：还剩 N 集（失败 M 集）+ 继续下载 / 忽略。
  ///
  /// 只在进页面读到匹配的 pending 时出现；点「继续下载」才真正开跑（不自动恢复）。
  Widget _pendingBanner(BuildContext context) {
    final theme = Theme.of(context);
    final pending = _pending!;
    final label = '上次下载中断：还剩 ${pending.remainingCount} 集'
        '（失败 ${pending.failedCount} 集）';
    return Container(
      key: const ValueKey('rule-pending-banner'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border(
          bottom: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace8, kSpace8, kSpace8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              key: const ValueKey('rule-pending-text'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: kTypeBodyS.copyWith(color: kInkGray70),
            ),
          ),
          TextButton(
            key: const ValueKey('rule-pending-dismiss'),
            onPressed: () => unawaited(_dismissPending()),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(48, 32),
            ),
            child: const Text('忽略'),
          ),
          FilledButton(
            key: const ValueKey('rule-pending-resume'),
            onPressed: () => unawaited(_resumePending()),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(48, 32),
            ),
            child: const Text('继续下载'),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) {
      return const AppLoadingHero(title: '正在读取剧集…', seed: 'ruledetail');
    }
    if (_error != null) {
      final message = _ruleLikelyBroken
          ? '$_error\n（不是网络问题，是这个源的规则取不到目录）'
          : _error!;
      return AppErrorView(
        message: message,
        onRetry: _load,
        illustrationSeed: 'ruledetail',
      );
    }
    final roads = _roads;
    if (roads.isEmpty) {
      return AppErrorView(
        message: '这个源的规则可能已失效：详情页里没有解析出剧集',
        onRetry: _load,
        illustrationSeed: 'ruledetail',
      );
    }
    final road = _currentRoad!;
    final bottomInset = MediaQuery.viewPaddingOf(context).bottom;
    // 长番剧（>200 集）按每 100 集分段懒加载：只渲染当前段的集，
    // 切段重建列表（列表 key 带段号，滚动位置归零）。
    final total = road.episodes.length;
    final segmented = total > kRuleEpisodeSegmentThreshold;
    final segCount = ruleEpisodeSegmentCount(total);
    final seg = segCount == 0 ? 0 : _segmentIndex.clamp(0, segCount - 1);
    final start = segmented ? seg * kRuleEpisodeSegmentSize : 0;
    final end = segmented
        ? math.min(start + kRuleEpisodeSegmentSize, total)
        : total;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, road, seg),
        Expanded(
          child: ListView.separated(
            key: ValueKey('rule-episode-list-$_roadIndex-$seg'),
            padding: EdgeInsets.only(top: kSpace8, bottom: kSpace24 + bottomInset),
            itemCount: end - start,
            separatorBuilder: (_, __) =>
                const Divider(height: 1, indent: kPagePadH),
            itemBuilder: (context, i) =>
                _episodeTile(context, road, start + i),
          ),
        ),
        if (_selecting || _queueSnapshot.isRunning) _bottomBar(context),
      ],
    );
  }

  /// 底部条：队列进度（当前集 + x/N + 取消）+ 选择模式的「下载选中的 N 集」。
  Widget _bottomBar(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border(
          top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_queueSnapshot.isRunning) _queueBar(context),
            if (_selecting) _selectionBar(context),
          ],
        ),
      ),
    );
  }

  /// 队列进度条：当前集名 + done/total + 取消（队列在服务层，离开页面照样跑）。
  Widget _queueBar(BuildContext context) {
    final s = _queueSnapshot;
    final palette = context.palette;
    final title = s.workTitle.trim().isEmpty ? '' : '「${s.workTitle}」';
    final label = s.currentName.trim().isEmpty
        ? '正在下载$title… ${s.doneCount}/${s.total}'
        : '正在下载$title${s.currentName} · ${s.doneCount}/${s.total}';
    return Column(
      key: const ValueKey('rule-queue-progress'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 高度 2 是刻意的：细进度条，不挤压列表；该集总字节未知时走不确定态
        LinearProgressIndicator(
          key: const ValueKey('rule-queue-progress-bar'),
          value: s.currentFraction,
          minHeight: 2,
          color: palette.accentDeep,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace4, kSpace4, kSpace4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  key: const ValueKey('rule-queue-progress-text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: kTypeBodyS.copyWith(color: kInkGray70),
                ),
              ),
              TextButton(
                key: const ValueKey('rule-queue-cancel'),
                onPressed: s.cancelling ? null : _queue.cancel,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(48, 32),
                ),
                child: Text(s.cancelling ? '正在取消…' : '取消'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 选择模式操作条：已选 N 集 / 取消 / 下载选中的 N 集。
  Widget _selectionBar(BuildContext context) {
    final count = _selected.length;
    final busy = _queueSnapshot.isRunning;
    return Padding(
      key: const ValueKey('rule-select-bar'),
      padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace4, kSpace8, kSpace4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '已选 $count 集',
              key: const ValueKey('rule-select-count'),
              style: kTypeBodyS.copyWith(color: kInkGray70),
            ),
          ),
          TextButton(
            key: const ValueKey('rule-select-cancel'),
            onPressed: _exitSelecting,
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(48, 32),
            ),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('rule-batch-confirm'),
            onPressed: (count == 0 || busy) ? null : _startBatchDownload,
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              minimumSize: const Size(48, 32),
            ),
            child: Text('下载选中的 $count 集'),
          ),
        ],
      ),
    );
  }

  Widget _header(BuildContext context, RuleRoad road, int seg) {
    final roads = _roads;
    final total = road.episodes.length;
    final segmented = total > kRuleEpisodeSegmentThreshold;
    final segCount = ruleEpisodeSegmentCount(total);
    return Padding(
      padding: const EdgeInsets.fromLTRB(kPagePadH, kSpace12, kPagePadH, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.rule.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          const SizedBox(height: kSpace4),
          Text(
            '共 ${roads.length} 条线路 · ${_result?.totalEpisodes ?? 0} 集',
            style: kTypeBodyS.copyWith(color: kInkGray70),
          ),
          const SizedBox(height: kSpace8),
          // 线路 chips：一行放不下就横向滚（360dp 下两条线路刚好，三条就滚）
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < roads.length; i++) ...[
                  ChoiceChip(
                    key: ValueKey('rule-road-$i'),
                    label: Text('${roads[i].name} (${roads[i].episodes.length} 集)'),
                    selected: i == _roadIndex,
                    // 切线路后分段回到第 1 段（W 批）；勾选按当前线路下标记，
                    // 换线路就清掉（否则会误下另一条线路的同号集）
                    onSelected: (_) => setState(() {
                      _roadIndex = i;
                      _segmentIndex = 0;
                      _selecting = false;
                      _selected.clear();
                    }),
                  ),
                  if (i != roads.length - 1) const SizedBox(width: kSpace8),
                ],
              ],
            ),
          ),
          const SizedBox(height: kSpace4),
          Text(
            '${road.name} · ${road.episodes.length} 集',
            style: kTypeBodyS.copyWith(color: kInkGray50),
          ),
          // 长番剧分段条（W 批，参考 Kazumi EpisodeRangeStrip）：每 100 集
          // 一段，横向 chips 可点切换；当前集所在段自动高亮。≤200 集不显示。
          if (segmented) ...[
            const SizedBox(height: kSpace8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < segCount; i++) ...[
                    ChoiceChip(
                      key: ValueKey('rule-segment-$i'),
                      label: Text(ruleEpisodeSegmentLabel(i, total)),
                      selected: i == seg,
                      onSelected: (_) => setState(() => _segmentIndex = i),
                    ),
                    if (i != segCount - 1) const SizedBox(width: kSpace8),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _episodeTile(BuildContext context, RuleRoad road, int index) {
    final palette = context.palette;
    final episode = road.episodes[index];
    final resolving = _resolvingIndex == index;
    final checked = _selected.contains(index);
    return ListTile(
      key: ValueKey('rule-episode-$index'),
      dense: true,
      // 选择模式：左侧复选框（点整行 = 切换勾选，不播放）
      leading: _selecting
          ? SizedBox(
              width: 32,
              child: Checkbox(
                key: ValueKey('rule-episode-checkbox-$index'),
                value: checked,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (_) => _toggleSelected(index),
              ),
            )
          : SizedBox(
              width: 32,
              child: Text(
                '${index + 1}',
                textAlign: TextAlign.end,
                style: kTypeNum.copyWith(color: kInkGray50),
              ),
            ),
      title: Text(
        episode.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: kTypeBody.copyWith(color: kInkBlack),
      ),
      trailing: _selecting
          ? (checked
              ? Icon(Icons.check_circle, size: 20, color: palette.accentDeep)
              : null)
          : (resolving
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: palette.accentDeep,
                  ),
                )
              : Icon(Icons.play_circle_outline, size: 20, color: palette.inkText)),
      onTap: _selecting
          ? () => _toggleSelected(index)
          : (resolving ? null : () => unawaited(_playEpisode(index))),
      onLongPress: () => _handleLongPress(index),
    );
  }
}

/// 嗅探失败分类 → 一句能直接给用户看的话。
///
/// 与 `rulestream` 的原生错误码同口径（分类由 `rule_stream_resolver.dart` 做），
/// 这里只负责措辞：用户能据此决定「重试」「换线路」还是「这个源废了」。
String ruleStreamFailureText(String? code) => switch (code) {
      'timeout' => '嗅探超时（页面可能加载太慢，或这个源的地址已经变了）',
      'cancelled' => '嗅探被取消',
      'notFound' => '播放页里没有找到媒体地址（这个源的规则可能已失效）',
      _ => '网络错误（站点打不开或需要其它访问方式）',
    };
