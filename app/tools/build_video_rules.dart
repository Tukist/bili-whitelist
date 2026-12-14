/// 生成「内置视频规则包」→ `app/lib/services/video_rule_bundle.dart`（O1）。
///
/// ## 为什么是生成 Dart 常量，而不是 assets
/// `app/pubspec.yaml` 由发布脚本维护（改它会打架），所以不能往 `assets/` 放
/// JSON。做法与 `app/lib/utils/gbk_table.dart` 相同：**由工具生成一个 Dart
/// 常量文件**，随代码一起编译进包 —— 运行时没有 IO、没有路径问题、不会被
/// 「打包时漏了 asset」这种事故咬到。
///
/// ## 工具是通用的，清单不由工具挑选
/// 仓库里初始的内置清单**是空的**；要内置哪些规则由调用者给一个索引地址。
/// 本工具不访问任何第三方站点，也不认识任何具体站点。
///
/// ## 用法
/// ```bash
/// # 生成空清单（清空内置规则）
/// dart run app/tools/build_video_rules.dart
///
/// # 从索引地址生成（三种形态自动识别，见 video_rule_index_core.dart）
/// dart run app/tools/build_video_rules.dart --index https://example.com/rules.json
/// dart run app/tools/build_video_rules.dart --index ./tmp/index.json --limit 50
/// dart run app/tools/build_video_rules.dart --index <url> --out /tmp/bundle.dart
/// ```
/// `--index` 除了 http(s) 也接受**本地文件路径 / `file:` URI**（CI 与本地验证
/// 用，免得为了跑一次生成工具去架服务器）；索引里的相对地址按索引所在目录 /
/// 目录 URL 归一。
///
/// ## 三种索引形态（与 App 侧同一份识别逻辑）
/// 1. `[ { …规则… } ]`
/// 2. `{ "rules": [ … ] }`
/// 3. `{ "index": [ {"name":"X","url":"…/X.json"} ] }` → 逐个拉单条规则文件
///    （并发 4、单文件 ≤2MB、总条数 ≤ `--limit`）
///
/// ## 失败不覆盖
/// 索引拉不到 / 坏 JSON / 一条可用规则都没有 → 非零退出 + 可读原因，
/// **已有输出文件一个字节都不动**。写文件走「先写临时文件再改名」，中途
/// 失败也不会留下半截 Dart 文件。
///
/// ## 与 `models/video_rule.dart` 的关系
/// 这里是**一份最小的字段清洗**（工具不能 import Flutter 代码，而模型文件
/// 与存储 / 页面在同一个包里，拉进来会把整条依赖链带上）。**改模型字段 /
/// 默认值 / id 算法时必须同步这里**，否则生成的包与 App 解析出来的不是一份东西。
/// 具体要同步的四处：字段清单与默认值、`normalizeVideoRule` 的清洗口径、
/// `videoRuleIdFor` 的 FNV-1a 算法、选择器 `|text` → `@text` 归一。
library;

import 'dart:convert';
import 'dart:io';

import 'package:bili_whitelist_app/services/video_rule_index_core.dart';

/// 抓索引 / 单条规则文件时的 UA（与 App 侧索引下载同口径）。
const String _kUserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// 默认总条数上限（与 `VideoRuleStore.maxRules` 一致：本机只存 100 条）。
const int _kDefaultLimit = 200;

/// 单次抓取 / 读文件的大小上限。
const int _kMaxFetchBytes = 4 * 1024 * 1024;

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('用法：dart run app/tools/build_video_rules.dart '
        '[--index <索引地址>] [--limit <条数>] [--out <输出文件>]');
    return;
  }
  final options = _parseArgs(args);
  if (options == null) {
    exitCode = 2; // 参数错误（原因已经打在 stderr 上）
    return;
  }

  final outFile = options.outFile;
  final limit = options.limit;
  final generatedAt = DateTime.now().toUtc();

  final collected = <String, Map<String, dynamic>>{};
  final warnings = <String>[];
  var skipped = 0;

  try {
    if (options.index != null) {
      final source = options.index!;
      final text = await _readText(source);
      Object? decoded;
      try {
        decoded = jsonDecode(_stripBom(text));
      } catch (e) {
        _fail('索引不是合法 JSON：$e');
      }
      final doc = parseVideoRuleIndexDocument(decoded);
      if (doc.error != null) _fail('索引文档不可用：${doc.error}');
      warnings.addAll(doc.problems);

      final rawRules = <Object?>[...doc.rules];
      if (doc.refs.isNotEmpty) {
        final fetched = await _fetchRefRules(doc, source, limit, warnings);
        rawRules.addAll(fetched);
      }

      for (final raw in rawRules) {
        if (collected.length >= limit) break;
        if (raw is! Map) {
          skipped++;
          warnings.add('有一条不是对象，已跳过');
          continue;
        }
        final rule = _normalizeRule(raw);
        final name = rule['name'] as String;
        final baseUrl = rule['baseUrl'] as String;
        if (name.isEmpty || baseUrl.isEmpty) {
          skipped++;
          warnings.add('${name.isEmpty ? '(无 name)' : '「$name」'} 缺少 '
              '${name.isEmpty ? 'name' : 'baseUrl'}，已跳过');
          continue;
        }
        // 按 id 去重：后者覆盖前者（同一份清单里靠后的条目是更新的那份）
        collected[rule['id'] as String] = rule;
      }

      if (collected.isEmpty && warnings.isNotEmpty) {
        _fail('没有可用的规则（${warnings.length} 条问题：'
            '${warnings.take(3).join('；')}）');
      }
    }
  } on _ToolError catch (e) {
    stderr.writeln('错误：${e.message}');
    exitCode = 1;
    return;
  } catch (e) {
    stderr.writeln('错误：$e');
    exitCode = 1;
    return;
  }

  final version = _nextBundleVersion(outFile, generatedAt);
  final content = _render(
    rules: collected.values.toList(),
    source: options.index,
    version: version,
    generatedAt: generatedAt,
  );

  try {
    _writeAtomic(outFile, content);
  } catch (e) {
    stderr.writeln('错误：写不进 ${outFile.path}（$e）');
    exitCode = 1;
    return;
  }

  stdout.writeln('已写入 ${outFile.path}');
  stdout.writeln('  条数：${collected.length}'
      '${skipped > 0 ? '（跳过 $skipped 条）' : ''}'
      '，版本：$version');
  if (options.index == null) {
    stdout.writeln('  来源：（没有 --index，内置清单为空）');
  } else {
    stdout.writeln('  来源：${options.index}');
  }
  for (final warning in warnings.take(10)) {
    stdout.writeln('  提示：$warning');
  }
  if (warnings.length > 10) {
    stdout.writeln('  …另有 ${warnings.length - 10} 条提示');
  }
}

// ===========================================================================
// 命令行参数
// ===========================================================================

class _Options {
  final String? index;
  final int limit;
  final File outFile;

  const _Options({this.index, required this.limit, required this.outFile});
}

_Options? _parseArgs(List<String> args) {
  String? index;
  var limit = _kDefaultLimit;
  String? out;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    String? takeValue(String name) {
      if (arg.startsWith('$name=')) return arg.substring(name.length + 1);
      if (i + 1 >= args.length) {
        stderr.writeln('错误：$name 后面要跟一个值');
        return null;
      }
      i++;
      return args[i];
    }

    if (arg == '--index' || arg.startsWith('--index=')) {
      final value = takeValue('--index');
      if (value == null) return null;
      index = value.trim();
    } else if (arg == '--limit' || arg.startsWith('--limit=')) {
      final value = takeValue('--limit');
      if (value == null) return null;
      final parsed = int.tryParse(value.trim());
      if (parsed == null || parsed <= 0) {
        stderr.writeln('错误：--limit 要一个正整数，拿到「$value」');
        return null;
      }
      limit = parsed;
    } else if (arg == '--out' || arg.startsWith('--out=')) {
      final value = takeValue('--out');
      if (value == null) return null;
      if (value.trim().isEmpty) {
        stderr.writeln('错误：--out 不能是空路径');
        return null;
      }
      out = value.trim();
    } else {
      stderr.writeln('错误：不认识的参数「$arg」（--help 看用法）');
      return null;
    }
  }

  final defaultOut = File.fromUri(Platform.script).parent.parent.uri
      .resolve('lib/services/video_rule_bundle.dart')
      .toFilePath();
  return _Options(
    index: (index == null || index.isEmpty) ? null : index,
    limit: limit,
    outFile: File(out ?? defaultOut),
  );
}

// ===========================================================================
// 读取（网络 / 本地文件）
// ===========================================================================

Future<String> _readText(String source) async {
  if (_isHttp(source)) {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(Uri.parse(source));
      request.headers.set('User-Agent', _kUserAgent);
      request.headers.set('Accept', 'application/json,text/plain,*/*');
      final response = await request.close();
      if (response.statusCode < 200 || response.statusCode >= 400) {
        throw _ToolError('抓 $source 失败：HTTP ${response.statusCode}');
      }
      final bytes = await _collectBytes(response, source);
      return _decode(bytes);
    } on _ToolError {
      rethrow;
    } catch (e) {
      throw _ToolError('抓 $source 失败：$e');
    } finally {
      client.close(force: true);
    }
  }

  final file = _asFile(source);
  if (!file.existsSync()) throw _ToolError('文件不存在：${file.path}');
  final length = file.lengthSync();
  if (length > _kMaxFetchBytes) {
    throw _ToolError('${file.path} 有 ${_mb(length)}，超过 '
        '${_mb(_kMaxFetchBytes)} 上限');
  }
  return _decode(file.readAsBytesSync());
}

Future<List<int>> _collectBytes(HttpClientResponse response, String source) async {
  final bytes = <int>[];
  await for (final chunk in response) {
    bytes.addAll(chunk);
    if (bytes.length > _kMaxFetchBytes) {
      throw _ToolError('$source 超过 ${_mb(_kMaxFetchBytes)} 上限（已中止下载）');
    }
  }
  return bytes;
}

/// 索引里的相对地址 → 具体来源（http(s) 原样；本地按索引文件所在目录归一）。
String _resolveRef(String raw, String indexSource) {
  if (_isHttp(raw)) return raw;
  if (_isHttp(indexSource)) {
    try {
      return Uri.parse(indexSource).resolve(raw).toString();
    } catch (_) {
      return '';
    }
  }
  try {
    return _asFile(indexSource).absolute.parent.uri.resolve(raw).toFilePath();
  } catch (_) {
    return '';
  }
}

File _asFile(String source) =>
    source.startsWith('file:') ? File.fromUri(Uri.parse(source)) : File(source);

bool _isHttp(String value) =>
    value.startsWith('http://') || value.startsWith('https://');

String _stripBom(String text) =>
    text.startsWith('\uFEFF') ? text.substring(1) : text;

/// JSON 一律按 UTF-8 解（索引文件不是网页，没有 GBK 那种历史包袱）。
String _decode(List<int> bytes) {
  if (bytes.isEmpty) throw const _ToolError('内容是空的');
  final text = utf8.decode(bytes, allowMalformed: true);
  final cleaned = _stripBom(text);
  if (cleaned.trim().isEmpty) throw const _ToolError('内容是空的');
  return cleaned;
}

/// 拉「引用列表」里的单条规则文件（并发 [kVideoRuleIndexConcurrency]）。
///
/// 单条失败只记 warning，不整批失败 —— 一份索引里坏一条是常态；但如果
/// 一条都没成，[main] 会以非零退出（见那里的 `collected.isEmpty`）。
Future<List<Object?>> _fetchRefRules(
  VideoRuleIndexDocument doc,
  String indexSource,
  int limit,
  List<String> warnings,
) async {
  final targets = <VideoRuleIndexRef>[];
  for (final ref in doc.refs) {
    if (targets.length >= limit) break;
    targets.add(ref);
  }
  final results = List<List<Object?>?>.filled(targets.length, null);
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final i = next++;
      if (i >= targets.length) return;
      final ref = targets[i];
      final url = _resolveRef(ref.url, indexSource);
      if (url.isEmpty) {
        warnings.add('「${ref.name}」的地址无法解析：${ref.url}');
        results[i] = const [];
        continue;
      }
      try {
        final text = await _readText(url);
        final decoded = jsonDecode(text);
        final one = parseVideoRuleIndexDocument(decoded);
        if (one.error != null) {
          warnings.add('「${ref.name}」：${one.error}');
          results[i] = const [];
          continue;
        }
        if (one.refs.isNotEmpty) {
          // 引用套引用会让「一共几条」变得不可预期，直接判坏条目
          warnings.add('「${ref.name}」里又是 index 列表，已跳过（不支持嵌套）');
          results[i] = const [];
          continue;
        }
        warnings.addAll([for (final p in one.problems) '「${ref.name}」：$p']);
        results[i] = one.rules;
      } catch (e) {
        warnings.add('「${ref.name}」：$e');
        results[i] = const [];
      }
    }
  }

  final workers = <Future<void>>[];
  final concurrency = targets.length < kVideoRuleIndexConcurrency
      ? targets.length
      : kVideoRuleIndexConcurrency;
  for (var i = 0; i < concurrency; i++) {
    workers.add(worker());
  }
  await Future.wait(workers);
  return [for (final item in results) ...?item];
}

// ===========================================================================
// 规范化（与 models/video_rule.dart 同口径 —— 改那边时同步这里）
// ===========================================================================

final RegExp _kZeroWidth = RegExp('[\u200B\uFEFF]');
final RegExp _kWhitespaceRun = RegExp(r'\s+');
final RegExp _kTrailingAccessSuffix =
    RegExp(r'\|\s*(text|html|attr:[A-Za-z_][\w\-]*)\s*$');

Map<String, dynamic> _normalizeRule(Map<dynamic, dynamic> raw) {
  final name = _cleanLine(raw['name']);
  final baseUrl = _cleanUrl(raw['baseUrl']);
  final explicitId = _cleanLine(raw['id']);
  final timeoutRaw = _asInt(raw['timeoutMs'], 0);
  final play = _asMap(raw['play']);
  final search = _asMap(raw['search']);
  final chapters = _asMap(raw['chapters']);
  final headers = _asMap(raw['headers']);

  return <String, dynamic>{
    'schema': _asInt(raw['schema'], 1) <= 0 ? 1 : _asInt(raw['schema'], 1),
    'id': explicitId.isEmpty ? _ruleIdFor(name) : explicitId,
    'name': name,
    'enabled': _asBool(raw['enabled'], true),
    'version': _cleanVersion(raw['version']),
    'baseUrl': baseUrl,
    'search': <String, dynamic>{
      'url': _cleanUrl(search['url']),
      'method': _cleanMethod(search['method']),
      'list': _normalizeSelector(search['list']),
      'name': _normalizeSelector(search['name']),
      'href': _normalizeSelector(search['href']),
    },
    'chapters': <String, dynamic>{
      'roads': _normalizeSelector(chapters['roads']),
      'episodes': _normalizeSelector(chapters['episodes']),
      'nameFromText': _asBool(chapters['nameFromText'], true),
    },
    'play': <String, dynamic>{
      'pageUrlFrom': _cleanToken(play['pageUrlFrom'], 'episode'),
      'timeoutMs': timeoutRaw <= 0
          ? 15000
          : (timeoutRaw < 1000 ? 1000 : (timeoutRaw > 60000 ? 60000 : timeoutRaw)),
      'prefer': _normalizePrefer(play['prefer'] ?? raw['prefer']),
    },
    'headers': <String, dynamic>{
      'userAgent': _cleanUrl(headers['userAgent']),
      'referer': _cleanUrl(headers['referer']),
    },
  };
}

/// 与 `videoRuleIdFor` **同一算法**：清洗后的 name 小写 → 32 位 FNV-1a。
String _ruleIdFor(String name) {
  final lower = _cleanLine(name).toLowerCase();
  var hash = 0x811c9dc5;
  for (final unit in lower.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return 'rule_${hash.toRadixString(16).padLeft(8, '0')}';
}

String _cleanLine(Object? value) {
  final raw = _asString(value);
  if (raw.isEmpty) return raw;
  return raw.replaceAll(_kZeroWidth, '').replaceAll(_kWhitespaceRun, ' ').trim();
}

String _cleanUrl(Object? value) {
  final raw = _asString(value);
  if (raw.isEmpty) return raw;
  return raw.replaceAll(_kZeroWidth, '').trim();
}

String _cleanVersion(Object? value) => _cleanLine(value);

String _cleanMethod(Object? value) {
  final method = _asString(value).trim().toUpperCase();
  return (method == 'GET' || method == 'POST') ? method : 'GET';
}

String _cleanToken(Object? value, String fallback) {
  final text = _asString(value).trim().toLowerCase();
  return text.isEmpty ? fallback : text;
}

String _normalizeSelector(Object? value) {
  final trimmed = _cleanUrl(value);
  if (trimmed.isEmpty) return '';
  final match = _kTrailingAccessSuffix.firstMatch(trimmed);
  if (match == null) return trimmed;
  final head = trimmed.substring(0, match.start).trimRight();
  if (head.isEmpty) return trimmed;
  return '$head@${match.group(1)}';
}

List<String> _normalizePrefer(Object? value) {
  const canonical = {
    'hls': 'hls',
    'mp4': 'mp4',
    'progressive': 'progressive',
    'hlslocal': 'hlsLocal',
  };
  final seen = <String>{};
  final out = <String>[];
  if (value is List) {
    for (final item in value) {
      if (item == null) continue;
      final norm = canonical[item.toString().trim().toLowerCase()];
      if (norm == null) continue;
      if (seen.add(norm)) out.add(norm);
    }
  }
  return out.isEmpty ? <String>['hls', 'mp4'] : out;
}

String _asString(Object? value) => value == null ? '' : value.toString();

int _asInt(Object? value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

bool _asBool(Object? value, bool fallback) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final text = value.trim().toLowerCase();
    if (text == 'true' || text == '1' || text == 'yes') return true;
    if (text == 'false' || text == '0' || text == 'no') return false;
  }
  return fallback;
}

Map<dynamic, dynamic> _asMap(Object? value) => value is Map ? value : const {};

// ===========================================================================
// 输出
// ===========================================================================

/// 生成版本号：`yyyyMMddHHmm`，且**保证比文件里现存的更大**。
///
/// 同一分钟连跑两次时时间戳会相同，而「版本没变大」会让 App 跳过灌入
/// （`video_rules:bundle_version` 的判据是 `>=`），所以这里取「时间戳」与
/// 「旧值 + 1」的较大者。
int _nextBundleVersion(File outFile, DateTime nowUtc) {
  String two(int value) => value.toString().padLeft(2, '0');
  final local = nowUtc.toLocal();
  final stamp = int.parse('${local.year}${two(local.month)}${two(local.day)}'
      '${two(local.hour)}${two(local.minute)}');

  var previous = 0;
  try {
    if (outFile.existsSync()) {
      final match = RegExp(r'kBundledVideoRuleVersion\s*=\s*(\d+)')
          .firstMatch(outFile.readAsStringSync());
      if (match != null) {
        previous = int.tryParse(match.group(1)!) ?? 0;
      }
    }
  } catch (_) {
    previous = 0;
  }
  return stamp > previous ? stamp : previous + 1;
}

String _render({
  required List<Map<String, dynamic>> rules,
  required String? source,
  required int version,
  required DateTime generatedAt,
}) {
  final header = StringBuffer()
    ..writeln('// 由 app/tools/build_video_rules.dart 生成，勿手改。')
    ..writeln('// 来源：${source ?? '（没有 --index，内置清单为空）'}'
        '；生成时间：${generatedAt.toIso8601String()}；条数：${rules.length}')
    ..writeln('//')
    ..writeln('// 重新生成：dart run app/tools/build_video_rules.dart '
        '--index <索引地址> [--limit 200]')
    ..writeln('// 清空内置清单：dart run app/tools/build_video_rules.dart')
    ..writeln('//')
    ..writeln('// 为什么是 Dart 常量而不是 assets：`app/pubspec.yaml` 由发布脚本')
    ..writeln('// 维护（不能手改），所以走与 `utils/gbk_table.dart` 相同的做法 ——')
    ..writeln('// 生成源码随包编译，运行时零 IO。')
    ..writeln('library;')
    ..writeln()
    ..writeln('/// 内置规则包版本（`yyyyMMddHHmm`，每次生成都更大）。')
    ..writeln('///')
    ..writeln('/// `video_rules:bundle_version` 记着上次灌入的版本；相等即跳过，')
    ..writeln('/// 所以「重新生成但内容没变」也会触发一次（幂等的）合并。')
    ..writeln('const int kBundledVideoRuleVersion = $version;')
    ..writeln()
    ..writeln('/// 随包内置的规则（首次 / 升级时由 `video_rule_bundle_loader.dart`')
    ..writeln('/// 合并进本机，不覆盖用户手动停用的状态）。')
    ..writeln('const List<Map<String, dynamic>> kBundledVideoRules = '
        '${_listLiteral(rules)};');

  return header.toString();
}

String _listLiteral(List<Map<String, dynamic>> rules) {
  if (rules.isEmpty) return '[]';
  final parts = <String>[];
  for (final rule in rules) {
    // JSON 对象字面量在 Dart 里是合法的 Map 字面量（键必须是字符串，正好）；
    // 只额外转义 `$`（Dart 的插值符，jsonEncode 不会替我们转义）。
    final body = const JsonEncoder.withIndent('  ')
        .convert(rule)
        .replaceAll(r'$', r'\$')
        .split('\n')
        .map((line) => '  $line')
        .join('\n');
    parts.add('$body,');
  }
  return '[\n${parts.join('\n')}\n]';
}

/// 先写 `.tmp` 再 rename：中途失败不会把已有文件截断成半个 Dart 源文件。
void _writeAtomic(File target, String content) {
  final directory = target.parent;
  if (!directory.existsSync()) directory.createSync(recursive: true);
  final temp = File('${target.path}.tmp');
  temp.writeAsStringSync(content, flush: true);
  try {
    temp.renameSync(target.path);
  } catch (_) {
    // 个别平台 rename 不覆盖已存在文件：删了再来一次（此时临时文件已经写好，
    // 最坏情况也只是「旧文件没了、新文件在」，不会留下半截源码）
    if (target.existsSync()) target.deleteSync();
    temp.renameSync(target.path);
  }
}

// ===========================================================================
// 小工具
// ===========================================================================

class _ToolError implements Exception {
  final String message;
  const _ToolError(this.message);

  @override
  String toString() => message;
}

Never _fail(String message) => throw _ToolError(message);

String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
