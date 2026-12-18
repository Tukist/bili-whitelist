/// 本地缓存视频页（v2.80.0）：播放 / 管理 **B 站安卓客户端下载**的缓存视频。
///
/// ## 和「离线缓存」页不是一件事
/// - `offline_page.dart`：本 App 自己下载的缓存（`DownloadManager` 私有目录，
///   按 `(bvid, pageIndex)` 索引）；
/// - 本页：用户手机里 **B 站客户端**下载的那批文件
///   （`entry.json` + `video.m4s` + `audio.m4s` + `danmaku.xml`）。
///
/// ## 为什么必须让用户自己选目录
/// `Android/data/tv.danmaku.bili/download/` 从 Android 11 起**任何 App 都读不到**
/// （`MANAGE_EXTERNAL_STORAGE` 也不行，系统把 `Android/data` 排除在外），
/// `ACTION_OPEN_DOCUMENT_TREE` 也不允许把 `Android/data` 选成根。所以现实路径
/// 只有两条：把整个 `download` 目录复制到 `Download/<子目录>/` 再选那个子目录，
/// 或在电脑上 `adb pull` 出来再拷回手机。本页的空态把这三种说法都写清楚——
/// 用户第一反应一定是「App 是不是没权限」，那句解释能省掉一轮沟通。
///
/// 授权走 SAF 的**持久化读+写权限**（原生 `takePersistableUriPermission`，
/// v2.81.0 起同时要 WRITE）：URI 在 App 重启后仍可读可删，所以「杀掉重开 →
/// 目录与列表还在」是设计保证，不是巧合（上次结果另存 `bili_cache:last_scan`，
/// 进来先秒显、要最新点「重新扫描」）。
///
/// ## 删除（v2.81.0，入口在 v2.82.0 重做过一次）
/// 两个粒度，作用范围在确认弹窗里写死，不做含糊的「删除」：
/// - **这一集** = `c_<cid>` 目录（`video.m4s` / `audio.m4s` / `entry.json` /
///   `danmaku.xml` 一起删）；
/// - **整个视频** = avid 目录（含**全部分 P**）。
///
/// **⋮ 始终渲染**（v2.82.0）：能删时是删除菜单；不能删时菜单里只有一条
/// 「重新扫描以启用删除」，点了给提示并真的扫一次 —— 藏起来等于让用户自己
/// 猜「为什么别人有删除按钮」。
///
/// ## 多选删除（v2.83.0）
/// 长按任一行 → 进选择模式并选中该行（原来的长按弹层取消：一个手势只做一件事，
/// 菜单还在行尾 ⋮ 上）。选择模式里每行左侧是复选框，顶部是「已选 N 项」+
/// 「全选 / 取消全选」，底部一条操作条「取消 / 删除整组 / 删除选中的 N 集」。
/// 组头复选框 = 选中该组**全部分 P**，删除时仍按「集」列出（每集一个 `c_*`
/// 目录）；另给「删除整组」快捷项（直接传 avid 目录，一次就把整组递归删掉）。
/// 选择模式下点行 = 切换勾选，**不播放**。
///
/// 删除**一次通道调用**传全部目录（不是逐集往返），期间只把目标行置灰 + 转圈，
/// 其它行照常可点（不整页锁死）。删除前先把这批目录播种给原生白名单
/// （[BiliCacheService.seedAllowedDeleteUris]）—— App 重启后白名单是空的，
/// 不播种的话第一次删除会先重扫整棵树，几百条缓存要转好几秒（v2.83.0 的提速
/// 重点，见 `docs/DEV_CONTEXT.md` 坑 24）。
///
/// 老版本存下的 `last_scan` 里没有 `entryDirUri` / `groupDirUri`（也没有
/// `schema` 版本号）→ 进页面**自动重扫一次**并给顶部提示，扫完删除入口就有了；
/// 扫失败保留旧列表 + 提示，不让用户面对一个空页面。
///
/// **不做「清空全部」**：一次误触就是几百集一起没，代价太大；多选删除的确认
/// 弹窗会把集数与「不可恢复」写死，这是最后一道防线。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../cache/download_manager.dart' show fmtBytes;
import '../models/danmaku.dart';
import '../models/whitelist_video.dart';
import '../services/bili_cache_service.dart';
import '../theme/app_tokens.dart';
import '../widgets/app_snack.dart';
import '../widgets/app_state_view.dart';
import '../widgets/cover_hero.dart';
import '../widgets/cover_image.dart';
import '../widgets/video_tile.dart' show fmtDuration;
import 'player_page.dart';

/// 合集页入口卡的 key（测试断言「通栏卡存在、不与另两张同 Row」用）。
const Key kBiliCacheEntryKey = Key('collections-bili-cache-entry');

/// 「选择缓存目录」按钮的 key（测试点它）。
const Key kBiliCachePickDirKey = Key('bili-cache-pick-dir');

/// 「重新扫描」按钮的 key。
const Key kBiliCacheRescanKey = Key('bili-cache-rescan');

/// 组头「⋮」菜单的 key（单 P 的两种删除都挂在这里）。
Key biliCacheGroupMenuKey(String dirName) =>
    ValueKey('bili-cache-group-menu#$dirName');

/// 分 P 行「⋮」菜单的 key。
Key biliCachePartMenuKey(String dirName) =>
    ValueKey('bili-cache-part-menu#$dirName');

/// 选择模式下组头复选框的 key（v2.83.0）。
Key biliCacheGroupCheckKey(String dirName) =>
    ValueKey('bili-cache-group-check#$dirName');

/// 选择模式下分 P 行复选框的 key（v2.83.0）。
Key biliCachePartCheckKey(String dirName) =>
    ValueKey('bili-cache-part-check#$dirName');

/// 顶部「选择」按钮的 key（进多选模式；沿用 v2.82.0 的 key）。
const Key kBiliCacheManageKey = Key('bili-cache-manage');

/// 选择模式顶部「全选 / 取消全选」的 key。
const Key kBiliCacheSelectAllKey = Key('bili-cache-select-all');

/// 选择模式底部「取消」的 key。
const Key kBiliCacheCancelSelectKey = Key('bili-cache-select-cancel');

/// 选择模式 AppBar 关闭按钮的 key（与底部「取消」同一个动作）。
const Key kBiliCacheExitSelectKey = Key('bili-cache-select-exit');

/// 选择模式底部「删除选中的 N 集」的 key。
const Key kBiliCacheDeleteSelectedKey = Key('bili-cache-delete-selected');

/// 选择模式底部「删除整组」的 key（只有当选中范围里有整组时出现）。
const Key kBiliCacheDeleteGroupsKey = Key('bili-cache-delete-groups');


/// 升级失败提示条上「重新选择目录」按钮的 key。
const Key kBiliCacheUpgradeRepickKey = Key('bili-cache-upgrade-repick');

/// AppBar 标题。
const String kBiliCachePageTitle = '本地缓存视频';

/// 旧版本 `last_scan` 自动重扫时的顶部提示（测试按这句断言）。
const String kBiliCacheUpgradeRunning = '列表是旧版本扫描的，正在重新扫描以启用删除…';

/// 旧版本 `last_scan` 自动重扫失败的提示（后面拼原生原因）。
String biliCacheUpgradeFailed(String reason) =>
    '重新扫描失败（$reason），删除功能暂不可用';

/// 条目没有删除入口（老数据 / 重扫失败 / provider 没给）时点了 ⋮ 的提示。
///
/// 措辞里带「先重新扫描」四个字是刻意的：用户看到的入口在，但点了没删掉，
/// 必须有一步可执行的下一步。
const String kBiliCacheNeedRescanHint = '这条缓存没有删除入口，先重新扫描再试';

/// 组头 ⋮ 里那条「没有可删目录」时的动作文案。
const String kBiliCacheRescanToDeleteLabel = '重新扫描以启用删除';

/// 空态标题。
const String kBiliCacheEmptyTitle = '还没有导入缓存视频';

/// 空态正文：**三条路必须都在**（用户第一反应是「App 没权限」，得先解释清楚）。
///
/// 文案顺序是有意的：先说「为什么读不到」（不是本 App 的问题），再说「怎么绕
/// 过去」（复制目录 / adb pull）。测试直接断言这三段关键词都在。
const String kBiliCacheEmptyBody = 'App 读不到 Android/data/tv.danmaku.bili/download'
    '（Android 11 起系统限制，不是本 App 的权限问题）。\n\n'
    '两条路：\n'
    '1. 把整个 download 目录复制到 Download/amoTV/，再选这个子目录；\n'
    '2. 在电脑上用 adb pull 把缓存拉出来，再拷进手机。';

/// 一组同 bvid 的缓存（多 P 归一组；单 P 自成一组）。
class BiliCacheGroup {
  /// 组代表（第一条：封面 / 标题 / UP 名都取它）。
  final BiliCacheEntry first;

  /// 该视频的各个分 P（按 pageIndex 升序）。
  final List<BiliCacheEntry> parts;

  const BiliCacheGroup({required this.first, required this.parts});

  bool get isMulti => parts.length > 1;
}

/// 按 bvid 归组（纯函数，单测直接调）。
///
/// 口径与 `offline_page.groupCachedByBvid` 同一套（组间顺序 = 首次出现顺序，
/// 组内按 pageIndex 升序），区别只在这里的键是 bvid **或**目录名：
/// 少数第三方缓存没有 bvid（`entry.json` 缺字段），那种按目录名各自成组，
/// 不能把它们硬凑成一组（组头会指向错误的标题/封面）。
List<BiliCacheGroup> groupBiliCacheEntries(List<BiliCacheEntry> items) {
  final order = <String>[];
  final buckets = <String, List<BiliCacheEntry>>{};
  for (final e in items) {
    final key = e.bvid.isNotEmpty ? e.bvid : 'dir:${e.dirName}';
    final bucket = buckets.putIfAbsent(key, () {
      order.add(key);
      return <BiliCacheEntry>[];
    });
    bucket.add(e);
  }
  return [
    for (final key in order)
      BiliCacheGroup(
        first: buckets[key]!.first,
        parts: buckets[key]!
          ..sort((a, b) {
            final byPage = a.pageIndex.compareTo(b.pageIndex);
            return byPage != 0 ? byPage : a.dirName.compareTo(b.dirName);
          }),
      ),
  ];
}

/// 一次多选删除的执行计划（**纯函数**产物，单测直接验，v2.83.0）。
///
/// 为什么不直接在页面里拼 URI 列表：「勾了几集 / 其中几个视频整组删 / 一共要
/// 传哪几个目录 / 删成功后该算几集」这几件事必须同一处算，否则确认文案的数字
/// 和实际删的东西会各算一套。
class BiliCacheDeletePlan {
  /// 要传给通道的目录 URI（按集是 `c_*`，整组是 avid 目录；已去重）。
  final List<String> dirUris;

  /// 每个目录对应几集（整组目录 → 组里 P 数；`c_*` → 1）。
  /// 删成功后用它把「删了哪些目录」换算成「删了几集」。
  final Map<String, int> episodesByDir;

  /// 选中的总集数（确认文案与成功提示都用它）。
  final int episodeCount;

  /// 其中有几个视频是「整组删除」（0 = 全部按集删）。
  final int wholeGroupCount;

  /// 按集删除的目录数（整组之外的）。
  final int episodeDirs;

  const BiliCacheDeletePlan({
    required this.dirUris,
    required this.episodesByDir,
    required this.episodeCount,
    required this.wholeGroupCount,
    required this.episodeDirs,
  });

  bool get isEmpty => dirUris.isEmpty;

  bool get hasWholeGroups => wholeGroupCount > 0;

  /// 这次实际删掉了几集（硬失败的不算；`PARTIAL` 算——文件已经动过了，
  /// 条目也会从列表摘掉）。
  int deletedEpisodeCount(BiliCacheDeleteResult result) {
    if (!result.isOk) return 0;
    final hardFailed = <String>{
      for (final f in result.failures)
        if (f.code != 'PARTIAL') f.uri,
    };
    var n = 0;
    episodesByDir.forEach((uri, episodes) {
      if (!hardFailed.contains(uri)) n += episodes;
    });
    return n;
  }
}

/// 按勾选算一份删除计划（**纯函数**）。
///
/// [selectedDirs] 是条目的 `dirName`（同一视频多 P 时每个分 P 一个）。
/// [wholeGroups] = true 时「整组都勾上且组目录已知」的视频改传 avid 目录
/// （一次递归删干净，比逐集删少很多次 query）；其余仍按集传 `c_*`。
///
/// 不可删的条目（没有 `entryDirUri`，老数据）**不参与**：勾不上它们，
/// 也不会因为「勾了却删不掉」而出现假失败。
BiliCacheDeletePlan planBiliCacheDelete(
  List<BiliCacheGroup> groups,
  Set<String> selectedDirs, {
  bool wholeGroups = false,
}) {
  final dirs = <String>[];
  final byDir = <String, int>{};
  var episodes = 0;
  var wholeCount = 0;
  var episodeDirs = 0;

  for (final g in groups) {
    final picked = [
      for (final e in g.parts)
        if (selectedDirs.contains(e.dirName) && e.canDelete) e,
    ];
    if (picked.isEmpty) continue;
    final groupUri = g.first.groupDirUri;
    final whole = wholeGroups &&
        groupUri != null &&
        groupUri.isNotEmpty &&
        g.parts.every((e) => e.canDelete && selectedDirs.contains(e.dirName));
    if (whole) {
      dirs.add(groupUri);
      byDir[groupUri] = (byDir[groupUri] ?? 0) + g.parts.length;
      episodes += g.parts.length;
      wholeCount++;
      continue;
    }
    for (final e in picked) {
      final uri = e.entryDirUri!;
      if (byDir.containsKey(uri)) continue; // 同一个 c_* 不会出现两次，防御性去重
      dirs.add(uri);
      byDir[uri] = 1;
      episodes++;
      episodeDirs++;
    }
  }

  return BiliCacheDeletePlan(
    dirUris: dirs,
    episodesByDir: byDir,
    episodeCount: episodes,
    wholeGroupCount: wholeCount,
    episodeDirs: episodeDirs,
  );
}

/// 本地缓存视频页（入口：合集页 → 「本地缓存」通栏卡）。
class BiliCachePage extends StatefulWidget {
  /// 通道封装（**测试注入用**；生产自建，见 [BiliCacheService]）。
  @visibleForTesting
  final BiliCacheService? service;

  /// 目录授权 / 上次扫描的存储（**测试注入用**；生产自建）。
  @visibleForTesting
  final BiliCacheStore? store;

  const BiliCachePage({super.key, this.service, this.store});

  @override
  State<BiliCachePage> createState() => _BiliCachePageState();
}

class _BiliCachePageState extends State<BiliCachePage> {
  late final BiliCacheService _service =
      widget.service ?? BiliCacheService(store: _store);
  late final BiliCacheStore _store = widget.store ?? const BiliCacheStore();

  List<BiliCacheEntry> _entries = const [];
  String? _treeUri;
  String _dirName = '';
  bool _truncated = false;
  bool _loading = true;

  /// 正在选目录 / 扫描 / 读弹幕：期间按钮置灰（这些动作各要几百毫秒以上）。
  bool _busy = false;

  /// 正在删除的目录 URI（`c_*` / avid）：对应行置灰 + 转圈。
  ///
  /// 用集合而不是一个 bool：删除是按目录的，置灰只该落在正在删的那一行上
  /// （整组删时是组头，单集删时是那一行）。
  final Set<String> _deletingUris = {};

  bool get _deleting => _deletingUris.isNotEmpty;

  /// 最近一次扫描失败的原因（只在列表为空时占满正文；有列表时走提示条）。
  String? _error;

  /// 正在为「旧版本 last_scan」自动重扫（v2.82.0）：顶部显示提示，防重入。
  bool _autoRescanning = false;

  /// 自动重扫失败的原因（非空 → 顶部显示失败条 + 「重新选择目录」，列表保留）。
  String? _upgradeError;

  /// 选择模式（v2.83.0）：长按 / 顶部「选择」进入，行左侧出复选框。
  bool _selectMode = false;

  /// 选中的条目（按 `dirName`；同一视频多个分 P 各算一项）。
  final Set<String> _selectedDirs = {};

  /// 已经播种过的白名单指纹（避免同一份列表重复播种；v2.83.0）。
  String _seededKey = '';

  @override
  void initState() {
    super.initState();
    _restore();
  }

  /// 先读上次的授权与结果：有就直接显示（**不重扫**），没有才补一次静默扫描。
  ///
  /// 为什么要"先显示旧结果"：一次真实扫描要发上千次 content query（几百条缓存），
  /// 每次进页面都等一遍，用户会觉得这页很卡。列表顶部有「重新扫描」，
  /// 需要最新的点一下就行。
  ///
  /// **例外是旧数据**（v2.82.0）：v2.80.0 写进 `last_scan` 的条目没有
  /// `entryDirUri` / `groupDirUri`，照着渲染就是一个「没有删除按钮」的列表，
  /// 用户根本不知道该重扫。所以这里判 [CachedBiliScan.needsUpgrade] 为真时
  /// **自动重扫一次**（只在进页面这一次，`_autoRescanning` 防重入），
  /// 失败就留着旧列表 + 顶部提示，不把页面清空。
  Future<void> _restore() async {
    final uri = await _store.loadTreeUri();
    final scan = await _store.loadLastScan();
    if (!mounted) return;
    // 上次结果只在「与当前授权目录一致」时采用：用户可能换过目录但扫描失败，
    // 那种情况下把旧目录的条目挂在新目录名下面会骗人。
    final usable = (scan != null && (uri == null || scan.treeUri == uri)) ? scan : null;
    setState(() {
      _treeUri = uri;
      _dirName = usable?.dirName ?? '';
      _entries = usable?.entries ?? const [];
      _truncated = usable?.truncated ?? false;
      _loading = false;
    });
    if (uri == null) return; // 没有授权：保持空态，不自动扫（自动扫会弹系统选择器）
    if (usable != null && usable.needsUpgrade) {
      unawaited(_scan(silent: true, upgrade: true));
      return;
    }
    if (_entries.isEmpty) {
      // 有授权但没缓存结果（首次升级 / 清过缓存）：静默扫一次，失败也只记着
      unawaited(_scan(silent: true));
      return;
    }
    // v2.83.0：把上次扫描记住的可删目录播种给原生白名单。App 重启后原生名单
    // 是空的，不播种的话「第一次删除」会先重扫整棵树（几百条缓存 = 上千个
    // query，用户看到的是转圈好几秒）。
    unawaited(_seedAllowed());
  }

  /// 把当前列表里的可删目录播种给原生（v2.83.0）。
  ///
  /// 纯内存操作 + 一次通道调用，几百条也是毫秒级。默认跳过「同一份列表已经
  /// 播种过」的重复调用（进页面 + 每次扫描都会走一次）；[force] 用于删除前
  /// 再确认一遍（进程被回收 / 原生名单被扫描换过时兜底）。
  Future<void> _seedAllowed({bool force = false}) async {
    final uris = deletableUrisOf(_entries);
    if (uris.isEmpty) return;
    final key = uris.join('\n');
    if (!force && key == _seededKey) return;
    _seededKey = key;
    await _service.seedAllowedDeleteUris(uris);
  }

  void _showSnack(
    String message, {
    SnackKind kind = SnackKind.info,
    Duration? duration,
  }) {
    if (!mounted) return;
    AppSnack.show(context, message, kind: kind, duration: duration);
  }

  // ---------------------------------------------------------------------------
  // 选目录 / 扫描
  // ---------------------------------------------------------------------------

  Future<void> _pickDir() async {
    if (_busy || _deleting) return;
    setState(() => _busy = true);
    final result = await _service.pickDir();
    if (!mounted) return;
    setState(() => _busy = false);
    if (result.isCancelled) return; // 用户按返回键：什么都不做
    if (!result.isOk) {
      _showSnack(result.error ?? '选择目录失败', kind: SnackKind.error);
      return;
    }
    final previous = _treeUri;
    final picked = result.treeUri!;
    await _store.saveTreeUri(picked);
    if (previous != null && previous != picked) {
      // 换目录 → 释放旧授权（持久化权限有配额，攒着不放会被系统拒绝新的）
      unawaited(_service.forget(previous));
    }
    if (!mounted) return;
    setState(() {
      _treeUri = picked;
      _dirName = result.displayName ?? '已选目录';
      _error = null;
    });
    await _scan();
  }

  /// 扫一遍。`silent = true` 时失败只记 [_error]，不弹提示条（自动触发不该吵）。
  ///
  /// `upgrade = true` 是「为旧版本 last_scan 补删除入口」的那一次自动重扫
  /// （v2.82.0）：顶部显示提示条、失败时保留旧列表并把原因写进 [_upgradeError]，
  /// 而不是把列表换成错误页。期间 `_autoRescanning` 置位 → 重复触发直接返回。
  Future<void> _scan({bool silent = false, bool upgrade = false}) async {
    final uri = _treeUri;
    if (uri == null) {
      await _pickDir();
      return;
    }
    if (_busy || _deleting || _autoRescanning) return;
    setState(() {
      _busy = true;
      if (upgrade) {
        _autoRescanning = true;
        _upgradeError = null;
      }
    });
    final result = await _service.scan(uri);
    if (!mounted) return;
    if (!result.isOk) {
      setState(() {
        _busy = false;
        _autoRescanning = false;
        if (upgrade) {
          // 旧列表留着（能播），只是暂时不能删；错误页只在列表为空时才更有用
          _upgradeError = result.error;
        } else {
          _error = result.error;
        }
      });
      if (!silent) {
        _showSnack(result.error ?? '扫描失败', kind: SnackKind.error);
      }
      return;
    }
    setState(() {
      _busy = false;
      _autoRescanning = false;
      _upgradeError = null;
      _entries = result.entries;
      _truncated = result.truncated;
      _error = null;
      _loading = false;
    });
    // 落盘给下次进页秒显（失败静默：写不进去只影响"下次要重扫"）。
    // 这里写回的是**当前 schema**（`saveLastScan` 内部带上），旧数据由此升级。
    await _store.saveLastScan(
      treeUri: uri,
      dirName: _dirName,
      entries: result.entries,
      truncated: result.truncated,
    );
    // 刚扫完的原生白名单本来就是新的；这里再播种一次是为了「换了目录 / 删过
    // 几条后再扫」时把指纹跟上（同一份列表会被 `_seededKey` 挡掉）。
    unawaited(_seedAllowed());
  }

  // ---------------------------------------------------------------------------
  // 播放
  // ---------------------------------------------------------------------------

  /// 点某条缓存 → 读本地弹幕 → 进播放页（音视频双轨 + 本地弹幕）。
  ///
  /// 弹幕**先读完再跳**：`danmaku.xml` 通常几十 KB ~ 几 MB，读+解析几百毫秒，
  /// 读完再进页面才能保证「一进就有弹幕」；失败就当没有本地弹幕（播放页会退到
  /// 在线拉取，有网时照旧）。
  ///
  /// 选择模式下点行**不播放**（v2.83.0）：点行 = 切换勾选。手滑点到标题
  /// 却开始播，等于把「多选」变成陷阱。
  Future<void> _openEntry(BiliCacheEntry entry) async {
    if (_busy || _deleting || _selectMode) return;
    setState(() => _busy = true);
    var danmaku = const <Danmaku>[];
    final danmakuUri = entry.danmakuUri;
    if (danmakuUri != null) {
      final xml = await _service.readText(danmakuUri);
      if (xml != null && xml.isNotEmpty) danmaku = parseDanmakuXml(xml);
    }
    if (!mounted) return;
    setState(() => _busy = false);

    // 单元素 pages：**把 cid 钉死**。播放页进页时会发一次 view 请求补分 P
    // 列表，`_applyViewPages` 只在 `_video.pages == null` 时才补——带一条
    // pages 就彻底堵住「点第 2 集却按 P1 的 cid 取弹幕/写历史」这条串号路径。
    // 进度也按 cid 隔离（progressScope）：同 bvid 的多个缓存分 P 各自一条
    // `playback_progress:<bvid>#<cid>_0`，不再共用 (bvid, 0) 的位置。
    final durationSec = entry.durationSec;
    final part = entry.part.isNotEmpty ? entry.part : entry.title;
    final video = WhitelistVideo(
      bvid: entry.bvid.isNotEmpty ? entry.bvid : 'cache_${entry.dirName}',
      cid: entry.cid,
      title: entry.title,
      cover: entry.cover,
      duration: durationSec,
      upName: entry.upName,
      addedAt: DateTime.now().toIso8601String(),
      pages: [
        PageInfo(cid: entry.cid, part: part, duration: durationSec),
      ],
    );
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        settings: const RouteSettings(name: kPlayerRouteName),
        builder: (_) => PlayerPage(
          video: video,
          // 显式 0：不走「上次看到第几 P」记忆（本地条目就一集，记忆是网络
          // 分 P 的概念，混进来只会让键对不上）
          initialPageIndex: 0,
          // 进度按 cid 分键：同 bvid 的 P1 / P2 不再共用一条进度记录
          progressScope: entry.cid > 0 ? '${entry.cid}' : entry.dirName,
          localMedia: LocalMedia(
            videoUri: entry.videoUri,
            audioUri: entry.audioUri,
            danmaku: danmaku.isEmpty ? null : danmaku,
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 删除（v2.81.0）
  // ---------------------------------------------------------------------------

  /// 二次确认 → 删这一集（`c_<cid>` 目录，连同里面的四个文件）。
  Future<void> _confirmDeleteEntry(BiliCacheEntry e) async {
    if (_busy || _deleting) return;
    final uri = e.entryDirUri;
    if (uri == null || uri.isEmpty) {
      _showSnack('这条缓存没有删除入口，先「重新扫描」再试', kind: SnackKind.error);
      return;
    }
    final n = e.pageIndex + 1;
    final part = e.part.isNotEmpty ? e.part : e.title;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('删除这一集'),
        content: Text(
          '会删除《${e.title}》第 $n 集（$part）的整个缓存目录：\n'
          'video.m4s / audio.m4s / entry.json / danmaku.xml 都会一起删掉。\n\n'
          '删除后不可恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text('删除', style: TextStyle(color: kError)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runDelete(uri: uri, entry: e, episodeCount: 1);
  }

  /// 二次确认 → 删整个视频（avid 目录，含全部分 P）。
  ///
  /// 文案里必须点明「全部分 P（共 N 集）」：这个动作比单集删除大一个量级，
  /// 用户可能只想删一集却点到这里 —— 写清集数是最后一道防线。
  Future<void> _confirmDeleteGroup(BiliCacheGroup g) async {
    if (_busy || _deleting) return;
    final uri = g.first.groupDirUri;
    if (uri == null || uri.isEmpty) {
      _showSnack('这个视频没有可删除的目录，先「重新扫描」再试', kind: SnackKind.error);
      return;
    }
    final count = g.parts.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('删除整个视频'),
        content: Text(
          '会删除这个视频的全部分 P（共 $count 集）及其所有文件，不可恢复。\n\n'
          '《${g.first.title}》\n'
          '每一集的 video.m4s / audio.m4s / entry.json / danmaku.xml 都会删掉。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text('全部删除', style: TextStyle(color: kError)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runDelete(uri: uri, episodeCount: count);
  }

  /// 真正执行删除（单集 / 整组共用），并同步内存列表与 `last_scan`。
  ///
  /// [entry] 非空 = 删单集（用 `deleteEntry`）；空 = 删整组（用 `deleteGroup`）。
  ///
  /// v2.83.0：动手前先把这批目录**播种**给原生白名单（App 重启后原生名单是
  /// 空的，不播种就会先重扫整棵树 —— 这就是「删一个视频要等很久」）。
  Future<void> _runDelete({
    required String uri,
    BiliCacheEntry? entry,
    required int episodeCount,
  }) async {
    if (_deletingUris.contains(uri)) return;
    setState(() => _deletingUris.add(uri));
    await _seedAllowed(force: true);
    final result = entry != null
        ? await _service.deleteEntry(entry)
        : await _service.deleteGroup(uri);

    // 收尾（摘条目 + 刷新 last_scan）交给服务层做一次，页面只负责 setState。
    var remaining = _entries;
    final treeUri = _treeUri;
    if (treeUri != null) {
      remaining = await _service.applyDelete(
        entries: _entries,
        result: result,
        treeUri: treeUri,
        dirName: _dirName,
        truncated: _truncated,
        entryDirUri: entry?.entryDirUri,
        groupDirUri: entry == null ? uri : null,
      );
    } else if (result.deletedCount > 0) {
      // 没有树 URI 时（几乎不会发生）至少把列表对齐，别让删掉的还挂在上面
      remaining = remainingAfterDelete(
        _entries,
        entryDirUri: entry?.entryDirUri,
        groupDirUri: entry == null ? uri : null,
      );
    }
    if (!mounted) return;
    setState(() {
      _deletingUris.remove(uri);
      _entries = remaining;
    });
    _announceDelete(result, episodeCount, remaining.isEmpty);
  }

  /// 删除结果提示：成功报「删了几集、释放多少」，失败逐条列原因。
  ///
  /// **失败绝不算进成功数**，也不显示成「已删除」—— 用户以为删掉了、
  /// 实际文件还在，比多看一行错误糟糕得多（[AppSnack] 的错误档同样不受
  /// 「界面提示」开关控制）。
  void _announceDelete(
    BiliCacheDeleteResult result,
    int episodeCount,
    bool empty,
  ) {
    if (!result.isOk) {
      _showSnack(result.error ?? '删除失败', kind: SnackKind.error);
      return;
    }
    final freed = result.freedBytes > 0 ? '，释放 ${fmtBytes(result.freedBytes)}' : '';
    if (result.hasFailures) {
      final ok = result.deletedCount > 0;
      final head = ok
          ? '已删除 $episodeCount 集$freed，另有 ${result.failures.length} 项失败：'
          : '删除失败：';
      // 只列前三条：SnackBar 里再多就看不完了（其余用「等 N 项」收口）
      final lines = result.failures.take(3).map((f) => '· ${f.message}').join('\n');
      final more =
          result.failures.length > 3 ? '\n· 等 ${result.failures.length} 项' : '';
      _showSnack(
        '$head\n$lines$more',
        kind: SnackKind.error,
        duration: const Duration(seconds: 6),
      );
      return;
    }
    if (result.deletedCount == 0) {
      _showSnack('没有删除任何文件（目录可能已经不在了）', kind: SnackKind.error);
      return;
    }
    _showSnack('已删除 $episodeCount 集$freed${empty ? '，目录已清空' : ''}');
  }

  // ---------------------------------------------------------------------------
  // 行菜单（⋮）与多选（v2.83.0）
  // ---------------------------------------------------------------------------

  /// 行菜单的动作标识：单集 / 整组 / 提示重扫。
  static const _kEntryAction = 'entry';
  static const _kGroupAction = 'group';
  static const _kRescanAction = 'rescan';

  /// 组头能做的动作：多 P 只给「删除整个视频」，单 P 两条都给；
  /// 一个都做不了时给「重新扫描以启用删除」——**入口不藏**。
  List<(String, String)> _groupActions(BiliCacheGroup g) {
    final actions = <(String, String)>[
      if (!g.isMulti && g.first.canDelete) (_kEntryAction, '删除这一集'),
      if (g.first.canDeleteGroup) (_kGroupAction, '删除整个视频'),
    ];
    if (actions.isEmpty) {
      actions.add((_kRescanAction, kBiliCacheRescanToDeleteLabel));
    }
    return actions;
  }

  /// 菜单项被选中：单集 / 整组 / 重新扫描三选一。
  void _onMenuValue(
    String value, {
    BiliCacheGroup? group,
    BiliCacheEntry? entry,
  }) {
    switch (value) {
      case _kGroupAction:
        if (group != null) unawaited(_confirmDeleteGroup(group));
      case _kEntryAction:
        final target = entry ?? group?.first;
        if (target != null) unawaited(_confirmDeleteEntry(target));
      default:
        _hintRescan();
    }
  }

  /// 没有删除入口时的提示：先告诉用户下一步是重扫，再顺手扫一次
  /// （没有目录授权时只提示，扫码会去弹系统选择器，不该由 ⋮ 触发）。
  void _hintRescan() {
    _showSnack(kBiliCacheNeedRescanHint);
    if (_treeUri != null) unawaited(_scan());
  }

  /// 当前列表的分组（删除动作与底部条都要用）。
  List<BiliCacheGroup> _groupsNow() => groupBiliCacheEntries(_entries);

  /// 进选择模式；[seedEntry] 非空时同时勾上它（长按那一行）。
  void _enterSelectMode([BiliCacheEntry? seedEntry]) {
    if (_busy || _deleting) return;
    setState(() {
      _selectMode = true;
      if (seedEntry != null && seedEntry.canDelete) {
        _selectedDirs.add(seedEntry.dirName);
      }
    });
  }

  /// 退出选择模式并清空勾选（底部「取消」/ AppBar 关闭都走这里）。
  void _exitSelectMode() {
    setState(() {
      _selectMode = false;
      _selectedDirs.clear();
    });
  }

  /// 点一行 / 点一个复选框：切换这一条的勾选。
  ///
  /// 不可删的条目（老数据没有 `entryDirUri`）勾不上：勾了也删不掉，只会让
  /// 「删除选中的 N 集」变成假承诺。
  void _toggleSelected(BiliCacheEntry e) {
    if (!e.canDelete) {
      _showSnack(kBiliCacheNeedRescanHint);
      return;
    }
    setState(() {
      if (!_selectedDirs.remove(e.dirName)) _selectedDirs.add(e.dirName);
    });
  }

  /// 点组头复选框 / 组头行：整组一起勾 / 一起取消。
  void _toggleGroupSelected(BiliCacheGroup g) {
    final selectable = [for (final e in g.parts) if (e.canDelete) e];
    if (selectable.isEmpty) {
      _showSnack(kBiliCacheNeedRescanHint);
      return;
    }
    final allSelected =
        selectable.every((e) => _selectedDirs.contains(e.dirName));
    setState(() {
      for (final e in selectable) {
        if (allSelected) {
          _selectedDirs.remove(e.dirName);
        } else {
          _selectedDirs.add(e.dirName);
        }
      }
    });
  }

  /// 可勾选的条目（删除入口齐全的那些）。
  List<BiliCacheEntry> get _selectableEntries =>
      [for (final e in _entries) if (e.canDelete) e];

  bool get _allSelected {
    final selectable = _selectableEntries;
    return selectable.isNotEmpty &&
        selectable.every((e) => _selectedDirs.contains(e.dirName));
  }

  /// 全选 / 取消全选。
  void _toggleSelectAll() {
    setState(() {
      if (_allSelected) {
        _selectedDirs.clear();
      } else {
        _selectedDirs
          ..clear()
          ..addAll(_selectableEntries.map((e) => e.dirName));
      }
    });
  }

  /// 行是不是正在被删（只有目标行置灰 + 转圈，其它行照常可用）。
  ///
  /// 整组删的时候目标是 avid 目录，组里的每一集都该转圈 —— 所以除了看自己的
  /// `entryDirUri`，还要看自己的组目录在不在删除集合里。
  bool _rowBusy(BiliCacheEntry e) {
    final uri = e.entryDirUri;
    if (uri != null && uri.isNotEmpty && _deletingUris.contains(uri)) return true;
    final groupUri = e.groupDirUri;
    return groupUri != null &&
        groupUri.isNotEmpty &&
        _deletingUris.contains(groupUri);
  }

  /// 组头是不是正在被删（整组删 / 组里某一集正在删）。
  bool _groupBusy(BiliCacheGroup g) {
    final groupUri = g.first.groupDirUri;
    if (groupUri != null &&
        groupUri.isNotEmpty &&
        _deletingUris.contains(groupUri)) {
      return true;
    }
    return g.parts.any(_rowBusy);
  }

  /// 多选确认弹窗 → 执行（一次通道调用传全部目录）。
  ///
  /// [wholeGroups] = true 是「删除整组」快捷项：勾满的视频传 avid 目录，
  /// 没勾满的仍按集删。两种模式的文案都要写清「几集 / 几个整组」与
  /// 「不可恢复」—— 用户点下去之前只有这一段字可以看。
  Future<void> _confirmDeleteSelected({bool wholeGroups = false}) async {
    if (_busy || _deleting) return;
    final plan = planBiliCacheDelete(
      _groupsNow(),
      _selectedDirs,
      wholeGroups: wholeGroups,
    );
    if (plan.isEmpty) {
      _showSnack('没有可删除的条目，先「重新扫描」再试', kind: SnackKind.error);
      return;
    }
    final title = wholeGroups ? '删除整组' : '删除选中的 ${plan.episodeCount} 集';
    final scope = wholeGroups
        ? '会整组删除 ${plan.wholeGroupCount} 个视频'
            '${plan.episodeDirs > 0 ? '，另有 ${plan.episodeDirs} 集按集删除' : ''}'
            '（共 ${plan.episodeCount} 集）。\n\n'
        : '会删除 ${plan.dirUris.length} 个缓存目录（共 ${plan.episodeCount} 集）。\n\n';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(title),
        content: Text(
          '$scope'
          '每一集都会删掉 video.m4s / audio.m4s / entry.json / danmaku.xml。\n'
          '预计释放空间：—（删除完成后才知道）\n\n'
          '删除后不可恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text('全部删除', style: TextStyle(color: kError)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _runBatchDelete(plan);
  }

  /// 批量删除：**一次** `deleteDirs` 传全部目标，收尾统一交给服务层。
  ///
  /// 为什么不能逐条调：N 集就是 N 次跨线程往返 + N 次原生队列排队，而且中途
  /// 失败的话「删了几集」要自己拼；一次传完原生在同一个 worker 上顺着删，
  /// 失败也按目录粒度带回来，页面只处理一份结果。
  Future<void> _runBatchDelete(BiliCacheDeletePlan plan) async {
    if (_deleting || plan.isEmpty) return;
    setState(() {
      for (final uri in plan.dirUris) {
        _deletingUris.add(uri);
      }
    });
    // 动手前再播种一次（force）：勾选刚变化过 / 进程刚被回收时，原生名单
    // 可能还缺这几条 —— 缺了就会走「先重扫整棵树」的慢路径。
    await _seedAllowed(force: true);

    final result = await _service.deleteDirs(plan.dirUris);

    var remaining = _entries;
    final treeUri = _treeUri;
    if (treeUri != null) {
      remaining = await _service.applyDeleteDirs(
        entries: _entries,
        result: result,
        treeUri: treeUri,
        dirName: _dirName,
        truncated: _truncated,
        dirUris: plan.dirUris,
      );
    } else if (result.isOk && result.deletedCount > 0) {
      // 没有树 URI 时（几乎不会发生）至少把列表对齐，别让删掉的还挂在上面
      remaining = remainingAfterDeleteDirs(
        _entries,
        targets: plan.dirUris,
        result: result,
      );
    }
    final deletedEpisodes = plan.deletedEpisodeCount(result);
    if (!mounted) return;
    setState(() {
      _deletingUris.removeAll(plan.dirUris);
      _entries = remaining;
      final alive = {for (final e in remaining) e.dirName};
      _selectedDirs.removeWhere((dir) => !alive.contains(dir));
      if (remaining.isEmpty) {
        _selectMode = false;
        _selectedDirs.clear();
      }
    });
    _announceDelete(result, deletedEpisodes, remaining.isEmpty);
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: _selectMode
            ? IconButton(
                key: kBiliCacheExitSelectKey,
                tooltip: '退出选择',
                onPressed: _exitSelectMode,
                icon: const Icon(Icons.close),
              )
            : null,
        title: Text(_selectMode ? '已选 ${_selectedDirs.length} 项' : kBiliCachePageTitle),
        actions: _selectMode
            ? [
                TextButton(
                  key: kBiliCacheSelectAllKey,
                  onPressed: _deleting ? null : _toggleSelectAll,
                  child: Text(_allSelected ? '取消全选' : '全选'),
                ),
              ]
            : [
                // 「选择」：列表为空时没有可勾的东西，直接置灰
                TextButton(
                  key: kBiliCacheManageKey,
                  onPressed: (_busy || _deleting || _entries.isEmpty)
                      ? null
                      : () => _enterSelectMode(),
                  child: const Text('选择'),
                ),
                IconButton(
                  tooltip: '重新扫描',
                  onPressed: (_busy || _deleting || _treeUri == null)
                      ? null
                      : () => _scan(),
                  icon: const Icon(Icons.refresh),
                ),
              ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(theme),
          if (_autoRescanning || _upgradeError != null)
            _buildUpgradeNotice(theme),
          // 扫描 / 读弹幕 / 删除要几百毫秒到几秒：给一条细进度条，别让用户以为
          // 点空了（高度 2 是刻意的，不挤压列表）
          if (_busy || _deleting) const LinearProgressIndicator(minHeight: 2),
          const Divider(height: 1),
          Expanded(child: _buildBody(theme)),
          if (_selectMode) _buildSelectionBar(theme),
        ],
      ),
    );
  }

  /// 选择模式底部操作条（v2.83.0）：取消 / 删除整组 / 删除选中的 N 集。
  ///
  /// 用 `Wrap` 而不是 `Row`：411dp 宽 + 三颗中文按钮在窄屏会溢出（测试宿主
  /// 800×600 也塞不下），换行比裁字好。
  Widget _buildSelectionBar(ThemeData theme) {
    final groups = _groupsNow();
    final plan = planBiliCacheDelete(groups, _selectedDirs);
    final whole = planBiliCacheDelete(groups, _selectedDirs, wholeGroups: true);
    final count = plan.episodeCount;
    final canDelete = count > 0 && !_deleting;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        border: Border(
          top: BorderSide(color: theme.dividerColor.withValues(alpha: 0.4)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
              kSectionPadH, kSpace4, kSectionPadH, kSpace4),
          child: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: kSpace8,
            runSpacing: kSpace4,
            children: [
              Text(
                '已选 $count 集',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              TextButton(
                key: kBiliCacheCancelSelectKey,
                onPressed: _deleting ? null : _exitSelectMode,
                child: const Text('取消'),
              ),
              if (whole.hasWholeGroups)
                TextButton(
                  key: kBiliCacheDeleteGroupsKey,
                  onPressed: canDelete
                      ? () => _confirmDeleteSelected(wholeGroups: true)
                      : null,
                  style: TextButton.styleFrom(foregroundColor: kError),
                  child: Text('删除整组（${whole.wholeGroupCount} 个视频）'),
                ),
              TextButton(
                key: kBiliCacheDeleteSelectedKey,
                onPressed:
                    canDelete ? () => _confirmDeleteSelected() : null,
                style: TextButton.styleFrom(foregroundColor: kError),
                child: Text('删除选中的 $count 集'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 顶部：两个动作 + 已选目录名 / 条目数。
  Widget _buildHeader(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          kSectionPadH, kSpace12, kSectionPadH, kSpace8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: kBiliCachePickDirKey,
                  onPressed: (_busy || _deleting) ? null : _pickDir,
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('选择缓存目录'),
                ),
              ),
              const SizedBox(width: kSpace8),
              Expanded(
                child: OutlinedButton.icon(
                  key: kBiliCacheRescanKey,
                  onPressed: (_busy || _deleting || _treeUri == null)
                      ? null
                      : () => _scan(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重新扫描'),
                ),
              ),
            ],
          ),
          if (_dirName.isNotEmpty) ...[
            const SizedBox(height: kSpace8),
            Text(
              '已选目录：$_dirName'
              '${_entries.isEmpty ? '' : ' · ${_entries.length} 个缓存'}'
              '${_truncated ? '（太多，只显示前 $kBiliCacheMaxEntries 个）' : ''}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_loading) {
      // 读 prefs 很快（本地 JSON），轻量转圈就够
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_entries.isEmpty) {
      final error = _error;
      if (error != null) {
        return AppErrorView(
          message: error,
          onRetry: _treeUri == null ? _pickDir : () => _scan(),
          illustrationSeed: 'bili_cache_error',
          scrollable: true,
        );
      }
      return AppStateView(
        kind: AppStateKind.empty,
        title: kBiliCacheEmptyTitle,
        subtitle: kBiliCacheEmptyBody,
        illustrationSeed: 'bili_cache',
        actionLabel: '选择缓存目录',
        onAction: _pickDir,
        // 本页不在 RefreshIndicator 里 → 自带滚动，长文案也放得下
        scrollable: true,
      );
    }
    return _buildList(theme);
  }

  /// 旧版本 `last_scan` 的顶部提示条（v2.82.0）。
  ///
  /// 两种状态共用一条：正在自动重扫（信息）/ 重扫失败（错误 + 「重新选择目录」）。
  /// 失败时**列表照旧留着**——文件还在、还能播，只是暂时删不了。
  Widget _buildUpgradeNotice(ThemeData theme) {
    final error = _upgradeError;
    final isError = error != null;
    final color = isError ? kError : theme.colorScheme.onSurfaceVariant;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(kSectionPadH, 0, kSectionPadH, kSpace8),
      padding: const EdgeInsets.fromLTRB(kSpace12, kSpace8, kSpace8, kSpace8),
      decoration: BoxDecoration(
        color: (isError ? kError : theme.colorScheme.primary)
            .withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(kRadiusSm),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            isError ? biliCacheUpgradeFailed(error) : kBiliCacheUpgradeRunning,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
          if (isError)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: kBiliCacheUpgradeRepickKey,
                onPressed: (_busy || _deleting) ? null : _pickDir,
                child: const Text('重新选择目录'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildList(ThemeData theme) {
    final groups = groupBiliCacheEntries(_entries);
    return ListView(
      padding: const EdgeInsets.fromLTRB(kSectionPadH, kSpace8, kSectionPadH, 24),
      children: [
        for (final g in groups) ...[
          _buildGroup(theme, g),
          const SizedBox(height: kListGap),
        ],
      ],
    );
  }

  /// 一组：组头（封面 + 标题两行 + `UP · 时长 · 1080P`）；多 P 时下面列分 P。
  ///
  /// 单 P 的组头自己就是点击区（再在下面挂一条一模一样的分 P 行纯属冗余）。
  Widget _buildGroup(ThemeData theme, BiliCacheGroup g) {
    final first = g.first;
    final meta = first.metaLine;
    final busy = _groupBusy(g);
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_selectMode) _buildGroupCheckbox(g),
        CoverHero(
          tag: coverHeroTag(first.bvid.isNotEmpty ? first.bvid : first.dirName),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(kRadiusSm),
            child: CoverImage(cover: first.cover, width: 112, height: 63),
          ),
        ),
        const SizedBox(width: kSpace8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                first.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: kSpace2),
              Text(
                g.isMulti ? '$meta · ${g.parts.length} 个分 P' : meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        _buildGroupTrailing(theme, g),
      ],
    );
    // 选择模式的点击语义：单 P 组头 = 切换这一条，多 P 组头 = 整组一起勾。
    // 非选择模式下单 P 组头就是「播放」，多 P 组头不接点击（点进哪一集不明确）。
    VoidCallback? tap;
    if (_selectMode) {
      tap = busy
          ? null
          : (g.isMulti ? () => _toggleGroupSelected(g) : () => _toggleSelected(first));
    } else if (!g.isMulti) {
      tap = busy ? null : () => _openEntry(first);
    }
    final row = InkWell(
      onTap: tap,
      onLongPress: (_busy || _deleting)
          ? null
          : () => _enterSelectMode(g.isMulti ? null : first),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: kSpace4),
        child: Opacity(opacity: busy ? 0.45 : 1, child: header),
      ),
    );
    if (!g.isMulti) {
      return Material(
        type: MaterialType.transparency,
        child: KeyedSubtree(
          key: ValueKey('bili-cache#${first.dirName}'),
          child: row,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row,
        for (final part in g.parts) _buildPartTile(theme, part),
      ],
    );
  }

  /// 组头复选框：单 P 就是这一条；多 P 勾上 = 整组全部集（v2.83.0）。
  Widget _buildGroupCheckbox(BiliCacheGroup g) {
    final selectable = [for (final e in g.parts) if (e.canDelete) e];
    final value = selectable.isNotEmpty &&
        selectable.every((e) => _selectedDirs.contains(e.dirName));
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Checkbox(
        key: biliCacheGroupCheckKey(g.first.dirName),
        value: value,
        onChanged: (_deleting || selectable.isEmpty)
            ? null
            : (_) => _toggleGroupSelected(g),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  Widget _buildPartTile(ThemeData theme, BiliCacheEntry e) {
    final n = e.pageIndex + 1;
    final part = e.part.isNotEmpty ? e.part : e.title;
    final title = part.isEmpty ? '第 $n 集' : '第 $n 集 · $part';
    final meta = [
      e.durationMs > 0 ? fmtDuration(e.durationSec) : '',
      e.quality,
    ].where((s) => s.isNotEmpty).join(' · ');
    final busy = _rowBusy(e);
    final selected = _selectedDirs.contains(e.dirName);
    return Opacity(
      opacity: busy ? 0.45 : 1,
      child: ListTile(
        key: ValueKey('bili-cache-part#${e.dirName}'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        onTap: busy
            ? null
            : (_selectMode ? () => _toggleSelected(e) : () => _openEntry(e)),
        onLongPress: (_busy || _deleting) ? null : () => _enterSelectMode(e),
        leading: _selectMode
            ? Checkbox(
                key: biliCachePartCheckKey(e.dirName),
                value: selected,
                onChanged: (_deleting || !e.canDelete)
                    ? null
                    : (_) => _toggleSelected(e),
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
              )
            : const Icon(Icons.videocam_outlined, size: 20),
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodyMedium,
        ),
        subtitle:
            meta.isEmpty ? null : Text(meta, style: theme.textTheme.bodySmall),
        trailing: _buildPartTrailing(e),
      ),
    );
  }

  /// 组头右侧：删除中是转圈，平时是 ⋮（**始终渲染**，v2.82.0）。
  ///
  /// 没有可删目录（老版本 `last_scan` / provider 没给）时 ⋮ 里只剩一条
  /// 「重新扫描以启用删除」——入口藏起来，用户只会以为「这个 App 没有删除功能」。
  Widget _buildGroupTrailing(ThemeData theme, BiliCacheGroup g) {
    if (_groupBusy(g)) return _deletingSpinner();
    return PopupMenuButton<String>(
      key: biliCacheGroupMenuKey(g.first.dirName),
      tooltip: '更多',
      icon: const Icon(Icons.more_vert, size: 20),
      onSelected: (value) => _onMenuValue(value, group: g),
      itemBuilder: (_) => [
        for (final (value, label) in _groupActions(g))
          PopupMenuItem<String>(value: value, child: Text(label)),
      ],
    );
  }

  /// 分 P 行右侧：播放图标 + ⋮（只有「删除这一集」）。
  ///
  /// 老数据没有 `entryDirUri` → 只留原来那个播放图标，不显示删除入口。
  Widget _buildPartTrailing(BiliCacheEntry e) {
    final uri = e.entryDirUri;
    if (uri == null || uri.isEmpty) {
      return const Icon(Icons.play_circle_outline, size: 20);
    }
    if (_deletingUris.contains(uri)) return _deletingSpinner();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.play_circle_outline, size: 20),
        PopupMenuButton<String>(
          key: biliCachePartMenuKey(e.dirName),
          tooltip: '更多',
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.more_vert, size: 20),
          onSelected: (value) {
            if (value == 'entry') _confirmDeleteEntry(e);
          },
          itemBuilder: (_) => const [
            PopupMenuItem<String>(value: 'entry', child: Text('删除这一集')),
          ],
        ),
      ],
    );
  }

  /// 删除中：该行右侧换成小转圈（比整行置灰更明确「正在处理这一条」）。
  Widget _deletingSpinner() => const SizedBox(
        width: 24,
        height: 24,
        child: Padding(
          padding: EdgeInsets.all(3),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
}
