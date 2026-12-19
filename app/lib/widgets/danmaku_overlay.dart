/// 播放页弹幕渲染层：随时间发射弹幕并在视频画面上滚动/停留。
///
/// 设计要点（编码员权衡，v2.16.3 → v2.16.6 演进，v2.16.11 修复滚动连续性）：
/// - **驱动**：内部 Ticker 每帧推进（60fps 平滑滚动）。父层每 500ms 轮询
///   getPosition 后把最新 [positionMs] 传进来（复用字幕进度节奏，弹幕发射
///   粒度 500ms 足够）。只有弹幕层存在（开启且有数据）才运行，关闭时
///   整个 widget 不构建 → 无任何开销。
/// - **滚动连续性（v2.16.11 修复，根因）**：CustomPainter 挂在每帧通知的
///   repaint listenable 上（外层 RepaintBoundary 隔离，只重绘本层不 rebuild）
///   ——**推进的每一帧都落屏**。旧版只在"发射帧" setState 触发重绘：两批
///   弹幕之间（可达父层 500ms 轮询间隔）弹幕位置在变但画面不刷新，等到下
///   一次 setState 才一次性"跳"一段 → 视觉卡顿/跳跃/时快时慢。另外：
///   - **时间基准**：帧间隙 > [kDanmakuGapResetSec]（切后台/引擎停摆恢复）
///     视为长时间无帧 → 重置基准、本帧不推进（位置不跳，原地继续）；
///     播放暂停（playing=false）每帧仍在更新基准 → 恢复瞬间 dt 不跳变。
///   - **发射节奏**：按真实时间累计"发射信用"（速率 [kDanmakuSpawnRatePerSec]，
///     封顶 [kDanmakuSpawnCreditMax]），seek/卡顿积压的密集窗口不再一次性
///     扎堆补发，按信用摊到后续帧逐个进入。
/// - **平滑（v2.16.6）**：位置推进严格按帧间时间差 dt（浮点秒）驱动，
///   dt 钳制在 [maxDtSec] 内——普通掉帧（<=100ms）弹幕不跳变（大步长会显得
///   "生硬"），只按真实流逝时间平滑追平。发射循环每帧有预算上限，密集弹幕
///   分散到后续帧逐个进入（避免单帧集中布局 TextPainter 掉帧）。滚动弹幕
///   尾缘被屏幕左缘裁剪消失、右缘屏外入场，天然无闪烁。
/// - **真碰撞分层（v2.16.6）**：不再 round-robin，改用 [DanmakuLanes]
///   轨道分配器——滚动弹幕每条轨道只记录"最后一条"的尾缘/速率，新弹幕
///   按追尾时间判定（O(1)），同轨追不上才进入；轨道全忙 → 丢弃（计丢弃
///   数）。顶部/底部各自维护纵向行堆叠（停留期间占行，取最上空闲行），
///   行全忙 → 丢弃。高密度下优先不叠字（宁可丢几条）。
/// - **屏蔽（v2.16.6）**：发射前按 [settings] 过滤（屏蔽词 substring /
///   屏蔽类型）；设置变更（新实例）→ 清活跃并按当前播放位置重载，即时生效。
/// - **显示区域（v2.16.13）**：[settings.displayAreaPercent]（10%~100%）把
///   弹幕带等比压缩到屏幕上方该比例高度内（顶锚/底缘同乘比例，轨道数按
///   缩放后带高换算）——弹幕不再飘到画面中下部；100% 与旧版锚点位置逐
///   像素一致。区域/屏蔽/透明度任一设置变化都走「新实例 → 清屏重载」，
///   区域调小即时清屏按新区域重排。
/// - **顶/底与滚动纵坐标可重叠（v2.16.13 显示区域后的布局调整）**：顶锚
///   以下不再分区避让——滚动轨道**占满整条可用带**（轨道数不再被顶部
///   3 行 / 底部 2 行挤占：区域 30% 由 3 条回到 ~8 条，弹幕量不再被过度
///   挤压）；顶部弹幕显示在带顶（行 i 的 y = 顶锚 + i×行高）、底部弹幕
///   显示在带底（行 i 的 y = 底缘 − i×行高 − 文本高），与滚动轨道可
///   纵坐标重叠。各自**内部**仍互不叠：滚动按轨道追尾碰撞、顶部行堆叠 /
///   底部行堆叠（顶行满 / 底行满 → 丢弃），所有弹幕 y 不出显示区域。
/// - **透明度（v2.16.6）**：[settings.opacity]（20%~100%）乘到绘制 alpha；
///   顶部/底部弹幕带 0.15s 淡入 + 0.4s 淡出（透明度为 1 时零额外开销）。
/// - **绘制**：CustomPaint + 缓存 TextPainter（发射时 layout 一次，每帧只
///   paint），避免每帧重建排版；文本带黑色阴影保证白/亮弹幕可读。
/// - **发射游标永远对齐当前播放位置（v2.16.24 修复开关重开补发）**：弹幕层
///   挂载/重建（开关重开、拉取完成晚于播放推进、切集恢复进度）与 seek/恢复
///   进度 >3s 跳变/设置变更，统一把发射游标对齐到「首个 timeSec ≥ 当前播放
///   位置」的弹幕（[danmakuCursorAt]，纯函数可单测）——播放位置严格已过的
///   弹幕不再发射（**不补发开头**），从当前位置之后继续；seek 后退按新
///   位置重算（越过的时间窗重新发射，B 站同语义）。位置 0 等价于从头开始。
///   跳变检测在 didUpdateWidget（>3s 清屏），重开属新建 State（initState 对齐），
///   父层无需额外通知。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show Ticker;

import '../models/danmaku.dart';
import '../models/danmaku_lanes.dart';
import '../models/danmaku_settings.dart';

/// 滚动弹幕从出现到完全出左屏的总时长（秒）——可按观感调整（可配置点）。
/// v2.16.6 由 5.0 收紧到 4.0：原 5s 视觉偏"拖"，调快后更接近 B 站节奏。
/// W 批起用户可在设置面板调 [DanmakuSettings.travelSec]（2~8s），
/// 这里保留默认值，默认设置下行为与改动前逐值一致。
const double kDanmakuTravelSec = 4.0;

/// 顶部/底部弹幕停留时长默认值（秒）。AI 批起用户可在设置面板调
/// [DanmakuSettings.staySec]（1~6s，默认 3.5 = 本常量），保留此常量作为默认值
/// 锚点（既有测试与默认设置下渲染逐值一致）。
const double kDanmakuStaySec = 3.5;

/// 顶部/底部弹幕淡入时长（秒）。
const double kDanmakuFadeInSec = 0.15;

/// 顶部/底部弹幕淡出时长（秒，临近停留结束时渐变透明）。
const double kDanmakuFadeOutSec = 0.4;

/// 单帧 dt 钳制上限（秒）：掉帧超过该值不跳位置，按上限推进平滑恢复。
const double kMaxDanmakuDtSec = 0.05;

/// 帧间隙超过该值视为「长时间无帧」（切后台/引擎停摆/大卡顿恢复）——重置
/// 时间基准、本帧不推进（弹幕原地继续），防止恢复瞬间按钳制上限大步"跳进"。
const double kDanmakuGapResetSec = 0.1;

/// 弹幕发射信用速率（条/秒）：发射按**真实流逝时间**累计信用，弹幕到达率
/// 超过该速率时（seek 密集窗口/卡顿积压）超出部分摊平到后续帧逐帧进入，
/// 避免掉帧恢复后一次性扎堆补发（视觉"涌出一堆"）。正常密度（几秒一条）
/// 信用始终充足，不受影响。
const double kDanmakuSpawnRatePerSec = 40;

/// 发射信用瞬时上限（条）：突发时单帧最多连发的余额（再多也按速率摊平）。
const double kDanmakuSpawnCreditMax = 4;

/// 把帧间真实 dt（秒）平滑为弹幕推进用的 dt（纯逻辑，可单测）：
/// - 超过 [kDanmakuGapResetSec]（切后台/暂停恢复等长时间无帧）→ 返回 0，
///   调用方重置时间基准、本帧不推进——弹幕位置不跳，直接从原地继续；
/// - 普通掉帧 → 钳制到 [kMaxDanmakuDtSec]，不产生肉眼可见的大步长；
/// - 正常帧（<= 上限）→ 原样返回（按真实流逝推进，无累积漂移）。
double danmakuSmoothDt(double dt) {
  if (dt > kDanmakuGapResetSec) return 0;
  return math.min(dt, kMaxDanmakuDtSec);
}

/// 发射信用在真实流逝 [dt]（秒，建议传已平滑值）后的余额：
/// `credit + dt × 速率`，封顶 [kDanmakuSpawnCreditMax]。
/// 大间隙帧 dt=0 → 信用不涨 → 恢复帧不会因积压而一口气补发多条。
double danmakuCreditAfter(double credit, double dt) => math.min(
    credit + dt * kDanmakuSpawnRatePerSec, kDanmakuSpawnCreditMax);

/// 倍速联动系数上下限（防极端倍速把弹幕甩飞/钉死）。
const double kDanmakuSpeedScaleMin = 0.25;
const double kDanmakuSpeedScaleMax = 4.0;

/// 把播放倍速换算为弹幕速度系数（纯逻辑，可单测）：非法值（≤0 / NaN /
/// 无穷）回 1.0；其余 clamp 到 0.25~4.0。1.0 → 1.0（既有行为逐值不变）。
double danmakuPlaybackScale(double playbackSpeed) {
  if (playbackSpeed.isNaN ||
      playbackSpeed.isInfinite ||
      playbackSpeed <= 0) {
    return 1.0;
  }
  return playbackSpeed
      .clamp(kDanmakuSpeedScaleMin, kDanmakuSpeedScaleMax)
      .toDouble();
}

/// 把设置里的字重（100~900）换算为 Flutter [FontWeight]（w100..w900，下标
/// 0~8）。先按 [DanmakuSettings.normalizeFontWeight] 吸附到合法档位再取下标，
/// 脏值也不会越界；默认 600 → [FontWeight.w600]（与旧实现写死值一致）。
FontWeight danmakuFontWeightOf(int raw) {
  final idx = ((DanmakuSettings.normalizeFontWeight(raw) -
              kDanmakuFontWeightMin) ~/
          kDanmakuFontWeightStep)
      .clamp(0, FontWeight.values.length - 1);
  return FontWeight.values[idx];
}

/// 发射游标对齐纯函数：在**按 [Danmaku.timeSec] 升序**的 [list] 中找首个
/// `timeSec >= posSec`（当前播放秒）的下标——发射游标应指向它。播放位置
/// **严格已过**的弹幕（timeSec < posSec）不再发射；恰在当前时刻的保留
/// （与发射口 `timeSec <= posSec` 自洽：位置推进到该秒时正常发射，0 秒弹幕
/// 在从头播放时不被误跳过）。作用场景：
/// - 弹幕层（重）挂载（开关重开/切集恢复进度/拉取完成晚于播放推进）→ 游标
///   按当前播放位置初始化，**不补发开头弹幕**（v2.16.24 修复主 bug）；
/// - seek/恢复进度跳变清屏后复位 → 前进跳过已看段，后退则从新位置起重新
///   发射（可重放后退越过的时间窗，与 B 站一致）；
/// - 设置变更（屏蔽/透明度/区域）清屏重载 → 不重放已播弹幕。
/// 位置 0（从头播放）→ 0（正常从开头发射）；posSec 已越到末尾 → 列表长度
/// （无未发弹幕）；空表 → 0。复杂度 O(log n)（二分；升序由
/// [parseDanmakuXml] 排序保证，缓存/各调用方均保持该序）。
int danmakuCursorAt(List<Danmaku> list, double posSec) {
  var lo = 0;
  var hi = list.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (list[mid].timeSec < posSec) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// 弹幕带（显示区域内）纵向几何锚点（见 _ensureLayout）：
/// - 顶锚 = 屏高 × [_topAreaRatio] × 区域比：滚动轨道 0 与顶部弹幕行 0 的
///   公共起始 y（不再为顶/底预留独立带，三类可纵坐标重叠）；
/// - 可用带高 = 屏高 × [_usableAreaRatio] × 区域比：滚动轨道占满整条带；
/// - 底缘 = min(屏高 × [_bottomAreaRatio] × 区域比, 屏高×区域比 − 底行数×
///   行高)：底部弹幕堆叠的下缘（行 0 文本底边贴此；极小区域自动上提到
///   区域下界内，底部弹幕不越出显示区域）。
const double _topAreaRatio = 0.12;
const double _usableAreaRatio = 0.7;
const double _bottomAreaRatio = 0.82;

/// 顶部/底部弹幕各自保留的行数（纵向堆叠层数；行内满 → 丢弃该条）。
const int _topLaneCount = 3;
const int _bottomLaneCount = 2;

/// 滚动轨道数上限（防超大屏算出离谱多的轨道）。
const int _maxScrollLanes = 60;

/// 由「弹幕可用带高」换算滚动轨道数（纯逻辑，可单测）：
/// 带高 = 屏高 × [_usableAreaRatio] × displayAreaPercent/100。
/// 总可切行 = floor(带高 / 行高)——**不再扣除顶部/底部固定行**：滚动轨道
/// 占满整条带，与顶部/底部弹幕纵坐标可重叠（各自内部仍不叠，见文件头
/// 「顶/底与滚动纵坐标可重叠」）。保底 1 条（区域过小也至少 1 条滚动轨），
/// 封顶 [_maxScrollLanes]。
/// 例：屏高 1080、行高 27、区域 30% → 带高 ≈ 226.8px → **8 条滚动轨**
/// （改动前 8−3−2 = 3 条——小区域弹幕量被顶/底固定行过度挤压，本次修复）；
/// 区域 100% 时 756/27 → 28 条（改动前 23 条）。
int danmakuScrollLaneCount(double areaHeightPx, double laneH) {
  return (areaHeightPx / laneH).floor().clamp(1, _maxScrollLanes);
}

/// 顶部弹幕行 [row]（0 = 最顶行）文本顶部 y（纯逻辑，可单测）：
/// 顶锚 + row×行高——行 0 显示在显示区域最顶，逐行向下堆叠。
double danmakuTopTextY(double topAnchorY, int row, double laneH) =>
    topAnchorY + row * laneH;

/// 底部弹幕行 [row]（0 = 最底行）文本顶部 y（纯逻辑，可单测）：
/// 底缘 − row×行高 − 文本高——行 0 文本底边恰好贴底缘，行号越大越往上
/// 堆叠；与顶部/滚动弹幕可重叠，但底行之间互不叠。
double danmakuBottomTextY(
        double bottomEdgeY, int row, double laneH, double textHeight) =>
    bottomEdgeY - row * laneH - textHeight;

/// 单帧发射预算：密集弹幕（时间点重合/轮询补齐）分散到后续帧逐个进入，
/// 避免单帧集中 layout 文本掉帧（帧率稳定的关键）。
const int _maxSpawnPerFrame = 12;

/// 屏幕活跃弹幕上限（溢出保护：再密也只保留这么多，防极端数据掉帧）。
const int _maxActiveCount = 80;
const int _trimActiveCount = 60;

/// 一条正在屏幕上运动的弹幕。
class _ActiveDanmaku {
  final Danmaku danmaku;

  /// 已 layout 的文本（发射时排版一次，之后每帧只 paint）。
  final TextPainter painter;

  /// 当前横向偏移（滚动弹幕：右缘起点 x=屏宽+间隙，递减到 -textW 移除；
  /// 顶部/底部弹幕：x 为居中的左缘，不移动）。
  double x;

  /// 所处轨道（已换算为顶部 y 坐标；滚动/顶部弹幕 y 固定）。
  final double y;

  /// 滚动弹幕速度 px/s（向左为负；滚动弹幕才用）。
  final double vx;

  /// 滚动弹幕速率（正数，供轨道分配器登记；滚动弹幕才用）。
  final double speed;

  /// 顶部/底部弹幕剩余停留秒数（滚动弹幕恒 0）。
  double lifeLeft;

  /// 本条顶部/底部弹幕的总停留时长（秒，随倍速缩放；淡入淡出按它算
  /// 已停留时间）。滚动弹幕不用。
  final double staySec;

  _ActiveDanmaku({
    required this.danmaku,
    required this.painter,
    required this.x,
    required this.y,
    this.vx = 0,
    this.speed = 0,
    this.lifeLeft = 0,
    this.staySec = kDanmakuStaySec,
  });

  /// 是否已移出屏幕左缘（文本尾部出屏）。
  bool get scrolledOff => danmaku.isScroll && x <= -painter.width;

  /// 是否停留时间到（顶部/底部）。
  bool get stayOver => !danmaku.isScroll && lifeLeft <= 0;

  /// 顶部/底部淡入淡出系数：出现 0.15s 渐显、结束前 0.4s 渐隐。
  /// 滚动弹幕恒 1（由屏幕边缘裁剪自然进出，无需淡变）。
  double get stayFadeAlpha {
    if (danmaku.isScroll) return 1;
    final stayed = staySec - lifeLeft;
    final fadeIn = (stayed / kDanmakuFadeInSec).clamp(0.0, 1.0);
    final fadeOut = lifeLeft < kDanmakuFadeOutSec
        ? (lifeLeft / kDanmakuFadeOutSec).clamp(0.0, 1.0)
        : 1.0;
    return math.min(fadeIn, fadeOut);
  }

  void dispose() => painter.dispose();
}

/// 弹幕渲染层 widget（父层负责开启时才构建）。
class DanmakuOverlay extends StatefulWidget {
  /// 当前视频全量弹幕（**已按 timeSec 升序**，切集时父层换新 List 实例）。
  final List<Danmaku> danmaku;

  /// 是否播放中（false=暂停，冻结弹幕不推进）。
  final bool playing;

  /// 最新播放位置（毫秒，父层 500ms 轮询刷新）。
  final int positionMs;

  /// 弹幕显示设置（屏蔽词/屏蔽类型/透明度/显示区域）。设置值变化 → 父层传
  /// **新实例**（copyWith），本层感知后清活跃按当前位置重载（即时生效）。
  final DanmakuSettings settings;

  /// 播放倍速（默认 1.0）：滚动速度与顶/底停留时间按它同比例缩放（系数
  /// clamp 到 0.25~4.0）。1.0 时行为与未加此参数前逐值一致；运行中改值
  /// 无需清屏（在飞的弹幕保持各自速率，新发射的按新倍速）。
  final double playbackSpeed;

  const DanmakuOverlay({
    super.key,
    required this.danmaku,
    required this.playing,
    required this.positionMs,
    this.settings = const DanmakuSettings(),
    this.playbackSpeed = 1.0,
  });

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;

  /// 每帧重绘信号：CustomPainter 挂在它上面（见 [build]），tick 推进位置后
  /// `value++` → 仅重绘本层（markNeedsPaint，不 rebuild widget 树）。
  /// 弹幕滚动连续的关键：**位置推进的每一帧都必须落到屏幕**，而不是只在
  /// 发射/父层 500ms 刷新时才 paint（旧实现导致弹幕"走 500ms 跳一次"）。
  final ValueNotifier<int> _repaint = ValueNotifier<int>(0);

  /// 发射时间信用（条，浮点）：每帧按真实 dt × 速率累计，>= 1 才允许发射
  /// 一条并扣 1。初始给满——播放开始即可按正常节奏发射，不引入延迟。
  double _spawnCredit = kDanmakuSpawnCreditMax;

  /// 已发射但还在屏幕上的弹幕。
  final List<_ActiveDanmaku> _active = [];

  /// 发射游标：danmaku 列表中下一个待发射下标。
  int _cursor = 0;

  /// 上一次父层传入的播放位置（用于检测 seek/恢复进度的跳变）。
  int _lastPosMs = 0;

  /// 统计（供 debugPrint 周期日志与模拟器 logcat 实测佐证）。
  int _spawnCount = 0; // 实际发射条数
  int _blockedCount = 0; // 被屏蔽条数（词/类型）
  int _lastLogSec = 0;
  // 帧节奏统计（2s 日志周期内累计，打印后清零）：
  int _statFrames = 0; // 参与推进的帧数
  double _statDtSum = 0; // 推进 dt 累计（秒）
  double _statDtMax = 0; // 推进 dt 峰值（秒）
  int _statRepaint = 0; // 本周期内重绘请求次数（= _repaint.value 增量）

  /// 轨道分配器（布局时按屏尺寸创建）。
  DanmakuLanes? _lanes;

  /// 轨道布局待重算标记：首次/切集/旋转全屏后置 true，_onTick 发射前检查。
  bool _needRelayout = true;

  /// 弹幕速度系数（由 [DanmakuOverlay.playbackSpeed] 换算并 clamp）。
  double get _speedScale => danmakuPlaybackScale(widget.playbackSpeed);

  /// 发射判定用的视频时间（秒）：统一口径 = 播放位置 − 时间偏移。
  /// 正偏移 = 弹幕延后出现；[_reset] 的游标二分与 `_onTick` 的发射都走
  /// 这一个入口，避免两处口径不一致。
  double get _emitPosSec =>
      widget.positionMs / 1000.0 - widget.settings.timeOffsetSec;

  // 布局参数（首次 layout 时按屏尺寸计算一次，旋转/全屏切换会带尺寸
  // 变化 → 用 _needRelayout 检测是否需要重算）。
  double _laneH = 27; // 单轨道行高（px）
  double _topAnchorY = 0; // 顶锚：顶部弹幕行 0 与滚动轨道 0 的公共起始 y
  double _bottomEdgeY = 0; // 底缘：底部弹幕堆叠的下缘（行 0 文本底边贴此）
  Size? _layoutSize; // 最近一次布局的尺寸（build 时发现变化 → 置重算标记）

  @override
  void initState() {
    super.initState();
    _lastPosMs = widget.positionMs;
    _ticker = createTicker(_onTick)..start();
    // 游标初值对齐当前播放位置：弹幕层可能挂在播放中段（开关重开/切集恢复
    // 进度/拉取完成晚于播放推进）——从当前时刻之后的弹幕开始发射，不补发
    // 开头已播过的弹幕（v2.16.24 修复「关弹幕再开 → 大量补发开头」）。
    _reset();
  }

  @override
  void didUpdateWidget(DanmakuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 倍速变化：不清屏，只更新顶/底行停留时长口径（新发射的弹幕按新倍速；
    // 轨道分配器复用同一实例，已占用行的剩余时间自然按旧口径走完）。
    if (oldWidget.playbackSpeed != widget.playbackSpeed) {
      // 停留时长口径 = 设置值（默认 kDanmakuStaySec=3.5）÷ 倍速系数（AI 批起
      // 可由用户调 1~6s；默认设置下与原 kDanmakuStaySec / scale 逐值一致）。
      _lanes?.staySec = widget.settings.staySec / _speedScale;
    }
    // 切集/换数据：父层换新 List 实例 → 清屏并按当前播放位置重排游标
    // （位置为 0 时等价于旧行为「从头发射」；中段恢复进度则跳过已播段）。
    if (!identical(oldWidget.danmaku, widget.danmaku)) {
      _reset();
      _needRelayout = true;
      _lastPosMs = widget.positionMs;
      return;
    }
    // 设置变化（父层改动屏蔽词/屏蔽类型/透明度/显示区域/字号/行高等 →
    // copyWith 新实例）：清活跃 + 游标对齐当前播放位置重载，让屏蔽即时生效
    // （在屏残留立即移除，且不重放已播弹幕）。**影响布局的字段还要重算布局**
    // （显示区域 → 轨道数/锚点；字号/行高系数 → 行高与轨道数）——否则改动
    // 不生效，直到下次旋转/切集才重排。
    if (!identical(oldWidget.settings, widget.settings)) {
      debugPrint('[danmaku] 设置变更 -> ${widget.settings}，清屏重载');
      if (oldWidget.settings.displayAreaPercent !=
          widget.settings.displayAreaPercent) {
        _needRelayout = true;
        debugPrint('[danmaku] 显示区域 ${oldWidget.settings.displayAreaPercent}%'
            ' -> ${widget.settings.displayAreaPercent}%，标记重算布局');
      }
      // 字重变化同样标记重算布局（AI 批）：字重影响文本宽度 → 滚动穿越距离
      // 与轨道追尾判定随之变化，按新设置重排一次更稳妥（与字号/行高同口径）。
      if (oldWidget.settings.fontSize != widget.settings.fontSize ||
          oldWidget.settings.lineHeightRatio !=
              widget.settings.lineHeightRatio ||
          oldWidget.settings.fontWeight != widget.settings.fontWeight) {
        _needRelayout = true;
        debugPrint('[danmaku] 字号/行高/字重 '
            '${oldWidget.settings.fontSize}/${oldWidget.settings.lineHeightRatio}'
            '/w${oldWidget.settings.fontWeight}'
            ' -> ${widget.settings.fontSize}/${widget.settings.lineHeightRatio}'
            '/w${widget.settings.fontWeight}，标记重算布局');
      }
      // 顶/底停留时长变化（AI 批）：轨道分配器复用同一实例，必须同步更新
      // 它的 staySec（否则新发射的顶/底弹幕仍按旧停留占行/计淡出）；在飞
      // 弹幕已被下方 _reset() 清空，新发射按新时长走。默认值不变时无影响。
      // 彩色开关变化同样由下方 _reset() 清屏，之后新发射的弹幕按新颜色绘制
      // （已发射的弹幕 TextPainter 已缓存颜色，逐条改色不现实 → 清屏重载）。
      if (oldWidget.settings.staySec != widget.settings.staySec) {
        _lanes?.staySec = widget.settings.staySec / _speedScale;
        debugPrint('[danmaku] 顶/底停留时长 ${oldWidget.settings.staySec}s'
            ' -> ${widget.settings.staySec}s（倍速系数 $_speedScale）');
      }
      _reset();
      _lastPosMs = widget.positionMs;
    } else {
      // seek / 恢复进度等位置大跳变（>3s）：清活跃 + 游标对齐到新位置，
      // 不补发跳过的弹幕（前进跳过、后退重放该时间窗）；普通播放推进
      // （两帧差 <=500ms）不受影响。
      final delta = (widget.positionMs - _lastPosMs).abs();
      if (delta > 3000) {
        _reset();
      }
      _lastPosMs = widget.positionMs;
    }
  }

  /// 清空活跃弹幕（并释放 TextPainter），把发射游标对齐到「首个 timeSec >=
  /// 当前播放位置」的弹幕（[danmakuCursorAt]）——严格已播过的不补发：
  /// 开关重开/后挂载不重放开头、seek 前进跳过已看段、设置变更清屏不重放；
  /// seek 后退则按新位置重算（后退越过的时间窗重新发射）。初始/每次复位
  /// 统一走这里；播放位置 0 时等价于从头发射。弹幕层重挂载由 initState
  /// 触发（不走 didUpdateWidget 的 seek 检测，位置对齐逻辑天然覆盖重开）。
  void _reset() {
    for (final a in _active) {
      a.dispose();
    }
    _active.clear();
    _cursor = danmakuCursorAt(widget.danmaku, _emitPosSec);
    if (_cursor > 0) {
      debugPrint('[danmaku] 游标对齐 pos=${widget.positionMs}ms → '
          'cursor=$_cursor/${widget.danmaku.length}（跳过已播弹幕，不补发）');
    }
  }

  /// 屏幕尺寸变化（旋转/全屏）后重算布局与轨道分配器。
  void _ensureLayout(Size size) {
    if (!_needRelayout) return;
    _needRelayout = false;
    final w = size.width;
    final h = size.height;
    // 行高：基准字号（固定字号优先，否则按普通档 25→17px）× 行高系数。
    // 默认（自动 + 1.6）逐值等于旧实现 `danmakuDisplayFontSize(25) * 1.6`；
    // 系数可调到 0，保底 1px 防除零（轨道数换算不会炸）。
    final baseFont = widget.settings.fontSize > 0
        ? widget.settings.fontSize
        : danmakuDisplayFontSize(25).toDouble();
    _laneH = math.max(1.0, baseFont * widget.settings.lineHeightRatio);
    // 显示区域 + 三类重叠布局（本次调整，语义见文件头）：
    // - 顶锚/底缘随 displayAreaPercent 等比缩放（100% = 旧版 0.12h~0.82h
    //   带锚点位置，逐像素一致）；
    // - 滚动轨道**占满整条带**（不再扣除顶部 3 / 底部 2 行），与顶/底弹幕
    //   纵坐标可重叠——区域调小不再把滚动轨挤到只剩 1~2 条；
    // - 顶部弹幕从顶锚向下堆叠（行 i y = 顶锚 + i×行高），底部弹幕从底缘
    //   向上堆叠（行 i y = 底缘 − i×行高 − 文本高），各自内部仍不叠。
    final ratio = widget.settings.displayAreaPercent / 100.0;
    final areaH = h * _usableAreaRatio * ratio; // 可用带高（px，滚动轨占满）
    final scrollLanes = danmakuScrollLaneCount(areaH, _laneH);
    _topAnchorY = h * _topAreaRatio * ratio;
    // 底缘：比例缩放锚 与「区域下界 − 底部 2 行高」取小——极小区域下底缘
    // 上提，保证底部弹幕堆叠不越出区域下界（100% 时取缩放锚，与旧版一致）。
    _bottomEdgeY = math.min(
      h * _bottomAreaRatio * ratio,
      h * ratio - _bottomLaneCount * _laneH,
    );
    _lanes = DanmakuLanes(
      screenWidth: w,
      entryGap: 10,
      scrollLanes: scrollLanes,
      topLanes: _topLaneCount,
      bottomLanes: _bottomLaneCount,
      // 顶/底停留时长取设置值（AI 批；默认 3.5 = kDanmakuStaySec），除以倍速
      // 系数做倍速联动。
      staySec: widget.settings.staySec / _speedScale,
    );
    // 布局日志：区域 + 轨道数 + 纵向范围（供模拟器实测断言「区域 N% →
    // 所有弹幕 y 落在 0 ~ 屏高×N/100 内；滚动轨道占满可用带」）。
    final scrollEndY = _topAnchorY + scrollLanes * _laneH;
    debugPrint('[danmaku] 布局: 屏 ${w.round()}x${h.round()} 行高 '
        '${_laneH.round()} 区域 ${widget.settings.displayAreaPercent}%'
        '（带高 ${areaH.round()}px/区域下界 ${(h * ratio).round()}px）'
        ' 滚动轨道 $scrollLanes 顶 $_topLaneCount 底 $_bottomLaneCount'
        ' | 顶锚 ${_topAnchorY.round()}px、滚动止 ${scrollEndY.round()}px、'
        '底缘 ${_bottomEdgeY.round()}px（限制比 '
        '${(_bottomEdgeY / h * 100).toStringAsFixed(1)}%）');
  }

  /// 滚动轨道 [i] 的顶部 y：与顶部弹幕行共用顶锚——滚动与顶部弹幕
  /// 纵坐标可重叠（第 1-2 轨与顶部行 0-1 同带）。
  double _scrollLaneY(int i) => danmakuTopTextY(_topAnchorY, i, _laneH);

  /// 顶部弹幕行 [i]（0 = 最顶行）文本顶部 y（顶锚起逐行向下堆叠）。
  double _topLaneY(int i) => danmakuTopTextY(_topAnchorY, i, _laneH);

  /// 底部弹幕行 [i]（0 = 最底行）文本顶部 y：按实际排版文本高
  /// [textHeight] 贴底缘向上堆叠（行 0 文本底边恰好落在 [_bottomEdgeY]）。
  double _bottomLaneY(int i, double textHeight) =>
      danmakuBottomTextY(_bottomEdgeY, i, _laneH, textHeight);

  /// 安全读取当前布局尺寸：Ticker 帧回调在每帧 drawFrame（layout）之前执行，
  /// mount 后首帧回调时 render object 尚未 layout——此时 `context.size` 在
  /// debug 下抛 assert（"has not been through layout"）并终止 Ticker 调度。
  /// 这里显式用 [RenderBox.hasSize] 判定，layout 完成前返回 null（该帧跳过
  /// 布局/发射，下一帧补上），不抛异常。
  Size? get _currentSize {
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize) return ro.size;
    return null;
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    // 尺寸变化检测（旋转/全屏切换）：发现变化 → 置重算标记，本帧起用新布局轨道。
    final curSize = _currentSize;
    if (curSize != null && _layoutSize != curSize) {
      _layoutSize = curSize;
      _needRelayout = true;
    }
    var dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;
    if (!widget.playing) return; // 暂停：冻结弹幕（dt 不累计）
    if (widget.danmaku.isEmpty && _active.isEmpty) return;
    // 平滑推进量：
    // - 长时间无帧（切后台/引擎停摆恢复，dt > 100ms）→ 本帧不推进（弹幕
    //   原地继续，位置不跳），暂停/切后台恢复瞬间不会"大步跳进"；
    // - 普通掉帧（<=100ms）→ 钳制到单帧位移上限平滑恢复，不做大步补偿。
    dt = danmakuSmoothDt(dt);

    // 1) 推进已有活跃弹幕（浮点 dt 精确位移）
    final hadActive = _active.isNotEmpty; // 推进前是否屏上有弹幕（出屏清空也要重绘）
    for (final a in _active) {
      if (a.danmaku.isScroll) {
        a.x += a.vx * dt; // vx 为负：向左
      } else {
        a.lifeLeft -= dt;
      }
    }
    _active.removeWhere((a) {
      final gone = a.scrolledOff || a.stayOver;
      if (gone) {
        a.dispose();
      }
      return gone;
    });

    // 2) 轨道分配器同步推进（腾空已出屏轨道/已停留完的行）
    _lanes?.advance(dt);

    // 3) 发射 timeSec <= 当前播放位置的弹幕（时间信用 + 单帧硬预算双限，
    //    余量下帧按真实时间继续补）
    //    先按本帧真实流逝累计发射信用；大间隙帧 dt=0 → 不涨 → 恢复帧不会
    //    因积压（seek 密集窗口/卡顿掉队）而一次性扎堆补发。
    _spawnCredit = danmakuCreditAfter(_spawnCredit, dt);
    var changed = false;
    final size = _currentSize;
    if (size != null && size != Size.zero && _cursor < widget.danmaku.length) {
      _ensureLayout(size);
      final posSec = _emitPosSec;
      var budget = _maxSpawnPerFrame;
      final list = widget.danmaku;
      while (_cursor < list.length && budget > 0) {
        final d = list[_cursor];
        if (d.timeSec > posSec) break; // 未到时间，停（后续帧继续）
        if (_spawnCredit < 1) break; // 信用不足：停，余量按真实时间摊入后续帧
        _cursor++;
        if (widget.settings.shouldBlock(d)) {
          _blockedCount++; // 屏蔽命中：不显示（游标已越过，不重发）
          changed = true;
          continue; // 屏蔽不进屏、无绘制成本，不消耗信用
        }
        _spawnCredit -= 1;
        budget--;
        if (_spawn(d, size)) {
          _spawnCount++;
          changed = true;
        }
      }
    }
    // 每帧重绘驱动：只要本帧开始时屏上有活跃弹幕（在移动/停留淡变）、当前
    // 仍有活跃、或本帧有增删，就请求重绘一次——CustomPainter 挂在 [_repaint]
    // 上，只 markNeedsPaint 本层（RepaintBoundary 隔离），不 rebuild widget
    // 树。旧实现只在发射帧 setState：两批弹幕之间（可达父层 500ms positionMs
    // 轮询间隔）弹幕位置在变但画面不刷新，恢复刷新时一次性"跳"一段——
    // 卡顿/跳跃/时快时慢的主因。
    if (hadActive || _active.isNotEmpty || changed) {
      _repaint.value++; // ValueNotifier：触发 CustomPainter 重绘本层
      _statRepaint++;
    }
    // 帧节奏统计：dt 为推进量（<=50ms 平滑后）；均值≈16ms + 重绘请求
    // ≈60/s → 弹幕滚动连续 60fps（logcat 取证：绘制请求频率 = 推进频率）。
    _statFrames++;
    _statDtSum += dt;
    if (dt > _statDtMax) _statDtMax = dt;
    // 弹幕活动日志（每 ~2s 一次，供模拟器 logcat 实测佐证渲染层在发射）
    final nowSec = elapsed.inSeconds;
    if (nowSec != _lastLogSec && (_spawnCount > 0 || _blockedCount > 0)) {
      _lastLogSec = nowSec;
      _logStats();
    }
  }

  /// 测试探针：当前第一条活跃滚动弹幕的 x（无滚动活跃时为 NaN）——供
  /// widget 测试断言"逐帧推进 / 大间隙重置不跳变 / 暂停冻结"。
  @visibleForTesting
  double get debugActiveScrollX {
    for (final a in _active) {
      if (a.danmaku.isScroll) return a.x;
    }
    return double.nan;
  }

  /// 测试探针：布局结果——滚动轨道数 / 行高 / 顶锚 / 底缘（供小显示区域
  /// 「滚动轨占满带、顶/底不再避让」语义测试断言）。
  @visibleForTesting
  int get debugLayoutScrollLanes => _lanes?.scrollLanes ?? 0;

  /// 测试探针：当前活跃弹幕实际排版字号（W 批字号设置生效断言）。
  @visibleForTesting
  List<double> get debugActiveFontSizes => [
        for (final a in _active)
          if (a.painter.text is TextSpan)
            (a.painter.text! as TextSpan).style?.fontSize ?? double.nan
          else
            double.nan,
      ];

  /// 测试探针：当前活跃弹幕实际字重（AI 批字重设置生效断言）。
  @visibleForTesting
  List<FontWeight?> get debugActiveFontWeights => [
        for (final a in _active)
          if (a.painter.text is TextSpan)
            (a.painter.text! as TextSpan).style?.fontWeight
          else
            null,
      ];

  /// 测试探针：当前活跃弹幕实际绘制颜色（AI 批彩色开关断言）。
  @visibleForTesting
  List<Color?> get debugActiveColors => [
        for (final a in _active)
          if (a.painter.text is TextSpan)
            (a.painter.text! as TextSpan).style?.color
          else
            null,
      ];

  /// 测试探针：当前活跃弹幕的总停留时长（秒，已按倍速缩放；滚动弹幕为
  /// 默认占位值 3.5 未使用）+ 剩余停留秒数（AI 批停留时长断言）。
  @visibleForTesting
  List<double> get debugActiveStaySecs =>
      [for (final a in _active) a.staySec];

  @visibleForTesting
  List<double> get debugActiveLifeLefts =>
      [for (final a in _active) a.lifeLeft];

  /// 测试探针：轨道分配器当前登记的停留时长（秒，含倍速缩放）。
  @visibleForTesting
  double get debugLanesStaySec => _lanes?.staySec ?? double.nan;

  /// 测试探针：第一条活跃弹幕阴影描边偏移量（W 批描边粗细生效断言）。
  @visibleForTesting
  double get debugActiveShadowDx {
    for (final a in _active) {
      final text = a.painter.text;
      if (text is TextSpan) {
        final shadows = text.style?.shadows;
        if (shadows != null && shadows.isNotEmpty) {
          return shadows.first.offset.dx;
        }
      }
    }
    return double.nan;
  }

  /// 测试探针：丢弃/发射计数（供小显示区域重叠语义测试断言「三类互不挤占」）。
  @visibleForTesting
  int get debugScrollDropped => _lanes?.scrollDropped ?? 0;

  @visibleForTesting
  int get debugTopDropped => _lanes?.topDropped ?? 0;

  @visibleForTesting
  int get debugBottomDropped => _lanes?.bottomDropped ?? 0;

  @visibleForTesting
  double get debugLayoutLaneH => _laneH;

  @visibleForTesting
  double get debugLayoutTopAnchorY => _topAnchorY;

  @visibleForTesting
  double get debugLayoutBottomEdgeY => _bottomEdgeY;

  /// 测试探针：当前活跃弹幕的顶部 y，按类型分组（供断言「小区域三类共存 /
  /// 各自内部不叠 / y 不越显示区域」）。
  @visibleForTesting
  List<double> get debugActiveScrollYs =>
      [for (final a in _active) if (a.danmaku.isScroll) a.y];

  @visibleForTesting
  List<double> get debugActiveTopYs =>
      [for (final a in _active) if (a.danmaku.isTop) a.y];

  @visibleForTesting
  List<double> get debugActiveBottomYs =>
      [for (final a in _active) if (a.danmaku.isBottom) a.y];

  /// 周期日志：发射/屏蔽/丢弃计数 + 活跃 vs 轨道数（实测断言依据：
  /// 滚动弹幕逐轨前后不追尾 → 同屏活跃滚动数 <= 轨道数即无叠字；
  /// 丢弃计数 > 0 说明高密度片段在靠丢弹幕保不叠）。
  void _logStats() {
    final lanes = _lanes;
    final activeScroll = _active.where((a) => a.danmaku.isScroll).length;
    final activeStatic = _active.length - activeScroll;
    final avgDtMs =
        _statFrames == 0 ? 0.0 : (_statDtSum / _statFrames) * 1000;
    debugPrint('[danmaku] 发射 $_spawnCount 屏蔽 $_blockedCount '
        '丢(滚动)${lanes?.scrollDropped ?? 0} '
        '丢(顶/底)${(lanes?.topDropped ?? 0) + (lanes?.bottomDropped ?? 0)} · '
        '屏上 滚$activeScroll/静$activeStatic · '
        '滚动轨道 用${lanes?.busyScrollLanes ?? 0}/共${lanes?.scrollLanes ?? 0}'
        ' · pos=${widget.positionMs}ms '
        'cursor=$_cursor/${widget.danmaku.length} · '
        '帧$_statFrames 均${avgDtMs.round()}ms 峰${(_statDtMax * 1000).round()}ms '
        '重绘$_statRepaint');
    _statFrames = 0;
    _statDtSum = 0;
    _statDtMax = 0;
    _statRepaint = 0;
  }

  /// 发射一条弹幕：经轨道分配器落轨/落行；无可用轨道（打满）→ 丢弃并
  /// 计数（计数在 [DanmakuLanes] 内部），返回 false。文本宽度在此布局
  /// 一次并缓存 TextPainter。
  bool _spawn(Danmaku d, Size size) {
    final lanes = _lanes;
    // 字号：固定字号（fontSize > 0）压过源档位映射；默认 0 走旧映射。
    final fontSize = widget.settings.fontSize > 0
        ? widget.settings.fontSize
        : danmakuDisplayFontSize(d.fontSize).toDouble();
    // 描边粗细：四向阴影偏移量 = borderWidth；默认 1.0 与旧四向阴影逐值一致。
    final bw = widget.settings.borderWidth;
    // 字重（AI 批）：设置 100~900 → FontWeight.values 下标 0~8（w100..w900）；
    // 默认 600 → w600，与旧实现写死的 FontWeight.w600 逐值一致。
    final fontWeight = danmakuFontWeightOf(widget.settings.fontWeight);
    // 彩色弹幕（AI 批）：默认按弹幕自带 color 渲染；关闭后统一白色
    // （0xFFFFFFFF，与旧实现默认白色弹幕观感一致）。
    final textColor = widget.settings.colorEnabled
        ? Color(d.color)
        : const Color(0xFFFFFFFF);
    final painter = TextPainter(
      text: TextSpan(
        text: d.text,
        style: TextStyle(
          fontSize: fontSize,
          color: textColor,
          fontWeight: fontWeight,
          // 黑色阴影描边：白/亮弹幕在浅色画面也可读
          shadows: [
            ui.Shadow(color: Colors.black, offset: ui.Offset(bw, bw)),
            ui.Shadow(color: Colors.black, offset: ui.Offset(-bw, -bw)),
            ui.Shadow(color: Colors.black, offset: ui.Offset(-bw, bw)),
            ui.Shadow(color: Colors.black, offset: ui.Offset(bw, -bw)),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final textW = painter.width;
    final scale = _speedScale;
    // 顶/底停留时长（AI 批）：取设置值（默认 3.5 = kDanmakuStaySec）÷ 倍速
    // 系数；滚动弹幕不用它（仍用设置 travelSec 换算速度）。
    final staySec = widget.settings.staySec / scale;

    _ActiveDanmaku? placed;
    if (d.isBottom) {
      if (lanes == null) return _drop(painter);
      final lane = lanes.pickBottomLane();
      if (lane == null) return _drop(painter);
      lanes.markBottomLane(lane);
      // 底部弹幕：居中，x 为文本左缘；y 按实际文本高贴底缘向上堆叠
      // （行 0 底边恰好贴底缘，与滚动/顶部可纵坐标重叠，底行之间不叠）。
      placed = _ActiveDanmaku(
        danmaku: d,
        painter: painter,
        x: (size.width - textW) / 2,
        y: _bottomLaneY(lane, painter.height),
        lifeLeft: staySec,
        staySec: staySec,
      );
    } else if (d.isTop) {
      if (lanes == null) return _drop(painter);
      final lane = lanes.pickTopLane();
      if (lane == null) return _drop(painter);
      lanes.markTopLane(lane);
      placed = _ActiveDanmaku(
        danmaku: d,
        painter: painter,
        x: (size.width - textW) / 2,
        y: _topLaneY(lane),
        lifeLeft: staySec,
        staySec: staySec,
      );
    } else {
      // 滚动：真碰撞选轨道（空轨/追不上的轨），全部打满 → 丢弃
      if (lanes == null) return _drop(painter);
      final distance = size.width + textW;
      // 倍速联动：穿越时长运行时除以系数；时长取设置值（默认 4.0 =
      // kDanmakuTravelSec），默认设置下与改动前逐值一致。
      final travelSec = widget.settings.travelSec / scale;
      final speed = distance / travelSec; // 速率 px/s（正值）
      final lane = lanes.pickScrollLane(textWidth: textW, speed: speed);
      if (lane == null) return _drop(painter);
      lanes.markScrollLane(lane, textWidth: textW, speed: speed);
      placed = _ActiveDanmaku(
        danmaku: d,
        painter: painter,
        x: size.width + 10, // 屏外起跑（= allocator 的 entryGap），避免闪现
        y: _scrollLaneY(lane),
        vx: -speed,
        speed: speed,
      );
    }
    _active.add(placed);
    _trimOverflow();
    return true;
  }

  /// 丢弃一条（轨道打满放不下）：释放刚 layout 的 TextPainter，返回 false。
  bool _drop(TextPainter painter) {
    painter.dispose();
    return false;
  }

  /// 溢出保护：异常密集（时间点重合 burst）时丢弃最早进入的滚动弹幕，
  /// 防止单帧文本绘制过多掉帧；顶部/底部停留短、数量少，保留不丢。
  void _trimOverflow() {
    if (_active.length <= _maxActiveCount) return;
    var drop = _active.length - _trimActiveCount;
    for (var i = 0; i < _active.length && drop > 0;) {
      if (_active[i].danmaku.isScroll) {
        _active[i].dispose();
        _active.removeAt(i);
        drop--;
      } else {
        i++;
      }
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _repaint.dispose();
    for (final a in _active) {
      a.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // RepaintBoundary：弹幕层独立成层——每帧 60fps 重绘只发生在本层
    // （markNeedsPaint 到最近的 repaint boundary），不波及播放页整树
    // （视频纹理/字幕/控制层不随弹幕重绘）。
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: _DanmakuPainter(_active, widget.settings.opacity, _repaint),
      ),
    );
  }
}

/// 绘制活跃弹幕（每帧 paint 时把缓存的 TextPainter 画到对应坐标）。
///
/// 挂在 [_DanmakuOverlayState._repaint] 上：tick 推进后 notify → 每帧仅
/// markNeedsPaint 本层（不 rebuild、不重排）。
///
/// 透明度 [opacity] 与顶部/底部淡入淡出统一按"层 alpha"实现：需要淡变时
/// 对该条文本 saveLayer 一次（含阴影一起变淡），alpha=1 时零额外开销。
class _DanmakuPainter extends CustomPainter {
  final List<_ActiveDanmaku> active;

  /// 全局透明度（0.2~1.0，用户滑杆设置）。
  final double opacity;

  _DanmakuPainter(this.active, this.opacity, Listenable repaint)
      : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    for (final a in active) {
      final alpha = opacity * a.stayFadeAlpha;
      if (alpha >= 0.995) {
        // 完全不透明：直接画（默认场景，零 saveLayer 开销）
        a.painter.paint(canvas, ui.Offset(a.x, a.y));
        continue;
      }
      // 半透明（用户透明度 or 淡入淡出）：整体乘 alpha（含阴影）
      final rect = Rect.fromLTWH(
        a.x - 2,
        a.y - 2,
        a.painter.width + 4,
        a.painter.height + 4,
      );
      canvas.saveLayer(
        rect,
        Paint()..color = Color.fromRGBO(255, 255, 255, alpha),
      );
      a.painter.paint(canvas, ui.Offset(a.x, a.y));
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_DanmakuPainter oldDelegate) => true;
}
