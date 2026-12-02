/// 本地缓存视频页（v2.80.0）：播放 **B 站安卓客户端下载**的缓存视频。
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
/// 授权走 SAF 的**持久化读权限**（原生 `takePersistableUriPermission`）：URI 在
/// App 重启后仍可读，所以「杀掉重开 → 目录与列表还在」是设计保证，不是巧合
/// （上次结果另存 `bili_cache:last_scan`，进来先秒显、要最新点「重新扫描」）。
library;

import 'dart:async';

import 'package:flutter/material.dart';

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

/// AppBar 标题。
const String kBiliCachePageTitle = '本地缓存视频';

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
  late final BiliCacheService _service = widget.service ?? const BiliCacheService();
  late final BiliCacheStore _store = widget.store ?? const BiliCacheStore();

  List<BiliCacheEntry> _entries = const [];
  String? _treeUri;
  String _dirName = '';
  bool _truncated = false;
  bool _loading = true;

  /// 正在选目录 / 扫描 / 读弹幕：期间按钮置灰（这些动作各要几百毫秒以上）。
  bool _busy = false;

  /// 最近一次扫描失败的原因（只在列表为空时占满正文；有列表时走提示条）。
  String? _error;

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
    if (uri != null && _entries.isEmpty) {
      // 有授权但没缓存结果（首次升级 / 清过缓存）：静默扫一次，失败也只记着
      unawaited(_scan(silent: true));
    }
  }

  void _showSnack(String message, {SnackKind kind = SnackKind.info}) {
    if (!mounted) return;
    AppSnack.show(context, message, kind: kind);
  }

  // ---------------------------------------------------------------------------
  // 选目录 / 扫描
  // ---------------------------------------------------------------------------

  Future<void> _pickDir() async {
    if (_busy) return;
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
  Future<void> _scan({bool silent = false}) async {
    final uri = _treeUri;
    if (uri == null) {
      await _pickDir();
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    final result = await _service.scan(uri);
    if (!mounted) return;
    if (!result.isOk) {
      setState(() {
        _busy = false;
        _error = result.error;
      });
      if (!silent) {
        _showSnack(result.error ?? '扫描失败', kind: SnackKind.error);
      }
      return;
    }
    setState(() {
      _busy = false;
      _entries = result.entries;
      _truncated = result.truncated;
      _error = null;
      _loading = false;
    });
    // 落盘给下次进页秒显（失败静默：写不进去只影响"下次要重扫"）
    await _store.saveLastScan(
      treeUri: uri,
      dirName: _dirName,
      entries: result.entries,
      truncated: result.truncated,
    );
  }

  // ---------------------------------------------------------------------------
  // 播放
  // ---------------------------------------------------------------------------

  /// 点某条缓存 → 读本地弹幕 → 进播放页（音视频双轨 + 本地弹幕）。
  ///
  /// 弹幕**先读完再跳**：`danmaku.xml` 通常几十 KB ~ 几 MB，读+解析几百毫秒，
  /// 读完再进页面才能保证「一进就有弹幕」；失败就当没有本地弹幕（播放页会退到
  /// 在线拉取，有网时照旧）。
  Future<void> _openEntry(BiliCacheEntry entry) async {
    if (_busy) return;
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
    // 代价：多 P 共用 (bvid, 0) 的进度记录（离线缓存页那条契约的同款取舍）。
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
  // 构建
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text(kBiliCachePageTitle),
        actions: [
          IconButton(
            tooltip: '重新扫描',
            onPressed: (_busy || _treeUri == null) ? null : () => _scan(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildHeader(theme),
          // 扫描 / 读弹幕要几百毫秒到几秒：给一条细进度条，别让用户以为点空了
          // （高度 2 是刻意的，不挤压列表）
          if (_busy) const LinearProgressIndicator(minHeight: 2),
          const Divider(height: 1),
          Expanded(child: _buildBody(theme)),
        ],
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
                  onPressed: _busy ? null : _pickDir,
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('选择缓存目录'),
                ),
              ),
              const SizedBox(width: kSpace8),
              Expanded(
                child: OutlinedButton.icon(
                  key: kBiliCacheRescanKey,
                  onPressed: (_busy || _treeUri == null) ? null : () => _scan(),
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
    final header = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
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
      ],
    );
    if (!g.isMulti) {
      return Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: ValueKey('bili-cache#${first.dirName}'),
          onTap: () => _openEntry(first),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: kSpace4),
            child: header,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: kSpace4),
          child: header,
        ),
        for (final part in g.parts) _buildPartTile(theme, part),
      ],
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
    return ListTile(
      key: ValueKey('bili-cache-part#${e.dirName}'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      onTap: () => _openEntry(e),
      leading: Icon(
        Icons.videocam_outlined,
        size: 20,
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium,
      ),
      subtitle: meta.isEmpty ? null : Text(meta, style: theme.textTheme.bodySmall),
      trailing: const Icon(Icons.play_circle_outline, size: 20),
    );
  }
}
