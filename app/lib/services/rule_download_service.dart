/// 规则源（第三方视频源）离线下载服务（T 批）。
///
/// 目标：把规则源里能播的流保存到本机，断网也能看。
/// - **mp4 / flv（progressive）**：流式下载单文件到 `video.mp4`；
/// - **m3u8（hls）**：拉播放列表 → 并发 4 下全部分片 + 可选 AES-128 密钥 →
///   把 m3u8 改写成只含相对文件名的 `index.m3u8`。
/// - 目录固定为 `<应用支持目录>/rule_cache/<ruleId>/<episodeKey>/`，
///   `episodeKey` 是 [episodeUrl] 的稳定 hash（避免 URL 里的非法文件名字符）。
///
/// ## 硬约定（与 `bili_cache_service.dart` / `rule_stream_resolver.dart` 同款）
/// - **永不抛到 UI**：[downloadEpisode] 的失败 / 取消全部折成
///   [RuleDownloadResult]（看 [RuleDownloadResult.ok] / `.cancelled`）；
/// - **成功才 rename 到正式目录**：先写 `<episodeKey>.tmp/`，失败 / 取消把
///   临时目录删干净（不留半成品，也不毁掉同名旧下载）；
/// - **索引不进 Gist**：shared_preferences 单 key [storageKey]
///   `rule_downloads:list`（整表 JSON），上限 [maxEntries] 条；读失败 / 坏
///   JSON 回空、写失败静默、脏数据逐条过滤；
/// - 单集上限 [kRuleDownloadMaxBytes]（4GB）、分片数上限
///   [kRuleDownloadMaxSegments]（5000）；
/// - 单测注入 [dio] / [rootDir]（`flutter test` 没有 path_provider）。
///
/// ## 批量下载队列（X 批）
/// [RuleDownloadQueue]：全局单例（[RuleDownloadQueue.instance]），把一批集
/// **串行**排进队列（嗅探 → 下载 → 下一集），已下载的自动跳过、单集失败不
/// 阻塞后续、可 [RuleDownloadQueue.cancel]；嗅探函数由调用方注入（单测给假
/// 实现），队列本身不 new 嗅探器。状态用 [RuleDownloadQueueSnapshot] 广播。
///
/// ## 队列持久化 + 失败重试（Y 批）
/// - 每集跑完（成功 / 跳过 / 失败）把进度写进 shared_preferences 单 key
///   [RuleDownloadQueue.pendingStorageKey]（`rule_download_queue:pending`），
///   不在字节回调里写；队列正常结束 / 取消后删 key，只有 App 被杀才会留下。
/// - 进详情页只读 pending 挂「上次下载中断」banner，**不自动恢复**；
///   [RuleDownloadQueue.resumePending] 由用户点「继续下载」才跑。
/// - 队列结束有失败集时页面给「重试失败的 M 集」，
///   [RuleDownloadQueue.retryFailed] 只重跑上一批失败的那些集。
///
/// ## 纯函数（可单测，不碰网络 / 文件）
/// [ruleCacheEpisodeKey] / [parseHlsPlaylist] / [rewriteM3u8Local] /
/// [parseRuleDownloadPending]。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/external_stream.dart';
import '../models/video_rule.dart';
import 'rule_stream_resolver.dart';
import 'video_rule_service.dart';

/// 单集大小上限：4GB（超大文件直接拒绝，避免写爆存储）。
const int kRuleDownloadMaxBytes = 4 * 1024 * 1024 * 1024;

/// 单个 m3u8 播放列表的分片数上限。
const int kRuleDownloadMaxSegments = 5000;

/// HLS 分片并发下载数（与搜索 / 书源同档）。
const int kRuleDownloadConcurrency = 4;

/// 一次下载的结果（**永不抛**）。
class RuleDownloadResult {
  /// 是否成功拿到可播的本地文件并写入索引。
  final bool ok;

  /// 是否被用户取消（取消不是错误）。
  final bool cancelled;

  /// 成功时的新索引条目。
  final RuleDownloadEntry? entry;

  /// 失败原因（一句中文；成功 / 取消时为 null）。
  final String? error;

  const RuleDownloadResult._({
    required this.ok,
    required this.cancelled,
    this.entry,
    this.error,
  });

  factory RuleDownloadResult.success(RuleDownloadEntry entry) =>
      RuleDownloadResult._(ok: true, cancelled: false, entry: entry);

  factory RuleDownloadResult.failure(String error) =>
      RuleDownloadResult._(ok: false, cancelled: false, error: error);

  factory RuleDownloadResult.cancelled() =>
      const RuleDownloadResult._(ok: false, cancelled: true);

  @override
  String toString() => ok
      ? 'RuleDownloadResult.ok(${entry?.id})'
      : (cancelled
          ? 'RuleDownloadResult.cancelled'
          : 'RuleDownloadResult.failure($error)');
}

/// 一条规则源离线下载记录（`rule_downloads:list` 的一项）。
class RuleDownloadEntry {
  /// 稳定主键：`<ruleId>#<ruleCacheEpisodeKey(episodeUrl)>`。
  final String id;

  final String ruleId;
  final String ruleName;

  /// 作品名。
  final String workTitle;

  /// 集名。
  final String episodeName;

  /// 当前集在 [episodes] 里的下标（0 起；连播 / 历史续播用）。
  final int episodeIndex;

  /// `hls`（本地 index.m3u8）或 `progressive`（本地 video.mp4）。
  final String kind;

  /// 可播的本地文件绝对路径（hls 指向 index.m3u8，progressive 指向 video.mp4）。
  final String filePath;

  /// 整个集目录的字节数。
  final int sizeBytes;

  /// 时长（毫秒；未知为 0）。
  final int durationMs;

  /// 下载完成时间（本地时间）。
  final DateTime savedAt;

  /// 下载时的集列表（截断到 500 集；用于本地连播 / 续播）。
  final List<RuleEpisodeRef> episodes;

  const RuleDownloadEntry({
    required this.id,
    required this.ruleId,
    required this.ruleName,
    required this.workTitle,
    required this.episodeName,
    required this.episodeIndex,
    required this.kind,
    required this.filePath,
    required this.sizeBytes,
    required this.durationMs,
    required this.savedAt,
    this.episodes = const [],
  });

  /// 是不是可用的条目（缺主键 / filePath 的脏数据丢弃）。
  bool get isValid =>
      id.trim().isNotEmpty &&
      ruleId.trim().isNotEmpty &&
      filePath.trim().isNotEmpty;

  /// 是不是 HLS 本地目录。
  bool get isHls => kind == 'hls';

  factory RuleDownloadEntry.fromJson(Map<String, dynamic> json) {
    final rawEpisodes = json['episodes'];
    final episodes = <RuleEpisodeRef>[];
    if (rawEpisodes is List) {
      for (final item in rawEpisodes) {
        if (item is! Map) continue;
        final name = item['name'] as String? ?? '';
        final url = item['url'] as String? ?? '';
        if (url.trim().isEmpty) continue;
        episodes.add(RuleEpisodeRef(name: name, url: url));
      }
    }
    return RuleDownloadEntry(
      id: json['id'] as String? ?? '',
      ruleId: json['ruleId'] as String? ?? '',
      ruleName: json['ruleName'] as String? ?? '',
      workTitle: json['workTitle'] as String? ?? '',
      episodeName: json['episodeName'] as String? ?? '',
      episodeIndex: (json['episodeIndex'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? 'progressive',
      filePath: json['filePath'] as String? ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      savedAt: DateTime.tryParse(json['savedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      episodes: episodes,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'ruleId': ruleId,
        'ruleName': ruleName,
        'workTitle': workTitle,
        'episodeName': episodeName,
        'episodeIndex': episodeIndex,
        'kind': kind,
        'filePath': filePath,
        'sizeBytes': sizeBytes,
        'durationMs': durationMs,
        'savedAt': savedAt.toIso8601String(),
        'episodes': [
          for (final episode in episodes)
            {'name': episode.name, 'url': episode.url},
        ],
      };
}

/// 合法 JSON 里的索引条目 id（纯函数，页面查「本集是否已下载」用）。
String ruleDownloadEntryId(String ruleId, String episodeUrl) =>
    '$ruleId#${ruleCacheEpisodeKey(episodeUrl)}';

/// episodeUrl → 稳定、只含 `[0-9a-f]` 的目录键（FNV-1a 双段 16 位十六进制）。
///
/// 不用 `String.hashCode`（跨 Dart 版本 / 平台不稳定），也不把 URL 直接当
/// 目录名（含 `?` `&` `/` 等非法字符）。两段不同初始值的 FNV-1a 拼一起，
/// 碰撞概率足够低，且算法写死在代码里可复现。
String ruleCacheEpisodeKey(String episodeUrl) {
  final input = episodeUrl.trim();
  var h1 = 0x811c9dc5;
  var h2 = 0x811c9dc5 ^ 0x9e3779b9;
  for (final unit in input.codeUnits) {
    h1 ^= unit;
    h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
    h2 = (h2 + unit) & 0xFFFFFFFF;
    h2 ^= (h2 << 5) & 0xFFFFFFFF;
    h2 = (h2 + 0x7f4a7c15) & 0xFFFFFFFF;
  }
  String hex8(int v) => v.toRadixString(16).padLeft(8, '0');
  return '${hex8(h1)}${hex8(h2)}';
}

/// 解析后的 HLS 播放列表（[parseHlsPlaylist] 的返回值）。
class HlsPlaylist {
  /// 所有媒体分片（非注释、非空行）的原始 URI，按播放顺序。
  final List<String> segments;

  /// AES-128 密钥 URI（原始写法；没有则为 null）。
  final String? keyUri;

  /// `#EXT-X-KEY` 的 METHOD（没有则为 null）。
  final String? keyMethod;

  /// 播放列表里有 `#EXT-X-BYTERANGE`（本版不支持，服务层会拒绝）。
  final bool hasByteRange;

  /// 是不是 master playlist（含 `#EXT-X-STREAM-INF`，此时 [segments]
  /// 实际是子播放列表地址，服务层会取第一条再拉一次）。
  final bool isMaster;

  /// 不支持的加密 / 结构原因（`SAMPLE-AES` / 多密钥 / `EXT-X-MAP` 等）。
  final String? unsupportedReason;

  const HlsPlaylist({
    this.segments = const [],
    this.keyUri,
    this.keyMethod,
    this.hasByteRange = false,
    this.isMaster = false,
    this.unsupportedReason,
  });

  /// 能不能继续下载（没有不支持的原因且至少有一个分片）。
  bool get supported => unsupportedReason == null && segments.isNotEmpty;

  @override
  String toString() => 'HlsPlaylist(${segments.length} 片, '
      'key=$keyMethod/${keyUri ?? '-'}, master=$isMaster)';
}

/// 解析 m3u8 文本：取分片 URI（忽略注释与空行）+ 识别密钥 / BYTERANGE /
/// master / 不支持的 DRM。
HlsPlaylist parseHlsPlaylist(String playlist) {
  final segments = <String>[];
  String? keyUri;
  String? keyMethod;
  var hasByteRange = false;
  var isMaster = false;
  String? unsupported;

  for (final rawLine in playlist.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      final upper = line.toUpperCase();
      if (upper.startsWith('#EXT-X-BYTERANGE')) {
        hasByteRange = true;
        continue;
      }
      if (upper.startsWith('#EXT-X-STREAM-INF')) {
        isMaster = true;
        continue;
      }
      if (upper.startsWith('#EXT-X-MAP')) {
        unsupported ??= '不支持 EXT-X-MAP（fMP4 分片）';
        continue;
      }
      if (upper.startsWith('#EXT-X-KEY')) {
        final colon = line.indexOf(':');
        if (colon < 0) continue;
        final attrs = _parseHlsAttributes(line.substring(colon + 1));
        final method = (attrs['METHOD'] ?? '').trim().toUpperCase();
        if (method.isEmpty || method == 'NONE') continue;
        if (method == 'AES-128') {
          keyMethod ??= method;
          final uri = attrs['URI']?.trim() ?? '';
          if (uri.isEmpty) {
            unsupported ??= 'AES-128 缺少密钥地址（URI）';
          } else if (keyUri == null) {
            keyUri = uri;
          } else if (keyUri != uri) {
            unsupported ??= '播放列表含多个不同密钥，暂不支持';
          }
        } else {
          // SAMPLE-AES / SAMPLE-AES-CTR / SAMPLE-AES-CENC 等 DRM 类一律拒绝
          unsupported ??= '不支持的加密方式：$method';
        }
      }
      continue;
    }
    segments.add(line);
  }

  return HlsPlaylist(
    segments: segments,
    keyUri: keyUri,
    keyMethod: keyMethod,
    hasByteRange: hasByteRange,
    isMaster: isMaster,
    unsupportedReason: unsupported,
  );
}

/// 把 m3u8 改写成只含相对文件名的本地播放列表（纯函数）。
///
/// - 非注释行按顺序换成 [segmentFileNames]（数量必须一致，否则抛
///   [ArgumentError]）；
/// - `#EXT-X-KEY` 的 `URI=…` 换成 `URI="<localKeyName>"`（[localKeyName]
///   为空则不替换；`METHOD=NONE` 行原样保留）；
/// - `#EXT-X-BYTERANGE` 行丢弃（本版按整片下载，不做字节区间）；
/// - 其余标签（`#EXTM3U` / `#EXTINF` / `#EXT-X-TARGETDURATION` / `#EXT-X-ENDLIST`
///   等）原样保留。
String rewriteM3u8Local(
  String playlist, {
  required List<String> segmentFileNames,
  String? localKeyName,
}) {
  final out = StringBuffer();
  var index = 0;
  for (final rawLine in playlist.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#')) {
      final upper = line.toUpperCase();
      if (upper.startsWith('#EXT-X-BYTERANGE')) continue;
      if (upper.startsWith('#EXT-X-KEY') &&
          localKeyName != null &&
          localKeyName.isNotEmpty &&
          !RegExp(r'METHOD\s*=\s*NONE', caseSensitive: false)
              .hasMatch(line)) {
        out.writeln(line.replaceAll(
          RegExp(r'URI\s*=\s*(?:"[^"]*"|[^,\s]*)'),
          'URI="$localKeyName"',
        ));
        continue;
      }
      out.writeln(line);
      continue;
    }
    if (index >= segmentFileNames.length) {
      throw ArgumentError('播放列表分片数多于给定的本地文件名数量');
    }
    out.writeln(segmentFileNames[index++]);
  }
  if (index != segmentFileNames.length) {
    throw ArgumentError('给定的本地文件名数量与播放列表分片数不一致');
  }
  return out.toString();
}

/// 规则源离线下载服务。
class RuleDownloadService {
  /// 索引条数上限（超出按 savedAt 倒序裁剪最早的）。
  static const int maxEntries = 500;

  /// 单条记录里存下的集列表上限。
  static const int maxEpisodesPerEntry = 500;

  /// shared_preferences key（整表 JSON；**不进 Gist**）。
  static const String storageKey = 'rule_downloads:list';

  /// 全局单例（页面直接取；测试可注入自己的实例）。
  static final RuleDownloadService instance = RuleDownloadService();

  RuleDownloadService({Dio? dio, Directory? rootDir})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 60),
              sendTimeout: const Duration(seconds: 15),
            )),
        _rootDirOverride = rootDir;

  final Dio _dio;
  final Directory? _rootDirOverride;

  // ==================== 下载 ====================

  /// 下载一集到本机（**永不抛**；失败 / 取消折成 [RuleDownloadResult]）。
  ///
  /// [title] 是作品名，[episodeName] 是集名；[episodeUrl] 不传时退化为
  /// [stream.url]（目录键仍由它稳定 hash 得出）。[episodeIndex] / [episodes] /
  /// [durationMs] 是可选的补充信息，用于本地列表展示与连播。
  Future<RuleDownloadResult> downloadEpisode({
    required VideoRule rule,
    required RuleStream stream,
    required String title,
    String? episodeName,
    String? episodeUrl,
    int episodeIndex = 0,
    List<RuleEpisodeRef> episodes = const [],
    int durationMs = 0,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final sourceUrl = stream.url.trim();
    if (!stream.ok) {
      return RuleDownloadResult.failure('没有可下载的流地址（${stream.error ?? '未知'}）');
    }
    final episodeKeySource = (episodeUrl ?? '').trim().isNotEmpty
        ? episodeUrl!.trim()
        : sourceUrl;
    final ruleId = rule.id.trim().isNotEmpty
        ? rule.id.trim()
        : videoRuleIdFor(rule.name);
    final episodeKey = ruleCacheEpisodeKey(episodeKeySource);
    Directory? tmpDir;
    try {
      final root = await _rootDir();
      final baseDir = Directory('${root.path}/rule_cache/${_safeSegment(ruleId)}');
      final finalDir = Directory('${baseDir.path}/$episodeKey');
      tmpDir = Directory('${baseDir.path}/$episodeKey.tmp');
      await baseDir.create(recursive: true);
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
      await tmpDir.create(recursive: true);

      final headers = _downloadHeaders(rule, stream);
      final isHls = stream.isHls || stream.kind == 'hlsLocal';
      late final String localFile;
      late final int sizeBytes;
      if (isHls) {
        final hls = await _downloadHls(
          playlistUrl: sourceUrl,
          headers: headers,
          tmpDir: tmpDir,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
        localFile = '${finalDir.path}/index.m3u8';
        sizeBytes = hls.sizeBytes;
      } else {
        final result = await _downloadProgressive(
          url: sourceUrl,
          headers: headers,
          tmpDir: tmpDir,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
        localFile = '${finalDir.path}/video.mp4';
        sizeBytes = result;
      }

      // 成功：旧目录（同名旧下载）先删掉，再把临时目录改名成正式目录
      if (await finalDir.exists()) {
        await finalDir.delete(recursive: true);
      }
      await tmpDir.rename(finalDir.path);
      tmpDir = null;

      final entry = RuleDownloadEntry(
        id: '$ruleId#$episodeKey',
        ruleId: ruleId,
        ruleName: rule.name.trim().isEmpty ? ruleId : rule.name,
        workTitle: title,
        episodeName: (episodeName ?? '').trim(),
        episodeIndex: episodeIndex < 0 ? 0 : episodeIndex,
        kind: isHls ? 'hls' : 'progressive',
        filePath: localFile,
        sizeBytes: sizeBytes,
        durationMs: durationMs < 0 ? 0 : durationMs,
        savedAt: DateTime.now(),
        episodes: _clampEpisodes(episodes),
      );
      await _upsertEntry(entry);
      return RuleDownloadResult.success(entry);
    } on _RuleDownloadCancelled {
      await _cleanupDir(tmpDir);
      return RuleDownloadResult.cancelled();
    } on _RuleDownloadFailure catch (e) {
      await _cleanupDir(tmpDir);
      return RuleDownloadResult.failure(e.message);
    } on DioException catch (e) {
      await _cleanupDir(tmpDir);
      return RuleDownloadResult.failure(_describeDio(e));
    } catch (e) {
      await _cleanupDir(tmpDir);
      return RuleDownloadResult.failure('下载失败：$e');
    }
  }

  /// progressive：流式下载到 `video.mp4.part` → 改名 `video.mp4`，返回字节数。
  Future<int> _downloadProgressive({
    required String url,
    required Map<String, String> headers,
    required Directory tmpDir,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final partPath = '${tmpDir.path}/video.mp4.part';
    var totalBytes = 0;
    await _downloadStreamToFile(
      uri: _parseHttpUri(url),
      partPath: partPath,
      headers: headers,
      isCancelled: isCancelled,
      onContentLength: (contentLength) {
        if (contentLength != null) {
          if (contentLength > kRuleDownloadMaxBytes) {
            throw const _RuleDownloadFailure('单集超过 4GB 上限，已拒绝下载');
          }
          totalBytes = contentLength;
        }
      },
      onBytes: (received) => onProgress?.call(
        received,
        totalBytes > 0 ? totalBytes : null,
      ),
    );
    final part = File(partPath);
    final length = await part.length();
    await part.rename('${tmpDir.path}/video.mp4');
    return length;
  }

  /// hls：拉播放列表 → 并发下载分片 + 可选 AES-128 密钥 → 改写 `index.m3u8`。
  Future<({int sizeBytes})> _downloadHls({
    required String playlistUrl,
    required Map<String, String> headers,
    required Directory tmpDir,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final baseUrl = playlistUrl;
    var playlistText = await _fetchText(playlistUrl, headers);
    var parsed = parseHlsPlaylist(playlistText);
    if (parsed.isMaster) {
      if (parsed.segments.isEmpty) {
        throw const _RuleDownloadFailure('master 播放列表里没有子播放列表');
      }
      final variantUrl = _resolveHttp(baseUrl, parsed.segments.first);
      playlistText = await _fetchText(variantUrl, headers);
      parsed = parseHlsPlaylist(playlistText);
      if (parsed.isMaster) {
        throw const _RuleDownloadFailure('暂不支持多层 master 播放列表');
      }
      return _downloadHlsFromParsed(
        playlistText: playlistText,
        parsed: parsed,
        baseUrl: variantUrl,
        headers: headers,
        tmpDir: tmpDir,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    return _downloadHlsFromParsed(
      playlistText: playlistText,
      parsed: parsed,
      baseUrl: baseUrl,
      headers: headers,
      tmpDir: tmpDir,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  Future<({int sizeBytes})> _downloadHlsFromParsed({
    required String playlistText,
    required HlsPlaylist parsed,
    required String baseUrl,
    required Map<String, String> headers,
    required Directory tmpDir,
    void Function(int received, int? total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (parsed.unsupportedReason != null) {
      throw _RuleDownloadFailure(parsed.unsupportedReason!);
    }
    if (parsed.hasByteRange) {
      throw const _RuleDownloadFailure('暂不支持 #EXT-X-BYTERANGE 分片');
    }
    if (parsed.segments.isEmpty) {
      throw const _RuleDownloadFailure('播放列表里没有分片');
    }
    if (parsed.segments.length > kRuleDownloadMaxSegments) {
      throw const _RuleDownloadFailure(
          '分片数超过上限 $kRuleDownloadMaxSegments，已拒绝下载');
    }

    String? localKeyName;
    if (parsed.keyUri != null && parsed.keyUri!.trim().isNotEmpty) {
      final keyUrl = _resolveHttp(baseUrl, parsed.keyUri!);
      localKeyName = 'key.bin';
      final keyPart = '${tmpDir.path}/$localKeyName.part';
      await _downloadStreamToFile(
        uri: _parseHttpUri(keyUrl),
        partPath: keyPart,
        headers: headers,
        isCancelled: isCancelled,
        onContentLength: (len) {
          if (len != null && len > 1024 * 1024) {
            throw const _RuleDownloadFailure('密钥文件异常（超过 1MB）');
          }
        },
        onBytes: (_) {},
      );
      final keyFile = File(keyPart);
      await keyFile.rename('${tmpDir.path}/$localKeyName');
    }

    final segmentNames = <String>[
      for (var i = 0; i < parsed.segments.length; i++)
        'seg_${i.toString().padLeft(5, '0')}.ts',
    ];
    final total = _HlsProgress();
    var nextIndex = 0;
    Object? firstError;
    var stopped = false;

    Future<void> worker() async {
      while (true) {
        if (stopped) return;
        if (isCancelled?.call() == true) {
          firstError ??= const _RuleDownloadCancelled();
          stopped = true;
          return;
        }
        final index = nextIndex++;
        if (index >= parsed.segments.length) return;
        final segmentUrl = _resolveHttp(baseUrl, parsed.segments[index]);
        final name = segmentNames[index];
        final partPath = '${tmpDir.path}/$name.part';
        try {
          await _downloadStreamToFile(
            uri: _parseHttpUri(segmentUrl),
            partPath: partPath,
            headers: headers,
            isCancelled: isCancelled,
            onContentLength: (length) {
              if (length == null) {
                total.unknownTotal = true;
              } else {
                total.total += length;
              }
            },
            onBytes: (chunkBytes) {
              total.received += chunkBytes;
              if (total.received > kRuleDownloadMaxBytes) {
                throw const _RuleDownloadFailure('下载内容超过单集 4GB 上限');
              }
              onProgress?.call(
                total.received,
                total.unknownTotal ? null : total.total,
              );
            },
          );
          final part = File(partPath);
          await part.rename('${tmpDir.path}/$name');
        } on _RuleDownloadCancelled catch (e) {
          firstError ??= e;
          stopped = true;
          return;
        } on _RuleDownloadFailure catch (e) {
          firstError ??= e;
          stopped = true;
          return;
        } on DioException catch (e) {
          firstError ??= _RuleDownloadFailure(_describeDio(e));
          stopped = true;
          return;
        } catch (e) {
          firstError ??= _RuleDownloadFailure('分片下载失败：$e');
          stopped = true;
          return;
        }
      }
    }

    final workerCount = parsed.segments.length < kRuleDownloadConcurrency
        ? parsed.segments.length
        : kRuleDownloadConcurrency;
    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    if (firstError != null) {
      if (firstError is _RuleDownloadCancelled) throw firstError!;
      throw firstError!;
    }

    final indexText = rewriteM3u8Local(
      playlistText,
      segmentFileNames: segmentNames,
      localKeyName: localKeyName,
    );
    final indexFile = File('${tmpDir.path}/index.m3u8');
    await indexFile.writeAsString(indexText, flush: true);
    // 目录总大小按实际文件统计（含分片 / 密钥 / 索引；不信任累计值）
    var sizeBytes = 0;
    try {
      await for (final entity in tmpDir.list()) {
        if (entity is File) {
          sizeBytes += await entity.length();
        }
      }
    } catch (_) {
      // 统计失败只影响展示，不影响下载结果
    }
    return (sizeBytes: sizeBytes);
  }

  /// 用 Dio 流式把 [uri] 写到 [partPath]（自动建父目录；按块回调进度）。
  Future<void> _downloadStreamToFile({
    required Uri uri,
    required String partPath,
    required Map<String, String> headers,
    required void Function(int chunkBytes) onBytes,
    void Function(int? contentLength)? onContentLength,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) throw const _RuleDownloadCancelled();
    final response = await _dio.get<ResponseBody>(
      uri.toString(),
      options: Options(
        responseType: ResponseType.stream,
        headers: headers,
        followRedirects: true,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
      ),
    );
    final body = response.data;
    if (body == null) throw const _RuleDownloadFailure('服务器返回空响应');
    final contentLength = int.tryParse(
      response.headers.value(Headers.contentLengthHeader) ?? '',
    );
    onContentLength?.call(contentLength);
    if (contentLength != null && contentLength > kRuleDownloadMaxBytes) {
      throw const _RuleDownloadFailure('单集超过 4GB 上限，已拒绝下载');
    }

    final file = File(partPath);
    await file.parent.create(recursive: true);
    final sink = file.openWrite();
    var closed = false;
    Future<void> closeSink() async {
      if (closed) return;
      closed = true;
      try {
        await sink.flush();
      } catch (_) {
        // 半成品关闭失败不覆盖原始错误
      }
      try {
        await sink.close();
      } catch (_) {
        // 同上
      }
    }

    final completer = Completer<void>();
    late StreamSubscription<Uint8List> sub;
    var received = 0;
    sub = body.stream.listen(
      (chunk) {
        if (completer.isCompleted) return;
        if (isCancelled?.call() == true) {
          unawaited(sub.cancel());
          completer.completeError(const _RuleDownloadCancelled());
          return;
        }
        received += chunk.length;
        if (received > kRuleDownloadMaxBytes) {
          unawaited(sub.cancel());
          completer.completeError(
            const _RuleDownloadFailure('下载内容超过单集 4GB 上限'),
          );
          return;
        }
        sink.add(chunk);
        try {
          onBytes(chunk.length);
        } on _RuleDownloadFailure catch (e) {
          unawaited(sub.cancel());
          completer.completeError(e);
        }
      },
      onError: (Object e, StackTrace st) {
        if (!completer.isCompleted) completer.completeError(e);
      },
      onDone: () {
        if (!completer.isCompleted) completer.complete();
      },
      cancelOnError: true,
    );
    try {
      await completer.future;
    } finally {
      await closeSink();
    }
  }

  Future<String> _fetchText(String url, Map<String, String> headers) async {
    final response = await _dio.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: headers,
        followRedirects: true,
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
      ),
    );
    return response.data ?? '';
  }

  // ==================== 索引存储 ====================

  /// 读取全部下载记录，按 savedAt 倒序（最近的在前）。
  ///
  /// 坏 JSON / 读失败返回空列表（永不抛）；脏条目逐条过滤；集列表截断。
  Future<List<RuleDownloadEntry>> getAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return const [];
      final list = jsonDecode(raw) as List;
      final entries = list
          .whereType<Map<String, dynamic>>()
          .map(RuleDownloadEntry.fromJson)
          .where((e) => e.isValid)
          .map(_clampEntryEpisodes)
          .toList();
      entries.sort((a, b) => b.savedAt.compareTo(a.savedAt));
      return entries.length > maxEntries
          ? entries.sublist(0, maxEntries)
          : entries;
    } catch (_) {
      return const [];
    }
  }

  /// 删除一条下载：索引移除 + 删除整个集目录（**永不抛**）。
  Future<void> remove(String id) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = await getAll();
      RuleDownloadEntry? target;
      for (final entry in list) {
        if (entry.id == id) {
          target = entry;
          break;
        }
      }
      final next = list.where((e) => e.id != id).toList();
      await prefs.setString(
        storageKey,
        jsonEncode(next.map((e) => e.toJson()).toList()),
      );
      if (target != null) {
        await _deleteEntryDir(target);
      }
    } catch (_) {
      // 删除失败静默
    }
  }

  /// 清空全部下载：删索引 key + 删除 `rule_cache/` 目录（**永不抛**）。
  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    } catch (_) {
      // 索引清理失败不阻塞目录清理
    }
    try {
      final root = await _tryRootDir();
      if (root != null) {
        final dir = Directory('${root.path}/rule_cache');
        if (await dir.exists()) await dir.delete(recursive: true);
      }
    } catch (_) {
      // 目录清理失败静默
    }
  }

  /// 把一条下载记录变成可直接播的 [RuleStream]（本地 `file://`，空请求头）。
  ///
  /// hls → `file://…/index.m3u8`（kind `hlsLocal`）；progressive →
  /// `file://…/video.mp4`（kind `progressive`）。
  RuleStream localStreamOf(RuleDownloadEntry entry) {
    final path = entry.filePath.trim();
    if (path.isEmpty || !entry.isValid) {
      return RuleStream.failure('notFound');
    }
    final uri = Uri.file(path).toString();
    return RuleStream(
      url: uri,
      kind: entry.isHls ? 'hlsLocal' : 'progressive',
      headers: const {},
    );
  }

  Future<void> _upsertEntry(RuleDownloadEntry entry) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = await getAll();
      final next = <RuleDownloadEntry>[
        entry,
        ...list.where((e) => e.id != entry.id),
      ];
      next.sort((a, b) => b.savedAt.compareTo(a.savedAt));
      final trimmed = next.length > maxEntries
          ? next.sublist(0, maxEntries)
          : next;
      await prefs.setString(
        storageKey,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    } catch (_) {
      // 索引写入失败静默（文件已下载成功，不阻塞播放）
    }
  }

  Future<Directory> _rootDir() async {
    final override = _rootDirOverride;
    if (override != null) return override;
    // 测试宿主没有 path_provider 实现，给一个短超时兜底
    return await getApplicationSupportDirectory()
        .timeout(const Duration(seconds: 2));
  }

  Future<Directory?> _tryRootDir() async {
    try {
      return await _rootDir();
    } catch (_) {
      return null;
    }
  }

  Future<void> _deleteEntryDir(RuleDownloadEntry entry) async {
    try {
      final file = File(entry.filePath);
      final dir = file.parent;
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // 目录删不掉（占用 / 权限）不抛给 UI
    }
  }

  Future<void> _cleanupDir(Directory? dir) async {
    if (dir == null) return;
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // 清理失败静默
    }
  }

  static List<RuleEpisodeRef> _clampEpisodes(List<RuleEpisodeRef> episodes) {
    if (episodes.length <= maxEpisodesPerEntry) {
      return List<RuleEpisodeRef>.unmodifiable(episodes);
    }
    return List<RuleEpisodeRef>.unmodifiable(
      episodes.sublist(0, maxEpisodesPerEntry),
    );
  }

  static RuleDownloadEntry _clampEntryEpisodes(RuleDownloadEntry entry) {
    if (entry.episodes.length <= maxEpisodesPerEntry) return entry;
    return RuleDownloadEntry(
      id: entry.id,
      ruleId: entry.ruleId,
      ruleName: entry.ruleName,
      workTitle: entry.workTitle,
      episodeName: entry.episodeName,
      episodeIndex: entry.episodeIndex,
      kind: entry.kind,
      filePath: entry.filePath,
      sizeBytes: entry.sizeBytes,
      durationMs: entry.durationMs,
      savedAt: entry.savedAt,
      episodes: entry.episodes.sublist(0, maxEpisodesPerEntry),
    );
  }

  // ==================== 内部：请求 / 路径 ====================

  /// 规则 / 流请求头 → Dio 请求头（UA / Referer；键名归一成标准头）。
  static Map<String, String> _downloadHeaders(
    VideoRule rule,
    RuleStream stream,
  ) {
    final merged = <String, String>{
      ...rule.headers.toRequestHeaders(),
      ...stream.headers,
    };
    final out = <String, String>{};
    for (final entry in merged.entries) {
      final key = entry.key.trim();
      final value = entry.value.trim();
      if (key.isEmpty || value.isEmpty) continue;
      final lower = key.toLowerCase();
      if (lower == 'useragent' || lower == 'user-agent') {
        out['User-Agent'] = value;
      } else if (lower == 'referer' || lower == 'referrer') {
        out['Referer'] = value;
      } else {
        out[key] = value;
      }
    }
    return out;
  }

  static Uri _parseHttpUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https'))) {
      throw _RuleDownloadFailure('不支持的地址：$raw');
    }
    return uri;
  }

  static String _resolveHttp(String baseUrl, String raw) {
    final text = raw.trim();
    if (text.isEmpty) throw const _RuleDownloadFailure('播放列表里有空地址');
    final base = Uri.tryParse(baseUrl);
    if (base == null) throw _RuleDownloadFailure('播放列表地址非法：$baseUrl');
    final resolved = base.resolve(text);
    if (!(resolved.isScheme('http') || resolved.isScheme('https'))) {
      throw _RuleDownloadFailure('不支持的地址：$text');
    }
    return resolved.toString();
  }

  static String _safeSegment(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return 'rule';
    return cleaned;
  }

  static String _describeDio(DioException e) {
    final status = e.response?.statusCode;
    if (status != null) return '服务器返回 HTTP $status';
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '请求超时';
      default:
        return '网络错误：${e.message ?? e.type.name}';
    }
  }

}

// ==================== 批量下载队列（X 批） ====================

/// 嗅探一集的可播放流（由调用方注入：队列本身不 new 嗅探器，便于单测）。
typedef RuleStreamSniffFn = Future<RuleStream> Function(
  VideoRule rule,
  String episodeUrl,
);

/// 线上嗅探实现：懒建一份 [VideoRuleService]（避免一 import 就 new Dio）。
VideoRuleService? _liveRuleService;

Future<RuleStream> liveRuleSniff(VideoRule rule, String episodeUrl) {
  final service = _liveRuleService ??= VideoRuleService();
  return service.resolveStream(rule, episodeUrl);
}

/// 下载队列的对外状态快照（不可变；每次变化推给监听者）。
class RuleDownloadQueueSnapshot {
  /// 队列是否在跑。
  final bool isRunning;

  /// 当前这批所属的规则 id / 作品名（没在跑时是上一批的）。
  final String ruleId;
  final String workTitle;

  /// 这批要下多少集。
  final int total;

  /// 已处理完多少集（成功 + 已下载跳过 + 失败）。
  final int doneCount;

  /// 成功 / 已下载跳过 / 失败的集数。
  final int succeeded;
  final int skipped;
  final int failed;

  /// 当前第几集（1 基；没有当前集 = 0）。
  final int currentPosition;

  /// 当前集在 `episodes` 里的下标（-1 = 没有）。
  final int currentIndex;

  /// 当前集名字（空 = 没有）。
  final String currentName;

  /// 当前集已收字节 / 该集总字节（总字节未知为 null）。
  final int receivedBytes;
  final int? totalBytes;

  /// 用户是否已点取消（当前集收尾后停下）。
  final bool cancelling;

  const RuleDownloadQueueSnapshot({
    this.isRunning = false,
    this.ruleId = '',
    this.workTitle = '',
    this.total = 0,
    this.doneCount = 0,
    this.succeeded = 0,
    this.skipped = 0,
    this.failed = 0,
    this.currentPosition = 0,
    this.currentIndex = -1,
    this.currentName = '',
    this.receivedBytes = 0,
    this.totalBytes,
    this.cancelling = false,
  });

  /// 当前集字节进度（0~1；总字节未知返回 null）。
  double? get currentFraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    final value = receivedBytes / total;
    return value < 0 ? 0 : (value > 1 ? 1 : value);
  }

  @override
  String toString() => 'RuleDownloadQueueSnapshot(running=$isRunning, '
      '$doneCount/$total, ok=$succeeded, skip=$skipped, fail=$failed)';
}

/// 一批入队任务跑完后的汇总。
class RuleDownloadQueueSummary {
  /// 队列已有任务在跑，本次没排进去。
  final bool busy;

  /// 是否被取消（取消时后面没轮到的集不处理）。
  final bool cancelled;

  final int total;
  final int succeeded;
  final int skipped;
  final int failed;

  const RuleDownloadQueueSummary({
    this.busy = false,
    this.cancelled = false,
    this.total = 0,
    this.succeeded = 0,
    this.skipped = 0,
    this.failed = 0,
  });

  /// 没成功也没跳过的集数（取消后剩下的也算在这里）。
  int get unfinished {
    final n = total - succeeded - skipped - failed;
    return n < 0 ? 0 : n;
  }

  @override
  String toString() => 'RuleDownloadQueueSummary(busy=$busy, '
      'ok=$succeeded, skip=$skipped, fail=$failed, total=$total)';
}

/// 规则的稳定 id（与 `downloadEpisode` / 队列里的口径一致：空 id 由 name 派生）。
String ruleDownloadRuleId(VideoRule rule) => rule.id.trim().isNotEmpty
    ? rule.id.trim()
    : videoRuleIdFor(rule.name);

/// 一条失败集的记录（队列持久化 / 重试提示用）。
class RuleDownloadFailure {
  /// 该集播放页地址。
  final String episodeUrl;

  /// 该集名字。
  final String name;

  /// 失败原因（一句中文；嗅探失败给 `嗅探失败：<分类>`，下载失败给服务层原因）。
  final String message;

  const RuleDownloadFailure({
    required this.episodeUrl,
    required this.name,
    required this.message,
  });

  factory RuleDownloadFailure.fromJson(Map<String, dynamic> json) {
    String str(Object? v) => v is String ? v : '';
    return RuleDownloadFailure(
      episodeUrl: str(json['episodeUrl']),
      name: str(json['name']),
      message: str(json['message']),
    );
  }

  Map<String, dynamic> toJson() => {
        'episodeUrl': episodeUrl,
        'name': name,
        'message': message,
      };
}

/// 未完成批次的持久化快照（shared_preferences 单 key
/// [RuleDownloadQueue.pendingStorageKey]）。
///
/// 字段口径：
/// - [episodes]：入队时的整条线路集列表（每项 `{name, url}`）；
/// - [remaining]：还没跑到的集在 [episodes] 里的**下标**（0 起）；
/// - [doneCount]：本次已处理完的集数（成功 + 跳过 + 失败）；
/// - [failed]：已经失败过的集（地址 / 名字 / 原因）；
/// - [updatedAt]：最后一次进度更新时间。
///
/// 何时写 / 何时删由 [RuleDownloadQueue] 负责：每集跑完写一次，队列正常结束
/// 或取消时删除；只有 App 被杀才会留在 prefs 里，下次进详情页提示「继续下载」。
class RuleDownloadPending {
  final String ruleId;
  final String ruleName;
  final String workTitle;
  final List<RuleEpisodeRef> episodes;
  final List<int> remaining;
  final int doneCount;
  final List<RuleDownloadFailure> failed;
  final DateTime updatedAt;

  const RuleDownloadPending({
    required this.ruleId,
    required this.ruleName,
    required this.workTitle,
    required this.episodes,
    required this.remaining,
    required this.doneCount,
    required this.failed,
    required this.updatedAt,
  });

  /// 是不是一份可恢复的记录（缺 id / 没有集 / 剩余与失败都为空 → 丢弃）。
  bool get isValid =>
      ruleId.trim().isNotEmpty &&
      episodes.isNotEmpty &&
      (remaining.isNotEmpty || failed.isNotEmpty);

  /// 还剩多少集没跑到。
  int get remainingCount => remaining.length;

  /// 已经失败多少集。
  int get failedCount => failed.length;

  /// 「继续下载」要重跑的集下标：没跑到的 + 失败的（按集地址找回下标），
  /// 去重升序。
  List<int> get resumeIndices {
    final out = <int>{};
    for (final i in remaining) {
      if (i >= 0 && i < episodes.length) out.add(i);
    }
    for (final failure in failed) {
      final url = failure.episodeUrl.trim();
      if (url.isEmpty) continue;
      for (var i = 0; i < episodes.length; i++) {
        if (episodes[i].url.trim() == url) {
          out.add(i);
          break;
        }
      }
    }
    final list = out.toList()..sort();
    return list;
  }

  factory RuleDownloadPending.fromJson(Map<String, dynamic> json) {
    String str(Object? v) => v is String ? v : '';
    int intOf(Object? v, [int fallback = 0]) {
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v.trim()) ?? fallback;
      return fallback;
    }

    final rawEpisodes = json['episodes'];
    final episodes = <RuleEpisodeRef>[];
    if (rawEpisodes is List) {
      for (final item in rawEpisodes) {
        if (item is! Map) continue;
        final name = str(item['name']);
        final url = str(item['url']);
        if (url.trim().isEmpty) continue;
        episodes.add(RuleEpisodeRef(name: name, url: url));
      }
    }
    final rawRemaining = json['remaining'];
    final remaining = <int>[];
    if (rawRemaining is List) {
      for (final item in rawRemaining) {
        int index;
        if (item is Map) {
          // 容错：也认「{name,url} 形式」的 remaining（按集地址找回下标）
          final url = str(item['url']).trim();
          index = url.isEmpty
              ? -1
              : episodes.indexWhere((e) => e.url.trim() == url);
        } else {
          index = intOf(item, -1);
        }
        if (index < 0 || index >= episodes.length) continue;
        if (!remaining.contains(index)) remaining.add(index);
      }
    }
    final rawFailed = json['failed'];
    final failed = <RuleDownloadFailure>[];
    if (rawFailed is List) {
      for (final item in rawFailed) {
        if (item is! Map) continue;
        final map = {for (final e in item.entries) e.key.toString(): e.value};
        final failure = RuleDownloadFailure.fromJson(map);
        if (failure.episodeUrl.trim().isEmpty) continue;
        failed.add(failure);
      }
    }
    final updatedRaw = json['updatedAt'];
    final DateTime updatedAt;
    if (updatedRaw is num) {
      updatedAt = DateTime.fromMillisecondsSinceEpoch(updatedRaw.toInt());
    } else {
      updatedAt = DateTime.tryParse(str(updatedRaw)) ??
          DateTime.fromMillisecondsSinceEpoch(0);
    }
    return RuleDownloadPending(
      ruleId: str(json['ruleId']),
      ruleName: str(json['ruleName']),
      workTitle: str(json['workTitle']),
      episodes: episodes,
      remaining: remaining,
      doneCount: intOf(json['doneCount']),
      failed: failed,
      updatedAt: updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'ruleId': ruleId,
        'ruleName': ruleName,
        'workTitle': workTitle,
        'episodes': [
          for (final episode in episodes)
            {'name': episode.name, 'url': episode.url},
        ],
        'remaining': remaining,
        'doneCount': doneCount,
        'failed': [for (final failure in failed) failure.toJson()],
        'updatedAt': updatedAt.toIso8601String(),
      };
}

/// 解析 `rule_download_queue:pending` 的原始串（纯函数；坏数据 / 类型不对回 null）。
///
/// [ruleId] 非空时还要求记录里的 ruleId 与它一致（别的规则的记录不能恢复）。
/// 不合法时返回 null 而不是抛异常 —— 这条 key 可能是旧版本 / 手工改坏的。
RuleDownloadPending? parseRuleDownloadPending(String? raw, {String? ruleId}) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final map = {for (final e in decoded.entries) e.key.toString(): e.value};
    final pending = RuleDownloadPending.fromJson(map);
    if (!pending.isValid) return null;
    final wanted = (ruleId ?? '').trim();
    if (wanted.isNotEmpty && pending.ruleId.trim() != wanted) return null;
    return pending;
  } catch (_) {
    return null;
  }
}

/// 规则源批量下载队列（X 批；Y 批加持久化 / 恢复 / 失败重试）。
///
/// - **全局单例** [RuleDownloadQueue.instance]：入队后不绑定页面 State，
///   离开详情页仍继续下；页面只挂监听读 [snapshot]。
/// - **串行**：一集一集来（嗅探 → 下载 → 下一集），不并发抢带宽；
/// - **已下载跳过**：按 `ruleDownloadEntryId(ruleId, episodeUrl)` 对比索引；
/// - **单集失败不阻塞后续**：失败计数 +1 + 记下失败集（地址 / 名字 / 原因），
///   继续下一集；
/// - [cancel]：给当前集传 `isCancelled`（下载服务自己清理 `.tmp`），剩下的集
///   直接不处理（它们本来也还没建临时文件）；
/// - **进度持久化**：每集跑完写 [pendingStorageKey]、结束时删掉（见文件头）；
/// - **永不抛**：嗅探 / 下载的异常都折成失败计数（下载服务本身也不抛）。
class RuleDownloadQueue {
  RuleDownloadQueue({
    RuleDownloadService? downloads,
    RuleStreamSniffFn? sniff,
    void Function(RuleDownloadQueueSnapshot)? onChanged,
  })  : _downloads = downloads ?? RuleDownloadService.instance,
        _sniff = sniff ?? liveRuleSniff,
        _onChanged = onChanged;

  /// 全局单例（详情页直接用；测试注入自己的实例）。
  static final RuleDownloadQueue instance = RuleDownloadQueue();

  /// 中断批次的持久化 key（shared_preferences 单 key；**不进 Gist**）。
  static const String pendingStorageKey = 'rule_download_queue:pending';

  final RuleDownloadService _downloads;
  final RuleStreamSniffFn _sniff;
  final void Function(RuleDownloadQueueSnapshot)? _onChanged;

  final List<void Function(RuleDownloadQueueSnapshot)> _listeners = [];

  RuleDownloadQueueSnapshot _snapshot = const RuleDownloadQueueSnapshot();
  bool _busy = false;
  bool _cancelRequested = false;
  RuleEpisodeRef? _current;

  // 当前批次（排队时记下，结束后仍保留给 retryFailed 用）
  VideoRule? _batchRule;
  List<RuleEpisodeRef> _batchEpisodes = const [];
  String _batchRuleName = '';
  String _batchWorkTitle = '';

  /// 本批还没跑到的集下标（每跑完一集移掉一个）。
  final List<int> _pendingRemaining = [];

  /// 本批失败记录与对应下标。
  final List<RuleDownloadFailure> _batchFailed = [];
  final List<int> _batchFailedIndices = [];

  /// 上一批（最近结束的那批）的失败集下标（[retryFailed] 读它）。
  List<int> _lastFailedIndices = const [];

  // 内部可变的进度字段（每次变化 [_publish] 成不可变快照）
  String _ruleId = '';
  String _workTitle = '';
  int _total = 0;
  int _done = 0;
  int _succeeded = 0;
  int _skipped = 0;
  int _failed = 0;
  int _position = 0;
  int _currentIndex = -1;
  String _currentName = '';
  int _received = 0;
  int? _totalBytes;

  /// 队列是否在跑。
  bool get isRunning => _busy;

  /// 当前正在下的那一集（不在跑时 null）。
  RuleEpisodeRef? get current => _current;

  /// 已处理完的集数（成功 + 跳过 + 失败）。
  int get doneCount => _snapshot.doneCount;

  /// 这批要下多少集。
  int get total => _snapshot.total;

  /// 失败的集数。
  int get failed => _snapshot.failed;

  /// 最新状态快照（UI 直接读它）。
  RuleDownloadQueueSnapshot get snapshot => _snapshot;

  /// 挂一个状态监听（同一函数重复挂只生效一次）。
  void addListener(void Function(RuleDownloadQueueSnapshot) listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  /// 摘掉监听（页面 dispose 时调用，之后不会再被回调）。
  void removeListener(void Function(RuleDownloadQueueSnapshot) listener) {
    _listeners.remove(listener);
  }

  /// 这批集里已经下载过的下标（只读索引，不入队；详情页「下载整部」确认文案
  /// 统计 M 用）。索引读不出来 / 没下载过 → 空集合。
  Future<Set<int>> downloadedIndices(
    VideoRule rule,
    List<RuleEpisodeRef> episodes,
  ) async {
    final existing = <String>{};
    try {
      for (final e in await _downloads.getAll()) {
        existing.add(e.id);
      }
    } catch (_) {
      return const <int>{};
    }
    if (existing.isEmpty) return const <int>{};
    final ruleId = ruleDownloadRuleId(rule);
    final out = <int>{};
    for (var i = 0; i < episodes.length; i++) {
      if (existing.contains(
          ruleDownloadEntryId(ruleId, episodes[i].url))) {
        out.add(i);
      }
    }
    return out;
  }

  /// 取消当前的批量下载：当前集会被中断并清掉临时目录，剩下的集不再处理。
  void cancel() {
    _cancelRequested = true;
    if (_busy) _publish();
  }

  /// 把一批集排进队列（**调用方 await 它 = 等这批跑完**；页面用
  /// `unawaited` + 监听即可，离开页面不影响队列）。
  ///
  /// - `episodes` 是整条线路的集列表；默认下 `[startIndex, endIndex)` 这段
  ///   连续区间；给了 [selectedIndices] 时按它挑（去重、排序、越界丢掉），
  ///   忽略 `startIndex` / `endIndex`（详情页勾选的是任意多集）；
  /// - [workTitle] 作品名（缺省用规则名）；
  /// - 队列已在跑 → 返回 `busy: true`，不排队、不打断当前这批。
  Future<RuleDownloadQueueSummary> enqueueBatch({
    required VideoRule rule,
    required List<RuleEpisodeRef> episodes,
    int startIndex = 0,
    int? endIndex,
    List<int>? selectedIndices,
    String? workTitle,
  }) async {
    if (_busy) return const RuleDownloadQueueSummary(busy: true);
    final picked = _pickIndices(
      episodes.length,
      startIndex: startIndex,
      endIndex: endIndex,
      selectedIndices: selectedIndices,
    );
    if (picked.isEmpty) return const RuleDownloadQueueSummary();
    final ruleId = ruleDownloadRuleId(rule);
    final title = (workTitle ?? '').trim().isNotEmpty
        ? workTitle!.trim()
        : (rule.name.trim().isEmpty ? ruleId : rule.name.trim());

    _busy = true;
    _cancelRequested = false;
    _current = null;
    _ruleId = ruleId;
    _workTitle = title;
    _total = picked.length;
    _done = 0;
    _succeeded = 0;
    _skipped = 0;
    _failed = 0;
    _position = 0;
    _currentIndex = -1;
    _currentName = '';
    _received = 0;
    _totalBytes = null;
    // 记下这批的上下文（持久化 + retryFailed 都要用）
    _batchRule = rule;
    _batchEpisodes = List<RuleEpisodeRef>.unmodifiable(episodes);
    _batchRuleName = rule.name.trim().isEmpty ? ruleId : rule.name.trim();
    _batchWorkTitle = title;
    _pendingRemaining
      ..clear()
      ..addAll(picked);
    _batchFailed.clear();
    _batchFailedIndices.clear();
    _lastFailedIndices = const [];
    _publish();

    var cancelled = false;
    try {
      // 开跑就落一份 pending：App 在第一集跑完前被杀也能恢复
      await _savePending();
      // 已下载的跳过：读一次索引（后面每集成功都往本地集合里加，不再重读）
      final existing = <String>{};
      try {
        for (final e in await _downloads.getAll()) {
          existing.add(e.id);
        }
      } catch (_) {
        // 索引读不出来就当没有已下载的（最坏重下一遍，不挡批量下载）
      }
      for (var pos = 0; pos < picked.length; pos++) {
        if (_cancelRequested) {
          cancelled = true;
          break;
        }
        final index = picked[pos];
        final episode = episodes[index];
        final entryId = ruleDownloadEntryId(ruleId, episode.url);
        if (existing.contains(entryId)) {
          _skipped++;
          _done++;
          _pendingRemaining.remove(index);
          _publish();
          await _savePending();
          continue;
        }
        _current = episode;
        _position = pos + 1;
        _currentIndex = index;
        _currentName = episode.name;
        _received = 0;
        _totalBytes = null;
        _publish();

        RuleStream stream;
        try {
          stream = await _sniff(rule, episode.url);
        } catch (_) {
          stream = RuleStream.failure('network');
        }
        if (_cancelRequested) {
          cancelled = true;
          break;
        }
        if (!stream.ok) {
          // 嗅探失败：这一集算失败，下一集照常继续
          _failed++;
          _done++;
          _pendingRemaining.remove(index);
          _batchFailed.add(RuleDownloadFailure(
            episodeUrl: episode.url,
            name: episode.name,
            message: '嗅探失败：${stream.error ?? '未知'}',
          ));
          _batchFailedIndices.add(index);
          _publish();
          await _savePending();
          continue;
        }
        RuleDownloadResult result;
        try {
          result = await _downloads.downloadEpisode(
            rule: rule,
            stream: stream,
            title: title,
            episodeName: episode.name,
            episodeUrl: episode.url,
            episodeIndex: index,
            episodes: episodes,
            onProgress: (received, total) {
              _received = received;
              _totalBytes = total;
              _publish();
            },
            isCancelled: () => _cancelRequested,
          );
        } catch (_) {
          // downloadEpisode 契约上永不抛；真抛了也只算这一集失败，不打断队列
          result = RuleDownloadResult.failure('下载失败');
        }
        if (result.ok) {
          _succeeded++;
          _done++;
          existing.add(entryId);
          _pendingRemaining.remove(index);
          _publish();
          await _savePending();
        } else if (result.cancelled) {
          cancelled = true;
          break;
        } else {
          // 下载失败：不阻塞后续集
          _failed++;
          _done++;
          _pendingRemaining.remove(index);
          _batchFailed.add(RuleDownloadFailure(
            episodeUrl: episode.url,
            name: episode.name,
            message: (result.error ?? '').trim().isEmpty
                ? '下载失败'
                : result.error!,
          ));
          _batchFailedIndices.add(index);
          _publish();
          await _savePending();
        }
      }
    } finally {
      _busy = false;
      _cancelRequested = false;
      _current = null;
      _position = 0;
      _currentIndex = -1;
      _currentName = '';
      _received = 0;
      _totalBytes = null;
      // 这一批的失败集留给「重试失败的 M 集」；队列结束（跑完 / 取消）删 pending
      _lastFailedIndices = List<int>.unmodifiable(_batchFailedIndices);
      _publish();
      await _clearPending();
    }
    return RuleDownloadQueueSummary(
      cancelled: cancelled,
      total: picked.length,
      succeeded: _succeeded,
      skipped: _skipped,
      failed: _failed,
    );
  }

  // ==================== 持久化 / 恢复 / 重试（Y 批） ====================

  /// 读取上次中断留下的 pending（[ruleId] 给定时必须匹配）。
  ///
  /// **只读不跑**：恢复与否由页面 / 调用方决定。坏数据 / 读失败 → null。
  Future<RuleDownloadPending?> loadPending(String ruleId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return parseRuleDownloadPending(
        prefs.getString(pendingStorageKey),
        ruleId: ruleId,
      );
    } catch (_) {
      return null;
    }
  }

  /// 删掉 pending（页面「忽略」/ 放弃恢复时用）；失败静默。
  Future<void> clearPending() => _clearPending();

  Future<void> _clearPending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(pendingStorageKey);
    } catch (_) {
      // 清理失败静默
    }
  }

  Future<void> _savePending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final pending = RuleDownloadPending(
        ruleId: _ruleId,
        ruleName: _batchRuleName,
        workTitle: _workTitle,
        episodes: _batchEpisodes,
        remaining: List<int>.of(_pendingRemaining),
        doneCount: _done,
        failed: List<RuleDownloadFailure>.of(_batchFailed),
        updatedAt: DateTime.now(),
      );
      await prefs.setString(pendingStorageKey, jsonEncode(pending.toJson()));
    } catch (_) {
      // 写失败静默：不影响下载主流程
    }
  }

  /// 「继续下载」：读回 pending，把没跑到的 + 失败的集重新排进队列。
  ///
  /// 没有 pending / 规则不匹配 / 没有要跑的集 → 返回空汇总；队列在跑 →
  /// 返回 `busy: true`（不打断当前这批）。
  Future<RuleDownloadQueueSummary> resumePending(VideoRule rule) async {
    if (_busy) return const RuleDownloadQueueSummary(busy: true);
    final pending = await loadPending(ruleDownloadRuleId(rule));
    if (pending == null) return const RuleDownloadQueueSummary();
    final indices = pending.resumeIndices;
    if (indices.isEmpty) return const RuleDownloadQueueSummary();
    return enqueueBatch(
      rule: rule,
      episodes: pending.episodes,
      selectedIndices: indices,
      workTitle: pending.workTitle,
    );
  }

  /// 重试上一批失败的集（队列结束时 SnackBar 的「重试失败的 M 集」）。
  ///
  /// 没有失败集 / 队列在跑 → 返回空汇总（在跑则 `busy: true`）。
  Future<RuleDownloadQueueSummary> retryFailed() async {
    if (_busy) return const RuleDownloadQueueSummary(busy: true);
    final rule = _batchRule;
    final indices = _lastFailedIndices;
    if (rule == null || _batchEpisodes.isEmpty || indices.isEmpty) {
      return const RuleDownloadQueueSummary();
    }
    return enqueueBatch(
      rule: rule,
      episodes: _batchEpisodes,
      selectedIndices: indices,
      workTitle: _batchWorkTitle,
    );
  }

  /// 算出要下的集下标（连续的 [startIndex, endIndex) 或显式 [selectedIndices]）。
  static List<int> _pickIndices(
    int length, {
    int startIndex = 0,
    int? endIndex,
    List<int>? selectedIndices,
  }) {
    if (selectedIndices != null) {
      final seen = <int>{};
      final out = <int>[];
      for (final raw in selectedIndices) {
        if (raw < 0 || raw >= length) continue;
        if (seen.add(raw)) out.add(raw);
      }
      out.sort();
      return out;
    }
    final from = startIndex < 0 ? 0 : (startIndex > length ? length : startIndex);
    final rawEnd = endIndex ?? length;
    final to = rawEnd < from ? from : (rawEnd > length ? length : rawEnd);
    return [for (var i = from; i < to; i++) i];
  }

  void _publish() {
    _snapshot = RuleDownloadQueueSnapshot(
      isRunning: _busy,
      ruleId: _ruleId,
      workTitle: _workTitle,
      total: _total,
      doneCount: _done,
      succeeded: _succeeded,
      skipped: _skipped,
      failed: _failed,
      currentPosition: _position,
      currentIndex: _currentIndex,
      currentName: _currentName,
      receivedBytes: _received,
      totalBytes: _totalBytes,
      cancelling: _cancelRequested,
    );
    final snap = _snapshot;
    _onChanged?.call(snap);
    for (final listener in List.of(_listeners)) {
      try {
        listener(snap);
      } catch (_) {
        // 监听者抛异常不该打断下载
      }
    }
  }
}

/// 解析 m3u8 属性列表（`METHOD=AES-128,URI="key.bin"`；引号内的逗号不切）。
Map<String, String> _parseHlsAttributes(String raw) {
  final out = <String, String>{};
  final re = RegExp(r'([A-Za-z0-9-]+)=("[^"]*"|[^,]*)');
  for (final m in re.allMatches(raw)) {
    var value = (m.group(2) ?? '').trim();
    if (value.length >= 2 &&
        value.startsWith('"') &&
        value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    out[(m.group(1) ?? '').toUpperCase()] = value;
  }
  return out;
}

/// HLS 并发下载的累计进度（多 worker 共享）。
class _HlsProgress {
  int received = 0;
  int total = 0;
  bool unknownTotal = false;
}

class _RuleDownloadCancelled implements Exception {
  const _RuleDownloadCancelled();
}

class _RuleDownloadFailure implements Exception {
  final String message;
  const _RuleDownloadFailure(this.message);
  @override
  String toString() => message;
}
