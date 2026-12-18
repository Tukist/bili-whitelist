/// B 站按标题匹配弹幕弹层（v2.99.0，AD 批）：
/// 搜索词（默认当前作品名/标题）→ 条目列表 → 分集列表 → 点某一集拉弹幕 →
/// 回调 [onMatched]。
///
/// 与 `dandan_match_sheet.dart` 同一套三步结构，但**不需要任何凭据**：
/// 走 [BiliDanmakuMatchService]（内部只调既有 BiliApi）。配色与弹弹play
/// 匹配弹层同一套播放页深色（`kPlayer*` token），加载 / 空 / 错误态也按
/// 深底自绘（浅色墨的 AppStateView / AppErrorView 在深底上看不清）；宿主
/// （播放页）负责在 [onMatched] 里把弹幕写进 `_danmaku` / `_danmakuCache`
/// 并关闭弹层。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../models/danmaku.dart';
import '../services/bili_danmaku_match.dart';
import '../theme/app_tokens.dart';

/// 弹层根节点锚点。
const Key kBiliDmMatchSheetKey = ValueKey('bili-dm-match-sheet');

/// 弹层底色：与播放页其它底部弹层（`dandan_match_sheet` 宿主）一致。
const Color kBiliDmMatchSheetBg = Color(0xFF202023);

/// 输入框底：比弹层底略亮一档（同 `dandan_match_sheet.dart`）。
const Color _kFieldFill = Color(0xFF2A2A2E);

/// 深底上的错误 / 校验文案色（同 `dandan_match_sheet.dart`）。
const Color _kMatchErrorInk = Color(0xFFFF9E80);

/// 关闭按钮。
const Key kBiliDmMatchCloseKey = ValueKey('bili-dm-match-close');

/// 关键词输入框。
const Key kBiliDmMatchKeywordKey = ValueKey('bili-dm-match-keyword');

/// 搜索按钮。
const Key kBiliDmMatchSearchKey = ValueKey('bili-dm-match-search');

/// 错误态锚点（错误视图 / 匹配失败提示）。
const Key kBiliDmMatchErrorKey = ValueKey('bili-dm-match-error');

/// 返回条目列表按钮。
const Key kBiliDmMatchBackKey = ValueKey('bili-dm-match-back');

/// 底部来源说明。
const Key kBiliDmMatchNoteKey = ValueKey('bili-dm-match-note');

/// 底部来源说明文案。
const String kBiliDmMatchNoteText = '弹幕来自 B 站番剧/影视条目（按标题匹配，可能不是同一部）';

class BiliDanmakuMatchSheet extends StatefulWidget {
  /// 匹配服务（测试可注入假 BiliApi 构造的服务）。
  final BiliDanmakuMatchService service;

  /// 搜索框默认值（当前作品名 / 标题）。
  final String initialKeyword;

  /// 某一集弹幕拉取成功后的回调（弹幕非空）。
  final void Function(
    BiliDmSubject subject,
    BiliDmEpisode episode,
    List<Danmaku> comments,
  ) onMatched;

  const BiliDanmakuMatchSheet({
    super.key,
    required this.service,
    required this.initialKeyword,
    required this.onMatched,
  });

  @override
  State<BiliDanmakuMatchSheet> createState() => _BiliDanmakuMatchSheetState();
}

class _BiliDanmakuMatchSheetState extends State<BiliDanmakuMatchSheet> {
  late final TextEditingController _keywordCtrl =
      TextEditingController(text: widget.initialKeyword);

  List<BiliDmSubject> _subjects = const [];
  List<BiliDmEpisode> _episodes = const [];
  BiliDmSubject? _selected;
  bool _searching = false;
  bool _loadingEpisodes = false;
  bool _searched = false;
  bool _matching = false;
  int? _matchingCid;

  /// 搜索框校验提示（如关键词为空）。
  String? _hint;

  /// 当前步骤的加载失败原因（显示为错误态 + 重试）。
  String? _stepError;

  /// 拉弹幕失败原因（保留分集列表，行内提示可重试）。
  String? _matchError;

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
        _subjects = const [];
        _episodes = const [];
        _selected = null;
        _searched = false;
        _stepError = null;
        _matchError = null;
        _hint = '请输入番剧或影视名称';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _searching = true;
      _hint = null;
      _stepError = null;
      _matchError = null;
      _selected = null;
      _episodes = const [];
      _subjects = const [];
    });
    final res = await widget.service.searchSubjects(keyword);
    if (!mounted) return;
    setState(() {
      _searching = false;
      _searched = true;
      if (res.ok) {
        _subjects = res.data ?? const [];
      } else if (res.error == BiliDmErrorKind.empty) {
        // 两边都搜不到不算错误：走空态文案（同 ok 空列表）
        _subjects = const [];
      } else {
        _subjects = const [];
        _stepError = res.message.isEmpty ? '搜索失败，请稍后重试' : res.message;
      }
    });
  }

  Future<void> _openSubject(BiliDmSubject subject) async {
    setState(() {
      _selected = subject;
      _loadingEpisodes = true;
      _stepError = null;
      _matchError = null;
      _episodes = const [];
    });
    // 番剧/影视走 seasonId；视频回退条目（seasonId=0）靠 bvid 取单集
    final res = await widget.service.fetchEpisodes(
      seasonId: subject.seasonId,
      bvid: subject.bvid,
    );
    if (!mounted) return;
    if (!identical(_selected, subject)) return; // 期间已返回列表 / 换了条目
    setState(() {
      _loadingEpisodes = false;
      if (res.ok) {
        _episodes = res.data ?? const [];
      } else {
        _episodes = const [];
        _stepError = res.message.isEmpty ? '加载分集失败，请稍后重试' : res.message;
      }
    });
  }

  Future<void> _match(BiliDmSubject subject, BiliDmEpisode episode) async {
    if (_matching) return;
    setState(() {
      _matching = true;
      _matchingCid = episode.cid;
      _matchError = null;
    });
    final res = await widget.service.fetchComments(cid: episode.cid);
    if (!mounted) return;
    if (res.ok && res.data != null && res.data!.isNotEmpty) {
      widget.onMatched(subject, episode, res.data!);
      return; // 宿主在回调里关闭弹层
    }
    setState(() {
      _matching = false;
      _matchingCid = null;
      _matchError = res.message.isEmpty ? '匹配失败，请稍后重试' : res.message;
    });
  }

  @override
  Widget build(BuildContext context) {
    // 播放页深底：包一层同色 Material，弹层内文字统一用 kPlayer* 浅墨。
    return Material(
      key: kBiliDmMatchSheetKey,
      color: kBiliDmMatchSheetBg,
      child: SafeArea(
        child: Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  kSpace16, kSpace12, kSpace4, kSpace4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '从 B 站匹配弹幕',
                      style: kTypeTitleS.copyWith(color: kPlayerOn),
                    ),
                  ),
                  IconButton(
                    key: kBiliDmMatchCloseKey,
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
              padding: const EdgeInsets.symmetric(horizontal: kSpace16),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: kBiliDmMatchKeywordKey,
                      controller: _keywordCtrl,
                      style: kTypeBody.copyWith(color: kPlayerOn),
                      cursorColor: kPlayerOn,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => _search(),
                      decoration: InputDecoration(
                        hintText: '番剧 / 影视名称',
                        hintStyle: kTypeBody.copyWith(color: kPlayerOff),
                        isDense: true,
                        filled: true,
                        fillColor: _kFieldFill,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: kSpace12, vertical: kSpace12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: kSpace8),
                  FilledButton(
                    key: kBiliDmMatchSearchKey,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(64, 40),
                    ),
                    onPressed: _searching ? null : _search,
                    child: Text(_searching ? '搜索中…' : '搜索'),
                  ),
                ],
              ),
            ),
            if (_hint != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    kSpace16, kSpace8, kSpace16, 0),
                child: Text(
                  _hint!,
                  key: const ValueKey('bili-dm-match-hint'),
                  style: kTypeBodyS.copyWith(color: _kMatchErrorInk),
                ),
              ),
            if (_selected != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    kSpace8, kSpace4, kSpace16, 0),
                child: Row(
                  children: [
                    IconButton(
                      key: kBiliDmMatchBackKey,
                      tooltip: '返回搜索结果',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => setState(() {
                        _selected = null;
                        _episodes = const [];
                        _stepError = null;
                        _matchError = null;
                      }),
                      icon: const Icon(Icons.arrow_back,
                          color: kPlayerOnDim, size: 20),
                    ),
                    Expanded(
                      child: Text(
                        _selected!.subjectTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: kTypeTitleS.copyWith(color: kPlayerOn),
                      ),
                    ),
                  ],
                ),
              ),
            _buildBody(),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  kSpace16, kSpace8, kSpace16, kSpace4),
              child: Text(
                kBiliDmMatchNoteText,
                key: kBiliDmMatchNoteKey,
                style: kTypeBodyS.copyWith(color: kPlayerOff),
              ),
            ),
            SizedBox(height: kSpace8 + MediaQuery.viewPaddingOf(context).bottom),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 状态视图外包一层滚动：弹层高度有限，小屏也不溢出。
  Widget _stateBox(Widget child) {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(vertical: kSpace12),
      child: Center(child: child),
    );
  }

  /// 深底加载态：进度条 + 浅墨文案（同 dandan 弹层的深色写法）。
  Widget _loadingState(String title) {
    return _stateBox(Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2, color: kPlayerOn),
        ),
        const SizedBox(height: kSpace12),
        Text(
          title,
          textAlign: TextAlign.center,
          style: kTypeBodyS.copyWith(color: kPlayerOff),
        ),
      ],
    ));
  }

  /// 深底空态：纸白标题 + 次级浅墨副文案。
  Widget _emptyState({required String title, required String subtitle}) {
    return _stateBox(Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          style: kTypeTitleM.copyWith(color: kPlayerOn),
        ),
        const SizedBox(height: kSpace8),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: kTypeBody.copyWith(color: kPlayerOff),
        ),
      ],
    ));
  }

  /// 深底错误态：暖红文案 + 纸白「重试」按钮。
  Widget _errorState(String message, VoidCallback onRetry) {
    return _stateBox(Column(
      key: kBiliDmMatchErrorKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          message,
          textAlign: TextAlign.center,
          style: kTypeBody.copyWith(color: _kMatchErrorInk),
        ),
        const SizedBox(height: kSpace12),
        FilledButton(
          onPressed: onRetry,
          style: FilledButton.styleFrom(
            backgroundColor: kPlayerOn,
            foregroundColor: kMediaScrim,
            minimumSize: const Size(96, 40),
          ),
          child: const Text('重试'),
        ),
      ],
    ));
  }

  Widget _buildBody() {
    if (_selected != null) {
      if (_loadingEpisodes) {
        return _loadingState('正在加载分集…');
      }
      if (_stepError != null) {
        return _errorState(
          _stepError!,
          () => unawaited(_openSubject(_selected!)),
        );
      }
      if (_episodes.isEmpty) {
        return _emptyState(
          title: '暂无可选分集',
          subtitle: '这个条目没有可用的分集弹幕',
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_matchError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  kSpace16, kSpace8, kSpace16, 0),
              child: Text(
                _matchError!,
                key: kBiliDmMatchErrorKey,
                style: kTypeBodyS.copyWith(color: _kMatchErrorInk),
              ),
            ),
          _buildEpisodeList(),
        ],
      );
    }
    if (_searching) {
      return _loadingState('正在搜索 B 站条目…');
    }
    if (_stepError != null) {
      return _errorState(_stepError!, () => unawaited(_search()));
    }
    if (_subjects.isEmpty) {
      if (_searched) {
        return _emptyState(
          title: '没有搜到相关条目',
          subtitle: '换个关键词再搜（番剧 / 电影）',
        );
      }
      return _emptyState(
        title: '输入番剧或影视名称搜索',
        subtitle: '点一个条目看分集',
      );
    }
    return _buildSubjectList();
  }

  Widget _buildSubjectList() {
    return ListView.builder(
      shrinkWrap: true,
      // 外层整页已可滚：内层列表不再自己滚
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _subjects.length,
      itemBuilder: (context, i) {
        final s = _subjects[i];
        final sub = [
          // 视频回退条目 typeLabel 固定为「视频」：与番剧/影视区分
          if (s.typeLabel.isNotEmpty) s.typeLabel,
          if (s.indexShow.isNotEmpty) s.indexShow,
        ].join(' · ');
        return ListTile(
          key: ValueKey('bili-dm-subject-$i'),
          dense: true,
          leading: _SubjectCover(url: s.cover),
          title: Text(
            s.subjectTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kTypeBody.copyWith(color: kPlayerOn),
          ),
          subtitle: sub.isEmpty
              ? null
              : Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: kTypeBodyS.copyWith(color: kPlayerOff),
                ),
          trailing: const Icon(Icons.chevron_right,
              color: kPlayerOnDim, size: 20),
          onTap: () => unawaited(_openSubject(s)),
        );
      },
    );
  }

  Widget _buildEpisodeList() {
    final subject = _selected!;
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _episodes.length,
      itemBuilder: (context, i) {
        final ep = _episodes[i];
        final busyHere = _matching && _matchingCid == ep.cid;
        return ListTile(
          key: ValueKey('bili-dm-episode-$i'),
          dense: true,
          enabled: !_matching,
          title: Text(
            ep.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kTypeBody.copyWith(color: kPlayerOn),
          ),
          subtitle: ep.index > 0
              ? Text('第 ${ep.index} 集',
                  style: kTypeBodyS.copyWith(color: kPlayerOff))
              : null,
          trailing: busyHere
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: kPlayerOn),
                )
              : const Icon(Icons.chat_bubble_outline,
                  color: kPlayerOnDim, size: 20),
          onTap: () => unawaited(_match(subject, ep)),
        );
      },
    );
  }
}

/// 条目封面小图（无封面 / 加载失败显示占位图标，不抛错）。
class _SubjectCover extends StatelessWidget {
  final String url;

  const _SubjectCover({required this.url});

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: 36,
      height: 48,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _kFieldFill,
        borderRadius: BorderRadius.circular(4),
      ),
      child: const Icon(Icons.movie_outlined, color: kPlayerOff, size: 18),
    );
    if (url.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: Image.network(
        url,
        width: 36,
        height: 48,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => placeholder,
      ),
    );
  }
}
