// 视频规则源存储（N1）的单测。
//
// 覆盖「用户数据不会悄悄变形」：增删改查 / 上限 / 坏 JSON / 脏条目 / 重复 id。
// 写盘用 SharedPreferences 的 mock 实现，顺带验证「存进去的 JSON 能自己读回来」。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/video_rule_store.dart';

VideoRule _rule(String name, {String? id, bool enabled = true}) => parseVideoRule({
      if (id != null) 'id': id,
      'name': name,
      'baseUrl': 'https://$name.example/',
      'enabled': enabled,
      'search': {
        'url': 'https://$name.example/s?q=@keyword',
        'list': 'css:.item',
        'name': 'css:.title',
        'href': 'css:a',
      },
      'chapters': {'episodes': 'css:a'},
    });

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('空存储 → 空列表', () async {
    expect(await VideoRuleStore().getAll(), isEmpty);
  });

  test('upsertAll 写入后 getAll 能读回（字段不丢）', () async {
    final store = VideoRuleStore();
    final ok = await store.upsertAll([
      _rule('甲'),
      _rule('乙', enabled: false),
    ]);
    expect(ok, isTrue);

    final list = await store.getAll();
    expect(list.map((r) => r.name), ['甲', '乙']);
    expect(list[1].enabled, isFalse);
    expect(list[0].baseUrl, 'https://甲.example/');
    expect(list[0].search.list, 'css:.item');
    expect(list[0].chapters.episodes, 'css:a');
  });

  test('同 id 覆盖：不新增行，内容取新的', () async {
    final store = VideoRuleStore();
    await store.upsertAll([_rule('旧的', id: 'rule_same')]);
    await store.upsertAll([_rule('新的', id: 'rule_same')]);

    final list = await store.getAll();
    expect(list, hasLength(1));
    expect(list.single.name, '新的');
    expect(list.single.baseUrl, 'https://新的.example/');
  });

  test('getById 命中 / 未命中', () async {
    final store = VideoRuleStore();
    await store.upsertAll([_rule('甲', id: 'rule_a')]);
    expect((await store.getById('rule_a'))?.name, '甲');
    expect(await store.getById('rule_missing'), isNull);
    expect(await store.getById('  '), isNull);
  });

  test('remove 按 id 删除（幂等），只删中的那条', () async {
    final store = VideoRuleStore();
    await store.upsertAll([
      _rule('甲', id: 'rule_a'),
      _rule('乙', id: 'rule_b'),
    ]);
    expect(await store.remove('rule_a'), isTrue);
    expect((await store.getAll()).map((r) => r.id), ['rule_b']);
    // 再删一次也算成功（幂等）
    expect(await store.remove('rule_a'), isTrue);
    expect(await store.getAll(), hasLength(1));
  });

  test('setEnabled 改状态；不存在的 id 返回 false', () async {
    final store = VideoRuleStore();
    await store.upsertAll([_rule('甲', id: 'rule_a')]);

    expect(await store.setEnabled('rule_a', false), isTrue);
    expect((await store.getAll()).single.enabled, isFalse);
    expect(await store.setEnabled('rule_a', true), isTrue);
    expect((await store.getAll()).single.enabled, isTrue);
    expect(await store.setEnabled('rule_missing', false), isFalse);
  });

  test('clear 删掉整个 key（存储里不留空壳）', () async {
    final store = VideoRuleStore();
    await store.upsertAll([_rule('甲')]);
    expect(await store.clear(), isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(VideoRuleStore.storageKey), isFalse);
    expect(await store.getAll(), isEmpty);
    // 空存储再清一次也成功
    expect(await store.clear(), isTrue);
  });

  test('上限 100：第 101 条整次写入失败，且一条都不落盘', () async {
    final store = VideoRuleStore();
    final batch = [
      for (var i = 0; i <= VideoRuleStore.maxRules; i++)
        _rule('源$i', id: 'rule_$i'),
    ];
    expect(batch, hasLength(VideoRuleStore.maxRules + 1));

    expect(await store.upsertAll(batch), isFalse);
    expect(await store.getAll(), isEmpty, reason: '拒绝整批，不静默截断');
  });

  test('坏 JSON → 空列表，不抛', () async {
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: '{not json',
    });
    expect(await VideoRuleStore().getAll(), isEmpty);
  });

  test('存储不是数组 → 空列表', () async {
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: '{"name":"不是数组"}',
    });
    expect(await VideoRuleStore().getAll(), isEmpty);
  });

  test('脏数据逐条过滤：非对象 / 缺 name / 缺 baseUrl / 重复 id', () async {
    final valid = _rule('好源', id: 'rule_ok').toJson();
    final duplicate = _rule('重复', id: 'rule_ok').toJson();
    SharedPreferences.setMockInitialValues({
      VideoRuleStore.storageKey: jsonEncode([
        valid,
        42,
        'junk',
        {'name': '', 'baseUrl': 'https://empty.example'},
        {'name': '没地址', 'baseUrl': '   '},
        duplicate,
      ]),
    });

    final list = await VideoRuleStore().getAll();
    expect(list, hasLength(1));
    expect(list.single.id, 'rule_ok');
    // 重复 id 保留存储顺序里的第一条
    expect(list.single.name, '好源');
  });

  test('upsert 时会丢掉不可用的规则（没有 name / baseUrl）', () async {
    final store = VideoRuleStore();
    final ok = await store.upsertAll([
      parseVideoRule({'name': '', 'baseUrl': 'https://x.example'}),
      parseVideoRule({'name': '没地址', 'baseUrl': ''}),
    ]);
    expect(ok, isTrue);
    expect(await store.getAll(), isEmpty);
  });
}
