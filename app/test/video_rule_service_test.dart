// 视频规则源服务（N2）：原生 HTML 解析 + 搜索 / 详情 / 去重的单测。
//
// 这一层不碰网络：所有抓页都由假 [RulePageFetcher] 提供（真实实现是 Dio），
// 所以这里测的是真正可能出错的三块：
// 1. 地址模板替换与相对链接归一（规则里最常见、也最容易静默错的）；
// 2. 「列表出节点、字段相对节点」的解析语义（含去重保序）；
// 3. 单源失败隔离与「永不抛」。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/book_rule/selector.dart';
import 'package:bili_whitelist_app/services/video_rule_html.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';

/// 按路径返回假页面；未命中的路径抛「连不上」。
RulePageFetcher _fetcher(
  Map<String, String> pages, {
  String base = 'http://127.0.0.1:8080',
  List<Uri>? requested,
}) {
  return (uri, headers) async {
    requested?.add(uri);
    final body = pages[uri.path];
    if (body == null) {
      throw RuleFetchException('站点返回 HTTP 404');
    }
    return RulePage(url: '$base${uri.path}', body: body);
  };
}

VideoRule _rule({
  String name = '测试源',
  String baseUrl = 'http://127.0.0.1:8080/',
  String searchUrl = '/search?q=@keyword',
  String list = 'css:.result-item',
  String listName = 'css:.title@text',
  String listHref = 'css:a@href',
  String roads = 'css:.road',
  String episodes = 'css:a',
  bool enabled = true,
}) =>
    parseVideoRule({
      'name': name,
      'baseUrl': baseUrl,
      'enabled': enabled,
      'search': {
        'url': searchUrl,
        'list': list,
        'name': listName,
        'href': listHref,
      },
      'chapters': {
        'roads': roads,
        'episodes': episodes,
      },
    });

const String _kSearchHtml = '''
<html><body>
  <ul class="results">
    <li class="result-item"><a href="/detail"><span class="title">测试番剧</span></a></li>
    <li class="result-item"><a href="/detail"><span class="title">测试番剧（重复）</span></a></li>
    <li class="result-item"><a href="detail2"><span class="title">第二部</span></a></li>
    <li class="result-item"><span class="title">没有链接的一条</span></li>
  </ul>
</body></html>
''';

const String _kDetailHtml = '''
<html><body>
  <h1> 测试番剧 </h1>
  <div class="road">
    <a href="/play/1">第1集</a>
    <a href="/play/2">第2集</a>
    <a href="/play/2">第2集（重复）</a>
  </div>
  <div class="road">
    <a href="/play/1?line=2">线路二 第1集</a>
    <a href="/play/2?line=2">线路二 第2集</a>
    <a href="/play/3?line=2">线路二 第3集</a>
  </div>
  <div class="road"></div>
</body></html>
''';

void main() {
  group('地址模板与相对链接（纯函数）', () {
    test('@keyword 替换成 URL 编码', () {
      expect(
        applyRuleKeyword('https://x/search?q=@keyword&p=1', '斗破 苍穹'),
        'https://x/search?q=%E6%96%97%E7%A0%B4+%E8%8B%8D%E7%A9%B9&p=1',
      );
    });

    test('没有占位符时追加 keyword 参数', () {
      expect(applyRuleKeyword('https://x/search', 'abc'), 'https://x/search?keyword=abc');
      expect(
        applyRuleKeyword('https://x/search?type=1', 'abc'),
        'https://x/search?type=1&keyword=abc',
      );
    });

    test('相对链接按 baseUrl 归一', () {
      expect(resolveRuleUrl('/detail', 'https://site/'), 'https://site/detail');
      expect(resolveRuleUrl('detail/2', 'https://site/a/'), 'https://site/a/detail/2');
      expect(resolveRuleUrl('//cdn.x/v/1', 'https://site/'), 'https://cdn.x/v/1');
      expect(resolveRuleUrl('http://x/y', 'https://site/'), 'http://x/y');
    });

    test('同主机同端口：协议跟着 baseUrl（O2，照 Kazumi normalizeEpisodeUrl）', () {
      // 站点自己吐 http 链接、但只有 https 能连（agedm 就是这样）
      expect(
        resolveRuleUrl('http://site/detail/1', 'https://site/'),
        'https://site/detail/1',
      );
      expect(
        resolveRuleUrl('http://site:8080/detail/1', 'https://site/'),
        'http://site:8080/detail/1',
        reason: '端口不同就是另一个站，不能改协议',
      );
      expect(
        resolveRuleUrl('http://other/detail/1', 'https://site/'),
        'http://other/detail/1',
        reason: '跨站链接不动',
      );
    });

    test('不可抓的地址返回空串', () {
      expect(resolveRuleUrl('javascript:void(0)', 'https://site/'), '');
      expect(resolveRuleUrl('#', 'https://site/'), '');
      expect(resolveRuleUrl('', 'https://site/'), '');
      expect(resolveRuleUrl('ftp://x/1.mp4', 'https://site/'), '');
    });
  });

  group('原生 HTML 解析', () {
    test('标签 / 属性 / 文本 / 实体 / 隐式闭合', () {
      final doc = parseHtml(
        '<div class=a>甲<p>一段<br>文字<p>第二段'
        '<ul><li>一<li>二</ul><span data-x="&amp;&lt;">&nbsp;尾</span></div>',
      );
      final div = evaluateSelector(doc, parseSelector('div.a')).single.node;
      expect(div.text, contains('甲'));
      expect(div.text, contains('第二段'));
      // 隐式闭合：两个 p 是两个兄弟，不是嵌套
      final ps = evaluateSelector(doc, parseSelector('css:p'));
      expect(ps, hasLength(2));
      final lis = evaluateSelector(doc, parseSelector('css:li'));
      expect(lis, hasLength(2));
      final span = evaluateSelector(doc, parseSelector('css:span')).single.node;
      expect(span.attribute('data-x'), '&<');
      expect(span.text, '尾');
    });

    test('CSS 类 / 属性 / 子代与后代', () {
      final doc = parseHtml(
        '<div class="box"><ul><li class="row"><a href="/1">一</a></li>'
        '<li class="row"><a href="/2">二</a></li></ul></div>',
      );
      expect(evaluateSelector(doc, parseSelector('css:.box > ul li a')), hasLength(2));
      expect(evaluateSelector(doc, parseSelector('css:li.row:nth-child(1)')), isEmpty);
      expect(
        evaluateSelector(doc, parseSelector('css:a[href="/2"]')).single.value,
        '二',
      );
      // `@href` 取属性
      expect(
        evaluateSelector(doc, parseSelector('class.row.1@a@href')).single.value,
        '/2',
      );
    });

    test('XPath 子集：//、/、[N]、[@attr]', () {
      final doc = parseHtml(
        '<html><body><div class="a"><a href="/1">一</a></div>'
        '<div class="a"><a href="/2">二</a></div></body></html>',
      );
      expect(evaluateSelector(doc, parseSelector('xpath://a')), hasLength(2));
      expect(
        evaluateSelector(doc, parseSelector("xpath://div[@class='a'][2]//a")).single.value,
        '二',
      );
      // O2 起 `contains(@attr,'v')` / `starts-with(@attr,'v')` 会算了
      // （Kazumi 规则里最常见的两种谓词；语义是 XPath 1.0 的字符串函数）
      expect(
        evaluateSelector(doc, parseSelector('xpath://div[contains(@class,"a")]')),
        hasLength(2),
      );
      expect(
        evaluateSelector(doc, parseSelector('xpath://a[starts-with(@href,"/2")]')),
        hasLength(1),
      );
      expect(
        evaluateSelector(doc, parseSelector('xpath://a[contains(@href,"/3")]')),
        isEmpty,
      );
      // 仍然算不了的写法返回空（不抛）
      expect(
        evaluateSelector(doc, parseSelector('xpath://div[contains(text(),"a")]')),
        isEmpty,
      );
      expect(
        evaluateSelector(doc, parseSelector('xpath://a/following-sibling::b')),
        isEmpty,
      );
    });

    test('畸形 HTML 不抛', () {
      for (final html in <String>[
        '<div><p>没有闭合',
        '</div></span><a href=',
        '<scr<script>ipt>alert(1)</script>',
        '<a href="x>y">z</a>',
        '',
      ]) {
        expect(() => parseHtml(html), returnsNormally);
      }
    });
  });

  group('searchAll', () {
    test('按源分组、相对链接归一、同 URL 去重保序、无链接条目丢弃', () async {
      final requested = <Uri>[];
      final service = VideoRuleService(
        fetcher: _fetcher({'/search': _kSearchHtml}, requested: requested),
      );
      final groups = await service.searchAll(
        '测试',
        rules: [_rule()],
      );
      expect(groups, hasLength(1));
      expect(groups.single.status, RuleSearchStatus.ok);
      expect(groups.single.items.map((e) => e.name).toList(),
          ['测试番剧', '第二部']);
      expect(groups.single.items.first.url, 'http://127.0.0.1:8080/detail');
      expect(groups.single.items.last.url, 'http://127.0.0.1:8080/detail2');
      expect(requested.single.queryParameters['q'], '测试',
          reason: '关键词要 URL 编码后进查询串');
    });

    test('单源失败不影响其它源（顺序保持）', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({'/search': _kSearchHtml}),
      );
      final groups = await service.searchAll('测试', rules: [
        _rule(name: '坏源', searchUrl: '/missing'),
        _rule(name: '好源'),
      ]);
      expect(groups.map((g) => g.sourceName).toList(), ['坏源', '好源']);
      expect(groups.first.status, RuleSearchStatus.error);
      expect(groups.first.message, contains('404'));
      expect(groups.last.status, RuleSearchStatus.ok);
    });

    test('停用的源不生成分组；永不抛（fetcher 直接抛异常）', () async {
      final service = VideoRuleService(
        fetcher: (uri, headers) async => throw StateError('boom'),
      );
      final groups = await service.searchAll('测试', rules: [
        _rule(name: '停用源', enabled: false),
        _rule(name: '炸了的源'),
      ]);
      expect(groups, hasLength(1));
      expect(groups.single.status, RuleSearchStatus.error);
      expect(groups.single.message, contains('boom'));
    });

    test('JS 规则 / 缺列表规则 → unsupported（不发请求）', () async {
      var calls = 0;
      final service = VideoRuleService(fetcher: (uri, headers) async {
        calls++;
        return RulePage(url: uri.toString(), body: _kSearchHtml);
      });
      final groups = await service.searchAll('x', rules: [
        _rule(name: 'JS源', list: '<js>result</js>'),
        _rule(name: '空规则', list: ''),
      ]);
      expect(groups.map((g) => g.status).toList(),
          [RuleSearchStatus.unsupported, RuleSearchStatus.unsupported]);
      expect(calls, 0, reason: '跑不了的规则不该发请求');
    });

    test('列表匹配到但取不到链接 → error（不是 noResult）', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({'/search': _kSearchHtml}),
      );
      final groups = await service.searchAll(
        'x',
        rules: [
          _rule(list: 'css:.result-item', listHref: 'css:.none@text'),
        ],
      );
      expect(groups.single.status, RuleSearchStatus.error);
      expect(groups.single.message, contains('链接'));
    });
  });

  group('loadDetail', () {
    test('两条线路、集去重保序、空线路丢弃、标题取 h1', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({'/detail': _kDetailHtml}),
      );
      final result = await service.loadDetail(_rule(), '/detail');
      expect(result.ok, isTrue);
      expect(result.title, '测试番剧');
      expect(result.roads, hasLength(2));
      expect(result.roads.first.name, '线路 1');
      expect(result.roads.first.episodes.map((e) => e.name).toList(),
          ['第1集', '第2集']);
      expect(result.roads.last.episodes, hasLength(3));
      expect(result.roads.last.episodes.first.url,
          'http://127.0.0.1:8080/play/1?line=2');
      expect(result.totalEpisodes, 5);
    });

    test('没有 roads 规则时整页当一条线路', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({'/detail': _kDetailHtml}),
      );
      final result = await service.loadDetail(_rule(roads: ''), '/detail');
      expect(result.ok, isTrue);
      expect(result.roads, hasLength(1));
      expect(result.roads.single.episodes, hasLength(5),
          reason: '整页 6 个链接，其中 /play/2 出现两次 → 去重后 5 条');
    });

    test('规则不支持 → ruleLikelyBroken（不是网络错误）', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({'/detail': _kDetailHtml}),
      );
      final js = await service.loadDetail(
        _rule(episodes: '<js>result</js>'),
        '/detail',
      );
      expect(js.error, contains('规则可能已失效'));
      expect(js.ruleLikelyBroken, isTrue);

      final noEpisodes = await service.loadDetail(_rule(episodes: ''), '/detail');
      expect(noEpisodes.ruleLikelyBroken, isTrue);
    });

    test('抓取失败 → 网络错误（不算规则坏）', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({'/detail': _kDetailHtml}),
      );
      final result = await service.loadDetail(_rule(), '/nope');
      expect(result.ok, isFalse);
      expect(result.error, contains('打开详情页失败'));
      expect(result.ruleLikelyBroken, isFalse);
    });

    test('页面结构变了 → ruleLikelyBroken', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({
          '/detail': '<html><body><div class="nothing"></div></body></html>',
        }),
      );
      final result = await service.loadDetail(_rule(), '/detail');
      expect(result.ruleLikelyBroken, isTrue);
      expect(result.error, contains('没有解析出剧集'));
    });
  });

  group('去重纯函数', () {
    test('集按 URL 去重保序', () {
      final out = dedupeRuleEpisodes(const [
        RuleEpisode(name: '1', url: 'a'),
        RuleEpisode(name: '2', url: 'b'),
        RuleEpisode(name: '1dup', url: 'a'),
        RuleEpisode(name: 'empty', url: ' '),
      ]);
      expect(out.map((e) => e.url).toList(), ['a', 'b']);
    });

    test('线路按「集列表」去重、名字重排', () {
      final out = dedupeRuleRoads(const [
        RuleRoad(name: '线路 1', episodes: [RuleEpisode(name: '1', url: 'a')]),
        RuleRoad(name: '线路 2', episodes: [RuleEpisode(name: '1', url: 'a')]),
        RuleRoad(name: '空的', episodes: []),
        RuleRoad(name: '线路 3', episodes: [RuleEpisode(name: '2', url: 'b')]),
      ]);
      expect(out.map((r) => r.name).toList(), ['线路 1', '线路 2']);
      expect(out.last.episodes.single.url, 'b');
    });
  });

  group('选择器支持判定', () {
    test('伪类 / JS / 空规则', () {
      expect(videoRuleSelectorProblem('css:li:first-child'), isNotNull);
      expect(videoRuleSelectorProblem('css:ul li a'), isNull);
      expect(videoRuleSelectorProblem('<js>result</js>'), isNotNull);
      expect(videoRuleSelectorProblem(''), isNull);
    });
  });

  // ==================== O2：跨源匹配 ====================

  group('normalizeEpisodeName（纯函数）', () {
    test('中文数字 / 全角数字 / 阿拉伯数字归一', () {
      expect(normalizeEpisodeName('第三集'), '第3集');
      expect(normalizeEpisodeName('第３集'), '第3集');
      expect(normalizeEpisodeName('第 3 集'), '第3集');
      expect(normalizeEpisodeName('第十二集'), '第12集');
      expect(normalizeEpisodeName('第二十三集'), '第23集');
      expect(normalizeEpisodeName('第一百零五集'), '第105集');
    });

    test('去装饰：括号 / 标点 / 常见后缀 / 大小写', () {
      expect(normalizeEpisodeName('【第3集】高清'), '第3集');
      expect(normalizeEpisodeName('第3集 - 蓝光'), '第3集');
      expect(normalizeEpisodeName('EP.03'), 'ep03');
      expect(normalizeEpisodeName('  '), '');
    });

    test('集号解析：第N > N集/话 > 最后一个数字', () {
      expect(episodeNumberOf('第十二集'), 12);
      expect(episodeNumberOf('12话'), 12);
      expect(episodeNumberOf('EP03'), 3);
      expect(episodeNumberOf('大结局'), isNull);
    });
  });

  group('matchEpisode（三级优先级 + 宁可不切）', () {
    const episodes = [
      RuleEpisode(name: '第1集', url: 'a'),
      RuleEpisode(name: '第二集', url: 'b'),
      RuleEpisode(name: '12话', url: 'c'),
      RuleEpisode(name: '第3集预告', url: 'd'),
    ];

    test('① 集名归一后完全相等', () {
      expect(matchEpisode(episodes, name: '第2集')?.url, 'b');
      expect(matchEpisode(episodes, name: '第 2 集')?.url, 'b');
      expect(matchEpisode(episodes, name: '第一集')?.url, 'a');
    });

    test('② 集号相等（集名写法不同也能配）', () {
      // 「第12集」与「12话」归一后不相等，但集号都是 12
      expect(matchEpisode(episodes, name: '第12集')?.url, 'c');
      // 集名解析不出号码时，用调用方给的 1 起集号兜底
      expect(matchEpisode(episodes, name: '大结局', index: 1)?.url, 'a');
    });

    test('③ 集名包含（前两级都没命中才放宽）', () {
      expect(matchEpisode(episodes, name: '预告')?.url, 'd');
    });

    test('匹配不到返回 null（不乱配）', () {
      expect(matchEpisode(episodes, name: '第9集'), isNull);
      expect(matchEpisode(episodes, name: '大结局'), isNull);
      expect(matchEpisode(const [], name: '第1集'), isNull);
      expect(matchEpisode(episodes), isNull);
    });
  });

  group('findAlternativeSources（跨源，永不抛）', () {
    test('某个源搜索失败时继续下一个', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({
          '/b/search': _searchHtmlFor('/b/detail'),
          '/b/detail': _detailHtmlFor('/b/play', 2),
        }),
      );
      final matches = await service.findAlternativeSources(
        current: _rule(name: '当前源'),
        workTitle: '测试番剧',
        episodeName: '第2集',
        episodeIndex: 1,
        candidates: [
          _rule(name: '坏源', searchUrl: '/c/search'),
          _rule(name: '好源', baseUrl: 'http://127.0.0.1:8081/', searchUrl: '/b/search'),
        ],
      );
      expect(matches, hasLength(1));
      expect(matches.single.rule.name, '好源');
      expect(matches.single.episode.url, contains('/b/play/2'));
    });

    test('最多返回 2 条（命中即收手）', () async {
      final service = VideoRuleService(
        fetcher: _fetcher({
          '/b/search': _searchHtmlFor('/b/detail'),
          '/b/detail': _detailHtmlFor('/b/play', 3),
          '/d/search': _searchHtmlFor('/d/detail'),
          '/d/detail': _detailHtmlFor('/d/play', 3),
          '/e/search': _searchHtmlFor('/e/detail'),
          '/e/detail': _detailHtmlFor('/e/play', 3),
        }),
      );
      final matches = await service.findAlternativeSources(
        current: _rule(name: '当前源'),
        workTitle: '测试番剧',
        episodeName: '第1集',
        episodeIndex: 0,
        candidates: [
          _rule(name: '源B', baseUrl: 'http://b.example/', searchUrl: '/b/search'),
          _rule(name: '源D', baseUrl: 'http://d.example/', searchUrl: '/d/search'),
          _rule(name: '源E', baseUrl: 'http://e.example/', searchUrl: '/e/search'),
        ],
      );
      expect(matches.length, lessThanOrEqualTo(2));
      expect(matches, hasLength(2));
    });

    test('预算用尽不再尝试后面的源', () async {
      var calls = 0;
      final service = VideoRuleService(fetcher: (uri, headers) async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        return RulePage(url: uri.toString(), body: _searchHtmlFor('/detail'));
      });
      final stopwatch = Stopwatch()..start();
      final matches = await service.findAlternativeSources(
        current: _rule(name: '当前源'),
        workTitle: '测试番剧',
        episodeName: '第1集',
        episodeIndex: 0,
        candidates: [
          _rule(name: '慢1', baseUrl: 'http://s1.example/', searchUrl: '/s1/search'),
          _rule(name: '慢2', baseUrl: 'http://s2.example/', searchUrl: '/s2/search'),
          _rule(name: '慢3', baseUrl: 'http://s3.example/', searchUrl: '/s3/search'),
          _rule(name: '慢4', baseUrl: 'http://s4.example/', searchUrl: '/s4/search'),
        ],
        budgetMs: 50,
      );
      stopwatch.stop();
      expect(matches, isEmpty);
      expect(calls, lessThanOrEqualTo(2),
          reason: '并发 2，预算一到就不再起新的源');
      expect(stopwatch.elapsedMilliseconds, lessThan(2000),
          reason: '不该等满每个源的 20 秒超时');
    });

    test('地址为空 / 没有候选源 → 空列表，不联网', () async {
      var calls = 0;
      final service = VideoRuleService(fetcher: (uri, headers) async {
        calls++;
        return RulePage(url: uri.toString(), body: '');
      });
      expect(
        await service.findAlternativeSources(
          current: _rule(),
          workTitle: '',
          episodeName: '第1集',
          episodeIndex: 0,
          candidates: [_rule(name: '其它源')],
        ),
        isEmpty,
      );
      expect(
        await service.findAlternativeSources(
          current: _rule(),
          workTitle: '测试番剧',
          episodeName: '第1集',
          episodeIndex: 0,
          candidates: const [],
        ),
        isEmpty,
      );
      expect(calls, 0);
    });
  });

  // ==================== S 批：XPath 文本谓词 / 轴 / 联合 ====================
  group('XPath S 批：text() 谓词 / 轴 / 联合', () {
    const html = '''
<html><body>
  <ul class="eps">
    <li><a href="/1">1</a></li>
    <li><a href="/2">2</a></li>
    <li><a href="/3">3</a></li>
    <li><a href="/4"> 4 </a></li>
  </ul>
</body></html>
''';

    test("text()='v' 与 text()=\"v\" 只匹配自身文字相等的节点", () {
      final doc = parseHtml(html);
      expect(
        evaluateSelector(doc, parseSelector("xpath://a[text()='1']"))
            .map((h) => h.value)
            .toList(),
        ['1'],
      );
      expect(
        evaluateSelector(doc, parseSelector('xpath://a[text()="2"]'))
            .map((h) => h.value)
            .toList(),
        ['2'],
      );
      // HTML 空白折叠后比较
      expect(
        evaluateSelector(doc, parseSelector("xpath://a[text()='4']"))
            .map((h) => h.node.attribute('href'))
            .toList(),
        ['/4'],
      );
      expect(
        evaluateSelector(doc, parseSelector("xpath://a[text()='9']")),
        isEmpty,
      );
    });

    test('parent:: / following-sibling:: / preceding-sibling:: / child::', () {
      final doc = parseHtml(html);
      expect(
        evaluateSelector(
                doc, parseSelector("xpath://a[text()='2']/parent::li"))
            .map((h) => h.node.tag)
            .toList(),
        ['li'],
      );
      expect(
        evaluateSelector(doc,
                parseSelector("xpath://a[text()='2']/parent::li/following-sibling::li/a@href"))
            .map((h) => h.value)
            .toList(),
        ['/3', '/4'],
      );
      expect(
        evaluateSelector(doc,
                parseSelector("xpath://a[text()='3']/parent::li/preceding-sibling::li/a@href"))
            .map((h) => h.value)
            .toList(),
        ['/1', '/2'],
      );
      expect(
        evaluateSelector(doc,
                parseSelector('xpath://ul/child::li/child::a@href'))
            .map((h) => h.value)
            .toList(),
        ['/1', '/2', '/3', '/4'],
      );
    });

    test('联合按 HTML 文档顺序合并去重（不是表达式顺序）', () {
      final doc = parseHtml(html);
      final nodes = selectXPath(
        doc,
        "//a[text()='3'] | //a[text()='1'] | //a[text()='1']",
      );
      expect(
        nodes.map((n) => n.attribute('href')).toList(),
        ['/1', '/3'],
        reason: '表达式先写 3 再写 1，结果仍按文档顺序且去重',
      );
      // 通过 evaluateSelector + 整条规则取值后缀再确认一次
      final hits = evaluateSelector(
        doc,
        parseSelector("xpath://a[text()='3'] | //a[text()='1']@href"),
      );
      expect(hits.map((h) => h.value).toList(), ['/1', '/3']);
    });

    test('DM84 的 chapterResult 整条表达式能解析出全部集', () {
      const dm84 = "//a[text()='1']/parent::li/a | "
          "//a[text()='1']/parent::li/following-sibling::li/a | "
          "//a[text()='1']/parent::li/preceding-sibling::li/a | "
          '//li/a';
      final doc = parseHtml(html);
      expect(
        selectXPath(doc, dm84).map((n) => n.attribute('href')).toList(),
        ['/1', '/2', '/3', '/4'],
      );
      expect(
        evaluateSelector(doc, parseSelector('xpath:$dm84@href'))
            .map((h) => h.value)
            .toList(),
        ['/1', '/2', '/3', '/4'],
      );
      expect(videoRuleSelectorProblem('xpath:$dm84'), isNull);
    });

    test('不支持的轴 / contains(text()) 仍静态报错，支持的写法返回 null', () {
      expect(videoRuleSelectorProblem("xpath://a[text()='1']"), isNull);
      expect(videoRuleSelectorProblem('xpath://a[text()="1"]'), isNull);
      expect(videoRuleSelectorProblem('xpath://a/parent::li'), isNull);
      expect(videoRuleSelectorProblem('xpath://a/following-sibling::li'), isNull);
      expect(videoRuleSelectorProblem('xpath://a/preceding-sibling::li'), isNull);
      expect(videoRuleSelectorProblem('xpath://ul/child::li'), isNull);
      expect(videoRuleSelectorProblem('xpath://a | //li/a'), isNull);

      expect(videoRuleSelectorProblem('xpath://a/following::b'), contains('轴'));
      expect(videoRuleSelectorProblem('xpath://a/ancestor::ul'), contains('轴'));
      expect(videoRuleSelectorProblem('xpath://a/descendant::b'), contains('轴'));
      expect(
        videoRuleSelectorProblem('xpath://div[contains(text(),"a")]'),
        contains('contains(text()'),
      );
      // 运行时也绝不猜语义：不支持的轴返回空（不抛）
      final doc = parseHtml(html);
      expect(selectXPath(doc, '//a/following::b'), isEmpty);
    });
  });

  // ==================== U 批：API 模式搜索 / 章节 ====================

  group('API 模式搜索', () {
    test('GET：query 关键词替换 / headers / 结果拼接 / 去重 / 相对地址归一', () async {
      RuleApiRequest? seen;
      var calls = 0;
      final service = VideoRuleService(apiFetcher: (request) async {
        calls++;
        seen = request;
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'list': [
              {'name': '斗破苍穹', 'id': 12},
              {'name': '斗破苍穹', 'id': 12},
              {'name': '第二部', 'id': 13},
              {'name': '没有 id'},
            ],
          }),
        );
      });
      final rule = _apiRule(
        searchConfig: _apiSearchConfig(
          query: {'mid': '1', 'wd': '@keyword'},
          headers: {'Accept': 'application/json'},
          sourceTemplate: '/anime/@source.html',
        ),
      );

      final groups = await service.searchAll('斗破 苍穹', rules: [rule]);
      expect(calls, 1);
      expect(seen!.method, 'GET');
      expect(seen!.query, {'mid': '1', 'wd': '斗破 苍穹'});
      expect(seen!.url.queryParameters['wd'], '斗破 苍穹');
      expect(seen!.url.path, '/api/search');
      expect(seen!.headers['Accept'], 'application/json');
      expect(seen!.body, isNull);

      final group = groups.single;
      expect(group.status, RuleSearchStatus.ok);
      expect(group.items.map((e) => e.name).toList(), ['斗破苍穹', '第二部']);
      expect(group.items.first.url, 'http://127.0.0.1:8080/anime/12.html');
      expect(group.items.first.source, '12');
      expect(group.items.last.url, 'http://127.0.0.1:8080/anime/13.html');
    });

    test('POST JSON：嵌套模板变量替换，Content-Type 自动补；空列表 noResult', () async {
      RuleApiRequest? seen;
      final service = VideoRuleService(apiFetcher: (request) async {
        seen = request;
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({'data': <Object?>[]}),
        );
      });
      final rule = _apiRule(
        searchConfig: _apiSearchConfig(
          method: 'POST',
          query: {'limit': 30},
          bodyType: 'json',
          body: {
            'keyword': '@keyword',
            'sort': 'match',
            'filter': {
              'type': [2],
            },
          },
          listPath: r'$.data[*]',
          namePath: r'$.name_cn',
        ),
      );

      final groups = await service.searchAll('测试', rules: [rule]);
      expect(seen!.method, 'POST');
      expect(seen!.query, {'limit': '30'});
      expect(seen!.bodyType, 'json');
      expect(jsonDecode(seen!.body as String), {
        'keyword': '测试',
        'sort': 'match',
        'filter': {
          'type': [2],
        },
      });
      expect(seen!.headers['Content-Type'], 'application/json');
      expect(groups.single.status, RuleSearchStatus.noResult);
    });

    test('POST 表单：key/value 编码成 form 串', () async {
      RuleApiRequest? seen;
      final service = VideoRuleService(apiFetcher: (request) async {
        seen = request;
        return RulePage(url: request.url.toString(), body: '{"list":[]}');
      });
      final rule = _apiRule(
        searchConfig: _apiSearchConfig(
          method: 'POST',
          bodyType: 'form',
          body: {'wd': '@keyword', 'p': 1},
        ),
      );
      await service.searchAll('测试', rules: [rule]);
      expect(seen!.method, 'POST');
      expect(seen!.bodyType, 'form');
      expect(seen!.body, 'wd=%E6%B5%8B%E8%AF%95&p=1');
      expect(seen!.headers['Content-Type'], 'application/x-www-form-urlencoded');
    });

    test('搜索结果缺 sourceTemplate 时用原始 source 按 baseUrl 归一', () async {
      final service = VideoRuleService(apiFetcher: (request) async {
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'list': [
              {'name': '甲', 'id': '123'},
            ],
          }),
        );
      });
      final rule = _apiRule(
        searchConfig: _apiSearchConfig(sourceTemplate: ''),
      );
      final groups = await service.searchAll('x', rules: [rule]);
      expect(groups.single.items.single.url, 'http://127.0.0.1:8080/123');
      expect(groups.single.items.single.source, '123');
    });
  });

  group('API 模式章节', () {
    test('nested：两条线路，相对地址按 baseUrl 归一，空线路丢弃', () async {
      RuleApiRequest? seen;
      final service = VideoRuleService(apiFetcher: (request) async {
        seen = request;
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'data': {
              'roads': [
                {
                  'name': '线路甲',
                  'episodes': [
                    {'name': '第1集', 'url': '/play/1'},
                    {'name': '第2集', 'url': 'https://cdn.example/2.m3u8'},
                  ],
                },
                {
                  'name': '线路乙',
                  'episodes': [
                    {'name': '', 'url': '/play/b1'},
                  ],
                },
                {'name': '空线路', 'episodes': <Object?>[]},
              ],
            },
          }),
        );
      });
      final rule = _apiRule(
        chapterConfig: {
          'request': {
            'method': 'GET',
            'url': 'http://127.0.0.1:8080/api/chapters',
            'query': {'id': '@source'},
          },
          'format': 'nested',
          'roadsPath': r'$.data.roads[*]',
          'episodesPath': r'$.episodes[*]',
          'episodeNamePath': r'$.name',
          'episodeUrlPath': r'$.url',
        },
      );

      final result = await service.loadDetail(
        rule,
        'http://127.0.0.1:8080/anime/12.html',
        source: '12',
      );
      expect(result.ok, isTrue);
      expect(seen!.query['id'], '12',
          reason: '章节接口的 @source 用原始 source，不是归一后的 URL');
      expect(result.roads, hasLength(2));
      expect(result.roads.first.episodes.map((e) => e.name).toList(),
          ['第1集', '第2集']);
      expect(result.roads.first.episodes.first.url,
          'http://127.0.0.1:8080/play/1');
      expect(result.roads.first.episodes.last.url,
          'https://cdn.example/2.m3u8');
      expect(result.roads.last.episodes.single.name, '第1集');
      expect(result.roads.last.episodes.single.url,
          'http://127.0.0.1:8080/play/b1');
    });

    test('nested + episodePage：模板变量 source / roadNumber / episodeNumber / query',
        () async {
      final service = VideoRuleService(apiFetcher: (request) async {
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'data': [
              {'sort': 1},
              {'sort': 2},
            ],
          }),
        );
      });
      final rule = _apiRule(
        chapterConfig: {
          'request': {
            'method': 'GET',
            'url': 'http://127.0.0.1:8080/api/episodes',
            'query': {'subject_id': '@source', 'type': 0},
          },
          'format': 'nested',
          'roadsPath': '',
          'episodesPath': r'$.data[*]',
          'episodeNamePath': r'$.sort',
          'episodeUrlPath': r'$.sort',
          'episodePage': {
            'url': 'http://127.0.0.1:8080/subject/@source',
            'query': {'ep': '@episodeUrl', 'road': '@roadNumber'},
          },
        },
      );
      final result = await service.loadDetail(rule, 'u', source: '42');
      expect(result.ok, isTrue);
      expect(result.roads, hasLength(1));
      expect(result.roads.single.episodes.map((e) => e.name).toList(),
          ['1', '2']);
      expect(
        result.roads.single.episodes.first.url,
        'http://127.0.0.1:8080/subject/42?ep=1&road=1',
      );
      expect(
        result.roads.single.episodes.last.url,
        'http://127.0.0.1:8080/subject/42?ep=2&road=1',
      );
    });

    test('delimited：\$\$\$ 分线路、# 分集、\$ 分字段，episodePage 拼详情页',
        () async {
      RuleApiRequest? seen;
      final service = VideoRuleService(apiFetcher: (request) async {
        seen = request;
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'data': {
              'vod_play_from': '线路甲\$\$\$线路乙',
              'vod_play_url':
                  '第1集\$https://cdn.example/1.m3u8#第2集\$https://cdn.example/2.m3u8'
                      '\$\$\$第1集\$https://b.example/b1.m3u8',
            },
          }),
        );
      });
      final rule = _apiRule(
        chapterConfig: {
          'request': {
            'method': 'GET',
            'url': 'http://127.0.0.1:8080/api/video_detail',
            'query': {'id': '@source'},
          },
          'format': 'delimited',
          'roadNamesPath': r'$.data.vod_play_from',
          'roadEpisodesPath': r'$.data.vod_play_url',
          'roadSeparator': r'$$$',
          'episodeSeparator': '#',
          'fieldSeparator': r'$',
          'episodePage': {
            'url':
                'http://127.0.0.1:8080/vodplay/@source-@episodeNumber-@roadNumber.html',
            'query': <String, dynamic>{},
          },
        },
      );

      final result = await service.loadDetail(rule, 'x', source: '77');
      expect(result.ok, isTrue);
      expect(seen!.query['id'], '77');
      expect(result.roads, hasLength(2));
      expect(result.roads.first.episodes.map((e) => e.name).toList(),
          ['第1集', '第2集']);
      expect(
        result.roads.first.episodes.first.url,
        'http://127.0.0.1:8080/vodplay/77-1-1.html',
      );
      expect(
        result.roads.first.episodes.last.url,
        'http://127.0.0.1:8080/vodplay/77-2-1.html',
      );
      expect(
        result.roads.last.episodes.single.url,
        'http://127.0.0.1:8080/vodplay/77-1-2.html',
      );
    });
  });

  group('API 模式失败归类', () {
    test('不支持的 JSONPath / 缺配置 → unsupported 且不发请求', () async {
      var calls = 0;
      final service = VideoRuleService(apiFetcher: (request) async {
        calls++;
        return RulePage(url: request.url.toString(), body: '{}');
      });
      final groups = await service.searchAll('x', rules: [
        _apiRule(
          name: '递归源',
          searchConfig: _apiSearchConfig(listPath: r'$..list'),
        ),
        _apiRule(
          name: '过滤源',
          searchConfig: _apiSearchConfig(listPath: r'$.list[?(@.x)]'),
        ),
        _apiRule(name: '缺配置源', searchConfig: null),
      ]);
      expect(calls, 0, reason: '跑不了的规则不该发请求');
      expect(groups.map((g) => g.status).toList(), [
        RuleSearchStatus.unsupported,
        RuleSearchStatus.unsupported,
        RuleSearchStatus.unsupported,
      ]);
      for (final group in groups) {
        expect(group.message, contains('规则用了本版不支持的写法'));
      }
      expect(groups.first.message, contains('..'));
      expect(groups[1].message, contains('过滤'));
      expect(groups.last.message, contains('searchApiConfig'));
    });

    test('缺模板变量 → unsupported 并点名变量', () async {
      final service = VideoRuleService(apiFetcher: (request) async {
        return RulePage(url: request.url.toString(), body: '{"list":[]}');
      });
      final groups = await service.searchAll('x', rules: [
        _apiRule(
          searchConfig: _apiSearchConfig(query: {'wd': '@missing'}),
        ),
      ]);
      expect(groups.single.status, RuleSearchStatus.unsupported);
      expect(groups.single.message, contains('缺少模板变量 @missing'));
    });

    test('坏 JSON → error（不是 unsupported）', () async {
      final service = VideoRuleService(apiFetcher: (request) async {
        return RulePage(url: request.url.toString(), body: '<html>oops</html>');
      });
      final groups = await service.searchAll('x', rules: [
        _apiRule(searchConfig: _apiSearchConfig()),
      ]);
      expect(groups.single.status, RuleSearchStatus.error);
      expect(groups.single.message, contains('JSON'));
    });

    test('列表有节点但 name / source 全缺 → error 并指名字段', () async {
      final service = VideoRuleService(apiFetcher: (request) async {
        return RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'list': [
              {'name': '', 'id': 1},
              {'name': '有名字没 id'},
            ],
          }),
        );
      });
      final groups = await service.searchAll('x', rules: [
        _apiRule(searchConfig: _apiSearchConfig()),
      ]);
      expect(groups.single.status, RuleSearchStatus.error);
      expect(groups.single.message, contains('namePath'));
    });

    test('章节坏 JSON → failure 且不算规则坏；不支持的 JSONPath → ruleLikelyBroken',
        () async {
      var calls = 0;
      final service = VideoRuleService(apiFetcher: (request) async {
        calls++;
        return RulePage(url: request.url.toString(), body: 'not-json');
      });
      final badJson = await service.loadDetail(
        _apiRule(
          chapterConfig: {
            'request': {
              'method': 'GET',
              'url': 'http://127.0.0.1:8080/api/chapters',
            },
            'format': 'nested',
            'roadsPath': '',
            'episodesPath': r'$.data[*]',
          },
        ),
        'x',
        source: '1',
      );
      expect(badJson.ok, isFalse);
      expect(badJson.error, contains('JSON'));
      expect(badJson.ruleLikelyBroken, isFalse);
      expect(calls, 1);

      final unsupported = await service.loadDetail(
        _apiRule(
          chapterConfig: {
            'request': {
              'method': 'GET',
              'url': 'http://127.0.0.1:8080/api/chapters',
            },
            'format': 'nested',
            'roadsPath': r'$..roads',
            'episodesPath': r'$.episodes[*]',
          },
        ),
        'x',
        source: '1',
      );
      expect(unsupported.ok, isFalse);
      expect(unsupported.error, contains('规则用了本版不支持的写法'));
      expect(unsupported.error, contains('..'));
      expect(unsupported.ruleLikelyBroken, isTrue);
      expect(calls, 1, reason: '静态不支持不该发请求');

      final emptyService = VideoRuleService(
        apiFetcher: (request) async => RulePage(
          url: request.url.toString(),
          body: jsonEncode({
            'data': <Object?>[],
          }),
        ),
      );
      final empty = await emptyService.loadDetail(
        _apiRule(
          chapterConfig: {
            'request': {
              'method': 'GET',
              'url': 'http://127.0.0.1:8080/api/chapters',
            },
            'format': 'nested',
            'roadsPath': '',
            'episodesPath': r'$.data[*]',
          },
        ),
        'x',
        source: '1',
      );
      expect(empty.ok, isFalse);
      expect(empty.error, contains('没有解析出剧集'));
      expect(empty.ruleLikelyBroken, isTrue);
    });
  });
}

/// API 模式测试用规则（默认 searchMode / chapterMode = api）。
VideoRule _apiRule({
  String name = 'API源',
  Map<String, dynamic>? searchConfig,
  Map<String, dynamic>? chapterConfig,
  String searchMode = 'api',
  String chapterMode = 'api',
}) =>
    parseVideoRule({
      'name': name,
      'baseUrl': 'http://127.0.0.1:8080/',
      'searchMode': searchMode,
      'chapterMode': chapterMode,
      if (searchConfig != null) 'searchApiConfig': searchConfig,
      if (chapterConfig != null) 'chapterApiConfig': chapterConfig,
    });

Map<String, dynamic> _apiSearchConfig({
  String url = 'http://127.0.0.1:8080/api/search',
  String method = 'GET',
  Map<String, dynamic>? query,
  Map<String, dynamic>? headers,
  String? bodyType,
  Object? body,
  String listPath = r'$.list[*]',
  String namePath = r'$.name',
  String sourcePath = r'$.id',
  String sourceTemplate = 'http://127.0.0.1:8080/anime/@source.html',
}) =>
    {
      'request': {
        'method': method,
        'url': url,
        if (query != null) 'query': query,
        if (headers != null) 'headers': headers,
        if (bodyType != null) 'bodyType': bodyType,
        if (body != null) 'body': body,
      },
      'listPath': listPath,
      'namePath': namePath,
      'sourcePath': sourcePath,
      if (sourceTemplate.isNotEmpty) 'sourceTemplate': sourceTemplate,
    };

/// 跨源测试用：一页只有一条结果的搜索页。
String _searchHtmlFor(String href) =>
    '<html><body><ul><li class="result-item">'
    '<a href="$href"><span class="title">测试番剧</span></a>'
    '</li></ul></body></html>';

/// 跨源测试用：一条线路、[count] 集的详情页。
String _detailHtmlFor(String prefix, int count) {
  final buffer = StringBuffer('<html><body><h1>测试番剧</h1><div class="road">');
  for (var i = 1; i <= count; i++) {
    buffer.write('<a href="$prefix/$i">第$i集</a>');
  }
  buffer.write('</div></body></html>');
  return buffer.toString();
}
