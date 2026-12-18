// 视频详情 / 选集页（N2）：线路 chips / 切线路 / 规则失效与网络错误分开 /
// 点集嗅探失败给可读提示 / 360dp 不溢出。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/external_stream.dart';
import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/pages/rule_detail_page.dart';
import 'package:bili_whitelist_app/services/rule_download_service.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';
import 'package:bili_whitelist_app/services/video_rule_service.dart';

VideoRule _rule({String episodes = 'css:a', String roads = 'css:.road'}) =>
    parseVideoRule({
      'name': '测试源',
      'baseUrl': 'http://127.0.0.1:8080/',
      'search': {'url': '/search?q=@keyword', 'list': 'css:.item'},
      'chapters': {'roads': roads, 'episodes': episodes},
      'play': {'timeoutMs': 3000},
    });

const String _kDetailHtml = '''
<html><body><h1>测试番剧</h1>
  <div class="road"><a href="/play/1">第1集</a><a href="/play/2">第2集</a></div>
  <div class="road">
    <a href="/play/1?line=2">线路二 第1集</a>
    <a href="/play/1?line=2">线路二 第1集（重复）</a>
    <a href="/play/2?line=2">线路二 第2集</a>
    <a href="/play/3?line=2">线路二 第3集</a>
  </div>
</body></html>
''';

const String _kEmptyHtml = '<html><body><div class="nothing"></div></body></html>';

RulePageFetcher _fetcher({String html = _kDetailHtml, bool fail = false}) {
  return (uri, headers) async {
    if (fail) throw const RuleFetchException('连不上站点（域名解析或网络不可用）');
    return RulePage(url: uri.toString(), body: html);
  };
}

/// 嗅探通道：默认 NOT_FOUND（点集时给可读提示，不真起播放器）。
void _mockSniff({String code = 'NOT_FOUND'}) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('bili_whitelist/rule_stream'),
    (call) async => throw PlatformException(code: code),
  );
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('bili_whitelist/rule_stream'), null));
}

Future<void> _pump(
  WidgetTester tester, {
  required VideoRuleService service,
  VideoRule? rule,
  bool narrow = false,
  RuleDownloadQueue? downloadQueue,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(narrow ? 360 : 411, narrow ? 640 : 914);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: RuleDetailPage(
      rule: rule ?? _rule(),
      url: '/detail',
      seedTitle: '测试番剧',
      service: service,
      downloadQueue: downloadQueue,
    ),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// 假下载队列（X 批）：记录入队的参数与 cancel 调用，可手动推状态快照。
class _FakeQueue extends RuleDownloadQueue {
  _FakeQueue()
      : super(sniff: (rule, url) async => RuleStream.failure('timeout'));

  final List<void Function(RuleDownloadQueueSnapshot)> listeners = [];
  bool running = false;
  int cancelCalls = 0;

  /// Y 批：retryFailed 调用计数钩子。
  void Function()? onRetryFailed;

  /// 每次 enqueueBatch 的入参。
  final List<
      ({
        VideoRule rule,
        List<RuleEpisodeRef> episodes,
        int startIndex,
        int? endIndex,
        List<int>? selectedIndices,
        String? workTitle,
      })> batches = [];

  @override
  bool get isRunning => running;

  @override
  void addListener(void Function(RuleDownloadQueueSnapshot) listener) {
    if (!listeners.contains(listener)) listeners.add(listener);
  }

  @override
  void removeListener(void Function(RuleDownloadQueueSnapshot) listener) {
    listeners.remove(listener);
  }

  @override
  void cancel() {
    cancelCalls++;
  }

  @override
  Future<RuleDownloadQueueSummary> retryFailed() async {
    onRetryFailed?.call();
    return const RuleDownloadQueueSummary(total: 1, succeeded: 1);
  }

  @override
  Future<RuleDownloadQueueSummary> enqueueBatch({
    required VideoRule rule,
    required List<RuleEpisodeRef> episodes,
    int startIndex = 0,
    int? endIndex,
    List<int>? selectedIndices,
    String? workTitle,
  }) async {
    batches.add((
      rule: rule,
      episodes: episodes,
      startIndex: startIndex,
      endIndex: endIndex,
      selectedIndices: selectedIndices,
      workTitle: workTitle,
    ));
    final count = selectedIndices?.length ?? episodes.length;
    return RuleDownloadQueueSummary(total: count, succeeded: count);
  }

  /// 模拟队列广播一条状态快照。
  void push(RuleDownloadQueueSnapshot snapshot) {
    running = snapshot.isRunning;
    for (final listener in List.of(listeners)) {
      listener(snapshot);
    }
  }
}

/// 嗅探通道：计数 + 抛出 `NOT_FOUND`（不真起播放器）；返回计数器（单元素 list）。
List<int> _mockSniffCount() {
  final calls = <int>[0];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('bili_whitelist/rule_stream'),
    (call) async {
      calls[0]++;
      throw PlatformException(code: 'NOT_FOUND');
    },
  );
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(
          const MethodChannel('bili_whitelist/rule_stream'), null));
  return calls;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('线路 chips + 集列表；切线路后集跟着换（360dp 不溢出）', (tester) async {
    final service = VideoRuleService(fetcher: _fetcher());
    await _pump(tester, service: service, narrow: true);

    expect(find.text('测试番剧'), findsWidgets);
    expect(find.text('线路 1 (2 集)'), findsOneWidget);
    expect(find.text('线路 2 (3 集)'), findsOneWidget);
    expect(find.text('共 2 条线路 · 5 集'), findsOneWidget);
    // 默认线路 1
    expect(find.text('第1集'), findsOneWidget);
    expect(find.text('第2集'), findsOneWidget);

    await tester.tap(find.text('线路 2 (3 集)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('线路二 第1集'), findsOneWidget);
    expect(find.text('线路二 第3集'), findsOneWidget);
    expect(find.text('第2集'), findsNothing);
    expect(tester.takeException(), isNull, reason: '360dp 不溢出');
  });

  testWidgets('规则失效：说「规则可能已失效」而不是网络错误', (tester) async {
    final service = VideoRuleService(fetcher: _fetcher(html: _kEmptyHtml));
    await _pump(tester, service: service);

    expect(find.textContaining('规则可能已失效'), findsWidgets);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('抓取失败：说明不是规则问题（给重试）', (tester) async {
    final service = VideoRuleService(fetcher: _fetcher(fail: true));
    await _pump(tester, service: service);

    expect(find.textContaining('打开详情页失败'), findsOneWidget);
    expect(find.textContaining('规则取不到目录'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('点某一集：嗅探失败给可读提示（不跳页、不崩）', (tester) async {
    _mockSniff(code: 'NOT_FOUND');
    final service = VideoRuleService(
      fetcher: _fetcher(),
      resolver: RuleStreamResolver(
        channel: const MethodChannel('bili_whitelist/rule_stream'),
      ),
    );
    await _pump(tester, service: service);

    await tester.tap(find.byKey(const ValueKey('rule-episode-0')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('取不到可播放的流'), findsOneWidget);
    expect(find.textContaining('规则可能已失效'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  group('失败分类文案', () {
    test('四类各一句，空 / 未知落到网络错误', () {
      expect(ruleStreamFailureText('timeout'), contains('超时'));
      expect(ruleStreamFailureText('cancelled'), contains('取消'));
      expect(ruleStreamFailureText('notFound'), contains('规则可能已失效'));
      expect(ruleStreamFailureText('network'), contains('网络错误'));
      expect(ruleStreamFailureText(null), contains('网络错误'));
    });
  });

  // ==================== X 批：批量下载 ====================

  group('批量下载（X 批）', () {
    testWidgets('长按进选择模式 → 勾选多集 → 底部条入队；选择模式下点集不播放',
        (tester) async {
      final calls = _mockSniffCount();
      final queue = _FakeQueue();
      final service = VideoRuleService(
        fetcher: _fetcher(),
        resolver: RuleStreamResolver(
          channel: const MethodChannel('bili_whitelist/rule_stream'),
        ),
      );
      await _pump(tester, service: service, downloadQueue: queue, narrow: true);

      // 长按第 1 集 → 进入选择模式并选中它
      await tester.longPress(find.byKey(const ValueKey('rule-episode-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('rule-select-bar')), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-episode-checkbox-0')), findsOneWidget);
      expect(find.text('已选 1 集'), findsOneWidget);
      expect(find.text('下载选中的 1 集'), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-select-exit')), findsOneWidget);

      // 选择模式下点第 2 集 = 勾选（不播放、不嗅探）
      await tester.tap(find.byKey(const ValueKey('rule-episode-1')));
      await tester.pump();
      expect(find.text('已选 2 集'), findsOneWidget);
      expect(find.text('下载选中的 2 集'), findsOneWidget);
      expect(calls[0], 0, reason: '选择模式下点集不播放');
      expect(queue.batches, isEmpty);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');

      // 底部条确认 → 入队（选中第 1、2 集）
      await tester.tap(find.byKey(const ValueKey('rule-batch-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(queue.batches, hasLength(1));
      final batch = queue.batches.single;
      expect(batch.rule.id, _rule().id);
      expect(batch.episodes.map((e) => e.url).toList(), [
        'http://127.0.0.1:8080/play/1',
        'http://127.0.0.1:8080/play/2',
      ]);
      expect(batch.startIndex, 0);
      expect(batch.endIndex, 2);
      expect(batch.selectedIndices, [0, 1]);
      expect(batch.workTitle, '测试番剧');
      // 入队后退出选择模式
      expect(find.byKey(const ValueKey('rule-select-bar')), findsNothing);
      expect(calls[0], 0);
    });

    testWidgets('右上角「批量下载」进入；全选 / 取消全选；退出后点集恢复播放',
        (tester) async {
      final calls = _mockSniffCount();
      final queue = _FakeQueue();
      final service = VideoRuleService(
        fetcher: _fetcher(),
        resolver: RuleStreamResolver(
          channel: const MethodChannel('bili_whitelist/rule_stream'),
        ),
      );
      await _pump(tester, service: service, downloadQueue: queue);

      await tester.tap(find.byKey(const ValueKey('rule-batch-download')));
      await tester.pump();
      expect(find.byKey(const ValueKey('rule-select-bar')), findsOneWidget);
      expect(find.text('已选 0 集'), findsOneWidget);
      final confirm = tester.widget<FilledButton>(
        find.byKey(const ValueKey('rule-batch-confirm')),
      );
      expect(confirm.onPressed, isNull, reason: '没勾任何集时不能入队');

      await tester.tap(find.byKey(const ValueKey('rule-select-all')));
      await tester.pump();
      expect(find.text('已选 2 集'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('rule-select-all')));
      await tester.pump();
      expect(find.text('已选 0 集'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);

      // 退出选择模式
      await tester.tap(find.byKey(const ValueKey('rule-select-exit')));
      await tester.pump();
      expect(find.byKey(const ValueKey('rule-select-bar')), findsNothing);

      // 退出后点集恢复播放（走嗅探 → 这里是假通道的 NOT_FOUND）
      await tester.tap(find.byKey(const ValueKey('rule-episode-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls[0], 1);
      expect(find.textContaining('取不到可播放的流'), findsOneWidget);
    });

    testWidgets('队列进度条：显示当前集与 x/N，取消调 queue.cancel；销毁后不再回调',
        (tester) async {
      final queue = _FakeQueue();
      final service = VideoRuleService(fetcher: _fetcher());
      await _pump(tester, service: service, downloadQueue: queue);
      expect(find.byKey(const ValueKey('rule-queue-progress')), findsNothing);

      queue.push(const RuleDownloadQueueSnapshot(
        isRunning: true,
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 3,
        doneCount: 1,
        succeeded: 1,
        currentPosition: 2,
        currentIndex: 1,
        currentName: '第2集',
        receivedBytes: 50,
        totalBytes: 100,
      ));
      await tester.pump();

      expect(find.byKey(const ValueKey('rule-queue-progress')), findsOneWidget);
      expect(
        find.text('正在下载「测试番剧」第2集 · 1/3'),
        findsOneWidget,
      );
      final bar = tester.widget<LinearProgressIndicator>(
        find.byKey(const ValueKey('rule-queue-progress-bar')),
      );
      expect(bar.value, 0.5, reason: '该集字节进度 50/100');

      await tester.tap(find.byKey(const ValueKey('rule-queue-cancel')));
      await tester.pump();
      expect(queue.cancelCalls, 1);

      // 已点取消：按钮禁用并显示「正在取消…」
      queue.push(const RuleDownloadQueueSnapshot(
        isRunning: true,
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 3,
        doneCount: 1,
        currentPosition: 2,
        currentIndex: 1,
        currentName: '第2集',
        receivedBytes: 50,
        totalBytes: 100,
        cancelling: true,
      ));
      await tester.pump();
      expect(find.text('正在取消…'), findsOneWidget);
      final cancelButton = tester.widget<TextButton>(
        find.byKey(const ValueKey('rule-queue-cancel')),
      );
      expect(cancelButton.onPressed, isNull);

      // 队列结束：进度条消失
      queue.push(const RuleDownloadQueueSnapshot(
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 3,
        doneCount: 3,
        succeeded: 2,
        failed: 1,
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('rule-queue-progress')), findsNothing);

      // 页面销毁后监听摘掉：再推快照不会对已销毁 State setState
      queue.push(const RuleDownloadQueueSnapshot(
        isRunning: true,
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 1,
        currentPosition: 1,
        currentName: '第1集',
      ));
      await tester.pump();
      expect(queue.listeners, isNotEmpty);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
      expect(queue.listeners, isEmpty, reason: 'dispose 时摘掉监听');
      queue.push(const RuleDownloadQueueSnapshot());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('队列结束有失败集：SnackBar 给「重试失败的 M 集」，点了走 retryFailed',
        (tester) async {
      final queue = _FakeQueue();
      var retryCalls = 0;
      queue.onRetryFailed = () => retryCalls++;
      final service = VideoRuleService(fetcher: _fetcher());
      await _pump(tester, service: service, downloadQueue: queue);

      queue.push(const RuleDownloadQueueSnapshot(
        isRunning: true,
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 2,
        doneCount: 1,
        currentPosition: 2,
        currentIndex: 1,
        currentName: '第2集',
      ));
      await tester.pump();
      queue.push(const RuleDownloadQueueSnapshot(
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 2,
        doneCount: 2,
        succeeded: 1,
        failed: 1,
      ));
      await tester.pump();

      expect(find.text('重试失败的 1 集'), findsOneWidget);
      // 等 SnackBar 滑入动画结束再点，否则命中的是还没落到可点位置的按钮
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('重试失败的 1 集'));
      await tester.pump();
      expect(retryCalls, 1);
    });
  });

  // ==================== Y 批：队列持久化提示 ====================

  group('下载队列持久化提示（Y 批）', () {
    String pendingRawFor(
      VideoRule rule, {
      String? ruleIdOverride,
      String workTitle = '测试番剧',
    }) {
      return jsonEncode({
        'ruleId': ruleIdOverride ?? rule.id,
        'ruleName': rule.name,
        'workTitle': workTitle,
        'episodes': [
          {'name': '第1集', 'url': 'http://127.0.0.1:8080/play/1'},
          {'name': '第2集', 'url': 'http://127.0.0.1:8080/play/2'},
        ],
        'remaining': [1],
        'doneCount': 1,
        'failed': [
          {
            'episodeUrl': 'http://127.0.0.1:8080/play/1',
            'name': '第1集',
            'message': '服务器返回 HTTP 404',
          },
        ],
        'updatedAt': '2026-12-17T10:00:00.000',
      });
    }

    testWidgets('有 pending 时顶部 banner；不自动跑；点「继续下载」才入队',
        (tester) async {
      final rule = _rule();
      SharedPreferences.setMockInitialValues({
        RuleDownloadQueue.pendingStorageKey: pendingRawFor(rule),
      });
      final queue = _FakeQueue();
      final service = VideoRuleService(
        fetcher: _fetcher(),
        resolver: RuleStreamResolver(
          channel: const MethodChannel('bili_whitelist/rule_stream'),
        ),
      );
      await _pump(tester, service: service, downloadQueue: queue, narrow: true);
      await tester.pump();

      expect(find.byKey(const ValueKey('rule-pending-banner')), findsOneWidget);
      expect(find.text('上次下载中断：还剩 1 集（失败 1 集）'), findsOneWidget);
      expect(queue.batches, isEmpty, reason: '进页面不自动恢复');
      expect(queue.running, isFalse);
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');

      await tester.tap(find.byKey(const ValueKey('rule-pending-resume')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(queue.batches, hasLength(1));
      final batch = queue.batches.single;
      expect(batch.rule.id, rule.id);
      expect(batch.workTitle, '测试番剧');
      expect(batch.selectedIndices, [0, 1], reason: '未跑到的 + 失败的（去重）');
      expect(batch.episodes.map((e) => e.url).toList(), [
        'http://127.0.0.1:8080/play/1',
        'http://127.0.0.1:8080/play/2',
      ]);
      expect(find.byKey(const ValueKey('rule-pending-banner')), findsNothing);
    });

    testWidgets('点「忽略」：隐藏 banner 并删 pending key', (tester) async {
      final rule = _rule();
      SharedPreferences.setMockInitialValues({
        RuleDownloadQueue.pendingStorageKey: pendingRawFor(rule),
      });
      final queue = _FakeQueue();
      final service = VideoRuleService(fetcher: _fetcher());
      await _pump(tester, service: service, downloadQueue: queue);
      await tester.pump();
      expect(find.byKey(const ValueKey('rule-pending-banner')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('rule-pending-dismiss')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const ValueKey('rule-pending-banner')), findsNothing);
      expect(queue.batches, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(RuleDownloadQueue.pendingStorageKey), isNull);
    });

    testWidgets('pending 的 ruleId 不匹配 / 损坏数据：不显示 banner、不崩',
        (tester) async {
      final rule = _rule();
      SharedPreferences.setMockInitialValues({
        RuleDownloadQueue.pendingStorageKey:
            pendingRawFor(rule, ruleIdOverride: 'rule_other'),
      });
      final queue = _FakeQueue();
      await _pump(tester,
          service: VideoRuleService(fetcher: _fetcher()), downloadQueue: queue);
      await tester.pump();
      expect(find.byKey(const ValueKey('rule-pending-banner')), findsNothing);
      expect(tester.takeException(), isNull);

      SharedPreferences.setMockInitialValues({
        RuleDownloadQueue.pendingStorageKey: '{broken',
      });
      final queue2 = _FakeQueue();
      await _pump(tester,
          service: VideoRuleService(fetcher: _fetcher()),
          downloadQueue: queue2);
      await tester.pump();
      expect(find.byKey(const ValueKey('rule-pending-banner')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  // ==================== Z 批：下载整部 ====================

  group('下载整部（Z 批）', () {
    /// 构造一份「已下载」索引（只给 getAll 读，不碰文件系统）。
    String downloadedRaw(VideoRule rule, List<String> urls) {
      final ruleId = ruleDownloadRuleId(rule);
      return jsonEncode([
        for (var i = 0; i < urls.length; i++)
          {
            'id': ruleDownloadEntryId(ruleId, urls[i]),
            'ruleId': ruleId,
            'ruleName': rule.name,
            'workTitle': '测试番剧',
            'episodeName': '第${i + 1}集',
            'episodeIndex': i,
            'kind': 'progressive',
            'filePath': '/tmp/rule_cache/$ruleId/$i/video.mp4',
            'sizeBytes': 1024,
            'durationMs': 1000,
            'savedAt': '2026-12-18T10:00:00.000',
            'episodes': const [],
          },
      ]);
    }

    testWidgets('点「下载整部」→ 确认弹窗含集数 → 确认后入队当前线路全部集（360dp 不溢出）',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final queue = _FakeQueue();
      final service = VideoRuleService(fetcher: _fetcher());
      await _pump(tester, service: service, downloadQueue: queue, narrow: true);

      await tester.tap(find.byKey(const ValueKey('rule-download-all')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('rule-download-all-dialog')),
          findsOneWidget);
      expect(find.text('下载当前线路的全部 2 集？'), findsOneWidget);
      expect(queue.batches, isEmpty, reason: '确认前不入队');
      expect(tester.takeException(), isNull, reason: '360dp 不溢出');

      await tester.tap(find.byKey(const ValueKey('rule-download-all-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('rule-download-all-dialog')), findsNothing);
      expect(queue.batches, hasLength(1));
      final batch = queue.batches.single;
      expect(batch.rule.id, _rule().id);
      expect(batch.episodes.map((e) => e.url).toList(), [
        'http://127.0.0.1:8080/play/1',
        'http://127.0.0.1:8080/play/2',
      ]);
      expect(batch.startIndex, 0);
      expect(batch.endIndex, 2);
      expect(batch.selectedIndices, isNull, reason: '下载整部传整段区间，不传勾选');
      expect(batch.workTitle, '测试番剧');
    });

    testWidgets('已下载 M 集：确认文案写明「已下载的 M 集会跳过」', (tester) async {
      final rule = _rule();
      SharedPreferences.setMockInitialValues({
        RuleDownloadService.storageKey: downloadedRaw(rule, [
          'http://127.0.0.1:8080/play/1',
        ]),
      });
      final queue = _FakeQueue();
      await _pump(tester,
          service: VideoRuleService(fetcher: _fetcher()),
          rule: rule,
          downloadQueue: queue);
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('rule-download-all')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('下载当前线路的全部 2 集（已下载的 1 集会跳过）？'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('rule-download-all-confirm')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(queue.batches, hasLength(1));
      expect(queue.batches.single.startIndex, 0);
      expect(queue.batches.single.endIndex, 2);
      expect(queue.batches.single.selectedIndices, isNull,
          reason: '已下载交给队列跳过，不在这里减集');
    });

    testWidgets('全部已下载：提示「当前线路的集都已下载」，不弹确认不入队',
        (tester) async {
      final rule = _rule();
      SharedPreferences.setMockInitialValues({
        RuleDownloadService.storageKey: downloadedRaw(rule, [
          'http://127.0.0.1:8080/play/1',
          'http://127.0.0.1:8080/play/2',
        ]),
      });
      final queue = _FakeQueue();
      await _pump(tester,
          service: VideoRuleService(fetcher: _fetcher()),
          rule: rule,
          downloadQueue: queue);
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('rule-download-all')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('当前线路的集都已下载'), findsOneWidget);
      expect(find.byKey(const ValueKey('rule-download-all-dialog')), findsNothing);
      expect(queue.batches, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('队列在跑时「下载整部」按钮禁用，跑完恢复', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final queue = _FakeQueue();
      await _pump(tester,
          service: VideoRuleService(fetcher: _fetcher()), downloadQueue: queue);

      IconButton button() => tester
          .widget<IconButton>(find.byKey(const ValueKey('rule-download-all')));
      expect(button().onPressed, isNotNull);

      queue.push(const RuleDownloadQueueSnapshot(
        isRunning: true,
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 2,
        currentPosition: 1,
        currentIndex: 0,
        currentName: '第1集',
      ));
      await tester.pump();
      expect(button().onPressed, isNull);

      queue.push(const RuleDownloadQueueSnapshot(
        ruleId: 'rule_1',
        workTitle: '测试番剧',
        total: 2,
        doneCount: 2,
        succeeded: 2,
      ));
      await tester.pump();
      expect(button().onPressed, isNotNull);
    });

    testWidgets('确认弹窗点「取消」：不调用入队', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final queue = _FakeQueue();
      await _pump(tester,
          service: VideoRuleService(fetcher: _fetcher()), downloadQueue: queue);

      await tester.tap(find.byKey(const ValueKey('rule-download-all')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('rule-download-all-dialog')),
          findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('rule-download-all-cancel')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const ValueKey('rule-download-all-dialog')), findsNothing);
      expect(queue.batches, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });
}
