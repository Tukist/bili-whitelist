// W 批弹幕外观设置测试：
// - DanmakuSettings 新字段（fontSize / travelSec / borderWidth / lineHeightRatio）
//   默认值、归一化、copyWith、JSON roundtrip / 老数据容错、持久化
// - DanmakuOverlay：travelSec=2 滚动更快（位置断言）；固定字号生效；
//   描边粗细生效；行高系数改变布局（带重算标记）
// - DanmakuSettingsSheet：「外观 / 播放」两分区切换 + 外观分区滑杆回调
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/danmaku_settings.dart';
import 'package:bili_whitelist_app/services/danmaku_settings_store.dart';
import 'package:bili_whitelist_app/widgets/danmaku_overlay.dart';
import 'package:bili_whitelist_app/widgets/danmaku_settings_sheet.dart';

Danmaku _dm(
  String text, {
  double timeSec = 0,
  int mode = 1,
  int fontSize = 25,
}) =>
    Danmaku(
      timeSec: timeSec,
      mode: mode,
      fontSize: fontSize,
      color: 0xFFFFFFFF,
      text: text,
    );

Widget _overlay({
  required List<Danmaku> list,
  DanmakuSettings settings = const DanmakuSettings(),
  int posMs = 0,
}) =>
    MaterialApp(
      home: Center(
        child: SizedBox(
          width: 400,
          height: 800,
          child: DanmakuOverlay(
            danmaku: list,
            playing: true,
            positionMs: posMs,
            settings: settings,
          ),
        ),
      ),
    );

void main() {
  group('DanmakuSettings 外观字段（W 批）', () {
    test('默认值：字号自动 / 穿越 4.0（= kDanmakuTravelSec）/ 描边 1.0 / 行高 1.6', () {
      const s = DanmakuSettings();
      expect(s.fontSize, kDanmakuFontSizeAuto);
      expect(s.travelSec, kDanmakuTravelSecDefault);
      expect(s.travelSec, kDanmakuTravelSec);
      expect(s.borderWidth, kDanmakuBorderWidthDefault);
      expect(s.lineHeightRatio, kDanmakuLineHeightRatioDefault);
      expect(s.borderWidth, 1.0);
      expect(s.lineHeightRatio, 1.6);
    });

    test('归一化与 copyWith：越界 clamp，脏值回默认/自动', () {
      expect(DanmakuSettings.normalizeFontSize(0), 0);
      expect(DanmakuSettings.normalizeFontSize(-3), 0);
      expect(DanmakuSettings.normalizeFontSize(double.nan), 0);
      expect(DanmakuSettings.normalizeFontSize(5), kDanmakuFontSizeMin);
      expect(DanmakuSettings.normalizeFontSize(99), kDanmakuFontSizeMax);
      expect(DanmakuSettings.normalizeTravelSec(1), kDanmakuTravelSecMin);
      expect(DanmakuSettings.normalizeTravelSec(99), kDanmakuTravelSecMax);
      expect(DanmakuSettings.normalizeTravelSec(double.infinity),
          kDanmakuTravelSecDefault);
      expect(DanmakuSettings.normalizeBorderWidth(0),
          kDanmakuBorderWidthMin);
      expect(DanmakuSettings.normalizeBorderWidth(9),
          kDanmakuBorderWidthMax);
      expect(DanmakuSettings.normalizeLineHeightRatio(-1),
          kDanmakuLineHeightRatioMin);
      expect(DanmakuSettings.normalizeLineHeightRatio(9),
          kDanmakuLineHeightRatioMax);

      const s = DanmakuSettings();
      final next = s.copyWith(
        fontSize: 22,
        travelSec: 2,
        borderWidth: 2.5,
        lineHeightRatio: 2.0,
      );
      expect(next.fontSize, 22);
      expect(next.travelSec, 2);
      expect(next.borderWidth, 2.5);
      expect(next.lineHeightRatio, 2.0);
      // 不改字段 → 保持默认
      expect(s.copyWith().fontSize, 0);
      expect(s.copyWith().travelSec, 4.0);
      expect(s.copyWith().borderWidth, 1.0);
      expect(s.copyWith().lineHeightRatio, 1.6);
    });

    test('JSON roundtrip 保留新字段；老数据缺字段回默认；脏值容错', () {
      const s = DanmakuSettings(
        fontSize: 24,
        travelSec: 2.5,
        borderWidth: 2.0,
        lineHeightRatio: 2.2,
      );
      final back = DanmakuSettings.fromJson(s.toJson());
      expect(back.fontSize, 24);
      expect(back.travelSec, 2.5);
      expect(back.borderWidth, 2.0);
      expect(back.lineHeightRatio, 2.2);
      expect(s.toJson()['fontSize'], 24);
      expect(s.toJson()['travelSec'], 2.5);
      expect(s.toJson()['borderWidth'], 2.0);
      expect(s.toJson()['lineHeightRatio'], 2.2);

      final old = DanmakuSettings.fromJson(const {});
      expect(old.fontSize, 0);
      expect(old.travelSec, 4.0);
      expect(old.borderWidth, 1.0);
      expect(old.lineHeightRatio, 1.6);

      final dirty = DanmakuSettings.fromJson(const {
        'fontSize': 'big',
        'travelSec': 999,
        'borderWidth': -1,
        'lineHeightRatio': 99,
      });
      expect(dirty.fontSize, 0);
      expect(dirty.travelSec, kDanmakuTravelSecMax);
      expect(dirty.borderWidth, kDanmakuBorderWidthMin);
      expect(dirty.lineHeightRatio, kDanmakuLineHeightRatioMax);
    });

    test('== / hashCode 包含新字段；持久化 roundtrip', () async {
      const a = DanmakuSettings();
      expect(a == const DanmakuSettings(), isTrue);
      expect(a == const DanmakuSettings(fontSize: 20), isFalse);
      expect(a == const DanmakuSettings(travelSec: 2), isFalse);
      expect(a == const DanmakuSettings(borderWidth: 2), isFalse);
      expect(a == const DanmakuSettings(lineHeightRatio: 2), isFalse);

      SharedPreferences.setMockInitialValues({});
      const saved = DanmakuSettings(
        fontSize: 21,
        travelSec: 3.0,
        borderWidth: 1.5,
        lineHeightRatio: 2.0,
      );
      await DanmakuSettingsStore.instance.save(saved);
      final loaded = await DanmakuSettingsStore.instance.get();
      expect(loaded.fontSize, 21);
      expect(loaded.travelSec, 3.0);
      expect(loaded.borderWidth, 1.5);
      expect(loaded.lineHeightRatio, 2.0);
    });
  });

  group('DanmakuOverlay 外观设置生效（W 批）', () {
    testWidgets('travelSec=2 时 1 秒位移约为默认 4 秒的两倍（位置断言）', (tester) async {
      Future<double> measure(DanmakuSettings settings) async {
        final list = [_dm('穿越测试', timeSec: 0)];
        await tester.pumpWidget(_overlay(list: list, settings: settings));
        await tester.pump(const Duration(milliseconds: 16));
        final dynamic st = tester.state(find.byType(DanmakuOverlay));
        final x0 = st.debugActiveScrollX as double;
        for (var i = 0; i < 50; i++) {
          await tester.pump(const Duration(milliseconds: 20)); // 1.0s
        }
        final x1 = st.debugActiveScrollX as double;
        expect(x1.isNaN, isFalse, reason: '1 秒内仍在屏上');
        await tester.pumpWidget(const SizedBox());
        return x0 - x1;
      }

      final dDefault = await measure(const DanmakuSettings());
      final dFast = await measure(const DanmakuSettings(travelSec: 2));
      expect(dDefault, greaterThan(0));
      expect(dFast, closeTo(dDefault * 2, dDefault * 0.05),
          reason: '穿越时长减半 → 速度翻倍，1 秒位移约为两倍');
    });

    testWidgets('固定字号生效：压过源档位映射；默认自动仍是各条源档位', (tester) async {
      final list = [
        _dm('小号', timeSec: 0, fontSize: 25),
        _dm('特大', timeSec: 0, fontSize: 36),
      ];
      // 默认自动：25→17、36→22
      await tester.pumpWidget(_overlay(list: list));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 32));
      dynamic st = tester.state(find.byType(DanmakuOverlay));
      final autoSizes = (st.debugActiveFontSizes as List).cast<double>();
      expect(autoSizes, containsAll(<double>[17, 22]));
      await tester.pumpWidget(const SizedBox());

      // 固定字号 24：两条都用 24
      await tester.pumpWidget(
          _overlay(list: list, settings: const DanmakuSettings(fontSize: 24)));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 32));
      st = tester.state(find.byType(DanmakuOverlay));
      final fixedSizes = (st.debugActiveFontSizes as List).cast<double>();
      expect(fixedSizes, isNotEmpty);
      expect(fixedSizes.every((v) => v == 24), isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('描边粗细生效：阴影偏移量 = borderWidth；默认 1.0', (tester) async {
      final list = [_dm('描边', timeSec: 0)];
      await tester.pumpWidget(_overlay(list: list));
      await tester.pump(const Duration(milliseconds: 16));
      dynamic st = tester.state(find.byType(DanmakuOverlay));
      expect(st.debugActiveShadowDx as double, closeTo(1.0, 1e-9));
      await tester.pumpWidget(const SizedBox());

      await tester.pumpWidget(_overlay(
          list: list, settings: const DanmakuSettings(borderWidth: 2.5)));
      await tester.pump(const Duration(milliseconds: 16));
      st = tester.state(find.byType(DanmakuOverlay));
      expect(st.debugActiveShadowDx as double, closeTo(2.5, 1e-9));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('行高系数 / 固定字号改变布局并触发重算；默认行高逐值不变', (tester) async {
      final list = [_dm('行高', timeSec: 0)];
      await tester.pumpWidget(_overlay(list: list));
      await tester.pump(const Duration(milliseconds: 16));
      dynamic st = tester.state(find.byType(DanmakuOverlay));
      // 默认：danmakuDisplayFontSize(25)=17 × 1.6 = 27.2（与旧实现逐值一致）
      expect(st.debugLayoutLaneH as double, closeTo(27.2, 1e-9));

      // 设置换新实例（行高 2.0）→ didUpdateWidget 标记重算 → 下一帧布局生效
      await tester.pumpWidget(_overlay(
          list: list, settings: const DanmakuSettings(lineHeightRatio: 2.0)));
      await tester.pump(const Duration(milliseconds: 16));
      st = tester.state(find.byType(DanmakuOverlay));
      expect(st.debugLayoutLaneH as double, closeTo(34.0, 1e-9));

      // 固定字号 20 × 1.6 = 32.0
      await tester.pumpWidget(_overlay(
          list: list,
          settings: const DanmakuSettings(fontSize: 20, lineHeightRatio: 1.6)));
      await tester.pump(const Duration(milliseconds: 16));
      st = tester.state(find.byType(DanmakuOverlay));
      expect(st.debugLayoutLaneH as double, closeTo(32.0, 1e-9));
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('DanmakuSettingsSheet 外观 / 播放分区（W 批）', () {
    testWidgets('默认「外观」分区：显示区域 / 透明度 / 字号 / 描边 / 穿越时长 / 行高；'
        '切「播放」分区才见屏蔽与时间校准', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (_) {},
          ),
        ),
      ));

      // 外观分区：新滑杆与字号模式可见
      expect(find.text('显示区域'), findsOneWidget);
      expect(find.text('透明度'), findsOneWidget);
      expect(find.text('字号'), findsOneWidget);
      expect(find.text('按源档位'), findsWidgets);
      expect(find.text('固定字号'), findsOneWidget);
      expect(find.text('描边粗细'), findsOneWidget);
      expect(find.text('滚动穿越时长'), findsOneWidget);
      expect(find.text('弹幕行高'), findsOneWidget);
      expect(find.text('合并相同弹幕'), findsNothing);

      // 切到播放分区
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
      await tester.pump();
      expect(find.text('合并相同弹幕'), findsOneWidget);
      expect(find.text('时间校准'), findsOneWidget);
      expect(find.text('滚动弹幕'), findsOneWidget);
      expect(find.text('弹幕行高'), findsNothing);

      // 切回外观分区
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-appearance')));
      await tester.pump();
      expect(find.text('弹幕行高'), findsOneWidget);
    });

    testWidgets('外观分区滑杆与字号模式回调新字段', (tester) async {
      DanmakuSettings? latest;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (s) => latest = s,
          ),
        ),
      ));

      // 切到「固定字号」→ 默认固定字号 17；再拖字号滑杆到 24
      await tester.tap(find.text('固定字号'));
      await tester.pump();
      expect(latest?.fontSize, kDanmakuFontSizeDefault);
      final fontSlider = tester.widget<Slider>(
          find.byKey(const ValueKey('danmaku-slider-font-size')));
      fontSlider.onChanged!(24);
      await tester.pump();
      expect(latest?.fontSize, 24);

      // 切回「按源档位」→ 0（字号滑杆隐藏）
      await tester.tap(find.text('按源档位').last);
      await tester.pump();
      expect(latest?.fontSize, 0);
      expect(find.byKey(const ValueKey('danmaku-slider-font-size')),
          findsNothing);

      // 描边粗细 / 穿越时长 / 行高 滑杆
      tester
          .widget<Slider>(find.byKey(const ValueKey('danmaku-slider-border-width')))
          .onChanged!(2.5);
      await tester.pump();
      expect(latest?.borderWidth, 2.5);

      tester
          .widget<Slider>(find.byKey(const ValueKey('danmaku-slider-travel')))
          .onChanged!(2.0);
      await tester.pump();
      expect(latest?.travelSec, 2.0);

      tester
          .widget<Slider>(find.byKey(const ValueKey('danmaku-slider-line-height')))
          .onChanged!(2.0);
      await tester.pump();
      expect(latest?.lineHeightRatio, 2.0);
      expect(tester.takeException(), isNull);
    });
  });
}
