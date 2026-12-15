// P 批弹幕能力测试：
// - 同文合并：normalizeDanmakuText / mergeDuplicateDanmaku（窗口、文本、字段保留）
// - DanmakuSettings 新字段：dedup / followSpeed / timeOffsetSec（默认、clamp、JSON）
// - 屏蔽词正则：/^\d+$/、非法正则降级字面量、既有 substring 不变
// - DanmakuOverlay 倍速联动：speed=2.0 位移约为 1.0 的两倍；改倍速不清屏；
//   默认 1.0 既有行为不变
// - DanmakuOverlay 时间偏移：+2s 延后、-2s 提前；游标与发射同口径
// - 设置面板：新开关/时间校准/正则提示存在且能回调
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/models/danmaku.dart';
import 'package:bili_whitelist_app/models/danmaku_settings.dart';
import 'package:bili_whitelist_app/widgets/danmaku_overlay.dart';
import 'package:bili_whitelist_app/widgets/danmaku_settings_sheet.dart';

Danmaku _dm(
  String text, {
  double timeSec = 1,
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
  required int posMs,
  DanmakuSettings settings = const DanmakuSettings(),
  double playbackSpeed = 1.0,
  bool playing = true,
}) =>
    MaterialApp(
      home: Center(
        child: SizedBox(
          width: 400,
          height: 800,
          child: DanmakuOverlay(
            danmaku: list,
            playing: playing,
            positionMs: posMs,
            settings: settings,
            playbackSpeed: playbackSpeed,
          ),
        ),
      ),
    );

void main() {
  group('normalizeDanmakuText', () {
    test('trim + 小写 + 全角转半角 + 去空白 + 仅保留单词/假名', () {
      expect(normalizeDanmakuText('  ＨＡＨＡ哈哈！！！ '), 'haha哈哈');
      expect(normalizeDanmakuText('a b\tc\n d'), 'abcd');
      expect(normalizeDanmakuText('Hello, World!'), 'helloworld');
      expect(normalizeDanmakuText('アニメ ひらがな'), 'アニメひらがな');
      // 标点/表情等被过滤；全角空格视为空白被去掉
      expect(normalizeDanmakuText('好\u3000的……😀'), '好的');
    });

    test('连续 ≥3 个相同字符压成 3 个，少于 3 个不动', () {
      expect(normalizeDanmakuText('666666'), '666');
      expect(normalizeDanmakuText('哈哈哈哈'), '哈哈哈');
      expect(normalizeDanmakuText('哈哈哈'), '哈哈哈');
      expect(normalizeDanmakuText('哈哈'), '哈哈');
      expect(normalizeDanmakuText('aabbbbc'), 'aabbbc');
    });
  });

  group('mergeDuplicateDanmaku', () {
    test('相邻时间差 ≤ 5s 合并：文本 原文 xN，timeSec 取组首', () {
      final list = [
        _dm('哈哈哈', timeSec: 1.0, mode: 5, color: 0xFF00FF00, fontSize: 36),
        _dm('哈哈哈', timeSec: 5.9, mode: 1, color: 0xFFFFFFFF, fontSize: 18),
      ];
      final out = mergeDuplicateDanmaku(list);
      expect(out, hasLength(1));
      expect(out.first.text, '哈哈哈 x2');
      expect(out.first.timeSec, 1.0);
      // 保留第一条的 mode/color/fontSize（不强转顶部白色）
      expect(out.first.mode, 5);
      expect(out.first.color, 0xFF00FF00);
      expect(out.first.fontSize, 36);
    });

    test('相邻 4.9s 合并 / 5.1s 分开', () {
      final merged = mergeDuplicateDanmaku([
        _dm('ah', timeSec: 1.0),
        _dm('ah', timeSec: 5.9), // 4.9s ≤ 5 → 合一
      ]);
      expect(merged, hasLength(1));
      expect(merged.first.text, 'ah x2');

      final separate = mergeDuplicateDanmaku([
        _dm('ah', timeSec: 1.0),
        _dm('ah', timeSec: 6.1), // 5.1s > 5 → 分开
      ]);
      expect(separate, hasLength(2));
      expect(separate.map((d) => d.text), ['ah', 'ah']);
    });

    test('归一化相同但原文不同的也合并（以组首原文为准）', () {
      final out = mergeDuplicateDanmaku([
        _dm('ＨＡＨＡ', timeSec: 2.0),
        _dm('haha', timeSec: 4.0),
        _dm('ha ha', timeSec: 6.0),
      ]);
      expect(out, hasLength(1));
      expect(out.first.text, 'ＨＡＨＡ x3');
      expect(out.first.timeSec, 2.0);
    });

    test('链式分组（相邻差 ≤5s 归一组）且结果按时间升序', () {
      final out = mergeDuplicateDanmaku([
        _dm('666', timeSec: 0),
        _dm('666', timeSec: 4),
        _dm('666', timeSec: 8),
        _dm('别的', timeSec: 2),
      ]);
      expect(out.map((d) => d.text).toList(), ['666 x3', '别的']);
      expect(out[0].timeSec, 0);
      expect(out[1].timeSec, 2);
    });

    test('单条 / 空列表 / 归一化为空的弹幕不合并', () {
      expect(mergeDuplicateDanmaku(const []), isEmpty);
      expect(mergeDuplicateDanmaku([_dm('唯一')]), hasLength(1));
      final out = mergeDuplicateDanmaku([
        _dm('！！！', timeSec: 1),
        _dm('！！！', timeSec: 2),
      ]);
      expect(out, hasLength(2), reason: '归一化为空（纯符号）各自保留');
    });
  });

  group('DanmakuSettings 新字段', () {
    test('默认值：dedup=false、followSpeed=true、timeOffsetSec=0', () {
      const s = DanmakuSettings();
      expect(s.dedup, isFalse);
      expect(s.followSpeed, isTrue);
      expect(s.timeOffsetSec, 0);
    });

    test('copyWith：字段生效 + 时间偏移 clamp ±180 + 非有限值归 0', () {
      const s = DanmakuSettings();
      expect(s.copyWith(dedup: true).dedup, isTrue);
      expect(s.copyWith(followSpeed: false).followSpeed, isFalse);
      expect(s.copyWith(timeOffsetSec: 30).timeOffsetSec, 30);
      expect(s.copyWith(timeOffsetSec: 999).timeOffsetSec, 180);
      expect(s.copyWith(timeOffsetSec: -999).timeOffsetSec, -180);
      expect(s.copyWith(timeOffsetSec: double.nan).timeOffsetSec, 0);
      // 不改字段 → 保持
      expect(s.copyWith().dedup, isFalse);
      expect(s.copyWith().followSpeed, isTrue);
      expect(s.copyWith().timeOffsetSec, 0);
    });

    test('JSON roundtrip 保留新字段', () {
      const s = DanmakuSettings(
        dedup: true,
        followSpeed: false,
        timeOffsetSec: -20,
      );
      final back = DanmakuSettings.fromJson(s.toJson());
      expect(back.dedup, isTrue);
      expect(back.followSpeed, isFalse);
      expect(back.timeOffsetSec, -20);
      expect(s.toJson()['dedup'], isTrue);
      expect(s.toJson()['followSpeed'], isFalse);
      expect(s.toJson()['timeOffsetSec'], -20);
    });

    test('fromJson 容错：老数据缺字段走默认，脏值回退/clamp', () {
      final old = DanmakuSettings.fromJson(const {});
      expect(old.dedup, isFalse);
      expect(old.followSpeed, isTrue);
      expect(old.timeOffsetSec, 0);
      final dirty = DanmakuSettings.fromJson(const {
        'dedup': 'yes',
        'followSpeed': 1,
        'timeOffsetSec': 999,
      });
      expect(dirty.dedup, isFalse);
      expect(dirty.followSpeed, isTrue);
      expect(dirty.timeOffsetSec, kDanmakuTimeOffsetMax);
      final badNum = DanmakuSettings.fromJson(const {'timeOffsetSec': 'abc'});
      expect(badNum.timeOffsetSec, 0);
    });

    test('== / hashCode 包含新字段', () {
      const a = DanmakuSettings();
      const b = DanmakuSettings();
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == const DanmakuSettings(dedup: true), isFalse);
      expect(a == const DanmakuSettings(followSpeed: false), isFalse);
      expect(a == const DanmakuSettings(timeOffsetSec: 10), isFalse);
    });
  });

  group('屏蔽词正则', () {
    test(r'/^\d+$/ 命中 123 不命中 a1', () {
      const s = DanmakuSettings(blockWords: [r'/^\d+$/']);
      expect(s.isTextBlocked('123'), isTrue);
      expect(s.isTextBlocked('a1'), isFalse);
      expect(s.isTextBlocked('12a'), isFalse);
    });

    test('非法正则 /[a/ 不抛，降级成字面量匹配', () {
      const s = DanmakuSettings(blockWords: ['/[a/']);
      expect(() => s.isTextBlocked('abc'), returnsNormally);
      expect(s.isTextBlocked('前缀/[a/后缀'), isTrue);
      expect(s.isTextBlocked('前缀[a后缀'), isFalse);
    });

    test('正则与字面量混用，既有 substring 行为不变（大小写不敏感）', () {
      const s = DanmakuSettings(blockWords: ['awsl', r'/^[0-9]+$/']);
      expect(s.isTextBlocked('AWSL'), isTrue);
      expect(s.isTextBlocked('999'), isTrue);
      expect(s.isTextBlocked('完全无关'), isFalse);
    });

    test('超长模式（>64）不走正则，降级字面量', () {
      final longPattern = '/${List.filled(65, 'a').join()}/';
      final s = DanmakuSettings(blockWords: [longPattern]);
      expect(danmakuBlockWordRegex(longPattern), isNull);
      expect(s.isTextBlocked('前缀$longPattern后缀'), isTrue);
      expect(s.isTextBlocked('aaaa'), isFalse);
    });
  });

  group('DanmakuOverlay 倍速联动', () {
    /// 量出同一份弹幕在给定倍速下 1 秒内的 x 位移。
    Future<double> measure(WidgetTester tester, double speed) async {
      final list = [_dm('倍速测试', timeSec: 0)];
      await tester.pumpWidget(_overlay(list: list, posMs: 0, playbackSpeed: speed));
      await tester.pump(const Duration(milliseconds: 16)); // 布局 + 首次发射
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      final x0 = st.debugActiveScrollX as double;
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 20)); // 1.0s
      }
      final x1 = st.debugActiveScrollX as double;
      expect(x1.isNaN, isFalse, reason: '1 秒内仍在屏上（太快会出屏）');
      await tester.pumpWidget(const SizedBox());
      return x0 - x1;
    }

    testWidgets('speed=2.0 时 2s 内 x 位移约为 speed=1.0 的 2 倍', (tester) async {
      final d1 = await measure(tester, 1.0);
      final d2 = await measure(tester, 2.0);
      expect(d1, greaterThan(0));
      expect(d2, closeTo(d1 * 2, d1 * 0.05),
          reason: '滚动穿越时长运行时除以倍速：位移严格按倍速放大');
    });

    testWidgets('倍速变化无需清屏：在飞弹幕保留并继续移动', (tester) async {
      final list = [_dm('不清屏', timeSec: 0)];
      await tester.pumpWidget(_overlay(list: list, posMs: 0, playbackSpeed: 1.0));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 100));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveScrollYs as List).length, 1);
      final before = st.debugActiveScrollX as double;

      // 切到 2x：数据/设置实例不变 → 不走清屏分支
      await tester.pumpWidget(_overlay(list: list, posMs: 0, playbackSpeed: 2.0));
      await tester.pump(const Duration(milliseconds: 16));
      expect((st.debugActiveScrollYs as List).length, 1,
          reason: '改倍速不应清掉在飞弹幕');
      final after = st.debugActiveScrollX as double;
      expect(after, lessThan(before));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('默认 1.0 时位移与既有节奏一致（1s 位移 = 屏宽+文本宽 / 4）',
        (tester) async {
      final list = [_dm('基准', timeSec: 0)];
      await tester.pumpWidget(_overlay(list: list, posMs: 0));
      await tester.pump(const Duration(milliseconds: 16));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      final x0 = st.debugActiveScrollX as double;
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final x1 = st.debugActiveScrollX as double;
      // 速度按 kDanmakuTravelSec（4.0）算：1s 位移 ≈ 总行程的四分之一
      // （屏宽 400 + 文本宽约 30~80），落在 100~130 区间即可验证常量口径
      expect(x0 - x1, inInclusiveRange(100, 130));
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('DanmakuOverlay 时间偏移', () {
    testWidgets('offset=+2：timeSec=5 的弹幕在 position=7s 才发', (tester) async {
      final list = [_dm('偏移', timeSec: 5)];
      const settings = DanmakuSettings(timeOffsetSec: 2);
      // 挂载在 5s：按 5-2=3s 对齐游标 → 未到 5s 不发射
      await tester.pumpWidget(_overlay(list: list, posMs: 5000, settings: settings));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveScrollYs as List), isEmpty,
          reason: 'position=5s 时有效时间 3s，5s 的弹幕还不该出现');

      // 推到 7s（小步推 2s 内不触发清屏）：有效时间 5s → 发射
      await tester.pumpWidget(_overlay(list: list, posMs: 7000, settings: settings));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      expect((st.debugActiveScrollYs as List).length, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('offset=-2：timeSec=5 的弹幕在 position=3s 就发', (tester) async {
      final list = [_dm('提前', timeSec: 5)];
      const settings = DanmakuSettings(timeOffsetSec: -2);
      // 挂载就在 3s：有效时间 3-(-2)=5s → 游标对齐到 5s 条目且立即发射
      await tester.pumpWidget(_overlay(list: list, posMs: 3000, settings: settings));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      final dynamic st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveScrollYs as List).length, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('改偏移走 settings 变更分支清屏重载', (tester) async {
      final list = [_dm('重载', timeSec: 5)];
      await tester.pumpWidget(_overlay(
        list: list,
        posMs: 3000,
        settings: const DanmakuSettings(),
      ));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      dynamic st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveScrollYs as List), isEmpty); // 3s 未到 5s

      // 设置换新实例（偏移 -2）→ didUpdateWidget 清屏重载并按新口径立即发射
      await tester.pumpWidget(_overlay(
        list: list,
        posMs: 3000,
        settings: const DanmakuSettings(timeOffsetSec: -2),
      ));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 200));
      st = tester.state(find.byType(DanmakuOverlay));
      expect((st.debugActiveScrollYs as List).length, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('DanmakuSettingsSheet 新控件', () {
    testWidgets('展示合并/跟随倍速/时间校准/正则提示，改动能回调', (tester) async {
      DanmakuSettings? latest;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DanmakuSettingsSheet(
            initial: const DanmakuSettings(timeOffsetSec: 30),
            onChanged: (s) => latest = s,
          ),
        ),
      ));
      // W 批起面板分「外观 / 播放」两分区：这些项在「播放」分区里，
      // 先切到该分区再断言（旧断言逐条保留）。
      await tester.tap(find.byKey(const ValueKey('danmaku-tab-playback')));
      await tester.pump();
      expect(find.text('合并相同弹幕'), findsOneWidget);
      expect(find.text('跟随倍速'), findsOneWidget);
      expect(find.text('时间校准'), findsOneWidget);
      expect(find.text('延后 00:30'), findsOneWidget);
      expect(find.text('恢复同步'), findsOneWidget);
      expect(find.textContaining('用 / / 包裹正则表达式'), findsOneWidget);

      // 开「合并相同弹幕」
      await tester.ensureVisible(find.text('合并相同弹幕'));
      await tester.tap(find.text('合并相同弹幕'));
      await tester.pump();
      expect(latest?.dedup, isTrue);

      // 关「跟随倍速」
      await tester.ensureVisible(find.text('跟随倍速'));
      await tester.tap(find.text('跟随倍速'));
      await tester.pump();
      expect(latest?.followSpeed, isFalse);

      // 恢复同步 → 偏移归 0
      await tester.ensureVisible(find.text('恢复同步'));
      await tester.tap(find.text('恢复同步'));
      await tester.pump();
      expect(latest?.timeOffsetSec, 0);
      expect(find.text('已同步'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
