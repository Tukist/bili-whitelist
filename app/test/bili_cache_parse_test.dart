// `parseBiliEntry` 的纯函数单测（v2.80.0 本地缓存视频）。
//
// 夹具是**真实**的 `entry.json`（2026-12 用户手机里 `96093419.zip` 解出来的
// 两条：P1 = c_164041745、P2 = c_299371290，同一个 bvid 的两个分 P）。真实数据
// 比手搓的理想形态更能钉住「字段名就对不上」这类错——例如时长字段叫
// `total_time_milli`（不是 duration）、清晰度文案在 `quality_pithy_description`
// （不是 video_quality 那个数字）。
//
// 覆盖：正常解析 / title 与 cid 的各级回退 / 脏 JSON / 缺 videoUri /
// page 1 基 → 0 基 / 目录名回退 cid / 序列化往返（prefs 缓存用）。
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/services/bili_cache_service.dart';

/// 真实夹具（P1）：来自用户手机里的 `96093419/c_164041745/entry.json`。
const String _kEntryP1 = '{"media_type":2,"has_dash_audio":true,"is_completed":true,'
    '"total_bytes":6244843,"downloaded_bytes":6244843,'
    '"title":"【F大】Morena  - Fan animation ( with Witch Bunny )",'
    '"type_tag":"80",'
    '"cover":"http:\\/\\/i2.hdslb.com\\/bfs\\/archive\\/cb5e8121081668ca84fc4ef1cc3ee0f696c721be.jpg",'
    '"video_quality":80,"prefered_video_quality":80,"guessed_total_bytes":0,'
    '"total_time_milli":83124,"danmaku_count":600,'
    '"time_update_stamp":1751201650868,"time_create_stamp":1751201639344,'
    '"can_play_in_advance":true,"interrupt_transform_temp_file":false,'
    '"quality_pithy_description":"1080P","quality_superscript":"",'
    '"variable_resolution_ratio":false,"cache_version_code":8510500,'
    '"preferred_audio_quality":0,"audio_quality":0,"avid":96093419,"spid":0,'
    '"seasion_id":0,"bvid":"BV1cE411V7G1","owner_id":400223210,'
    '"owner_name":"女装王者","is_charge_video":false,"verification_code":0,'
    '"page_data":{"cid":164041745,"page":1,"from":"vupload",'
    '"part":"Morena  (Mariana Nolasco part. Vitor Kley ) - Fan animation ( with Witch Bunny )",'
    '"link":"","rich_vid":"","has_alias":false,"tid":27,"width":1920,'
    '"height":1080,"rotate":0,"download_title":"视频已缓存完成",'
    '"download_subtitle":"【F大】Morena  - Fan animation ( with Witch Bunny )"}}';

/// 真实夹具（P2）：同一个视频的第二集（cid / part / page 都不同）。
const String _kEntryP2 = '{"title":"【F大】Morena  - Fan animation ( with Witch Bunny )",'
    '"cover":"http:\\/\\/i2.hdslb.com\\/bfs\\/archive\\/cb5e8121081668ca84fc4ef1cc3ee0f696c721be.jpg",'
    '"total_time_milli":169133,"quality_pithy_description":"1080P",'
    '"avid":96093419,"bvid":"BV1cE411V7G1","owner_name":"女装王者",'
    '"page_data":{"cid":299371290,"page":2,"from":"vupload",'
    '"part":"原版｜中字 Morena  (Mariana Nolasco part. Vitor Kley )"}}';

void main() {
  group('正常 entry（真实夹具）', () {
    test('P1：所有字段都解析正确', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/96093419/c_164041745/80/video.m4s',
        audioUri: 'content://x/96093419/c_164041745/80/audio.m4s',
        danmakuUri: 'content://x/96093419/c_164041745/danmaku.xml',
        dirName: 'c_164041745',
      );
      expect(e, isNotNull);
      expect(e!.title, '【F大】Morena  - Fan animation ( with Witch Bunny )');
      expect(e.upName, '女装王者');
      expect(e.bvid, 'BV1cE411V7G1');
      expect(e.avid, 96093419);
      expect(e.cid, 164041745);
      expect(e.part, startsWith('Morena  (Mariana Nolasco part. Vitor Kley )'));
      expect(e.durationMs, 83124);
      expect(e.pageIndex, 0, reason: 'page=1 → 下标 0');
      expect(e.quality, '1080P');
      expect(e.dirName, 'c_164041745');
      expect(e.videoUri, endsWith('video.m4s'));
      expect(e.audioUri, endsWith('audio.m4s'));
      expect(e.danmakuUri, endsWith('danmaku.xml'));
    });

    test('P2：page=2 → 下标 1，cid 是第二集的', () {
      final e = parseBiliEntry(
        _kEntryP2,
        videoUri: 'content://x/96093419/c_299371290/80/video.m4s',
        dirName: 'c_299371290',
      );
      expect(e!.pageIndex, 1);
      expect(e.cid, 299371290);
      expect(e.part, startsWith('原版｜中字'));
    });

    test('时长换算：83124ms → 84 秒（向上取整），metaLine 拼齐三段', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/video.m4s',
        dirName: 'c_164041745',
      );
      expect(e!.durationSec, 84);
      // 84 秒 = 1:24
      expect(e.metaLine, '女装王者 · 1:24 · 1080P');
    });
  });

  group('字段缺失回退', () {
    test('title 缺 → 用 page_data.part', () {
      final e = parseBiliEntry(
        '{"page_data":{"cid":1,"part":"第一集","page":1}}',
        videoUri: 'content://x/video.m4s',
        dirName: 'c_1',
      );
      expect(e!.title, '第一集');
      expect(e.part, '第一集');
    });

    test('title 与 part 都缺 → 用目录名', () {
      final e = parseBiliEntry(
        '{"page_data":{"cid":1}}',
        videoUri: 'content://x/video.m4s',
        dirName: 'c_1',
      );
      expect(e!.title, 'c_1');
    });

    test('page_data 整个缺失 → cid 从 c_<cid> 目录名兜底，pageIndex 0', () {
      final e = parseBiliEntry(
        '{"title":"老缓存"}',
        videoUri: 'content://x/video.m4s',
        dirName: 'c_164041745',
      );
      expect(e!.cid, 164041745);
      expect(e.pageIndex, 0);
      expect(e.upName, '');
      expect(e.cover, '');
      expect(e.bvid, '');
      expect(e.durationMs, 0);
      // 没有时长 → metaLine 不出现时长段；UP/清晰度都空 → 整行为空
      expect(e.metaLine, '');
    });

    test('目录名不是 c_数字 → cid 0（不硬编随机数）', () {
      final e = parseBiliEntry(
        '{"title":"x"}',
        videoUri: 'content://x/video.m4s',
        dirName: 'weird-dir',
      );
      expect(e!.cid, 0);
    });

    test('page 缺失 / 为 0 / 为负数 → 下标 0（不出现 -1）', () {
      for (final page in ['"page":0', '"page":-3', '"x":1']) {
        final e = parseBiliEntry(
          '{"page_data":{"cid":9,$page}}',
          videoUri: 'content://x/video.m4s',
          dirName: 'c_9',
        );
        expect(e!.pageIndex, 0, reason: 'page_data 里是 $page');
      }
    });

    test('audioUri / danmakuUri 传空串 → 归一成 null', () {
      final e = parseBiliEntry(
        '{"title":"x"}',
        videoUri: 'content://x/video.m4s',
        audioUri: '',
        danmakuUri: '',
        dirName: 'c_1',
      );
      expect(e!.audioUri, isNull);
      expect(e.danmakuUri, isNull);
    });

    test('cid 缺但 page_data.cid 存在 → 仍以 page_data 为准', () {
      final e = parseBiliEntry(
        '{"page_data":{"cid":777,"part":"p","page":1}}',
        videoUri: 'content://x/video.m4s',
        dirName: 'c_999',
      );
      expect(e!.cid, 777);
    });
  });

  group('坏数据', () {
    test('脏 JSON → null', () {
      expect(
        parseBiliEntry(
          '{"title":',
          videoUri: 'content://x/video.m4s',
          dirName: 'c_1',
        ),
        isNull,
      );
    });

    test('顶层不是对象（数组 / 字符串 / null）→ null', () {
      for (final raw in ['[]', '"str"', 'null', '123']) {
        expect(
          parseBiliEntry(raw, videoUri: 'content://x/video.m4s', dirName: 'c_1'),
          isNull,
          reason: 'raw=$raw',
        );
      }
    });

    test('videoUri 为空 → null（没有视频轨这条没法播）', () {
      expect(
        parseBiliEntry(_kEntryP1, videoUri: '', dirName: 'c_164041745'),
        isNull,
      );
      expect(
        parseBiliEntry(_kEntryP1, videoUri: '   ', dirName: 'c_164041745'),
        isNull,
      );
    });

    test('空字符串 entry → null', () {
      expect(parseBiliEntry('', videoUri: 'content://x/v.m4s', dirName: 'c_1'),
          isNull);
    });
  });

  group('序列化往返（prefs 里的 last_scan）', () {
    test('toJson → fromJson 保留全部字段（含 null）', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/video.m4s',
        audioUri: 'content://x/audio.m4s',
        dirName: 'c_164041745',
      )!;
      final back = BiliCacheEntry.fromJson(e.toJson());
      expect(back, isNotNull);
      expect(back!.title, e.title);
      expect(back.upName, e.upName);
      expect(back.cover, e.cover);
      expect(back.bvid, e.bvid);
      expect(back.avid, e.avid);
      expect(back.cid, e.cid);
      expect(back.part, e.part);
      expect(back.durationMs, e.durationMs);
      expect(back.pageIndex, e.pageIndex);
      expect(back.quality, e.quality);
      expect(back.videoUri, e.videoUri);
      expect(back.audioUri, e.audioUri);
      expect(back.danmakuUri, isNull);
      expect(back.dirName, e.dirName);
    });

    test('fromJson 缺 videoUri / 类型不对 → null（不让坏数据进列表）', () {
      expect(BiliCacheEntry.fromJson({'title': 'x'}), isNull);
      expect(BiliCacheEntry.fromJson({'videoUri': ''}), isNull);
      expect(BiliCacheEntry.fromJson('not a map'), isNull);
      expect(BiliCacheEntry.fromJson(null), isNull);
    });
  });

  group('删除入口字段（v2.81.0）', () {
    const entryDir =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F96093419%2Fc_164041745';
    const groupDir =
        'content://com.android.externalstorage.documents/tree/primary%3ADownload%2FamoTV/document/primary%3ADownload%2FamoTV%2F96093419';

    test('两个目录 URI 都解析出来 → canDelete / canDeleteGroup 为真', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/96093419/c_164041745/80/video.m4s',
        dirName: 'c_164041745',
        entryDirUri: entryDir,
        groupDirUri: groupDir,
      );
      expect(e, isNotNull);
      expect(e!.entryDirUri, entryDir);
      expect(e.groupDirUri, groupDir);
      expect(e.canDelete, isTrue);
      expect(e.canDeleteGroup, isTrue);
    });

    test('缺这两个字段（老 last_scan / 手搓数据）→ 条目照常可用，只是不能删', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/video.m4s',
        dirName: 'c_164041745',
      );
      expect(e, isNotNull);
      // 播放依赖的字段一个没少
      expect(e!.videoUri, 'content://x/video.m4s');
      expect(e.cid, 164041745);
      expect(e.entryDirUri, isNull);
      expect(e.groupDirUri, isNull);
      expect(e.canDelete, isFalse);
      expect(e.canDeleteGroup, isFalse);
    });

    test('空串归一成 null（不把 "" 当成可删入口）', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/video.m4s',
        dirName: 'c_164041745',
        entryDirUri: '',
      );
      expect(e!.entryDirUri, isNull);
      expect(e.canDelete, isFalse);
      expect(e.canDeleteGroup, isFalse);
    });

    test('序列化往返保留两个目录 URI（重启后删除入口还在）', () {
      final e = parseBiliEntry(
        _kEntryP1,
        videoUri: 'content://x/video.m4s',
        dirName: 'c_164041745',
        entryDirUri: entryDir,
        groupDirUri: groupDir,
      )!;
      final back = BiliCacheEntry.fromJson(e.toJson());
      expect(back, isNotNull);
      expect(back!.entryDirUri, entryDir);
      expect(back.groupDirUri, groupDir);
      expect(back.canDelete, isTrue);
    });

    test('fromJson 缺字段 → null（老缓存兼容，不崩）', () {
      final back = BiliCacheEntry.fromJson({
        'title': 't',
        'videoUri': 'content://x/v.m4s',
        'dirName': 'c_1',
      });
      expect(back, isNotNull);
      expect(back!.entryDirUri, isNull);
      expect(back.groupDirUri, isNull);
    });
  });
}
