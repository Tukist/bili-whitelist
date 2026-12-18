// Bangumi 评论视图（v2.98.0，AC 批）widget / 纯函数测试：
// - 有 `bgm:match` 映射 → 直接拉评论渲染（昵称 / 相对时间 / BBCode 文本 /
//   回复折叠：前 2 条 + 展开其余 N 条 + 收起）
// - 无映射 → 空态 + 「匹配 Bangumi 条目」按钮 → 匹配弹层（搜索 → 选条目 →
//   选分集）→ 记住映射（prefs `bgm:match`）→ 拉评论渲染
// - BBCode 解析纯函数：`[b]`/`[i]`/`[s]`/`[url]`/`[img]`、未知标签原样、
//   `(bgm38)` 原样、危险链接不可点；渲染层粗体 / 斜体 / 删除线 / 链接可点 /
//   图片可点（大图回调）
// - 失败态：无数据时 AppErrorView + 重试；已有旧数据刷新失败保留旧数据 +
//   banner + 重试成功清除；空评论 → 空态
//
// 全部走假 BgmApi（不访问真实 Bangumi 接口）。
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/services/bgm_api.dart';
import 'package:bili_whitelist_app/widgets/bangumi_comments_view.dart';

class _FakeBgmApi extends BgmApi {
  _FakeBgmApi({
    this.subjects = const <BgmSubject>[],
    this.episodes = const <BgmEpisode>[],
    this.comments = const <BgmComment>[],
  });

  List<BgmSubject> subjects;
  List<BgmEpisode> episodes;
  List<BgmComment> comments;

  BgmResult<List<BgmSubject>>? searchOverride;
  BgmResult<List<BgmEpisode>>? episodesOverride;
  BgmResult<List<BgmComment>>? commentsOverride;

  final List<String> searchCalls = [];
  final List<int> episodeCalls = [];
  final List<int> commentCalls = [];

  @override
  Future<BgmResult<List<BgmSubject>>> searchSubjects(String keyword) async {
    searchCalls.add(keyword);
    return searchOverride ?? BgmResult.ok(subjects);
  }

  @override
  Future<BgmResult<List<BgmEpisode>>> fetchEpisodes(int subjectId) async {
    episodeCalls.add(subjectId);
    return episodesOverride ?? BgmResult.ok(episodes);
  }

  @override
  Future<BgmResult<List<BgmComment>>> fetchComments(int episodeId) async {
    commentCalls.add(episodeId);
    return commentsOverride ?? BgmResult.ok(comments);
  }
}

Future<void> _pumpView(WidgetTester tester, Widget child,
    {Size size = const Size(360, 640)}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: child),
  ));
  await tester.pump();
  await tester.pump();
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxFrames = 40,
}) async {
  for (var i = 0; i < maxFrames && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

String _seedMatch(String mediaKey, Map<String, Object> value) => jsonEncode({
      mediaKey: value,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('Bbcode 解析纯函数', () {
    test('b / i / s / url（带参数与裸地址）/ img / 换行 / 颜文字原样 / 未知标签原样', () {
      final segs = parseBbcode(
        '[b]粗[/b][i]斜[/i][s]删[/s]\n'
        '[url=https://bgm.tv/x]链接[/url]'
        '[url]https://bgm.tv/y[/url]'
        '[img]https://lain.bgm.tv/a.png[/img] (bgm38) [color=red]原样[/color]',
      );
      final textSeqs = segs
          .where((s) => s.kind == BbcodeKind.text)
          .map((s) => s.text)
          .join();
      expect(segs.first.text, '粗');
      expect(segs.first.bold, isTrue);
      final italic = segs.firstWhere((s) => s.text == '斜');
      expect(italic.italic, isTrue);
      final strike = segs.firstWhere((s) => s.text == '删');
      expect(strike.strike, isTrue);
      expect(textSeqs, contains('\n'));

      final links = segs.where((s) => s.kind == BbcodeKind.link).toList();
      expect(links, hasLength(2));
      expect(links[0].text, '链接');
      expect(links[0].url, 'https://bgm.tv/x');
      expect(links[1].text, 'https://bgm.tv/y');
      expect(links[1].url, 'https://bgm.tv/y');

      final imgs = segs.where((s) => s.kind == BbcodeKind.image).toList();
      expect(imgs, hasLength(1));
      expect(imgs.single.url, 'https://lain.bgm.tv/a.png');

      expect(textSeqs, contains('(bgm38)'), reason: '颜文字原样保留');
      expect(textSeqs, contains('[color=red]原样[/color]'),
          reason: '未知标签当普通文本');
    });

    test('嵌套链接带外层粗体；未闭合标签宽松收尾；危险链接降级为普通文本', () {
      final nested = parseBbcode('[b][url=https://bgm.tv]粗链接[/url][/b]');
      expect(nested, hasLength(1));
      expect(nested.single.kind, BbcodeKind.link);
      expect(nested.single.bold, isTrue);
      expect(nested.single.url, 'https://bgm.tv');

      final unclosed = parseBbcode('[b]没关');
      expect(unclosed.single.text, '没关');
      expect(unclosed.single.bold, isTrue);

      final bad = parseBbcode('[url=javascript:alert(1)]点我[/url]');
      expect(bad.single.kind, BbcodeKind.text);
      expect(bad.single.text, '点我');

      final emptyImg = parseBbcode('前[img][/img]后');
      expect(emptyImg.where((s) => s.kind == BbcodeKind.image), isEmpty);
      expect(emptyImg.map((s) => s.text).join(), '前后');
    });
  });

  group('BbcodeText 渲染', () {
    testWidgets('样式 / 链接可点 / 图片可点 / 颜文字不丢', (tester) async {
      final openedUrls = <String>[];
      final openedImages = <String>[];
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BbcodeText(
              key: const ValueKey('bb'),
              keyPrefix: 't',
              text: '[b]粗体[/b] [i]斜体[/i] [s]删除[/s] '
                  '[url=https://bgm.tv]链接[/url] '
                  '[img]https://lain.bgm.tv/a.png[/img] (bgm38)',
              onOpenUrl: openedUrls.add,
              onOpenImage: openedImages.add,
            ),
          ),
        ),
      ));
      await tester.pump();

      final richText = tester.widget<RichText>(
        find
            .descendant(
              of: find.byKey(const ValueKey('bb')),
              matching: find.byType(RichText),
            )
            .first,
      );
      final spans = <TextSpan>[];
      void walk(InlineSpan span) {
        if (span is TextSpan) {
          if (span.text != null) spans.add(span);
          for (final child in span.children ?? const <InlineSpan>[]) {
            walk(child);
          }
        }
      }

      walk(richText.text);
      final bold = spans.firstWhere((s) => s.text == '粗体');
      expect(bold.style!.fontWeight, FontWeight.w700);
      final italic = spans.firstWhere((s) => s.text == '斜体');
      expect(italic.style!.fontStyle, FontStyle.italic);
      final strike = spans.firstWhere((s) => s.text == '删除');
      expect(strike.style!.decoration, TextDecoration.lineThrough);
      final link = spans.firstWhere((s) => s.text == '链接');
      expect(link.style!.decoration, TextDecoration.underline);
      expect(link.recognizer, isA<TapGestureRecognizer>());
      (link.recognizer! as TapGestureRecognizer).onTap!();
      expect(openedUrls, ['https://bgm.tv']);

      expect(richText.text.toPlainText(), contains('(bgm38)'));
      final imgFinder = find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey &&
            '${(w.key as ValueKey).value}'.startsWith('t-image-'),
      );
      expect(imgFinder, findsOneWidget);
      await tester.tap(imgFinder);
      expect(openedImages, ['https://lain.bgm.tv/a.png']);
    });
  });

  group('BangumiCommentsView', () {
    testWidgets('有映射直接渲染：昵称 / 时间 / BBCode 文本 / 回复折叠（前 2 条 + 展开其余）',
        (tester) async {
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      SharedPreferences.setMockInitialValues(<String, Object>{
        kBgmMatchPrefsKey: _seedMatch('cid:1001', {
          'subjectId': 253,
          'episodeId': 1027,
          'subjectName': '测试番组',
          'episodeTitle': '第1话',
          'at': 1700000000000,
        }),
      });
      final api = _FakeBgmApi(comments: [
        BgmComment(
          id: 101,
          userId: 1,
          nickname: '用户甲',
          avatar: '',
          createdAtSec: nowSec - 300,
          content: '评论正文[b]加粗[/b] (bgm38)',
          replies: const [
            BgmReply(id: 1, nickname: '回复者1', content: '回复1', createdAtSec: 0),
            BgmReply(id: 2, nickname: '回复者2', content: '回复2', createdAtSec: 0),
            BgmReply(id: 3, nickname: '回复者3', content: '回复3', createdAtSec: 0),
            BgmReply(id: 4, nickname: '回复者4', content: '回复4', createdAtSec: 0),
          ],
        ),
        BgmComment(
          id: 102,
          userId: 2,
          nickname: '用户乙',
          avatar: '',
          createdAtSec: 0,
          content: '第二条正文',
          replies: const [
            BgmReply(id: 5, nickname: '唯一回复者', content: '唯一回复', createdAtSec: 0),
          ],
        ),
      ]);

      await _pumpView(
        tester,
        BangumiCommentsView(
          mediaKey: 'cid:1001',
          initialKeyword: '测试番剧',
          api: api,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('用户甲').evaluate().isNotEmpty,
      );

      expect(api.commentCalls, [1027]);
      expect(find.text('来自 Bangumi · 测试番组 · 第1话'), findsOneWidget);
      expect(find.text('用户甲'), findsOneWidget);
      expect(find.text('用户乙'), findsOneWidget);
      expect(find.textContaining('分钟前'), findsOneWidget);
      expect(find.text('评论正文加粗 (bgm38)'), findsOneWidget);
      expect(find.text('第二条正文'), findsOneWidget);

      // 回复折叠：前 2 条显示，其余折叠
      expect(find.text('回复1'), findsOneWidget);
      expect(find.text('回复2'), findsOneWidget);
      expect(find.text('回复3'), findsNothing);
      expect(find.text('回复4'), findsNothing);
      expect(find.text('唯一回复'), findsOneWidget);
      expect(find.text('展开其余 2 条回复'), findsOneWidget);
      expect(find.text('收起回复'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('bgm-reply-expand-101')));
      await tester.pump();
      expect(find.text('回复3'), findsOneWidget);
      expect(find.text('回复4'), findsOneWidget);
      expect(find.text('收起回复'), findsOneWidget);
      expect(find.text('展开其余 2 条回复'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('bgm-reply-collapse-101')));
      await tester.pump();
      expect(find.text('回复3'), findsNothing);
      expect(find.text('展开其余 2 条回复'), findsOneWidget);
    });

    testWidgets('无映射空态 + 匹配流程：搜索 → 选条目 → 选分集 → 记住映射并渲染评论',
        (tester) async {
      final api = _FakeBgmApi(
        subjects: const [
          BgmSubject(id: 253, name: 'Cowboy Bebop', nameCn: '星际牛仔'),
        ],
        episodes: const [
          BgmEpisode(id: 1027, ep: 1, sort: 1, title: '第1话'),
        ],
        comments: const [
          BgmComment(
            id: 9001,
            userId: 7,
            nickname: '甲',
            avatar: '',
            createdAtSec: 0,
            content: '匹配后的评论',
          ),
        ],
      );

      await _pumpView(
        tester,
        BangumiCommentsView(
          mediaKey: 'cid:1001',
          initialKeyword: '星际牛仔',
          api: api,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text(kBgmNoMatchTitle).evaluate().isNotEmpty,
      );
      expect(find.text(kBgmNoMatchTitle), findsOneWidget);
      expect(find.text(kBgmMatchActionLabel), findsOneWidget);
      expect(api.commentCalls, isEmpty, reason: '无映射不发评论请求');

      await tester.tap(find.text(kBgmMatchActionLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(kBgmMatchSheetKey), findsOneWidget);
      final field = tester.widget<TextField>(find.byKey(kBgmMatchKeywordKey));
      expect(field.controller!.text, '星际牛仔');

      // 自动按默认关键词搜索 → 出现条目
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('bgm-subject-0')).evaluate().isNotEmpty,
      );
      expect(api.searchCalls, contains('星际牛仔'));
      expect(find.text('星际牛仔'), findsWidgets);

      // 手动改关键词再搜
      await tester.enterText(find.byKey(kBgmMatchKeywordKey), '进击的巨人');
      await tester.tap(find.byKey(kBgmMatchSearchKey));
      await tester.pump();
      await _pumpUntil(
        tester,
        () =>
            api.searchCalls.length >= 2 &&
            find.byKey(const ValueKey('bgm-subject-0')).evaluate().isNotEmpty,
      );
      expect(api.searchCalls.last, '进击的巨人');

      await tester.tap(find.byKey(const ValueKey('bgm-subject-0')));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('bgm-episode-0')).evaluate().isNotEmpty,
      );
      expect(api.episodeCalls, [253]);
      expect(find.text('第1话'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('bgm-episode-0')));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('匹配后的评论').evaluate().isNotEmpty,
      );
      // 等弹层退出动画走完（pop 结果先到，路由出树晚 250ms）
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(find.byKey(kBgmMatchSheetKey), findsNothing);
      expect(api.commentCalls, [1027]);
      expect(find.text('来自 Bangumi · 星际牛仔 · 第1话'), findsOneWidget);
      expect(find.text('匹配后的评论'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      final raw =
          jsonDecode(prefs.getString(kBgmMatchPrefsKey)!) as Map<String, dynamic>;
      final entry = raw['cid:1001'] as Map<String, dynamic>;
      expect(entry['subjectId'], 253);
      expect(entry['episodeId'], 1027);
      expect(entry['subjectName'], '星际牛仔');
      expect(entry['episodeTitle'], '第1话');
      expect(entry['at'], greaterThan(0));
    });

    testWidgets('失败态 → AppErrorView + 重试成功；刷新失败保留旧数据 + banner；空评论空态',
        (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        kBgmMatchPrefsKey: _seedMatch('ext:http://127.0.0.1/play/1', {
          'subjectId': 1,
          'episodeId': 1027,
          'subjectName': '番组',
          'episodeTitle': '第1话',
          'at': 1,
        }),
      });
      final api = _FakeBgmApi(comments: const [
        BgmComment(
          id: 1,
          userId: 1,
          nickname: '甲',
          avatar: '',
          createdAtSec: 0,
          content: '旧评论',
        ),
      ]);
      api.commentsOverride =
          const BgmResult.fail(BgmErrorKind.network, '网络错误，请检查网络后重试');

      await _pumpView(
        tester,
        BangumiCommentsView(
          mediaKey: 'ext:http://127.0.0.1/play/1',
          initialKeyword: '番组',
          api: api,
        ),
      );
      await _pumpUntil(
        tester,
        () => find.text('网络错误，请检查网络后重试').evaluate().isNotEmpty,
      );
      expect(find.text('网络错误，请检查网络后重试'), findsOneWidget);
      expect(find.text('旧评论'), findsNothing);

      // 点重试 → 成功渲染
      api.commentsOverride = null;
      await tester.tap(find.text('重试'));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('旧评论').evaluate().isNotEmpty,
      );
      expect(find.text('旧评论'), findsOneWidget);
      expect(find.text('网络错误，请检查网络后重试'), findsNothing);

      // 刷新失败 → 保留旧评论 + 顶部 banner
      api.commentsOverride =
          const BgmResult.fail(BgmErrorKind.parse, 'Bangumi 返回的数据无法解析');
      await tester.tap(find.byKey(kBgmRefreshKey));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.byKey(kBgmRefreshBannerKey).evaluate().isNotEmpty,
      );
      expect(find.byKey(kBgmRefreshBannerKey), findsOneWidget);
      expect(find.text('旧评论'), findsOneWidget, reason: '失败保留旧数据');
      expect(
        find.text('刷新失败：Bangumi 返回的数据无法解析（已保留当前评论）'),
        findsOneWidget,
      );

      // banner 里重试成功 → banner 消失、数据替换
      api.comments = const [
        BgmComment(
          id: 2,
          userId: 2,
          nickname: '乙',
          avatar: '',
          createdAtSec: 0,
          content: '新评论',
        ),
      ];
      api.commentsOverride = null;
      await tester.tap(find.descendant(
        of: find.byKey(kBgmRefreshBannerKey),
        matching: find.text('重试'),
      ));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text('新评论').evaluate().isNotEmpty,
      );
      expect(find.byKey(kBgmRefreshBannerKey), findsNothing);
      expect(find.text('旧评论'), findsNothing);
      expect(find.text('新评论'), findsOneWidget);

      // 空评论 → 空态
      api.commentsOverride =
          const BgmResult.fail(BgmErrorKind.empty, kBgmNoCommentsMessage);
      await tester.tap(find.byKey(kBgmRefreshKey));
      await tester.pump();
      await _pumpUntil(
        tester,
        () => find.text(kBgmNoCommentsTitle).evaluate().isNotEmpty,
      );
      expect(find.text(kBgmNoCommentsTitle), findsOneWidget);
      expect(find.text('新评论'), findsNothing);
    });

    testWidgets('横屏 + 键盘弹起（viewInsets 300）时匹配弹层不溢出（可滚）',
        (tester) async {
      final api = _FakeBgmApi(
        subjects: const [
          BgmSubject(id: 253, name: 'Cowboy Bebop', nameCn: '星际牛仔'),
        ],
        episodes: const [
          BgmEpisode(id: 1027, ep: 1, sort: 1, title: '第1话'),
        ],
      );
      // 横屏 2400x1080 @ 2.625 → 逻辑 914 x 411
      tester.view.devicePixelRatio = 2.625;
      tester.view.physicalSize = const Size(2400, 1080);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: BangumiCommentsView(
            mediaKey: 'cid:1001',
            initialKeyword: '星际牛仔',
            api: api,
          ),
        ),
      ));
      await _pumpUntil(
        tester,
        () => find.text(kBgmMatchActionLabel).evaluate().isNotEmpty,
      );
      await tester.tap(find.text(kBgmMatchActionLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(kBgmMatchSheetKey), findsOneWidget);
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('bgm-subject-0')).evaluate().isNotEmpty,
      );

      // 模拟软键盘弹起（逻辑高度 300 → 物理 300 * 2.625）
      tester.view.viewInsets = const FakeViewPadding(bottom: 300 * 2.625);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      expect(tester.takeException(), isNull,
          reason: '横屏弹键盘时弹层底部不得溢出');
      expect(find.byKey(kBgmMatchSheetKey), findsOneWidget);
      expect(find.byKey(kBgmMatchKeywordKey), findsOneWidget);
      expect(find.byType(SingleChildScrollView), findsWidgets,
          reason: '内容放在可滚容器里，矮窗可滚不溢出');
    });
  });
}
