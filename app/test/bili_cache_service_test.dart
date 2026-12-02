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
}
