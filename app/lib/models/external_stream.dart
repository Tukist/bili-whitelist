/// 外部流（第三方视频规则源）播放参数（N2）。
///
/// 播放页拿到这组参数时**完全不碰 B 站的取流链路**：直接 `setDataSource`
/// 播 [url]（可选独立音轨 [audioUrl]），并按 [format] 决定原生走 HLS 还是
/// 单文件；[headers] 是这次请求要带的 UA / Referer（按次生效，不污染全局）。
///
/// 为什么把 [rule] / [episodeUrl] 也带着：播放中 `onUrlExpired` / `onError`
/// 时要**重新嗅探同一集**（第三方站的直链常常几分钟就失效），重新嗅探需要的
/// 正是「哪条规则 + 哪一集」——页面不必回头再查一次规则存储。
library;

import 'video_rule.dart';

/// 集引用（播放页内部用的最小结构，不依赖服务层的 [RuleEpisode]）。
class RuleEpisodeRef {
  final String name;
  final String url;

  const RuleEpisodeRef({required this.name, required this.url});

  @override
  String toString() => 'RuleEpisodeRef($name → $url)';
}

/// 播放页的「外部流」参数（N2）。
class ExternalStream {
  /// 当前这一集的媒体地址（`.m3u8` / `.mp4`，由原生嗅探拿到）。
  final String url;

  /// 独立音频轨（规则源几乎没有；null = 单流）。
  final String? audioUrl;

  /// 传给原生 `setDataSource` 的格式：`hls` / `progressive` / `auto`。
  final String format;

  /// 本次请求头（键名 `userAgent` / `referer`，空则不传）。
  final Map<String, String> headers;

  /// 当前线路的集列表（自动连播 / 源面板切集用）。
  final List<RuleEpisodeRef> episodes;

  /// 当前播的是第几集（[episodes] 下标）。
  final int episodeIndex;

  /// 起播位置（毫秒；S 批历史续播用，0 = 从头播）。
  final int positionMs;

  /// 源名（通知副标题、源面板标题用）。
  final String sourceName;

  /// 番剧名（标题栏 / 通知标题用）。
  final String title;

  /// 封面（可空；规则源一般不提供，空则通知不显示封面）。
  final String? cover;

  /// 当前线路名（`线路 1`；源面板标题用）。
  final String roadName;

  /// 规则本体（重新嗅探要用）。
  final VideoRule rule;

  /// 当前集页面地址（重新嗅探要用）。
  final String episodeUrl;

  /// 嗅探超时（毫秒；来自规则 `play.timeoutMs`）。
  final int timeoutMs;

  const ExternalStream({
    required this.url,
    this.audioUrl,
    this.format = 'auto',
    this.headers = const {},
    this.episodes = const [],
    this.episodeIndex = 0,
    this.positionMs = 0,
    required this.sourceName,
    required this.title,
    this.cover,
    this.roadName = '',
    required this.rule,
    required this.episodeUrl,
    this.timeoutMs = kDefaultVideoRuleTimeoutMs,
  });

  /// 当前集（越界返回 null）。
  RuleEpisodeRef? get currentEpisode {
    if (episodeIndex < 0 || episodeIndex >= episodes.length) return null;
    return episodes[episodeIndex];
  }

  /// 有没有下一集（自动连播判定）。
  bool get hasNext => episodeIndex + 1 < episodes.length;

  /// 复制一份并换集（切集时用：url / episodeUrl / episodeIndex 一起换）。
  ExternalStream copyWithEpisode({
    required int index,
    required String url,
    String? audioUrl,
    String? format,
    String? episodeUrl,
  }) {
    final episode = (index >= 0 && index < episodes.length)
        ? episodes[index]
        : currentEpisode;
    return ExternalStream(
      url: url,
      audioUrl: audioUrl,
      format: format ?? this.format,
      headers: headers,
      episodes: episodes,
      episodeIndex: index,
      // 换集从头播，不带旧集的起播位置
      positionMs: 0,
      sourceName: sourceName,
      title: title,
      cover: cover,
      roadName: roadName,
      rule: rule,
      episodeUrl: episodeUrl ?? episode?.url ?? this.episodeUrl,
      timeoutMs: timeoutMs,
    );
  }

  @override
  String toString() =>
      'ExternalStream($sourceName/$roadName #$episodeIndex ${episodes.length} 集 → $url)';
}
