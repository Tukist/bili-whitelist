/// 规则源的「播放页 → 媒体流」解析（N1）。
///
/// 对应原生 `RuleStreamSnifferPlugin.kt`（MethodChannel
/// `bili_whitelist/rule_stream`）：打开播放页 → 无头 WebView 抓 `.m3u8` /
/// `.mp4` 请求 → 回 `{url, kind, contentType?}`。本文件只做**通道封装 +
/// 错误归类**，不碰 WebView（原生才是嗅探实现）。
///
/// ## 约定（与 `bili_cache_service.dart` 同一套）
/// - **永不抛到 UI**：[resolve] 的失败一律折成 [RuleStream.error]
///   （`timeout` / `cancelled` / `notFound` / `network`），调用方看
///   [RuleStream.ok] 就知道成败；
/// - 原生错误码 → 归类只在本文件 [ruleStreamErrorCode] 映射一处；
/// - 原生没在约定时间内回调（WebView 卡死 / 进程被杀）时，Dart 侧
///   `.timeout(...)` 兜底成 `timeout`，不让调用方永远 await。
///
/// ## 纯函数（可单测，不碰通道）
/// [parseRuleStreamResponse] 是「原生返回 map → RuleStream」的唯一实现；
/// [parseRuleStreamCandidates] / [selectRuleStreamCandidate] 负责候选解析
/// （url 去重）与按 `play.prefer` 选流（Y 批）；[ruleStreamErrorCode] 是错误码
/// 映射的唯一实现；[guessRuleStreamKind] / [resolveRuleStreamKind] 在原生没给
/// kind 时按 URL 扩展名兜底。
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../models/video_rule.dart';

/// 通道名（与 `RuleStreamSnifferPlugin.kt` 的 `CHANNEL` 一致）。
const String kRuleStreamChannelName = 'bili_whitelist/rule_stream';

/// 嗅探结果。
///
/// 成功时 [url] 非空、[error] 为 null；失败时 [error] 是四个分类之一，
/// [url] 为空。**不要**把失败当异常抛来抛去：N2 的界面要按分类给不同文案
/// （超时可以重试、取消是用户自己退出、notFound 说明这个源抓不到流）。
class RuleStream {
  /// 可以直接交给 ExoPlayer 的地址。
  final String url;

  /// 流类型：`hls` / `progressive` / `hlsLocal`（失败时为空串）。
  final String kind;

  /// 播放这次流要带的请求头（规则里的 UA / Referer；空则不传）。
  final Map<String, String> headers;

  /// 失败分类：`timeout` / `cancelled` / `notFound` / `network`；成功为 null。
  final String? error;

  const RuleStream({
    this.url = '',
    this.kind = '',
    this.headers = const {},
    this.error,
  });

  /// 失败结果（[code] 取四个分类之一）。
  factory RuleStream.failure(String code) => RuleStream(error: code);

  /// 成功且拿到了可播放地址。
  bool get ok => error == null && url.isNotEmpty;

  /// 是不是 HLS（原生 `hls` / 本地 `hlsLocal`）——播放时 `format: 'hls'`。
  bool get isHls => kind == 'hls' || kind == 'hlsLocal';

  @override
  String toString() => ok
      ? 'RuleStream($kind, $url)'
      : 'RuleStream.failure($error)';
}

/// 原生错误码 → 四个分类。
///
/// | 原生 | 分类 | 含义 |
/// |---|---|---|
/// | `TIMEOUT` | `timeout` | 超时内没发现媒体地址（可以重试 / 换线路） |
/// | `CANCELLED` | `cancelled` | 用户退出 / 新请求顶掉旧请求（不是错误） |
/// | `NOT_FOUND` / `BAD_URL` | `notFound` | 页面打开了但没有可播的流 / 地址非法 |
/// | `NETWORK` / 其它 | `network` | 页面打不开（域名、HTTP 4xx/5xx、插件缺失） |
String ruleStreamErrorCode(String? platformCode) {
  switch ((platformCode ?? '').trim().toUpperCase()) {
    case 'TIMEOUT':
      return 'timeout';
    case 'CANCELLED':
      return 'cancelled';
    case 'NOT_FOUND':
    case 'BAD_URL':
      return 'notFound';
    case 'NETWORK':
      return 'network';
    default:
      return 'network';
  }
}

/// 原生没给 `kind`（或给了不认识的值）时，按地址扩展名兜底。
///
/// 返回 `''` 表示认不出来（调用方会落到 `progressive`）。判定与原生
/// `sniffKindFor` 同一口径：去 query / fragment 看扩展名。
String guessRuleStreamKind(String url) {
  final lower = url.trim().toLowerCase();
  if (lower.isEmpty) return '';
  final path = lower.split('#').first.split('?').first;
  final local = lower.startsWith('file:') || lower.startsWith('content:');
  if (path.endsWith('.m3u8')) return local ? 'hlsLocal' : 'hls';
  if (path.endsWith('.mp4') || path.endsWith('.m4v') || path.endsWith('.flv')) {
    return 'progressive';
  }
  return '';
}

/// 嗅探命中的一条候选流（原生 `candidates` 里的一项）。
class RuleStreamCandidate {
  final String url;

  /// `hls` / `progressive` / `hlsLocal`（已归一：不认识的原生值按 URL 兜底）。
  final String kind;

  const RuleStreamCandidate({required this.url, required this.kind});

  @override
  String toString() => 'RuleStreamCandidate($kind, $url)';
}

/// 单个候选的 kind 归一：原生认识的直接用，否则按 URL 兜底，再不行当
/// `progressive`（交给 ExoPlayer 的单文件解析器，比猜 HLS 更可能直接播）。
String resolveRuleStreamKind(String url, Object? nativeKind) {
  var kind = '';
  if (nativeKind is String) {
    final k = nativeKind.trim();
    if (k == 'hls' || k == 'progressive' || k == 'hlsLocal') kind = k;
  }
  if (kind.isEmpty) kind = guessRuleStreamKind(url);
  if (kind.isEmpty) kind = 'progressive';
  return kind;
}

/// 原生 `sniff` 的返回 map → 候选列表（按 url 去重保序）。
///
/// 两种格式都认：
/// - 新格式 `{candidates: [{url, kind}], url, kind?}`：取 `candidates`；
/// - 旧格式 `{url, kind?}`（无 `candidates`）：把顶层 `url/kind` 当唯一候选。
///
/// 顶层 `url` 即使在新格式里也补进候选（按 url 去重，已在候选里的不重复）；
/// 空串 / 非 Map 项跳过。没有可用候选返回空列表。
List<RuleStreamCandidate> parseRuleStreamCandidates(Object? raw) {
  if (raw is! Map) return const [];
  final out = <RuleStreamCandidate>[];
  final seen = <String>{};
  void add(Object? rawUrl, Object? rawKind) {
    if (rawUrl is! String) return;
    final url = rawUrl.trim();
    if (url.isEmpty) return;
    if (!seen.add(url)) return;
    out.add(RuleStreamCandidate(url: url, kind: resolveRuleStreamKind(url, rawKind)));
  }

  final rawCandidates = raw['candidates'];
  if (rawCandidates is List) {
    for (final item in rawCandidates) {
      if (item is! Map) continue;
      add(item['url'], item['kind']);
    }
  }
  add(raw['url'], raw['kind']);
  return out;
}

/// 纯函数：按 `play.prefer` 顺序从候选里挑一条。
///
/// 匹配口径：
/// - `hls` → 候选 `kind == 'hls'`；
/// - `mp4` / `progressive` → 候选 `kind == 'progressive'`；
/// - `hlsLocal`（或 `hlslocal`）→ 候选 `kind == 'hlsLocal'`；
/// - prefer 为空 / 一项都匹配不上 → 第一条候选；候选为空 → null。
///
/// 大小写不敏感（`normalizeVideoRule` 已经把 prefer 归一，这里再兜一层）。
RuleStreamCandidate? selectRuleStreamCandidate(
  List<RuleStreamCandidate> candidates,
  List<String> prefer,
) {
  if (candidates.isEmpty) return null;
  for (final raw in prefer) {
    final token = raw.trim().toLowerCase();
    String? wanted;
    if (token == 'hls') {
      wanted = 'hls';
    } else if (token == 'mp4' || token == 'progressive') {
      wanted = 'progressive';
    } else if (token == 'hlslocal') {
      wanted = 'hlsLocal';
    }
    if (wanted == null) continue;
    for (final candidate in candidates) {
      if (candidate.kind == wanted) return candidate;
    }
  }
  return candidates.first;
}

/// 原生 `sniff` 的返回 map → [RuleStream]（按 [prefer] 选流）。
///
/// 返回不是 Map / 没有任何可用候选 → `notFound`（页面打开了但没抓到流，与
/// 「站点打不开」是两回事）。候选先按 url 去重，再按 [prefer] 顺序挑；
/// [prefer] 为空 / 都不匹配时取第一条候选。`kind` 不认识时按 URL 兜底。
RuleStream parseRuleStreamResponse(
  Object? raw, {
  Map<String, String> headers = const {},
  List<String> prefer = const [],
}) {
  final candidates = parseRuleStreamCandidates(raw);
  if (candidates.isEmpty) return RuleStream.failure('notFound');
  final picked = selectRuleStreamCandidate(candidates, prefer)!;
  return RuleStream(url: picked.url, kind: picked.kind, headers: headers);
}

/// 规则里的 UA / Referer → 原生请求头表（空值不传，键名 `userAgent` / `referer`）。
Map<String, String> ruleStreamHeaders(VideoRule rule) =>
    rule.headers.toRequestHeaders();

/// 规则源取流器：调原生嗅探并把失败归类，**永不抛**。
class RuleStreamResolver {
  /// [channel] 可注入（单测用假通道）；默认就是真通道。
  RuleStreamResolver({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(kRuleStreamChannelName);

  final MethodChannel _channel;

  /// 打开 [episodeUrl] 嗅探媒体地址。
  ///
  /// [timeoutMs] 会 clamp 到 1000–60000（与原生一致）；Dart 侧再额外多等
  /// 2 秒作为「原生没回调」的兜底，避免 WebView 卡死时调用方永远 await。
  ///
  /// 规则的 `play.prefer` 原样传给原生（原生收集多个候选后回调），回来后再由
  /// [parseRuleStreamResponse] 按同一份 prefer 选流（Y 批）。
  Future<RuleStream> resolve({
    required VideoRule rule,
    required String episodeUrl,
    required int timeoutMs,
  }) async {
    final target = episodeUrl.trim();
    if (target.isEmpty) return RuleStream.failure('notFound');
    final headers = ruleStreamHeaders(rule);
    final prefer = rule.play.prefer;
    final timeout = timeoutMs.clamp(1000, 60000);
    try {
      final raw = await _channel
          .invokeMethod<Object?>('sniff', {
            'url': target,
            'headers': headers,
            'timeoutMs': timeout,
            'prefer': prefer,
          })
          .timeout(Duration(milliseconds: timeout + 2000));
      return parseRuleStreamResponse(raw, headers: headers, prefer: prefer);
    } on TimeoutException {
      return RuleStream.failure('timeout');
    } on PlatformException catch (e) {
      return RuleStream.failure(ruleStreamErrorCode(e.code));
    } on MissingPluginException {
      // 旧版本 / 非 Android 宿主：当成网络不可用（不抛给 UI）
      return RuleStream.failure('network');
    } catch (_) {
      return RuleStream.failure('network');
    }
  }

  /// 取消当前嗅探（用户退出播放页 / 发起新请求前）。
  ///
  /// 失败静默：取消本身不该变成一个新的错误弹窗。
  Future<void> cancel() async {
    try {
      await _channel.invokeMethod<Object?>('cancel');
    } catch (_) {
      // 忽略：没有正在跑的嗅探 / 通道异常都不影响调用方
    }
  }
}
