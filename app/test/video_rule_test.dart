// 视频规则源模型（N1）的单测。
//
// 关注四件事：
// 1. **JSON 往返**：导入 → 存储 → 再导出不丢字段（选择器归一后稳定）；
// 2. **缺字段 / 脏类型**：任何一条坏 JSON 都不该让整个规则列表崩掉；
// 3. **id 缺省派生稳定**：同名（大小写不敏感）永远同一个 id，不同名不同 id；
// 4. **选择器判定**：`<js>` / `@js:` / `@get:` 判 unsupported 且带原因，
//    合法 CSS / XPath / `||` 不误报。
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/video_rule_index_core.dart';

Map<String, dynamic> _sample({String? id}) => {
      'schema': 1,
      if (id != null) 'id': id,
      'name': ' 演示 \u200B 站点 ',
      'enabled': false,
      'baseUrl': ' https://demo.example/ ',
      'search': {
        'url': 'https://demo.example/search?q=@keyword',
        'method': 'post',
        'list': 'css:.result-item',
        'name': 'css:.title|text',
        'href': 'css:a|attr:href',
      },
      'chapters': {
        'roads': 'css:.road',
        'episodes': 'css:.episode a',
        'nameFromText': false,
      },
      'play': {
        'pageUrlFrom': 'episode',
        'timeoutMs': 2000,
        'prefer': ['mp4', 'hls', 'mp4', 'FLV', 'hlsLocal'],
      },
      'headers': {
        'userAgent': 'Demo UA',
        'referer': 'https://demo.example/',
      },
    };

void main() {
  test('JSON 往返：字段一个不少，且归一后的写法稳定', () {
    final rule = parseVideoRule(_sample(id: 'rule_demo'));
    final json = rule.toJson();

    expect(json['schema'], 1);
    expect(json['id'], 'rule_demo');
    expect(json['name'], '演示 站点');
    expect(json['enabled'], false);
    expect(json['baseUrl'], 'https://demo.example/');

    final search = json['search'] as Map<String, dynamic>;
    expect(search['method'], 'POST');
    // `|text` / `|attr:href` 归一成选择器引擎认识的写法
    expect(search['name'], 'css:.title@text');
    expect(search['href'], 'css:a@attr:href');

    final play = json['play'] as Map<String, dynamic>;
    expect(play['timeoutMs'], 2000);
    // 小写、去重、只留认识的类型；`hlsLocal` 保持规范大小写
    expect(play['prefer'], ['mp4', 'hls', 'hlsLocal']);

    // 再解析一遍必须逐键相等（存储 → 重启 → 再存储不漂移）
    expect(parseVideoRule(json).toJson(), equals(json));
  });

  test('缺字段：全部走默认值', () {
    final rule = parseVideoRule({'name': '甲', 'baseUrl': 'https://a.example'});

    expect(rule.schema, 1);
    expect(rule.enabled, true);
    expect(rule.id, videoRuleIdFor('甲'));
    expect(rule.search.url, '');
    expect(rule.search.method, 'GET');
    expect(rule.chapters.nameFromText, true);
    expect(rule.play.pageUrlFrom, 'episode');
    expect(rule.play.timeoutMs, kDefaultVideoRuleTimeoutMs);
    expect(rule.play.prefer, kDefaultVideoRulePrefer);
    expect(rule.headers.userAgent, '');
    expect(rule.headers.referer, '');
    expect(rule.headers.toRequestHeaders(), isEmpty);
  });

  test('脏类型：数字 / null / 非 Map / 坏数字都不抛', () {
    final rule = parseVideoRule({
      'name': 123,
      'baseUrl': null,
      'enabled': 'no',
      'search': 'not-a-map',
      'chapters': 42,
      'play': {'timeoutMs': 'abc', 'prefer': 'hls'},
      'headers': ['x'],
    });

    expect(rule.name, '123');
    expect(rule.baseUrl, '');
    expect(rule.enabled, false);
    expect(rule.search.list, '');
    expect(rule.play.timeoutMs, kDefaultVideoRuleTimeoutMs);
    expect(rule.play.prefer, kDefaultVideoRulePrefer);
    expect(isUsableVideoRule(rule), isFalse, reason: '没有 baseUrl 的规则不该进存储');
  });

  test('id 缺省派生：同名稳定、大小写不敏感、不同名不同 id', () {
    final a1 = parseVideoRule({'name': 'Demo Site', 'baseUrl': 'https://a'});
    final a2 = parseVideoRule({'name': 'demo site', 'baseUrl': 'https://b'});
    final b = parseVideoRule({'name': 'Other Site', 'baseUrl': 'https://c'});

    expect(a1.id, startsWith(kVideoRuleIdPrefix));
    expect(a1.id, a2.id, reason: '同名（大小写不敏感）必须命中同一个主键');
    expect(a1.id, isNot(b.id));
    // 显式 id 优先，不被 name 覆盖
    expect(parseVideoRule(_sample(id: 'rule_fixed')).id, 'rule_fixed');
  });

  test('name / baseUrl 清洗：零宽字符、换行、连续空白', () {
    final rule = parseVideoRule({
      'name': '\u200B  我的\n站点\t  ',
      'baseUrl': '\uFEFF https://x.example/ ',
    });
    expect(rule.name, '我的 站点');
    expect(rule.baseUrl, 'https://x.example/');
  });

  test('<js> / @js: / @get: 判 unsupported（reason = js）', () {
    final rule = parseVideoRule({
      'name': 'JS 源',
      'baseUrl': 'https://js.example',
      'search': {
        'url': 'https://js.example/s?q=@keyword',
        'list': '<js>return document.body;</js>',
        'name': 'css:.title',
        'href': '@js:result',
      },
      'chapters': {'episodes': '@get:{ep}'},
    });

    final issues = validateVideoRuleSelectors(rule);
    final byField = {for (final i in issues) i.field: i};

    expect(byField.keys, containsAll([
      'search.list',
      'search.href',
      'chapters.episodes',
    ]));
    for (final field in ['search.list', 'search.href', 'chapters.episodes']) {
      expect(byField[field]!.reason, 'js', reason: '$field 应该点名「需要 JS」');
      expect(byField[field]!.selector, isNotEmpty);
    }
    // 合法 CSS 不该误报
    expect(byField.containsKey('search.name'), isFalse);
  });

  test('选择器语法不认识（孤立 @）判 unsupported，原因不是 js', () {
    final rule = parseVideoRule({
      'name': '坏语法',
      'baseUrl': 'https://bad.example',
      'search': {'list': '@', 'name': 'css:.t'},
    });
    final issues = validateVideoRuleSelectors(rule);
    expect(issues, hasLength(1));
    expect(issues.single.field, 'search.list');
    expect(issues.single.reason, isNot('js'));
  });

  test('search.url 里的 JS 模板同样判 js（地址模板不交给选择器引擎）', () {
    final rule = parseVideoRule({
      'name': '地址模板 JS',
      'baseUrl': 'https://js.example',
      'search': {'url': 'https://js.example/s?p={{page-1}}'},
    });
    final issues = validateVideoRuleSelectors(rule);
    expect(issues.map((i) => i.field), ['search.url']);
    expect(issues.single.reason, 'js');
  });

  test('合法的 CSS / XPath / 回退链 / 链式全部不误报', () {
    final rule = parseVideoRule({
      'name': '好源',
      'baseUrl': 'https://ok.example',
      'search': {
        'list': 'css:.item || xpath://div[@class="item"]',
        'name': 'class.title@tag.a@text',
        'href': 'css:a@attr:href',
      },
      'chapters': {
        'roads': 'css:.road',
        'episodes': '//ul/li/a',
      },
    });
    expect(validateVideoRuleSelectors(rule), isEmpty);
  });

  test('|text / |attr: 只在末尾映射，不碰 || 回退链', () {
    expect(normalizeVideoRuleSelector('css:.a|text'), 'css:.a@text');
    expect(normalizeVideoRuleSelector('css:.a |attr:data-src'),
        'css:.a@attr:data-src');
    expect(normalizeVideoRuleSelector('css:.a || css:.b|text'),
        'css:.a || css:.b@text');
    expect(normalizeVideoRuleSelector('css:a[data-x="1|2"]'), 'css:a[data-x="1|2"]');
    expect(normalizeVideoRuleSelector(''), '');
  });

  test('timeoutMs 越界 clamp；prefer 为空回默认', () {
    final fast = parseVideoRule({
      'name': 'A',
      'baseUrl': 'https://a',
      'play': {'timeoutMs': 10},
    });
    expect(fast.play.timeoutMs, 1000);

    final slow = parseVideoRule({
      'name': 'B',
      'baseUrl': 'https://b',
      'play': {'timeoutMs': 9999999},
    });
    expect(slow.play.timeoutMs, 60000);

    final empty = parseVideoRule({
      'name': 'C',
      'baseUrl': 'https://c',
      'play': {'prefer': const <String>[]},
    });
    expect(empty.play.prefer, kDefaultVideoRulePrefer);
  });

  // ==================== U 批：API 模式字段 ====================

  Map<String, dynamic> apiSample() => {
        'name': 'API 源',
        'baseUrl': 'https://api.example/',
        'version': '1.2',
        'searchMode': 'api',
        'chapterMode': 'api',
        'searchApiConfig': {
          'request': {
            'method': 'POST',
            'url': 'https://api.example/search',
            'query': {'wd': '@keyword', 'limit': 30},
            'bodyType': 'json',
            'body': {
              'keyword': '@keyword',
              'filter': {
                'type': [2],
              },
            },
          },
          'listPath': r'$.data[*]',
          'namePath': r'$.name_cn',
          'sourcePath': r'$.id',
          'sourceTemplate': '',
        },
        'chapterApiConfig': {
          'request': {
            'method': 'GET',
            'url': 'https://api.example/episodes',
            'query': {'id': '@source'},
          },
          'format': 'delimited',
          'roadNamesPath': r'$.from',
          'roadEpisodesPath': r'$.urls',
          'roadSeparator': r'$$$',
          'episodeSeparator': '#',
          'fieldSeparator': r'$',
        },
      };

  test('API 字段 JSON 往返不丢（searchMode/chapterMode/两份配置）', () {
    final rule = parseVideoRule(apiSample());
    expect(rule.searchMode, 'api');
    expect(rule.chapterMode, 'api');
    expect(rule.searchApiConfig, isNotNull);
    expect(rule.chapterApiConfig, isNotNull);

    final json = rule.toJson();
    expect(json['searchMode'], 'api');
    expect(json['chapterMode'], 'api');
    final searchConfig = json['searchApiConfig'] as Map<String, dynamic>;
    expect((searchConfig['request'] as Map)['method'], 'POST');
    expect((searchConfig['request'] as Map)['body'], isNotNull);
    expect((json['chapterApiConfig'] as Map)['format'], 'delimited');

    // 再解析一遍必须逐键相等（存储 → 重启 → 再存储不漂移）
    expect(parseVideoRule(json).toJson(), equals(json));
  });

  test('rebuildVideoRule / normalize 都保留 API 字段', () {
    final rule = parseVideoRule(apiSample());
    final rebuilt = rebuildVideoRule(rule, enabled: false);
    expect(rebuilt.enabled, isFalse);
    expect(rebuilt.searchMode, 'api');
    expect(rebuilt.chapterMode, 'api');
    expect(rebuilt.searchApiConfig, equals(rule.searchApiConfig));
    expect(rebuilt.chapterApiConfig, equals(rule.chapterApiConfig));

    final normalized = normalizeVideoRule(rule);
    expect(normalized.searchMode, 'api');
    expect(normalized.searchApiConfig, equals(rule.searchApiConfig));
    expect(normalized.chapterApiConfig, equals(rule.chapterApiConfig));
  });

  test('mode 默认 xpath；未知值归一 xpath；配置字符串也认', () {
    final plain = parseVideoRule({'name': 'X', 'baseUrl': 'https://x.example'});
    expect(plain.searchMode, 'xpath');
    expect(plain.chapterMode, 'xpath');
    expect(plain.searchApiConfig, isNull);
    expect(plain.toJson().containsKey('searchApiConfig'), isFalse);

    final weird = parseVideoRule({
      'name': 'X',
      'baseUrl': 'https://x.example',
      'searchMode': 'API',
      'chapterMode': 'html',
      'searchApiConfig': '{"listPath":"\$.list[*]"}',
      'chapterApiConfig': 'not-json',
    });
    expect(weird.searchMode, 'api');
    expect(weird.chapterMode, 'xpath');
    expect(weird.searchApiConfig?['listPath'], r'$.list[*]');
    expect(weird.chapterApiConfig, isNull);
  });

  test('配置内部字段不改写；normalize 返回的是独立深拷贝', () {
    final rule = parseVideoRule(apiSample());
    final normalized = normalizeVideoRule(rule);
    expect(normalized.searchApiConfig, equals(rule.searchApiConfig));
    (normalized.searchApiConfig!['request'] as Map)['method'] = 'PATCH';
    expect((rule.searchApiConfig!['request'] as Map)['method'], 'POST');
  });

  test('索引透传：normalizeVideoRuleSourceEntry 不丢 API 字段', () {
    final raw = <String, dynamic>{
      'name': 'cyfz',
      'baseURL': 'https://www.cyfz.org',
      'version': '1.1',
      'searchMode': 'API',
      'chapterMode': 'api',
      'searchApiConfig': {
        'request': {
          'method': 'GET',
          'url': 'https://www.cyfz.org/index.php/ajax/suggest',
          'query': {'mid': '1', 'wd': '@keyword'},
        },
        'listPath': r'$.list[*]',
        'namePath': r'$.name',
        'sourcePath': r'$.id',
      },
      'chapterApiConfig': {
        'request': {
          'method': 'GET',
          'url': 'https://www.cyfz.org/api.php/app/video_detail',
          'query': {'id': '@source'},
        },
        'format': 'delimited',
        'roadNamesPath': r'$.data.vod_play_from',
        'roadEpisodesPath': r'$.data.vod_play_url',
      },
    };
    final entry = normalizeVideoRuleSourceEntry(raw);
    expect(entry['baseUrl'], 'https://www.cyfz.org');
    expect(entry['searchMode'], 'api');
    expect(entry['chapterMode'], 'api');
    expect(entry['searchApiConfig'], isNotNull);
    expect(entry['chapterApiConfig'], isNotNull);

    final rule = parseVideoRule(entry);
    expect(rule.searchMode, 'api');
    expect(rule.chapterMode, 'api');
    expect(rule.searchApiConfig?['listPath'], r'$.list[*]');
    expect(
      (rule.chapterApiConfig?['request'] as Map)['url'],
      'https://www.cyfz.org/api.php/app/video_detail',
    );
  });
}
