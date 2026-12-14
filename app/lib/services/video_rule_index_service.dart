/// 远程视频规则索引（O1）：用户填一个索引地址，App 拉下来并按 id 合并。
///
/// ## 它做什么
/// - 拉索引文档（Dio 按字节抓 → `decodeTextBytes` 解码 → **同一套形态识别**
///   纯函数 `video_rule_index_core.dart`，与生成工具共用，避免两边口径分叉）；
/// - 引用列表（`{"index":[…]}`）时逐条拉规则文件（并发 4、单文件 ≤2MB）；
/// - 按 id 合并进本机：不存在 → 新增；`version` 更高 → 替换字段但**保留本地
///   `enabled`**；版本不更高 → 不动（合并语义在 `video_rule_merge.dart`）；
/// - 成功后把索引地址与「时间 + 摘要」记进 prefs。
/// - **O2**：[VideoRuleIndexService.autoUpdateIfDue] 供启动路径调用：每日最多
///   一次、没填地址就完全不联网、失败静默（不弹窗）。
/// - **O2**：[VideoRuleIndexService.seedDefaultIndexUrlIfNeeded] 首次启动把
///   [kDefaultVideoRuleIndexUrl]（与 Kazumi 同一个仓库）填进
///   `video_rules:index_url`，并置 `video_rules:index_seeded`。用户清空地址后
///   **不会**再被填回来。
///
/// ## 为什么不在内置包里放具体规则
/// 内置包（`video_rule_bundle.dart`）只放**生成时**的那一份快照；站点会改版，
/// 追新版靠启动时的自动同步（默认仓库就是 Kazumi 的规则仓库）。两条路共用
/// 同一套合并语义，所以「内置 + 远程」不会互相打架。
///
/// ## 硬约定
/// **永不抛**：一个坏引用文件 / 一次超时只落进 `errors`，不影响其它条目。
/// 只有「索引本身拉不到 / 不是合法 JSON / 一条规则都没写进去」才算失败。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_rule.dart';
import '../utils/text_decoding.dart';
import 'video_rule_index_core.dart';
import 'video_rule_merge.dart';
import 'video_rule_store.dart';

/// 用户填的索引地址。
const String kVideoRuleIndexUrlKey = 'video_rules:index_url';

/// 「默认索引地址已经播种过」的标记（O2）。
///
/// 有它之后，用户**清空**地址不会被下次启动又填回默认值 —— 否则「我不想用
/// 内置仓库」这个选择永远存不下来。
const String kVideoRuleIndexSeededKey = 'video_rules:index_seeded';

/// 内置默认规则仓库（O2）：与 Kazumi 用的是同一个仓库。
///
/// Kazumi 的规则仓库根是 `https://raw.githubusercontent.com/Predidit/KazumiRules/main/`，
/// 索引文件是根目录下的 `index.json`，单条规则是 `<name>.json`
/// （见 Kazumi `lib/request/config/rules_repository_config.dart` 的
/// `catalogUri` / `ruleUri`，以及 `api_endpoints.dart` 的 `pluginShop`）。
/// 这份索引是**目录形态**（只有 name / version），正文由
/// `video_rule_index_core.dart` 的目录形态识别拼成 `<name>.json`。
const String kDefaultVideoRuleIndexUrl =
    'https://raw.githubusercontent.com/Predidit/KazumiRules/main/index.json';

/// 上次同步的时间 + 摘要（JSON：`{"at": ISO, "summary": "…"}`）。
const String kVideoRuleIndexLastSyncKey = 'video_rules:index_last_sync';

/// 连接 / 等响应头 / 两包之间的超时（与书源索引下载同口径）。
const Duration kVideoRuleIndexTimeout = Duration(seconds: 15);

/// 启动时自动检查规则索引的节流间隔（O2：每天最多一次）。
const Duration kVideoRuleIndexAutoSyncInterval = Duration(hours: 24);

/// 上次同步时间 → 这次该不该自动联网（纯函数，单测直接钉边界）。
///
/// - 没有记录 / 记录不是 ISO 时间 → **该同步**（首次填地址、或旧数据坏了）；
/// - 距上次不足 [interval] → 不该；
/// - 记录时间在未来（用户改过系统时间）→ 当成过期：否则时钟跳一下就
///   可能一直「不足 24 小时」，自动更新永远不再发生。
bool isVideoRuleIndexSyncDue({
  required String? lastSyncAt,
  required DateTime now,
  Duration interval = kVideoRuleIndexAutoSyncInterval,
}) {
  final raw = (lastSyncAt ?? '').trim();
  if (raw.isEmpty) return true;
  final at = DateTime.tryParse(raw);
  if (at == null) return true;
  final elapsed = now.difference(at.toLocal());
  if (elapsed.isNegative) return true;
  return elapsed >= interval;
}

/// 抓索引用的 UA（与 App 其它索引下载一致）。
const String kVideoRuleIndexUA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';

/// 一次索引更新的结果。
class VideoRuleIndexResult {
  /// 新增条数。
  final int added;

  /// 因版本更高而替换的条数。
  final int updated;

  /// 跳过条数（版本不更高 / 坏条目 / 超上限）。
  final int skipped;

  /// 失败条目及原因（每个引用文件一条人话；索引本身失败时只有一条）。
  final List<String> errors;

  /// 更新后本机总条数（读存储失败时为 null）。
  final int? total;

  /// 整次更新失败的原因（非空时 [added] / [updated] 都是 0）。
  final String? fatalError;

  const VideoRuleIndexResult({
    this.added = 0,
    this.updated = 0,
    this.skipped = 0,
    this.errors = const [],
    this.total,
    this.fatalError,
  });

  bool get ok => fatalError == null;

  /// UI 的结果文案：「新增 X / 更新 Y / 跳过 Z / 失败 N（原因）」。
  String get summary {
    if (fatalError != null) return '更新失败：$fatalError';
    final buffer = StringBuffer('新增 $added / 更新 $updated / '
        '跳过 $skipped / 失败 ${errors.length}');
    if (errors.isNotEmpty) buffer.write('（${errors.first}）');
    return buffer.toString();
  }

  @override
  String toString() => 'VideoRuleIndexResult($summary)';
}

/// 远程索引服务。
class VideoRuleIndexService {
  final Dio _dio;

  /// 单个文件的大小上限（测试可传小值）。
  final int maxBytes;

  /// 超时（测试可缩短）。
  final Duration timeout;

  VideoRuleIndexService({
    Dio? dio,
    this.maxBytes = kVideoRuleIndexMaxBytes,
    this.timeout = kVideoRuleIndexTimeout,
  }) : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: kVideoRuleIndexTimeout,
              receiveTimeout: kVideoRuleIndexTimeout,
              followRedirects: true,
              maxRedirects: 5,
            ));

  // ==================== 主流程 ====================

  /// 拉 [url] 并合并进本机（**永不抛**）。
  ///
  /// [mirrorPrefix] 只用于**索引与规则文件**的下载地址改写（公共加速前缀 /
  /// `<url>` 模板）；规则本身请求的站点不受影响。空串 = 直连。
  Future<VideoRuleIndexResult> fetchIndex({
    required String url,
    String mirrorPrefix = '',
    int maxRules = VideoRuleStore.maxRules,
    VideoRuleStore? store,
  }) async {
    final target = url.trim();
    if (target.isEmpty) {
      return const VideoRuleIndexResult(fatalError: '索引地址是空的');
    }
    final uri = Uri.tryParse(target);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      return const VideoRuleIndexResult(fatalError: '不是有效的 http(s) 地址');
    }

    final errors = <String>[];
    final rawRules = <Object?>[];

    try {
      final text = await _fetchText(
        applyVideoRuleIndexMirror(target, mirrorPrefix),
      );
      final doc = _decodeDocument(text);
      if (doc == null) {
        return VideoRuleIndexResult(
          fatalError: '索引不是合法 JSON 或没有 rules / index 列表',
        );
      }
      if (doc.error != null) {
        return VideoRuleIndexResult(fatalError: doc.error);
      }
      rawRules.addAll(doc.rules);
      for (final problem in doc.problems) {
        errors.add('索引：$problem');
      }

      if (doc.refs.isNotEmpty) {
        final fetched = await _fetchRefs(
          refs: doc.refs,
          indexUrl: target,
          mirrorPrefix: mirrorPrefix,
          limit: maxRules,
          errors: errors,
        );
        rawRules.addAll(fetched);
      }
    } catch (e) {
      return VideoRuleIndexResult(fatalError: _describe(e));
    }

    if (rawRules.isEmpty) {
      return VideoRuleIndexResult(
        errors: errors,
        fatalError: errors.isEmpty ? '索引里没有规则' : '索引里没有可用的规则',
      );
    }

    final batch = parseVideoRuleEntries(rawRules);
    final storeTarget = store ?? VideoRuleStore.instance;
    List<VideoRule> local;
    try {
      local = await storeTarget.getAll();
    } catch (_) {
      local = const [];
    }

    try {
      final plan = mergeVideoRuleBundle(
        local: local,
        incoming: batch.rules,
        maxRules: maxRules,
      );
      if (plan.changed) {
        final ok = await storeTarget.upsertAll(plan.rules);
        if (!ok) {
          return VideoRuleIndexResult(
            errors: errors,
            total: local.length,
            fatalError: '规则写入失败（本机已有 ${local.length} 条，上限 $maxRules 条）',
          );
        }
      }
      final result = VideoRuleIndexResult(
        added: plan.added,
        updated: plan.updated,
        skipped: plan.unchanged + batch.badEntries + plan.truncated,
        errors: errors,
        total: plan.rules.length,
      );
      await _rememberSync(target, result.summary);
      return result;
    } catch (e) {
      return VideoRuleIndexResult(errors: errors, fatalError: _describe(e));
    }
  }

  /// 启动时的静默检查（O2）：**每天最多一次**，地址为空就完全不动。
  ///
  /// - 地址为空（用户清空 / 老版本升级后还没播种）→ 不联网、不提示；
  ///   首次启动的默认地址由 [seedDefaultIndexUrlIfNeeded] 负责填；
  /// - `video_rules:index_last_sync` 距今不足 24 小时 → 直接返回；
  /// - 过期 → 调 [fetchIndex]（合并语义与手动更新完全一致，**保留本地
  ///   `enabled`**）；成功才会写 `index_last_sync`，失败不写（下次启动再试）；
  /// - **永不抛**：启动路径上弹窗 / 异常都会打断用户，这里只留一行日志。
  Future<void> autoUpdateIfDue() async {
    try {
      final url = await loadSavedUrl();
      if (url.isEmpty) return; // 没填过地址：不联网、不提示
      final last = await loadLastSync();
      if (!isVideoRuleIndexSyncDue(
        lastSyncAt: last?.at,
        now: DateTime.now(),
      )) {
        return;
      }
      final result = await fetchIndex(url: url);
      debugPrint('[video_rule_index] 启动自动同步：${result.summary}');
    } catch (e) {
      // 读 prefs / 拉取任何一环出岔子都不影响启动（规则页仍可手动更新）
      debugPrint('[video_rule_index] 启动自动同步失败（静默）：$e');
    }
  }

  // ==================== prefs ====================

  /// 首次启动把默认索引地址填进去（O2）；**只填一次**。
  ///
  /// 判据：`video_rules:index_seeded` 为真 → 什么都不做（用户可能已经清空
  /// 地址，清空是有效选择）；否则把地址为空的那一格填成
  /// [kDefaultVideoRuleIndexUrl]，并**无论填没填**都置 seeded 标记 —— 用户
  /// 自己填过地址时也不该被默认值覆盖。
  ///
  /// 返回这次**是否真的写入了默认值**（单测用；平时调用方不看返回值）。
  /// **永不抛**。
  Future<bool> seedDefaultIndexUrlIfNeeded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(kVideoRuleIndexSeededKey) ?? false) return false;
      final current = (prefs.getString(kVideoRuleIndexUrlKey) ?? '').trim();
      final seeded = current.isEmpty;
      if (seeded) {
        await prefs.setString(kVideoRuleIndexUrlKey, kDefaultVideoRuleIndexUrl);
      }
      await prefs.setBool(kVideoRuleIndexSeededKey, true);
      return seeded;
    } catch (_) {
      return false;
    }
  }

  /// 上次填的索引地址（读不到返回空串）。
  Future<String> loadSavedUrl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getString(kVideoRuleIndexUrlKey) ?? '').trim();
    } catch (_) {
      return '';
    }
  }

  /// 上次同步记录（时间 + 摘要）；没有 / 读不到返回 null。
  Future<({String at, String summary})?> loadLastSync() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kVideoRuleIndexLastSyncKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final at = decoded['at']?.toString() ?? '';
      final summary = decoded['summary']?.toString() ?? '';
      if (at.isEmpty && summary.isEmpty) return null;
      return (at: at, summary: summary);
    } catch (_) {
      return null;
    }
  }

  Future<void> _rememberSync(String url, String summary) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kVideoRuleIndexUrlKey, url);
      await prefs.setString(
        kVideoRuleIndexLastSyncKey,
        jsonEncode({
          'at': DateTime.now().toIso8601String(),
          'summary': summary,
        }),
      );
    } catch (_) {
      // 记不下来不影响这次更新的结论（下次再填一次地址就行）
    }
  }

  // ==================== 内部 ====================

  /// 拉引用列表里的规则文件（并发 [kVideoRuleIndexConcurrency]）。
  Future<List<Object?>> _fetchRefs({
    required List<VideoRuleIndexRef> refs,
    required String indexUrl,
    required String mirrorPrefix,
    required int limit,
    required List<String> errors,
  }) async {
    final targets = <({String name, String url})>[];
    for (final ref in refs) {
      if (targets.length >= limit) break;
      final resolved = resolveVideoRuleIndexRef(ref.url, indexUrl);
      if (resolved.isEmpty) {
        errors.add('「${ref.name}」不是有效的地址：${ref.url}');
        continue;
      }
      targets.add((name: ref.name, url: resolved));
    }
    if (targets.isEmpty) return const [];

    final results = List<List<Object?>?>.filled(targets.length, null);
    var next = 0;

    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= targets.length) return;
        final one = targets[i];
        try {
          final text = await _fetchText(
            applyVideoRuleIndexMirror(one.url, mirrorPrefix),
          );
          final doc = _decodeDocument(text);
          if (doc == null) {
            errors.add('「${one.name}」不是合法 JSON');
            results[i] = const [];
            continue;
          }
          if (doc.error != null) {
            errors.add('「${one.name}」：${doc.error}');
            results[i] = const [];
            continue;
          }
          if (doc.refs.isNotEmpty) {
            errors.add('「${one.name}」里又是 index 列表（不支持嵌套），已跳过');
            results[i] = const [];
            continue;
          }
          for (final problem in doc.problems) {
            errors.add('「${one.name}」：$problem');
          }
          results[i] = doc.rules;
        } catch (e) {
          errors.add('「${one.name}」：${_describe(e)}');
          results[i] = const [];
        }
      }
    }

    final concurrency = targets.length < kVideoRuleIndexConcurrency
        ? targets.length
        : kVideoRuleIndexConcurrency;
    final workers = <Future<void>>[];
    for (var i = 0; i < concurrency; i++) {
      workers.add(worker());
    }
    await Future.wait(workers);
    return [for (final item in results) ...?item];
  }

  /// 文本 → 索引文档；坏 JSON 返回 null（调用方给一句人话）。
  VideoRuleIndexDocument? _decodeDocument(String text) {
    var body = text;
    if (body.startsWith('\uFEFF')) body = body.substring(1);
    if (body.trim().isEmpty) return null;
    try {
      return parseVideoRuleIndexDocument(jsonDecode(body));
    } catch (_) {
      return null;
    }
  }

  /// 按字节抓再自己解码（中文站 / 自建索引常声明错编码）。
  ///
  /// 用 `ResponseType.stream` 是为了**先看 Content-Length 再读**：索引写错成
  /// 指向一个几十 MB 的包时不至于先把整包读进内存。
  Future<String> _fetchText(String url) async {
    final response = await _dio.get<ResponseBody>(
      url,
      options: Options(
        responseType: ResponseType.stream,
        validateStatus: (status) => status != null && status >= 200 && status < 400,
        headers: {
          'User-Agent': kVideoRuleIndexUA,
          'Accept': 'application/json,text/plain,*/*',
        },
      ),
    );
    final body = response.data;
    if (body == null) throw const _IndexFetchError('服务器没有返回内容');

    final declared = int.tryParse(
      response.headers.value(Headers.contentLengthHeader) ?? '',
    );
    if (declared != null && declared > maxBytes) {
      await _discard(body.stream);
      throw _IndexFetchError('文件 ${_mb(declared)} 超过 ${_mb(maxBytes)} 上限');
    }

    final builder = BytesBuilder(copy: false);
    var received = 0;
    try {
      await for (final chunk in body.stream.timeout(timeout)) {
        received += chunk.length;
        if (received > maxBytes) {
          builder.clear();
          throw _IndexFetchError(
            '内容超过 ${_mb(maxBytes)} 上限（读到 ${_mb(received)} 仍未结束）',
          );
        }
        builder.add(chunk);
      }
    } on TimeoutException {
      throw _IndexFetchError('下载超时');
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) throw const _IndexFetchError('内容是空的');
    final charset = _charsetOf(response.headers.value('content-type'));
    final decoded = decodeTextBytes(bytes, charsetHint: charset);
    if (decoded.text.trim().isEmpty) {
      throw const _IndexFetchError('内容是空的');
    }
    return decoded.text;
  }

  Future<void> _discard(Stream<List<int>> stream) async {
    try {
      await stream.listen(null).cancel();
    } catch (_) {
      // 取消失败（连接已经断了）不影响结论
    }
  }
}

/// 抓取失败（内部用；对外一律折成一行错误文案）。
class _IndexFetchError implements Exception {
  final String message;
  const _IndexFetchError(this.message);

  @override
  String toString() => message;
}

String? _charsetOf(String? contentType) {
  if (contentType == null) return null;
  final match =
      RegExp(r'charset=([\w-]+)', caseSensitive: false).firstMatch(contentType);
  return match?.group(1);
}

/// 异常 → 一句人话（错误列表里不该出现 `DioException [unknown]` 这种）。
String _describe(Object error) {
  if (error is _IndexFetchError) return error.message;
  if (error is DioException) {
    final code = error.response?.statusCode;
    if (code != null) return '服务器返回 HTTP $code';
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return '下载超时';
      case DioExceptionType.badCertificate:
        return '证书校验失败';
      case DioExceptionType.connectionError:
        return '连不上服务器';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.badResponse:
        return '服务器响应异常';
      case DioExceptionType.unknown:
        return '网络错误（${error.message ?? error.error ?? '未知'}）';
    }
  }
  return '$error';
}

String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
