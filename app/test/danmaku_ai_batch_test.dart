// AI 批弹幕样式细化测试：
// - 字重 fontWeight（100~900 步进 100，默认 600 = 原 w600）
// - 彩色弹幕开关 colorEnabled（默认 true = 按弹幕自带 color；false = 白）
// - 顶/底弹幕停留时长 staySec（1.0~6.0 步进 0.5，默认 3.5 = 原 kDanmakuStaySec）
// 覆盖模型默认值 / 归一化 / copyWith / JSON 往返与脏值容错 / ==，
// overlay 默认渲染逐值不变 + 三项改动生效 + 倍速联动（staySec/speed），
// 设置面板三项控件存在与回调（含预览同步、窄屏 360dp 不溢出）。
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
  int color = 0xFFFFFFFF,
}) =>
    Danmaku(
      timeSec: timeSec,
      mode: mode,
      fontSize: fontSize,
      color: color,
      text: text,
    );

Widget _overlay({
  required List<Danmaku> list,
  DanmakuSettings settings = const DanmakuSettings(),
  int posMs = 0,
  double playbackSpeed = 1.0,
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
            playbackSpeed: playbackSpeed,
          ),
        ),
      ),
    );

void main() {
  group('DanmakuSettings AI 批字段（字重 / 彩色 / 停留时长）', () {
    test('默认值：fontWeight 600 / colorEnabled true / staySec 3.5（= 原写死值）', () {
      const s = DanmakuSettings();
      expect(s.fontWeight, 600);
      expect(s.fontWeight, kDanmakuFontWeightDefault);
      expect(s.colorEnabled, isTrue);
      expect(s.colorEnabled, kDanmakuColorEnabledDefault);
      expect(s.staySec, 3.5);
      expect(s.staySec, kDanmakuStaySecDefault);
      expect(s.staySec, kDanmakuStaySec, reason: '默认值 = overlay 常量 kDanmakuStaySec');
      // 常量补齐
      expect(kDanmakuFontWeightMin, 100);
      expect(kDanmakuFontWeightMax, 900);
      expect(kDanmakuFontWeightStep, 100);
      expect(kDanmakuStaySecMin, 1.0);
      expect(kDanmakuStaySecMax, 6.0);
      expect(kDanmakuStaySecStep, 0.5);
    });

    test('归一化：字重吸附百位档并 clamp 100~900；停留时长 clamp 1.0~6.0', () {
      expect(DanmakuSettings.normalizeFontWeight(100), 100);
      expect(DanmakuSettings.normalizeFontWeight(0), 100);
      expect(DanmakuSettings.normalizeFontWeight(-500), 100);
      expect(DanmakuSettings.normalizeFontWeight(600), 600);
      expect(DanmakuSettings.normalizeFontWeight(555), 600);
      expect(DanmakuSettings.normalizeFontWeight(950), 900);
      expect(DanmakuSettings.normalizeFontWeight(9999), 900);

      expect(DanmakuSettings.normalizeStaySec(0), kDanmakuStaySecMin);
      expect(DanmakuSettings.normalizeStaySec(-3), kDanmakuStaySecMin);
      expect(DanmakuSettings.normalizeStaySec(1), 1.0);
      expect(DanmakuSettings.normalizeStaySec(3.5), 3.5);
      expect(DanmakuSettings.normalizeStaySec(99), kDanmakuStaySecMax);
      expect(DanmakuSettings.normalizeStaySec(double.nan), 3.5);
      expect(DanmakuSettings.normalizeStaySec(double.infinity), 3.5);
    });

    test('copyWith：三项生效、不改保持默认、脏值自动收敛', () {
      const s = DanmakuSettings();
      final next = s.copyWith(fontWeight: 900, colorEnabled: false, staySec: 2.0);
      expect(next.fontWeight, 900);
      expect(next.colorEnabled, isFalse);
      expect(next.staySec, 2.0);
      expect(next == s, isFalse);
      // 不传保持默认
      final same = s.copyWith();
      expect(same.fontWeight, 600);
      expect(same.colorEnabled, isTrue);
      expect(same.staySec, 3.5);
      expect(same == s, isTrue);
      // 脏入参经归一化收敛
      expect(s.copyWith(fontWeight: 950).fontWeight, 900);
      expect(s.copyWith(fontWeight: 0).fontWeight, 100);
      expect(s.copyWith(staySec: 99).staySec, kDanmakuStaySecMax);
      expect(s.copyWith(staySec: double.nan).staySec, 3.5);
    });

    test('JSON roundtrip 保留三项；老数据缺字段回默认；脏值容错', () {
      const s = DanmakuSettings(
        fontWeight: 800,
        colorEnabled: false,
        staySec: 5.0,
      );
      final json = s.toJson();
      expect(json['fontWeight'], 800);
      expect(json['colorEnabled'], false);
      expect(json['staySec'], 5.0);
      final back = DanmakuSettings.fromJson(json);
      expect(back.fontWeight, 800);
      expect(back.colorEnabled, isFalse);
      expect(back.staySec, 5.0);
      expect(back == s, isTrue);

      // 老数据：缺字段 → 与默认渲染逐值一致（600 / true / 3.5）
      final old = DanmakuSettings.fromJson(const {});
      expect(old.fontWeight, kDanmakuFontWeightDefault);
      expect(old.colorEnabled, isTrue);
      expect(old.staySec, kDanmakuStaySecDefault);

      // 脏值：类型非法回默认，数字越界收敛
      final dirty = DanmakuSettings.fromJson(const {
        'fontWeight': 'bold',
        'colorEnabled': 'yes',
        'staySec': 'long',
      });
      expect(dirty.fontWeight, 600);
      expect(dirty.colorEnabled, isTrue);
      expect(dirty.staySec, 3.5);

      final clamped = DanmakuSettings.fromJson(const {
        'fontWeight': 9999,
        'colorEnabled': false,
        'staySec': 99,
      });
      expect(clamped.fontWeight, 900);
      expect(clamped.colorEnabled, isFalse);
      expect(clamped.staySec, kDanmakuStaySecMax);
    });

    test('== / hashCode 含三项；持久化 roundtrip', () async {
      const a = DanmakuSettings();
      expect(a == const DanmakuSettings(), isTrue);
      expect(a == const DanmakuSettings(fontWeight: 700), isFalse);
      expect(a == const DanmakuSettings(colorEnabled: false), isFalse);
      expect(a == const DanmakuSettings(staySec: 2.0), isFalse);
      expect(a.hashCode, const DanmakuSettings().hashCode);
      expect(a.hashCode,
          isNot(const DanmakuSettings(fontWeight: 700).hashCode));
      expect(a.toString(), contains('weight=w600'));
      expect(a.toString(), contains('stay=3.5s'));

      SharedPreferences.setMockInitialValues({});
      const saved = DanmakuSettings(
        fontWeight: 400,
        colorEnabled: false,
        staySec: 2.5,
      );
      await DanmakuSettingsStore.instance.save(saved);
      final loaded = await DanmakuSettingsStore.instance.get();
      expect(loaded.fontWeight, 400);
      expect(loaded.colorEnabled, isFalse);
      expect(loaded.staySec, 2.5);
    });

    test('danmakuFontWeightOf：100→w100 … 600→w600 … 900→w900；脏值收敛', () {
      expect(danmakuFontWeightOf(100), FontWeight.w100);
      expect(danmakuFontWeightOf(400), FontWeight.w400);
      expect(danmakuFontWeightOf(600), FontWeight.w600);
      expect(danmakuFontWeightOf(700), FontWeight.w700);
      expect(danmakuFontWeightOf(900), FontWeight.w900);
      expect(danmakuFontWeightOf(950), FontWeight.w900);
      expect(danmakuFontWeightOf(0), FontWeight.w100);
    });
  });

  group('DanmakuOverlay 三项设置生效（AI 批）', () {
    testWidgets('默认设置：w600 / 按弹幕自带颜色 / 顶底停留 3.5（与旧行为逐值一致）',
        (tester) async {
      final list = [
        _dm('滚动', timeSec: 0, color: 0xFFFF0000),
        _dm('顶部', timeSec: 0, mode: 5, color: 0xFF00FF00),
        _dm('底部', timeSec: 0, mode: 4, color: 0xFF0000FF),
      ];
      await tester.pumpWidget(_overlay(list: list));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      final weights = (st.debugActiveFontWeights as List).cast<FontWeight?>();
      final colors = (st.debugActiveColors as List).cast<Color?>();
      expect(weights, isNotEmpty);
      expect(weights.every((w) => w == FontWeight.w600), isTrue,
          reason: '默认字重 = 原写死的 FontWeight.w600');
      expect(colors, containsAll(<Color>[
        const Color(0xFFFF0000),
        const Color(0xFF00FF00),
        const Color(0xFF0000FF),
      ]), reason: '默认按弹幕自带 d.color 渲染');
      final stays = (st.debugActiveStaySecs as List).cast<double>();
      expect(stays, isNotEmpty);
      expect(stays.every((s) => s == 3.5), isTrue,
          reason: '顶/底弹幕默认停留 3.5s（= kDanmakuStaySec）；滚动弹幕占位同值未用');
      expect(st.debugLanesStaySec as double, closeTo(3.5, 1e-9));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('fontWeight=900 → 全部 w900；colorEnabled=false → 统一白色',
        (tester) async {
      final list = [
        _dm('滚动', timeSec: 0, color: 0xFFFF0000),
        _dm('顶部', timeSec: 0, mode: 5, color: 0xFF00FF00),
      ];
      await tester.pumpWidget(_overlay(
        list: list,
        settings: const DanmakuSettings(fontWeight: 900, colorEnabled: false),
      ));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      final weights = (st.debugActiveFontWeights as List).cast<FontWeight?>();
      final colors = (st.debugActiveColors as List).cast<Color?>();
      expect(weights, isNotEmpty);
      expect(weights.every((w) => w == FontWeight.w900), isTrue);
      expect(colors, isNotEmpty);
      expect(colors.every((c) => c == const Color(0xFFFFFFFF)), isTrue,
          reason: '关闭彩色弹幕后统一白色 0xFFFFFFFF');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('staySec=2.0 → 顶/底弹幕停留 2.0s、分配器登记 2.0（滚动仍用 travelSec）',
        (tester) async {
      final list = [_dm('顶部', timeSec: 0, mode: 5)];
      await tester.pumpWidget(_overlay(
        list: list,
        settings: const DanmakuSettings(staySec: 2.0),
      ));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      final stays = (st.debugActiveStaySecs as List).cast<double>();
      expect(stays, [2.0], reason: '顶/底弹幕停留时长取设置值 2.0，非默认 3.5');
      expect(st.debugLanesStaySec as double, closeTo(2.0, 1e-9));
      final lefts = (st.debugActiveLifeLefts as List).cast<double>();
      // 顶部弹幕已经开始倒计时（<2.0 且 >1.5），滚动弹幕 lifeLeft 恒 0
      expect(lefts.any((v) => v < 2.0 && v > 1.5), isTrue);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('倍速联动：staySec 2.0 + 倍速 2.0 → 停留 1.0；倍速变化更新分配器且不清屏',
        (tester) async {
      final list = [
        _dm('顶部', timeSec: 0, mode: 5),
        _dm('滚动', timeSec: 0),
      ];
      const settings = DanmakuSettings(staySec: 2.0);
      await tester.pumpWidget(_overlay(
        list: list,
        settings: settings,
        playbackSpeed: 2.0,
      ));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      dynamic st = tester.state(find.byType(DanmakuOverlay));
      var stays = (st.debugActiveStaySecs as List).cast<double>();
      expect(stays, contains(closeTo(1.0, 1e-9)),
          reason: '停留时长 = staySec / 倍速系数 = 2.0 / 2.0');
      expect(st.debugLanesStaySec as double, closeTo(1.0, 1e-9));

      // 运行中倍速变 4.0：不清屏（活跃弹幕仍在），分配器停留时长按新倍速 0.5
      final xBefore = st.debugActiveScrollX as double;
      await tester.pumpWidget(_overlay(
        list: list,
        settings: settings,
        playbackSpeed: 4.0,
      ));
      await tester.pump(const Duration(milliseconds: 20));
      st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveScrollX as double).isNaN, isFalse,
          reason: '倍速变化不清屏，在飞滚动弹幕仍在');
      expect(st.debugActiveScrollX as double, lessThan(xBefore),
          reason: '滚动弹幕继续向左推进');
      expect(st.debugLanesStaySec as double, closeTo(0.5, 1e-9));
      stays = (st.debugActiveStaySecs as List).cast<double>();
      expect(stays, contains(closeTo(1.0, 1e-9)),
          reason: '在飞弹幕保持各自登记时长，新发射按新倍速');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('设置热更新：改为 colorEnabled=false / fontWeight=900 / staySec=2.0 后清屏重载生效',
        (tester) async {
      final list = [
        _dm('顶部', timeSec: 0, mode: 5, color: 0xFFFF0000),
      ];
      await tester.pumpWidget(_overlay(list: list, posMs: 0));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      dynamic st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveColors as List).cast<Color?>(),
          contains(const Color(0xFFFF0000)));

      // 设置变更（新实例）→ 清屏重载：换成一条 timeSec=1.0 的顶部弹幕并保持在
      // 播放位置 1.0s（游标对齐后它会立即按新设置重新发射，旧颜色的活跃弹幕
      // 已被清掉）。
      final list2 = [_dm('顶部', timeSec: 1.0, mode: 5, color: 0xFFFF0000)];
      await tester.pumpWidget(_overlay(list: list2, posMs: 1000));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      await tester.pumpWidget(_overlay(
        list: list2,
        posMs: 1000,
        settings: const DanmakuSettings(
          fontWeight: 900,
          colorEnabled: false,
          staySec: 2.0,
        ),
      ));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 20));
      st = tester.state(find.byType(DanmakuOverlay));
      final weights = (st.debugActiveFontWeights as List).cast<FontWeight?>();
      final colors = (st.debugActiveColors as List).cast<Color?>();
      final stays = (st.debugActiveStaySecs as List).cast<double>();
      expect(weights, isNotEmpty);
      expect(weights.every((w) => w == FontWeight.w900), isTrue);
      expect(colors.every((c) => c == const Color(0xFFFFFFFF)), isTrue);
      expect(stays, contains(2.0));
      expect(st.debugLanesStaySec as double, closeTo(2.0, 1e-9));
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('DanmakuSettingsSheet 三项新控件（AI 批）', () {
    testWidgets('外观分区存在字重 / 彩色弹幕 / 顶底停留时长控件（含既有控件不丢）',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (_) {},
          ),
        ),
      ));
      expect(find.byKey(const ValueKey('danmaku-font-weight')), findsOneWidget);
      expect(find.text('字重'), findsOneWidget);
      expect(find.text('半粗 w600'), findsOneWidget);
      expect(find.byKey(const ValueKey('danmaku-color-enabled')),
          findsOneWidget);
      expect(find.text('彩色弹幕'), findsOneWidget);
      expect(find.byKey(const ValueKey('danmaku-stay-sec')), findsOneWidget);
      expect(find.text('顶/底停留时长'), findsOneWidget);
      expect(find.text('3.5 秒'), findsOneWidget);
      // 既有外观项仍在
      expect(find.text('显示区域'), findsOneWidget);
      expect(find.text('透明度'), findsOneWidget);
      expect(find.text('字号'), findsOneWidget);
      expect(find.text('描边粗细'), findsOneWidget);
      expect(find.text('滚动穿越时长'), findsOneWidget);
      expect(find.text('弹幕行高'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('滑杆 / 开关回调三项新字段', (tester) async {
      DanmakuSettings? latest;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (s) => latest = s,
          ),
        ),
      ));

      // 字重滑杆拖到 900
      tester
          .widget<Slider>(find.byKey(const ValueKey('danmaku-font-weight')))
          .onChanged!(900.0);
      await tester.pump();
      expect(latest?.fontWeight, 900);
      expect(find.text('黑体 w900'), findsOneWidget);

      // 字重滑杆到 400
      tester
          .widget<Slider>(find.byKey(const ValueKey('danmaku-font-weight')))
          .onChanged!(400.0);
      await tester.pump();
      expect(latest?.fontWeight, 400);
      expect(find.text('正常 w400'), findsOneWidget);

      // 彩色弹幕开关关闭
      tester
          .widget<SwitchListTile>(
              find.byKey(const ValueKey('danmaku-color-enabled')))
          .onChanged!(false);
      await tester.pump();
      expect(latest?.colorEnabled, isFalse);
      // 再打开
      tester
          .widget<SwitchListTile>(
              find.byKey(const ValueKey('danmaku-color-enabled')))
          .onChanged!(true);
      await tester.pump();
      expect(latest?.colorEnabled, isTrue);

      // 停留时长滑杆到 2.0
      tester
          .widget<Slider>(find.byKey(const ValueKey('danmaku-stay-sec')))
          .onChanged!(2.0);
      await tester.pump();
      expect(latest?.staySec, 2.0);
      expect(find.text('2.0 秒'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预览示例弹幕同步字重与彩色开关', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(
              fontWeight: 900,
              colorEnabled: false,
            ),
            onChanged: (_) {},
          ),
        ),
      ));
      final preview = tester.widget<Text>(
          find.text('示例弹幕：这就是 100% 的样子'));
      expect(preview.style?.fontWeight, FontWeight.w900);
      expect(preview.style?.color, const Color(0xFFFFFFFF));
      expect(tester.takeException(), isNull);
    });

    testWidgets('窄屏 360dp 布局不溢出', (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(),
            onChanged: (_) {},
          ),
        ),
      ));
      expect(find.byKey(const ValueKey('danmaku-font-weight')), findsOneWidget);
      // 滚动到底部也应在
      await tester.drag(find.byType(SingleChildScrollView),
          const Offset(0, -2000));
      await tester.pump();
      expect(find.byKey(const ValueKey('danmaku-stay-sec')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
