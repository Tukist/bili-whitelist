/// 手动匹配弹幕底部弹层（v2.97.0，AB 批）：
/// 搜索番剧 → 点番剧看分集 → 点某一集拉弹弹play 弹幕 → 回调 [onMatched]。
///
/// 自包含 StatefulWidget：所有请求都走注入的 [DandanApi]，错误用 API 返回的
/// 可读文案原样展示（弹层内红字），不把异常抛给宿主。
/// 宿主（播放页）负责在 [onMatched] 里把弹幕写入 `_danmaku` / `_danmakuCache`
/// 并关闭弹层；本组件不直接操作宿主状态。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/danmaku.dart';
import '../services/dandan_api.dart';
import '../theme/app_tokens.dart';

/// 手动匹配弹层：搜索 / 番剧列表 / 分集列表 / 选集拉弹幕。
class DandanMatchSheet extends StatefulWidget {
  /// 弹弹play 客户端（测试可注入假实现）。
  final DandanApi api;

  /// 搜索框默认值（当前作品名 / 标题）。
  final String initialKeyword;

  /// 某一集弹幕拉取成功后的回调（弹幕按时间升序、非空）。
  final void Function(DandanEpisode episode, List<Danmaku> comments) onMatched;

  const DandanMatchSheet({
    super.key,
    required this.api,
    required this.initialKeyword,
    required this.onMatched,
  });

  @override
  State<DandanMatchSheet> createState() => _DandanMatchSheetState();
}

class _DandanMatchSheetState extends State<DandanMatchSheet> {
  late final TextEditingController _keywordCtrl =
      TextEditingController(text: widget.initialKeyword);

  List<DandanAnime> _animes = const [];
  List<DandanEpisode> _episodes = const [];
  DandanAnime? _selected;
  bool _searching = false;
  bool _loadingEpisodes = false;
  bool _matching = false;
  int? _matchingEpisodeId;
  String? _error;

  @override
  void initState() {
    super.initState();
    // 首帧后自动按当前作品名搜一次（用户可改关键词再搜）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_keywordCtrl.text.trim().isNotEmpty) unawaited(_search());
    });
  }

  @override
  void dispose() {
    _keywordCtrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final keyword = _keywordCtrl.text.trim();
    if (keyword.isEmpty) {
      setState(() {
        _animes = const [];
        _episodes = const [];
        _selected = null;
        _error = '请输入番剧名称';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _error = null;
      _selected = null;
      _episodes = const [];
      _animes = const [];
    });
    final res = await widget.api.searchEpisodes(keyword);
    if (!mounted) return;
    setState(() {
      _searching = false;
      if (res.ok) {
        _animes = res.data ?? const [];
        if (_animes.isEmpty) _error = '没有搜到相关番剧，换个关键词试试';
      } else {
        _animes = const [];
        _error = res.message;
      }
    });
  }

  Future<void> _openAnime(DandanAnime anime) async {
    setState(() {
      _selected = anime;
      _loadingEpisodes = true;
      _error = null;
      _episodes = const [];
    });
    final res = await widget.api.fetchBangumiEpisodes(anime.animeId);
    if (!mounted) return;
    setState(() {
      _loadingEpisodes = false;
      if (res.ok) {
        _episodes = res.data ?? const [];
        if (_episodes.isEmpty) _error = '这个番剧没有分集信息';
      } else {
        _error = res.message;
      }
    });
  }

  Future<void> _match(DandanEpisode episode) async {
    if (_matching) return;
    setState(() {
      _matching = true;
      _matchingEpisodeId = episode.episodeId;
      _error = null;
    });
    final res = await widget.api.fetchEpisodeComments(episode.episodeId);
    if (!mounted) return;
    if (res.ok && res.data != null && res.data!.isNotEmpty) {
      widget.onMatched(episode, res.data!);
      return; // 宿主在回调里关闭弹层
    }
    setState(() {
      _matching = false;
      _matchingEpisodeId = null;
      _error = res.message.isEmpty ? '匹配失败，请稍后重试' : res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    // 键盘避让：底部弹起键盘时内容顶上去；横屏 / 矮窗下整块内容可滚不溢出。
    return SafeArea(
      child: Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '从弹弹play匹配弹幕',
                        style: TextStyle(color: kPlayerOn, fontSize: 14),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('dandan-match-close'),
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.close,
                          color: kPlayerOnDim, size: 20),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('dandan-match-keyword'),
                        controller: _keywordCtrl,
                        style: const TextStyle(color: kPlayerOn, fontSize: 14),
                        cursorColor: kPlayerOn,
                        textInputAction: TextInputAction.search,
                        onSubmitted: (_) => _search(),
                        decoration: InputDecoration(
                          hintText: '番剧名称',
                          hintStyle: const TextStyle(
                              color: kPlayerOff, fontSize: 13),
                          isDense: true,
                          filled: true,
                          fillColor: const Color(0xFF2A2A2E),
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 10),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                            borderSide: BorderSide.none,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('dandan-match-search'),
                      onPressed: _searching ? null : _search,
                      child: Text(_searching ? '搜索中…' : '搜索'),
                    ),
                  ],
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Text(
                    _error!,
                    key: const ValueKey('dandan-match-error'),
                    style:
                        const TextStyle(color: Color(0xFFFF9E80), fontSize: 12),
                  ),
                ),
              if (_searching || _loadingEpisodes)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              if (_selected != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 4, 16, 0),
                  child: Row(
                    children: [
                      IconButton(
                        key: const ValueKey('dandan-match-back'),
                        tooltip: '返回搜索结果',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => setState(() {
                          _selected = null;
                          _episodes = const [];
                          _error = null;
                        }),
                        icon: const Icon(Icons.arrow_back,
                            color: kPlayerOnDim, size: 20),
                      ),
                      Expanded(
                        child: Text(
                          _selected!.animeTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: kPlayerOn,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              _selected == null ? _buildAnimeList() : _buildEpisodeList(),
              SizedBox(
                  height: 8 + MediaQuery.viewPaddingOf(context).bottom),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAnimeList() {
    if (_searching) return const SizedBox(height: 24);
    if (_animes.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Text(
          '输入番剧名称搜索，点一个番剧看分集',
          style: TextStyle(color: kPlayerOff, fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _animes.length,
      itemBuilder: (context, i) {
        final anime = _animes[i];
        final sub = [
          if (anime.typeDescription.isNotEmpty) anime.typeDescription,
          if (anime.episodeCount > 0) '${anime.episodeCount} 集',
        ].join(' · ');
        return ListTile(
          key: ValueKey('dandan-anime-$i'),
          dense: true,
          title: Text(
            anime.animeTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: kPlayerOn, fontSize: 14),
          ),
          subtitle: sub.isEmpty
              ? null
              : Text(sub,
                  style: const TextStyle(color: kPlayerOff, fontSize: 12)),
          trailing: const Icon(Icons.chevron_right,
              color: kPlayerOnDim, size: 20),
          onTap: () => unawaited(_openAnime(anime)),
        );
      },
    );
  }

  Widget _buildEpisodeList() {
    if (_loadingEpisodes) return const SizedBox(height: 24);
    if (_episodes.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Text(
          '暂无可选分集',
          style: TextStyle(color: kPlayerOff, fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _episodes.length,
      itemBuilder: (context, i) {
        final ep = _episodes[i];
        final busyHere = _matching && _matchingEpisodeId == ep.episodeId;
        return ListTile(
          key: ValueKey('dandan-episode-$i'),
          dense: true,
          enabled: !_matching,
          title: Text(
            ep.episodeTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: kPlayerOn, fontSize: 14),
          ),
          subtitle: ep.episodeNumber > 0
              ? Text('第 ${ep.episodeNumber} 集',
                  style: const TextStyle(color: kPlayerOff, fontSize: 12))
              : null,
          trailing: busyHere
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.download_outlined,
                  color: kPlayerOnDim, size: 20),
          onTap: () => unawaited(_match(ep)),
        );
      },
    );
  }
}
