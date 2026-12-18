/// 弹弹play 开放平台弹幕源客户端（v2.97.0，AB 批）。
///
/// 背景（对齐 Kazumi 的弹幕模块口径）：
/// - 界面三个来源开关（BiliBili / Gamer / 其它聚合）背后只有一个远端接口：
///   弹弹play 开放平台 `https://api.dandanplay.net`：
///   - `GET /api/v2/comment/{episodeId}?withRelated=true&chConvert=0` → 弹幕
///   - `GET /api/v2/search/episodes?anime=<关键词>&v2=true` → 搜番
///   - `GET /api/v2/bangumi/{animeId}` → 分集列表
/// - 鉴权头：`X-AppId` / `X-Timestamp`（秒）/ `X-Signature`，签名 =
///   `base64(sha256(utf8(AppId + Timestamp + path + AppSecret)))`，`path` 是
///   请求路径（不含域名与 query，如 `/api/v2/comment/123`），与 Kazumi
///   `lib/utils/crypto.dart` 的 `generateDandanSignature` 一致。
/// - **凭据由用户自己填写**（secure storage 的 `dandan_app_id` /
///   `dandan_app_secret`），本 App 不内置任何第三方 AppId / AppSecret。
/// - 所有 API 方法**永不抛**：统一折成 [DandanResult]（错误分类：
///   未配置 / 签名失败 401·403 / 限流 429 / 网络 / 无弹幕 / 数据异常），
///   由 UI 直接展示 `message`。日志里绝不打印凭据与签名头。
/// - 弹幕按 episodeId 做内存缓存，避免反复打接口；手动匹配的「媒体键 →
///   episodeId」映射落 SharedPreferences 单 key `dandan:match`（再次进入可直接
///   命中，见 [loadDandanMatch] / [saveDandanMatch]）。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/danmaku.dart';
import 'secure_store.dart';

/// 弹弹play API 域名（与 Kazumi `ApiEndpoints.dandanAPIDomain` 一致）。
const String kDandanBaseUrl = 'https://api.dandanplay.net';

/// 弹幕接口路径前缀（后面拼 episodeId）。
const String kDandanCommentPath = '/api/v2/comment/';

/// 检索番剧路径。
const String kDandanSearchPath = '/api/v2/search/episodes';

/// 番剧分集信息路径前缀（后面拼 animeId）。
const String kDandanBangumiPath = '/api/v2/bangumi/';

/// 未配置凭据时的统一文案（API 层）。
const String kDandanNotConfiguredMessage =
    '请先在设置里填写弹弹play AppId / AppSecret';

/// 引导用户去设置页的文案（播放页入口门禁用）。
const String kDandanGoSettingsMessage =
    '请先在 个人 → 设置 → 弹幕源 填写 AppId / AppSecret';

/// 无弹幕时的统一文案。
const String kDandanNoCommentsMessage = '这一集没有弹幕';

/// 手动匹配映射的 SharedPreferences key：`{媒体键: episodeId}`（JSON 对象）。
const String kDandanMatchPrefsKey = 'dandan:match';

/// 匹配映射最多保留多少条（超限按写入顺序丢最旧的）。
const int kDandanMatchMaxEntries = 300;

/// 弹弹play 错误分类（UI 按它区分文案，不靠解析错误字符串）。
enum DandanErrorKind {
  /// 没有错误。
  none,

  /// 未配置 AppId / AppSecret。
  notConfigured,

  /// 401 / 403：签名校验失败（凭据不对）。
  auth,

  /// 429：请求太频繁。
  rateLimited,

  /// 网络错误 / 其它 HTTP 状态。
  network,

  /// 接口返回了空的弹幕列表。
  noComments,

  /// 响应结构不符合预期（JSON 解析失败 / 缺字段 / 业务错误码）。
  badResponse,
}

/// 统一结果包装：成功带 [data]，失败带 [error] + 可读 [message]。
class DandanResult<T> {
  final T? data;
  final DandanErrorKind error;
  final String message;

  const DandanResult._(this.data, this.error, this.message);

  const DandanResult.ok(T data) : this._(data, DandanErrorKind.none, '');

  const DandanResult.fail(DandanErrorKind error, String message)
      : this._(null, error, message);

  bool get ok => error == DandanErrorKind.none;
}

/// 弹弹play 凭据（用户自填，仅存本机 secure storage）。
class DandanCredentials {
  final String appId;
  final String appSecret;

  const DandanCredentials({required this.appId, required this.appSecret});

  @override
  String toString() => 'DandanCredentials(appId=***, appSecret=***)';
}

/// 搜索命中的番剧条目（`/api/v2/search/episodes` 的 `animes[]`）。
class DandanAnime {
  final int animeId;
  final String animeTitle;
  final String typeDescription;

  /// 集数（响应给 `episodeCount` 或带 `episodes` 列表时取其长度；没有则 0）。
  final int episodeCount;

  const DandanAnime({
    required this.animeId,
    required this.animeTitle,
    this.typeDescription = '',
    this.episodeCount = 0,
  });
}

/// 番剧分集条目（`/api/v2/bangumi/{animeId}` 的 `bangumi.episodes[]`）。
class DandanEpisode {
  final int episodeId;
  final String episodeTitle;

  /// 集号（响应缺 `episodeNumber` 时按列表顺序从 1 起补齐）。
  final int episodeNumber;

  const DandanEpisode({
    required this.episodeId,
    required this.episodeTitle,
    this.episodeNumber = 0,
  });
}

/// 弹弹play 签名纯函数（与 Kazumi `generateDandanSignature` 逐字节一致）：
/// `base64(sha256(utf8(appId + timestamp + path + appSecret)))`。
String dandanSignature({
  required String appId,
  required String appSecret,
  required int timestamp,
  required String path,
}) {
  final data = '$appId$timestamp$path$appSecret';
  final digest = sha256.convert(utf8.encode(data));
  return base64Encode(digest.bytes);
}

/// 读取 `dandan:match` 映射里的 episodeId（读失败 / 坏 JSON / 缺键 → null）。
Future<int?> loadDandanMatch(String mediaKey) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(kDandanMatchPrefsKey);
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    final v = decoded[mediaKey];
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  } catch (_) {
    return null;
  }
}

/// 写入 `dandan:match` 映射（key 为 cid / episodeUrl 派生的媒体键）。
///
/// 超过 [kDandanMatchMaxEntries] 条时丢最旧的（按 JSON 对象写入顺序）；
/// 写失败静默（只是下次要重新匹配一次，不影响播放）。
Future<void> saveDandanMatch(String mediaKey, int episodeId) async {
  if (mediaKey.isEmpty) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final next = <String, int>{};
    final raw = prefs.getString(kDandanMatchPrefsKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final e in decoded.entries) {
            final v = e.value;
            if (v is int) {
              next[e.key.toString()] = v;
            } else if (v is num) {
              next[e.key.toString()] = v.toInt();
            } else if (v is String) {
              final parsed = int.tryParse(v);
              if (parsed != null) next[e.key.toString()] = parsed;
            }
          }
        }
      } catch (_) {
        // 旧数据损坏：忽略，直接以本次为准
      }
    }
    // 已存在的键移到最新（重新插入保序）
    next.remove(mediaKey);
    next[mediaKey] = episodeId;
    while (next.length > kDandanMatchMaxEntries) {
      next.remove(next.keys.first);
    }
    await prefs.setString(kDandanMatchPrefsKey, jsonEncode(next));
  } catch (_) {
    // 写入失败静默
  }
}

/// 弹弹play 客户端：凭据读写 + 搜索 / 分集 / 弹幕 + 内存缓存。
class DandanApi {
  /// secure storage key（与登录态 / GitHub / translate_ 分开）。
  static const String kAppIdKey = 'dandan_app_id';
  static const String kAppSecretKey = 'dandan_app_secret';

  final Dio _dio;
  final FlutterSecureStorage _storage;

  /// 弹幕内存缓存（episodeId → 弹幕列表，升序且不可变）。
  final Map<int, List<Danmaku>> _commentCache = {};

  DandanApi({Dio? dio, FlutterSecureStorage? storage})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
            )),
        // vivo 等国产 ROM 兼容：显式 AndroidOptions（见 services/secure_store.dart）
        _storage = storage ?? createSecureStorage();

  // -------------------------------------------------------------------------
  // 凭据读写（仅本机 secure storage，不内置任何默认值）
  // -------------------------------------------------------------------------

  /// 读取凭据；任一项为空 / 存储异常 → null（未配置）。
  Future<DandanCredentials?> loadCredentials() async {
    try {
      final appId = (await _storage.read(key: kAppIdKey))?.trim() ?? '';
      final appSecret = (await _storage.read(key: kAppSecretKey))?.trim() ?? '';
      if (appId.isEmpty || appSecret.isEmpty) return null;
      return DandanCredentials(appId: appId, appSecret: appSecret);
    } catch (_) {
      return null;
    }
  }

  /// 保存凭据（trim 后写入；任一项空由 UI 拦截，这里按原样存）。
  Future<void> saveCredentials(String appId, String appSecret) async {
    await _storage.write(key: kAppIdKey, value: appId.trim());
    await _storage.write(key: kAppSecretKey, value: appSecret.trim());
  }

  /// 清除凭据（并清掉内存缓存里的弹幕，避免残留）。
  Future<void> clearCredentials() async {
    await _storage.delete(key: kAppIdKey);
    await _storage.delete(key: kAppSecretKey);
    _commentCache.clear();
  }

  /// 是否已配置凭据（两个 key 都非空）。
  Future<bool> hasCredentials() async => (await loadCredentials()) != null;

  /// 清空弹幕内存缓存（测试 / 手动刷新用）。
  void clearCommentsCache() => _commentCache.clear();

  // -------------------------------------------------------------------------
  // 底层请求
  // -------------------------------------------------------------------------

  /// 发一次带签名的 GET，返回解析后的 JSON Map；所有异常折成 [DandanResult]。
  ///
  /// 安全约定：日志只打路径，**绝不**打印 AppId / AppSecret / 签名头。
  Future<DandanResult<Map<String, dynamic>>> _getJson(
    String path, {
    Map<String, dynamic>? query,
  }) async {
    final creds = await loadCredentials();
    if (creds == null) {
      return const DandanResult.fail(
        DandanErrorKind.notConfigured,
        kDandanNotConfiguredMessage,
      );
    }
    final timestamp = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    // 签名 path 是请求路径（不含域名与 query）：用 Uri.parse 归一后的 path，
    // 与 Kazumi 的 `uri.path` 口径一致。
    final uri = Uri.parse('$kDandanBaseUrl$path');
    final signature = dandanSignature(
      appId: creds.appId,
      appSecret: creds.appSecret,
      timestamp: timestamp,
      path: uri.path,
    );
    try {
      final resp = await _dio.get<dynamic>(
        uri.toString(),
        queryParameters: query,
        options: Options(headers: {
          'X-Auth': 1,
          'X-AppId': creds.appId,
          'X-Timestamp': '$timestamp',
          'X-Signature': signature,
        }),
      );
      final data = resp.data;
      if (data is! Map) {
        return const DandanResult.fail(
          DandanErrorKind.badResponse,
          '弹弹play 返回的数据无法解析',
        );
      }
      final map = Map<String, dynamic>.from(data);
      final success = map['success'];
      final code = map['errorCode'];
      if (success == false || (code is num && code != 0)) {
        final msg = (map['errorMessage'] is String)
            ? (map['errorMessage'] as String).trim()
            : '';
        if (success == false && msg.isEmpty && code is num) {
          return DandanResult.fail(
            DandanErrorKind.badResponse,
            '弹弹play 接口返回错误（$code）',
          );
        }
        return DandanResult.fail(
          DandanErrorKind.badResponse,
          msg.isNotEmpty ? msg : '弹弹play 接口返回错误（${code ?? '未知'}）',
        );
      }
      return DandanResult.ok(map);
    } on DioException catch (e) {
      // 响应体不是合法 JSON：Dio 的 JSON 转换器抛 FormatException，归「数据
      // 异常」而不是「网络错误」。
      if (e.error is FormatException) {
        return const DandanResult.fail(
          DandanErrorKind.badResponse,
          '弹弹play 返回的数据无法解析',
        );
      }
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        return const DandanResult.fail(
          DandanErrorKind.auth,
          '弹弹play 签名校验失败，请检查 AppId / AppSecret',
        );
      }
      if (status == 429) {
        return const DandanResult.fail(
          DandanErrorKind.rateLimited,
          '弹弹play 请求太频繁，请稍后再试',
        );
      }
      if (status != null) {
        return DandanResult.fail(
          DandanErrorKind.network,
          '弹弹play 接口返回 HTTP $status，请稍后重试',
        );
      }
      return const DandanResult.fail(
        DandanErrorKind.network,
        '网络错误，请检查网络后重试',
      );
    } on FormatException {
      return const DandanResult.fail(
        DandanErrorKind.badResponse,
        '弹弹play 返回的数据无法解析',
      );
    } catch (_) {
      return const DandanResult.fail(
        DandanErrorKind.network,
        '网络错误，请检查网络后重试',
      );
    }
  }

  // -------------------------------------------------------------------------
  // 三个业务接口
  // -------------------------------------------------------------------------

  /// 搜索番剧（`/api/v2/search/episodes?anime=<关键词>&v2=true`）。
  Future<DandanResult<List<DandanAnime>>> searchEpisodes(String anime) async {
    final keyword = anime.trim();
    if (keyword.isEmpty) return const DandanResult.ok(<DandanAnime>[]);
    final res = await _getJson(
      kDandanSearchPath,
      query: {'anime': keyword, 'v2': 'true'},
    );
    if (!res.ok) return DandanResult.fail(res.error, res.message);
    final raw = res.data!['animes'];
    if (raw == null) return const DandanResult.ok(<DandanAnime>[]);
    if (raw is! List) {
      return const DandanResult.fail(
        DandanErrorKind.badResponse,
        '弹弹play 返回的数据无法解析',
      );
    }
    final out = <DandanAnime>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = _asInt(item['animeId']);
      if (id == null) continue;
      final title = (item['animeTitle'] is String)
          ? (item['animeTitle'] as String).trim()
          : '';
      final typeDesc = (item['typeDescription'] is String)
          ? (item['typeDescription'] as String).trim()
          : '';
      var count = _asInt(item['episodeCount']) ?? 0;
      final eps = item['episodes'];
      if (count <= 0 && eps is List) count = eps.length;
      out.add(DandanAnime(
        animeId: id,
        animeTitle: title.isEmpty ? '未命名番剧' : title,
        typeDescription: typeDesc,
        episodeCount: count < 0 ? 0 : count,
      ));
    }
    return DandanResult.ok(out);
  }

  /// 取番剧分集列表（`/api/v2/bangumi/{animeId}` 的 `bangumi.episodes[]`）。
  Future<DandanResult<List<DandanEpisode>>> fetchBangumiEpisodes(
    int animeId,
  ) async {
    if (animeId <= 0) return const DandanResult.ok(<DandanEpisode>[]);
    final res = await _getJson('$kDandanBangumiPath$animeId');
    if (!res.ok) return DandanResult.fail(res.error, res.message);
    final bangumi = res.data!['bangumi'];
    if (bangumi is! Map) {
      return const DandanResult.fail(
        DandanErrorKind.badResponse,
        '弹弹play 返回的数据无法解析',
      );
    }
    final raw = bangumi['episodes'];
    if (raw == null) return const DandanResult.ok(<DandanEpisode>[]);
    if (raw is! List) {
      return const DandanResult.fail(
        DandanErrorKind.badResponse,
        '弹弹play 返回的数据无法解析',
      );
    }
    final out = <DandanEpisode>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map) continue;
      final id = _asInt(item['episodeId']);
      if (id == null) continue;
      final title = (item['episodeTitle'] is String)
          ? (item['episodeTitle'] as String).trim()
          : '';
      final number = _asInt(item['episodeNumber']) ?? (i + 1);
      out.add(DandanEpisode(
        episodeId: id,
        episodeTitle: title.isEmpty ? '第 $number 集' : title,
        episodeNumber: number,
      ));
    }
    return DandanResult.ok(out);
  }

  /// 取某一集的弹幕（`/api/v2/comment/{episodeId}`）。
  ///
  /// - 命中内存缓存 → 直接返回，不打接口；
  /// - 响应里没有可用弹幕 → `noComments`（文案「这一集没有弹幕」）；
  /// - 其它错误按 [DandanErrorKind] 分类，**永不抛**。
  Future<DandanResult<List<Danmaku>>> fetchEpisodeComments(
    int episodeId, {
    int chConvert = 0,
  }) async {
    final cached = _commentCache[episodeId];
    if (cached != null) {
      return DandanResult.ok(cached);
    }
    final res = await _getJson(
      '$kDandanCommentPath$episodeId',
      query: {'withRelated': 'true', 'chConvert': '$chConvert'},
    );
    if (!res.ok) return DandanResult.fail(res.error, res.message);
    final rawComments = res.data!['comments'];
    if (rawComments is! List) {
      return const DandanResult.fail(
        DandanErrorKind.badResponse,
        '弹弹play 返回的数据无法解析',
      );
    }
    final list = parseDandanComments(jsonEncode(res.data!));
    if (list.isEmpty) {
      return const DandanResult.fail(
        DandanErrorKind.noComments,
        kDandanNoCommentsMessage,
      );
    }
    final frozen = List<Danmaku>.unmodifiable(list);
    _commentCache[episodeId] = frozen;
    return DandanResult.ok(frozen);
  }
}

/// JSON 数字 / 数字字符串容错转 int（脏数据返回 null）。
int? _asInt(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim());
  return null;
}
