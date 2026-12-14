// `BiliDashPlayer.setDataSource` 的 N1 增量测试（轻量，只验通道参数）。
//
// 为什么要单独一条：原生播放器新增了 `format` / `headers` 两个口子，
// 真正的组源行为在 Android 侧（Kotlin 单测 + build 覆盖），Dart 侧唯一能
// 单测的就是「有没有把参数塞进通道、旧调用会不会变」。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/player/bili_dash_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('bili_dash_player');
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'create':
          return 42;
        case 'getPosition':
          return 0;
        default:
          return null;
      }
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('旧调用：format 缺省是 auto，且不带 headers 键', () async {
    final player = await BiliDashPlayer.create(userAgent: 'UA-test');
    await player.setDataSource('https://cdn.example/a.mp4');

    final call = calls.lastWhere((c) => c.method == 'setDataSource');
    final args = call.arguments as Map<Object?, Object?>;
    expect(args['format'], 'auto');
    expect(args.containsKey('headers'), isFalse, reason: '空 headers 不传，保持旧载荷');
    expect(args['isLive'], isFalse);
    expect(args['audioOnly'], isFalse);
  });

  test('format=hls 与 headers 被原样塞进通道参数', () async {
    final player = await BiliDashPlayer.create(userAgent: 'UA-test');
    await player.setDataSource(
      'https://cdn.example/v/index.m3u8',
      format: 'hls',
      headers: {
        'userAgent': 'Rule UA',
        'referer': 'https://rule.example/',
      },
    );

    final call = calls.lastWhere((c) => c.method == 'setDataSource');
    final args = call.arguments as Map<Object?, Object?>;
    expect(args['format'], 'hls');
    expect(args['headers'], {
      'userAgent': 'Rule UA',
      'referer': 'https://rule.example/',
    });
    expect(args['videoUrl'], 'https://cdn.example/v/index.m3u8');
  });

  test('空 headers Map 与 null 等价（不传键）', () async {
    final player = await BiliDashPlayer.create(userAgent: 'UA-test');
    await player.setDataSource(
      'https://cdn.example/a.mp4',
      format: 'progressive',
      headers: const {},
    );

    final args = calls.lastWhere((c) => c.method == 'setDataSource').arguments
        as Map<Object?, Object?>;
    expect(args['format'], 'progressive');
    expect(args.containsKey('headers'), isFalse);
  });
}
