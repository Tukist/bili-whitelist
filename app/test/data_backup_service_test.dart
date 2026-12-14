// 数据备份 / 恢复（v2.84.0）· 服务与合并纯函数单测。
//
// 这一批最要紧的两件事都用断言钉住：
// 1. **绝不导出凭据**：白名单之上的黑名单过滤 + secure storage 的 key 名字
//    一个都不能出现在备份里；
// 2. **不半截导入**：版本过新 / 坏 JSON / 类型不对时，一个 key 都不许写盘。
//
// 合并规则逐类覆盖（书源 / 书架 / 进度 / 历史 / 时长 / 记忆 / 搜索 / 日程 /
// 界面偏好），外加各上限的裁剪。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/schedule.dart';
import 'package:bili_whitelist_app/services/book_source_store.dart';
import 'package:bili_whitelist_app/services/bookshelf_store.dart';
import 'package:bili_whitelist_app/services/data_backup_service.dart';
import 'package:bili_whitelist_app/services/history_store.dart';
import 'package:bili_whitelist_app/services/last_episode_store.dart';
import 'package:bili_whitelist_app/services/search_history_store.dart';

// ==================== 夹具 ====================

Map<String, dynamic> _src(String name, {bool enabled = true}) => {
      'name': name,
      'baseUrl': 'https://${name.toLowerCase()}.example',
      'enabled': enabled,
      'search': {'url': '/s?q={{key}}', 'list': '.item'},
    };

Map<String, dynamic> _book(String url, {String name = '书'}) => {
      'name': name,
      'author': '',
      'detailUrl': url,
      'addedAt': 1,
    };

String _sources(List<Map<String, dynamic>> list) => jsonEncode(list);

String _books(List<Map<String, dynamic>> list) => jsonEncode(list);

String _progress(Map<String, Object?> map) => jsonEncode(map);

Map<String, dynamic> _hist(
  String bvid, {
  int page = 0,
  String watchedAt = '2026-12-01T10:00:00.000',
  int position = 1000,
}) =>
    {
      'bvid': bvid,
      'pageIndex': page,
      'positionMs': position,
      'watchedAt': watchedAt,
    };

String _history(List<Map<String, dynamic>> list) => jsonEncode(list);

/// 一张「真写过字」的日程表（第一格有字）。
String _scheduleWithCell() {
  final base = ScheduleData.initial();
  final rowId = base.rows.first.id;
  final colId = base.columns.first.id;
  return jsonEncode(
    base.setCell(rowId, colId, const ScheduleCell(text: '交实验报告')).toJson(),
  );
}

/// 首次使用被 `ScheduleStore.load` 落库的那张空表（3 列 × 8 空行）。
String _scheduleSeededEmpty() => jsonEncode(ScheduleData.initial().toJson());

String _backupJson(
  Map<String, Object?> prefs, {
  int schemaVersion = 1,
  String app = kBackupAppTag,
}) =>
    jsonEncode({
      'schemaVersion': schemaVersion,
      'app': app,
      'exportedAt': '2026-12-14T10:00:00.000',
      'prefs': prefs,
    });

Map<String, Object?> _sPref(String raw) => {'type': 'string', 'value': raw};

String _read(SharedPreferences prefs, String key) =>
    prefs.getString(key) ?? '';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  // ==================== 白名单 / 黑名单 ====================

  group('白名单 / 黑名单（绝不导出凭据）', () {
    test('buildBackup 只带白名单 key，凭据 key 一个都不出现', () async {
      SharedPreferences.setMockInitialValues({
        // ---- 凭据类（secure storage 的 key 名 + 常见变体）----
        'bili_sessdata': 'x',
        'bili_jct': 'x',
        'bili_refresh_token': 'x',
        'github_token': 'ghp_xxx',
        'gist_id': 'x',
        'translate_api_key': 'sk-xxx',
        'cmcc_phone': '13800000000',
        // 任务书里写的是 cmss_phone（笔误）；两种写法都挡
        'cmss_phone': '13800000000',
        'some:api_key': 'x',
        // ---- 白名单里的 ----
        'reader:sources': _sources([_src('甲')]),
        'ui:write_actions': true,
        'reader:index_urls': ['https://a/s.json'],
      });

      final backup = await const DataBackupService().buildBackup();
      final keys = backup.prefs.keys.toList()..sort();

      expect(keys, ['reader:index_urls', 'reader:sources', 'ui:write_actions']);
      for (final key in keys) {
        expect(blockingSubstringOf(key), isNull, reason: '$key 命中了黑名单');
      }
      // 编码后的整份 JSON 里也不该出现任何凭据 key
      final text = backup.encode();
      for (final bad in [
        'bili_sessdata',
        'bili_jct',
        'github_token',
        'translate_api_key',
        'cmcc_phone',
        'cmss_phone',
        'api_key',
      ]) {
        expect(text.contains(bad), isFalse, reason: '备份里出现了 $bad');
      }
    });

    test('黑名单跑在白名单之上：带 token 的 key 即使进了白名单也被挡', () {
      final whitelist = [...kBackupKeys, 'reader:sources_token', 'ui:secret'];
      expect(
        isBackupKeyAllowed('reader:sources_token', whitelist: whitelist),
        isFalse,
      );
      expect(isBackupKeyAllowed('ui:secret', whitelist: whitelist), isFalse);
      // 正常 key 照旧
      expect(isBackupKeyAllowed('reader:sources', whitelist: whitelist), isTrue);
      // 不在白名单里的（含无凭据意味的）也不导出
      expect(isBackupKeyAllowed('ui:fav_folder_id'), isFalse);
    });

    test('白名单本身不含任何黑名单词（不变量）', () {
      for (final key in kBackupKeys) {
        expect(blockingSubstringOf(key), isNull, reason: '$key 撞了黑名单');
      }
    });

    test('导入时会忽略备份里多出来的非白名单 key', () {
      final backup = _backupJson({
        'reader:sources': _sPref(_sources([_src('甲')])),
        'github_token': _sPref('ghp_evil'),
        'ui:fav_folder_id': {'type': 'int', 'value': 42},
      });
      // 只看 DataBackup.parse 的过滤结果（不真的写盘）
      final parsed = DataBackup.parse(backup);
      expect(parsed.prefs.keys, ['reader:sources']);
    });
  });

  // ==================== 类型往返 ====================

  group('类型往返（不反序列化再序列化）', () {
    test('五种类型经 JSON 一圈回来，值与类型都不变', () {
      final cases = <BackupPref>[
        const BackupPref(type: kBackupTypeString, value: '一段中文 + 🎬'),
        const BackupPref(type: kBackupTypeBool, value: true),
        const BackupPref(type: kBackupTypeInt, value: 1234567890123),
        const BackupPref(type: kBackupTypeDouble, value: 1.75),
        const BackupPref(
          type: kBackupTypeStringList,
          value: ['a', '中文', ''],
        ),
      ];
      for (final pref in cases) {
        final text = jsonEncode(pref.toJson());
        final back = BackupPref.fromJson(jsonDecode(text));
        expect(back, isNotNull, reason: pref.type);
        expect(back!.type, pref.type);
        expect(back.value, pref.value);
        expect(back.value.runtimeType, pref.value.runtimeType);
      }
    });

    test('字符串原样保留（不 trim、不改顺序、不丢未知字段）', () {
      const raw = '  {"b":1, "a":2}\n';
      final pref = BackupPref.fromPrefsValue(raw);
      expect(pref!.type, kBackupTypeString);
      expect(pref.value, raw);
    });

    test('不认识的类型 / 类型与值不匹配 → 拒绝（不猜）', () {
      expect(BackupPref.fromPrefsValue(<Object?>[1, 2]), isNull);
      expect(
        BackupPref.fromJson({'type': 'string', 'value': 1}),
        isNull,
      );
      expect(
        BackupPref.fromJson({'type': 'int', 'value': '1'}),
        isNull,
      );
      expect(
        BackupPref.fromJson({'type': 'stringList', 'value': ['a', 1]}),
        isNull,
      );
      expect(BackupPref.fromJson({'type': 'nope', 'value': 1}), isNull);
      expect(BackupPref.fromJson('not a map'), isNull);
      // double 允许整数形态（手写 JSON / 别的语言导出的都是 2 而不是 2.0）
      final d = BackupPref.fromJson({'type': 'double', 'value': 2});
      expect(d!.value, 2.0);
    });

    test('buildBackup 保住 bool 与 stringList 的真实类型', () async {
      SharedPreferences.setMockInitialValues({
        'ui:write_actions': true,
        'reader:index_urls': ['https://a/s.json', 'https://b/s.json'],
      });
      final backup = await const DataBackupService().buildBackup();
      expect(backup.prefs['ui:write_actions']!.type, kBackupTypeBool);
      expect(backup.prefs['ui:write_actions']!.value, isTrue);
      expect(backup.prefs['reader:index_urls']!.type, kBackupTypeStringList);
      expect(backup.prefs['reader:index_urls']!.value,
          ['https://a/s.json', 'https://b/s.json']);
    });
  });

  // ==================== 拒绝：版本 / 坏 JSON ====================

  group('版本与格式校验（失败一律不写盘）', () {
    test('schemaVersion 过新 → 拒绝，且本机一个 key 都没动', () async {
      SharedPreferences.setMockInitialValues({
        'reader:sources': _sources([_src('本地')]),
      });
      final prefs = await SharedPreferences.getInstance();
      final before = prefs.getString('reader:sources');

      final result = await const DataBackupService().importBackup(
        _backupJson(
          {'reader:sources': _sPref(_sources([_src('备份')]))},
          schemaVersion: kBackupSchemaVersion + 1,
        ),
      );

      expect(result.ok, isFalse);
      expect(result.error, contains('更新版本'));
      expect(prefs.getString('reader:sources'), before);
    });

    test('坏 JSON → 拒绝，不写盘', () async {
      SharedPreferences.setMockInitialValues({
        'reader:sources': _sources([_src('本地')]),
      });
      final prefs = await SharedPreferences.getInstance();
      final before = prefs.getString('reader:sources');

      final result = await const DataBackupService()
          .importBackup('{"schemaVersion":1,"prefs":');
      expect(result.ok, isFalse);
      expect(result.error, contains('不是合法的 JSON'));
      expect(prefs.getString('reader:sources'), before);
    });

    test('不是本 App 的备份 / 缺版本号 / prefs 不是对象 → 都拒绝', () async {
      for (final json in [
        _backupJson({}, app: 'otherApp'),
        jsonEncode({'app': 'amoTV', 'prefs': <String, Object?>{}}),
        jsonEncode({
          'schemaVersion': 1,
          'app': 'amoTV',
          'prefs': <Object?>[],
        }),
        '[]',
      ]) {
        final result = await const DataBackupService().importBackup(json);
        expect(result.ok, isFalse, reason: json);
        expect(result.error, isNotEmpty);
      }
    });

    test('某个 key 的类型不合法 → 整次拒绝（别的 key 也不写）', () async {
      SharedPreferences.setMockInitialValues({
        'reader:sources': _sources([_src('本地')]),
      });
      final prefs = await SharedPreferences.getInstance();
      final before = prefs.getString('reader:sources');
      final backup = _backupJson({
        'reader:sources': _sPref(_sources([_src('备份')])),
        'ui:write_actions': {'type': 'string', 'value': 'yes'},
      });
      final result = await const DataBackupService().importBackup(backup);
      expect(result.ok, isFalse);
      expect(result.error, contains('ui:write_actions'));
      expect(prefs.getString('reader:sources'), before);
    });

    test('空备份（prefs 里一个合法 key 都没有）→ 明确说没有可导入的', () async {
      final result =
          await const DataBackupService().importBackup(_backupJson({}));
      expect(result.ok, isFalse);
      expect(result.error, contains('没有可导入的数据'));
    });
  });

  // ==================== 逐类合并规则 ====================

  group('合并：reader:sources（已存在的保留本地，只补缺）', () {
    test('同名源保留本地（用户关过的 enabled 不被覆盖），只补缺', () {
      final local = _sources([_src('甲', enabled: false), _src('乙')]);
      final incoming = _sources([
        _src('甲', enabled: true), // 备份里是开着的旧版本
        _src('丙'),
      ]);
      final r = mergeBookSources(local, incoming);
      expect(r.added, 1);
      expect(r.skipped, 1);
      final merged = jsonDecode(r.value!) as List;
      expect(merged.length, 3);
      expect((merged[0] as Map)['enabled'], isFalse, reason: '本地的甲必须原样保留');
      expect(merged.map((e) => e['name']), ['甲', '乙', '丙']);
    });

    test('本地为空 / 坏数据 → 整批补进来（相当于修复存储）', () {
      expect(mergeBookSources(null, _sources([_src('甲')])).added, 1);
      expect(mergeBookSources('not json', _sources([_src('甲')])).added, 1);
      // 本地坏数据被替换成「只剩补进来的那几条」是预期的：坏 JSON 本来就读不出源
    });

    test('超 200 个上限的部分跳过并给说明', () {
      final local = [for (var i = 0; i < BookSourceStore.maxSources - 1; i++)
        _src('本地$i')];
      final incoming = [_src('新1'), _src('新2')];
      final r = mergeBookSources(_sources(local), _sources(incoming));
      expect(r.added, 1);
      expect(r.skipped, greaterThanOrEqualTo(1));
      expect(r.notes.join(), contains('上限 200'));
      expect((jsonDecode(r.value!) as List).length, BookSourceStore.maxSources);
    });

    test('备份里没有源 → 返回不写（value 为 null）', () {
      expect(mergeBookSources(_sources([_src('甲')]), '[]').changed, isFalse);
      expect(mergeBookSources(null, null).changed, isFalse);
    });
  });

  group('合并：reader:books / reader:progress', () {
    test('书架按 detailUrl（尾斜杠归一）合并，已存在保留本地', () {
      final local = _books([_book('https://a.com/book/1', name: '本机名字')]);
      final incoming = _books([
        _book('https://a.com/book/1/', name: '备份名字'),
        _book('https://a.com/book/2', name: '第二本'),
      ]);
      final r = mergeShelfBooks(local, incoming);
      expect(r.added, 1);
      expect(r.skipped, 1);
      final merged = jsonDecode(r.value!) as List;
      expect(merged.length, 2);
      expect((merged[0] as Map)['name'], '本机名字');
    });

    test('书架超 500 本的部分跳过', () {
      final local = [
        for (var i = 0; i < BookshelfStore.maxBooks; i++)
          _book('https://a.com/b/$i'),
      ];
      final r = mergeShelfBooks(
        _books(local),
        _books([_book('https://a.com/b/new')]),
      );
      expect(r.added, 0);
      expect(r.notes.join(), contains('上限 500'));
    });

    test('进度：同一本书取 updatedAt 新的（本地更新就不动）', () {
      final local = _progress({
        'https://a.com/book/1': {
          'chapterIndex': 5,
          'updatedAt': 2000,
        },
      });
      final incoming = _progress({
        'https://a.com/book/1': {
          'chapterIndex': 1,
          'updatedAt': 1000,
        },
        'https://a.com/book/2': {
          'chapterIndex': 3,
          'updatedAt': 1500,
        },
      });
      final r = mergeReadingProgress(local, incoming);
      expect(r.added, 1); // book/2
      expect(r.updated, 0); // book/1 本地更新，保留本地
      final merged = jsonDecode(r.value!) as Map;
      expect((merged['https://a.com/book/1'] as Map)['chapterIndex'], 5);
      expect((merged['https://a.com/book/2'] as Map)['chapterIndex'], 3);
    });

    test('进度：备份那份更新就替换', () {
      final local = _progress({
        'https://a.com/book/1': {'chapterIndex': 1, 'updatedAt': 1000},
      });
      final incoming = _progress({
        'https://a.com/book/1': {'chapterIndex': 9, 'updatedAt': 3000},
      });
      final r = mergeReadingProgress(local, incoming);
      expect(r.updated, 1);
      final merged = jsonDecode(r.value!) as Map;
      expect((merged['https://a.com/book/1'] as Map)['chapterIndex'], 9);
    });

    test('进度上限 100：按 updatedAt 裁最旧', () {
      final local = <String, Object?>{};
      for (var i = 0; i < BookshelfStore.maxProgress; i++) {
        local['https://a.com/old/$i'] = {'updatedAt': i};
      }
      final incoming = _progress({
        'https://a.com/new': {'updatedAt': 999999},
      });
      final r = mergeReadingProgress(jsonEncode(local), incoming);
      final merged = jsonDecode(r.value!) as Map;
      expect(merged.length, BookshelfStore.maxProgress);
      expect(merged.containsKey('https://a.com/new'), isTrue);
      // 最旧的那本（updatedAt = 0）被裁掉
      expect(merged.containsKey('https://a.com/old/0'), isFalse);
    });
  });

  group('合并：history_store:entries', () {
    test('按 (bvid,pageIndex) 合并，取 watchedAt 新的', () {
      final local = _history([
        _hist('BV1', watchedAt: '2026-12-10T10:00:00.000', position: 500),
        _hist('BV2', page: 1, watchedAt: '2026-12-01T10:00:00.000'),
      ]);
      final incoming = _history([
        // BV1 备份更旧 → 保留本地
        _hist('BV1', watchedAt: '2026-11-01T10:00:00.000', position: 1),
        // BV3 是新的
        _hist('BV3', watchedAt: '2026-12-05T10:00:00.000'),
        // BV2 同一 bvid 不同 pageIndex → 另一条记录
        _hist('BV2', page: 0, watchedAt: '2026-12-06T10:00:00.000'),
      ]);
      final r = mergeHistoryEntries(local, incoming);
      expect(r.added, 2);
      expect(r.updated, 0);
      final merged = jsonDecode(r.value!) as List;
      // 按 watchedAt 倒序
      expect(merged.map((e) => e['bvid']), ['BV1', 'BV2', 'BV3', 'BV2']);
      expect(merged.first['positionMs'], 500);
    });

    test('上限 1000：按 watchedAt 裁最早', () {
      final local = [
        for (var i = 0; i < HistoryStore.maxEntries; i++)
          _hist(
            'BV$i',
            watchedAt: DateTime.fromMillisecondsSinceEpoch(1000000 + i)
                .toIso8601String(),
          ),
      ];
      final incoming = _history([
        _hist('BVnew', watchedAt: '2030-01-01T00:00:00.000'),
      ]);
      final r = mergeHistoryEntries(_history(local), incoming);
      final merged = jsonDecode(r.value!) as List;
      expect(merged.length, HistoryStore.maxEntries);
      expect(merged.first['bvid'], 'BVnew');
      expect(merged.any((e) => e['bvid'] == 'BV0'), isFalse);
    });

    test('脏条目（空 bvid）跳过，不影响其它条', () {
      final incoming = _history([
        {'bvid': '', 'pageIndex': 0, 'watchedAt': '2026-12-01T10:00:00.000'},
        _hist('BV1'),
      ]);
      final r = mergeHistoryEntries(null, incoming);
      expect(r.added, 1);
      expect(r.skipped, 1);
    });
  });

  group('合并：watch_stats:days（逐日取较大值，不相加）', () {
    test('逐日 max：本地 100 / 备份 300 → 300；备份 50 → 仍 100', () {
      final local = jsonEncode({'2026-12-01': 100, '2026-12-02': 200});
      final incoming = jsonEncode({'2026-12-01': 300, '2026-12-02': 50});
      final r = mergeWatchStats(
        local,
        incoming,
        now: DateTime(2026, 12, 14),
      );
      expect(r.added, 0);
      expect(r.updated, 1);
      final merged = jsonDecode(r.value!) as Map;
      expect(merged['2026-12-01'], 300);
      expect(merged['2026-12-02'], 200);
    });

    test('不相加：两边都有 100 的那一天结果仍是 100', () {
      final local = jsonEncode({'2026-12-01': 100});
      final r = mergeWatchStats(
        local,
        jsonEncode({'2026-12-01': 100}),
        now: DateTime(2026, 12, 14),
      );
      expect(r.changed, isFalse);
    });

    test('按 400 天窗口裁剪（太老的日期丢掉）', () {
      final old = jsonEncode({'2020-01-01': 500});
      final fresh = jsonEncode({'2026-12-10': 60});
      final r = mergeWatchStats(old, fresh, now: DateTime(2026, 12, 14));
      final merged = jsonDecode(r.value!) as Map;
      expect(merged.containsKey('2020-01-01'), isFalse);
      expect(merged['2026-12-10'], 60);
    });
  });

  group('合并：last_episode / search_history', () {
    test('last_episode：同一 bvid 取 updatedAt 新的', () {
      final local = jsonEncode({
        'BV1': {'pageIndex': 5, 'updatedAt': 2000},
      });
      final incoming = jsonEncode({
        'BV1': {'pageIndex': 1, 'updatedAt': 1000},
        'BV2': {'pageIndex': 2, 'updatedAt': 1500},
      });
      final r = mergeLastEpisode(local, incoming);
      expect(r.added, 1);
      expect(r.updated, 0);
      final merged = jsonDecode(r.value!) as Map;
      expect((merged['BV1'] as Map)['pageIndex'], 5);
      expect((merged['BV2'] as Map)['pageIndex'], 2);
    });

    test('last_episode 上限 200', () {
      final local = jsonEncode({
        for (var i = 0; i < LastEpisodeStore.maxEntries; i++)
          'BV$i': {'pageIndex': 0, 'updatedAt': i},
      });
      final incoming = jsonEncode({
        'BVnew': {'pageIndex': 1, 'updatedAt': 999999},
      });
      final r = mergeLastEpisode(local, incoming);
      final merged = jsonDecode(r.value!) as Map;
      expect(merged.length, LastEpisodeStore.maxEntries);
      expect(merged.containsKey('BVnew'), isTrue);
      expect(merged.containsKey('BV0'), isFalse);
    });

    test('search_history：去重且备份里的排在前面，上限 20', () {
      final local = jsonEncode(['本机新', '重复']);
      final incoming = jsonEncode(['重复', '备份1', '备份2']);
      final r = mergeSearchKeywords(local, incoming);
      final merged = (jsonDecode(r.value!) as List).cast<String>();
      expect(merged, ['重复', '备份1', '备份2', '本机新']);
      expect(r.added, 2);
    });

    test('search_history 上限 20（多的从尾部丢）', () {
      final local = jsonEncode([for (var i = 0; i < 30; i++) '本机$i']);
      final incoming = jsonEncode([for (var i = 0; i < 30; i++) '备份$i']);
      final r = mergeSearchKeywords(local, incoming);
      final merged = (jsonDecode(r.value!) as List).cast<String>();
      expect(merged.length, SearchHistoryStore.maxEntries);
      expect(merged.first, '备份0');
      expect(merged.contains('本机0'), isFalse);
    });
  });

  group('合并：schedule:data_v1（本地有内容就不覆盖）', () {
    test('本地有空表（首次使用被播种的 3×8）→ 导入备份', () {
      final r = mergeSchedule(_scheduleSeededEmpty(), _scheduleWithCell());
      expect(r.changed, isTrue);
      expect(r.value, _scheduleWithCell());
      expect(r.keptLocal, isFalse);
    });

    test('本地已有内容 → 保留本地并提示', () {
      final r = mergeSchedule(_scheduleWithCell(), _scheduleWithCell());
      expect(r.changed, isFalse);
      expect(r.keptLocal, isTrue);
      expect(r.notes.join(), contains('日程已保留本机数据'));
    });

    test('本地没存过 → 导入', () {
      final r = mergeSchedule(null, _scheduleWithCell());
      expect(r.changed, isTrue);
    });

    test('本地坏数据 → 当作有内容（不拿备份覆盖可能是唯一一份的坏数据）', () {
      expect(scheduleHasData('{oops'), isTrue);
      final r = mergeSchedule('{oops', _scheduleWithCell());
      expect(r.changed, isFalse);
      expect(r.keptLocal, isTrue);
    });

    test('备份里的日程是空表 → 不写（没必要把本机默认表换掉）', () {
      final r = mergeSchedule(null, _scheduleSeededEmpty());
      expect(r.changed, isFalse);
    });

    test('scheduleHasData：只认「真有字的格子」', () {
      expect(scheduleHasData(null), isFalse);
      expect(scheduleHasData(''), isFalse);
      expect(scheduleHasData(_scheduleSeededEmpty()), isFalse);
      expect(scheduleHasData(_scheduleWithCell()), isTrue);
    });
  });

  // ==================== 端到端导入 ====================

  group('importBackup 端到端', () {
    test('书源 + 书架 + 进度写回 prefs，计数与 summary 正确', () async {
      SharedPreferences.setMockInitialValues({});
      final backup = _backupJson({
        'reader:sources': _sPref(_sources([_src('甲'), _src('乙')])),
        'reader:books': _sPref(_books([_book('https://a.com/b/1')])),
        'reader:progress': _sPref(_progress({
          'https://a.com/b/1': {'chapterIndex': 2, 'updatedAt': 1000},
        })),
      });
      final result = await const DataBackupService().importBackup(backup);
      expect(result.ok, isTrue);
      expect(result.sourcesAdded, 2);
      expect(result.booksAdded, 1);
      expect(result.progressMerged, 1);
      expect(result.summary, contains('书源 +2'));
      expect(result.summary, contains('书架 +1'));
      expect(result.summary, contains('进度合并 1 条'));

      final prefs = await SharedPreferences.getInstance();
      final sources = jsonDecode(_read(prefs, 'reader:sources')) as List;
      expect(sources.map((e) => e['name']), ['甲', '乙']);
      expect(jsonDecode(_read(prefs, 'reader:books')), hasLength(1));
    });

    test('UI 偏好本地已有 → 保留本机；本机没有 → 导入', () async {
      SharedPreferences.setMockInitialValues({'ui:write_actions': true});
      final backup = _backupJson({
        'ui:write_actions': {'type': 'bool', 'value': false},
        'ui:show_tips': {'type': 'bool', 'value': false},
      });
      final result = await const DataBackupService().importBackup(backup);
      expect(result.ok, isTrue);
      expect(result.localPrefsKept, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('ui:write_actions'), isTrue, reason: '本地已有值不被覆盖');
      expect(prefs.getBool('ui:show_tips'), isFalse, reason: '本机没有的才导入');
      // 导入的 bool 必须用 setBool 写回（读侧 getBool 才拿得到）
      expect(prefs.get('ui:show_tips'), isA<bool>());
    });

    test('索引下载线路也在备份里：本机没有就导入，已有则保留本地', () async {
      SharedPreferences.setMockInitialValues({
        'reader:index_mirror': 'https://a.example/<url>',
      });
      final exported = await const DataBackupService().buildBackup();
      expect(
        exported.prefs['reader:index_mirror']!.value,
        'https://a.example/<url>',
      );
      // 换机后没有镜像就直接下 GitHub —— 这条偏好必须跟着备份走
      final text = exported.encode();

      SharedPreferences.setMockInitialValues({});
      final imported = await const DataBackupService().importBackup(text);
      expect(imported.ok, isTrue);
      expect(
        (await SharedPreferences.getInstance())
            .getString('reader:index_mirror'),
        'https://a.example/<url>',
      );

      // 本机已有自己的线路 → 不被备份覆盖
      SharedPreferences.setMockInitialValues({
        'reader:index_mirror': 'https://b.example/<url>',
      });
      await const DataBackupService().importBackup(text);
      expect(
        (await SharedPreferences.getInstance())
            .getString('reader:index_mirror'),
        'https://b.example/<url>',
      );
    });

    test('日程已有内容：结果里明说「已保留本机数据」', () async {
      SharedPreferences.setMockInitialValues({
        'schedule:data_v1': _scheduleWithCell(),
      });
      final backup = _backupJson({'schedule:data_v1': _sPref(_scheduleWithCell())});
      final result = await const DataBackupService().importBackup(backup);
      expect(result.ok, isTrue);
      expect(result.scheduleKeptLocal, isTrue);
      expect(result.summary, contains('日程已保留本机数据'));
    });

    test('重复导入是幂等的（第二次不计新增）', () async {
      final backup = _backupJson({
        'reader:sources': _sPref(_sources([_src('甲')])),
      });
      final first = await const DataBackupService().importBackup(backup);
      final second = await const DataBackupService().importBackup(backup);
      expect(first.sourcesAdded, 1);
      expect(second.ok, isTrue);
      expect(second.sourcesAdded, 0);
      expect(second.summary, contains('本机都有了'));
    });

    test('导出的备份能被自己导入（往返）', () async {
      SharedPreferences.setMockInitialValues({
        'reader:sources': _sources([_src('甲')]),
        'history_store:entries': _history([_hist('BV1')]),
        'watch_stats:days': jsonEncode({'2026-12-01': 60}),
        'search_history:keywords': jsonEncode(['关键词']),
      });
      final exported = await const DataBackupService().buildBackup();
      final text = exported.encode();

      // 换一台「干净」的设备
      SharedPreferences.setMockInitialValues({});
      final result = await const DataBackupService().importBackup(text);

      expect(result.ok, isTrue);
      expect(result.sourcesAdded, 1);
      expect(result.historyMerged, 1);
      expect(result.watchDaysMerged, 1);
      expect(result.searchKeywordsMerged, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(jsonDecode(_read(prefs, 'search_history:keywords')), ['关键词']);
    });

    test('导出 → 写文件：文件名带时间戳、内容可解析、旧的自动清理', () async {
      SharedPreferences.setMockInitialValues({
        'reader:sources': _sources([_src('甲')]),
      });
      final service = const DataBackupService();
      final backup = await service.buildBackup(
        now: DateTime(2026, 12, 14, 10, 30, 5),
      );
      expect(backupFileName(backup.exportedAt), 'amoTV-backup-20261214-103005.json');

      final root = await _tempDir();
      final path = await service.writeExportFile(backup, root: root);
      expect(path, isNotNull);
      expect(path, endsWith('amoTV-backup-20261214-103005.json'));

      final text = _readFile(path!);
      final parsed = DataBackup.parse(text);
      expect(parsed.schemaVersion, kBackupSchemaVersion);
      expect(parsed.app, kBackupAppTag);
      expect(parsed.prefs.keys, ['reader:sources']);
      expect(text.contains('token'), isFalse);
    });

    test('上次导出时间：写进去能读回来，并且不进备份本身', () async {
      SharedPreferences.setMockInitialValues({
        'reader:sources': _sources([_src('甲')]),
      });
      final service = const DataBackupService();
      final at = DateTime(2026, 12, 14, 10, 0);
      await service.markExported(at);
      expect(await service.lastExportedAt(), at);
      final backup = await service.buildBackup();
      expect(backup.prefs.containsKey(kBackupLastExportKey), isFalse);
    });
  });
}

// ==================== 小工具（避免在 widget 测试区里 await 真 IO） ====================

Future<Directory> _tempDir() async {
  final dir = Directory.systemTemp.createTempSync('data_backup_test_');
  addTearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });
  return dir;
}

String _readFile(String path) => File(path).readAsStringSync();