// `BiliCacheService`（通道封装）+ `BiliCacheStore`（prefs）单测（v2.80.0）。
//
// 通道封装的口径与 `file_import_service.dart` 一致：**永不抛**，五种结果分开
// （成功 / 取消 / 权限异常 / 超限 / 坏数据），原生错误码 → 中文只在一处映射。
// 这里用 mock MethodChannel 直接驱动这五种，不依赖任何原生代码。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/services/bili_cache_service.dart';

const MethodChannel _channel = MethodChannel('bili_whitelist/bili_cache');

/// 装一个 mock handler；[onCall] 返回 null 表示"什么都不回"（由用例自己 result）。
void _mock(Future<Object?> Function(MethodCall call) onCall) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, onCall);
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null));
}

Map<String, Object?> _scanItem(
  String dirName, {
  int cid = 1,
  int page = 1,
  String bvid = 'BV1x',
  String? audio = 'content://x/audio.m4s',
  String? danmaku = 'content://x/danmaku.xml',
}) =>
    {
      'entryJson':
          '{"title":"标题$dirName","owner_name":"UP","bvid":"$bvid","avid":9,'
              '"total_time_milli":61000,"quality_pithy_description":"720P",'
              '"page_data":{"cid":$cid,"page":$page,"part":"第$page集"}}',
      'videoUri': 'content://x/$dirName/80/video.m4s',
      'audioUri': audio,
      'danmakuUri': danmaku,
      'dirPath': '96093419/$dirName',
      'dirName': dirName,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('pickDir：成功 / 取消 / 权限异常 / 坏数据', () {
    test('成功 → treeUri + displayName', () async {
      _mock((call) async {
        expect(call.method, 'pickDir');
        return {
          'treeUri': 'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FamoTV',
          'displayName': 'amoTV',
        };
      });
      final r = await const BiliCacheService().pickDir();
      expect(r.isOk, isTrue);
      expect(r.treeUri, contains('amoTV'));
      expect(r.displayName, 'amoTV');
      expect(r.isCancelled, isFalse);
    });

    test('用户取消（原生回 null）→ isCancelled，不是错误', () async {
      _mock((call) async => null);
      final r = await const BiliCacheService().pickDir();
      expect(r.isCancelled, isTrue);
      expect(r.error, isNull);
    });

    test('权限异常（PERMISSION_DENIED）→ 一句能直接显示的中文', () async {
      _mock((call) async => throw PlatformException(
            code: 'PERMISSION_DENIED',
            message: 'Permission Denial',
          ));
      final r = await const BiliCacheService().pickDir();
      expect(r.isOk, isFalse);
      expect(r.error, contains('权限'));
      expect(r.isCancelled, isFalse);
    });

    test('返回的数据不对（字符串 / 缺 treeUri）→ 明确报错', () async {
      _mock((call) async => 'oops');
      expect((await const BiliCacheService().pickDir()).error, contains('数据不对'));

      _mock((call) async => {'displayName': 'x'});
      expect((await const BiliCacheService().pickDir()).error, contains('目录地址'));
    });

    test('没有原生实现（MissingPluginException）→ 人话而不是抛', () async {
      // 不装 handler = MissingPluginException
      final r = await const BiliCacheService().pickDir();
      expect(r.isOk, isFalse);
      expect(r.error, contains('不支持'));
    });
  });

  group('scan', () {
    test('成功：两条真实形状的条目都解析出来', () async {
      _mock((call) async {
        expect(call.method, 'scan');
        expect((call.arguments as Map)['treeUri'], 'tree://x');
        return {
          'items': [
            _scanItem('c_164041745', cid: 164041745, page: 1),
            _scanItem('c_299371290', cid: 299371290, page: 2),
          ],
          'truncated': false,
        };
      });
      final r = await const BiliCacheService().scan('tree://x');
      expect(r.isOk, isTrue);
      expect(r.entries, hasLength(2));
      expect(r.entries[0].cid, 164041745);
      expect(r.entries[1].cid, 299371290);
      expect(r.entries[1].pageIndex, 1);
      expect(r.entries[0].quality, '720P');
      expect(r.truncated, isFalse);
    });

    test('单条坏数据只跳那条（其余照常出）', () async {
      _mock((call) async => {
            'items': [
              {'videoUri': '', 'entryJson': '{}', 'dirName': 'c_1'}, // 没有视频轨
              {'videoUri': 'content://x/v.m4s', 'entryJson': '{脏', 'dirName': 'c_2'},
              _scanItem('c_3'),
            ],
            'truncated': false,
          });
      final r = await const BiliCacheService().scan('tree://x');
      expect(r.isOk, isTrue);
      expect(r.entries, hasLength(1));
      expect(r.entries.single.dirName, 'c_3');
      expect(r.truncated, isFalse, reason: '跳过坏数据不是"被截断"');
    });

    test('超限（原生给了 600 条）→ 只留 500 条并标 truncated', () async {
      _mock((call) async => {
            'items': [
              for (var i = 0; i < 600; i++)
                _scanItem('c_$i', cid: i, page: 1),
            ],
            'truncated': false,
          });
      final r = await const BiliCacheService().scan('tree://x');
      expect(r.isOk, isTrue);
      expect(r.entries, hasLength(kBiliCacheMaxEntries));
      expect(r.truncated, isTrue, reason: '被 Dart 侧截了也要如实告知');
    });

    test('原生自己标了 truncated → 透传', () async {
      _mock((call) async => {'items': <Object?>[], 'truncated': true});
      final r = await const BiliCacheService().scan('tree://x');
      expect(r.isOk, isTrue);
      expect(r.entries, isEmpty);
      expect(r.truncated, isTrue);
    });

    test('坏数据（返回不是 Map / items 不是 List）→ 报错而不是抛', () async {
      _mock((call) async => 42);
      expect((await const BiliCacheService().scan('tree://x')).error,
          contains('数据不对'));

      _mock((call) async => {'items': 'nope'});
      expect((await const BiliCacheService().scan('tree://x')).error,
          contains('数据不对'));
    });

    test('原生扫描失败（SCAN_FAILED）→ 带上原因', () async {
      _mock((call) async => throw PlatformException(
            code: 'SCAN_FAILED',
            message: '扫描失败（SecurityException）：拒绝访问',
          ));
      final r = await const BiliCacheService().scan('tree://x');
      expect(r.isOk, isFalse);
      expect(r.error, contains('拒绝访问'));
    });

    test('treeUri 为空 → 不调通道，直接给「还没选择」', () async {
      var called = false;
      _mock((call) async {
        called = true;
        return null;
      });
      final r = await const BiliCacheService().scan('');
      expect(called, isFalse);
      expect(r.error, contains('还没有选择'));
    });
  });

  group('readText / forget', () {
    test('成功 → 原文；去 BOM 由原生做，这里只透传', () async {
      _mock((call) async {
        expect(call.method, 'readText');
        expect((call.arguments as Map)['maxBytes'], kBiliCacheMaxTextBytes);
        return {'content': '<i><d p="1,1,25,16777215">hi</d></i>', 'bytes': 42};
      });
      final text = await const BiliCacheService()
          .readText('content://x/danmaku.xml');
      expect(text, contains('<d'));
    });

    test('超限 / 读失败 → null（弹幕是增强功能，不拦播放）', () async {
      _mock((call) async =>
          throw PlatformException(code: 'FILE_TOO_LARGE', message: '太大'));
      expect(await const BiliCacheService().readText('content://x/d.xml'), isNull);

      _mock((call) async => throw PlatformException(code: 'READ_FAILED'));
      expect(await const BiliCacheService().readText('content://x/d.xml'), isNull);

      _mock((call) async => {'bytes': 1}); // 没有 content
      expect(await const BiliCacheService().readText('content://x/d.xml'), isNull);
    });

    test('uri 为空 → 不调通道', () async {
      var called = false;
      _mock((call) async {
        called = true;
        return null;
      });
      expect(await const BiliCacheService().readText(''), isNull);
      expect(called, isFalse);
    });

    test('forget 出错也不抛', () async {
      _mock((call) async => throw PlatformException(code: 'BOOM'));
      await const BiliCacheService().forget('tree://x'); // 不抛即通过
      _mock((call) async => {'ok': true});
      await const BiliCacheService().forget();
    });
  });

  group('错误码 → 中文（只在一处映射）', () {
    test('每个码都给一句人话', () {
      expect(BiliCacheService.messageForError('PERMISSION_DENIED', null),
          contains('权限'));
      expect(BiliCacheService.messageForError('BAD_URI', null), contains('无效'));
      expect(BiliCacheService.messageForError('FILE_TOO_LARGE', null),
          contains('太大'));
      expect(BiliCacheService.messageForError('BUSY', null), contains('还没结束'));
      expect(BiliCacheService.messageForError('NO_PICKER', null),
          contains('目录选择器'));
      expect(BiliCacheService.messageForError('READ_FAILED', '磁盘错误'),
          '磁盘错误');
      expect(BiliCacheService.messageForError('WHATEVER', null), contains('失败'));
    });
  });

  group('BiliCacheStore（prefs）', () {
    test('目录 URI：存 / 读 / 清', () async {
      const store = BiliCacheStore();
      expect(await store.loadTreeUri(), isNull);

      await store.saveTreeUri('content://tree/x');
      expect(await store.loadTreeUri(), 'content://tree/x');

      await store.saveTreeUri(null);
      expect(await store.loadTreeUri(), isNull);
    });

    test('上次扫描：存 / 读往返（条目 + truncated + 目录名）', () async {
      const store = BiliCacheStore();
      final entry = parseBiliEntry(
        '{"title":"t","bvid":"BV1","page_data":{"cid":5,"page":2,"part":"p"}}',
        videoUri: 'content://x/video.m4s',
        audioUri: 'content://x/audio.m4s',
        dirName: 'c_5',
      )!;
      await store.saveLastScan(
        treeUri: 'tree://x',
        dirName: 'amoTV',
        entries: [entry],
        truncated: true,
      );

      final scan = await store.loadLastScan();
      expect(scan, isNotNull);
      expect(scan!.treeUri, 'tree://x');
      expect(scan.dirName, 'amoTV');
      expect(scan.truncated, isTrue);
      expect(scan.entries, hasLength(1));
      expect(scan.entries.single.cid, 5);
      expect(scan.entries.single.pageIndex, 1);
      expect(scan.entries.single.audioUri, 'content://x/audio.m4s');
    });

    test('上次扫描：坏 JSON → null（不崩、不清空目录授权）', () async {
      SharedPreferences.setMockInitialValues({
        BiliCacheStore.lastScanKey: '{not json',
        BiliCacheStore.treeUriKey: 'tree://x',
      });
      const store = BiliCacheStore();
      expect(await store.loadLastScan(), isNull);
      expect(await store.loadTreeUri(), 'tree://x');
    });

    test('clear：两个 key 一起清', () async {
      const store = BiliCacheStore();
      await store.saveTreeUri('tree://x');
      await store.saveLastScan(
        treeUri: 'tree://x',
        dirName: 'd',
        entries: const [],
      );
      await store.clear();
      expect(await store.loadTreeUri(), isNull);
      expect(await store.loadLastScan(), isNull);
    });
  });

  group('删除（v2.81.0）', () {
    BiliCacheEntry entry(
      String dir, {
      String? group = 'content://tree/96093419',
      String? entryUri,
    }) =>
        parseBiliEntry(
          '{"title":"标题$dir","bvid":"BV1","page_data":{"cid":1,"page":1}}',
          videoUri: 'content://x/$dir/80/video.m4s',
          dirName: dir,
          entryDirUri: entryUri ?? 'content://tree/$dir',
          groupDirUri: group,
        )!;

    test('成功：回 deleted / freedBytes / 无失败', () async {
      _mock((call) async {
        expect(call.method, 'deleteEntries');
        expect((call.arguments as Map)['dirUris'], ['content://tree/c_1']);
        return {
          'deleted': 1,
          'failed': <Object?>[],
          'freedBytes': 6291456,
          'partial': false,
        };
      });
      final r = await const BiliCacheService().deleteEntry(entry('c_1'));
      expect(r.isOk, isTrue);
      expect(r.deletedCount, 1);
      expect(r.freedBytes, 6291456);
      expect(r.hasFailures, isFalse);
      expect(r.partial, isFalse);
    });

    test('部分失败：失败条目映射成中文、不计入 deletedCount', () async {
      _mock((call) async => {
            'deleted': 1,
            'failed': [
              {
                'uri': 'content://tree/c_2',
                'code': 'NOT_SUPPORTED',
                'message': 'UnsupportedOperationException',
              },
            ],
            'freedBytes': 100,
            'partial': false,
          });
      final r = await const BiliCacheService()
          .deleteDirs(['content://tree/c_1', 'content://tree/c_2']);
      expect(r.isOk, isTrue);
      expect(r.deletedCount, 1, reason: '失败的那条不能算进成功数');
      expect(r.hasFailures, isTrue);
      expect(r.failures.single.uri, 'content://tree/c_2');
      expect(r.failures.single.code, 'NOT_SUPPORTED');
      expect(r.failures.single.message, contains('不支持删除'));
      expect(r.failures.single.message, contains('文件还在'));
    });

    test('DELETE 的返回数据不对 → 一句「返回的数据不对」，不抛', () async {
      _mock((call) async => 'oops');
      final r = await const BiliCacheService().deleteDirs(['content://tree/c_1']);
      expect(r.isOk, isFalse);
      expect(r.error, contains('数据不对'));
    });

    test('无写权限（旧版本只授了读）：整次失败 → 提示重新选择目录', () async {
      _mock((call) async => throw PlatformException(
            code: 'NO_WRITE_PERMISSION',
            message: 'Permission Denial: writing',
          ));
      final r = await const BiliCacheService().deleteEntry(entry('c_1'));
      expect(r.isOk, isFalse);
      expect(r.error, contains('只读权限'));
      expect(r.error, contains('重新选择目录'));
      expect(r.deletedCount, 0, reason: '失败不能显示成已删除');
    });

    test('不支持删除（NOT_ALLOWED / DELETE_FAILED）→ 各自的人话', () async {
      _mock((call) async => throw PlatformException(code: 'NOT_ALLOWED'));
      expect(
        (await const BiliCacheService().deleteGroup('content://tree/9609'))
            .error,
        contains('不在扫描结果里'),
      );

      _mock((call) async => throw PlatformException(
            code: 'DELETE_FAILED',
            message: '删除失败（IOException）：磁盘错误',
          ));
      expect(
        (await const BiliCacheService().deleteDirs(['content://tree/c_1'])).error,
        contains('磁盘错误'),
      );
    });

    test('没有原生实现（MissingPluginException）→ 人话而不是抛', () async {
      final r = await const BiliCacheService().deleteDirs(['content://tree/c_1']);
      expect(r.isOk, isFalse);
      expect(r.error, contains('不支持'));
    });

    test('deleteEntry：条目没有 entryDirUri → 不调通道，给可操作提示', () async {
      var called = false;
      _mock((call) async {
        called = true;
        return null;
      });
      final noUri = entry('c_1', entryUri: '');
      final r = await const BiliCacheService().deleteEntry(noUri);
      expect(called, isFalse);
      expect(r.isOk, isFalse);
      expect(r.error, contains('重新扫描'));
    });

    test('deleteGroup：没有 groupDirUri → 不调通道', () async {
      var called = false;
      _mock((call) async {
        called = true;
        return null;
      });
      final r = await const BiliCacheService().deleteGroup(null);
      expect(called, isFalse);
      expect(r.error, contains('重新扫描'));
    });

    test('applyDelete：成功后摘条目 + 刷新 last_scan（下次进页不再出现）', () async {
      final store = _RecordingStore();
      final service = BiliCacheService(store: store);
      final keep = entry('c_1');
      final gone = entry('c_2');
      final remaining = await service.applyDelete(
        entries: [keep, gone],
        result: const BiliCacheDeleteResult(deletedCount: 1, freedBytes: 1024),
        treeUri: 'tree://x',
        dirName: 'amoTV',
        entryDirUri: 'content://tree/c_2',
      );
      expect(remaining.single.dirName, 'c_1');
      expect(store.saveCalls, 1);
      expect(store.savedTreeUri, 'tree://x');
      expect(store.savedEntries!.single.dirName, 'c_1');
      expect(store.savedTruncated, isFalse);
    });

    test('applyDelete：一个都没删掉 → 列表原样、一条缓存都不写', () async {
      final store = _RecordingStore();
      final service = BiliCacheService(store: store);
      final entries = [entry('c_1')];
      final remaining = await service.applyDelete(
        entries: entries,
        result: const BiliCacheDeleteResult(
          error: '这个目录当初只授了只读权限，请重新选择目录（会请求写入权限）',
        ),
        treeUri: 'tree://x',
        dirName: 'amoTV',
        entryDirUri: 'content://tree/c_1',
      );
      expect(remaining, same(entries), reason: '失败不能顺手把列表擦掉');
      expect(store.saveCalls, 0);
    });

    test('applyDelete：PARTIAL 也算「动过文件」→ 摘条目并写缓存', () async {
      final store = _RecordingStore();
      final service = BiliCacheService(store: store);
      final remaining = await service.applyDelete(
        entries: [entry('c_1')],
        result: const BiliCacheDeleteResult(
          partial: true,
          failures: [
            BiliCacheDeleteFailure(
              uri: 'content://tree/c_1',
              code: 'PARTIAL',
              message: '文件太多，只删除了一部分',
            ),
          ],
        ),
        treeUri: 'tree://x',
        dirName: 'amoTV',
        entryDirUri: 'content://tree/c_1',
      );
      expect(remaining, isEmpty, reason: '半删的条目已经不可用，不能留在列表上');
      expect(store.saveCalls, 1);
    });

    test('remainingAfterDelete：单集按 entryDirUri、整组按 groupDirUri', () async {
      final a = entry('c_1');
      final b = entry('c_2');
      final other = entry('c_9', group: 'content://tree/111');

      expect(
        remainingAfterDelete([a, b, other], entryDirUri: 'content://tree/c_1')
            .map((e) => e.dirName),
        ['c_2', 'c_9'],
      );
      expect(
        remainingAfterDelete([a, b, other], groupDirUri: 'content://tree/96093419')
            .map((e) => e.dirName),
        ['c_9'],
      );
    });

    test('remainingAfterDelete：组里某条缺 groupDirUri 时按目录前缀兜底', () async {
      // 老数据：groupDirUri 为 null，entryDirUri 在要删的组目录里面
      final legacy = entry(
        'c_3',
        group: null,
        entryUri: 'content://tree/96093419%2Fc_3',
      );
      final outside = entry('c_4', group: 'content://tree/111');
      final remaining = remainingAfterDelete(
        [legacy, outside],
        groupDirUri: 'content://tree/96093419',
      );
      expect(remaining.map((e) => e.dirName), ['c_4']);
    });

    test('remainingAfterDelete：什么都不给 → 原样返回（不误删）', () {
      final a = entry('c_1');
      expect(remainingAfterDelete([a]), hasLength(1));
    });
  });

  group('多选删除 / 白名单播种（v2.83.0）', () {
    BiliCacheEntry entry(
      String dir, {
      String? group = 'content://tree/96093419',
      String? entryUri,
    }) =>
        parseBiliEntry(
          '{"title":"标题$dir","bvid":"BV1","page_data":{"cid":1,"page":1}}',
          videoUri: 'content://x/$dir/80/video.m4s',
          dirName: dir,
          entryDirUri: entryUri ?? 'content://tree/$dir',
          groupDirUri: group,
        )!;

    test('deletableUrisOf：去重、只留 content://、跳过空的', () {
      final a = entry('c_1');
      final b = entry('c_1', group: null); // 同一条的重复 URI
      final bad = parseBiliEntry(
        '{"title":"坏"}',
        videoUri: 'content://x/v.m4s',
        dirName: 'c_9',
        entryDirUri: 'file:///sdcard/x',
        groupDirUri: '',
      )!;
      expect(
        deletableUrisOf([a, b, bad]),
        ['content://tree/c_1', 'content://tree/96093419'],
      );
    });

    test('deletableUrisOf：超过上限就截断（与原生 MAX_SEEDED_URIS 对齐）', () {
      final many = [
        for (var i = 0; i < kBiliCacheMaxSeedUris; i++)
          entry('c_$i', group: 'content://tree/g_$i'),
      ];
      expect(deletableUrisOf(many), hasLength(kBiliCacheMaxSeedUris));
    });

    test('seedAllowedDeleteUris：一次通道调用，过滤 + 去重后传过去', () async {
      var calls = 0;
      List<String>? sent;
      _mock((call) async {
        calls++;
        expect(call.method, 'seedAllowedDeleteUris');
        sent = (call.arguments as Map)['dirUris'].cast<String>();
        return sent!.length;
      });
      final n = await const BiliCacheService().seedAllowedDeleteUris([
        'content://tree/c_1',
        ' content://tree/c_1 ', // 去重（trim 后相同）
        '',
        'file:///sdcard/x', // 不是 content://
        'content://tree/96093419',
      ]);
      expect(calls, 1, reason: '一次通道调用，不是每条一次');
      expect(sent, ['content://tree/c_1', 'content://tree/96093419']);
      expect(n, 2);
    });

    test('seedAllowedDeleteUris：空列表不调通道；通道出错返回 0 而不是抛', () async {
      var calls = 0;
      _mock((call) async {
        calls++;
        return 0;
      });
      expect(await const BiliCacheService().seedAllowedDeleteUris(['file:///x']),
          0);
      expect(calls, 0, reason: '一条都不合法时没必要往返');

      _mock((call) async => throw PlatformException(code: 'BOOM'));
      expect(
        await const BiliCacheService()
            .seedAllowedDeleteUris(['content://tree/c_1']),
        0,
      );
    });

    test('seedAllowedDeleteUris：没有原生实现（老版本）→ 0，不抛', () async {
      expect(
        await const BiliCacheService()
            .seedAllowedDeleteUris(['content://tree/c_1']),
        0,
      );
    });

    test('deleteDirs：N 个目录只发一次通道调用（不是 N 次）', () async {
      final targets = [
        'content://tree/c_1',
        'content://tree/c_2',
        'content://tree/c_3',
      ];
      var calls = 0;
      _mock((call) async {
        calls++;
        expect(call.method, 'deleteEntries');
        expect((call.arguments as Map)['dirUris'], targets);
        return {
          'deleted': 3,
          'failed': <Object?>[],
          'freedBytes': 300,
          'partial': false,
        };
      });
      final r = await const BiliCacheService().deleteDirs(targets);
      expect(calls, 1);
      expect(r.deletedCount, 3);
    });

    test('remainingAfterDeleteDirs：成功的摘掉、硬失败留下、PARTIAL 也算删过', () {
      final a = entry('c_1', group: 'content://tree/g1');
      final b = entry('c_2', group: 'content://tree/g2');
      final other = entry('c_9', group: 'content://tree/g3');
      final result = BiliCacheDeleteResult(
        deletedCount: 1,
        failures: const [
          BiliCacheDeleteFailure(
            uri: 'content://tree/c_2',
            code: 'NO_WRITE_PERMISSION',
            message: '只读',
          ),
          BiliCacheDeleteFailure(
            uri: 'content://tree/c_9',
            code: 'PARTIAL',
            message: '只删了一部分',
          ),
        ],
      );
      final remaining = remainingAfterDeleteDirs(
        [a, b, other],
        targets: [
          'content://tree/c_1',
          'content://tree/c_2',
          'content://tree/c_9',
        ],
        result: result,
      );
      expect(remaining.map((e) => e.dirName), ['c_2'],
          reason: 'PARTIAL 的条目文件已经删了一半，留着点进去必然打不开；'
              '写权限失败的文件还在，必须留在列表上');
    });

    test('remainingAfterDeleteDirs：删整组目录 → 组里每一集都摘掉（含老数据）', () {
      final a = entry('c_1', group: 'content://tree/96093419');
      final legacy = entry(
        'c_2',
        group: null,
        entryUri: 'content://tree/96093419%2Fc_2',
      );
      final outside = entry('c_9', group: 'content://tree/111');
      final remaining = remainingAfterDeleteDirs(
        [a, legacy, outside],
        targets: ['content://tree/96093419'],
        result: const BiliCacheDeleteResult(deletedCount: 1),
      );
      expect(remaining.map((e) => e.dirName), ['c_9']);
    });

    test('remainingAfterDeleteDirs：整次调用失败（error）→ 列表原样', () {
      final entries = [entry('c_1')];
      final remaining = remainingAfterDeleteDirs(
        entries,
        targets: ['content://tree/c_1'],
        result: const BiliCacheDeleteResult(error: '删除失败'),
      );
      expect(remaining, same(entries));
    });

    test('applyDeleteDirs：删掉两集后写回 last_scan', () async {
      final store = _RecordingStore();
      final service = BiliCacheService(store: store);
      final remaining = await service.applyDeleteDirs(
        entries: [entry('c_1'), entry('c_2'), entry('c_9', group: 'content://tree/111')],
        result: const BiliCacheDeleteResult(deletedCount: 2, freedBytes: 2048),
        treeUri: 'tree://x',
        dirName: 'amoTV',
        truncated: true,
        dirUris: ['content://tree/c_1', 'content://tree/c_2'],
      );
      expect(remaining.map((e) => e.dirName), ['c_9']);
      expect(store.saveCalls, 1);
      expect(store.savedEntries!.single.dirName, 'c_9');
      expect(store.savedTruncated, isTrue);
    });

    test('applyDeleteDirs：一条都没摘掉 → 不写缓存', () async {
      final store = _RecordingStore();
      final service = BiliCacheService(store: store);
      final entries = [entry('c_1')];
      final remaining = await service.applyDeleteDirs(
        entries: entries,
        result: const BiliCacheDeleteResult(
          failures: [
            BiliCacheDeleteFailure(
              uri: 'content://tree/c_1',
              code: 'NO_WRITE_PERMISSION',
              message: '只读',
            ),
          ],
        ),
        treeUri: 'tree://x',
        dirName: 'amoTV',
        dirUris: ['content://tree/c_1'],
      );
      expect(remaining, same(entries));
      expect(store.saveCalls, 0);
    });
  });
}

/// 记录 `saveLastScan` 参数的替身（验证「删完写回缓存」）。
class _RecordingStore extends BiliCacheStore {
  int saveCalls = 0;
  String? savedTreeUri;
  List<BiliCacheEntry>? savedEntries;
  bool? savedTruncated;

  @override
  Future<void> saveLastScan({
    required String treeUri,
    required String dirName,
    required List<BiliCacheEntry> entries,
    bool truncated = false,
  }) async {
    saveCalls++;
    savedTreeUri = treeUri;
    savedEntries = entries;
    savedTruncated = truncated;
  }
}
