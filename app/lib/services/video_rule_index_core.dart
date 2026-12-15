/// 视频规则索引文档的**形态识别**（O1）。
///
/// 这一层的唯一目的：让「生成工具」(`app/tools/build_video_rules.dart`) 与
/// 「App 内的远程索引服务」(`video_rule_index_service.dart`) 用**同一份**判定，
/// 不出现「工具下得下来、App 下不下来」这种两套口径的漂移。
///
/// 所以本文件是**零依赖纯 Dart**（不 import Flutter、不 import 项目其它文件），
/// `dart run` 能直接把它编进去。
///
/// ## 认四种形态（自动识别）
/// 1. 规则数组：`[ { "name": "X", "baseUrl": "…", … } ]`
/// 2. 包一层：`{ "rules": [ … ] }`
/// 3. 引用列表：`{ "index": [ { "name": "X", "url": "https://…/X.json" } ] }`
///    → 逐个拉单条规则文件（并发 4、单文件 ≤2MB）
/// 4. **目录形态**（O2，Kazumi 规则仓库就是这样）：
///    `[ { "name": "AGE", "version": "1.6", "useNativePlayer": true, … } ]`
///    —— 每条只有名字和元信息，正文在 `<索引目录>/<name>.json`
///    （Kazumi `RulesRepositoryConfig.ruleUri` 的拼法）
///
/// 另外还认**单条规则文件**（顶层就是一个带 `name` + `baseUrl` 的对象）：形态 3
/// 里每个 `url` 指向的就是这种文件，顶层 `--index` 直接指一条规则也说得通。
///
/// ## 顺带把 Kazumi 的字段名译成我们的字段名
/// Kazumi 规则文件的字段是 `baseURL` / `searchURL` / `searchList` / `searchName`
/// / `searchResult` / `chapterRoads` / `chapterResult`，与本项目的
/// `baseUrl` / `search.*` / `chapters.*` 不同名（见 [normalizeVideoRuleSourceEntry]）。
/// 这一层只做**名字翻译**，不做语义改写。
///
/// 判定顺序：顶层数组（目录形态优先）→ `rules` → `index` → 单条规则。都不像时
/// 返回带 [VideoRuleIndexDocument.error] 的结果（**不抛异常**，调用方拿文案原样给用户看）。
library;

/// 单个规则文件的大小上限（2MB）。
///
/// 一条规则 JSON 正常几百字节到几 KB；2MB 已经能装下几千条。超过基本是
/// 「地址指向了一个打包站 / HTML 错误页 / 别的大文件」，读进内存只会白吃 RAM。
const int kVideoRuleIndexMaxBytes = 2 * 1024 * 1024;

/// 拉「引用列表」里单条规则文件时的并发上限。
///
/// 规则文件很小（KB 级），并发 4 比串行快一个数量级；再高对小型静态托管
/// 不礼貌，而且手机端的瓶颈通常是 RTT 不是带宽。
const int kVideoRuleIndexConcurrency = 4;

/// 引用列表里的一条：从哪拉、叫什么。
class VideoRuleIndexRef {
  /// 引用里写的名字（只用于错误提示；真正的规则名以规则文件里的 `name` 为准）。
  final String name;

  /// 规则文件地址（可能是相对索引文档的相对地址，由调用方归一）。
  final String url;

  const VideoRuleIndexRef({required this.name, required this.url});

  @override
  String toString() => 'VideoRuleIndexRef($name → $url)';
}

/// 一份索引文档的解析结果。
class VideoRuleIndexDocument {
  /// 内联规则（形态 1 / 2）。条目已保证是 `Map<String, dynamic>`，**未做字段清洗**
  /// —— 清洗口径属于各自那一侧（工具自己一份、App 用 `parseVideoRule`）。
  final List<Map<String, dynamic>> rules;

  /// 引用列表（形态 3）。非空时 [rules] 必为空。
  final List<VideoRuleIndexRef> refs;

  /// 被跳过的条目及原因（`第 2 条不是对象` / `第 3 条缺少 url` …）。
  final List<String> problems;

  /// 整份文档不可用的原因（非空时 [rules] 与 [refs] 都是空的）。
  final String? error;

  const VideoRuleIndexDocument({
    this.rules = const [],
    this.refs = const [],
    this.problems = const [],
    this.error,
  });

  /// 这份文档一条规则都没给（也没有引用）。
  bool get isEmpty => rules.isEmpty && refs.isEmpty;

  /// 这种形态要怎么取规则：`inline`（直接有规则）/ `refs`（还要再拉）。
  String get shape {
    if (error != null) return 'bad';
    if (refs.isNotEmpty) return 'refs';
    return 'inline';
  }

  @override
  String toString() =>
      'VideoRuleIndexDocument($shape, ${rules.length} 条, ${refs.length} 个引用)';
}

/// 解析一份已经 `jsonDecode` 过的索引文档（**永不抛**）。
///
/// 传 `null` / 字符串 / 数字都只会得到一句 `error`，不会抛。
VideoRuleIndexDocument parseVideoRuleIndexDocument(Object? decoded) {
  if (decoded is List) {
    return _inlineRules(decoded);
  }
  if (decoded is Map) {
    // 单条规则文件可能是 Kazumi 写法（`baseURL`），先翻一次字段名再判定形态
    final map = normalizeVideoRuleSourceEntry(_stringKeyedMap(decoded));
    final rulesKey = _findKey(map, const ['rules', 'ruleList', 'items']);
    if (rulesKey != null) {
      final value = map[rulesKey];
      if (value is List) return _inlineRules(value);
      return VideoRuleIndexDocument(
        error: '索引里的「$rulesKey」不是数组',
      );
    }
    final indexKey = _findKey(map, const ['index', 'refs', 'files']);
    if (indexKey != null) {
      final value = map[indexKey];
      if (value is List) return _indexRefs(value);
      return VideoRuleIndexDocument(
        error: '索引里的「$indexKey」不是数组',
      );
    }
    // 单条规则文件（形态 3 的每个 url 指向的就是它）：有 name 与 baseUrl 就认
    if (_looksLikeRule(map)) {
      return VideoRuleIndexDocument(rules: [map]);
    }
    return const VideoRuleIndexDocument(
      error: '索引 JSON 里没有 rules / index 列表',
    );
  }
  return const VideoRuleIndexDocument(
    error: '索引 JSON 顶层应该是数组或对象',
  );
}

/// 目录形态（Kazumi 规则仓库）：`[{ "name": "AGE", "version": "1.6", … }]`。
///
/// 判据是「**整份数组**每条都只有名字与元信息」：没有任何规则正文
/// （`baseUrl` / `search` / `chapters` / `searchURL` …），也没有引用地址。
/// 只要有一条长得像规则或引用，就按原来的「规则数组」处理 —— 这样「一堆规则
/// 忘了写 baseUrl」仍然是「缺少 baseUrl」的坏条目，不会被误当成目录。
bool _looksLikeKazumiCatalog(List<Object?> list) {
  if (list.isEmpty) return false;
  var names = 0;
  for (final item in list) {
    if (item is! Map) return false;
    final map = _stringKeyedMap(item);
    // 有规则正文 / 有引用地址 → 不是目录
    if (_findKey(map, const [
      'baseUrl',
      'base_url',
      'search',
      'chapters',
      'searchURL',
      'searchList',
      'chapterRoads',
      'url',
      'href',
      'link',
      'path',
    ]) != null) {
      return false;
    }
    final name = (map['name'] ?? map['Name'] ?? '').toString().trim();
    if (name.isEmpty) return false;
    names++;
  }
  return names > 0;
}

/// 目录形态 → 引用列表：`<索引目录>/<name>.json`（Kazumi 的 `ruleUri` 拼法）。
VideoRuleIndexDocument _catalogRefs(List<Object?> list) {
  final refs = <VideoRuleIndexRef>[];
  final problems = <String>[];
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    if (item is! Map) {
      problems.add('第 ${i + 1} 条不是对象');
      continue;
    }
    final map = _stringKeyedMap(item);
    final name = (map['name'] ?? map['Name'] ?? '').toString().trim();
    if (name.isEmpty) {
      problems.add('第 ${i + 1} 条缺少 name');
      continue;
    }
    refs.add(VideoRuleIndexRef(
      name: name,
      url: '${Uri.encodeComponent(name)}.json',
    ));
  }
  return VideoRuleIndexDocument(refs: refs, problems: problems);
}

/// Kazumi 规则文件的字段名 → 本项目字段名（**幂等，永不抛**）。
///
/// | Kazumi | 本项目 |
/// |---|---|
/// | `baseURL` | `baseUrl` |
/// | `searchURL` | `search.url` |
/// | `searchList` / `searchName` / `searchResult` | `search.list` / `search.name` / `search.href` |
/// | `chapterRoads` / `chapterResult` | `chapters.roads` / `chapters.episodes` |
/// | `userAgent` / `referer` | `headers.userAgent` / `headers.referer` |
/// | `usePost: true` | `search.method = POST` |
///
/// 三处细节（都是 Kazumi 语义的直译，不是本项目发明）：
/// - Kazumi 的 `searchResult` 取的是节点的 `href` 属性，而本项目默认取文字，
///   所以结尾没有取值后缀时补一个 `@href`；
/// - Kazumi 的 `searchName` 取节点文字，写成 `…/text()` 的**末尾一段**去掉
///   （本项目的 XPath 子集不支持 `text()`，取文字本来就是默认行为）；
/// - 已经是本项目字段的条目**一个字节都不改**（`isKazumiRuleEntry` 为假时
///   原样返回），所以反复过一遍不会改写用户的规则。
Map<String, dynamic> normalizeVideoRuleSourceEntry(Map<String, dynamic> raw) {
  final map = Map<String, dynamic>.of(raw);
  if (!_isKazumiRuleEntry(map)) return map;

  String textOf(String key) {
    final found = _findKey(map, [key]);
    return found == null ? '' : (map[found] ?? '').toString().trim();
  }

  // `_findKey` 大小写不敏感，所以这一个取法同时覆盖 `baseUrl` / `baseURL` /
  // `base_url`（Kazumi 用的是全大写 URL 那个）
  final base = textOf('baseUrl');
  if (base.isNotEmpty) map['baseUrl'] = base;

  final version = textOf('version');
  if (version.isNotEmpty) map['version'] = version;

  final search = <String, dynamic>{};
  final existingSearch = map['search'];
  if (existingSearch is Map) {
    search.addAll({
      for (final entry in existingSearch.entries)
        entry.key.toString(): entry.value,
    });
  }
  void put(String key, String value) {
    if (value.isNotEmpty) search[key] = value;
  }

  put('url', textOf('searchURL'));
  put('list', _stripTextNodeSuffix(textOf('searchList')));
  put('name', _stripTextNodeSuffix(textOf('searchName')));
  put('href', _withHrefGetter(_stripTextNodeSuffix(textOf('searchResult'))));
  if (textOf('usePost').toLowerCase() == 'true') {
    search['method'] = 'POST';
  }
  if (search.isNotEmpty) map['search'] = search;

  final chapters = <String, dynamic>{};
  final existingChapters = map['chapters'];
  if (existingChapters is Map) {
    chapters.addAll({
      for (final entry in existingChapters.entries)
        entry.key.toString(): entry.value,
    });
  }
  void putChapter(String key, String value) {
    if (value.isNotEmpty) chapters[key] = value;
  }

  putChapter('roads', _stripTextNodeSuffix(textOf('chapterRoads')));
  putChapter('episodes', _stripTextNodeSuffix(textOf('chapterResult')));
  if (chapters.isNotEmpty) map['chapters'] = chapters;

  final headers = <String, dynamic>{};
  final existingHeaders = map['headers'];
  if (existingHeaders is Map) {
    headers.addAll({
      for (final entry in existingHeaders.entries)
        entry.key.toString(): entry.value,
    });
  }
  final ua = textOf('userAgent');
  if (ua.isNotEmpty) headers['userAgent'] = ua;
  final referer = textOf('referer');
  if (referer.isNotEmpty) headers['referer'] = referer;
  if (headers.isNotEmpty) map['headers'] = headers;

  // U 批：API 模式字段透传（Kazumi `searchMode` / `chapterMode` /
  // `searchApiConfig` / `chapterApiConfig`）。这几个键本来就随 map 拷贝带过来了，
  // 这里显式做大小写归一 / 深拷贝：避免上游写成 `SearchMode`、或调用方改返回的
  // Map 时反向污染原始索引对象。配置内部是 JSON，一个字段都不改写。
  final searchMode = textOf('searchMode');
  if (searchMode.isNotEmpty) {
    map['searchMode'] = searchMode.toLowerCase() == 'api' ? 'api' : 'xpath';
  }
  final chapterMode = textOf('chapterMode');
  if (chapterMode.isNotEmpty) {
    map['chapterMode'] = chapterMode.toLowerCase() == 'api' ? 'api' : 'xpath';
  }
  for (final key in const ['searchApiConfig', 'chapterApiConfig']) {
    final found = _findKey(map, [key]);
    if (found == null) continue;
    final value = map[found];
    if (value is Map) {
      map[key] = {
        for (final entry in value.entries)
          entry.key.toString(): _deepCopyJsonValue(entry.value),
      };
    }
  }

  return map;
}

/// 深拷贝 JSON 值（索引核心保持零依赖，不 import 模型层）。
Object? _deepCopyJsonValue(Object? value) {
  if (value is Map) {
    return {
      for (final entry in value.entries)
        entry.key.toString(): _deepCopyJsonValue(entry.value),
    };
  }
  if (value is List) {
    return [for (final item in value) _deepCopyJsonValue(item)];
  }
  return value;
}

/// 这条 JSON 是不是 Kazumi 写法的规则文件（只认它独有的键名）。
bool _isKazumiRuleEntry(Map<String, dynamic> map) {
  // `baseURL` 与我们自己的 `baseUrl` 只差大小写，所以这里按键名**精确**比对
  if (map.containsKey('baseURL')) return true;
  return _findKey(map, const [
        'searchURL',
        'searchList',
        'searchName',
        'searchResult',
        'chapterRoads',
        'chapterResult',
      ]) !=
      null;
}

/// `//div[2]/text()` → `//div[2]`（只去掉**末尾**那一段）。
String _stripTextNodeSuffix(String raw) {
  final text = raw.trim();
  if (!text.endsWith('/text()')) return raw;
  final head = text.substring(0, text.length - '/text()'.length).trim();
  return head.isEmpty ? raw : head;
}

/// XPath 结果结尾没有取值后缀时补 `@href`（Kazumi 的 searchResult 取 href 属性）。
String _withHrefGetter(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  // `//a[@class='x']` 的结尾是 `]`，不会被误判成「已经有取值后缀」
  if (_kTrailingValueGetter.hasMatch(text)) return text;
  return '$text@href';
}

final RegExp _kTrailingValueGetter = RegExp(
  r'@(href|src|text|html|ownText|textNodes|all|attr:[A-Za-z_][\w\-]*)$',
);

/// 把索引里的相对地址按索引文档地址归一；不是 http(s) 返回空串。
String resolveVideoRuleIndexRef(String raw, String indexUrl) {
  final text = raw.trim();
  if (text.isEmpty) return '';
  try {
    final base = Uri.parse(indexUrl.trim());
    final resolved = base.resolve(text);
    if (!resolved.isScheme('http') && !resolved.isScheme('https')) return '';
    return resolved.toString();
  } catch (_) {
    return '';
  }
}

/// 镜像前缀 → 实际下载地址（纯函数，语义照 `book_rule/index_mirror.dart`）。
///
/// - 模板里有 `<url>` 占位符：原地替换；
/// - 否则当**前缀**拼在 URL 前面（公共加速站就是这个用法，缺斜杠自动补）；
/// - 前缀为空 = 直连，原样返回。
///
/// **不做 URL 编码**：加速站吃的就是原始地址，编码后反而 404。
String applyVideoRuleIndexMirror(String url, String mirrorPrefix) {
  final prefix = mirrorPrefix.trim();
  if (prefix.isEmpty) return url;
  if (prefix.contains('<url>')) return prefix.replaceAll('<url>', url);
  final base = prefix.endsWith('/') ? prefix : '$prefix/';
  return '$base$url';
}

// ==================== 内部 ====================

VideoRuleIndexDocument _inlineRules(List<Object?> list) {
  // 目录形态（Kazumi）：整份数组只有名字，正文在 `<索引目录>/<name>.json`
  if (_looksLikeKazumiCatalog(list)) return _catalogRefs(list);
  final rules = <Map<String, dynamic>>[];
  final problems = <String>[];
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    if (item is! Map) {
      problems.add('第 ${i + 1} 条不是对象');
      continue;
    }
    rules.add(normalizeVideoRuleSourceEntry(_stringKeyedMap(item)));
  }
  return VideoRuleIndexDocument(rules: rules, problems: problems);
}

VideoRuleIndexDocument _indexRefs(List<Object?> list) {
  final refs = <VideoRuleIndexRef>[];
  final problems = <String>[];
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    if (item is! Map) {
      problems.add('第 ${i + 1} 条不是对象');
      continue;
    }
    final map = _stringKeyedMap(item);
    final urlKey = _findKey(map, const ['url', 'href', 'link', 'path']);
    final rawUrl = urlKey == null ? '' : map[urlKey]?.toString().trim() ?? '';
    if (rawUrl.isEmpty) {
      problems.add('第 ${i + 1} 条缺少 url');
      continue;
    }
    final nameKey = _findKey(map, const ['name', 'title', 'label']);
    final rawName = nameKey == null ? '' : map[nameKey]?.toString().trim() ?? '';
    refs.add(VideoRuleIndexRef(
      name: rawName.isEmpty ? rawUrl : rawName,
      url: rawUrl,
    ));
  }
  return VideoRuleIndexDocument(refs: refs, problems: problems);
}

/// 键名大小写不敏感地找一个键（`rules` / `Rules` / `RULES` 都认）。
String? _findKey(Map<String, dynamic> map, List<String> candidates) {
  for (final candidate in candidates) {
    for (final key in map.keys) {
      if (key.toLowerCase() == candidate.toLowerCase()) return key;
    }
  }
  return null;
}

/// 顶层对象看起来像**一条规则**（`name` 与 `baseUrl` 都在）。
bool _looksLikeRule(Map<String, dynamic> map) {
  final nameKey = _findKey(map, const ['name']);
  // 只认 baseUrl：`url` 是引用条目的键，单条规则缺 baseUrl 时不该被当成规则放过
  final baseKey = _findKey(map, const ['baseUrl', 'base_url']);
  if (nameKey == null || baseKey == null) return false;
  final name = map[nameKey]?.toString().trim() ?? '';
  final base = map[baseKey]?.toString().trim() ?? '';
  return name.isNotEmpty && base.isNotEmpty;
}

Map<String, dynamic> _stringKeyedMap(Map<dynamic, dynamic> map) => {
      for (final entry in map.entries) entry.key.toString(): entry.value,
    };
