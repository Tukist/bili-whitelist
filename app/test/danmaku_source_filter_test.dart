// 弹幕来源开关（v2.97.0，AB 批）测试：
// - DanmakuSettings 三个来源开关（sourceBili / sourceGamer / sourceOther）：
//   默认全开、老数据缺字段回默认开、脏值回默认开、JSON 往返、copyWith、==
// - allowsSource / filterBySource：口径照 Kazumi player_item.dart
//   （含 BiliBili / 含 Gamer / 其余归「其它聚合来源」）
// - DanmakuSettingsSheet「播放」分区：弹幕来源三项开关 + 手动匹配入口
//   （onMatchDandan 为 null 时入口不渲染，直播页复用面板不受影响）
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/danmaku_settings.dart';
import 'package:bili_whitelist_app/widgets/danmaku_settings_sheet.dart';

Danmaku _dm(String text, {String source = ''}) => Danmaku(
      timeSec: 1,
      mode: 1,
      fontSize: 25,
      color: 0xFFFFFFFF,
      text: text,
      source: source,
    );

void main() {
  group('DanmakuSettings 来源开关字段', () {
    test('默认全开；fromJson 缺字段 / 脏值也回默认开', () {
      const s = DanmakuSettings();
      expect(s.sourceBili, isTrue);
      expect(s.sourceGamer, isTrue);
      expect(s.sourceOther, isTrue);

      final old = DanmakuSettings.fromJson(const {});
      expect(old.sourceBili, isTrue);
      expect(old.sourceGamer, isTrue);
      expect(old.sourceOther, isTrue);

      final dirty = DanmakuSettings.fromJson(const {
        'sourceBili': 'no',
        'sourceGamer': 0,
        'sourceOther': null,
      });
      expect(dirty.sourceBili, isTrue);
      expect(dirty.sourceGamer, isTrue);
      expect(dirty.sourceOther, isTrue);
    });

    test('toJson / fromJson 往返保留 false；copyWith 单改不串字段', () {
      const s = DanmakuSettings(
        sourceBili: false,
        sourceGamer: true,
        sourceOther: false,
      );
      final json = s.toJson();
      expect(json['sourceBili'], isFalse);
      expect(json['sourceGamer'], isTrue);
      expect(json['sourceOther'], isFalse);
      final back = DanmakuSettings.fromJson(json);
      expect(back.sourceBili, isFalse);
      expect(back.sourceGamer, isTrue);
      expect(back.sourceOther, isFalse);

      final next = s.copyWith(sourceGamer: false);
      expect(next.sourceBili, isFalse);
      expect(next.sourceGamer, isFalse);
      expect(next.sourceOther, isFalse);
      expect(s.copyWith().sourceBili, isFalse, reason: '不传保持原值');
      expect(const DanmakuSettings().copyWith(sourceOther: false).sourceOther,
          isFalse);
    });

    test('== / hashCode 包含来源开关', () {
      const a = DanmakuSettings();
      expect(a == const DanmakuSettings(), isTrue);
      expect(a.hashCode, const DanmakuSettings().hashCode);
      expect(a == const DanmakuSettings(sourceBili: false), isFalse);
      expect(a == const DanmakuSettings(sourceGamer: false), isFalse);
      expect(a == const DanmakuSettings(sourceOther: false), isFalse);
    });
  });

  group('allowsSource / filterBySource（Kazumi 口径）', () {
    test('默认全开：三类来源都允许，filterBySource 原样返回同一列表', () {
      const s = DanmakuSettings();
      expect(s.allowsSource('BiliBili'), isTrue);
      expect(s.allowsSource('Gamer'), isTrue);
      expect(s.allowsSource('DanDanPlay'), isTrue);
      expect(s.allowsSource(''), isTrue);

      final list = [
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'DanDanPlay'),
        _dm('x', source: ''),
      ];
      expect(identical(s.filterBySource(list), list), isTrue,
          reason: '全开时不过滤也不额外拷贝');
    });

    test('关 BiliBili → 只滤掉含 BiliBili（大小写不敏感），其它保留', () {
      const s = DanmakuSettings(sourceBili: false);
      expect(s.allowsSource('BiliBili'), isFalse);
      expect(s.allowsSource('bilibili'), isFalse);
      expect(s.allowsSource('Gamer'), isTrue);
      expect(s.allowsSource('DanDanPlay'), isTrue);
      final out = s.filterBySource([
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'Other'),
      ]);
      expect(out.map((d) => d.text).toList(), ['g', 'o']);
    });

    test('关 Gamer → 只滤掉含 Gamer', () {
      const s = DanmakuSettings(sourceGamer: false);
      expect(s.allowsSource('Gamer'), isFalse);
      expect(s.allowsSource('gamer'), isFalse);
      expect(s.allowsSource('BiliBili'), isTrue);
      expect(s.allowsSource(''), isTrue);
      final out = s.filterBySource([
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'Other'),
        _dm('x', source: ''),
      ]);
      expect(out.map((d) => d.text).toList(), ['b', 'o', 'x']);
    });

    test('关「其它聚合来源」→ 滤掉非 BiliBili 非 Gamer 的（含空 source / 弹弹play）', () {
      const s = DanmakuSettings(sourceOther: false);
      expect(s.allowsSource('BiliBili'), isTrue);
      expect(s.allowsSource('Gamer'), isTrue);
      expect(s.allowsSource('DanDanPlay'), isFalse);
      expect(s.allowsSource(''), isFalse);
      final out = s.filterBySource([
        _dm('b', source: 'BiliBili'),
        _dm('g', source: 'Gamer'),
        _dm('o', source: 'Other'),
        _dm('d', source: 'DanDanPlay'),
        _dm('x', source: ''),
      ]);
      expect(out.map((d) => d.text).toList(), ['b', 'g']);
    });

    test('全关 → 全部过滤；空列表不过滤也不崩', () {
      const s = DanmakuSettings(
        sourceBili: false,
        sourceGamer: false,
        sourceOther: false,
      );
      expect(
        s.filterBySource([
          _dm('b', source: 'BiliBili'),
          _dm('g', source: 'Gamer'),
          _dm('o', source: 'Other'),
        ]),
        isEmpty,
      );
      expect(s.filterBySource(const []), isEmpty);
    });
  });

  group('DanmakuSettingsSheet 弹幕来源开关与匹配入口', () {
    testWidgets('「播放」分区有弹幕来源三项开关，拨动回调对应字段', (tester) async {
      final changes = <DanmakuSettings>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: changes.add,
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
      await tester.pump();

      expect(find.text('弹幕来源'), findsOneWidget);
      final bili = find.byKey(const ValueKey('danmaku-source-bili'));
      final gamer = find.byKey(const ValueKey('danmaku-source-gamer'));
      final other = find.byKey(const ValueKey('danmaku-source-other'));
      expect(bili, findsOneWidget);
      expect(gamer, findsOneWidget);
      expect(other, findsOneWidget);
      expect(find.text('BiliBili 来源'), findsOneWidget);
      expect(find.text('Gamer 来源'), findsOneWidget);
      expect(find.text('其它聚合来源'), findsOneWidget);

      // 关 Gamer
      await tester.ensureVisible(gamer);
      await tester.tap(gamer);
      await tester.pump();
      expect(changes.last.sourceGamer, isFalse);
      expect(changes.last.sourceBili, isTrue);
      expect(changes.last.sourceOther, isTrue);

      // 关 BiliBili（上一步之后面板已持有 sourceGamer=false）
      await tester.ensureVisible(bili);
      await tester.tap(bili);
      await tester.pump();
      expect(changes.last.sourceBili, isFalse);
      expect(changes.last.sourceGamer, isFalse);

      // 关其它聚合
      await tester.ensureVisible(other);
      await tester.tap(other);
      await tester.pump();
      expect(changes.last.sourceOther, isFalse);
      expect(changes.last.sourceBili, isFalse);
      expect(changes.last.sourceGamer, isFalse);
    });

    testWidgets('onMatchDandan 非空 → 显示「从弹弹play匹配弹幕…」，点按触发回调',
        (tester) async {
      var tapped = 0;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (_) {},
            onMatchDandan: () => tapped++,
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
      await tester.pump();

      final tile = find.byKey(const ValueKey('danmaku-dandan-match'));
      await tester.ensureVisible(tile);
      await tester.pump();
      expect(find.text('从弹弹play匹配弹幕…'), findsOneWidget);
      await tester.tap(tile);
      await tester.pump();
      expect(tapped, 1);
    });

    testWidgets('onMatchDandan 为 null（直播页复用）→ 不渲染匹配入口', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (_) {},
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
      await tester.pump();
      expect(find.byKey(const ValueKey('danmaku-dandan-match')), findsNothing);
      expect(find.text('从弹弹play匹配弹幕…'), findsNothing);
      // 三项来源开关照样在（直播页也用同一套来源口径）
      expect(find.byKey(const ValueKey('danmaku-source-bili')), findsOneWidget);
    });
  });
}
