/// 视频规则源的搜索 / 详情服务（N2）。
///
/// ## 它做什么
/// - [searchAll]：对每个启用的规则**发一次 GET**（`search.url` 里的
///   `@keyword` 换成 URL 编码后的关键词）→ 用原生 HTML 解析器
///   （`video_rule_html.dart`）按 `search.list` 出节点、`search.name` /
///   `search.href` 取字段 → 按源分组返回带状态的结果；
/// - [loadDetail]：抓详情页，按 `chapters.roads` 出线路、每条线路内按
///   `chapters.episodes` 出集；
/// - [resolveStream]：转调 N1 的 [RuleStreamResolver]（原生无头 WebView 嗅探）。
///
/// ## 硬约定
/// - **永不抛**：`searchAll` / `loadDetail` 的失败一律折成状态 + 一句中文，
///   单源失败不影响其它源（每个源独立 try/catch + 超时）；
/// - **不依赖 WebView**：这里全部是「Dio 抓静态 HTML → 纯 Dart DOM 求值」，
///   与阅读模块的隐藏 WebView 没有关系；
/// - **不内置任何规则**：本文件只执行规则，规则本身来自随包内置清单
///   （`video_rule_bundle.dart`，生成物）、用户导入或远程索引
///   （见 `video_rule_page.dart`）。
///
/// ## 纯函数（可单测，不碰网络）
/// [applyRuleKeyword] / [resolveRuleUrl] / [dedupeRuleRoads] /
/// [videoRuleSelectorProblem] 是这一层的可测核心，单测见
/// `test/video_rule_service_test.dart`。
library;

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;

import '../models/video_rule.dart';
import '../utils/text_decoding.dart';
import 'book_rule/selector.dart';
import 'rule_stream_resolver.dart';
import 'video_rule_html.dart';

/// 单个源的默认超时（与 `book_search_service.dart` 同口径：20 秒）。
const int kDefaultRuleSourceTimeoutSeconds = 20;

/// 默认并发上限（4：同 `BookSearchService`）。
const int kDefaultRuleSearchConcurrency = 4;

/// 一个源的搜索状态（UI 按这个配色）。
enum RuleSearchStatus {
  /// 有结果。
  ok,

  /// 请求成功但规则没匹配到条目（多半是站点改版 / 关键词不合）。
  noResult,

  /// 本版跑不了这条规则（JS 规则 / 选择器写法不认识 / 缺字段）。
  unsupported,

  /// 抓取失败（网络 / HTTP / 空响应）。
  error,
}

/// 一条搜索结果。
class RuleSearchItem {
  /// 标题（`search.name`，空则取节点文字）。
  final String name;

  /// 详情 / 剧集页地址（已按 baseUrl 归一成绝对地址）。
  final String url;

  /// 来自哪条规则（id / name 都带着，页面切规则时不用再查一次）。
  final String ruleId;
  final String sourceName;

  const RuleSearchItem({
    required this.name,
    required this.url,
    required this.ruleId,
    required this.sourceName,
  });

  @override
  String toString() => 'RuleSearchItem($sourceName: $name → $url)';
}

/// 一个源的搜索结果分组（顺序与入参规则顺序一致）。
class RuleSearchGroup {
  final VideoRule rule;
  final RuleSearchStatus status;

  /// 状态说明（`noResult` / `unsupported` / `error` 时给用户看的一句话）。
  final String? message;

  final List<RuleSearchItem> items;

  const RuleSearchGroup({
    required this.rule,
    required this.status,
    this.message,
    this.items = const [],
  });

  String get sourceName => rule.name;

  @override
  String toString() => 'RuleSearchGroup($sourceName, ${status.name}, '
      '${items.length} 条)';
}

/// 一集。
class RuleEpisode {
  final String name;
  final String url;

  const RuleEpisode({required this.name, required this.url});

  @override
  String toString() => 'RuleEpisode($name → $url)';
}

/// 一条线路（站点给的播放线路 / 播放源）。
class RuleRoad {
  final String name;
  final List<RuleEpisode> episodes;

  const RuleRoad({required this.name, required this.episodes});

  @override
  String toString() => 'RuleRoad($name, ${episodes.length} 集)';
}

/// 详情页解析结果。
///
/// [error] 非空 = 整页失败（没有线路可播）；[ruleLikelyBroken] 用来让页面说
/// 「这个源的规则可能已失效」而不是「网络错误」—— 抓取成功但目录规则一条都
/// 没匹配到时就是它。
class RuleDetailResult {
  final String title;
  final List<RuleRoad> roads;
  final String? error;
  final bool ruleLikelyBroken;

  const RuleDetailResult({
    this.title = '',
    this.roads = const [],
    this.error,
    this.ruleLikelyBroken = false,
  });

  /// 解析出了至少一条带集的线路。
  bool get ok => error == null && roads.isNotEmpty;

  /// 总集数（UI 显示「线路 1 (24 集)」时用）。
  int get totalEpisodes =>
      roads.fold<int>(0, (n, road) => n + road.episodes.length);

  factory RuleDetailResult.failure(
    String message, {
    bool ruleLikelyBroken = false,
  }) =>
      RuleDetailResult(
        error: message,
        ruleLikelyBroken: ruleLikelyBroken,
      );
}

/// 一条「跨源匹配」结果（O2）：另一个源里同一集在哪。
///
/// 播放页拿到它之后只需要用 [rule] 重新嗅探 [episode] 的地址；[road] 一并带着
/// 是为了把新源的整条集列表换进源面板（自动连播才不会退回旧源）。
class RuleSourceMatch {
  final VideoRule rule;

  /// 搜索命中的那条结果（诊断用；切源只看 [episode]）。
  final RuleSearchItem searchItem;

  /// 命中集所在的线路。
  final RuleRoad road;

  /// 命中的那一集。
  final RuleEpisode episode;

  /// 命中集在 [road] 里的下标（0 起）。
  final int episodeIndex;

  const RuleSourceMatch({
    required this.rule,
    required this.searchItem,
    required this.road,
    required this.episode,
    required this.episodeIndex,
  });

  /// 该源这条线路的集数（源面板「换源…」显示用）。
  int get totalEpisodes => road.episodes.length;

  @override
  String toString() =>
      'RuleSourceMatch(${rule.name} · ${road.name} #${episodeIndex + 1}/'
      '${road.episodes.length} → ${episode.name})';
}

/// 抓到的一页文本。
class RulePage {
  /// 最终地址（跟随重定向后；相对链接按它归一更准）。
  final String url;

  /// 解码后的 HTML。
  final String body;

  /// 实际使用的编码（诊断用）。
  final String encoding;

  const RulePage({
    required this.url,
    required this.body,
    this.encoding = 'utf-8',
  });
}

/// 抓页函数（默认走 Dio；单测注入假实现，不碰网络）。
typedef RulePageFetcher = Future<RulePage> Function(
  Uri url,
  Map<String, String> headers,
);

/// 抓页失败（内部用；对外一律折成状态文案）。
class RuleFetchException implements Exception {
  final String message;
  final bool network;

  const RuleFetchException(this.message, {this.network = true});

  @override
  String toString() => message;
}

/// 视频规则源服务。
class VideoRuleService {
  /// 抓页实现（默认 [dioFetcher]）。
  final RulePageFetcher fetcher;

  /// 取流嗅探器（默认真通道；单测注入假通道）。
  final RuleStreamResolver resolver;

  /// 单源超时。
  final Duration perSourceTimeout;

  VideoRuleService({
    RulePageFetcher? fetcher,
    RuleStreamResolver? resolver,
    this.perSourceTimeout =
        const Duration(seconds: kDefaultRuleSourceTimeoutSeconds),
  })  : fetcher = fetcher ?? dioFetcher,
        resolver = resolver ?? RuleStreamResolver();

  // ==================== 搜索 ====================

  /// 搜索全部规则（[rules] 为空时只返回空列表；停用的规则**连分组都不生成**）。
  ///
  /// 结果顺序与入参一致；每条规则独立超时、独立失败，**永不抛**。
  Future<List<RuleSearchGroup>> searchAll(
    String keyword, {
    List<VideoRule> rules = const [],
    int concurrency = kDefaultRuleSearchConcurrency,
  }) async {
    final word = keyword.trim();
    if (word.isEmpty) return const [];
    final active = [
      for (final rule in rules)
        if (rule.enabled) rule,
    ];
    if (active.isEmpty) return const [];
    try {
      return await _pool(
        concurrency < 1 ? 1 : concurrency,
        [for (final rule in active) () => _searchOne(rule, word)],
      );
    } catch (_) {
      // 兜底：池子本身炸了也只让调用方拿到「全部失败」，不要让异常冒到页面
      return [
        for (final rule in active)
          RuleSearchGroup(
            rule: rule,
            status: RuleSearchStatus.error,
            message: '搜索执行失败（内部错误）',
          ),
      ];
    }
  }

  Future<RuleSearchGroup> _searchOne(VideoRule rule, String keyword) async {
    try {
      final problem = _searchRuleProblem(rule);
      if (problem != null) {
        return RuleSearchGroup(
          rule: rule,
          status: RuleSearchStatus.unsupported,
          message: problem,
        );
      }
      final listSelector = parseSelector(rule.search.list);
      final nameSelector =
          rule.search.name.trim().isEmpty ? null : parseSelector(rule.search.name);
      final hrefSelector =
          rule.search.href.trim().isEmpty ? null : parseSelector(rule.search.href);

      final url = resolveRuleUrl(
        applyRuleKeyword(rule.search.url, keyword),
        rule.baseUrl,
      );
      if (url.isEmpty) {
        return RuleSearchGroup(
          rule: rule,
          status: RuleSearchStatus.error,
          message: '搜索地址拼不出来（检查 search.url 与 baseUrl）',
        );
      }
      final page = await _fetch(url, rule);
      final doc = parseHtml(page.body);
      final hits = evaluateSelector(doc, listSelector);
      if (hits.isEmpty) {
        return RuleSearchGroup(
          rule: rule,
          status: RuleSearchStatus.noResult,
          message: '规则没匹配到结果（站点改版或关键词不合适）',
        );
      }

      final items = <RuleSearchItem>[];
      final seen = <String>{};
      for (final hit in hits) {
        final node = hit.node;
        final name = nameSelector == null
            ? node.text
            : firstRuleValue(node, nameSelector);
        final hrefRaw = hrefSelector != null
            ? firstRuleValue(node, hrefSelector)
            : (listSelector.getter == 'text'
                ? (node.attribute('href') ?? '')
                : hit.value);
        final href = resolveRuleUrl(hrefRaw, page.url.isEmpty ? rule.baseUrl : page.url);
        if (href.isEmpty) continue;
        if (!seen.add(href)) continue;
        items.add(RuleSearchItem(
          name: name.trim().isEmpty ? href : name.trim(),
          url: href,
          ruleId: rule.id,
          sourceName: rule.name,
        ));
      }
      if (items.isEmpty) {
        // 列表节点有、但每条的链接都归一不出来：这不是「没搜到」，是规则坏了
        return RuleSearchGroup(
          rule: rule,
          status: RuleSearchStatus.error,
          message: '匹配到了列表，但取不到可用的链接（检查 search.href）',
        );
      }
      return RuleSearchGroup(
        rule: rule,
        status: RuleSearchStatus.ok,
        items: items,
      );
    } on RuleFetchException catch (e) {
      return RuleSearchGroup(
        rule: rule,
        status: RuleSearchStatus.error,
        message: e.message,
      );
    } on TimeoutException {
      return RuleSearchGroup(
        rule: rule,
        status: RuleSearchStatus.error,
        message: '搜索超时（${_durationText(perSourceTimeout)}未返回）',
      );
    } catch (e) {
      return RuleSearchGroup(
        rule: rule,
        status: RuleSearchStatus.error,
        message: '搜索失败：$e',
      );
    }
  }

  /// 搜索规则的静态问题：非空 = 这条规则跑不了（文案直接给用户）。
  String? _searchRuleProblem(VideoRule rule) {
    if (rule.search.url.trim().isEmpty) {
      return '规则没有配置搜索地址（search.url）';
    }
    if (rule.search.list.trim().isEmpty) {
      return '规则没有配置搜索结果列表（search.list）';
    }
    final issues = validateVideoRuleSelectors(rule);
    for (final issue in issues) {
      if (!issue.field.startsWith('search.')) continue;
      return '搜索规则不支持：${_issueText(issue)}';
    }
    final problem = videoRuleSelectorProblem(rule.search.list);
    if (problem != null) return '搜索结果列表规则不支持：$problem';
    if (rule.search.href.trim().isNotEmpty) {
      final hrefProblem = videoRuleSelectorProblem(rule.search.href);
      if (hrefProblem != null) return '搜索链接规则不支持：$hrefProblem';
    }
    if (rule.search.name.trim().isNotEmpty) {
      final nameProblem = videoRuleSelectorProblem(rule.search.name);
      if (nameProblem != null) return '搜索标题规则不支持：$nameProblem';
    }
    return null;
  }

  // ==================== 详情 / 目录 ====================

  /// 抓详情页并解析线路 + 集；**永不抛**。
  Future<RuleDetailResult> loadDetail(VideoRule rule, String url) async {
    try {
      final target = resolveRuleUrl(url, rule.baseUrl);
      if (target.isEmpty) {
        return RuleDetailResult.failure('详情页地址不对（可能是相对链接没拼上 baseUrl）');
      }
      final issues = validateVideoRuleSelectors(rule);
      for (final issue in issues) {
        if (!issue.field.startsWith('chapters.')) continue;
        return RuleDetailResult.failure(
          '这个源的规则可能已失效：${_issueText(issue)}',
          ruleLikelyBroken: true,
        );
      }
      if (rule.chapters.episodes.trim().isEmpty) {
        return RuleDetailResult.failure(
          '这个源的规则可能已失效：没有配置剧集选择器（chapters.episodes）',
          ruleLikelyBroken: true,
        );
      }
      final episodeProblem = videoRuleSelectorProblem(rule.chapters.episodes);
      if (episodeProblem != null) {
        return RuleDetailResult.failure(
          '这个源的规则可能已失效：剧集选择器 $episodeProblem',
          ruleLikelyBroken: true,
        );
      }
      if (rule.chapters.roads.trim().isNotEmpty) {
        final roadProblem = videoRuleSelectorProblem(rule.chapters.roads);
        if (roadProblem != null) {
          return RuleDetailResult.failure(
            '这个源的规则可能已失效：线路选择器 $roadProblem',
            ruleLikelyBroken: true,
          );
        }
      }

      final page = await _fetch(target, rule);
      final doc = parseHtml(page.body);
      final base = page.url.isEmpty ? target : page.url;
      final episodeSelector = parseSelector(rule.chapters.episodes);
      final nameSelector = !rule.chapters.nameFromText &&
              rule.search.name.trim().isNotEmpty
          ? parseSelector(rule.search.name)
          : null;

      final rawRoads = <List<RuleEpisode>>[];
      if (rule.chapters.roads.trim().isEmpty) {
        rawRoads.add(_episodesOf(doc, episodeSelector, nameSelector, base));
      } else {
        final roadHits =
            evaluateSelector(doc, parseSelector(rule.chapters.roads));
        for (final road in roadHits) {
          rawRoads.add(
            _episodesOf(road.node, episodeSelector, nameSelector, base),
          );
        }
      }

      final roads = dedupeRuleRoads([
        for (var i = 0; i < rawRoads.length; i++)
          RuleRoad(name: '线路 ${i + 1}', episodes: rawRoads[i]),
      ]);
      if (roads.isEmpty) {
        return RuleDetailResult.failure(
          '这个源的规则可能已失效：详情页里没有解析出剧集（检查 chapters 规则）',
          ruleLikelyBroken: true,
        );
      }
      return RuleDetailResult(
        title: _pageTitle(doc),
        roads: roads,
      );
    } on RuleFetchException catch (e) {
      return RuleDetailResult.failure('打开详情页失败：${e.message}');
    } on TimeoutException {
      return RuleDetailResult.failure(
        '打开详情页超时（${_durationText(perSourceTimeout)}未返回）',
      );
    } catch (e) {
      return RuleDetailResult.failure('解析详情页失败：$e');
    }
  }

  List<RuleEpisode> _episodesOf(
    HtmlNode root,
    SelectorValue episodeSelector,
    SelectorValue? nameSelector,
    String baseUrl,
  ) {
    final hits = evaluateSelector(root, episodeSelector);
    final out = <RuleEpisode>[];
    for (final hit in hits) {
      final node = hit.node;
      final hrefRaw = episodeSelector.getter == 'text'
          ? (node.attribute('href') ?? '')
          : hit.value;
      final url = resolveRuleUrl(hrefRaw, baseUrl);
      if (url.isEmpty) continue;
      var name = nameSelector == null
          ? node.text
          : firstRuleValue(node, nameSelector);
      name = _collapseLine(name);
      if (name.isEmpty) name = '第 ${out.length + 1} 集';
      out.add(RuleEpisode(name: name, url: url));
    }
    // 站点常在「线路容器」之外再挂一份完整选集：这里只按 URL 去重保序
    return dedupeRuleEpisodes(out);
  }

  /// 详情页里能当标题的 `h1`（没有返回空串，页面用搜索结果的标题兜底）。
  String _pageTitle(HtmlNode doc) {
    final hits = evaluateSelector(doc, parseSelector('tag.h1'));
    for (final hit in hits) {
      final text = _collapseLine(hit.value);
      if (text.isNotEmpty) return text;
    }
    return '';
  }

  // ==================== 跨源匹配（O2） ====================

  /// 在当前源这一集失效后，去其它已启用的源里找**同一集**（**永不抛**）。
  ///
  /// 匹配口径：用 [workTitle]（作品名）搜每个候选源 → 取第一条结果 → 抓详情 →
  /// 用 [matchEpisode] 按「集名归一相等 → 集号相等 → 集名包含」三级优先级找集。
  /// 找不到就跳过这个源，**宁可不切也不乱配**。
  ///
  /// - 并发 2（与书源健康检测同档），总预算 [budgetMs]；预算用尽立刻收手，
  ///   不会让启动播放页的恢复流程等过 8 秒；
  /// - 最多返回 2 条（播放页拿到后逐个试嗅探，前一个失败还能试下一个）；
  /// - 每个源的失败原因只写 debugPrint（自动恢复是后台行为，不该弹窗）。
  Future<List<RuleSourceMatch>> findAlternativeSources({
    required VideoRule current,
    required String workTitle,
    required String episodeName,
    required int episodeIndex,
    required List<VideoRule> candidates,
    int budgetMs = 8000,
  }) async {
    final title = workTitle.trim();
    final matches = <RuleSourceMatch>[];
    if (title.isEmpty || budgetMs <= 0) return matches;
    final pool = [
      for (final rule in candidates)
        if (rule.enabled && rule.id != current.id && isUsableVideoRule(rule))
          rule,
    ];
    if (pool.isEmpty) return matches;

    final stopwatch = Stopwatch()..start();
    var next = 0;

    Future<void> worker() async {
      while (true) {
        if (matches.length >= 2) return;
        final i = next++;
        if (i >= pool.length) return;
        final remaining = budgetMs - stopwatch.elapsedMilliseconds;
        if (remaining <= 0) {
          debugPrint('[video_rule] 跨源匹配预算用尽，停止尝试剩余 '
              '${pool.length - i} 个源');
          return;
        }
        final rule = pool[i];
        try {
          final found = await _matchOneSource(
            rule,
            title,
            episodeName,
            episodeIndex,
          ).timeout(Duration(milliseconds: remaining));
          if (found != null && matches.length < 2) matches.add(found);
        } on TimeoutException {
          debugPrint('[video_rule] 跨源「${rule.name}」超预算，跳过');
        } catch (e) {
          debugPrint('[video_rule] 跨源「${rule.name}」失败，跳过：$e');
        }
      }
    }

    final workerCount = pool.length < 2 ? pool.length : 2;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    return matches;
  }

  /// 单个候选源的「搜索 → 详情 → 找集」；失败 / 找不到返回 null。
  Future<RuleSourceMatch?> _matchOneSource(
    VideoRule rule,
    String workTitle,
    String episodeName,
    int episodeIndex,
  ) async {
    final groups = await searchAll(workTitle, rules: [rule], concurrency: 1);
    if (groups.isEmpty) return null;
    final group = groups.first;
    if (group.status != RuleSearchStatus.ok || group.items.isEmpty) {
      debugPrint('[video_rule] 跨源「${rule.name}」搜索未命中：'
          '${group.status.name}${group.message == null ? '' : ' / ${group.message}'}');
      return null;
    }
    final item = group.items.first;
    final detail = await loadDetail(rule, item.url);
    if (!detail.ok) {
      debugPrint('[video_rule] 跨源「${rule.name}」详情失败：${detail.error}');
      return null;
    }
    for (final road in detail.roads) {
      final episode = matchEpisode(
        road.episodes,
        name: episodeName,
        index: episodeIndex + 1,
      );
      if (episode == null) continue;
      return RuleSourceMatch(
        rule: rule,
        searchItem: item,
        road: road,
        episode: episode,
        episodeIndex: road.episodes.indexWhere((e) => e.url == episode.url),
      );
    }
    debugPrint('[video_rule] 跨源「${rule.name}」没有匹配到「$episodeName」');
    return null;
  }

  // ==================== 取流 ====================

  /// 对某一集做嗅探（转调 [RuleStreamResolver]，**永不抛**）。
  Future<RuleStream> resolveStream(VideoRule rule, String episodeUrl) =>
      resolver.resolve(
        rule: rule,
        episodeUrl: episodeUrl,
        timeoutMs: rule.play.timeoutMs,
      );

  // ==================== 内部：抓页 ====================

  Future<RulePage> _fetch(String url, VideoRule rule) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw const RuleFetchException('地址不是 http(s)');
    }
    final headers = rule.headers.toRequestHeaders();
    try {
      return await fetcher(uri, headers).timeout(perSourceTimeout);
    } on TimeoutException {
      rethrow;
    } on RuleFetchException {
      rethrow;
    } catch (e) {
      throw RuleFetchException(_describeFetchError(e));
    }
  }
}

// ===========================================================================
// 纯函数
// ===========================================================================

/// `search.url` 模板 → 实际地址：把 `@keyword` 换成 URL 编码后的关键词。
///
/// 模板里没有 `@keyword` 时**追加**一个 `keyword=` 参数（`?` / `&` 自动选）——
/// 有些规则写成 `https://site/search`，作者指望引擎自己拼参数。追加比「原样
/// 发出去」更可能成功，也比「直接判错」对用户友好。
String applyRuleKeyword(String template, String keyword) {
  final encoded = Uri.encodeQueryComponent(keyword.trim());
  final raw = template.trim();
  if (raw.isEmpty) return '';
  if (raw.contains('@keyword')) {
    return raw.replaceAll('@keyword', encoded);
  }
  // 兼容少数规则里的 `{keyword}` 写法（不当成 legado 的变量表，只做替换）
  if (raw.contains('{keyword}')) {
    return raw.replaceAll('{keyword}', encoded);
  }
  final separator = raw.contains('?') ? '&' : '?';
  return '$raw${separator}keyword=$encoded';
}

/// 把站点给的相对链接按 [baseUrl] 归一成绝对地址；不是 http(s) 返回空串。
///
/// - `//host/x` 补当前 baseUrl 的 scheme；
/// - `/a/b` 补 host；`a/b` 按 baseUrl 目录拼；
/// - `javascript:` / `#` / 空串 → 空串（不是可抓的页面）。
/// 把规则里取到的地址拼成绝对地址（**纯函数，永不抛**）。
///
/// 除了常规的相对地址归一，还做一件事（O2，照 Kazumi `normalizeEpisodeUrl`）：
/// **同主机同端口时，用 baseUrl 的 scheme**。不少站点（如 agedm）自己吐
/// `http://` 的详情链接，而站点只有 `https://` 能连 —— 直接拿 `http://` 去
/// 抓就是 20 秒超时。只改协议、不动主机与路径，跨站的链接一律不动。
String resolveRuleUrl(String raw, String baseUrl) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  final lower = text.toLowerCase();
  if (lower.startsWith('javascript:') ||
      lower.startsWith('#') ||
      lower.startsWith('mailto:')) {
    return '';
  }
  final base = baseUrl.trim();
  Uri? baseUri;
  if (base.isNotEmpty) {
    final normalized = base.contains('://') ? base : 'https://$base';
    baseUri = Uri.tryParse(normalized);
  }
  String candidate = text;
  if (candidate.startsWith('//')) {
    final scheme = baseUri?.scheme ?? 'https';
    candidate = '$scheme:$candidate';
  }
  try {
    final uri = Uri.parse(candidate);
    if (uri.isScheme('http') || uri.isScheme('https')) {
      return _alignRuleScheme(uri, baseUri).toString();
    }
    if (uri.hasScheme) return ''; // ftp: / data: 之类
    if (baseUri == null) return '';
    final resolved = baseUri.resolveUri(uri);
    if (!resolved.isScheme('http') && !resolved.isScheme('https')) return '';
    return _alignRuleScheme(resolved, baseUri).toString();
  } catch (_) {
    return '';
  }
}

/// 同主机同端口时对齐到 baseUrl 的协议（见 [resolveRuleUrl] 的说明）。
Uri _alignRuleScheme(Uri target, Uri? base) {
  if (base == null) return target;
  final baseHttps = base.isScheme('https');
  final targetHttp = target.isScheme('http');
  if (!baseHttps || !targetHttp) return target;
  if (target.host != base.host) return target;
  // 端口也要一致：`https://a:8443` 与 `http://a:8080` 是两个站。
  // 只在**两端都显式写了端口**时比端口号 —— 一端省略时它用的是 scheme 的默认
  // 端口（80/443），那本来就是「http 站改成 https 站」这一种情况。
  if (target.hasPort != base.hasPort) return target;
  if (target.hasPort && target.port != base.port) return target;
  return target.replace(scheme: 'https');
}

/// 集去重：按 URL 去重、**保序**（顺序就是站点给的顺序）。
List<RuleEpisode> dedupeRuleEpisodes(List<RuleEpisode> episodes) {
  final seen = <String>{};
  final out = <RuleEpisode>[];
  for (final episode in episodes) {
    final url = episode.url.trim();
    if (url.isEmpty) continue;
    if (!seen.add(url)) continue;
    out.add(episode);
  }
  return out;
}

/// 线路去重：先滤掉没有集的线路，再去掉「集列表一模一样」的重复线路；
/// 名字统一重排成 `线路 1..N`（站点自己的线路名往往只是「线路一」这种，
/// 而且不同源的叫法不统一，UI 上统一更好点）。
List<RuleRoad> dedupeRuleRoads(List<RuleRoad> roads) {
  final seen = <String>{};
  final out = <RuleRoad>[];
  for (final road in roads) {
    final episodes = dedupeRuleEpisodes(road.episodes);
    if (episodes.isEmpty) continue;
    final key = episodes.map((e) => e.url).join('\n');
    if (!seen.add(key)) continue;
    out.add(RuleRoad(name: '线路 ${out.length + 1}', episodes: episodes));
  }
  return out;
}

/// 集名归一（O2，纯函数）：跨源匹配前把「第三集」「第3集」「EP03」「第 3 集
/// 高清」归到同一个键上。
///
/// 做四件事（顺序有讲究）：
/// 1. 全角 → 半角（`０–９` / `Ａ–Ｚ` / 全角空格），否则「第３集」永远配不上；
/// 2. 中文数字 → 阿拉伯数字（`十二` → `12`，支持十 / 百 / 千；
///    `万` / `亿` 不动 —— 集名里不该出现，误转换比不转换更糟）；
/// 3. 去装饰：空白、括号、常见标点、`高清 / 蓝光 / HD / 完整版` 这类后缀；
/// 4. 小写。
///
/// **不做**：不去掉「第…集」前缀本身（它是集名语义的一部分，去掉后
/// 「第1集」与「第1集预告」更难区分）。
String normalizeEpisodeName(String raw) {
  if (raw.isEmpty) return '';
  final buffer = StringBuffer();
  for (final unit in raw.codeUnits) {
    if (unit == 0x3000) {
      buffer.write(' '); // 全角空格
    } else if (unit >= 0xFF01 && unit <= 0xFF5E) {
      buffer.writeCharCode(unit - 0xFEE0); // 全角 ASCII
    } else {
      buffer.writeCharCode(unit);
    }
  }
  var text = buffer.toString();
  text = text.replaceAllMapped(
    RegExp('[零〇一二两三四五六七八九十百千]+'),
    (match) {
      final value = _chineseNumber(match.group(0)!);
      return value == null ? match.group(0)! : '$value';
    },
  );
  text = text.replaceAll(RegExp(r'[\s\u00A0]+'), '');
  text = text.replaceAll(
    RegExp(r'''[\[\]【】()（）{}<>《》「」『』·•\-—_/\\|,，.。:：;；!！?？"'''
        r"""'“”‘’*#]+"""),
    '',
  );
  for (final token in const [
    '高清',
    '超清',
    '蓝光',
    '完整版',
    '在线观看',
    '手机版',
    'HD',
  ]) {
    text = text.replaceAll(token, '');
  }
  return text.toLowerCase();
}

/// 从集名里解析「第几集」（O2，纯函数；解析不出返回 null）。
///
/// 优先级：`第N` > `N集 / N话 / N期` > 最后一个数字。前两条覆盖了规则源里
/// 绝大多数写法（「第十二集」「12话」），最后一条兜「EP03」这类。
int? episodeNumberOf(String raw) {
  final text = normalizeEpisodeName(raw);
  if (text.isEmpty) return null;
  for (final pattern in const [
    r'第(\d+)',
    r'(\d+)[集话話期]',
  ]) {
    final match = RegExp(pattern).firstMatch(text);
    if (match != null) return int.tryParse(match.group(1)!);
  }
  final all = RegExp(r'\d+').allMatches(text);
  if (all.isEmpty) return null;
  return int.tryParse(all.last.group(0)!);
}

/// 在 [episodes] 里找与 [name] / [index] 对应的那一集（**匹配不到返回 null**）。
///
/// 三级优先级（宁可不切，不乱配）：
/// 1. 集名归一后**完全相等**（`第三集` == `第3集` == `第 3 集`）；
/// 2. 集号相等（从集名里解析；[name] 解析不出时用 [index]（1 起）兜底）；
/// 3. 集名**包含**（双向包含；只在这一步才放宽）。
RuleEpisode? matchEpisode(
  List<RuleEpisode> episodes, {
  String? name,
  int? index,
}) {
  if (episodes.isEmpty) return null;
  final target = normalizeEpisodeName(name ?? '');
  if (target.isEmpty && index == null) return null;

  if (target.isNotEmpty) {
    for (final episode in episodes) {
      if (normalizeEpisodeName(episode.name) == target) return episode;
    }
  }

  final number = episodeNumberOf(name ?? '') ?? index;
  if (number != null) {
    for (final episode in episodes) {
      if (episodeNumberOf(episode.name) == number) return episode;
    }
  }

  if (target.isNotEmpty) {
    for (final episode in episodes) {
      final candidate = normalizeEpisodeName(episode.name);
      if (candidate.isEmpty) continue;
      if (candidate.contains(target) || target.contains(candidate)) {
        return episode;
      }
    }
  }
  return null;
}

/// 中文数字串 → 整数（只处理到「千」；不认识 / 空串返回 null）。
///
/// `十二` = 12、`二十` = 20、`二十三` = 23、`一百零五` = 105。
int? _chineseNumber(String run) {
  const digits = {
    '零': 0,
    '〇': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  var total = 0;
  var current = 0;
  var sawAny = false;
  for (final ch in run.split('')) {
    final digit = digits[ch];
    if (digit != null) {
      current = digit;
      sawAny = true;
      continue;
    }
    final unit = switch (ch) {
      '十' => 10,
      '百' => 100,
      '千' => 1000,
      _ => null,
    };
    if (unit == null) return null;
    total += (current == 0 ? 1 : current) * unit;
    current = 0;
    sawAny = true;
  }
  if (!sawAny) return null;
  return total + current;
}

/// 取一个节点上某条选择器的**第一个值**（空选择器 / 取不到返回空串）。
String firstRuleValue(HtmlNode node, SelectorValue selector) {
  final hits = evaluateSelector(node, selector);
  for (final hit in hits) {
    if (hit.value.trim().isNotEmpty) return hit.value.trim();
  }
  return '';
}

/// 原生 HTML 求值器**不支持**的写法 → 一句原因；支持返回 null。
///
/// 为什么要静态判：`video_rule_html.dart` 只实现了 CSS / XPath 的一个子集，
/// 遇到没实现的语法它只能返回空列表 —— 那会表现成「这个源搜不到任何东西」，
/// 是最难自查的一类失败。这里提前判死，UI 明说「这条规则本版不支持」。
String? videoRuleSelectorProblem(String raw) {
  final selector = parseSelector(raw);
  return _selectorProblem(selector);
}

String? _selectorProblem(SelectorValue selector) {
  switch (selector.kind) {
    case SelectorKind.none:
    case SelectorKind.self:
    case SelectorKind.children:
      return null;
    case SelectorKind.textFilter:
      return null;
    case SelectorKind.regex:
      return null;
    case SelectorKind.css:
      if (_hasCssPseudo(selector.query)) {
        return 'CSS 伪类（${selector.query}）暂不支持';
      }
      return null;
    case SelectorKind.xpath:
      final lower = selector.query.toLowerCase();
      // 本版支持的：`contains(@a,'v')` / `starts-with(@a,'v')`（O2）、
      // `text()='v'` / `text()="v"`、轴 `parent::` / `following-sibling::` /
      // `preceding-sibling::` / `child::`、联合 `|`（S 批，见
      // `video_rule_html.dart` 的 `selectXPath`）。这里挡的是**仍然算不了**的：
      // `contains(text(),…)`、其它轴的 `::`、`@*`、以及剩余任何 `text()`。
      if (lower.contains('@*')) return 'XPath 的 @* 暂不支持';
      if (RegExp(r'(contains|starts-with)\s*\(\s*text\s*\(').hasMatch(lower)) {
        return 'XPath 的 contains(text(),…) 暂不支持';
      }
      // 去掉已支持的 `text()='v'` / `text()="v"` 后还剩下 text() → 其它用法不支持
      final restText = lower.replaceAll(
        RegExp(r'''text\(\s*\)\s*=\s*(?:"[^"]*"|'[^']*')'''),
        '',
      );
      if (restText.contains('text()')) return 'XPath 的 text() 暂不支持';
      for (final match in RegExp(r'([a-z][a-z-]*)::').allMatches(lower)) {
        final axis = match.group(1)!;
        if (axis != 'parent' &&
            axis != 'following-sibling' &&
            axis != 'preceding-sibling' &&
            axis != 'child') {
          return 'XPath 的 $axis:: 轴暂不支持';
        }
      }
      if (lower.contains('ancestor') || lower.contains('descendant')) {
        return 'XPath 的 ancestor / descendant 轴暂不支持';
      }
      return null;
    case SelectorKind.jsonPath:
      return 'JSONPath 规则暂不支持（规则源只解析 HTML）';
    case SelectorKind.js:
      return '规则用了 JS（${selector.raw}），本版不支持';
    case SelectorKind.unsupported:
      return '选择器写法不认识（${selector.raw}）';
  }
}

/// CSS 里有没有伪类（`:hover` / `:nth-child` / `:not(…)`）。
///
/// 手动扫一遍 `[` … `]` 与引号，避免把 `[data-x="a:b"]` 里的冒号误判成伪类。
bool _hasCssPseudo(String query) {
  var inBracket = 0;
  var quote = '';
  for (var i = 0; i < query.length; i++) {
    final ch = query[i];
    if (quote.isNotEmpty) {
      if (ch == quote) quote = '';
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch == '[') {
      inBracket++;
    } else if (ch == ']') {
      if (inBracket > 0) inBracket--;
    } else if (ch == ':' && inBracket == 0) {
      return true;
    }
  }
  return false;
}

String _issueText(VideoRuleIssue issue) {  final reason = issue.reason == kSelectorReasonJs
      ? '需要 JS'
      : (issue.reason == kSelectorReasonSyntax
          ? '语法不认识'
          : (issue.reason == kSelectorReasonEmpty ? '规则为空' : issue.reason));
  return '${issue.field}（$reason）';
}

String _durationText(Duration duration) {
  if (duration.inMilliseconds < 1000) return '${duration.inMilliseconds}ms';
  return '${duration.inSeconds} 秒';
}

/// 折叠空白：搜到的标题里常有全角空格 / 换行（直接进 UI 会撑高一行）。
String _collapseLine(String raw) =>
    raw.replaceAll(RegExp(r'[\s\u00A0\u3000]+'), ' ').trim();

String _describeFetchError(Object error) {
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '打开页面超时';
      case DioExceptionType.badResponse:
        final code = error.response?.statusCode;
        return code == null ? '站点返回了异常响应' : '站点返回 HTTP $code';
      case DioExceptionType.badCertificate:
        return '站点证书校验失败';
      case DioExceptionType.connectionError:
        return '连不上站点（域名解析或网络不可用）';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.unknown:
        return '网络请求失败';
    }
  }
  return '$error';
}

/// Dio 默认抓页实现：**按字节抓再自己解码**（中文小站大量声明 gbk 实吐 UTF-8，
/// 交给 Dio 按 header 解会把整页变乱码）。
Future<RulePage> dioFetcher(Uri url, Map<String, String> headers) async {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 20),
    followRedirects: true,
    headers: {
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36',
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      ...headers,
    },
  ));
  final response = await dio.getUri<List<int>>(
    url,
    options: Options(
      responseType: ResponseType.bytes,
      validateStatus: (status) => status != null && status >= 200 && status < 400,
    ),
  );
  final bytes = response.data;
  if (bytes == null || bytes.isEmpty) {
    throw const RuleFetchException('站点返回了空内容');
  }
  final charset = _charsetOf(response.headers.value('content-type'));
  final decoded = decodeTextBytes(bytes, charsetHint: charset);
  final body = decoded.text;
  if (body.trim().isEmpty) {
    throw const RuleFetchException('站点返回了空内容');
  }
  return RulePage(
    url: response.realUri.toString(),
    body: body,
    encoding: decoded.encoding,
  );
}

String? _charsetOf(String? contentType) {
  if (contentType == null) return null;
  final match = RegExp(r'charset=([\w-]+)', caseSensitive: false)
      .firstMatch(contentType);
  return match?.group(1);
}

Future<List<T>> _pool<T>(int limit, List<Future<T> Function()> tasks) async {
  final results = List<T?>.filled(tasks.length, null);
  var next = 0;
  Future<void> worker() async {
    while (true) {
      final index = next++;
      if (index >= tasks.length) return;
      results[index] = await tasks[index]();
    }
  }

  final workers = <Future<void>>[];
  for (var i = 0; i < limit && i < tasks.length; i++) {
    workers.add(worker());
  }
  await Future.wait(workers);
  return [for (final item in results) item as T];
}
