// 规则源批量下载队列（X 批）单测：
// - 串行顺序（一集一集，嗅探不并发）；
// - 已下载跳过；
// - 单集失败（嗅探失败 / 下载 404）不阻塞后续；
// - 取消：下载中中断当前集并清理临时目录，嗅探中取消也不下载；
// - 进度回调 / 状态快照 / 队列在跑时再次入队返回 busy；
// - selectedIndices 任意勾选（去重、排序、越界丢掉）与区间 [startIndex, endIndex)。
//
// 用假 Dio adapter（不发真实网络）+ 临时目录作 rootDir + 注入假嗅探函数。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/rule_download_service.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';

class _Route {
  final List<int>? bytes;
  final Stream<Uint8List>? stream;
  final String? contentType;
  final String? contentLengthOverride;

  const _Route({
    this.bytes,
    this.stream,
    this.contentType,
    this.contentLengthOverride,
  });
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.routes);

  final Map<String, _Route> routes;
  final List<String> requestedPaths = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestedPaths.add(options.uri.path);
    final route = routes[options.uri.path];
    if (route == null) {
      return ResponseBody.fromString('not found', 404);
    }
    final headers = <String, List<String>>{
      Headers.contentTypeHeader: [route.contentType ?? 'application/octet-stream'],
    };
    if (route.contentLengthOverride != null) {
      headers[Headers.contentLengthHeader] = [route.contentLengthOverride!];
    }
    if (route.stream != null) {
      return ResponseBody(route.stream!, 200, headers: headers);
    }
    final bytes = route.bytes ?? const <int>[];
    if (route.contentLengthOverride == null) {
      headers[Headers.contentLengthHeader] = ['${bytes.length}'];
    }
    return ResponseBody.fromBytes(bytes, 200, headers: headers);
  }

  @override
  void close({bool force = false}) {}
}

Dio _dio(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 5),
  ));
  dio.httpClientAdapter = adapter;
  return dio;
}

VideoRule _rule() => parseVideoRule({
      'id': 'rule_test',
      'name': '测试源',
      'baseUrl': 'http://example.test/',
      'headers': {
        'userAgent': 'MockUA/1.0',
        'referer': 'http://example.test/',
      },
    });

/// 第 [index] 集（0 基）：播放页地址 `/play/<index>`，嗅探后拿到
/// `/media/ep<index>.mp4`。
RuleEpisodeRef _ep(int index) => RuleEpisodeRef(
      name: '第${index + 1}集',
      url: 'http://example.test/play/$index',
    );

/// 假嗅探：记录调用顺序与并发数；可让指定集失败。
class _Sniffer {
  _Sniffer({this.failUrls = const {}});

  final Set<String> failUrls;
  final List<String> urls = [];
  int active = 0;
  int maxActive = 0;

  Future<RuleStream> call(VideoRule rule, String episodeUrl) async {
    urls.add(episodeUrl);
    active++;
    if (active > maxActive) maxActive = active;
    try {
      // 让出一次事件循环：若队列并发嗅探，maxActive 会 > 1（串行则恒为 1）
      await Future<void>.microtask(() {});
      if (failUrls.contains(episodeUrl)) {
        return RuleStream.failure('timeout');
      }
      final index = episodeUrl.split('/').last;
      return RuleStream(
        url: 'http://example.test/media/ep$index.mp4',
        kind: 'progressive',
        headers: const {},
      );
    } finally {
      active--;
    }
  }
}

Future<bool> _exists(String path) => Directory(path).exists();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('rule_queue_test_');
  });

  tearDown(() async {
    try {
      if (await tmp.exists()) await tmp.delete(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结论
    }
  });

  RuleDownloadService service(_FakeAdapter adapter) =>
      RuleDownloadService(dio: _dio(adapter), rootDir: tmp);

  Map<String, _Route> progressiveRoutes(Iterable<int> indexes) => {
        for (final i in indexes)
          '/media/ep$i.mp4': _Route(
            bytes: List<int>.filled(100 * (i + 1), i + 1),
            contentType: 'video/mp4',
          ),
      };

  /// 直接读 prefs 里的 pending 原始串（null = key 不存在）。
  Future<String?> pendingRaw() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(RuleDownloadQueue.pendingStorageKey);
  }

  test('串行下载：按入队顺序一集一集下，嗅探不并发，状态与进度齐全', () async {
    final adapter = _FakeAdapter(progressiveRoutes([0, 1, 2]));
    final sniffer = _Sniffer();
    final queue = RuleDownloadQueue(
      downloads: service(adapter),
      sniff: sniffer.call,
    );
    final snapshots = <RuleDownloadQueueSnapshot>[];
    queue.addListener(snapshots.add);
    final episodes = [_ep(0), _ep(1), _ep(2)];

    final summary = await queue.enqueueBatch(
      rule: _rule(),
      episodes: episodes,
      startIndex: 0,
      endIndex: 3,
      workTitle: '测试番剧',
    );

    expect(summary.busy, isFalse);
    expect(summary.cancelled, isFalse);
    expect(summary.total, 3);
    expect(summary.succeeded, 3);
    expect(summary.skipped, 0);
    expect(summary.failed, 0);
    expect(summary.unfinished, 0);

    // 串行：嗅探顺序 = 入队顺序，且同一时刻只有一个在嗅探
    expect(sniffer.urls, [for (final e in episodes) e.url]);
    expect(sniffer.maxActive, 1);
    expect(adapter.requestedPaths, [
      '/media/ep0.mp4',
      '/media/ep1.mp4',
      '/media/ep2.mp4',
    ]);

    // 索引写入：3 条，episodeIndex 对得上整条线路里的下标
    final all = await service(_FakeAdapter({})).getAll();
    expect(all, hasLength(3));
    expect(all.map((e) => e.episodeIndex).toSet(), {0, 1, 2});
    expect(all.every((e) => e.workTitle == '测试番剧'), isTrue);
    expect(all.every((e) => e.ruleId == 'rule_test'), isTrue);

    // 快照：开跑 → 逐集进度 → 结束
    expect(snapshots.first.isRunning, isTrue);
    expect(snapshots.first.total, 3);
    expect(snapshots.first.doneCount, 0);
    final currentFirst = snapshots.firstWhere(
      (s) => s.isRunning && s.currentPosition == 1 && s.currentName == '第1集',
    );
    expect(currentFirst.currentIndex, 0);
    final progressed = snapshots.firstWhere(
      (s) => s.isRunning && s.currentPosition == 1 && s.receivedBytes > 0,
    );
    expect(progressed.totalBytes, 100);
    expect(progressed.currentFraction, 1.0);
    expect(
      snapshots.any((s) => s.isRunning && s.currentPosition == 2 && s.currentName == '第2集'),
      isTrue,
    );
    expect(
      snapshots.any((s) => s.isRunning && s.currentPosition == 3 && s.currentName == '第3集'),
      isTrue,
    );
    final last = snapshots.last;
    expect(last.isRunning, isFalse);
    expect(last.doneCount, 3);
    expect(last.succeeded, 3);
    expect(last.failed, 0);
    expect(last.currentPosition, 0);
    expect(last.currentIndex, -1);

    // 队列对外状态
    expect(queue.isRunning, isFalse);
    expect(queue.current, isNull);
    expect(queue.doneCount, 3);
    expect(queue.total, 3);
    expect(queue.failed, 0);
    expect(queue.snapshot.isRunning, isFalse);

    // 监听摘掉后不再收到回调
    snapshots.clear();
    queue.removeListener(snapshots.add);
    await queue.enqueueBatch(rule: _rule(), episodes: [_ep(0)]);
    expect(snapshots, isEmpty, reason: '同一集已下载，跳过；且监听已摘掉');
  });

  test('已下载跳过：索引里已有的集不嗅探也不重复下', () async {
    final adapter = _FakeAdapter(progressiveRoutes([0, 1, 2]));
    final downloads = service(adapter);
    // 先把第 2 集下好（模拟上次单集下载 / 上一批已下过）
    final first = await downloads.downloadEpisode(
      rule: _rule(),
      stream: RuleStream(
        url: 'http://example.test/media/ep1.mp4',
        kind: 'progressive',
        headers: const {},
      ),
      title: '测试番剧',
      episodeName: '第2集',
      episodeUrl: _ep(1).url,
      episodeIndex: 1,
    );
    expect(first.ok, isTrue, reason: first.error ?? '');
    adapter.requestedPaths.clear();

    final sniffer = _Sniffer();
    final queue = RuleDownloadQueue(downloads: downloads, sniff: sniffer.call);
    final summary = await queue.enqueueBatch(
      rule: _rule(),
      episodes: [_ep(0), _ep(1), _ep(2)],
      startIndex: 0,
      endIndex: 3,
      workTitle: '测试番剧',
    );

    expect(summary.total, 3);
    expect(summary.skipped, 1);
    expect(summary.succeeded, 2);
    expect(summary.failed, 0);
    expect(sniffer.urls, [_ep(0).url, _ep(2).url], reason: '已下的第 2 集不嗅探');
    expect(adapter.requestedPaths, ['/media/ep0.mp4', '/media/ep2.mp4']);
    expect(await downloads.getAll(), hasLength(3));
  });

  test('单集失败不阻塞后续：嗅探失败与下载 404 各一集，其余照常下完', () async {
    final routes = progressiveRoutes([0, 3]);
    // 第 2 集（index 1）不配路由 → 404；第 3 集（index 2）嗅探失败
    final adapter = _FakeAdapter(routes);
    final sniffer = _Sniffer(failUrls: {_ep(2).url});
    final downloads = service(adapter);
    final queue = RuleDownloadQueue(downloads: downloads, sniff: sniffer.call);
    final snapshots = <RuleDownloadQueueSnapshot>[];
    queue.addListener(snapshots.add);

    final summary = await queue.enqueueBatch(
      rule: _rule(),
      episodes: [_ep(0), _ep(1), _ep(2), _ep(3)],
      startIndex: 0,
      endIndex: 4,
      workTitle: '测试番剧',
    );

    expect(summary.total, 4);
    expect(summary.succeeded, 2);
    expect(summary.failed, 2);
    expect(summary.skipped, 0);
    expect(summary.cancelled, isFalse);
    expect(sniffer.urls, [
      _ep(0).url,
      _ep(1).url,
      _ep(2).url,
      _ep(3).url,
    ], reason: '嗅探失败的集也继续到最后一集');
    expect(snapshots.any((s) => s.isRunning && s.failed == 1), isTrue);
    expect(snapshots.any((s) => s.isRunning && s.failed == 2), isTrue);

    final all = await downloads.getAll();
    expect(all, hasLength(2));
    expect(
      all.map((e) => e.episodeIndex).toSet(),
      {0, 3},
      reason: '只剩成功的那两集（第 1、4 集）',
    );

    // 失败的两集：临时目录与正式目录都不留
    final base = '${tmp.path}/rule_cache/rule_test';
    final key1 = ruleCacheEpisodeKey(_ep(1).url);
    final key2 = ruleCacheEpisodeKey(_ep(2).url);
    expect(await _exists('$base/$key1'), isFalse);
    expect(await _exists('$base/$key1.tmp'), isFalse);
    expect(await _exists('$base/$key2'), isFalse);
    expect(await _exists('$base/$key2.tmp'), isFalse);
    expect(queue.failed, 2);
  });

  test('取消（下载中）：当前集中断并清理临时目录，剩余集不再处理', () async {
    final controller = StreamController<Uint8List>();
    controller.add(Uint8List.fromList(List<int>.filled(100, 1)));
    controller.add(Uint8List.fromList(List<int>.filled(100, 2)));
    controller.close();
    final adapter = _FakeAdapter({
      '/media/ep0.mp4': _Route(
        stream: controller.stream,
        contentType: 'video/mp4',
        contentLengthOverride: '200',
      ),
    });
    final sniffer = _Sniffer();
    final downloads = service(adapter);
    final queue = RuleDownloadQueue(downloads: downloads, sniff: sniffer.call);
    var cancelIssued = false;
    var sawCancelling = false;
    queue.addListener((snapshot) {
      if (snapshot.receivedBytes > 0 && !cancelIssued && snapshot.isRunning) {
        cancelIssued = true;
        queue.cancel();
      }
      if (snapshot.cancelling && snapshot.isRunning) sawCancelling = true;
    });

    final summary = await queue.enqueueBatch(
      rule: _rule(),
      episodes: [_ep(0), _ep(1), _ep(2)],
      startIndex: 0,
      endIndex: 3,
      workTitle: '测试番剧',
    );

    expect(cancelIssued, isTrue);
    expect(sawCancelling, isTrue, reason: '取消后快照里能看到 cancelling');
    expect(summary.cancelled, isTrue);
    expect(summary.total, 3);
    expect(summary.succeeded, 0);
    expect(summary.failed, 0);
    expect(summary.skipped, 0);
    expect(summary.unfinished, 3);
    expect(sniffer.urls, [_ep(0).url], reason: '取消后剩余集连嗅探都不做');
    expect(await downloads.getAll(), isEmpty);

    final key0 = ruleCacheEpisodeKey(_ep(0).url);
    final base = '${tmp.path}/rule_cache/rule_test';
    expect(await _exists('$base/$key0'), isFalse);
    expect(await _exists('$base/$key0.tmp'), isFalse, reason: '临时目录清理干净');
    expect(queue.isRunning, isFalse);
    expect(queue.snapshot.isRunning, isFalse);
  });

  test('取消（嗅探进行中）：当前集不下载，后续也不处理', () async {
    final adapter = _FakeAdapter(progressiveRoutes([0, 1, 2]));
    final gate = Completer<RuleStream>();
    final sniffed = <String>[];
    Future<RuleStream> sniff(VideoRule rule, String episodeUrl) {
      sniffed.add(episodeUrl);
      return gate.future;
    }

    final downloads = service(adapter);
    final queue = RuleDownloadQueue(downloads: downloads, sniff: sniff);
    final future = queue.enqueueBatch(
      rule: _rule(),
      episodes: [_ep(0), _ep(1), _ep(2)],
      startIndex: 0,
      endIndex: 3,
      workTitle: '测试番剧',
    );
    // 等队列走完读索引 → 进入第一集嗅探
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(queue.isRunning, isTrue);
    expect(queue.current?.url, _ep(0).url);
    expect(sniffed, [_ep(0).url]);

    queue.cancel();
    expect(queue.snapshot.cancelling, isTrue);

    gate.complete(RuleStream(
      url: 'http://example.test/media/ep0.mp4',
      kind: 'progressive',
      headers: const {},
    ));
    final summary = await future;

    expect(summary.cancelled, isTrue);
    expect(summary.succeeded, 0);
    expect(summary.failed, 0);
    expect(summary.unfinished, 3);
    expect(sniffed, [_ep(0).url]);
    expect(adapter.requestedPaths, isEmpty, reason: '嗅探回来发现已取消 → 不下载');
    expect(await downloads.getAll(), isEmpty);
  });

  test('队列在跑时再次入队：返回 busy，不打断当前这批', () async {
    final adapter = _FakeAdapter(progressiveRoutes([0, 1, 2]));
    final sniffer = _Sniffer();
    final queue = RuleDownloadQueue(
      downloads: service(adapter),
      sniff: sniffer.call,
    );
    final episodes = [_ep(0), _ep(1), _ep(2)];

    final first = queue.enqueueBatch(
      rule: _rule(),
      episodes: episodes,
      startIndex: 0,
      endIndex: 2,
      workTitle: '第一批',
    );
    final second = await queue.enqueueBatch(
      rule: _rule(),
      episodes: episodes,
      startIndex: 2,
      endIndex: 3,
      workTitle: '第二批',
    );
    expect(second.busy, isTrue);
    expect(second.total, 0);

    final firstSummary = await first;
    expect(firstSummary.busy, isFalse);
    expect(firstSummary.total, 2);
    expect(firstSummary.succeeded, 2);
    expect(sniffer.urls, [_ep(0).url, _ep(1).url], reason: '第二批没排进去');
    expect(await service(_FakeAdapter({})).getAll(), hasLength(2));
  });

  test('selectedIndices 任意勾选（去重 / 排序 / 越界丢掉）；区间 startIndex..endIndex',
      () async {
    final adapter = _FakeAdapter(progressiveRoutes([0, 1, 2, 3, 4]));
    final sniffer = _Sniffer();
    final downloads = service(adapter);
    final queue = RuleDownloadQueue(downloads: downloads, sniff: sniffer.call);
    final episodes = [for (var i = 0; i < 5; i++) _ep(i)];

    final selected = await queue.enqueueBatch(
      rule: _rule(),
      episodes: episodes,
      startIndex: 0,
      endIndex: 0, // 给了 selectedIndices 就忽略区间
      selectedIndices: [3, 0, 3, 9, -1],
      workTitle: '测试番剧',
    );
    expect(selected.total, 2);
    expect(selected.succeeded, 2);
    expect(sniffer.urls, [_ep(0).url, _ep(3).url], reason: '去重、排序、越界丢掉');
    final all = await downloads.getAll();
    expect(all.map((e) => e.episodeIndex).toSet(), {0, 3});

    // 区间 [1, 3) → 第 2、3 集（第 1 集已下但不在区间里）
    sniffer.urls.clear();
    final range = await queue.enqueueBatch(
      rule: _rule(),
      episodes: episodes,
      startIndex: 1,
      endIndex: 3,
      workTitle: '测试番剧',
    );
    expect(range.total, 2);
    expect(range.succeeded, 2);
    expect(sniffer.urls, [_ep(1).url, _ep(2).url]);

    // 空区间：什么都不做
    final empty = await queue.enqueueBatch(
      rule: _rule(),
      episodes: episodes,
      startIndex: 3,
      endIndex: 3,
    );
    expect(empty.total, 0);
    expect(queue.isRunning, isFalse);
  });

  // ==================== Y 批：持久化 + 恢复 + 失败重试 ====================

  group('队列持久化 + 失败重试（Y 批）', () {
    test('每集完成后写 pending（remaining 递减 / doneCount 递增），全部完成删 key',
        () async {
      final adapter = _FakeAdapter(progressiveRoutes([0, 1, 2]));
      final sniffer = _Sniffer();
      final observed = <String?>[];
      Future<RuleStream> sniff(VideoRule rule, String episodeUrl) async {
        // 下一集开嗅前，上一集应该已经把 pending 写好了（每集完成写一次）
        observed.add(await pendingRaw());
        return sniffer.call(rule, episodeUrl);
      }

      final queue = RuleDownloadQueue(downloads: service(adapter), sniff: sniff);
      final summary = await queue.enqueueBatch(
        rule: _rule(),
        episodes: [_ep(0), _ep(1), _ep(2)],
        startIndex: 0,
        endIndex: 3,
        workTitle: '测试番剧',
      );
      expect(summary.succeeded, 3);
      expect(observed, hasLength(3));

      // 第 1 集开嗅前：开跑就落了 pending（remaining = [0,1,2]，done 0）
      var pending = parseRuleDownloadPending(observed[0]!);
      expect(pending, isNotNull);
      expect(pending!.ruleId, 'rule_test');
      expect(pending.ruleName, '测试源');
      expect(pending.workTitle, '测试番剧');
      expect(pending.episodes.map((e) => e.url).toList(),
          [_ep(0).url, _ep(1).url, _ep(2).url]);
      expect(pending.remaining, [0, 1, 2]);
      expect(pending.doneCount, 0);
      expect(pending.failed, isEmpty);

      // 第 2 集开嗅前：第 1 集完成 → remaining = [1,2]，done 1
      pending = parseRuleDownloadPending(observed[1]!);
      expect(pending!.remaining, [1, 2]);
      expect(pending.doneCount, 1);

      // 第 3 集开嗅前：remaining = [2]，done 2
      pending = parseRuleDownloadPending(observed[2]!);
      expect(pending!.remaining, [2]);
      expect(pending.doneCount, 2);

      // 落盘的 JSON 字段齐全
      final raw = jsonDecode(observed[2]!) as Map<String, dynamic>;
      expect(
        raw.keys,
        containsAll([
          'ruleId',
          'ruleName',
          'workTitle',
          'episodes',
          'remaining',
          'doneCount',
          'failed',
          'updatedAt',
        ]),
      );

      // 全部完成 → 删 key
      expect(await pendingRaw(), isNull);
    });

    test('失败集记录（url/name/message）；retryFailed 只重跑失败集', () async {
      final routes = progressiveRoutes([0, 3]);
      final adapter = _FakeAdapter(routes);
      final failUrls = {_ep(2).url};
      final sniffer = _Sniffer(failUrls: failUrls);
      final downloads = service(adapter);
      RuleDownloadPending? duringRun;
      Future<RuleStream> sniff(VideoRule rule, String episodeUrl) async {
        final pending = parseRuleDownloadPending(await pendingRaw());
        if (pending != null) duringRun = pending;
        return sniffer.call(rule, episodeUrl);
      }

      final queue = RuleDownloadQueue(downloads: downloads, sniff: sniff);
      final summary = await queue.enqueueBatch(
        rule: _rule(),
        episodes: [_ep(0), _ep(1), _ep(2), _ep(3)],
        startIndex: 0,
        endIndex: 4,
        workTitle: '测试番剧',
      );
      expect(summary.failed, 2);
      expect(summary.succeeded, 2);

      // 第 4 集开嗅前：前 3 集都处理完 → remaining [3]，done 3，失败两条
      final pending = duringRun!;
      expect(pending.remaining, [3]);
      expect(pending.doneCount, 3);
      expect(pending.failed.map((f) => f.name).toList(), ['第2集', '第3集']);
      expect(pending.failed.map((f) => f.episodeUrl).toList(),
          [_ep(1).url, _ep(2).url]);
      expect(pending.failed[0].message, contains('404'));
      expect(pending.failed[1].message, contains('嗅探失败'));

      // 队列正常结束（含失败）也删 key
      expect(await pendingRaw(), isNull);

      // retryFailed：补上第 2 集路由 + 嗅探恢复后，只重跑失败的两集
      routes['/media/ep1.mp4'] = _Route(
        bytes: List<int>.filled(120, 2),
        contentType: 'video/mp4',
      );
      routes['/media/ep2.mp4'] = _Route(
        bytes: List<int>.filled(130, 3),
        contentType: 'video/mp4',
      );
      failUrls.clear();
      sniffer.urls.clear();
      adapter.requestedPaths.clear();
      final retry = await queue.retryFailed();
      expect(retry.total, 2);
      expect(retry.succeeded, 2);
      expect(retry.failed, 0);
      expect(sniffer.urls, [_ep(1).url, _ep(2).url]);
      expect(adapter.requestedPaths, ['/media/ep1.mp4', '/media/ep2.mp4']);

      // 重试成功后没有失败集 → 再调是空操作
      final again = await queue.retryFailed();
      expect(again.total, 0);
      expect(again.busy, isFalse);
    });

    test('恢复：loadPending 只读不跑；resumePending 重跑未完成 + 失败的；ruleId 不匹配忽略',
        () async {
      final raw = jsonEncode({
        'ruleId': 'rule_test',
        'ruleName': '测试源',
        'workTitle': '测试番剧',
        'episodes': [
          {'name': '第1集', 'url': _ep(0).url},
          {'name': '第2集', 'url': _ep(1).url},
          {'name': '第3集', 'url': _ep(2).url},
        ],
        'remaining': [2],
        'doneCount': 2,
        'failed': [
          {
            'episodeUrl': _ep(1).url,
            'name': '第2集',
            'message': '服务器返回 HTTP 404',
          },
        ],
        'updatedAt': '2026-12-17T10:00:00.000',
      });
      SharedPreferences.setMockInitialValues({
        RuleDownloadQueue.pendingStorageKey: raw,
      });
      final adapter = _FakeAdapter(progressiveRoutes([1, 2]));
      final sniffer = _Sniffer();
      final queue =
          RuleDownloadQueue(downloads: service(adapter), sniff: sniffer.call);

      // 读 pending 不会自动开跑（页面也只在用户点「继续下载」时才调 resumePending）
      final pending = await queue.loadPending('rule_test');
      expect(pending, isNotNull);
      expect(pending!.remainingCount, 1);
      expect(pending.failedCount, 1);
      expect(pending.resumeIndices, [1, 2], reason: '没跑到的 [2] + 失败的 [1]');
      expect(sniffer.urls, isEmpty);
      expect(queue.isRunning, isFalse);
      expect(await queue.loadPending('rule_other'), isNull, reason: 'ruleId 不匹配');

      final summary = await queue.resumePending(_rule());
      expect(summary.total, 2);
      expect(summary.succeeded, 2);
      expect(summary.failed, 0);
      expect(sniffer.urls, [_ep(1).url, _ep(2).url]);
      expect(await pendingRaw(), isNull, reason: '恢复跑完删 key');
    });

    test('损坏的 pending 数据不崩：解析返回 null，队列照常可用', () async {
      expect(parseRuleDownloadPending(null), isNull);
      expect(parseRuleDownloadPending(''), isNull);
      expect(parseRuleDownloadPending('   '), isNull);
      expect(parseRuleDownloadPending('{broken'), isNull);
      expect(parseRuleDownloadPending('[]'), isNull);
      expect(parseRuleDownloadPending('"text"'), isNull);
      expect(parseRuleDownloadPending('123'), isNull);
      expect(
        parseRuleDownloadPending(jsonEncode({
          'ruleId': 123,
          'episodes': 'not-a-list',
          'remaining': {'a': 1},
          'failed': 'x',
          'doneCount': 'many',
          'updatedAt': 42,
        })),
        isNull,
        reason: '类型全错也不能抛',
      );
      // remaining 越界 / 重复会被过滤；剩不下任何集且无失败 → 无效
      expect(
        parseRuleDownloadPending(jsonEncode({
          'ruleId': 'rule_test',
          'episodes': [
            {'name': '第1集', 'url': 'http://example.test/play/0'},
          ],
          'remaining': [9, -1, 0, 0],
          'failed': [],
        }))?.remaining,
        [0],
      );
      expect(
        parseRuleDownloadPending(jsonEncode({
          'ruleId': 'rule_test',
          'episodes': [
            {'name': '第1集', 'url': 'http://example.test/play/0'},
          ],
          'remaining': [],
          'failed': [],
        })),
        isNull,
      );

      SharedPreferences.setMockInitialValues({
        RuleDownloadQueue.pendingStorageKey: '{broken',
      });
      final queue = RuleDownloadQueue(
        downloads: service(_FakeAdapter({})),
        sniff: _Sniffer().call,
      );
      expect(await queue.loadPending('rule_test'), isNull);
      final summary = await queue.resumePending(_rule());
      expect(summary.total, 0);
      expect(queue.isRunning, isFalse);
      await queue.clearPending();
      expect(await pendingRaw(), isNull);
    });
  });
}
