// 规则源取流器（N1）的单测：通道 mock，不碰真 WebView。
//
// 要钉住的是「失败永不抛到 UI」与「四个分类映射」：
// 成功 / 超时 / 取消 / 没抓到流 / 网络错误；另外验 headers 按规则原样传给
// 原生（空值不传），以及 timeoutMs 被 clamp 到与原生一致的范围。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/models/video_rule.dart';
import 'package:bili_whitelist_app/services/rule_stream_resolver.dart';

VideoRule _rule({String userAgent = '', String referer = ''}) => parseVideoRule({
      'name': '测试源',
      'baseUrl': 'https://demo.example/',
      'headers': {'userAgent': userAgent, 'referer': referer},
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(kRuleStreamChannelName);
  final calls = <MethodCall>[];
  late Future<Object?> Function(MethodCall call) responder;

  setUp(() {
    calls.clear();
    responder = (call) async => null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return responder(call);
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('成功：hls 地址 + kind 原样带出，headers 也挂在结果上', () async {
    responder = (call) async => {
          'url': 'https://cdn.example/v/index.m3u8?token=1',
          'kind': 'hls',
          'contentType': 'application/vnd.apple.mpegurl',
        };
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(userAgent: 'DemoUA', referer: 'https://demo.example/'),
      episodeUrl: 'https://demo.example/play/1',
      timeoutMs: 15000,
    );

    expect(stream.ok, isTrue);
    expect(stream.kind, 'hls');
    expect(stream.isHls, isTrue);
    expect(stream.url, 'https://cdn.example/v/index.m3u8?token=1');
    expect(stream.error, isNull);
    expect(stream.headers, {
      'userAgent': 'DemoUA',
      'referer': 'https://demo.example/',
    });

    // 通道参数：地址 / 头 / 超时都传对
    final args = calls.single.arguments as Map<Object?, Object?>;
    expect(calls.single.method, 'sniff');
    expect(args['url'], 'https://demo.example/play/1');
    expect(args['timeoutMs'], 15000);
    expect(args['headers'], {
      'userAgent': 'DemoUA',
      'referer': 'https://demo.example/',
    });
  });

  test('规则没写 UA/Referer → headers 是空表（不塞空串）', () async {
    responder = (call) async => {
          'url': 'https://cdn.example/a.mp4',
          'kind': 'progressive',
        };
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/2',
      timeoutMs: 5000,
    );

    expect(stream.ok, isTrue);
    expect(stream.kind, 'progressive');
    expect(stream.headers, isEmpty);
    final args = calls.single.arguments as Map<Object?, Object?>;
    expect(args['headers'], isEmpty);
  });

  test('原生没给 kind → 按 URL 扩展名兜底（.mp4 → progressive）', () async {
    responder = (call) async => {'url': 'https://cdn.example/a.MP4'};
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/3',
      timeoutMs: 5000,
    );
    expect(stream.kind, 'progressive');
  });

  test('超时：PlatformException(TIMEOUT) → timeout', () async {
    responder = (call) async => throw PlatformException(code: 'TIMEOUT');
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/4',
      timeoutMs: 5000,
    );
    expect(stream.ok, isFalse);
    expect(stream.error, 'timeout');
  });

  test('取消：PlatformException(CANCELLED) → cancelled', () async {
    responder = (call) async => throw PlatformException(code: 'CANCELLED');
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/5',
      timeoutMs: 5000,
    );
    expect(stream.error, 'cancelled');
  });

  test('没抓到流：NOT_FOUND / 空响应 / 空 url 都 → notFound', () async {
    responder = (call) async => throw PlatformException(code: 'NOT_FOUND');
    expect(
      (await RuleStreamResolver().resolve(
        rule: _rule(),
        episodeUrl: 'https://demo.example/play/6',
        timeoutMs: 5000,
      ))
          .error,
      'notFound',
    );

    responder = (call) async => null;
    expect(
      (await RuleStreamResolver().resolve(
        rule: _rule(),
        episodeUrl: 'https://demo.example/play/7',
        timeoutMs: 5000,
      ))
          .error,
      'notFound',
    );

    responder = (call) async => {'url': '   '};
    expect(
      (await RuleStreamResolver().resolve(
        rule: _rule(),
        episodeUrl: 'https://demo.example/play/8',
        timeoutMs: 5000,
      ))
          .error,
      'notFound',
    );
  });

  test('地址非法（BAD_URL）→ notFound（不是网络错误）', () async {
    responder = (call) async => throw PlatformException(code: 'BAD_URL');
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/9',
      timeoutMs: 5000,
    );
    expect(stream.error, 'notFound');
  });

  test('网络错误：NETWORK / 未知错误码 → network', () async {
    responder = (call) async => throw PlatformException(code: 'NETWORK');
    expect(
      (await RuleStreamResolver().resolve(
        rule: _rule(),
        episodeUrl: 'https://demo.example/play/10',
        timeoutMs: 5000,
      ))
          .error,
      'network',
    );

    responder = (call) async => throw PlatformException(code: 'SOMETHING_ELSE');
    expect(
      (await RuleStreamResolver().resolve(
        rule: _rule(),
        episodeUrl: 'https://demo.example/play/11',
        timeoutMs: 5000,
      ))
          .error,
      'network',
    );
  });

  test('原生插件缺失（MissingPluginException）→ network，不抛', () async {
    // 用一个没人监听的通道名，invokeMethod 会抛 MissingPluginException
    final resolver = RuleStreamResolver(
      channel: const MethodChannel('bili_whitelist/rule_stream__missing'),
    );
    final stream = await resolver.resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/12',
      timeoutMs: 5000,
    );
    expect(stream.error, 'network');
  });

  test('timeoutMs 越界 clamp 到 1000–60000（与原生一致）', () async {
    responder = (call) async => {
          'url': 'https://cdn.example/a.m3u8',
          'kind': 'hls',
        };

    await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/13',
      timeoutMs: 10,
    );
    expect((calls.last.arguments as Map)['timeoutMs'], 1000);

    await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: 'https://demo.example/play/14',
      timeoutMs: 9999999,
    );
    expect((calls.last.arguments as Map)['timeoutMs'], 60000);
  });

  test('episodeUrl 为空 → notFound，且不发通道调用', () async {
    final stream = await RuleStreamResolver().resolve(
      rule: _rule(),
      episodeUrl: '   ',
      timeoutMs: 5000,
    );
    expect(stream.error, 'notFound');
    expect(calls, isEmpty);
  });

  test('cancel 走 cancel 方法；通道异常静默', () async {
    responder = (call) async => null;
    await RuleStreamResolver().cancel();
    expect(calls.single.method, 'cancel');

    responder = (call) async => throw PlatformException(code: 'BOOM');
    await RuleStreamResolver().cancel(); // 不应抛
  });

  test('纯函数：错误码映射与 URL 兜底种类', () {
    expect(ruleStreamErrorCode('timeout'), 'timeout');
    expect(ruleStreamErrorCode('CANCELLED'), 'cancelled');
    expect(ruleStreamErrorCode('NOT_FOUND'), 'notFound');
    expect(ruleStreamErrorCode('BAD_URL'), 'notFound');
    expect(ruleStreamErrorCode('NETWORK'), 'network');
    expect(ruleStreamErrorCode(null), 'network');
    expect(ruleStreamErrorCode('weird'), 'network');

    expect(guessRuleStreamKind('https://a/x.m3u8?x=1'), 'hls');
    expect(guessRuleStreamKind('https://a/x.MP4'), 'progressive');
    expect(guessRuleStreamKind('file:///sdcard/x.m3u8'), 'hlsLocal');
    expect(guessRuleStreamKind('https://a/x.ts'), '');
    expect(guessRuleStreamKind(''), '');
  });

  test('parseRuleStreamResponse：不认识的 kind 按 URL 兜底，再不行 progressive', () {
    final hls = parseRuleStreamResponse(
      {'url': 'https://a/x.m3u8', 'kind': 'what'},
    );
    expect(hls.kind, 'hls');

    final unknown = parseRuleStreamResponse({'url': 'https://a/stream'});
    expect(unknown.kind, 'progressive');
    expect(unknown.ok, isTrue);

    expect(parseRuleStreamResponse({}).error, 'notFound');
    expect(parseRuleStreamResponse('junk').error, 'notFound');
  });

  // ==================== Y 批：多候选 + play.prefer 选流 ====================

  test('新格式 candidates：按 prefer 选 hls（即使 mp4 排在前）', () {
    final raw = {
      'candidates': [
        {'url': 'https://cdn.example/v.mp4', 'kind': 'progressive'},
        {'url': 'https://cdn.example/v.m3u8', 'kind': 'hls'},
      ],
      'url': 'https://cdn.example/v.mp4',
      'kind': 'progressive',
    };
    final hlsFirst = parseRuleStreamResponse(raw, prefer: ['hls', 'mp4']);
    expect(hlsFirst.url, 'https://cdn.example/v.m3u8');
    expect(hlsFirst.kind, 'hls');
    expect(hlsFirst.isHls, isTrue);

    final mp4First = parseRuleStreamResponse(raw, prefer: ['mp4', 'hls']);
    expect(mp4First.url, 'https://cdn.example/v.mp4');
    expect(mp4First.kind, 'progressive');

    // prefer 为空 → 第一条候选
    final none = parseRuleStreamResponse(raw);
    expect(none.url, 'https://cdn.example/v.mp4');
    // 都不匹配 → 回退第一条
    final miss = parseRuleStreamResponse(raw, prefer: ['hlsLocal']);
    expect(miss.url, 'https://cdn.example/v.mp4');
  });

  test('旧格式（无 candidates）仍能解析，prefer 不影响唯一候选', () {
    final raw = {'url': 'https://cdn.example/legacy.m3u8', 'kind': 'hls'};
    expect(parseRuleStreamResponse(raw).url, 'https://cdn.example/legacy.m3u8');
    final preferred = parseRuleStreamResponse(raw, prefer: ['mp4', 'hls']);
    expect(preferred.url, 'https://cdn.example/legacy.m3u8');
    expect(preferred.kind, 'hls');
  });

  test('候选按 url 去重保序；顶层旧 url 不会重复', () {
    final raw = {
      'candidates': [
        {'url': 'https://a.example/1.mp4', 'kind': 'progressive'},
        {'url': ' https://a.example/1.mp4 ', 'kind': 'progressive'},
        {'url': 'https://a.example/2.m3u8', 'kind': 'hls'},
        {'url': 'https://a.example/2.m3u8', 'kind': 'hls'},
      ],
      'url': 'https://a.example/1.mp4',
      'kind': 'progressive',
    };
    final candidates = parseRuleStreamCandidates(raw);
    expect(candidates.map((c) => c.url).toList(), [
      'https://a.example/1.mp4',
      'https://a.example/2.m3u8',
    ]);
    final picked = parseRuleStreamResponse(raw, prefer: ['hls']);
    expect(picked.url, 'https://a.example/2.m3u8');
  });

  test('候选 kind 不认识时按 URL 兜底；只有 candidates 没有顶层 url 也能解析', () {
    final raw = {
      'candidates': [
        {'url': 'https://a.example/x.mp4', 'kind': 'weird'},
        {'url': 'https://a.example/y.m3u8'},
      ],
    };
    final candidates = parseRuleStreamCandidates(raw);
    expect(candidates[0].kind, 'progressive');
    expect(candidates[1].kind, 'hls');
    expect(parseRuleStreamResponse(raw, prefer: ['hls']).kind, 'hls');
    expect(parseRuleStreamResponse({'candidates': []}).error, 'notFound');
    expect(parseRuleStreamResponse({'candidates': 'x'}).error, 'notFound');
  });

  test('selectRuleStreamCandidate：prefer 顺序 / mp4 等价 progressive / hlsLocal', () {
    const candidates = [
      RuleStreamCandidate(url: 'p', kind: 'progressive'),
      RuleStreamCandidate(url: 'l', kind: 'hlsLocal'),
      RuleStreamCandidate(url: 'h', kind: 'hls'),
    ];
    expect(selectRuleStreamCandidate(candidates, ['hls', 'mp4'])?.url, 'h');
    expect(selectRuleStreamCandidate(candidates, ['mp4'])?.url, 'p');
    expect(selectRuleStreamCandidate(candidates, ['progressive'])?.url, 'p');
    expect(selectRuleStreamCandidate(candidates, ['hlsLocal'])?.url, 'l');
    expect(selectRuleStreamCandidate(candidates, const [])?.url, 'p');
    expect(selectRuleStreamCandidate(candidates, ['HLs'])?.url, 'h');
    expect(selectRuleStreamCandidate(const [], ['hls']), isNull);

    expect(resolveRuleStreamKind('https://a/x.mp4', 'weird'), 'progressive');
    expect(resolveRuleStreamKind('https://a/x.m3u8', null), 'hls');
    expect(resolveRuleStreamKind('https://a/x', null), 'progressive');
  });

  test('resolve 把 rule.play.prefer 原样传给原生，回来也按它选', () async {
    responder = (call) async => {
          'candidates': [
            {'url': 'https://cdn.example/a.mp4', 'kind': 'progressive'},
            {'url': 'https://cdn.example/a.m3u8', 'kind': 'hls'},
          ],
        };
    final rule = parseVideoRule({
      'name': '测试源',
      'baseUrl': 'https://demo.example/',
      'play': {
        'prefer': ['mp4', 'hls'],
      },
    });
    final stream = await RuleStreamResolver().resolve(
      rule: rule,
      episodeUrl: 'https://demo.example/play/15',
      timeoutMs: 5000,
    );
    final args = calls.last.arguments as Map;
    expect(args['prefer'], ['mp4', 'hls']);
    expect(stream.url, 'https://cdn.example/a.mp4', reason: 'prefer 传下去也按它选');
  });
}
