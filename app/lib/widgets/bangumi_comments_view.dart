/// Bangumi 评论区视图（v2.98.0，AC 批）。
///
/// 播放页全屏抽屉「评论」页签切到「Bangumi 评论」时用本组件：
/// - 有 `bgm:match` 映射 → 直接拉 `fetchComments(episodeId)` 渲染；
/// - 无映射 → 空态 + 「匹配 Bangumi 条目」按钮 → 打开匹配弹层（搜番剧 →
///   选条目 → 选分集）→ 记住映射 → 拉评论；
/// - 有映射时顶部一行「来自 Bangumi · <条目名> · <集名>」+「换一集 / 重选」
///   入口 + 刷新入口；
/// - 渲染：昵称 + 相对时间 + BBCode 正文（`[b]`/`[i]`/`[s]`/`[url]` 可点、
///   `[img]` 可点看大图）+ 回复（先显示前 2 条，多于 2 条可展开 / 收起）；
///   `(bgmNN)` 颜文字原样保留（不解析成表情图）；
/// - 加载 / 空 / 错误态用 [AppStateView] / [AppErrorView]；已有旧数据时刷新
///   失败保留旧数据 + 顶部可重试 banner。
///
/// **只读**：无点赞、无发表、无分页（接口一次给全）。
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../pages/image_viewer_page.dart';
import '../services/bgm_api.dart';
import '../theme/app_palette.dart';
import '../theme/app_tokens.dart';
import '../utils/relative_time.dart';
import 'app_block.dart';
import 'app_state_view.dart';

// ---------------------------------------------------------------------------
// 测试锚点
// ---------------------------------------------------------------------------

/// 评论来源切到 Bangumi 后，顶部映射条的锚点。
const Key kBgmHeaderKey = ValueKey('bgm-comments-header');

/// 顶部「换一集 / 重选」按钮。
const Key kBgmReselectKey = ValueKey('bgm-match-reselect');

/// 顶部刷新按钮。
const Key kBgmRefreshKey = ValueKey('bgm-comments-refresh');

/// 已有旧数据时刷新失败 banner。
const Key kBgmRefreshBannerKey = ValueKey('bgm-comments-refresh-banner');

/// 空态里的「匹配 Bangumi 条目」按钮文案（测试按文字找）。
const String kBgmMatchActionLabel = '匹配 Bangumi 条目';

/// 匹配弹层根节点。
const Key kBgmMatchSheetKey = ValueKey('bgm-match-sheet');

/// 匹配弹层关键词输入框 / 搜索按钮 / 关闭 / 返回按钮。
const Key kBgmMatchKeywordKey = ValueKey('bgm-match-keyword');
const Key kBgmMatchSearchKey = ValueKey('bgm-match-search');
const Key kBgmMatchCloseKey = ValueKey('bgm-match-close');
const Key kBgmMatchBackKey = ValueKey('bgm-match-back');

/// 匹配弹层内联错误文案。
const Key kBgmMatchErrorKey = ValueKey('bgm-match-error');

/// 空态里「还没有匹配」标题文案。
const String kBgmNoMatchTitle = '还没有匹配 Bangumi 条目';

/// 空评论文案（与 API 层一致）。
const String kBgmNoCommentsTitle = '这一集还没有评论';

/// 评论列表。
const Key kBgmCommentsListKey = ValueKey('bgm-comments-list');

// ---------------------------------------------------------------------------
// BBCode 解析（纯函数）
// ---------------------------------------------------------------------------

/// BBCode 片段类型：普通文本 / 链接 / 图片。
enum BbcodeKind { text, link, image }

/// 解析后的一个 BBCode 片段（样式已展开成布尔位，便于渲染与单测）。
class BbcodeSegment {
  final BbcodeKind kind;

  /// 展示文本（链接的显示文字 / 图片的 URL / 普通文本）。
  final String text;

  /// 链接目标或图片地址（普通文本为空串）。
  final String url;
  final bool bold;
  final bool italic;
  final bool strike;

  const BbcodeSegment({
    required this.kind,
    required this.text,
    this.url = '',
    this.bold = false,
    this.italic = false,
    this.strike = false,
  });

  @override
  String toString() =>
      'BbcodeSegment($kind, text=$text, url=$url, b=$bold, i=$italic, s=$strike)';
}

class _BbcodeFrame {
  final String tag;
  final String arg;
  final StringBuffer buffer = StringBuffer();

  _BbcodeFrame(this.tag, {this.arg = ''});
}

final RegExp _bbcodeTagRe = RegExp(r'\[(/?)([a-zA-Z]+)(?:=([^\]]*))?\]');

bool _isSafeHttpUrl(String s) {
  final lower = s.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return false;
  }
  return Uri.tryParse(s) != null;
}

/// 解析 Bangumi BBCode 为可渲染片段（纯函数）。
///
/// 支持：`[b]` 粗体、`[i]` 斜体、`[s]` 删除线、`[url=目标]文字[/url]` /
/// `[url]地址[/url]` 链接（仅 http/https 可点）、`[img]地址[/img]` 图片、
/// 普通换行。未知标签原样保留为文本（如 `[color=...]`）；`(bgmNN)` 之类的
/// 颜文字不解析成表情图，按普通文本原样输出。
List<BbcodeSegment> parseBbcode(String raw) {
  final out = <BbcodeSegment>[];
  if (raw.isEmpty) return out;
  final frames = <_BbcodeFrame>[];
  final textBuf = StringBuffer();
  var bold = false;
  var italic = false;
  var strike = false;

  void recomputeStyle() {
    bold = false;
    italic = false;
    strike = false;
    for (final f in frames) {
      if (f.tag == 'b') bold = true;
      if (f.tag == 'i') italic = true;
      if (f.tag == 's') strike = true;
    }
  }

  _BbcodeFrame? captureFrame() {
    for (var i = frames.length - 1; i >= 0; i--) {
      final f = frames[i];
      if (f.tag == 'url' || f.tag == 'img') return f;
    }
    return null;
  }

  void flushText() {
    if (textBuf.isEmpty) return;
    out.add(BbcodeSegment(
      kind: BbcodeKind.text,
      text: textBuf.toString(),
      bold: bold,
      italic: italic,
      strike: strike,
    ));
    textBuf.clear();
  }

  void appendText(String s) {
    if (s.isEmpty) return;
    final cap = captureFrame();
    if (cap != null) {
      cap.buffer.write(s);
      return;
    }
    textBuf.write(s);
  }

  void emitUrl(_BbcodeFrame frame) {
    final inner = frame.buffer.toString();
    final target = frame.arg.trim().isNotEmpty ? frame.arg.trim() : inner.trim();
    final shown = inner.isNotEmpty ? inner : target;
    if (shown.isEmpty) return;
    if (!_isSafeHttpUrl(target)) {
      out.add(BbcodeSegment(
        kind: BbcodeKind.text,
        text: shown,
        bold: bold,
        italic: italic,
        strike: strike,
      ));
      return;
    }
    out.add(BbcodeSegment(
      kind: BbcodeKind.link,
      text: shown,
      url: target,
      bold: bold,
      italic: italic,
      strike: strike,
    ));
  }

  void emitImage(_BbcodeFrame frame) {
    final src = frame.buffer.toString().trim();
    if (src.isEmpty) return;
    if (!_isSafeHttpUrl(src)) {
      out.add(BbcodeSegment(
        kind: BbcodeKind.text,
        text: src,
        bold: bold,
        italic: italic,
        strike: strike,
      ));
      return;
    }
    out.add(BbcodeSegment(
      kind: BbcodeKind.image,
      text: src,
      url: src,
      bold: bold,
      italic: italic,
      strike: strike,
    ));
  }

  void closeMatched(String tag, String literal) {
    final idx = frames.lastIndexWhere((f) => f.tag == tag);
    if (idx < 0) {
      // 没有配对的闭合标签：原样当文本
      appendText(literal);
      return;
    }
    flushText();
    final popped = <_BbcodeFrame>[];
    while (frames.length > idx) {
      popped.add(frames.removeLast());
    }
    recomputeStyle();
    for (final f in popped) {
      if (f.tag == 'img') emitImage(f);
      if (f.tag == 'url') emitUrl(f);
    }
  }

  var last = 0;
  for (final m in _bbcodeTagRe.allMatches(raw)) {
    if (m.start > last) appendText(raw.substring(last, m.start));
    last = m.end;
    final literal = m.group(0)!;
    final closing = m.group(1) == '/';
    final tag = (m.group(2) ?? '').toLowerCase();
    final arg = (m.group(3) ?? '').trim();

    if (tag != 'b' && tag != 'i' && tag != 's' && tag != 'url' && tag != 'img') {
      appendText(literal);
      continue;
    }
    if (closing) {
      closeMatched(tag, literal);
      continue;
    }
    // 开标签：先把此前的文本按当前样式落地，再切样式 / 进入捕获
    flushText();
    frames.add(_BbcodeFrame(tag, arg: arg));
    recomputeStyle();
  }
  if (last < raw.length) appendText(raw.substring(last));

  // 未闭合的标签：按栈顶依次收尾（宽松处理，不吞内容）
  while (frames.isNotEmpty) {
    flushText();
    final f = frames.removeLast();
    recomputeStyle();
    if (f.tag == 'img') emitImage(f);
    if (f.tag == 'url') emitUrl(f);
  }
  flushText();
  return out;
}

// ---------------------------------------------------------------------------
// BBCode 文本渲染组件
// ---------------------------------------------------------------------------

/// 渲染 Bangumi BBCode 文本（链接可点、图片可点看大图）。
class BbcodeText extends StatefulWidget {
  final String text;
  final TextStyle? style;

  /// key 前缀：同页多条评论共用时区分图片锚点（`<prefix>-image-<i>`）。
  final String keyPrefix;

  /// 链接点击回调；为空时用系统浏览器打开。
  final void Function(String url)? onOpenUrl;

  /// 图片点击回调；为空时 push 现有 [ImageViewerPage] 看大图。
  final void Function(String url)? onOpenImage;

  const BbcodeText({
    super.key,
    required this.text,
    this.style,
    this.keyPrefix = 'bgm-bbcode',
    this.onOpenUrl,
    this.onOpenImage,
  });

  @override
  State<BbcodeText> createState() => _BbcodeTextState();
}

class _BbcodeTextState extends State<BbcodeText> {
  List<BbcodeSegment> _segments = const <BbcodeSegment>[];
  final Map<int, TapGestureRecognizer> _recognizers = {};

  @override
  void initState() {
    super.initState();
    _segments = parseBbcode(widget.text);
  }

  @override
  void didUpdateWidget(BbcodeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _disposeRecognizers();
      _segments = parseBbcode(widget.text);
    }
  }

  void _disposeRecognizers() {
    for (final r in _recognizers.values) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  Future<void> _launchExternal(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      // 打不开链接时不打断评论区
    }
  }

  void _openUrl(String url) {
    if (widget.onOpenUrl != null) {
      widget.onOpenUrl!(url);
      return;
    }
    unawaited(_launchExternal(url));
  }

  void _openImage(String url) {
    if (widget.onOpenImage != null) {
      widget.onOpenImage!(url);
      return;
    }
    if (!mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ImageViewerPage(urls: <String>[url]),
    ));
  }

  TextStyle _styleFor(BbcodeSegment seg, TextStyle base, AppPalette palette) {
    var s = base;
    if (seg.bold) s = s.copyWith(fontWeight: FontWeight.w700);
    if (seg.italic) s = s.copyWith(fontStyle: FontStyle.italic);
    if (seg.strike) s = s.copyWith(decoration: TextDecoration.lineThrough);
    if (seg.kind == BbcodeKind.link) {
      s = s.copyWith(
        color: palette.inkText,
        decoration: TextDecoration.underline,
      );
    }
    return s;
  }

  Widget _buildImage(BuildContext context, String url, int index) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: kSpace4, horizontal: 2),
      child: GestureDetector(
        key: ValueKey('${widget.keyPrefix}-image-$index'),
        onTap: () => _openImage(url),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(kRadiusSm),
          child: Image.network(
            url,
            width: 160,
            height: 120,
            fit: BoxFit.cover,
            headers: const <String, String>{'User-Agent': kBgmUserAgent},
            errorBuilder: (context, error, stackTrace) => Container(
              width: 160,
              height: 120,
              color: kPaperCool,
              alignment: Alignment.center,
              child: Icon(Icons.broken_image_outlined,
                  size: 22, color: kInkGray50),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final base = widget.style ?? kTypeBody.copyWith(color: kInkBlack);
    final spans = <InlineSpan>[];
    for (var i = 0; i < _segments.length; i++) {
      final seg = _segments[i];
      final style = _styleFor(seg, base, palette);
      switch (seg.kind) {
        case BbcodeKind.text:
          spans.add(TextSpan(text: seg.text, style: style));
        case BbcodeKind.link:
          final rec = _recognizers.putIfAbsent(i, () {
            final r = TapGestureRecognizer();
            r.onTap = () => _openUrl(seg.url);
            return r;
          });
          spans.add(TextSpan(text: seg.text, style: style, recognizer: rec));
        case BbcodeKind.image:
          spans.add(WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: _buildImage(context, seg.url, i),
          ));
      }
    }
    return Text.rich(TextSpan(style: base, children: spans));
  }
}

// ---------------------------------------------------------------------------
// Bangumi 评论视图
// ---------------------------------------------------------------------------

/// Bangumi 评论区（播放页全屏抽屉「评论」页签的 Bangumi 来源）。
class BangumiCommentsView extends StatefulWidget {
  /// 媒体键（与 `dandan:match` 同口径：`cid:<cid>` / `ext:<episodeUrl>`）。
  final String mediaKey;

  /// 匹配弹层的默认搜索词（当前作品名 / 视频标题）。
  final String initialKeyword;

  /// Bangumi 客户端（测试可注入假实现）。
  final BgmApi api;

  const BangumiCommentsView({
    super.key,
    required this.mediaKey,
    required this.initialKeyword,
    required this.api,
  });

  @override
  State<BangumiCommentsView> createState() => _BangumiCommentsViewState();
}

class _BangumiCommentsViewState extends State<BangumiCommentsView> {
  bool _initializing = true;
  bool _loading = false;
  BgmMatch? _match;
  List<BgmComment>? _comments;
  String? _error;
  String? _refreshError;
  final Set<int> _expandedComments = <int>{};

  /// 加载请求代次：切换映射后旧请求回包一律丢弃。
  int _loadToken = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMatch());
  }

  @override
  void didUpdateWidget(BangumiCommentsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaKey != widget.mediaKey) {
      _loadToken++;
      setState(() {
        _initializing = true;
        _loading = false;
        _match = null;
        _comments = null;
        _error = null;
        _refreshError = null;
        _expandedComments.clear();
      });
      unawaited(_loadMatch());
    }
  }

  Future<void> _loadMatch() async {
    final match = await loadBgmMatch(widget.mediaKey);
    if (!mounted) return;
    setState(() {
      _initializing = false;
      _match = match;
      _comments = null;
      _error = null;
      _refreshError = null;
      _expandedComments.clear();
    });
    if (match != null) await _loadComments();
  }

  /// 拉当前映射分集的评论（失败保留旧数据 + banner）。
  Future<void> _loadComments() async {
    final match = _match;
    if (match == null) return;
    final episodeId = match.episodeId;
    final keepOld = _comments != null && _comments!.isNotEmpty;
    final token = ++_loadToken;
    setState(() {
      _loading = true;
      if (!keepOld) {
        _comments = null;
        _error = null;
      }
      _refreshError = null;
    });
    final res = await widget.api.fetchComments(episodeId);
    if (!mounted || token != _loadToken) return;
    if (_match?.episodeId != episodeId) return;
    setState(() {
      _loading = false;
      if (res.ok && res.data != null) {
        _comments = res.data!;
        _error = null;
        _refreshError = null;
      } else if (res.error == BgmErrorKind.empty) {
        _comments = const <BgmComment>[];
        _error = null;
        _refreshError = null;
      } else if (keepOld) {
        _refreshError =
            res.message.isEmpty ? '刷新失败，请稍后重试' : res.message;
      } else {
        _comments = null;
        _error = res.message.isEmpty ? '加载失败，请稍后重试' : res.message;
        _refreshError = null;
      }
    });
  }

  /// 打开匹配弹层：搜番剧 → 选条目 → 选分集 → 记住映射 → 拉评论。
  Future<void> _openMatchSheet() async {
    final keyword = (_match?.subjectName.trim().isNotEmpty ?? false)
        ? _match!.subjectName.trim()
        : widget.initialKeyword.trim();
    final result = await showModalBottomSheet<BgmMatch>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: kPaperRaised,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: (_) => BgmMatchSheet(api: widget.api, initialKeyword: keyword),
    );
    if (!mounted || result == null) return;
    await saveBgmMatch(widget.mediaKey, result);
    if (!mounted) return;
    setState(() {
      _match = result;
      _comments = null;
      _error = null;
      _refreshError = null;
      _loading = false;
      _expandedComments.clear();
    });
    await _loadComments();
  }

  String _fmtTime(int sec) {
    if (sec <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(sec * 1000);
    return fmtRelativeTime(dt);
  }

  Widget _buildAvatar(BuildContext context, String url, {double size = 26}) {
    final fallback = Container(
      width: size,
      height: size,
      color: kPaperCool,
      alignment: Alignment.center,
      child: Icon(Icons.person_outline, size: size * 0.62, color: kInkGray50),
    );
    return ClipOval(
      child: url.isEmpty
          ? fallback
          : Image.network(
              url,
              width: size,
              height: size,
              fit: BoxFit.cover,
              headers: const <String, String>{'User-Agent': kBgmUserAgent},
              errorBuilder: (context, error, stackTrace) => fallback,
            ),
    );
  }

  Widget _buildMatchHeader(BuildContext context, BgmMatch match) {
    final palette = context.palette;
    final subject = match.subjectName.trim();
    final episode = match.episodeTitle.trim();
    final label = '来自 Bangumi · '
        '${subject.isEmpty ? '未命名条目' : subject}'
        ' · ${episode.isEmpty ? '未命名分集' : episode}';
    return Container(
      key: kBgmHeaderKey,
      padding: const EdgeInsets.fromLTRB(kSpace12, kSpace4, kSpace4, kSpace4),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: kRule)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: kTypeBodyS.copyWith(color: kInkGray70),
            ),
          ),
          IconButton(
            key: kBgmRefreshKey,
            tooltip: '刷新评论',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: _loading ? null : _loadComments,
            icon: Icon(Icons.refresh, size: 18, color: palette.inkText),
          ),
          TextButton(
            key: kBgmReselectKey,
            onPressed: _openMatchSheet,
            style: TextButton.styleFrom(
              foregroundColor: palette.inkText,
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: kSpace8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('换一集 / 重选', style: kTypeBodyS),
          ),
        ],
      ),
    );
  }

  Widget _buildRefreshBanner(BuildContext context) {
    final palette = context.palette;
    return Container(
      key: kBgmRefreshBannerKey,
      color: kPaperWarm,
      padding: const EdgeInsets.fromLTRB(kSpace12, kSpace4, kSpace4, kSpace4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '刷新失败：$_refreshError（已保留当前评论）',
              style: kTypeBodyS.copyWith(color: kInkBlack),
            ),
          ),
          TextButton(
            onPressed: _loading ? null : _loadComments,
            style: TextButton.styleFrom(
              foregroundColor: palette.inkText,
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: kSpace8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('重试', style: kTypeBodyS),
          ),
        ],
      ),
    );
  }

  Widget _buildReply(BuildContext context, int commentId, BgmReply r) {
    final time = _fmtTime(r.createdAtSec);
    return Padding(
      padding: const EdgeInsets.only(top: kSpace4),
      child: AppBlock(
        variant: AppBlockVariant.reply,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    r.nickname,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: kTypeBodyS.copyWith(
                      color: kInkGray70,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (time.isNotEmpty) ...[
                  const SizedBox(width: kSpace8),
                  Text(
                    time,
                    style: kTypeNum.copyWith(color: kInkGray50, fontSize: 11),
                  ),
                ],
              ],
            ),
            const SizedBox(height: kSpace4),
            BbcodeText(
              text: r.content,
              keyPrefix: 'bgm-comment-$commentId-reply-${r.id}',
              style: kTypeBodyS.copyWith(color: kInkBlack),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCommentCard(BuildContext context, BgmComment c) {
    final palette = context.palette;
    final time = _fmtTime(c.createdAtSec);
    final expanded = _expandedComments.contains(c.id);
    final replies = c.replies;
    final visibleReplies =
        (replies.length <= 2 || expanded) ? replies : replies.sublist(0, 2);
    final hidden = replies.length - 2;
    return AppBlock(
      key: ValueKey('bgm-comment-${c.id}'),
      variant: AppBlockVariant.comment,
      margin: const EdgeInsets.only(bottom: kListGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _buildAvatar(context, c.avatar),
              const SizedBox(width: kSpace8),
              Expanded(
                child: Text(
                  c.nickname,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: kTypeTitleS.copyWith(color: kInkBlack, fontSize: 13),
                ),
              ),
              if (time.isNotEmpty) ...[
                const SizedBox(width: kSpace8),
                Text(
                  time,
                  style: kTypeNum.copyWith(color: kInkGray50),
                ),
              ],
            ],
          ),
          const SizedBox(height: kSpace8),
          BbcodeText(
            text: c.content,
            keyPrefix: 'bgm-comment-${c.id}',
            style: kTypeBody.copyWith(color: kInkBlack, fontSize: 13),
          ),
          for (final r in visibleReplies) _buildReply(context, c.id, r),
          if (replies.length > 2)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: ValueKey(expanded
                    ? 'bgm-reply-collapse-${c.id}'
                    : 'bgm-reply-expand-${c.id}'),
                style: TextButton.styleFrom(
                  foregroundColor: palette.inkText,
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: kSpace4),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () {
                  setState(() {
                    if (expanded) {
                      _expandedComments.remove(c.id);
                    } else {
                      _expandedComments.add(c.id);
                    }
                  });
                },
                child: Text(
                  expanded ? '收起回复' : '展开其余 $hidden 条回复',
                  style: kTypeBodyS,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 把状态视图放进可滚动容器：抽屉横屏（高度 ~280）下整块状态内容比
  /// 视口高时不溢出、可滚动；空间够时 [ConstrainedBox] 撑满并居中。
  Widget _stateScroll(Widget child) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final minHeight =
            constraints.hasBoundedHeight ? constraints.maxHeight : 0.0;
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: minHeight),
            child: child,
          ),
        );
      },
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _comments == null) {
      return _stateScroll(const AppStateView(
        kind: AppStateKind.loading,
        title: '正在加载 Bangumi 评论…',
      ));
    }
    if (_error != null) {
      return _stateScroll(AppErrorView(
        message: _error,
        onRetry: _loadComments,
        illustrationSeed: 'bgm.comments.error',
      ));
    }
    final comments = _comments;
    if (comments == null || comments.isEmpty) {
      return _stateScroll(AppStateView(
        kind: AppStateKind.empty,
        title: kBgmNoCommentsTitle,
        subtitle: 'Bangumi 上还没有人给这一集留言',
        actionLabel: '重试',
        onAction: _loadComments,
        illustrationSeed: 'bgm.comments.empty',
      ));
    }
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return ListView.builder(
      key: kBgmCommentsListKey,
      padding: EdgeInsets.fromLTRB(
        kSpace12,
        kSpace8,
        kSpace12,
        kSpace16 + bottomInset,
      ),
      itemCount: comments.length,
      itemBuilder: (context, i) => _buildCommentCard(context, comments[i]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return _stateScroll(const AppStateView(
        kind: AppStateKind.loading,
        title: '正在读取 Bangumi 匹配…',
      ));
    }
    final match = _match;
    if (match == null) {
      return _stateScroll(AppStateView(
        kind: AppStateKind.empty,
        title: kBgmNoMatchTitle,
        subtitle: '匹配番剧分集后，可从 Bangumi 读取这一集的评论',
        actionLabel: kBgmMatchActionLabel,
        onAction: _openMatchSheet,
        illustrationSeed: 'bgm.comments',
      ));
    }
    return Column(
      children: [
        _buildMatchHeader(context, match),
        if (_refreshError != null) _buildRefreshBanner(context),
        Expanded(child: _buildBody(context)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 匹配弹层（搜番剧 → 选条目 → 选分集）
// ---------------------------------------------------------------------------

/// 匹配 Bangumi 条目的底部弹层：关键词语搜索 → 点条目看分集 → 点分集
/// 返回 [BgmMatch]（由宿主保存映射并拉评论）。
class BgmMatchSheet extends StatefulWidget {
  final BgmApi api;

  /// 搜索框默认值（当前作品名 / 已匹配条目名）。
  final String initialKeyword;

  const BgmMatchSheet({
    super.key,
    required this.api,
    required this.initialKeyword,
  });

  @override
  State<BgmMatchSheet> createState() => _BgmMatchSheetState();
}

class _BgmMatchSheetState extends State<BgmMatchSheet> {
  late final TextEditingController _keywordCtrl =
      TextEditingController(text: widget.initialKeyword);

  List<BgmSubject> _subjects = const <BgmSubject>[];
  List<BgmEpisode> _episodes = const <BgmEpisode>[];
  BgmSubject? _selected;
  bool _searching = false;
  bool _loadingEpisodes = false;
  String? _error;

  @override
  void initState() {
    super.initState();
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
        _subjects = const <BgmSubject>[];
        _episodes = const <BgmEpisode>[];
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
      _episodes = const <BgmEpisode>[];
      _subjects = const <BgmSubject>[];
    });
    final res = await widget.api.searchSubjects(keyword);
    if (!mounted) return;
    setState(() {
      _searching = false;
      if (res.ok && res.data != null && res.data!.isNotEmpty) {
        _subjects = res.data!;
      } else {
        _subjects = const <BgmSubject>[];
        _error = res.message.isEmpty ? kBgmSearchNoResultMessage : res.message;
      }
    });
  }

  Future<void> _openSubject(BgmSubject subject) async {
    setState(() {
      _selected = subject;
      _loadingEpisodes = true;
      _error = null;
      _episodes = const <BgmEpisode>[];
    });
    final res = await widget.api.fetchEpisodes(subject.id);
    if (!mounted) return;
    setState(() {
      _loadingEpisodes = false;
      if (res.ok && res.data != null && res.data!.isNotEmpty) {
        _episodes = res.data!;
      } else {
        _episodes = const <BgmEpisode>[];
        _error = res.message.isEmpty ? kBgmNoEpisodesMessage : res.message;
      }
    });
  }

  void _pickEpisode(BgmSubject subject, BgmEpisode ep) {
    Navigator.of(context).pop(BgmMatch(
      subjectId: subject.id,
      episodeId: ep.id,
      subjectName: subject.displayName,
      episodeTitle: ep.displayTitle,
      at: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  Widget _buildSubjectList(BuildContext context) {
    if (_searching) return const SizedBox(height: 24);
    if (_subjects.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: kSpace16, vertical: kSpace12),
        child: Text(
          '输入番剧名称搜索，点一个条目看分集',
          style: TextStyle(color: kInkGray70, fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      // 外层整页已可滚：内层列表不再自己滚（避免手势被内层吞掉）
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _subjects.length,
      itemBuilder: (context, i) {
        final s = _subjects[i];
        final sub = s.name.trim().isNotEmpty &&
                s.name.trim() != s.displayName
            ? s.name.trim()
            : '';
        return ListTile(
          key: ValueKey('bgm-subject-$i'),
          dense: true,
          title: Text(
            s.displayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kTypeBody.copyWith(color: kInkBlack),
          ),
          subtitle: sub.isEmpty
              ? null
              : Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: kTypeBodyS.copyWith(color: kInkGray70),
                ),
          trailing: Icon(Icons.chevron_right, color: kInkGray50, size: 20),
          onTap: () => unawaited(_openSubject(s)),
        );
      },
    );
  }

  Widget _buildEpisodeList(BuildContext context) {
    if (_loadingEpisodes) return const SizedBox(height: 24);
    if (_episodes.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: kSpace16, vertical: kSpace12),
        child: Text(
          '暂无可选分集',
          style: TextStyle(color: kInkGray70, fontSize: 12),
        ),
      );
    }
    final subject = _selected!;
    return ListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: _episodes.length,
      itemBuilder: (context, i) {
        final ep = _episodes[i];
        final numText = ep.ep > 0 ? '第 ${formatBgmEpisodeNumber(ep.ep)} 集' : '';
        return ListTile(
          key: ValueKey('bgm-episode-$i'),
          dense: true,
          title: Text(
            ep.displayTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: kTypeBody.copyWith(color: kInkBlack),
          ),
          subtitle: numText.isEmpty ||
                  numText == ep.displayTitle
              ? null
              : Text(
                  numText,
                  style: kTypeBodyS.copyWith(color: kInkGray70),
                ),
          trailing: Icon(Icons.chevron_right, color: kInkGray50, size: 20),
          onTap: () => _pickEpisode(subject, ep),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    // 键盘避让：底部弹起键盘时把内容整体顶上去（横屏 / 矮窗下高度不够时
    // 整块内容可滚，不再报 BOTTOM OVERFLOWED）。
    return SafeArea(
      key: kBgmMatchSheetKey,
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
                const Expanded(
                  child: Text(
                    '匹配 Bangumi 条目',
                    style: kTypeTitleS,
                  ),
                ),
                IconButton(
                  key: kBgmMatchCloseKey,
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: Icon(Icons.close, color: kInkGray70, size: 20),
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
                    key: kBgmMatchKeywordKey,
                    controller: _keywordCtrl,
                    style: kTypeBody.copyWith(color: kInkBlack),
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      hintText: '番剧名称',
                      hintStyle: kTypeBody.copyWith(color: kInkGray50),
                      isDense: true,
                      filled: true,
                      fillColor: kPaperCool,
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
                  key: kBgmMatchSearchKey,
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.inkFill,
                    foregroundColor: palette.onInk,
                    minimumSize: const Size(64, 40),
                  ),
                  onPressed: _searching ? null : _search,
                  child: Text(_searching ? '搜索中…' : '搜索'),
                ),
              ],
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(kSpace16, kSpace8, kSpace16, 0),
              child: Text(
                _error!,
                key: kBgmMatchErrorKey,
                style: kTypeBodyS.copyWith(color: kError),
              ),
            ),
          if (_searching || _loadingEpisodes)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: kSpace16, vertical: kSpace8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          if (_selected != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(kSpace8, kSpace4, kSpace16, 0),
              child: Row(
                children: [
                  IconButton(
                    key: kBgmMatchBackKey,
                    tooltip: '返回搜索结果',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                      _selected = null;
                      _episodes = const <BgmEpisode>[];
                      _error = null;
                    }),
                    icon: Icon(Icons.arrow_back, color: kInkGray70, size: 20),
                  ),
                  Expanded(
                    child: Text(
                      _selected!.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: kTypeTitleS,
                    ),
                  ),
                ],
              ),
            ),
          _selected == null
              ? _buildSubjectList(context)
              : _buildEpisodeList(context),
          SizedBox(height: kSpace8 + MediaQuery.viewPaddingOf(context).bottom),
            ],
          ),
        ),
      ),
    );
  }
}
