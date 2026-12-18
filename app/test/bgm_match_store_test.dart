// Bangumi 匹配记忆（prefs `bgm:match`，v2.98.0 AC 批）单元测试：
// - 读写往返（subjectId / episodeId / subjectName / episodeTitle / at）
// - 同键覆盖只留一份并移到最新；上限 300 丢最旧
// - 坏 JSON / 坏条目容错；空媒体键不写不读
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/services/bgm_api.dart';

BgmMatch _match(int subjectId, int episodeId, {String name = '番组', String ep = '第1话', int at = 0}) =>
    BgmMatch(
      subjectId: subjectId,
      episodeId: episodeId,
      subjectName: name,
      episodeTitle: ep,
      at: at,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('保存 → 读回全字段（含 ext: / cid: 两种媒体键）；写入原始 JSON 形态正确', () async {
    expect(await loadBgmMatch('cid:1001'), isNull);

    final saved = await saveBgmMatch(
      'cid:1001',
      _match(253, 1027, name: '星际牛仔', ep: '第 1 话', at: 1700000000000),
    );
    expect(saved, isTrue);
    final got = await loadBgmMatch('cid:1001');
    expect(got, isNotNull);
    expect(got!.subjectId, 253);
    expect(got.episodeId, 1027);
    expect(got.subjectName, '星际牛仔');
    expect(got.episodeTitle, '第 1 话');
    expect(got.at, 1700000000000);

    await saveBgmMatch(
      'ext:http://127.0.0.1:8080/play/1',
      _match(99, 2001, name: '外部番', ep: '第2集'),
    );
    final ext = await loadBgmMatch('ext:http://127.0.0.1:8080/play/1');
    expect(ext!.episodeId, 2001);
    expect(ext.at, greaterThan(0), reason: 'at=0 时保存自动补当前时间');

    final prefs = await SharedPreferences.getInstance();
    final raw = jsonDecode(prefs.getString(kBgmMatchPrefsKey)!) as Map;
    expect(raw.keys.toSet(), {
      'cid:1001',
      'ext:http://127.0.0.1:8080/play/1',
    });
    final entry = raw['cid:1001'] as Map;
    expect(entry['subjectId'], 253);
    expect(entry['episodeId'], 1027);
    expect(entry['subjectName'], '星际牛仔');
    expect(entry['episodeTitle'], '第 1 话');
    expect(entry['at'], 1700000000000);
  });

  test('同键覆盖只留一份并移到最后（最新）；空键 / 非法 id 不写入', () async {
    await saveBgmMatch('cid:1', _match(1, 10, name: '旧'));
    await saveBgmMatch('cid:2', _match(2, 20, name: '二'));
    await saveBgmMatch('cid:1', _match(3, 30, name: '新'));

    final prefs = await SharedPreferences.getInstance();
    final raw = jsonDecode(prefs.getString(kBgmMatchPrefsKey)!) as Map;
    expect(raw.keys.toList(), ['cid:2', 'cid:1']);
    final got = await loadBgmMatch('cid:1');
    expect(got!.subjectId, 3);
    expect(got.episodeId, 30);
    expect(got.subjectName, '新');

    expect(await saveBgmMatch('', _match(4, 40)), isFalse);
    expect(await saveBgmMatch('cid:9', _match(0, 40)), isFalse);
    expect(await saveBgmMatch('cid:9', _match(9, 0)), isFalse);
    expect(await loadBgmMatch(''), isNull);
    final still = jsonDecode(prefs.getString(kBgmMatchPrefsKey)!) as Map;
    expect(still.keys.toSet(), {'cid:2', 'cid:1'});
  });

  test('上限 300：写入 305 条丢最旧，只留最后 300 条', () async {
    for (var i = 0; i < 305; i++) {
      await saveBgmMatch('cid:$i', _match(1000 + i, 2000 + i));
    }
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonDecode(prefs.getString(kBgmMatchPrefsKey)!) as Map;
    expect(raw.length, kBgmMatchMaxEntries);
    for (var i = 0; i < 5; i++) {
      expect(await loadBgmMatch('cid:$i'), isNull, reason: '最旧的 5 条被淘汰');
    }
    expect(await loadBgmMatch('cid:5'), isNotNull);
    expect((await loadBgmMatch('cid:304'))!.episodeId, 2304);
  });

  test('坏 JSON / 非对象 / 坏条目容错；保存时过滤旧坏条目', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kBgmMatchPrefsKey: '{not json',
    });
    expect(await loadBgmMatch('cid:1'), isNull);
    expect(await saveBgmMatch('cid:1', _match(1, 10)), isTrue);
    expect((await loadBgmMatch('cid:1'))!.episodeId, 10,
        reason: '旧数据损坏时以本次写入为准');

    SharedPreferences.setMockInitialValues(<String, Object>{
      kBgmMatchPrefsKey: jsonEncode({
        'cid:good': {
          'subjectId': 1,
          'episodeId': 2,
          'subjectName': '好',
          'episodeTitle': '第1话',
          'at': 123,
        },
        'cid:bad-no-ids': {'subjectName': '缺 id'},
        'cid:bad-zero': {'subjectId': 0, 'episodeId': 5},
        'cid:bad-str': 'not a map',
        'cid:num-str': {'subjectId': '7', 'episodeId': '8', 'at': '9'},
      }),
    });
    expect((await loadBgmMatch('cid:good'))!.episodeId, 2);
    expect(await loadBgmMatch('cid:bad-no-ids'), isNull);
    expect(await loadBgmMatch('cid:bad-zero'), isNull);
    expect(await loadBgmMatch('cid:bad-str'), isNull);
    final numStr = await loadBgmMatch('cid:num-str');
    expect(numStr!.subjectId, 7);
    expect(numStr.episodeId, 8);
    expect(numStr.at, 9);

    await saveBgmMatch('cid:new', _match(5, 6));
    final prefs = await SharedPreferences.getInstance();
    final raw = jsonDecode(prefs.getString(kBgmMatchPrefsKey)!) as Map;
    expect(raw.keys.toSet(), {'cid:good', 'cid:num-str', 'cid:new'},
        reason: '保存时坏条目被过滤掉');
  });
}
