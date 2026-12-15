/// 第三方「视频规则源」模型（N1）。
///
/// 目标是「规则 JSON 定义站点 → 搜索 → 剧集（线路）→ 播放页 URL →
/// 无头 WebView 嗅探 m3u8/mp4 → 现有 ExoPlayer 播」。本文件只做**模型**：
/// 解析 / 清洗 / 选择器可用性判定 / JSON 往返。搜索、选集、播放 UI 在 N2，
/// 规则管理与健康检查在 N3。
///
/// ## 字段口径（按 N1 需求定死，不要扩散）
/// ```jsonc
/// {
///   "schema": 1,
///   "id": "rule_xxx",            // 稳定主键，缺省用 name 的小写 hash
///   "name": "显示名",
///   "enabled": true,
///   "baseUrl": "https://site/",
///   "search": { "url": "...@keyword...", "method": "GET", "list": "css:...",
///               "name": "css:...@text", "href": "css:...@attr:href" },
///   "chapters": { "roads": "css:...", "episodes": "css:a", "nameFromText": true },
///   "play": { "pageUrlFrom": "episode", "timeoutMs": 15000, "prefer": ["hls","mp4"] },
///   "headers": { "userAgent": "", "referer": "" }
/// }
/// ```
/// - 只有 [VideoRule.name] / [VideoRule.baseUrl] 是必填；
/// - **U 批（v2.90.0）**：Kazumi API 模式字段按同名接进来 —— `searchMode` /
///   `chapterMode`（`xpath` | `api`）、`searchApiConfig` / `chapterApiConfig`
///   （原样 JSON Map，内部不改写）；模型只负责存取 / 透传，执行在
///   `services/video_rule_service.dart`；
/// - 选择器**复用** `services/book_rule/selector.dart` 的 [parseSelector]
///   （CSS / XPath / `@text` / `@attr:x` / `||` / `&&` / 链式 / 索引都能用），
///   但**不复用 legado 的整套字段语义**；
/// - **不接 JS**：`<js>` / `@js:` / `{{…}}` / `@get:` / `@put:` 在
///   [validateVideoRuleSelectors] 里一律判 `js` 并带原因（N2 据此拒绝搜索并
///   显示「这个源需要 JS」），绝不「当 CSS 硬跑」。
///
/// ## 两种取值写法的关系
/// 需求示例里写的是 `css:...|text` / `css:...|attr:href`，而选择器引擎认的是
/// legado 的 `@text` / `@attr:href`。为了让示例能直接用，[normalizeVideoRuleSelector]
/// 只把**末尾**一段 `|text` / `|html` / `|attr:x` 映射成 `@text` / `@html` /
/// `@attr:x`，不碰 `||` 回退链，也不碰中间段。解析入口统一做一次，
/// 存储里落的是归一后的写法（N2 可以直接 `parseSelector`）。
///
/// ## 永不抛异常
/// 规则是用户手抄 / 从网上抄的 JSON，缺字段、类型错、选择器写坏都不该让
/// 整个规则列表崩掉。解析层全部容错，坏数据由 [isUsableVideoRule] 逐条过滤。
library;

import 'dart:convert';

import '../services/book_rule/selector.dart';

/// 当前模型版本（字段语义变化时才动它；N1 固定 1）。
const int kVideoRuleSchema = 1;

/// 规则 id 前缀（存储 / 路由里一眼能看出这是规则主键）。
const String kVideoRuleIdPrefix = 'rule_';

/// [VideoPlayRule.timeoutMs] 的默认值：15 秒。
const int kDefaultVideoRuleTimeoutMs = 15000;

/// [VideoPlayRule.prefer] 的默认顺序：先 HLS，再 mp4 直链。
const List<String> kDefaultVideoRulePrefer = ['hls', 'mp4'];

/// 一条视频规则源。
class VideoRule {
  final int schema;

  /// 稳定主键（同名规则派生出同一个 id；导入去重、存储覆盖都用它）。
  final String id;

  final String name;
  final bool enabled;

  /// 规则自身的版本号（O1）：内置包 / 远程索引里的**同一条**规则靠它判新旧。
  ///
  /// 用字符串而不是 int：上游写 `1.2` / `1.10` / `v3` 都很常见，按**数字段**
  /// 比较（[compareVideoRuleVersion]）才符合直觉 —— `1.2 < 1.10`。
  /// 没有版本号的规则是空串，比较时当 0，因此「本地手抄的规则」永远不会被
  /// 同样没有版本号的内置条目覆盖。
  final String version;

  /// 站点根地址（拼相对链接、校验同站用）。
  final String baseUrl;

  final VideoSearchRule search;
  final VideoChaptersRule chapters;
  final VideoPlayRule play;
  final VideoHeaders headers;

  /// 搜索模式（U 批，照 Kazumi `Plugin.searchMode`）：`xpath`（默认，HTML 选择器）
  /// / `api`（JSON 接口，配置在 [searchApiConfig]）。
  final String searchMode;

  /// 章节模式（U 批，照 Kazumi `Plugin.chapterMode`）：`xpath` / `api`。
  final String chapterMode;

  /// API 搜索配置（Kazumi `searchApiConfig` 原样结构：`request` / `listPath` /
  /// `namePath` / `sourcePath` / `sourceTemplate`）。内部是 JSON，清洗不改写。
  final Map<String, dynamic>? searchApiConfig;

  /// API 章节配置（Kazumi `chapterApiConfig` 原样结构）。
  final Map<String, dynamic>? chapterApiConfig;

  const VideoRule({
    this.schema = kVideoRuleSchema,
    this.id = '',
    required this.name,
    this.enabled = true,
    this.version = '',
    required this.baseUrl,
    this.search = const VideoSearchRule(),
    this.chapters = const VideoChaptersRule(),
    this.play = const VideoPlayRule(),
    this.headers = const VideoHeaders(),
    this.searchMode = 'xpath',
    this.chapterMode = 'xpath',
    this.searchApiConfig,
    this.chapterApiConfig,
  });

  /// 存储 / 去重键。
  String get key => id;

  Map<String, dynamic> toJson() => {
        'schema': schema,
        'id': id,
        'name': name,
        'enabled': enabled,
        'version': version,
        'baseUrl': baseUrl,
        'search': search.toJson(),
        'chapters': chapters.toJson(),
        'play': play.toJson(),
        'headers': headers.toJson(),
        'searchMode': searchMode,
        'chapterMode': chapterMode,
        if (searchApiConfig != null) 'searchApiConfig': searchApiConfig,
        if (chapterApiConfig != null) 'chapterApiConfig': chapterApiConfig,
      };

  @override
  String toString() => 'VideoRule($id, $name, $baseUrl)';
}

/// 搜索规则：`url` 是地址模板（`@keyword` 由 N2 替换），其余是选择器。
class VideoSearchRule {
  final String url;

  /// 请求方法（当前只声明 GET / POST；N2 的搜索服务按它发请求）。
  final String method;

  /// 搜索结果列表（每条 = 一部剧 / 一个合集）。
  final String list;

  /// 标题取值。
  final String name;

  /// 详情 / 剧集页链接取值。
  final String href;

  const VideoSearchRule({
    this.url = '',
    this.method = 'GET',
    this.list = '',
    this.name = '',
    this.href = '',
  });

  factory VideoSearchRule.fromJson(Map<String, dynamic> json) => VideoSearchRule(
        url: _asString(json['url']),
        method: _asString(json['method'], 'GET'),
        list: _asString(json['list']),
        name: _asString(json['name']),
        href: _asString(json['href']),
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'method': method,
        'list': list,
        'name': name,
        'href': href,
      };
}

/// 剧集（线路）规则。
class VideoChaptersRule {
  /// 线路容器（一条线路一个节点；没有多线路的站点留空）。
  final String roads;

  /// 单集节点选择器。
  final String episodes;

  /// 集名是否直接取节点文字（false = 用 `search.name` 那类选择器再取）。
  final bool nameFromText;

  const VideoChaptersRule({
    this.roads = '',
    this.episodes = '',
    this.nameFromText = true,
  });

  factory VideoChaptersRule.fromJson(Map<String, dynamic> json) =>
      VideoChaptersRule(
        roads: _asString(json['roads']),
        episodes: _asString(json['episodes']),
        nameFromText: _asBool(json['nameFromText'], true),
      );

  Map<String, dynamic> toJson() => {
        'roads': roads,
        'episodes': episodes,
        'nameFromText': nameFromText,
      };
}

/// 播放规则。
class VideoPlayRule {
  /// 播放页地址从哪个字段取（当前只认 `episode`：选集节点自带的 href）。
  final String pageUrlFrom;

  /// 嗅探超时（毫秒，1000–60000）。
  final int timeoutMs;

  /// 流类型偏好（`hls` / `mp4` / `progressive` / `hlsLocal`）。
  final List<String> prefer;

  const VideoPlayRule({
    this.pageUrlFrom = 'episode',
    this.timeoutMs = kDefaultVideoRuleTimeoutMs,
    this.prefer = kDefaultVideoRulePrefer,
  });

  factory VideoPlayRule.fromJson(Map<String, dynamic> json) => VideoPlayRule(
        pageUrlFrom: _asString(json['pageUrlFrom'], 'episode'),
        timeoutMs: _asInt(json['timeoutMs'], kDefaultVideoRuleTimeoutMs),
        prefer: _asStringList(json['prefer']),
      );

  Map<String, dynamic> toJson() => {
        'pageUrlFrom': pageUrlFrom,
        'timeoutMs': timeoutMs,
        'prefer': prefer,
      };
}

/// 规则源请求头（只收 UA / Referer；其它头 N2 再说，别扩散）。
class VideoHeaders {
  final String userAgent;
  final String referer;

  const VideoHeaders({this.userAgent = '', this.referer = ''});

  factory VideoHeaders.fromJson(Map<String, dynamic> json) => VideoHeaders(
        userAgent: _asString(json['userAgent']),
        referer: _asString(json['referer']),
      );

  Map<String, dynamic> toJson() => {
        'userAgent': userAgent,
        'referer': referer,
      };

  /// 转成原生通道 / 嗅探用的头表（**空值不传**）。
  ///
  /// 键名用 `userAgent` / `referer`（原生侧大小写不敏感归一），与
  /// `BiliDashPlayerPlugin` / `RuleStreamSnifferPlugin` 的入参一致。
  Map<String, String> toRequestHeaders() {
    final out = <String, String>{};
    final ua = userAgent.trim();
    final ref = referer.trim();
    if (ua.isNotEmpty) out['userAgent'] = ua;
    if (ref.isNotEmpty) out['referer'] = ref;
    return out;
  }
}

/// 选择器不可用的原因（UI 上要能说清「是语法不认识」还是「需要 JS」）。
class VideoRuleIssue {
  /// 出问题的字段路径（`search.list` / `chapters.episodes` / `search.url` …）。
  final String field;

  /// 原因码：`js` / `syntax` / `empty` / `parse`（见 selector.dart 的常量）。
  final String reason;

  /// 原始规则串（UI 展示 / 日志用）。
  final String selector;

  const VideoRuleIssue({
    required this.field,
    required this.reason,
    required this.selector,
  });

  @override
  String toString() => 'VideoRuleIssue($field → $reason)';
}

/// 解析一份规则 JSON（**永不抛异常**；缺字段走默认值）。
///
/// 返回前统一过 [normalizeVideoRule]：清洗 name/baseUrl、派生 id、
/// 归一选择器的 `|text` 写法、裁剪明显越界的 timeout / prefer。
VideoRule parseVideoRule(Map<String, dynamic> json) {
  return normalizeVideoRule(
    VideoRule(
      schema: _asInt(json['schema'], kVideoRuleSchema),
      id: _asString(json['id']),
      name: _asString(json['name']),
      enabled: _asBool(json['enabled'], true),
      version: _cleanVersion(json['version']),
      baseUrl: _asString(json['baseUrl']),
      search: VideoSearchRule.fromJson(_asMap(json['search'])),
      chapters: VideoChaptersRule.fromJson(_asMap(json['chapters'])),
      play: VideoPlayRule.fromJson(_asMap(json['play'])),
      headers: VideoHeaders.fromJson(_asMap(json['headers'])),
      searchMode: _cleanRuleMode(json['searchMode']),
      chapterMode: _cleanRuleMode(json['chapterMode']),
      searchApiConfig: _asJsonMapOrNull(json['searchApiConfig']),
      chapterApiConfig: _asJsonMapOrNull(json['chapterApiConfig']),
    ),
  );
}

/// 清洗并补齐一条规则（纯函数，可反复调用）。
///
/// - `name`：去零宽字符、连续空白压成一个空格、去首尾空白；
/// - `baseUrl`：只去零宽字符与首尾空白（地址中间的空白交给校验，不瞎猜）；
/// - `id`：空 → 由清洗后的 name 派生（[videoRuleIdFor]，稳定且大小写不敏感）；
/// - 选择器：走 [normalizeVideoRuleSelector]（`|text` → `@text` 等）；
/// - `timeoutMs`：≤0 取默认，越界 clamp 到 1000–60000；
/// - `prefer`：小写去重、只留认识的类型，空则回默认 `[hls, mp4]`。
VideoRule normalizeVideoRule(VideoRule rule) {
  final name = _cleanLine(rule.name);
  final baseUrl = _cleanUrl(rule.baseUrl);
  final rawId = _cleanLine(rule.id);
  return VideoRule(
    schema: rule.schema <= 0 ? kVideoRuleSchema : rule.schema,
    id: rawId.isEmpty ? videoRuleIdFor(name) : rawId,
    name: name,
    enabled: rule.enabled,
    version: _cleanVersion(rule.version),
    baseUrl: baseUrl,
    search: VideoSearchRule(
      url: _cleanUrl(rule.search.url),
      method: _cleanMethod(rule.search.method),
      list: normalizeVideoRuleSelector(rule.search.list),
      name: normalizeVideoRuleSelector(rule.search.name),
      href: normalizeVideoRuleSelector(rule.search.href),
    ),
    chapters: VideoChaptersRule(
      roads: normalizeVideoRuleSelector(rule.chapters.roads),
      episodes: normalizeVideoRuleSelector(rule.chapters.episodes),
      nameFromText: rule.chapters.nameFromText,
    ),
    play: VideoPlayRule(
      pageUrlFrom: _cleanToken(rule.play.pageUrlFrom, 'episode'),
      timeoutMs: rule.play.timeoutMs <= 0
          ? kDefaultVideoRuleTimeoutMs
          : rule.play.timeoutMs.clamp(1000, 60000),
      prefer: _normalizePrefer(rule.play.prefer),
    ),
    headers: VideoHeaders(
      userAgent: _cleanHeaderValue(rule.headers.userAgent),
      referer: _cleanHeaderValue(rule.headers.referer),
    ),
    searchMode: _cleanRuleMode(rule.searchMode),
    chapterMode: _cleanRuleMode(rule.chapterMode),
    // API 配置内部是 JSON 结构，只做深拷贝，不改写字段
    searchApiConfig: _deepCopyJsonMap(rule.searchApiConfig),
    chapterApiConfig: _deepCopyJsonMap(rule.chapterApiConfig),
  );
}

/// 派生稳定 id：`rule_` + name（小写、清洗后）的 32 位 FNV-1a 十六进制。
///
/// 为什么不用 `String.hashCode`：它只保证同一进程内稳定，换 Dart 版本 / 平台
/// （Web 上还是另一套算法）可能变；规则 id 是存储主键，变了等于用户的源
/// 全部重新出现一遍。FNV-1a 的每一步都写死在代码里，跨版本可复现。
String videoRuleIdFor(String name) {
  final lower = _cleanLine(name).toLowerCase();
  var hash = 0x811c9dc5;
  for (final unit in lower.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return '$kVideoRuleIdPrefix${hash.toRadixString(16).padLeft(8, '0')}';
}

/// 只换启用态、其余字段**原样**（导入 / 内置包覆盖时保留用户手动停用的状态）。
///
/// 为什么要有这个函数：`VideoRule` 的构造参数有十来个，每加一个字段都要在
/// 「只改一处」的地方补一遍 —— 漏一个（比如 O1 的 `version`）就是静默丢数据。
/// 所有「复制一份但改一个字段」的调用点都走这里，见 `VideoRuleStore.setEnabled`。
VideoRule rebuildVideoRule(VideoRule rule, {bool? enabled}) => VideoRule(
      schema: rule.schema,
      id: rule.id,
      name: rule.name,
      enabled: enabled ?? rule.enabled,
      version: rule.version,
      baseUrl: rule.baseUrl,
      search: rule.search,
      chapters: rule.chapters,
      play: rule.play,
      headers: rule.headers,
      searchMode: rule.searchMode,
      chapterMode: rule.chapterMode,
      searchApiConfig: rule.searchApiConfig,
      chapterApiConfig: rule.chapterApiConfig,
    );

/// 比较两条规则的版本号：>0 表示 [candidate] 更新，<0 表示更旧，0 = 同版本。
///
/// **按数字段比较**（不是字典序）：`1.2 < 1.10`，`1.0 == 1`，`v2` 与 `2` 等价。
/// 缺的段当 0；非数字前缀（`v` / `r`）忽略。空版本当 0 —— 所以「本地手抄、
/// 没有版本号」的规则不会被另一条同样没版本号的条目覆盖（0 > 0 不成立）。
int compareVideoRuleVersion(String candidate, String current) {
  final a = _versionSegments(candidate);
  final b = _versionSegments(current);
  final length = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final left = i < a.length ? a[i] : 0;
    final right = i < b.length ? b[i] : 0;
    if (left == right) continue;
    return left > right ? 1 : -1;
  }
  return 0;
}

/// 版本串里的数字段（`1.10-beta` → `[1, 10]`）。
List<int> _versionSegments(String raw) {
  final matches = RegExp(r'\d+').allMatches(raw.trim());
  return [for (final m in matches) int.tryParse(m.group(0)!) ?? 0];
}

/// 逐条检查规则里会执行的选择器；返回**不可用**清单（空 = 全可用）。
///
/// 口径：
/// - `search.url` 是**地址模板**不是选择器（`@keyword` 在 legado 里会被当链式
///   分隔符），只查 JS 痕迹（`<js>` / `@js:` / `{{…}}` / `@get:` / `@put:`）；
/// - 其余字段交给 [parseSelector]；`unsupported` / `js` 都算不可用，原因码原样
///   带出，UI 才能区分「语法不认识」与「需要 JS」。
///
/// **不做**的事：不检查空选择器（空 = 不取，很多源本来就不给剧集列表）、
/// 不检查站点可达性（那是 N3 健康检查的事）。
List<VideoRuleIssue> validateVideoRuleSelectors(VideoRule rule) {
  final issues = <VideoRuleIssue>[];

  void check(String field, String raw) {
    final value = parseSelector(raw);
    if (!value.isUnsupported) return;
    issues.add(VideoRuleIssue(
      field: field,
      reason: value.reason ?? 'unsupported',
      selector: value.raw,
    ));
  }

  if (_hasJsTrace(rule.search.url)) {
    issues.add(VideoRuleIssue(
      field: 'search.url',
      reason: kSelectorReasonJs,
      selector: rule.search.url,
    ));
  }
  check('search.list', rule.search.list);
  check('search.name', rule.search.name);
  check('search.href', rule.search.href);
  check('chapters.roads', rule.chapters.roads);
  check('chapters.episodes', rule.chapters.episodes);
  return issues;
}

/// 这条规则有没有资格进存储 / 参与搜索：`name` 与 `baseUrl` 都不能为空。
///
/// 与 `BookSourceStore._read` 的脏数据口径一致：没名字的行在管理页是一行空白
/// 且永远匹配不到站点；没 baseUrl 的源每次拼地址都必然失败。
bool isUsableVideoRule(VideoRule rule) =>
    rule.name.trim().isNotEmpty && rule.baseUrl.trim().isNotEmpty;

/// 归一选择器里的「取值后缀」写法（见文件头说明）。
///
/// 只认**末尾**的 `|text` / `|html` / `|attr:name`；`||` 回退链、中间段、
/// 正则里的 `|` 一律不碰。`|` 前允许空白（`css:a |text`）。
String normalizeVideoRuleSelector(String raw) {
  final trimmed = _cleanSelector(raw);
  if (trimmed.isEmpty) return '';
  final match = _kTrailingAccessSuffix.firstMatch(trimmed);
  if (match == null) return trimmed;
  final head = trimmed.substring(0, match.start).trimRight();
  if (head.isEmpty) return trimmed;
  return '$head@${match.group(1)}';
}

// ==================== 内部：清洗 / 宽容类型转换 ====================

/// `|text` / `|html` / `|attr:data-src`（只匹配末尾）。
final RegExp _kTrailingAccessSuffix =
    RegExp(r'\|\s*(text|html|attr:[A-Za-z_][\w\-]*)\s*$');

/// 零宽字符 / BOM（肉眼不可见，但会让标题在列表里量出额外宽度）。
final RegExp _kZeroWidth = RegExp('[\u200B\uFEFF]');

/// 连续空白（含 `\r\n\t`、全角空格）。
final RegExp _kWhitespaceRun = RegExp(r'\s+');

String _cleanLine(Object? v) {
  final raw = _asString(v);
  if (raw.isEmpty) return raw;
  return raw.replaceAll(_kZeroWidth, '').replaceAll(_kWhitespaceRun, ' ').trim();
}

/// 版本号：去零宽字符与首尾空白，中间的空白压成一个空格（`1.2 - beta` 这种）。
String _cleanVersion(Object? v) {
  final raw = _asString(v);
  if (raw.isEmpty) return raw;
  return raw
      .replaceAll(_kZeroWidth, '')
      .replaceAll(_kWhitespaceRun, ' ')
      .trim();
}

/// 地址 / 规则串：只去零宽字符与首尾空白（中间空白可能是规则的一部分）。
String _cleanUrl(Object? v) {
  final raw = _asString(v);
  if (raw.isEmpty) return raw;
  return raw.replaceAll(_kZeroWidth, '').trim();
}

String _cleanSelector(Object? v) => _cleanUrl(v);

String _cleanHeaderValue(Object? v) => _cleanUrl(v);

String _cleanMethod(String raw) {
  final m = raw.trim().toUpperCase();
  return (m == 'GET' || m == 'POST') ? m : 'GET';
}

String _cleanToken(String raw, String fallback) {
  final v = raw.trim().toLowerCase();
  return v.isEmpty ? fallback : v;
}

/// 规则模式：只认 `api`，其余（含空）一律 `xpath`（照 Kazumi `RuleMode.normalize`）。
String _cleanRuleMode(Object? v) =>
    _asString(v).trim().toLowerCase() == 'api' ? 'api' : 'xpath';

/// API 配置：Map 或 JSON 字符串都接（手抄规则可能写成字符串），否则 null。
/// 内部字段一个不改，深拷贝保证调用方改返回值不会串到模型里。
Map<String, dynamic>? _asJsonMapOrNull(Object? v) {
  Object? raw = v;
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    try {
      raw = jsonDecode(text);
    } catch (_) {
      return null;
    }
  }
  if (raw is! Map) return null;
  return {
    for (final entry in raw.entries)
      entry.key.toString(): _deepCopyJson(entry.value),
  };
}

Map<String, dynamic>? _deepCopyJsonMap(Map<String, dynamic>? map) {
  if (map == null) return null;
  return {
    for (final entry in map.entries)
      entry.key: _deepCopyJson(entry.value),
  };
}

Object? _deepCopyJson(Object? value) {
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key.toString(): _deepCopyJson(entry.value),
    };
  }
  if (value is List) return [for (final item in value) _deepCopyJson(item)];
  return value;
}

List<String> _normalizePrefer(List<String> raw) {
  // 小写 → 规范写法（`hlsLocal` 是原生回传的 kind，别在存储里写成全小写）
  const canonical = {
    'hls': 'hls',
    'mp4': 'mp4',
    'progressive': 'progressive',
    'hlslocal': 'hlsLocal',
  };
  final seen = <String>{};
  final out = <String>[];
  for (final item in raw) {
    final v = item.trim().toLowerCase();
    final norm = canonical[v];
    if (norm == null) continue;
    if (seen.add(norm)) out.add(norm);
  }
  return out.isEmpty ? List<String>.of(kDefaultVideoRulePrefer) : out;
}

bool _hasJsTrace(String raw) {
  final lower = raw.toLowerCase();
  if (lower.contains('<js>') || lower.contains('</js>')) return true;
  if (lower.contains('@js:')) return true;
  if (lower.contains('@get:') || lower.contains('@put:')) return true;
  return raw.contains('{{') || raw.contains('}}');
}

String _asString(Object? v, [String fallback = '']) {
  if (v == null) return fallback;
  if (v is String) return v;
  return v.toString();
}

int _asInt(Object? v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

bool _asBool(Object? v, bool fallback) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
  }
  return fallback;
}

Map<String, dynamic> _asMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return {for (final e in v.entries) e.key.toString(): e.value};
  return const {};
}

List<String> _asStringList(Object? v) {
  if (v is! List) return const [];
  return [for (final e in v) if (e != null) e.toString()];
}
