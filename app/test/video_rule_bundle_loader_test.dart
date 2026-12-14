// 内置规则包灌入（O1）的单测。
//
// 覆盖的七个分支（都是「会不会写坏用户数据」级别的）：
// 1. 版本已是最新 → skipped，一条都不碰；
// 2. 首次灌入 → 新增；
// 3. 已存在 + 内置版本更高 → 替换字段，但**保留本地 enabled**；
// 4. 内置版本更低 / 相等 → 完全不动；
// 5. 超过 store 上限 → 优先本地、按内置顺序补，其余丢弃并计数；
// 6. 坏条目 → 跳过并计数，不影响好条目；
// 7. bundle_version 落盘后第二次调用 skipped。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/video_rule_bundle.dart';
import 'package:bili_whitelist_app/services/video_rule_bundle_loader.dart';
import 'package:bili_whitelist_app/services/video_rule_store.dart';

/// 一条最小可用规则（字段语义与 `models/video_rule.dart` 一致）。
Map<String, dynamic> _ruleJson({
  String name = '内置源',
  String baseUrl = 'https://builtin.example/',
  String version = '',
  bool enabled = true,
  String list = 'css:.item',
}) =>
    {
      'name': name,
      'baseUrl': baseUrl,
      'version': version,
      'enabled': enabled,
      'search': {
        'url': '/search?q=@keyword',
        'list': list,
        'name': 'css:.title@text',
        'href': 'css:a@href',
      },
      'chapters': {'roads': '', 'episodes': 'css:a'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('空内置清单 + 版本已记录 → skipped', () async {
    SharedPreferences.setMockInitialValues({
      kVideoRuleBundleVersionKey: 202612140930,
    });

    final result = await seedBundledVideoRulesIfNeeded(
      bundle: const [],
      bundleVersion: 202612140930,
    );

    expect(result.skipped, isTrue);
    expect(result.seeded, isFalse);
    expect(result.total, isNull);
    expect(await VideoRuleStore().getAll(), isEmpty);
  });

  test('空内置清单 + 首次 → 只落版本号，不写规则', () async {
    final result = await seedBundledVideoRulesIfNeeded(
      bundle: const [],
      bundleVersion: 202612140931,
    );

    expect(result.seeded, isTrue);
    expect(result.skipped, isFalse);
    expect(await VideoRuleStore().getAll(), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(kVideoRuleBundleVersionKey), 202612140931);
  });

  test('首次灌入：两条都新增，enabled 取条目自己的值', () async {
    final result = await seedBundledVideoRulesIfNeeded(
      bundle: [
        _ruleJson(name: '源甲', version: '1.0'),
        _ruleJson(name: '源乙', baseUrl: 'https://b.example/', enabled: false),
      ],
      bundleVersion: 202612140932,
    );

    expect(result.seeded, isTrue);
    expect(result.added, 2);
    expect(result.updated, 0);
    expect(result.total, 2);

    final stored = await VideoRuleStore().getAll();
    expect(stored.map((r) => r.name), ['源甲', '源乙']);
    expect(stored.first.version, '1.0');
    expect(stored.last.enabled, isFalse, reason: '条目自己写 enabled=false 就照做');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(kVideoRuleBundleVersionKey), 202612140932);
  });

  test('已存在且内置版本更高 → 替换字段但保留本地 enabled', () async {
    final local = parseVideoRule(
      _ruleJson(name: '同名源', version: '1.0', enabled: false),
    );
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
    });

    final result = await seedBundledVideoRulesIfNeeded(
      bundle: [
        _ruleJson(name: '同名源', version: '1.1', enabled: true, list: 'css:.new'),
      ],
      bundleVersion: 202612140933,
    );

    expect(result.updated, 1);
    expect(result.added, 0);
    final stored = (await VideoRuleStore().getAll()).single;
    expect(stored.enabled, isFalse, reason: '用户手动停用的源不该被内置包打开');
    expect(stored.version, '1.1');
    expect(stored.search.list, 'css:.new');
  });

  test('内置版本更低 → 不动（本地手改的规则是权威）', () async {
    final local = parseVideoRule(
      _ruleJson(name: '同名源', version: '1.10', list: 'css:.mine'),
    );
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
    });

    final result = await seedBundledVideoRulesIfNeeded(
      bundle: [_ruleJson(name: '同名源', version: '1.2', list: 'css:.theirs')],
      bundleVersion: 202612140934,
    );

    expect(result.unchanged, 1);
    expect(result.updated, 0);
    final stored = (await VideoRuleStore().getAll()).single;
    expect(stored.version, '1.10');
    expect(stored.search.list, 'css:.mine');
  });

  test('没有版本号的本地规则不会被同样没有版本号的内置条目覆盖', () async {
    final local = parseVideoRule(_ruleJson(name: '无名版本', list: 'css:.mine'));
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: jsonEncode([local.toJson()]),
    });

    final result = await seedBundledVideoRulesIfNeeded(
      bundle: [_ruleJson(name: '无名版本', list: 'css:.theirs')],
      bundleVersion: 202612140935,
    );

    expect(result.unchanged, 1);
    expect((await VideoRuleStore().getAll()).single.search.list, 'css:.mine');
  });

  test('超过上限：优先保留本地，再按内置顺序补，其余计入截断', () async {
    final localRules = [
      for (var i = 0; i < VideoRuleStore.maxRules - 1; i++)
        parseVideoRule(_ruleJson(name: '本地$i')),
    ];
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey:
          jsonEncode([for (final r in localRules) r.toJson()]),
    });

    final result = await seedBundledVideoRulesIfNeeded(
      bundle: [for (var i = 0; i < 5; i++) _ruleJson(name: '内置$i')],
      bundleVersion: 202612140936,
    );

    expect(result.added, 1, reason: '只还剩 1 个位置');
    expect(result.truncated, 4);
    expect(result.total, VideoRuleStore.maxRules);
    final stored = await VideoRuleStore().getAll();
    expect(stored, hasLength(VideoRuleStore.maxRules));
    expect(stored.first.name, '本地0');
    expect(stored.last.name, '内置0', reason: '按内置顺序补，补进来的是第一条');
  });

  test('坏条目跳过并计数，好条目照常灌入', () async {
    final result = await seedBundledVideoRulesIfNeeded(
      bundle: [
        {'name': '缺地址的源'},
        'not-a-map',
        _ruleJson(name: '好源'),
      ],
      bundleVersion: 202612140937,
    );

    expect(result.badEntries, 2);
    expect(result.added, 1);
    expect((await VideoRuleStore().getAll()).single.name, '好源');
  });

  test('bundle_version 落盘后第二次调用 skipped（幂等）', () async {
    const version = 202612140938;
    final first = await seedBundledVideoRulesIfNeeded(
      bundle: [_ruleJson(name: '源甲')],
      bundleVersion: version,
    );
    expect(first.seeded, isTrue);
    expect(first.added, 1);

    final second = await seedBundledVideoRulesIfNeeded(
      bundle: [_ruleJson(name: '源甲')],
      bundleVersion: version,
    );
    expect(second.skipped, isTrue);
    expect(second.added, 0);
    expect(await VideoRuleStore().getAll(), hasLength(1));
  });

  test('仓库里的内置清单为空（生成工具无 --index 的产物）', () {
    expect(kBundledVideoRules, isEmpty);
    expect(kBundledVideoRuleVersion, greaterThan(0));
  });

  test('工具与模型的 id 算法一致（值取自生成工具的真实输出）', () {
    // `dart run app/tools/build_video_rules.dart --index <本地索引>` 的输出里
    // name「演示 源」→ rule_21b31543。两侧任一改了算法，这条会立刻红。
    expect(videoRuleIdFor('演示 源'), 'rule_21b31543');
  });
}
