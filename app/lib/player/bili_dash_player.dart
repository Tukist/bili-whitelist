import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../config.dart';
import '../models/media_search_result.dart';

/// B 站 DASH 双流播放器（Dart 侧封装，对应 android 原生插件 `BiliDashPlayerPlugin`）。
///
/// 原生侧负责：双流合并（MergingMediaSource）、防盗链请求头（Referer + UA，
/// 其中 UA 由 Dart 侧在 [create] 时传入——v2.51.0+ 起「免流兼容（实验）」开关
/// 会改这一个值，Referer 恒定不变）、
/// 可自动恢复的数据源错误识别（流 URL 过期 / 瞬时网络错误 → onUrlExpired 事件）、
/// 媒体通知 + 媒体会话（耳机媒体键控制播放，v2.25.x）；**直播**（v2.27.0+）走
/// 另一条源：[setDataSource] 的 `isLive: true` → 原生 `HlsMediaSource`。
/// Dart 侧负责：取流、自动续播、UI 状态。
///
/// 生命周期：
/// ```dart
/// final player = await BiliDashPlayer.create();
/// final sub = player.events.listen((e) { ... }); // onPrepared/onCompleted/onError/onUrlExpired/onMediaAction
/// await player.setDataSource(videoUrl, audioUrl: audioUrl); // 自动播放
/// ...
/// await sub.cancel();
/// await player.dispose();
/// ```
class BiliDashPlayer {
  static const MethodChannel _channel = MethodChannel('bili_dash_player');

  /// 原生侧是**单一** EventChannel（`bili_dash_player/events`），所有播放器共用，
  /// 事件载荷里带 `textureId` 区分播放器；Dart 侧每个播放器按自己的 textureId 过滤。
  static const EventChannel _events = EventChannel('bili_dash_player/events');

  /// 共享原始事件流（receiveBroadcastStream 本身是广播流，可多播放器订阅）。
  static Stream<dynamic>? _sharedRawEvents;

  /// 原生纹理 id，用于 [BiliDashTexture]（Texture(textureId:)）渲染。
  final int textureId;

  BiliDashPlayer._(this.textureId);

  static Stream<dynamic> _rawEvents() =>
      _sharedRawEvents ??= _events.receiveBroadcastStream();

  /// 本播放器的事件流（按 textureId 过滤后的广播流）。
  ///
  /// 事件类型：[BiliDashPreparedEvent] / [BiliDashCompletedEvent] /
  /// [BiliDashErrorEvent] / [BiliDashUrlExpiredEvent] /
  /// [BiliDashMediaActionEvent]。
  /// 未知事件名 / 载荷非法时静默丢弃（parse 返回 null 后被过滤）。
  ///
  /// ⚠️ 订阅方需持有订阅并在不再需要时 cancel（dispose 原生播放器前先 cancel）。
  Stream<BiliDashEvent> get events => _rawEvents()
      .where((raw) =>
          raw is Map &&
          (raw['textureId'] as num?)?.toInt() == textureId)
      .map(BiliDashEvent.parse)
      .where((e) => e != null)
      .cast<BiliDashEvent>();

  /// 创建原生播放器并返回 Dart 封装（textureId 已可用于渲染）。
  ///
  /// [isLive] 只影响**原生构建期**的一个开关：直播不设 ExoPlayer 的
  /// seekBack/ForwardIncrementMs（那两个只能在 `ExoPlayer.Builder` 上设，
  /// 构建后改不了），于是 `COMMAND_SEEK_BACK/FORWARD` 从根源上不进可用命令集
  /// —— 通知栏 / 锁屏 / 系统媒体卡片都不会出现 seek。VOD 传默认 false，
  /// 行为与从前一字不差。
  ///
  /// [userAgent]（v2.51.0+）= 播放器取流请求要用的 User-Agent，**显式传给原生**：
  /// 原生侧原来写死浏览器 UA，现在改成以 Dart 传进去的值为准（缺省仍回退浏览器
  /// UA，旧调用与原生单测不受影响）。不传时按
  /// `config.streamUserAgent()` 取——即设置页「免流兼容（实验）」开关关着时是
  /// [kBrowserUA]（默认行为与改动前一致），开着时是官方 App 特征 UA。
  /// **只影响这个播放器**（视频/音频流 + 直播 HLS），API/图片/弹幕另走各处的头。
  static Future<BiliDashPlayer> create({
    bool isLive = false,
    String? userAgent,
  }) async {
    final id = await _channel.invokeMethod<int>('create', {
      'isLive': isLive,
      'userAgent': userAgent ?? streamUserAgent(),
    });
    if (id == null) {
      throw StateError('原生播放器创建失败（create 返回 null）');
    }
    return BiliDashPlayer._(id);
  }

  /// 组源并播放：[videoUrl] 必填（DASH video 或 mp4 单流）；
  /// [audioUrl] 为空则退化为单流。[positionMs] 用于过期续播（毫秒）。
  ///
  /// [audioOnly]（v2.55.0+）= **只听音频**：原生侧只用 [audioUrl] 建**一条**
  /// `ProgressiveMediaSource`，**不构造视频源、也不建 MergingMediaSource** ——
  /// 视频轨一个字节都不请求（App 内「听视频」的省流量实现点）。
  /// 此时 [videoUrl] 传空串（原生不再读它，但 Dart 侧仍是必填位置参数，保持
  /// 所有旧调用点一字不改）；[audioUrl] 必填，缺了原生**直接报错**而不是
  /// 静默播别的，调用方据此提示「拿不到独立音频轨」并回落视频。
  ///
  /// [title] / [artist]（UP 名）/ [coverUrl] 只写进原生 MediaItem 的元信息，
  /// 供**会话侧**消费者（Android Auto / 车机 / Wear 这类 MediaController，以及
  /// `dumpsys media_session`）读到；不影响取流与解码。
  /// 本 App 自己那条通知的文案走 [updateNowPlaying]。
  /// （v2.25.0-r2 起通知不绑会话 token，系统媒体卡片不再参与显示。）
  ///
  /// [isLive]（v2.27.0+）= 直播：原生侧走 `HlsMediaSource`（B 站直播是 HLS），
  /// 且关掉 seek（不上报 onSeeked、忽略 seekTo）；[positionMs] 在直播下无意义
  /// （原生会用「窗口默认位置」≈ 最新处）。默认 false = 保持 VOD 行为。
  ///
  /// [format]（N1，第三方视频规则源）：`'dash'` / `'hls'` / `'progressive'` /
  /// `'auto'`（默认 = 原有判定，非法值原生也当 `auto`）。`'hls'` 让 VOD `.m3u8`
  /// 走原生 `HlsMediaSource` 并**保留 seek** —— 以前只有直播分支用 HLS，
  /// 点播的 m3u8 落到 `ProgressiveMediaSource` 会直接解析失败。
  ///
  /// [headers]（N1）：**本次调用**的附加请求头，键名大小写不敏感，`userAgent` /
  /// `referer` 会被原生归一成标准头名。只在这次 `setDataSource` 生效，下一次不带
  /// 就回到默认（Referer 仍是 B 站），**不污染全局**。空 Map / null 时不传。
  Future<void> setDataSource(
    String videoUrl, {
    String? audioUrl,
    bool audioOnly = false,
    int positionMs = 0,
    String title = '',
    String artist = '',
    String coverUrl = '',
    bool isLive = false,
    String format = 'auto',
    Map<String, String>? headers,
  }) =>
      _channel.invokeMethod('setDataSource', {
        'textureId': textureId,
        'videoUrl': videoUrl,
        'audioUrl': audioUrl ?? '',
        // v2.55.0：只听音频（原生只建音频源，视频轨零请求）
        'audioOnly': audioOnly,
        'positionMs': positionMs,
        'title': title,
        'artist': artist,
        'coverUrl': normalizeCoverUrl(coverUrl),
        'isLive': isLive,
        // N1：流格式 + 按次请求头（原生做校验；这里原样透传）
        'format': format,
        if (headers != null && headers.isNotEmpty) 'headers': headers,
      });

  Future<void> play() =>
      _channel.invokeMethod('play', {'textureId': textureId});

  Future<void> pause() =>
      _channel.invokeMethod('pause', {'textureId': textureId});

  Future<void> seekTo(int positionMs) => _channel.invokeMethod(
      'seekTo', {'textureId': textureId, 'positionMs': positionMs});

  Future<void> setVolume(double volume) => _channel.invokeMethod(
      'setVolume', {'textureId': textureId, 'volume': volume});

  /// 设置播放倍速（范围 0.25~4.0，原生侧越界自动 clamp）。
  Future<void> setPlaybackSpeed(double speed) => _channel.invokeMethod(
      'setPlaybackSpeed', {'textureId': textureId, 'speed': speed});

  /// 当前播放位置（毫秒）。
  Future<int> getPosition() async {
    final pos = await _channel
        .invokeMethod<int>('getPosition', {'textureId': textureId});
    return pos ?? 0;
  }

  /// 同步「正在播放」信息给原生媒体通知 / 媒体会话（Android，v2.25.x）。
  ///
  /// 播放页在**状态变化时**（onPrepared / 播放暂停 / 看待完 / 出错 / 听视频开关 /
  /// 换集换源）调用；原生侧据此刷新通知的标题、副标题（`[artist] · [status]`）
  /// 与封面，并把通知跟随到本播放器上（同时存在两个播放页时，通知跟随最后
  /// 同步的那个）。
  ///
  /// - [status] 是状态文案（`正在播放` / `已暂停` / `已播完` / `播放失败` /
  ///   `后台听视频省流量`），原样拼进副标题；
  /// - [playing] / [positionMs] / [durationMs] 传给原生做状态对齐记录：通知上
  ///   的播放暂停图标与进度一律以原生播放器自身状态为准（不会与真实状态不符）；
  /// - [hasPrev] / [hasNext]（v2.30.0-r2）：当前视频在播放列表里是否**真的有**
  ///   上一集 / 下一集。**缺省 false**，所以历史记录 / 搜索 / 信箱这些没有播放
  ///   列表的入口（以及旧调用）行为完全不变。
  ///   两者都为 true 时，原生把通知**收起行**换成 `上一集 / 暂停 / 下一集`
  ///   （两个动作是 App 自己的自定义 action，点了回推 `onMediaAction` 的
  ///   `prev` / `next`，见 [BiliDashMediaActionEvent]）；否则收起行维持既有的
  ///   `快退15s / 暂停 / 快进15s` —— 单集视频、合集第一条/最后一条、直播都
  ///   不会出现「点了没反应」的死按钮。
  ///   ⚠️ 为什么不用会话的 `seekToNext()` / `seekToPrevious()`：单 MediaItem 的
  ///   ExoPlayer 没有 NEXT 命令（内建 ⏭ 永远生成不出来），而 ⏮ 走的是
  ///   `seekToPrevious()` = **回到本条开头**（实测位置 1396349 → 0），不是上一集。
  ///   集号只存在于 Dart 侧（`_playlistIndex`）。
  Future<void> updateNowPlaying({
    required String title,
    required String artist,
    required String coverUrl,
    required String status,
    required bool playing,
    required int positionMs,
    required int durationMs,
    bool hasPrev = false,
    bool hasNext = false,
  }) =>
      _channel.invokeMethod('updateNowPlaying', {
        'textureId': textureId,
        'title': title,
        'artist': artist,
        'coverUrl': normalizeCoverUrl(coverUrl),
        'status': status,
        'playing': playing,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'hasPrev': hasPrev,
        'hasNext': hasNext,
      });

  /// 请求通知权限（Android 13+；<13 或已授权时原生侧空转）。
  ///
  /// v2.25.0-r2 起播放通知**不再**绑媒体会话 token（绑了会被系统媒体卡片接管，
  /// 快退/快进/关闭三个按钮点不到），因此不再享受「媒体会话通知豁免」——
  /// 这条请求是**必需**的：被拒绝时通知不显示（播放本身不受影响）。
  /// 不需要等待结果，也不应因通道异常影响播放（内部吞掉异常）。
  static Future<void> requestNotificationPermission() async {
    try {
      await _channel.invokeMethod('requestNotificationPermission');
    } catch (_) {
      // 原生通道异常（测试环境等）：通知只是增强，忽略
    }
  }

  /// 释放原生播放器（纹理随之释放）。
  Future<void> dispose() =>
      _channel.invokeMethod('dispose', {'textureId': textureId});
}

/// 播放器事件（原生 EventChannel 载荷解析结果，按 textureId 过滤后到达）。
sealed class BiliDashEvent {
  /// 事件来源播放器 textureId（多播放器共用一个 EventChannel 时区分用）。
  final int textureId;

  const BiliDashEvent({required this.textureId});

  /// 解析原生事件载荷（map），未知事件名 / 载荷非法返回 null。
  static BiliDashEvent? parse(dynamic raw) {
    if (raw is! Map) return null;
    final id = (raw['textureId'] as num?)?.toInt() ?? -1;
    switch (raw['event'] as String?) {
      case 'onPrepared':
        return BiliDashPreparedEvent(
          textureId: id,
          width: (raw['width'] as num?)?.toInt() ?? 0,
          height: (raw['height'] as num?)?.toInt() ?? 0,
          durationMs: (raw['durationMs'] as num?)?.toInt() ?? 0,
          // 播放意图：原生**每次进 READY 都会发 onPrepared**（seek、重新缓冲后
          // 也会），所以这个字段决定界面播放态。载荷缺字段（旧原生 / 测试 mock）
          // 按 true —— 与「setDataSource 后原生自动 play」的既有语义一致。
          playWhenReady: (raw['playWhenReady'] as bool?) ?? true,
        );
      case 'onCompleted':
        return BiliDashCompletedEvent(textureId: id);
      case 'onError':
        return BiliDashErrorEvent(
          textureId: id,
          code: (raw['code'] as num?)?.toInt() ?? -1,
          message: raw['message'] as String? ?? '未知错误',
        );
      case 'onUrlExpired':
        return BiliDashUrlExpiredEvent(textureId: id);
      case 'onMediaAction':
        return BiliDashMediaActionEvent(
          textureId: id,
          action: raw['action'] as String? ?? '',
          positionMs: (raw['positionMs'] as num?)?.toInt() ?? 0,
        );
      default:
        return null;
    }
  }
}

/// 准备完成：视频宽/高（像素）与总时长（毫秒，未知时为 0）。
///
/// [playWhenReady] 是**原生播放器的真实播放意图**（用户意图，非「此刻是否出声」：
/// 缓冲中 isPlaying 会翻成 false）。Dart 侧据此决定界面播放态——暂停态下 seek
/// 也会触发 onPrepared，若无条件置「正在播放」就会出现「界面与通知都显示在播、
/// 位置却冻结」的错报（v2.25.0-r2 修复）。
class BiliDashPreparedEvent extends BiliDashEvent {
  final int width;
  final int height;
  final int durationMs;
  final bool playWhenReady;

  const BiliDashPreparedEvent({
    required super.textureId,
    required this.width,
    required this.height,
    required this.durationMs,
    this.playWhenReady = true,
  });
}

/// 播放到结尾。
class BiliDashCompletedEvent extends BiliDashEvent {
  const BiliDashCompletedEvent({required super.textureId});
}

/// 播放错误（不可自动恢复，即非 URL 过期 / 瞬时网络类）：code/message。
class BiliDashErrorEvent extends BiliDashEvent {
  final int code;
  final String message;

  const BiliDashErrorEvent({
    required super.textureId,
    required this.code,
    required this.message,
  });
}

/// 流 URL 过期（403/404/410/429/5xx）或瞬时网络错误（网络连接失败 2001 /
/// 连接超时 2002——⚠️ 2001 是 media3 的 IO 兜底桶
/// `ERROR_CODE_IO_NETWORK_CONNECTION_FAILED`，**不是** timeout；见
/// DashExoPlayer.isRecoverableSourceError）——原生判定为**可自动恢复**的数据源
/// 错误，播放页负责换源后 setDataSource 续播（保留位置），不弹错误打断观看
/// （先轮转 backupUrl 备用线路，候选耗尽才重取 playurl，v2.45.0+）。
class BiliDashUrlExpiredEvent extends BiliDashEvent {
  const BiliDashUrlExpiredEvent({required super.textureId});
}

/// 媒体通知 / 耳机媒体键触发的动作（v2.25.x）——播放页据此把界面状态对齐到
/// 原生播放器的真实状态，避免「通知暂停了但界面还显示在播」。
///
/// [action] 取值：
/// - `play`：播放（通知栏 ▶ 或耳机播放键）——原生 playWhenReady 已为 true；
/// - `pause`：暂停（通知栏 ⏸ 或耳机暂停键）；
/// - `seek`：位置跳变，[positionMs] 为新位置。来源：通知栏 / 系统媒体卡片 /
///   锁屏上的**快退 15 秒 / 快进 15 秒**（原生会话自定义命令，见
///   `DashMediaNotification.callback`，实现是 `seekTo(current ± 15000)`）、
///   进度条拖动、断点恢复；
/// - `stop`：通知栏 / 卡片上的「关闭」（✕）——原生已停止播放并清空媒体项
///   （再次播放需重新取流）；
/// - `prev` / `next`（v2.30.0-r2）：通知**收起行**的「上一集 / 下一集」。
///   这是原生侧自定义 action（`DashMediaNotification.kActionPrevEpisode` /
///   `kActionNextEpisode`）点按后回推的，**原生没有动播放器**——切集要换 bvid
///   重新取流，只有 Dart 播放页做得到（`_playNeighbor(±1)`）。
///   [positionMs] 恒为 0（与切集无关）。
///   注意**不是**媒体会话的上一曲/下一曲：单 MediaItem 下前者不存在、后者等于
///   「回到本条开头」。
class BiliDashMediaActionEvent extends BiliDashEvent {
  final String action;

  /// seek 的新位置（毫秒）；其他动作为 0。
  final int positionMs;

  const BiliDashMediaActionEvent({
    required super.textureId,
    required this.action,
    required this.positionMs,
  });
}

/// 封面 URL 归一化：`http://…` → `https://…`、`//…` → `https://…`
/// （复用 [MediaSearchResult.normalizeCover]，B 站图床同域支持 https）。
///
/// 为什么在**传给原生之前**做：原生侧下载通知封面走 `HttpURLConnection`，
/// 明文 HTTP 会被 App 的 cleartext 策略直接拒绝（实测 logcat
/// `Cleartext HTTP traffic to i2.hdslb.com not permitted`，部分视频的 cover
/// 字段就是 `http://`）→ 通知 `largeIcon` 恒为 null（不显示封面）。
/// 原生 `downloadBitmap()` 里还有一道同样的兜底（双保险）。
String normalizeCoverUrl(String raw) => MediaSearchResult.normalizeCover(raw);

/// 渲染原生视频纹理。配合 `AspectRatio` 保持画面比例居中显示。
class BiliDashTexture extends StatelessWidget {
  final int textureId;

  const BiliDashTexture({super.key, required this.textureId});

  @override
  Widget build(BuildContext context) {
    return Texture(textureId: textureId, filterQuality: FilterQuality.low);
  }
}
