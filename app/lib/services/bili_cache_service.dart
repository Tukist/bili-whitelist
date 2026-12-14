/// 「B 站安卓客户端下载的缓存视频」扫描 + 播放 + 删除服务（v2.80.0 / v2.81.0）。
///
/// 对应原生 `BiliCachePlugin.kt`（MethodChannel `bili_whitelist/bili_cache`）。
/// 用户选一个目录 → 原生递归扫出所有**含 `entry.json` 的目录** → 每条的
/// `video.m4s` / `audio.m4s` / `danmaku.xml` 以 `content://` URI 回传（大文件
/// **一个字节都不拷**，靠 SAF 的持久化读权限 + media3 的 `ContentDataSource`）。
///
/// ## 为什么是目录树，而不是「自动找 B 站缓存」
/// `Android/data/tv.danmaku.bili/` 从 Android 11 起**任何 App 都读不到**
/// （`MANAGE_EXTERNAL_STORAGE` 也不行，官方明确排除 `Android/data`）；
/// `ACTION_OPEN_DOCUMENT_TREE` 也不允许把 `Android/data` 选成根。所以只能让
/// 用户把缓存复制到 `Download/<子目录>/`（或 `adb pull` 出来再拷进手机），
/// 再自己选那个子目录。空态文案把这个前提写清楚，别让用户以为 App 坏了。
///
/// ## 删除（v2.81.0）
/// 页面里能删「这一集」（`c_<cid>` 目录）与「整个视频」（avid 目录），两条都
/// 走同一个原生入口 `deleteEntries(dirUris)`：原生递归删子项再删目录，并且
/// **只认本次扫描见过的目录**（白名单）。SAF 授权默认只读，所以 v2.81.0 的
/// `pickDir` 同时要写权限；旧版本授过只读权限的目录会回 `NO_WRITE_PERMISSION`，
/// 提示用户重新选目录（**不能**显示成已删除）。
///
/// ## 旧数据（v2.82.0）
/// `bili_cache:last_scan` 现在带 `schema`（当前 [BiliCacheStore.lastScanSchema]）。
/// v2.80.0 写的数据没有版本号、条目里也没有删除入口 —— 页面读到会**自动重扫
/// 一次**再渲染，而不是让用户对着一个没有删除按钮的列表自己想到「重扫」。
///
/// ## 删除前播种白名单（v2.83.0）
/// 原生白名单是**内存**的：App 重启后是空的，v2.81.0 会在第一次删除时把整棵树
/// 重扫一遍补建（几百条缓存 = 上千次 query，用户看到的是「删一个视频要转好几
/// 秒」）。现在页面进页面 / 删除前调 [BiliCacheService.seedAllowedDeleteUris]
/// 把 `last_scan` 里的每个 `entryDirUri` / `groupDirUri` 一次性播种进去，
/// 正常路径不再触发补扫。播种**不降低安全检查**：原生仍校验 URI 属于同一棵
/// 授权树、删除时仍由 provider 判写权限。
///
/// ## 约定（与 `file_import_service.dart` 同一套）
/// - **永不抛到界面**：所有异常折成一句中文（[BiliCachePickResult.error] /
///   [BiliCacheScanResult.error] / [BiliCacheDeleteResult.error]），原生错误码
///   → 中文只在本文件 [BiliCacheService.messageForError] 映射一处；
/// - **不新增权限**：SAF 授权本身就是权限；
/// - 取消 ≠ 失败：用户按返回键时 `pickDir()` 返回 `null`，调用方什么都不做。
///
/// ## 纯函数
/// [parseBiliEntry] 是 B 站 `entry.json` → [BiliCacheEntry] 的唯一实现（可单测，
/// 不碰通道）。字段缺失一律容错：真实缓存里 `page_data.part` / `title` /
/// `page_data.cid` 都可能缺（老版本 / 第三方缓存），缺了就用目录名兜底。
/// [remainingAfterDelete] 是「删完该从列表里摘掉哪些条目」的唯一实现。
/// [remainingAfterDeleteDirs] 是它的批量版（多选删除用，v2.83.0）。
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一条本地缓存视频（一个 `c_<cid>` 目录）。
class BiliCacheEntry {
  /// 视频标题（`entry.json` 的 `title`；缺 → `page_data.part`；再缺 → 目录名）。
  final String title;

  /// UP 主名（`owner_name`；缺 → 空串）。
  final String upName;

  /// 封面 URL（`cover`，通常是 `http://i2.hdslb.com/...`；缺 → 空串）。
  final String cover;

  /// BV 号（缺 → 空串）。
  final String bvid;

  /// AV 号（`avid`；缺 → 0）。音频/历史上报会用到，播放本身不依赖它。
  final int avid;

  /// 该分 P 的 cid。优先 `page_data.cid`，缺了从目录名 `c_<cid>` 里抠。
  final int cid;

  /// 分 P 标题（`page_data.part`；缺 → 空串）。
  final String part;

  /// 时长（毫秒；`total_time_milli`）。
  final int durationMs;

  /// 分 P 下标（**0 基**）：`page_data.page`（1 基）减一，缺 → 0。
  final int pageIndex;

  /// 清晰度文案（`quality_pithy_description`，如 `1080P`；缺 → 空串）。
  /// 只用于列表展示，不参与取流（本地文件就是那一份）。
  final String quality;

  /// 视频轨 URI（`content://…/video.m4s`）。**必有**。
  final String videoUri;

  /// 音频轨 URI（`content://…/audio.m4s`）；老缓存 / 只有视频轨时为 null。
  final String? audioUri;

  /// 弹幕 XML 的 URI（`danmaku.xml`）；没有弹幕时为 null。
  final String? danmakuUri;

  /// 缓存目录名（`c_164041745`）——cid 兜底与调试用。
  final String dirName;

  /// 这一集目录（`c_<cid>`）的 documentUri（v2.81.0）。
  ///
  /// **null = 不能删这一集**：删除只认扫描结果里的目录（原生侧维护白名单）。
  /// 老版本存下的 `bili_cache:last_scan` 里没有这个字段，页面读到会**自动重扫**
  /// 一次把它补齐（v2.82.0，见 [CachedBiliScan.needsUpgrade]）；重扫失败时
  /// ⋮ 仍然渲染，点了给「先重新扫描」的提示。
  final String? entryDirUri;

  /// 整个视频目录（avid）的 documentUri（v2.81.0）；null = 只能删单集。
  final String? groupDirUri;

  const BiliCacheEntry({
    required this.title,
    required this.upName,
    required this.cover,
    required this.bvid,
    required this.avid,
    required this.cid,
    required this.part,
    required this.durationMs,
    required this.pageIndex,
    required this.quality,
    required this.videoUri,
    required this.audioUri,
    required this.danmakuUri,
    required this.dirName,
    this.entryDirUri,
    this.groupDirUri,
  });

  /// 能不能删这一集（老缓存数据没有 `entryDirUri` → 不能）。
  bool get canDelete => entryDirUri != null && entryDirUri!.isNotEmpty;

  /// 能不能删整个视频（单集删除之外的那个动作）。
  bool get canDeleteGroup => groupDirUri != null && groupDirUri!.isNotEmpty;

  /// 时长（秒，向上取整；播放页/列表都用秒）。
  int get durationSec => (durationMs / 1000).ceil();

  /// 列表副标题：`UP · 时长 · 1080P`（缺哪段跳哪段，全缺则空串）。
  String get metaLine => [
        upName,
        durationMs > 0 ? _fmtDuration(durationSec) : '',
        quality,
      ].where((s) => s.isNotEmpty).join(' · ');

  Map<String, dynamic> toJson() => {
        'title': title,
        'upName': upName,
        'cover': cover,
        'bvid': bvid,
        'avid': avid,
        'cid': cid,
        'part': part,
        'durationMs': durationMs,
        'pageIndex': pageIndex,
        'quality': quality,
        'videoUri': videoUri,
        'audioUri': audioUri,
        'danmakuUri': danmakuUri,
        'dirName': dirName,
        'entryDirUri': entryDirUri,
        'groupDirUri': groupDirUri,
      };

  /// 从 prefs 里的 JSON 还原（脏数据返回 null，调用方跳过）。
  static BiliCacheEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final videoUri = raw['videoUri'];
    if (videoUri is! String || videoUri.isEmpty) return null;
    int asInt(Object? v) => v is num ? v.toInt() : 0;
    String asStr(Object? v) => v is String ? v : '';
    String? asStrOrNull(Object? v) =>
        (v is String && v.isNotEmpty) ? v : null;
    return BiliCacheEntry(
      title: asStr(raw['title']),
      upName: asStr(raw['upName']),
      cover: asStr(raw['cover']),
      bvid: asStr(raw['bvid']),
      avid: asInt(raw['avid']),
      cid: asInt(raw['cid']),
      part: asStr(raw['part']),
      durationMs: asInt(raw['durationMs']),
      pageIndex: asInt(raw['pageIndex']),
      quality: asStr(raw['quality']),
      videoUri: videoUri,
      audioUri: asStrOrNull(raw['audioUri']),
      danmakuUri: asStrOrNull(raw['danmakuUri']),
      dirName: asStr(raw['dirName']),
      entryDirUri: asStrOrNull(raw['entryDirUri']),
      groupDirUri: asStrOrNull(raw['groupDirUri']),
    );
  }

  @override
  String toString() => 'BiliCacheEntry($dirName, $title, cid=$cid)';
}

/// 秒 → `12:34` / `1:02:03`（与 `widgets/video_tile.dart` 的 [fmtDuration] 同口径）。
///
/// 这里复制一份是**分层**需要：服务层不该 import widgets / 页面（那会让纯数据
/// 模型被 UI 层拖着走，单测也要铺整棵 Widget 树）。代价是两处各一份格式化函数，
/// 口径由这条注释钉住。
String _fmtDuration(int seconds) {
  if (seconds < 0) return '?';
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  return h > 0
      ? '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}'
      : '$m:${s.toString().padLeft(2, '0')}';
}

/// 解析一条 B 站缓存条目（**纯函数**，不碰通道、不碰 IO）。
///
/// [json] 是 `entry.json` 原文；[videoUri] 是原生扫出来的视频轨（**必填**，
/// 没有它这条没法播 → 返回 null）；[audioUri] / [danmakuUri] 可空；
/// [dirName] 是 `c_<cid>` 目录名，用于 cid 兜底与标题兜底；
/// [entryDirUri] / [groupDirUri] 是 v2.81.0 的删除入口（老数据没有 → 保持 null，
/// 条目照常可播，只是不能删）。
///
/// 容错口径：
/// - 脏 JSON / 顶层不是对象 / `videoUri` 为空 → **null**（跳过这一条）；
/// - `title` 空 → `page_data.part` → 目录名（目录名再空 → `'未命名缓存'`）；
/// - `cid` 优先 `page_data.cid`，缺/≤0 时从 `dirName` 的 `c_<数字>` 里抠；
/// - `durationMs` 取 `total_time_milli`（缺 → 0，列表里就不显示时长）；
/// - `pageIndex` = `page_data.page` - 1（1 基 → 0 基），缺 → 0，负数夹到 0。
BiliCacheEntry? parseBiliEntry(
  String json, {
  required String videoUri,
  String? audioUri,
  String? danmakuUri,
  required String dirName,
  String? entryDirUri,
  String? groupDirUri,
}) {
  if (videoUri.trim().isEmpty) return null;
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final map = decoded;

  String str(String key) {
    final v = map[key];
    return v is String ? v.trim() : '';
  }

  int number(String key) {
    final v = map[key];
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? 0;
    return 0;
  }

  final pageData = map['page_data'];
  final page = pageData is Map ? pageData : const {};

  String pageStr(String key) {
    final v = page[key];
    return v is String ? v.trim() : '';
  }

  int pageNum(String key) {
    final v = page[key];
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim()) ?? 0;
    return 0;
  }

  final part = pageStr('part');
  final title = str('title').isNotEmpty
      ? str('title')
      : (part.isNotEmpty ? part : (dirName.isNotEmpty ? dirName : '未命名缓存'));

  var cid = pageNum('cid');
  if (cid <= 0) cid = _cidFromDirName(dirName);

  final pageNo = pageNum('page');
  final pageIndex = pageNo > 0 ? pageNo - 1 : 0;

  return BiliCacheEntry(
    title: title,
    upName: str('owner_name'),
    cover: str('cover'),
    bvid: str('bvid'),
    avid: number('avid'),
    cid: cid,
    part: part,
    durationMs: number('total_time_milli'),
    pageIndex: pageIndex,
    quality: str('quality_pithy_description'),
    videoUri: videoUri,
    audioUri: (audioUri != null && audioUri.isNotEmpty) ? audioUri : null,
    danmakuUri: (danmakuUri != null && danmakuUri.isNotEmpty) ? danmakuUri : null,
    dirName: dirName,
    entryDirUri:
        (entryDirUri != null && entryDirUri.isNotEmpty) ? entryDirUri : null,
    groupDirUri:
        (groupDirUri != null && groupDirUri.isNotEmpty) ? groupDirUri : null,
  );
}

/// 从 `c_164041745` 这样的目录名里抠 cid；抠不到返回 0。
int _cidFromDirName(String dirName) {
  final m = RegExp(r'^c_(\d+)$').firstMatch(dirName.trim());
  if (m == null) return 0;
  return int.tryParse(m.group(1) ?? '') ?? 0;
}

/// 选目录的结果（成功 / 取消 / 失败三态互斥）。
class BiliCachePickResult {
  final String? treeUri;
  final String? displayName;
  final String? error;

  const BiliCachePickResult({this.treeUri, this.displayName, this.error});

  const BiliCachePickResult.cancelled() : this();

  bool get isCancelled => treeUri == null && error == null;

  bool get isOk => treeUri != null && error == null;
}

/// 扫描结果。
class BiliCacheScanResult {
  final List<BiliCacheEntry> entries;

  /// 是否因为上限（500 条 / 目录太多）被截断。
  final bool truncated;

  /// 面向用户的中文错误（null = 没出错）。
  final String? error;

  const BiliCacheScanResult({
    this.entries = const [],
    this.truncated = false,
    this.error,
  });

  bool get isOk => error == null;
}

/// 一条删除失败（按目录粒度，v2.81.0）。
class BiliCacheDeleteFailure {
  /// 失败的是哪个目录（`c_*` 或 avid）——页面用它把原因对回到具体那一集。
  final String uri;

  /// 原生错误码（`NO_WRITE_PERMISSION` / `NOT_ALLOWED` / `NOT_SUPPORTED` /
  /// `PARTIAL` …）。保留原始码是为了让页面能按类型区别对待（例如 PARTIAL
  /// 意味着「已经删了一半」，条目要当成不可用）。
  final String code;

  /// 已经映射好的中文原因，可直接展示。
  final String message;

  const BiliCacheDeleteFailure({
    required this.uri,
    required this.code,
    required this.message,
  });
}

/// 删除结果（v2.81.0）。
///
/// [deletedCount] 只算**真的删掉**的目录数，失败的不计入；[error] 非空表示
/// 整次调用没走通（通道异常），此时 [deletedCount] 一定是 0。
class BiliCacheDeleteResult {
  final int deletedCount;

  /// 释放的字节数（原生按 provider 声明的 `COLUMN_SIZE` 累加；拿不到就是 0）。
  final int freedBytes;

  final List<BiliCacheDeleteFailure> failures;

  /// 有目录只删掉了一部分（超过 3000 个文件 / 层级过深，被中止）。
  final bool partial;

  /// 整次调用失败的中文原因（null = 调通了）。
  final String? error;

  const BiliCacheDeleteResult({
    this.deletedCount = 0,
    this.freedBytes = 0,
    this.failures = const [],
    this.partial = false,
    this.error,
  });

  bool get isOk => error == null;

  bool get hasFailures => failures.isNotEmpty;

  /// 某个目录是不是「删了一半」——页面据此决定要不要把条目从列表摘掉。
  bool isPartial(String uri) =>
      partial || failures.any((f) => f.code == 'PARTIAL' && f.uri == uri);
}

/// 删除成功后该从列表里摘掉哪些条目（**纯函数**，单测直接调）。
///
/// - 单集删除按 [entryDirUri] 匹配（`c_<cid>` 目录唯一）；
/// - 整组删除按 [groupDirUri] 匹配；组里某一集缺 `groupDirUri`（老数据）时，
///   再按「entryDirUri 在这个组目录里面」兜一次 —— 只看 `groupDirUri != null`
///   会让那些条目在整组删完后还挂在列表上（点进去文件已经没了）。
/// - 两个都不给 → 原样返回（不误删）。
List<BiliCacheEntry> remainingAfterDelete(
  List<BiliCacheEntry> entries, {
  String? entryDirUri,
  String? groupDirUri,
}) {
  if (entryDirUri == null && groupDirUri == null) return List.of(entries);
  return [
    for (final e in entries)
      if (!(entryDirUri != null && e.entryDirUri == entryDirUri) &&
          !(groupDirUri != null &&
              (e.groupDirUri == groupDirUri ||
                  (e.entryDirUri != null &&
                      _insideDir(e.entryDirUri!, groupDirUri)))))
        e,
  ];
}

/// [child] 是不是在 [dir] 里面（document URI 的 docId 是 URL 编码的，两种
/// 分隔符都要认；相等也算——删的就是它自己）。
bool _insideDir(String child, String dir) =>
    child == dir || child.startsWith('$dir/') || child.startsWith('$dir%2F');

/// 一次批量删除该从列表里摘掉哪些条目（**纯函数**，v2.83.0）。
///
/// 与 [remainingAfterDelete] 的区别：那个是「删一集 / 删一整组」的单目标版，
/// 这个是「多选一批目录、一次通道调用」的版本 —— 原生只回 `deleted` 计数和
/// 失败列表，成功的是**哪些目录**要靠「目标 − 硬失败」推出来（`PARTIAL` 不算
/// 硬失败：文件已经删了一半，条目留着点进去必然打不开）。
///
/// 匹配规则与 [remainingAfterDelete] 一致：条目自己的目录、或它所属的组目录
/// 落在被删目录（含其子孙）里 → 摘掉。整组删时子孙条目自然一起没了。
List<BiliCacheEntry> remainingAfterDeleteDirs(
  List<BiliCacheEntry> entries, {
  required List<String> targets,
  required BiliCacheDeleteResult result,
}) {
  if (!result.isOk) return entries;
  final hardFailed = <String>{
    for (final f in result.failures)
      if (f.code != 'PARTIAL') f.uri,
  };
  final removed = [
    for (final t in targets)
      if (t.isNotEmpty && !hardFailed.contains(t)) t,
  ];
  if (removed.isEmpty) return entries;

  bool hit(String? uri) {
    if (uri == null || uri.isEmpty) return false;
    for (final dir in removed) {
      if (_insideDir(uri, dir)) return true;
    }
    return false;
  }

  return [
    for (final e in entries)
      if (!hit(e.entryDirUri) && !hit(e.groupDirUri)) e,
  ];
}

/// 一次删除要播种给原生的目录 URI（**纯函数**，去重、只留 `content://`）。
///
/// 播种的用途只有一个：让原生白名单在 App 重启后**不靠重扫**就完整，从而把
/// 「第一次删除先扫一遍整棵目录树」这条慢路径从常态里去掉。上限
/// [kBiliCacheMaxSeedUris] 与原生 `MAX_SEEDED_URIS` 对齐。
List<String> deletableUrisOf(Iterable<BiliCacheEntry> entries) {
  final out = <String>{};
  for (final e in entries) {
    for (final uri in [e.entryDirUri, e.groupDirUri]) {
      if (uri == null || uri.isEmpty) continue;
      if (!uri.startsWith('content://')) continue;
      if (out.length >= kBiliCacheMaxSeedUris) return out.toList(growable: false);
      out.add(uri);
    }
  }
  return out.toList(growable: false);
}

/// 单次最多播种多少条目录 URI（与原生 `BiliCachePlugin.MAX_SEEDED_URIS` 一致）。
const int kBiliCacheMaxSeedUris = 2000;

/// 单次扫描最多接受多少条（与原生 `BiliCachePlugin.MAX_ENTRIES` 一致）。
const int kBiliCacheMaxEntries = 500;

/// 弹幕 XML 的读取上限（与原生 `MAX_TEXT_BYTES` 一致）。
const int kBiliCacheMaxTextBytes = 8 * 1024 * 1024;

/// 通道封装。**永不抛**。
class BiliCacheService {
  static const MethodChannel channel = MethodChannel('bili_whitelist/bili_cache');

  /// 上次扫描结果的存储（**删除收尾要写回**，见 [applyDelete]）。
  ///
  /// 做成字段是为了测试能注入假 store：widget / service 测试里真 prefs 会被
  /// mock，但断言「删完写回了哪几条」需要看得见的替身。
  final BiliCacheStore store;

  const BiliCacheService({this.store = const BiliCacheStore()});

  /// 拉起系统目录选择器（SAF 目录树），拿到持久化读权限。
  Future<BiliCachePickResult> pickDir() async {
    Object? raw;
    try {
      raw = await channel.invokeMethod<Object?>('pickDir');
    } on PlatformException catch (e) {
      return BiliCachePickResult(error: messageForError(e.code, e.message));
    } on MissingPluginException {
      return const BiliCachePickResult(error: '当前版本不支持选择缓存目录');
    } catch (_) {
      return const BiliCachePickResult(error: '选择目录失败，请重试');
    }
    if (raw == null) return const BiliCachePickResult.cancelled();
    if (raw is! Map) {
      return const BiliCachePickResult(error: '选择目录失败：返回的数据不对');
    }
    final uri = raw['treeUri'];
    if (uri is! String || uri.isEmpty) {
      return const BiliCachePickResult(error: '选择目录失败：没拿到目录地址');
    }
    final name = raw['displayName'];
    return BiliCachePickResult(
      treeUri: uri,
      displayName: (name is String && name.isNotEmpty) ? name : '已选目录',
    );
  }

  /// 递归扫描目录树，返回里面所有缓存视频条目。
  Future<BiliCacheScanResult> scan(String treeUri) async {
    if (treeUri.isEmpty) {
      return const BiliCacheScanResult(error: '还没有选择缓存目录');
    }
    Object? raw;
    try {
      raw = await channel.invokeMethod<Object?>('scan', {'treeUri': treeUri});
    } on PlatformException catch (e) {
      return BiliCacheScanResult(error: messageForError(e.code, e.message));
    } on MissingPluginException {
      return const BiliCacheScanResult(error: '当前版本不支持扫描缓存目录');
    } catch (_) {
      return const BiliCacheScanResult(error: '扫描失败，请重试');
    }
    if (raw is! Map) {
      return const BiliCacheScanResult(error: '扫描失败：返回的数据不对');
    }
    final items = raw['items'];
    if (items is! List) {
      return const BiliCacheScanResult(error: '扫描失败：返回的数据不对');
    }
    final entries = <BiliCacheEntry>[];
    for (final item in items) {
      if (entries.length >= kBiliCacheMaxEntries) break;
      if (item is! Map) continue;
      final videoUri = item['videoUri'];
      if (videoUri is! String || videoUri.isEmpty) continue;
      final entryJson = item['entryJson'];
      final parsed = parseBiliEntry(
        entryJson is String ? entryJson : '',
        videoUri: videoUri,
        audioUri: item['audioUri'] as String?,
        danmakuUri: item['danmakuUri'] as String?,
        dirName: (item['dirName'] as String?) ?? '',
        entryDirUri: item['entryDirUri'] as String?,
        groupDirUri: item['groupDirUri'] as String?,
      );
      // 单条坏数据只跳这条：整次扫描不能因为一个 entry.json 坏掉就空手而归
      if (parsed != null) entries.add(parsed);
    }
    return BiliCacheScanResult(
      entries: entries,
      // truncated 只看「原生因为上限停了」或「Dart 侧被 500 条截了」——
      // 不能拿「跳过了几条坏数据」冒充截断（那是两件事）
      truncated:
          raw['truncated'] == true || items.length > kBiliCacheMaxEntries,
    );
  }

  /// 删除一集（`c_<cid>` 目录，连同 video / audio / entry.json / danmaku.xml）。
  ///
  /// 条目没有 [BiliCacheEntry.entryDirUri]（老缓存数据）时直接给一句可操作的
  /// 提示，不去猜目录地址 —— 删除只认扫描结果，猜出来的路径不该被删。
  Future<BiliCacheDeleteResult> deleteEntry(BiliCacheEntry entry) {
    final uri = entry.entryDirUri;
    if (uri == null || uri.isEmpty) {
      return Future.value(
        const BiliCacheDeleteResult(error: '这条缓存没有删除入口，先「重新扫描」再试'),
      );
    }
    return deleteDirs([uri]);
  }

  /// 删除整个视频（avid 目录，含**全部分 P**）。
  ///
  /// 参数是组目录 URI（组里任一条目的 [BiliCacheEntry.groupDirUri]），不是
  /// bvid：bvid 只用于归组，服务层不持有列表；把删除目标显式传进来，目标就
  /// 不会因为「归组规则改了」而漂移。
  Future<BiliCacheDeleteResult> deleteGroup(String? groupDirUri) {
    if (groupDirUri == null || groupDirUri.isEmpty) {
      return Future.value(
        const BiliCacheDeleteResult(error: '这个视频没有可删除的目录，先「重新扫描」再试'),
      );
    }
    return deleteDirs([groupDirUri]);
  }

  /// 删除若干目录（原生递归删子项，失败按目录粒度带回）。
  ///
  /// **一次通道调用传全部目标**（v2.83.0）：多选删 10 集时逐个调用就是 10 次
  /// 跨线程往返 + 10 次原生队列排队；一次传完原生在同一个 worker 上顺着删，
  /// 调用方只等一次结果。
  Future<BiliCacheDeleteResult> deleteDirs(List<String> dirUris) async {
    final targets = dirUris.where((u) => u.isNotEmpty).toList(growable: false);
    if (targets.isEmpty) return const BiliCacheDeleteResult();
    Object? raw;
    try {
      raw = await channel.invokeMethod<Object?>(
        'deleteEntries',
        {'dirUris': targets},
      );
    } on PlatformException catch (e) {
      return BiliCacheDeleteResult(error: messageForError(e.code, e.message));
    } on MissingPluginException {
      return const BiliCacheDeleteResult(error: '当前版本不支持删除缓存');
    } catch (_) {
      return const BiliCacheDeleteResult(error: '删除失败，请重试');
    }
    if (raw is! Map) {
      return const BiliCacheDeleteResult(error: '删除失败：返回的数据不对');
    }
    final failures = <BiliCacheDeleteFailure>[];
    final rawFailed = raw['failed'];
    if (rawFailed is List) {
      for (final f in rawFailed) {
        if (f is! Map) continue;
        final uri = f['uri'];
        final code = f['code'];
        final detail = f['message'];
        final codeStr = code is String && code.isNotEmpty ? code : 'DELETE_FAILED';
        failures.add(
          BiliCacheDeleteFailure(
            uri: uri is String ? uri : '',
            code: codeStr,
            message: messageForError(codeStr, detail is String ? detail : null),
          ),
        );
      }
    }
    final deleted = raw['deleted'];
    final freed = raw['freedBytes'];
    return BiliCacheDeleteResult(
      deletedCount: deleted is num ? deleted.toInt() : 0,
      freedBytes: freed is num ? freed.toInt() : 0,
      failures: failures,
      partial: raw['partial'] == true,
    );
  }

  /// 把列表里的可删目录一次性播种给原生（v2.83.0）。
  ///
  /// 调用点：页面进页面拿到 `last_scan` 之后、以及每次删除之前。播种是纯内存
  /// 操作（原生只是往一个 `Set` 里加），一次通道调用、几百条也是毫秒级。
  ///
  /// **失败不影响任何流程**：老版本 App / 通道没实现时返回 0，删除时原生自己
  /// 会重扫补建（慢，但能删）。
  Future<int> seedAllowedDeleteUris(List<String> dirUris) async {
    final accepted = <String>{};
    for (final raw in dirUris) {
      final uri = raw.trim();
      if (uri.isEmpty || !uri.startsWith('content://')) continue;
      if (accepted.length >= kBiliCacheMaxSeedUris) break;
      accepted.add(uri);
    }
    if (accepted.isEmpty) return 0;
    try {
      final raw = await channel.invokeMethod<Object?>(
        'seedAllowedDeleteUris',
        {'dirUris': accepted.toList(growable: false)},
      );
      return raw is num ? raw.toInt() : accepted.length;
    } catch (_) {
      return 0;
    }
  }

  /// 批量删除的收尾：算剩余列表 + 刷新 `bili_cache:last_scan`（v2.83.0）。
  ///
  /// 与 [applyDelete] 同一套口径，区别是目标是一批目录（多选删除），且「哪些
  /// 目录删掉了」由 [remainingAfterDeleteDirs] 从「目标 − 硬失败」推出来。
  /// 一条都没摘掉（整次失败 / 全都是硬失败）时原样返回，**不写缓存**。
  Future<List<BiliCacheEntry>> applyDeleteDirs({
    required List<BiliCacheEntry> entries,
    required BiliCacheDeleteResult result,
    required String treeUri,
    required String dirName,
    bool truncated = false,
    required List<String> dirUris,
  }) async {
    if (!result.isOk) return entries;
    final remaining = remainingAfterDeleteDirs(
      entries,
      targets: dirUris,
      result: result,
    );
    if (remaining.length == entries.length) return entries;
    await store.saveLastScan(
      treeUri: treeUri,
      dirName: dirName,
      entries: remaining,
      truncated: truncated,
    );
    return remaining;
  }

  /// 删除成功后统一收尾：算剩余列表 + 刷新 `bili_cache:last_scan`。
  ///
  /// 为什么这件事必须在服务层做一次：删完不写缓存的话，切到别的页再回来
  /// （页面重建会先读 `last_scan`）删掉的条目又冒出来 —— 用户会以为「删除
  /// 没生效」。一条规则只写一处，页面就不会漏。
  ///
  /// 什么都没删掉（`NO_WRITE_PERMISSION` / `NOT_ALLOWED` / `NOT_SUPPORTED`）
  /// 时原样返回：失败不能顺手把列表擦掉（那是「显示成已删除」的另一种形式）。
  Future<List<BiliCacheEntry>> applyDelete({
    required List<BiliCacheEntry> entries,
    required BiliCacheDeleteResult result,
    required String treeUri,
    required String dirName,
    bool truncated = false,
    String? entryDirUri,
    String? groupDirUri,
  }) async {
    final removed =
        result.deletedCount > 0 || result.failures.any((f) => f.code == 'PARTIAL');
    if (!removed) return entries;
    final remaining = remainingAfterDelete(
      entries,
      entryDirUri: entryDirUri,
      groupDirUri: groupDirUri,
    );
    await store.saveLastScan(
      treeUri: treeUri,
      dirName: dirName,
      entries: remaining,
      truncated: truncated,
    );
    return remaining;
  }

  /// 读一个小文件（弹幕 XML）。失败返回 null（弹幕是增强功能，失败不拦播放）。
  Future<String?> readText(String uri, {int maxBytes = kBiliCacheMaxTextBytes}) async {
    if (uri.isEmpty) return null;
    try {
      final raw = await channel.invokeMethod<Object?>(
        'readText',
        {'uri': uri, 'maxBytes': maxBytes},
      );
      if (raw is! Map) return null;
      final content = raw['content'];
      if (content is! String) return null;
      return content;
    } catch (_) {
      return null;
    }
  }

  /// 释放持久化读权限（换目录 / 用户要求清理授权时）。
  Future<void> forget([String? treeUri]) async {
    try {
      await channel.invokeMethod<Object?>('forget', {'treeUri': treeUri});
    } catch (_) {
      // 授权释放失败不影响任何用户流程（下次选目录会重新 take）
    }
  }

  /// 原生错误码 → 一句话。**映射只在这里做一处**。
  static String messageForError(String code, String? detail) {
    switch (code) {
      case 'PERMISSION_DENIED':
        return '没有读取这个目录的权限，请重新选择缓存目录';
      case 'BAD_URI':
        return '目录地址无效，请重新选择';
      case 'FILE_TOO_LARGE':
        return '这个文件太大，已跳过';
      case 'BUSY':
        return '上一次操作还没结束，稍等一下再试';
      case 'NO_PICKER':
        return '系统里没有可用的目录选择器';
      case 'READ_FAILED':
        return detail == null || detail.isEmpty ? '读取文件失败' : detail;
      case 'SCAN_FAILED':
        return detail == null || detail.isEmpty ? '扫描失败' : detail;
      // --- 删除（v2.81.0）---
      case 'NO_WRITE_PERMISSION':
        // 旧版本只授了读权限：这句必须**点名该怎么做**，否则用户只会觉得
        // 「App 删不掉东西」。重新选一次目录会顺带申请写权限。
        return '这个目录当初只授了只读权限，请重新选择目录（会请求写入权限）';
      case 'NOT_ALLOWED':
        return '这个目录不在扫描结果里，已拒绝删除（重新扫描后再试）';
      case 'NOT_SUPPORTED':
        return '这个位置不支持删除（云盘 / 只读存储），文件还在';
      case 'PARTIAL':
        return detail == null || detail.isEmpty ? '文件太多，只删除了一部分' : detail;
      case 'DELETE_FAILED':
        return detail == null || detail.isEmpty ? '删除失败' : detail;
      default:
        return '操作失败${detail == null || detail.isEmpty ? '' : '：$detail'}';
    }
  }
}

/// 上次扫描的缓存（prefs 里的那份）。
class CachedBiliScan {
  final String treeUri;
  final String dirName;
  final List<BiliCacheEntry> entries;
  final bool truncated;

  /// 写入时的 schema 版本（v2.82.0）。
  ///
  /// 缺省当 [BiliCacheStore.lastScanSchema]（测试里手搓的假数据按最新算）；
  /// 从 prefs 里读出来的旧数据没有这个字段，[BiliCacheStore.loadLastScan]
  /// 会把它还原成 0 → [isLegacySchema] 为真。
  final int schema;

  const CachedBiliScan({
    required this.treeUri,
    required this.dirName,
    required this.entries,
    required this.truncated,
    this.schema = BiliCacheStore.lastScanSchema,
  });

  /// 这份缓存是不是旧 schema 写的（没有版本号，或版本号低于当前）。
  bool get isLegacySchema => schema < BiliCacheStore.lastScanSchema;

  /// 有没有条目缺删除入口（[BiliCacheEntry.entryDirUri]）。
  ///
  /// v2.80.0 写的 `last_scan` 就是这样：条目能播，但整份数据里没有 `c_<cid>` /
  /// avid 目录 URI，删除入口无从渲染。这种情况等价于「旧数据」，要重扫一次。
  bool get hasEntriesWithoutDeleteUri =>
      entries.any((e) => !e.canDelete);

  /// 这份缓存要不要重扫才能拿到完整功能（删除）。
  ///
  /// 空列表不算：没有条目就没有可删的东西，进页面后续的「有授权但没结果」
  /// 静默扫描本来就会补上。
  bool get needsUpgrade =>
      entries.isNotEmpty && (isLegacySchema || hasEntriesWithoutDeleteUri);
}

/// 上一次的目录授权与扫描结果（`shared_preferences`）。
///
/// 为什么要存：`takePersistableUriPermission` 让 URI 跨进程重启可用，但如果
/// 每次进页面都要重扫一遍（几百条缓存 = 上千次 content query），用户会觉得
/// 「打开就卡一下」。先展示上次结果、要最新的点「重新扫描」。
class BiliCacheStore {
  /// 目录树 URI（单 key 字符串，见 `docs/DEV_CONTEXT.md` 的存储 key 表）。
  static const String treeUriKey = 'bili_cache:tree_uri';

  /// 上次扫描结果（JSON：`{schema, treeUri, dirName, truncated, entries:[...]}`）。
  static const String lastScanKey = 'bili_cache:last_scan';

  /// 当前 `last_scan` 的 schema 版本（v2.82.0 起）。
  ///
  /// - 1（无版本号的旧数据）：v2.80.0 写的，条目里没有 `entryDirUri` /
  ///   `groupDirUri`，删除入口渲染不出来；
  /// - 2：条目带删除入口。页面读到旧版本会**自动重扫一次**，不让用户自己去
  ///   猜「为什么没有删除按钮」。
  ///
  /// 加字段就 +1，并在页面 `_restore` 的重扫判据里跟上（`needsUpgrade`）。
  static const int lastScanSchema = 2;

  const BiliCacheStore();

  Future<SharedPreferences?> _prefs() async {
    try {
      return await SharedPreferences.getInstance()
          .timeout(const Duration(milliseconds: 800));
    } catch (_) {
      // 测试宿主没有插件实现时通道可能永不返回；超时/异常一律当"没有存储"
      return null;
    }
  }

  Future<String?> loadTreeUri() async {
    final prefs = await _prefs();
    try {
      final v = prefs?.getString(treeUriKey);
      return (v == null || v.isEmpty) ? null : v;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveTreeUri(String? uri) async {
    final prefs = await _prefs();
    try {
      if (uri == null || uri.isEmpty) {
        await prefs?.remove(treeUriKey);
      } else {
        await prefs?.setString(treeUriKey, uri);
      }
    } catch (_) {
      // 落盘失败只影响下次的"免重扫"，不影响本次
    }
  }

  Future<CachedBiliScan?> loadLastScan() async {
    final prefs = await _prefs();
    try {
      final raw = prefs?.getString(lastScanKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final uri = decoded['treeUri'];
      if (uri is! String || uri.isEmpty) return null;
      final list = decoded['entries'];
      final entries = <BiliCacheEntry>[];
      if (list is List) {
        for (final item in list) {
          final parsed = BiliCacheEntry.fromJson(item);
          if (parsed != null) entries.add(parsed);
        }
      }
      return CachedBiliScan(
        treeUri: uri,
        dirName: (decoded['dirName'] as String?) ?? '',
        entries: entries,
        truncated: decoded['truncated'] == true,
        // 没有 schema 字段 = v2.80.0 写的旧数据（0 < 2 → 页面自动重扫）。
        // 坏值（字符串 / null）同样按 0 算：宁可多扫一次，也不要把旧数据当新的。
        schema: decoded['schema'] is num
            ? (decoded['schema'] as num).toInt()
            : 0,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> saveLastScan({
    required String treeUri,
    required String dirName,
    required List<BiliCacheEntry> entries,
    bool truncated = false,
  }) async {
    final prefs = await _prefs();
    try {
      final capped = entries.length > kBiliCacheMaxEntries
          ? entries.sublist(0, kBiliCacheMaxEntries)
          : entries;
      await prefs?.setString(
        lastScanKey,
        jsonEncode({
          'schema': lastScanSchema,
          'treeUri': treeUri,
          'dirName': dirName,
          'truncated': truncated,
          'entries': [for (final e in capped) e.toJson()],
        }),
      );
    } catch (_) {
      // 同上：缓存写不进去不影响本次展示
    }
  }

  Future<void> clear() async {
    final prefs = await _prefs();
    try {
      await prefs?.remove(lastScanKey);
      await prefs?.remove(treeUriKey);
    } catch (_) {}
  }
}
