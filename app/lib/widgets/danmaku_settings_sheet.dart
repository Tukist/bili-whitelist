/// 弹幕设置面板（BottomSheet 内容，W 批重构为「外观 / 播放」两分区）：
/// - **外观**：显示区域、透明度、字号、字重、彩色弹幕开关、描边粗细、
///   滚动穿越时长、顶/底停留时长、弹幕行高；
/// - **播放**：屏蔽类型（滚动/顶部/底部）、合并相同弹幕、跟随倍速、
///   屏蔽关键词（含 `/正则/` 提示）、时间校准（±180s + 恢复同步）、热度曲线。
///
/// 自包含 StatefulWidget：内部持有编辑态，任何改动即时 [onChanged] 回传
/// 父层（播放页 setState 让渲染层生效 + 持久化）。父层通过 `showModalBottomSheet`
/// 挂载，外观与字幕设置面板同源（深色卡片）。
library;

import 'package:flutter/material.dart';

import '../models/danmaku_settings.dart';
import '../theme/app_tokens.dart';

/// 设置面板行内小标题样式（暗底上次级文字 = 白 54%）。
const TextStyle _kSectionTitleStyle =
    TextStyle(color: kPlayerOnDim, fontSize: 12);

/// 数值小字样式（滑杆右侧当前值）。
const TextStyle _kValueStyle = TextStyle(
  color: kPlayerOnDim,
  fontSize: 13,
  fontWeight: FontWeight.w600,
);

/// 说明小字样式。
const TextStyle _kHintStyle = TextStyle(color: kPlayerRule, fontSize: 11);

/// 字重档位中文名（下标 0~8 对应 w100..w900）。
const List<String> _kFontWeightNames = [
  '极细', '特细', '细体', '正常', '中等', '半粗', '粗体', '特粗', '黑体',
];

/// 字重展示文案：「档位名 w数字」（先吸附到合法百位档，如「半粗 w600」）。
String _fontWeightLabel(int weight) {
  final w = DanmakuSettings.normalizeFontWeight(weight);
  final idx =
      ((w - kDanmakuFontWeightMin) ~/ kDanmakuFontWeightStep).clamp(0, 8);
  return '${_kFontWeightNames[idx]} w$w';
}

/// 字重设置值 → Flutter FontWeight（w100..w900）。
FontWeight _fontWeightOf(int weight) {
  final w = DanmakuSettings.normalizeFontWeight(weight);
  return FontWeight.values[((w - kDanmakuFontWeightMin) ~/
          kDanmakuFontWeightStep)
      .clamp(0, FontWeight.values.length - 1)];
}

/// 时间偏移展示文案：0 → 已同步；正数 → 延后 MM:SS；负数 → 提前 MM:SS。
String _offsetLabel(double sec) {
  if (sec == 0) return '已同步';
  final abs = sec.abs().round();
  final mm = (abs ~/ 60).toString().padLeft(2, '0');
  final ss = (abs % 60).toString().padLeft(2, '0');
  return sec > 0 ? '延后 $mm:$ss' : '提前 $mm:$ss';
}

class DanmakuSettingsSheet extends StatefulWidget {
  /// 当前设置（父层持有的值，作为编辑起点）。
  final DanmakuSettings initial;

  /// 任何改动即时回调（父层负责 setState 应用到渲染层 + 保存持久化）。
  final ValueChanged<DanmakuSettings> onChanged;

  /// 「从弹弹play匹配弹幕…」入口回调（v2.97.0）。为 null 时不渲染这一行
  /// （直播页复用本面板，没有手动匹配弹幕的概念）；点按由宿主负责关面板并
  /// 打开匹配弹层。
  final VoidCallback? onMatchDandan;

  /// 「B站匹配弹幕…」入口回调（v2.99.0，AD 批）。为 null 时不渲染这一行；
  /// 点按由宿主负责关面板并打开 B 站按标题匹配弹层（不需要凭据）。
  final VoidCallback? onMatchBiliDm;

  const DanmakuSettingsSheet({
    super.key,
    required this.initial,
    required this.onChanged,
    this.onMatchDandan,
    this.onMatchBiliDm,
  });

  @override
  State<DanmakuSettingsSheet> createState() => _DanmakuSettingsSheetState();
}

class _DanmakuSettingsSheetState extends State<DanmakuSettingsSheet> {
  late DanmakuSettings _s = widget.initial;
  late final TextEditingController _wordCtrl = TextEditingController();

  /// 当前分区：0 = 外观，1 = 播放。
  int _tab = 0;

  @override
  void dispose() {
    _wordCtrl.dispose();
    super.dispose();
  }

  /// 编辑态变化 → 本地刷新 + 回传父层（父层同步渲染并持久化）。
  void _set(DanmakuSettings next) {
    setState(() => _s = next);
    widget.onChanged(next);
  }

  /// 添加屏蔽词（去空白；重复词由 normalizeWords 剔除）。
  void _addWord(String raw) {
    final word = raw.trim();
    if (word.isEmpty) return;
    final words = DanmakuSettings.normalizeWords([..._s.blockWords, word]);
    _wordCtrl.clear();
    _set(_s.copyWith(blockWords: words));
  }

  void _removeWord(String word) {
    _set(_s.copyWith(
      blockWords: DanmakuSettings.normalizeWords(
        _s.blockWords.where((w) => w != word),
      ),
    ));
  }

  /// 暗底滑杆（统一样式；value 先 clamp 防脏数据）。
  Widget _slider({
    Key? key,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String label,
    required ValueChanged<double> onChanged,
  }) {
    return Slider(
      key: key,
      value: value.clamp(min, max).toDouble(),
      min: min,
      max: max,
      divisions: divisions,
      activeColor: kPlayerOn,
      inactiveColor: kPlayerRule,
      label: label,
      onChanged: onChanged,
    );
  }

  /// 暗底开关行（统一样式）。
  Widget _switchTile({
    Key? key,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return SwitchListTile(
      key: key,
      dense: true,
      contentPadding: EdgeInsets.zero,
      activeTrackColor: kPlayerOn,
      title: Text(title, style: const TextStyle(color: kPlayerOn, fontSize: 15)),
      subtitle: Text(subtitle,
          style: const TextStyle(color: kPlayerOff, fontSize: 12)),
      value: value,
      onChanged: onChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Column(
              children: [
                const Center(
                  child: Text('弹幕设置',
                      style: TextStyle(color: kPlayerOn, fontSize: 14)),
                ),
                const SizedBox(height: 8),
                // 顶部分区：外观 / 播放（两段切换，长面板不再一路滑到底）
                SegmentedButton<int>(
                  key: const ValueKey('danmaku-settings-tabs'),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                      value: 0,
                      label: Text('外观',
                          key: ValueKey('danmaku-tab-appearance')),
                    ),
                    ButtonSegment(
                      value: 1,
                      label: Text('播放',
                          key: ValueKey('danmaku-tab-playback')),
                    ),
                  ],
                  selected: {_tab},
                  onSelectionChanged: (set) =>
                      setState(() => _tab = set.first),
                  style: SegmentedButton.styleFrom(
                    selectedBackgroundColor: kPlayerOn,
                    selectedForegroundColor: kMediaScrim,
                    foregroundColor: kPlayerOnDim,
                    side: const BorderSide(color: kPlayerRule),
                    textStyle: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w600),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          const Divider(height: 1),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children:
                    _tab == 0 ? _appearanceTab() : _playbackTab(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ==================== 外观分区 ====================

  List<Widget> _appearanceTab() {
    final fontLabel = _s.fontSize > 0
        ? '${_s.fontSize.round()} 像素'
        : '按源档位';
    return [
      // ---- 显示区域（v2.16.13）----
      Row(
        children: [
          const Text('显示区域', style: _kSectionTitleStyle),
          const Spacer(),
          Text('${_s.displayAreaPercent}%', style: _kValueStyle),
        ],
      ),
      _slider(
        value: _s.displayAreaPercent.toDouble(),
        min: kDanmakuDisplayAreaMin.toDouble(),
        max: kDanmakuDisplayAreaMax.toDouble(),
        divisions: (kDanmakuDisplayAreaMax - kDanmakuDisplayAreaMin) ~/
            kDanmakuDisplayAreaStep,
        label: '${_s.displayAreaPercent}%',
        onChanged: (v) => _set(_s.copyWith(displayAreaPercent: v.round())),
      ),
      const SizedBox(height: 2),
      const Text('弹幕只在屏幕上方 N% 高度内滚动，防飘到画面中下部妨碍观感'
          '（100% = 默认全屏带），设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 透明度 ----
      Row(
        children: [
          const Text('透明度', style: _kSectionTitleStyle),
          const Spacer(),
          Text('${(_s.opacity * 100).round()}%', style: _kValueStyle),
        ],
      ),
      _slider(
        value: _s.opacity,
        min: kDanmakuOpacityMin,
        max: kDanmakuOpacityMax,
        divisions: 16,
        label: '${(_s.opacity * 100).round()}%',
        onChanged: (v) => _set(_s.copyWith(opacity: v)),
      ),
      // 透明度实时预览（示例文本 + 全局系数透明度）
      Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 6),
        child: Opacity(
          opacity: _s.opacity,
          child: Container(
            alignment: Alignment.center,
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF3A3A3F),
              borderRadius: BorderRadius.circular(8),
            ),
            // 预览同步字重与彩色开关（AI 批）：彩色关 → 示例改用白色；
            // 字重按设置档位显形（透明度的 Opacity 包裹保持不变）。
            child: Text(
              '示例弹幕：这就是 100% 的样子',
              style: TextStyle(
                color: _s.colorEnabled
                    ? kPlayerOn
                    : const Color(0xFFFFFFFF),
                fontSize: 15,
                fontWeight: _fontWeightOf(_s.fontWeight),
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 2),
      const Text('透明度对全部弹幕生效（20%~100%），设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 字号（W 批）----
      Row(
        children: [
          const Text('字号', style: _kSectionTitleStyle),
          const Spacer(),
          Text(fontLabel, style: _kValueStyle),
        ],
      ),
      const SizedBox(height: 4),
      SegmentedButton<bool>(
        key: const ValueKey('danmaku-font-mode'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('按源档位')),
          ButtonSegment(value: true, label: Text('固定字号')),
        ],
        selected: {_s.fontSize > 0},
        onSelectionChanged: (set) {
          final fixed = set.first;
          _set(_s.copyWith(
            fontSize: fixed
                ? (_s.fontSize > 0 ? _s.fontSize : kDanmakuFontSizeDefault)
                : kDanmakuFontSizeAuto,
          ));
        },
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: kPlayerOn,
          selectedForegroundColor: kMediaScrim,
          foregroundColor: kPlayerOnDim,
          side: const BorderSide(color: kPlayerRule),
          textStyle: const TextStyle(fontSize: 12),
          visualDensity: VisualDensity.compact,
        ),
      ),
      if (_s.fontSize > 0)
        _slider(
          key: const ValueKey('danmaku-slider-font-size'),
          value: _s.fontSize,
          min: kDanmakuFontSizeMin,
          max: kDanmakuFontSizeMax,
          divisions: ((kDanmakuFontSizeMax - kDanmakuFontSizeMin) /
                  kDanmakuFontSizeStep)
              .round(),
          label: '${_s.fontSize.round()}px',
          onChanged: (v) => _set(_s.copyWith(fontSize: v.roundToDouble())),
        ),
      const SizedBox(height: 2),
      const Text('按源档位 = 每条弹幕沿用 B 站自带的字号档（普通 17px）；'
          '固定字号 = 所有弹幕统一大小，设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 字重（AI 批）----
      Row(
        children: [
          const Text('字重', style: _kSectionTitleStyle),
          const Spacer(),
          Text(_fontWeightLabel(_s.fontWeight), style: _kValueStyle),
        ],
      ),
      _slider(
        key: const ValueKey('danmaku-font-weight'),
        value: _s.fontWeight.toDouble(),
        min: kDanmakuFontWeightMin.toDouble(),
        max: kDanmakuFontWeightMax.toDouble(),
        divisions:
            (kDanmakuFontWeightMax - kDanmakuFontWeightMin) ~/
                kDanmakuFontWeightStep,
        label: _fontWeightLabel(_s.fontWeight),
        onChanged: (v) =>
            _set(_s.copyWith(fontWeight: (v / kDanmakuFontWeightStep).round() *
                kDanmakuFontWeightStep)),
      ),
      const SizedBox(height: 2),
      const Text('弹幕文字粗细（w100~w900，默认半粗 w600，步进一档），设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 彩色弹幕开关（AI 批）----
      _switchTile(
        key: const ValueKey('danmaku-color-enabled'),
        title: '彩色弹幕',
        subtitle: '关闭后所有弹幕统一显示为白色（默认开启）',
        value: _s.colorEnabled,
        onChanged: (v) => _set(_s.copyWith(colorEnabled: v)),
      ),
      const Divider(height: 20),
      // ---- 描边粗细（W 批）----
      Row(
        children: [
          const Text('描边粗细', style: _kSectionTitleStyle),
          const Spacer(),
          Text(_s.borderWidth.toStringAsFixed(1), style: _kValueStyle),
        ],
      ),
      _slider(
        key: const ValueKey('danmaku-slider-border-width'),
        value: _s.borderWidth,
        min: kDanmakuBorderWidthMin,
        max: kDanmakuBorderWidthMax,
        divisions: ((kDanmakuBorderWidthMax - kDanmakuBorderWidthMin) /
                kDanmakuBorderWidthStep)
            .round(),
        label: _s.borderWidth.toStringAsFixed(1),
        onChanged: (v) => _set(
            _s.copyWith(borderWidth: (v * 10).round() / 10.0)),
      ),
      const SizedBox(height: 2),
      const Text('弹幕文字外圈黑色描边的粗细（0.1~3.0，默认 1.0），设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 滚动穿越时长（W 批）----
      Row(
        children: [
          const Text('滚动穿越时长', style: _kSectionTitleStyle),
          const Spacer(),
          Text('${_s.travelSec.toStringAsFixed(1)} 秒', style: _kValueStyle),
        ],
      ),
      _slider(
        key: const ValueKey('danmaku-slider-travel'),
        value: _s.travelSec,
        min: kDanmakuTravelSecMin,
        max: kDanmakuTravelSecMax,
        divisions: ((kDanmakuTravelSecMax - kDanmakuTravelSecMin) /
                kDanmakuTravelSecStep)
            .round(),
        label: '${_s.travelSec.toStringAsFixed(1)} 秒',
        onChanged: (v) => _set(
            _s.copyWith(travelSec: (v * 2).round() / 2.0)),
      ),
      const SizedBox(height: 2),
      const Text('滚动弹幕从右飞进到完全离开屏幕的总时长（2~8 秒，默认 4 秒），'
          '设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 顶/底弹幕停留时长（AI 批）----
      Row(
        children: [
          const Text('顶/底停留时长', style: _kSectionTitleStyle),
          const Spacer(),
          Text('${_s.staySec.toStringAsFixed(1)} 秒', style: _kValueStyle),
        ],
      ),
      _slider(
        key: const ValueKey('danmaku-stay-sec'),
        value: _s.staySec,
        min: kDanmakuStaySecMin,
        max: kDanmakuStaySecMax,
        divisions: ((kDanmakuStaySecMax - kDanmakuStaySecMin) /
                kDanmakuStaySecStep)
            .round(),
        label: '${_s.staySec.toStringAsFixed(1)} 秒',
        onChanged: (v) => _set(
            _s.copyWith(staySec: (v * 2).round() / 2.0)),
      ),
      const SizedBox(height: 2),
      const Text('顶部/底部弹幕在屏上原地停留的总时长（1~6 秒，默认 3.5 秒）；'
          '上面的穿越时长只管滚动弹幕，设置自动保存',
          style: _kHintStyle),
      const Divider(height: 20),
      // ---- 弹幕行高（W 批）----
      Row(
        children: [
          const Text('弹幕行高', style: _kSectionTitleStyle),
          const Spacer(),
          Text('${_s.lineHeightRatio.toStringAsFixed(1)}×',
              style: _kValueStyle),
        ],
      ),
      _slider(
        key: const ValueKey('danmaku-slider-line-height'),
        value: _s.lineHeightRatio,
        min: kDanmakuLineHeightRatioMin,
        max: kDanmakuLineHeightRatioMax,
        divisions: ((kDanmakuLineHeightRatioMax -
                    kDanmakuLineHeightRatioMin) /
                kDanmakuLineHeightRatioStep)
            .round(),
        label: '${_s.lineHeightRatio.toStringAsFixed(1)}×',
        onChanged: (v) => _set(
            _s.copyWith(lineHeightRatio: ((v * 10).round() / 10.0))),
      ),
      const SizedBox(height: 2),
      const Text('行高 = 基准字号 × 系数（0~3，默认 1.6），同时决定同屏能排下多少条轨道，'
          '设置自动保存',
          style: _kHintStyle),
    ];
  }

  // ==================== 播放分区 ====================

  List<Widget> _playbackTab() {
    return [
      // ---- 屏蔽类型 ----
      const SizedBox(height: 4),
      _switchTile(
        title: '滚动弹幕',
        subtitle: '从右向左飞过（默认开启）',
        value: !_s.blockScroll,
        onChanged: (v) => _set(_s.copyWith(blockScroll: !v)),
      ),
      _switchTile(
        title: '顶部弹幕',
        subtitle: '固定在顶部居中停留（默认开启）',
        value: !_s.blockTop,
        onChanged: (v) => _set(_s.copyWith(blockTop: !v)),
      ),
      _switchTile(
        title: '底部弹幕',
        subtitle: '固定在底部居中停留（默认开启）',
        value: !_s.blockBottom,
        onChanged: (v) => _set(_s.copyWith(blockBottom: !v)),
      ),
      const Divider(height: 12),
      // ---- 弹幕来源（v2.97.0）：口径对照 Kazumi player_item.dart ----
      const Text('弹幕来源', style: _kSectionTitleStyle),
      const SizedBox(height: 2),
      _switchTile(
        key: const ValueKey('danmaku-source-bili'),
        title: 'BiliBili 来源',
        subtitle: '来源字段含 BiliBili（默认开启）',
        value: _s.sourceBili,
        onChanged: (v) => _set(_s.copyWith(sourceBili: v)),
      ),
      _switchTile(
        key: const ValueKey('danmaku-source-gamer'),
        title: 'Gamer 来源',
        subtitle: '来源字段含 Gamer（默认开启）',
        value: _s.sourceGamer,
        onChanged: (v) => _set(_s.copyWith(sourceGamer: v)),
      ),
      _switchTile(
        key: const ValueKey('danmaku-source-other'),
        title: '其它聚合来源',
        subtitle: '非 BiliBili / Gamer 的其它来源（默认开启）',
        value: _s.sourceOther,
        onChanged: (v) => _set(_s.copyWith(sourceOther: v)),
      ),
      // ---- 热度曲线（v2.61.0+）----
      // 文案压到 12 个非空白字符（页面里的开关文案上限 42）。
      _switchTile(
        title: '热度曲线',
        subtitle: '进度条上方显示弹幕密度高峰（默认开启）',
        value: _s.heatCurve,
        onChanged: (v) => _set(_s.copyWith(heatCurve: v)),
      ),
      _switchTile(
        title: '合并相同弹幕',
        subtitle: '短时间内相同内容合并为「原文 xN」（默认关闭）',
        value: _s.dedup,
        onChanged: (v) => _set(_s.copyWith(dedup: v)),
      ),
      _switchTile(
        title: '跟随倍速',
        subtitle: '弹幕滚动速度随播放倍速变化（默认开启）',
        value: _s.followSpeed,
        onChanged: (v) => _set(_s.copyWith(followSpeed: v)),
      ),
      // ---- 规则源自动匹配弹幕（AG 批）----
      _switchTile(
        key: const ValueKey('danmaku-auto-match'),
        title: '自动匹配弹幕（规则源）',
        subtitle: '用作品标题在 B 站搜同名视频取弹幕；配不准时不会应用，可手动匹配',
        value: _s.autoMatchDanmaku,
        onChanged: (v) => _set(_s.copyWith(autoMatchDanmaku: v)),
      ),
      const Divider(height: 12),
      // ---- 屏蔽关键词 ----
      const Text('屏蔽关键词', style: _kSectionTitleStyle),
      const SizedBox(height: 2),
      const Text('弹幕文本包含任一关键词即不显示（空词自动忽略）；'
          r'用 / / 包裹正则表达式（如 /^[0-9]+$/）',
          style: TextStyle(color: kPlayerOff, fontSize: 11)),
      const SizedBox(height: 8),
      if (_s.blockWords.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: Text('未添加屏蔽词',
              style: TextStyle(color: kPlayerRule, fontSize: 12)),
        )
      else
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final w in _s.blockWords)
              InputChip(
                label: Text(w,
                    style: const TextStyle(color: kPlayerOn, fontSize: 13)),
                backgroundColor: const Color(0xFF3A3A3F),
                deleteIconColor: kPlayerOnDim,
                side: BorderSide.none,
                visualDensity: VisualDensity.compact,
                onDeleted: () => _removeWord(w),
              ),
          ],
        ),
      const SizedBox(height: 8),
      TextField(
        controller: _wordCtrl,
        style: const TextStyle(color: kPlayerOn, fontSize: 14),
        cursorColor: kPlayerOn,
        decoration: InputDecoration(
          hintText: '输入要屏蔽的词，回车添加',
          hintStyle: const TextStyle(color: kPlayerOff, fontSize: 13),
          isDense: true,
          filled: true,
          fillColor: const Color(0xFF2A2A2E),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide.none,
          ),
        ),
        textInputAction: TextInputAction.done,
        onSubmitted: _addWord,
      ),
      const Divider(height: 20),
      // ---- 时间校准（P 批）----
      Row(
        children: [
          const Text('时间校准', style: _kSectionTitleStyle),
          const Spacer(),
          Text(_offsetLabel(_s.timeOffsetSec), style: _kValueStyle),
          const SizedBox(width: 4),
          TextButton(
            onPressed: _s.timeOffsetSec == 0
                ? null
                : () => _set(_s.copyWith(timeOffsetSec: 0)),
            style: TextButton.styleFrom(
              foregroundColor: kPlayerOn,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 30),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('恢复同步', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
      _slider(
        value: _s.timeOffsetSec,
        min: -kDanmakuTimeOffsetMax,
        max: kDanmakuTimeOffsetMax,
        divisions:
            (kDanmakuTimeOffsetMax * 2 / kDanmakuTimeOffsetStep).round(),
        label: _offsetLabel(_s.timeOffsetSec),
        onChanged: (v) => _set(_s.copyWith(
          timeOffsetSec:
              (v / kDanmakuTimeOffsetStep).round() * kDanmakuTimeOffsetStep,
        )),
      ),
      const SizedBox(height: 2),
      const Text('正数 = 弹幕延后出现，负数 = 提前（±180 秒，步进 10 秒），设置自动保存',
          style: _kHintStyle),
      if (widget.onMatchDandan != null) ...[
        const Divider(height: 20),
        // ---- 手动匹配（v2.97.0）：从弹弹play 搜番剧 → 选集 → 拉弹幕 ----
        ListTile(
          key: const ValueKey('danmaku-dandan-match'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(Icons.travel_explore, color: kPlayerOn, size: 20),
          title: const Text(
            '从弹弹play匹配弹幕…',
            style: TextStyle(color: kPlayerOn, fontSize: 14),
          ),
          subtitle: const Text(
            '搜索番剧 / 选集，给没有 B 站弹幕的视频补弹幕',
            style: TextStyle(color: kPlayerOff, fontSize: 12),
          ),
          onTap: widget.onMatchDandan,
        ),
      ],
      if (widget.onMatchBiliDm != null) ...[
        const Divider(height: 20),
        // ---- B站按标题匹配（v2.99.0，AD 批）：不需要凭据的第二个弹幕源 ----
        ListTile(
          key: const ValueKey('danmaku-bili-dm-match'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(Icons.travel_explore, color: kPlayerOn, size: 20),
          title: const Text(
            'B站匹配弹幕…',
            style: TextStyle(color: kPlayerOn, fontSize: 14),
          ),
          subtitle: const Text(
            '按番剧 / 影视标题搜 B 站条目，不需要凭据',
            style: TextStyle(color: kPlayerOff, fontSize: 12),
          ),
          onTap: widget.onMatchBiliDm,
        ),
      ],
    ];
  }
}
