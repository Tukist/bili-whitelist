// 视频规则源健康检查（V 批）：四种状态 / 并发上限与进度 / 取消 /
// prefs 写入与 200 条裁剪 / 坏数据不崩。
//
// 搜索服务用假实现（继承 VideoRuleService 覆写 searchAll），不碰网络；
// prefs 用 SharedPreferences mock。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/video_rule_health_service.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';

VideoRule _rule(String name, {String id = '', bool enabled = true}) =>
    parseVideoRule({
      if (id.isNotEmpty) 'id': id,
      'name': name,
      'baseUrl': 'http://127.0.0.1:8080/',
      'enabled': enabled,
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': 'css:.road', 'episodes': 'css:a'},
    });

/// 假搜索服务：按 [handler] 给每条规则产出一个分组。
class _FakeRuleService extends VideoRuleService {
  _FakeRuleService(this.handler);

  final Future<RuleSearchGroup> Function(VideoRule rule, String keyword)
      handler;

  /// 同时进行的 handler 数（检查并发上限用）。
  int active = 0;
  int maxActive = 0;
  final List<String> keywords = [];

  @override
  Future<List<RuleSearchGroup>> searchAll(
    String keyword, {
    List<VideoRule> rules = const [],
    int concurrency = kDefaultRuleSearchConcurrency,
  }) async {
    keywords.add(keyword);
    final out = <RuleSearchGroup>[];
    for (final rule in rules) {
      if (!rule.enabled) continue;
      active++;
      if (active > maxActive) maxActive = active;
      try {
        out.add(await handler(rule, keyword));
      } finally {
        active--;
      }
    }
    return out;
  }
}

RuleSearchGroup _group(
  VideoRule rule,
  RuleSearchStatus status, {
  String? message,
  int items = 0,
}) =>
    RuleSearchGroup(
      rule: rule,
      status: status,
      message: message,
      items: [
        for (var i = 0; i < items; i++)
          RuleSearchItem(
            name: '结果 $i',
            url: 'http://127.0.0.1:8080/detail/$i',
            ruleId: rule.id,
            sourceName: rule.name,
          ),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('check 四种状态', () {
    test('ok：带命中条数，并写进 prefs video_rules:health', () async {
      final rule = _rule('好源', id: 'r_ok');
      final fake = _FakeRuleService((r, kw) async => _group(
            r,
            RuleSearchStatus.ok,
            items: 3,
          ));
      final service = VideoRuleHealthService(service: fake);

      final health = await service.check(rule);

      expect(health.status, VideoRuleHealthStatus.ok);
      expect(health.count, 3);
      expect(health.label, '可用 3 条');
      expect(health.ruleId, 'r_ok');
      expect(health.at.millisecondsSinceEpoch, greaterThan(0));
      expect(fake.keywords, ['test'], reason: '默认关键词 test');

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kVideoRuleHealthStorageKey);
      expect(raw, isNotNull);
      final decoded = jsonDecode(raw!) as Map<String, dynamic>;
      expect(decoded.keys, ['r_ok']);
      expect(decoded['r_ok']['status'], 'ok');
      expect(decoded['r_ok']['count'], 3);
      expect(decoded['r_ok'].containsKey('at'), isTrue);
      expect(raw.contains('<html'), isFalse, reason: '不存原始 HTML');
    });

    test('noResult：通了但 0 条', () async {
      final rule = _rule('没结果源', id: 'r_none');
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async => _group(
              r,
              RuleSearchStatus.noResult,
              message: '规则没匹配到结果（站点改版或关键词不合适）',
            )),
      );

      final health = await service.check(rule);

      expect(health.status, VideoRuleHealthStatus.noResult);
      expect(health.count, 0);
      expect(health.label, '无结果');
      expect(health.message, contains('规则没匹配到结果'));
    });

    test('unsupported：含原因（API 规则不支持的写法原样带出）', () async {
      final rule = _rule('不支持源', id: 'r_unsup');
      const reason = r'规则用了本版不支持的写法：listPath：$.a..b 暂不支持';
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async => _group(
              r,
              RuleSearchStatus.unsupported,
              message: reason,
            )),
      );

      final health = await service.check(rule);

      expect(health.status, VideoRuleHealthStatus.unsupported);
      expect(health.label, '不支持');
      expect(health.message, reason);
      expect(health.describe, contains(reason));
    });

    test('error：网络 / HTTP 状态含原因；假服务抛异常也不崩', () async {
      final rule = _rule('坏源', id: 'r_err');
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async => _group(
              r,
              RuleSearchStatus.error,
              message: '站点返回 HTTP 500',
            )),
      );
      final health = await service.check(rule);
      expect(health.status, VideoRuleHealthStatus.error);
      expect(health.label, '失败');
      expect(health.message, contains('HTTP 500'));

      final throwing = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async => throw StateError('boom')),
      );
      final failed = await throwing.check(rule);
      expect(failed.status, VideoRuleHealthStatus.error);
      expect(failed.message, contains('检查失败'));
      expect(failed.message, contains('boom'));
    });

    test('停用的规则也会被检查（检查前显式翻成 enabled）', () async {
      final rule = _rule('停用源', id: 'r_off', enabled: false);
      final seenEnabled = <bool>[];
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async {
          seenEnabled.add(r.enabled);
          return _group(r, RuleSearchStatus.ok, items: 1);
        }),
      );

      final health = await service.check(rule);

      expect(seenEnabled, [true], reason: '用户正是在判断要不要重新打开它');
      expect(health.status, VideoRuleHealthStatus.ok);
    });
  });

  group('checkAll', () {
    test('并发上限 2，进度回调从 1/total 到 total/total，结果保持入参顺序',
        () async {
      final rules = [
        for (var i = 0; i < 6; i++) _rule('源$i', id: 'r_$i'),
      ];
      final fake = _FakeRuleService((r, kw) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return _group(r, RuleSearchStatus.ok, items: 2);
      });
      final service = VideoRuleHealthService(service: fake);
      final progress = <String>[];

      final results = await service.checkAll(
        rules,
        onProgress: (done, total) => progress.add('$done/$total'),
      );

      expect(results.map((h) => h.ruleId).toList(),
          ['r_0', 'r_1', 'r_2', 'r_3', 'r_4', 'r_5']);
      expect(fake.maxActive, 2, reason: '并发固定上限 2，别把站点打烦');
      expect(progress, ['1/6', '2/6', '3/6', '4/6', '5/6', '6/6']);
      final stored = await service.loadAll();
      expect(stored.length, 6);
    });

    test('可取消：取消后没轮到的规则不检查也不写盘', () async {
      final rules = [
        for (var i = 0; i < 5; i++) _rule('源$i', id: 'r_$i'),
      ];
      var cancelled = false;
      var checks = 0;
      final fake = _FakeRuleService((r, kw) async {
        checks++;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        return _group(r, RuleSearchStatus.ok, items: 1);
      });
      final service = VideoRuleHealthService(service: fake);

      final results = await service.checkAll(
        rules,
        onProgress: (done, total) {
          if (done >= 1) cancelled = true;
        },
        isCancelled: () => cancelled,
      );

      expect(checks, lessThan(5));
      expect(results.length, lessThan(5));
      final stored = await service.loadAll();
      expect(stored.length, results.length,
          reason: '取消后没检查的源保留上次结果（这里是没有）');
    });
  });

  group('prefs 存储', () {
    test('超过 200 条按检测时间裁最旧的', () async {
      final base = DateTime(2020, 1, 1).millisecondsSinceEpoch;
      final seeded = <String, dynamic>{
        for (var i = 0; i < 205; i++)
          'r_${i.toString().padLeft(3, '0')}': {
            'status': 'ok',
            'count': 1,
            'message': '',
            'at': base + i * 1000,
          },
      };
      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthStorageKey: jsonEncode(seeded),
      });
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async =>
            _group(r, RuleSearchStatus.ok, items: 1)),
      );

      await service.check(_rule('新源', id: 'new'));

      final stored = await service.loadAll();
      expect(stored.length, kVideoRuleHealthMaxEntries);
      expect(stored.containsKey('new'), isTrue);
      expect(stored.containsKey('r_204'), isTrue);
      expect(stored.containsKey('r_000'), isFalse, reason: '最旧的被裁掉');
      expect(stored.containsKey('r_005'), isFalse);
      expect(stored.containsKey('r_006'), isTrue);
    });

    test('坏 JSON / 脏条目读失败回空，检查照常工作', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthStorageKey: '{bad json',
      });
      final broken = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async =>
            _group(r, RuleSearchStatus.ok, items: 1)),
      );
      expect(await broken.loadAll(), isEmpty);
      expect(await broken.getHealth('x'), isNull);

      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthStorageKey: jsonEncode({
          'good': {'status': 'ok', 'count': 2, 'message': '', 'at': 123},
          'badStatus': {'status': 'weird', 'at': 1},
          'notMap': 'x',
          '': {'status': 'ok'},
        }),
      });
      final dirty = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async =>
            _group(r, RuleSearchStatus.ok, items: 1)),
      );
      final map = await dirty.loadAll();
      expect(map.keys, ['good']);
      expect(map['good']!.count, 2);

      final health = await dirty.check(_rule('新源', id: 'new'));
      expect(health.status, VideoRuleHealthStatus.ok);
      expect((await dirty.loadAll()).containsKey('new'), isTrue);
    });

    test('clear 后读回空表', () async {
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async =>
            _group(r, RuleSearchStatus.ok, items: 1)),
      );
      await service.check(_rule('源', id: 'r'));
      expect((await service.loadAll()).length, 1);
      expect(await service.clear(), isTrue);
      expect(await service.loadAll(), isEmpty);
    });
  });

  // ==================== X 批：检查关键词可配置 ====================

  group('检查关键词（X 批）', () {
    test('默认 test；setKeyword 写 prefs 可读回；空串归一成 test', () async {
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async =>
            _group(r, RuleSearchStatus.ok, items: 1)),
      );
      expect(await service.loadKeyword(), kVideoRuleHealthDefaultKeyword);
      expect(await service.loadKeyword(), 'test');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kVideoRuleHealthKeywordKey), isNull);

      expect(await service.setKeyword('  进击的巨人 '), isTrue);
      expect(await service.loadKeyword(), '进击的巨人');
      expect(prefs.getString(kVideoRuleHealthKeywordKey), '进击的巨人');

      // 空 / 全空白 → 归一成默认值并写回
      expect(await service.setKeyword('   '), isTrue);
      expect(await service.loadKeyword(), 'test');
      expect(prefs.getString(kVideoRuleHealthKeywordKey), 'test');
    });

    test('prefs 里是空白串：loadKeyword 回落默认 test', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthKeywordKey: '   ',
      });
      final service = VideoRuleHealthService(
        service: _FakeRuleService((r, kw) async =>
            _group(r, RuleSearchStatus.ok, items: 1)),
      );
      expect(await service.loadKeyword(), 'test');
    });

    test('check：不传 keyword 用 prefs 里保存的；显式传参优先；空串回落 test',
        () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthKeywordKey: '火影',
      });
      final fake = _FakeRuleService((r, kw) async =>
          _group(r, RuleSearchStatus.ok, items: 2));
      final service = VideoRuleHealthService(service: fake);
      final rule = _rule('源', id: 'r');

      final byStored = await service.check(rule);
      expect(fake.keywords.last, '火影');
      expect(byStored.message, contains('关键词「火影」'));

      await service.check(rule, keyword: '海贼');
      expect(fake.keywords.last, '海贼', reason: '显式传的优先');

      await service.check(rule, keyword: '   ');
      expect(fake.keywords.last, 'test', reason: '显式空串回落默认值');
    });

    test('checkAll：不传 keyword 整批用保存的；显式传参覆盖整批', () async {
      SharedPreferences.setMockInitialValues({
        kVideoRuleHealthKeywordKey: '进击',
      });
      final rules = [_rule('甲', id: 'a'), _rule('乙', id: 'b')];
      final fake = _FakeRuleService((r, kw) async =>
          _group(r, RuleSearchStatus.ok, items: 1));
      final service = VideoRuleHealthService(service: fake);

      final results = await service.checkAll(rules);
      expect(fake.keywords, ['进击', '进击']);
      expect(
        results.map((h) => h.message).every((m) => m.contains('关键词「进击」')),
        isTrue,
      );

      fake.keywords.clear();
      await service.checkAll(rules, keyword: '自定义');
      expect(fake.keywords, ['自定义', '自定义']);
    });
  });
}
