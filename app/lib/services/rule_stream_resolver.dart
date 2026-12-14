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
/// [ruleStreamErrorCode] 是错误码映射的唯一实现；
/// [guessRuleStreamKind] 在原生没给 kind 时按 URL 扩展名兜底。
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

/// 原生 `sniff` 的返回 map → [RuleStream]。
///
/// 返回不是 Map / 没有 `url` → `notFound`（页面打开了但没抓到流，与
/// 「站点打不开」是两回事）。`kind` 不认识时按 URL 兜底，再不行当
/// `progressive`（交给 ExoPlayer 的单文件解析器，比猜 HLS 更可能直接播）。
RuleStream parseRuleStreamResponse(
  Object? raw, {
  Map<String, String> headers = const {},
}) {
  if (raw is! Map) return RuleStream.failure('notFound');
  final url = raw['url'];
  if (url is! String || url.trim().isEmpty) {
    return RuleStream.failure('notFound');
  }
  final nativeKind = raw['kind'];
  var kind = '';
  if (nativeKind is String) {
    final k = nativeKind.trim();
    if (k == 'hls' || k == 'progressive' || k == 'hlsLocal') kind = k;
  }
  if (kind.isEmpty) kind = guessRuleStreamKind(url);
  if (kind.isEmpty) kind = 'progressive';
  return RuleStream(url: url.trim(), kind: kind, headers: headers);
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
  Future<RuleStream> resolve({
    required VideoRule rule,
    required String episodeUrl,
    required int timeoutMs,
  }) async {
    final target = episodeUrl.trim();
    if (target.isEmpty) return RuleStream.failure('notFound');
    final headers = ruleStreamHeaders(rule);
    final timeout = timeoutMs.clamp(1000, 60000);
    try {
      final raw = await _channel
          .invokeMethod<Object?>('sniff', {
            'url': target,
            'headers': headers,
            'timeoutMs': timeout,
          })
          .timeout(Duration(milliseconds: timeout + 2000));
      return parseRuleStreamResponse(raw, headers: headers);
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
