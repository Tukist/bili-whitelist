/// 弹幕显示设置（v2.16.6+，v2.16.13+ 显示区域/开关记忆）：
/// 是否开启 / 屏蔽词 / 屏蔽类型 / 全局透明度 / 显示区域 / 热度曲线（v2.61.0+）。
///
/// 纯数据 + 纯逻辑（无 Flutter UI 依赖，可单测）：
/// - [shouldBlock]：发射前过滤判定（命中任一屏蔽词 或 所属类型被屏蔽 → 不显示）
/// - [opacity]：全局绘制透明度系数（0.2~1.0），CustomPaint 绘制时乘到颜色 alpha
/// - [displayAreaPercent]：弹幕显示区域（10~100，10 步进，100=默认全屏带）
/// - [lineHeightRatio]：弹幕行高系数（0~3，默认 1.6 = 原 17px×1.6）
/// - AI 批样式细化：字重 [fontWeight]（100~900，默认 600 = 原 w600）/ 彩色弹幕
///   开关 [colorEnabled]（默认 true = 按弹幕自带 color）/ 顶底停留时长
///   [staySec]（1.0~6.0，默认 3.5 = 原 kDanmakuStaySec）
/// - 序列化 toJson/fromJson 供 [DanmakuSettingsStore] 持久化（损坏容错回默认）
library;

import 'danmaku.dart';

/// 透明度滑杆下限（20%）。
const double kDanmakuOpacityMin = 0.2;

/// 透明度滑杆上限（100%）。
const double kDanmakuOpacityMax = 1.0;

/// 显示区域滑杆下限（10%，弹幕只出现在屏幕上方 10% 内）。
const int kDanmakuDisplayAreaMin = 10;

/// 显示区域滑杆上限（100% = 默认全屏带，与 v2.16.12 及更早布局一致）。
const int kDanmakuDisplayAreaMax = 100;

/// 显示区域步进（10%）。
const int kDanmakuDisplayAreaStep = 10;

/// 弹幕时间偏移上下限（±180 秒）：正数 = 弹幕延后出现，负数 = 提前。
const double kDanmakuTimeOffsetMax = 180.0;

/// 时间偏移滑杆步进（10 秒）。
const double kDanmakuTimeOffsetStep = 10.0;

/// 弹幕字号（W 批）：0 = 「按源档位」（沿用 [danmakuDisplayFontSize] 映射），
/// 大于 0 = 固定字号（px，10~30，步进 1）。固定字号压过源档位映射，默认 0
/// 保证老数据 / 默认设置下与既有渲染逐值一致。
const double kDanmakuFontSizeAuto = 0.0;
const double kDanmakuFontSizeMin = 10.0;
const double kDanmakuFontSizeMax = 30.0;
const double kDanmakuFontSizeStep = 1.0;

/// 切到「固定字号」时的初始值（= 普通档 25 → 17px，观感与默认一致）。
const double kDanmakuFontSizeDefault = 17.0;

/// 滚动弹幕穿越时长（秒，2~8，默认 4.0 = danmaku_overlay 的 kDanmakuTravelSec）。
const double kDanmakuTravelSecMin = 2.0;
const double kDanmakuTravelSecMax = 8.0;
const double kDanmakuTravelSecStep = 0.5;
const double kDanmakuTravelSecDefault = 4.0;

/// 黑色描边粗细（四向阴影偏移量，px，0.1~3.0，默认 1.0 = 原四向阴影）。
const double kDanmakuBorderWidthMin = 0.1;
const double kDanmakuBorderWidthMax = 3.0;
const double kDanmakuBorderWidthStep = 0.1;
const double kDanmakuBorderWidthDefault = 1.0;

/// 弹幕行高系数（行高 = 基准字号 × 系数，0~3，默认 1.6 = 原 17px×1.6）。
const double kDanmakuLineHeightRatioMin = 0.0;
const double kDanmakuLineHeightRatioMax = 3.0;
const double kDanmakuLineHeightRatioStep = 0.1;
const double kDanmakuLineHeightRatioDefault = 1.6;

/// 弹幕字重（AI 批）：100~900，步进 100，默认 600（= 原写死的
/// `FontWeight.w600`，默认设置下渲染逐值一致）。滑杆 8 档，脏值吸附到档位。
const int kDanmakuFontWeightMin = 100;
const int kDanmakuFontWeightMax = 900;
const int kDanmakuFontWeightStep = 100;
const int kDanmakuFontWeightDefault = 600;

/// 彩色弹幕开关（AI 批）：默认 true = 按弹幕自带 color 渲染（原行为）；
/// false = 所有弹幕统一显示为白色 `0xFFFFFFFF`。
const bool kDanmakuColorEnabledDefault = true;

/// 顶部/底部弹幕停留时长（秒，AI 批）：1.0~6.0，步进 0.5，默认 3.5
/// （= danmaku_overlay 的 `kDanmakuStaySec`，默认逐值一致）。
const double kDanmakuStaySecMin = 1.0;
const double kDanmakuStaySecMax = 6.0;
const double kDanmakuStaySecStep = 0.5;
const double kDanmakuStaySecDefault = 3.5;

/// 正则屏蔽词的模式长度上限（`/.../` 内层超过该长度按字面量匹配）。
const int kDanmakuBlockRegexMaxLen = 64;

/// 正则屏蔽词编译缓存（模式文本 → RegExp；非法正则缓存为 null 走字面量）。
/// 上限 128 条，超限整体清空（条目很少，简单粗暴即可）。
final Map<String, RegExp?> _danmakuRegexCache = <String, RegExp?>{};

/// 把一个屏蔽词解析为正则（`/.../` 形态且内层长度 ≤ 上限、语法合法）；
/// 不是正则形态 / 超长 / 非法正则 → 返回 null（调用方降级为字面量匹配）。
RegExp? danmakuBlockWordRegex(String word) {
  if (word.length < 3 || !word.startsWith('/') || !word.endsWith('/')) {
    return null;
  }
  final pattern = word.substring(1, word.length - 1);
  if (pattern.isEmpty || pattern.length > kDanmakuBlockRegexMaxLen) {
    return null;
  }
  if (_danmakuRegexCache.containsKey(pattern)) {
    return _danmakuRegexCache[pattern];
  }
  RegExp? re;
  try {
    re = RegExp(pattern);
  } catch (_) {
    re = null; // 非法正则：不抛，降级字面量
  }
  if (_danmakuRegexCache.length >= 128) _danmakuRegexCache.clear();
  _danmakuRegexCache[pattern] = re;
  return re;
}

/// 单条弹幕的屏蔽命中结果（供日志/测试区分原因）。
enum DanmakuBlockReason {
  /// 未被屏蔽。
  none,

  /// 弹幕文本命中屏蔽关键词。
  keyword,

  /// 弹幕所属类型（滚动/顶部/底部）被屏蔽。
  type,
}

/// 弹幕显示设置。不可变：任何修改经 [copyWith] 产生新实例（渲染层据此
/// 感知"设置变了"并即时重载，详见 danmaku_overlay.dart）。
///
/// 构造为 const 可用（默认值）；[blockWords] 约定已由 [normalizeWords]
/// 清洗（trim + 去空），UI 与存储层统一走该入口，不合法输入不会进入实例。
class DanmakuSettings {
  /// 屏蔽关键词列表（条目已 trim、空串剔除；命中 = 弹幕文本 substring 包含）。
  final List<String> blockWords;

  /// 是否屏蔽滚动弹幕（默认显示）。
  final bool blockScroll;

  /// 是否屏蔽顶部弹幕。
  final bool blockTop;

  /// 是否屏蔽底部弹幕。
  final bool blockBottom;

  /// 弹幕是否开启（总开关，播放页底部「弹幕」按钮点按切换）。
  /// v2.16.13 起随设置一起持久化：重启 App 后保持用户上次的开关状态。
  final bool enabled;

  /// 弹幕显示区域占屏高度百分比（10~100，步进 10；100=默认全屏带）。
  /// 渲染层按此把弹幕轨道限制在屏幕**上方**该比例高度内滚动（防弹幕
  /// 飘到画面中下部妨碍观感）。字段缺失（旧版本设置）→ 默认 100。
  final int displayAreaPercent;

  /// 全局透明度（0.2~1.0，1.0=完全不透明，绘制时乘到弹幕颜色 alpha）。
  final double opacity;

  /// 进度条上方的「热度高潮线」（弹幕密度曲线，v2.61.0+）。**默认开**：
  /// 它与弹幕是否显示无关（弹幕层关着也能只显示曲线），数据同一份。
  final bool heatCurve;

  /// 同文弹幕合并（默认关，保持老观感）：短时间窗口内文本归一化后相同的
  /// 多条合并成一条 `原文 xN`。发射列表按此开关决定是否走
  /// [mergeDuplicateDanmaku]，热度曲线始终用原始数据。
  final bool dedup;

  /// 弹幕速度是否跟随播放倍速（默认开）。关掉则恒按 1.0 倍渲染。
  final bool followSpeed;

  /// 弹幕时间偏移（秒，-180~+180，默认 0）：正数 = 弹幕延后出现
  /// （按 `播放位置 − 偏移` 判定发射），负数 = 提前。
  final double timeOffsetSec;

  /// 弹幕字号（W 批）：0 = 按源档位自动映射（默认，老行为不变）；
  /// 10~30 = 固定字号（px），压过源档位映射统一所有弹幕大小。
  final double fontSize;

  /// 滚动弹幕穿越时长（秒，2~8，默认 4.0 = [kDanmakuTravelSecDefault]）。
  final double travelSec;

  /// 描边粗细（四向黑色阴影偏移量 px，0.1~3.0，默认 1.0 = 原四向阴影）。
  final double borderWidth;

  /// 弹幕行高系数（0~3，默认 1.6 = 原普通字号 17px × 1.6）。
  final double lineHeightRatio;

  /// 弹幕字重（AI 批）：100~900（步进 100），默认 600 = 原写死的 w600。
  final int fontWeight;

  /// 彩色弹幕（AI 批）：true（默认）= 按弹幕自带 color 渲染；false = 统一白色。
  final bool colorEnabled;

  /// 顶部/底部弹幕停留时长（秒，AI 批）：1.0~6.0，默认 3.5（= 原
  /// `kDanmakuStaySec`）；滚动弹幕仍用 [travelSec]。
  final double staySec;

  /// 弹幕来源开关（v2.97.0，三个默认全开；口径照 Kazumi
  /// `player_item.dart` 的 `_isDanmakuSourceEnabled`）：
  /// - [sourceBili]：来源字段含 `BiliBili`
  /// - [sourceGamer]：来源字段含 `Gamer`
  /// - [sourceOther]：既不含 `BiliBili` 也不含 `Gamer` 的其它来源
  ///   （含弹弹play 聚合来的其它站弹幕）
  ///
  /// 判定在 [allowsSource] / 渲染过滤处（播放页 `_displayDanmakuFor`）做；
  /// B 站本地 / 在线弹幕的 source 是空串，按「其它来源」口径归属。
  final bool sourceBili;
  final bool sourceGamer;
  final bool sourceOther;

  /// 规则源外部流自动匹配弹幕（AG 批，默认开）：
  /// 播放规则源外部流且这一集没有弹幕映射时，用作品标题在 B 站搜同名
  /// 普通视频，只有高置信度命中才取弹幕并挂上；配不准就不应用。
  final bool autoMatchDanmaku;

  const DanmakuSettings({
    this.blockWords = const [],
    this.blockScroll = false,
    this.blockTop = false,
    this.blockBottom = false,
    this.enabled = false,
    this.displayAreaPercent = kDanmakuDisplayAreaMax,
    this.opacity = kDanmakuOpacityMax,
    this.heatCurve = true,
    this.dedup = false,
    this.followSpeed = true,
    this.timeOffsetSec = 0,
    this.fontSize = kDanmakuFontSizeAuto,
    this.travelSec = kDanmakuTravelSecDefault,
    this.borderWidth = kDanmakuBorderWidthDefault,
    this.lineHeightRatio = kDanmakuLineHeightRatioDefault,
    this.fontWeight = kDanmakuFontWeightDefault,
    this.colorEnabled = kDanmakuColorEnabledDefault,
    this.staySec = kDanmakuStaySecDefault,
    this.sourceBili = true,
    this.sourceGamer = true,
    this.sourceOther = true,
    this.autoMatchDanmaku = true,
  });

  /// 该来源当前是否允许显示（三个来源开关按 Kazumi 口径判定，大小写不敏感）。
  ///
  /// 顺序：先 `BiliBili`，再 `Gamer`，其余一律归「其它来源」。
  bool allowsSource(String source) {
    final s = source.toLowerCase();
    if (s.contains('bilibili')) return sourceBili;
    if (s.contains('gamer')) return sourceGamer;
    return sourceOther;
  }

  /// 按三个来源开关过滤弹幕列表（全开时原样返回，不额外拷贝）。
  List<Danmaku> filterBySource(List<Danmaku> raw) {
    if (raw.isEmpty) return raw;
    if (sourceBili && sourceGamer && sourceOther) return raw;
    return raw.where((d) => allowsSource(d.source)).toList();
  }

  /// 时间偏移归一化：非有限值 → 0，越界 clamp 到 ±[kDanmakuTimeOffsetMax]。
  static double normalizeTimeOffset(double raw) {
    if (raw.isNaN || raw.isInfinite) return 0;
    return raw.clamp(-kDanmakuTimeOffsetMax, kDanmakuTimeOffsetMax).toDouble();
  }

  /// 字号归一化：非有限值 / ≤0 → [kDanmakuFontSizeAuto]（按源档位）；
  /// 其余 clamp 到 10~30 并保留 1 位小数（滑杆 steps 为 1，脏数据也能收敛）。
  static double normalizeFontSize(double raw) {
    if (raw.isNaN || raw.isInfinite || raw <= 0) return kDanmakuFontSizeAuto;
    final clamped =
        raw.clamp(kDanmakuFontSizeMin, kDanmakuFontSizeMax).toDouble();
    return (clamped * 10).round() / 10.0;
  }

  /// 滚动穿越时长归一化：非有限值 → 默认 4.0；其余 clamp 到 2~8（1 位小数）。
  static double normalizeTravelSec(double raw) {
    if (raw.isNaN || raw.isInfinite) return kDanmakuTravelSecDefault;
    final clamped =
        raw.clamp(kDanmakuTravelSecMin, kDanmakuTravelSecMax).toDouble();
    return (clamped * 10).round() / 10.0;
  }

  /// 描边粗细归一化：非有限值 → 默认 1.0；其余 clamp 到 0.1~3.0（1 位小数）。
  static double normalizeBorderWidth(double raw) {
    if (raw.isNaN || raw.isInfinite) return kDanmakuBorderWidthDefault;
    final clamped =
        raw.clamp(kDanmakuBorderWidthMin, kDanmakuBorderWidthMax).toDouble();
    return (clamped * 10).round() / 10.0;
  }

  /// 行高系数归一化：非有限值 → 默认 1.6；其余 clamp 到 0~3（2 位小数）。
  static double normalizeLineHeightRatio(double raw) {
    if (raw.isNaN || raw.isInfinite) return kDanmakuLineHeightRatioDefault;
    final clamped =
        raw.clamp(kDanmakuLineHeightRatioMin, kDanmakuLineHeightRatioMax)
            .toDouble();
    return (clamped * 100).round() / 100.0;
  }

  /// 字重归一化：吸附到最近的 100 档位并 clamp 到 100~900
  /// （脏值如 0/77/9999 都收敛到合法档位；缺省字段在 fromJson 回默认 600）。
  static int normalizeFontWeight(int raw) {
    final snapped =
        ((raw + kDanmakuFontWeightStep ~/ 2) ~/ kDanmakuFontWeightStep) *
            kDanmakuFontWeightStep;
    return snapped.clamp(kDanmakuFontWeightMin, kDanmakuFontWeightMax);
  }

  /// 顶/底弹幕停留时长归一化：非有限值 → 默认 3.5；其余 clamp 到 1.0~6.0
  /// （保留 1 位小数；UI 滑杆步进 0.5，脏数据也能收敛到合法范围）。
  static double normalizeStaySec(double raw) {
    if (raw.isNaN || raw.isInfinite) return kDanmakuStaySecDefault;
    final clamped =
        raw.clamp(kDanmakuStaySecMin, kDanmakuStaySecMax).toDouble();
    return (clamped * 10).round() / 10.0;
  }

  /// 构造时的入参约束依赖调用方传入已清洗的词；本方法提供标准清洗入口
  /// （trim + 去空 + 去重保序），UI 添加词/解析旧数据时统一走这里。
  static List<String> normalizeWords(Iterable<String> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final w in raw) {
      final t = w.trim();
      if (t.isEmpty || seen.contains(t)) continue;
      seen.add(t);
      out.add(t);
    }
    return List.unmodifiable(out);
  }

  /// 弹幕所属类型是否被屏蔽。
  bool isTypeBlocked(Danmaku d) {
    if (d.isTop) return blockTop;
    if (d.isBottom) return blockBottom;
    return blockScroll;
  }

  /// 弹幕文本是否命中任一屏蔽词。
  ///
  /// - 形如 `/.../` 的屏蔽词按正则匹配（内层长度 ≤ [kDanmakuBlockRegexMaxLen]）；
  ///   非法正则不抛，降级成字面量 substring 匹配；
  /// - 其余按 substring 匹配，大小写不敏感（既有行为不变）。
  bool isTextBlocked(String text) {
    if (blockWords.isEmpty) return false;
    final lower = text.toLowerCase();
    for (final w in blockWords) {
      final re = danmakuBlockWordRegex(w);
      if (re != null) {
        if (re.hasMatch(text)) return true;
        continue;
      }
      // 字面量匹配（含非法正则的 `/.../` 原文）；大小写不敏感
      if (lower.contains(w.toLowerCase())) return true;
    }
    return false;
  }

  /// 发射前过滤判定：命中返回原因，未命中返回 [DanmakuBlockReason.none]。
  /// 类型屏蔽优先（type），其次关键词（keyword）。
  DanmakuBlockReason blockReason(Danmaku d) {
    if (isTypeBlocked(d)) return DanmakuBlockReason.type;
    if (isTextBlocked(d.text)) return DanmakuBlockReason.keyword;
    return DanmakuBlockReason.none;
  }

  /// 是否应屏蔽该弹幕（[blockReason] != none 的简写）。
  bool shouldBlock(Danmaku d) => blockReason(d) != DanmakuBlockReason.none;

  /// 复制并改指定字段（blockWords 传 null 表示保持不变；传值需已清洗）。
  DanmakuSettings copyWith({
    List<String>? blockWords,
    bool? blockScroll,
    bool? blockTop,
    bool? blockBottom,
    bool? enabled,
    int? displayAreaPercent,
    double? opacity,
    bool? heatCurve,
    bool? dedup,
    bool? followSpeed,
    double? timeOffsetSec,
    double? fontSize,
    double? travelSec,
    double? borderWidth,
    double? lineHeightRatio,
    int? fontWeight,
    bool? colorEnabled,
    double? staySec,
    bool? sourceBili,
    bool? sourceGamer,
    bool? sourceOther,
    bool? autoMatchDanmaku,
  }) {
    return DanmakuSettings(
      blockWords: blockWords ?? this.blockWords,
      blockScroll: blockScroll ?? this.blockScroll,
      blockTop: blockTop ?? this.blockTop,
      blockBottom: blockBottom ?? this.blockBottom,
      enabled: enabled ?? this.enabled,
      displayAreaPercent:
          normalizeDisplayArea(displayAreaPercent ?? this.displayAreaPercent),
      opacity: (opacity ?? this.opacity)
          .clamp(kDanmakuOpacityMin, kDanmakuOpacityMax)
          .toDouble(),
      heatCurve: heatCurve ?? this.heatCurve,
      dedup: dedup ?? this.dedup,
      followSpeed: followSpeed ?? this.followSpeed,
      timeOffsetSec:
          normalizeTimeOffset(timeOffsetSec ?? this.timeOffsetSec),
      fontSize: normalizeFontSize(fontSize ?? this.fontSize),
      travelSec: normalizeTravelSec(travelSec ?? this.travelSec),
      borderWidth: normalizeBorderWidth(borderWidth ?? this.borderWidth),
      lineHeightRatio:
          normalizeLineHeightRatio(lineHeightRatio ?? this.lineHeightRatio),
      fontWeight: normalizeFontWeight(fontWeight ?? this.fontWeight),
      colorEnabled: colorEnabled ?? this.colorEnabled,
      staySec: normalizeStaySec(staySec ?? this.staySec),
      sourceBili: sourceBili ?? this.sourceBili,
      sourceGamer: sourceGamer ?? this.sourceGamer,
      sourceOther: sourceOther ?? this.sourceOther,
      autoMatchDanmaku: autoMatchDanmaku ?? this.autoMatchDanmaku,
    );
  }

  /// 显示区域百分比归一化：越界 / 非 10 步进值收敛到合法档位
  /// （10..100、10 倍数）。UI 滑杆（divisions 已锁步进）与反序列化
  /// （脏数据，如 35/200/5）统一走这里，保证实例内字段恒合法。
  static int normalizeDisplayArea(int raw) {
    final snapped = ((raw + kDanmakuDisplayAreaStep ~/ 2) ~/
            kDanmakuDisplayAreaStep) *
        kDanmakuDisplayAreaStep;
    return snapped.clamp(kDanmakuDisplayAreaMin, kDanmakuDisplayAreaMax);
  }

  Map<String, dynamic> toJson() => {
        'blockWords': blockWords,
        'blockScroll': blockScroll,
        'blockTop': blockTop,
        'blockBottom': blockBottom,
        'enabled': enabled,
        'displayAreaPercent': displayAreaPercent,
        // 存 0~1 浮点，四舍五入到万分位避免重复读写的二进制尾巴
        'opacity': (opacity * 10000).round() / 10000.0,
        // v2.61.0+：热度曲线开关（旧版本读不到 → fromJson 兜默认 true）
        'heatCurve': heatCurve,
        // P 批：同文合并 / 跟随倍速 / 时间偏移
        'dedup': dedup,
        'followSpeed': followSpeed,
        'timeOffsetSec': timeOffsetSec,
        // W 批：字号（0=按源档位）/ 穿越时长 / 描边粗细 / 行高系数
        'fontSize': fontSize,
        'travelSec': travelSec,
        'borderWidth': borderWidth,
        'lineHeightRatio': lineHeightRatio,
        // AI 批：字重（默认 600）/ 彩色弹幕（默认开）/ 顶底停留时长（默认 3.5s）
        'fontWeight': fontWeight,
        'colorEnabled': colorEnabled,
        'staySec': staySec,
        // v2.97.0：三个弹幕来源开关（默认全开）
        'sourceBili': sourceBili,
        'sourceGamer': sourceGamer,
        'sourceOther': sourceOther,
        // AG 批：规则源外部流自动匹配弹幕（默认开）
        'autoMatchDanmaku': autoMatchDanmaku,
      };

  /// 反序列化：字段缺失/类型非法回退默认；blockWords 走 [normalizeWords]
  /// 清洗（兼容手改脏数据）。整体异常（非 Map 等）由调用方兜底。
  factory DanmakuSettings.fromJson(Map<String, dynamic> json) {
    // bool 字段容错：值不是 bool（脏数据，如字符串）→ 回退默认 false
    bool flag(String key) => json[key] is bool ? json[key] as bool : false;
    return DanmakuSettings(
      blockWords: normalizeWords(
        (json['blockWords'] as List?)?.whereType<String>() ?? const [],
      ),
      blockScroll: flag('blockScroll'),
      blockTop: flag('blockTop'),
      blockBottom: flag('blockBottom'),
      // 弹幕开关默认关（旧版本无此字段）；缺失 → false
      enabled: flag('enabled'),
      // 显示区域缺失（旧版本）→ 100 全屏带；脏值经 normalize 收敛
      displayAreaPercent: normalizeDisplayArea(
        (json['displayAreaPercent'] as num?)?.toInt() ??
            kDanmakuDisplayAreaMax,
      ),
      opacity: ((json['opacity'] as num?)?.toDouble() ??
              kDanmakuOpacityMax)
          .clamp(kDanmakuOpacityMin, kDanmakuOpacityMax)
          .toDouble(),
      // 热度曲线：默认**开**（v2.61.0 之前没有这个字段，不能沿用 flag() 的
      // false 兜底，否则老用户升级后功能默认静默关闭）；脏值同样回默认开
      heatCurve: json['heatCurve'] is bool ? json['heatCurve'] as bool : true,
      // 同文合并：新功能默认关（老观感）；缺失/脏值 → false
      dedup: flag('dedup'),
      // 跟随倍速：默认开（同 heatCurve，缺失/脏值兜默认 true）
      followSpeed:
          json['followSpeed'] is bool ? json['followSpeed'] as bool : true,
      // 时间偏移：默认 0；脏值（非数字/缺失）→ 0，越界 clamp ±180
      timeOffsetSec: normalizeTimeOffset(
        json['timeOffsetSec'] is num
            ? (json['timeOffsetSec'] as num).toDouble()
            : 0,
      ),
      // W 批：缺字段（老数据）→ 默认值（0 自动 / 4.0s / 1.0 / 1.6），
      // 保证老数据下的渲染行为逐值不变；脏值走 normalize 收敛。
      fontSize: normalizeFontSize(
        json['fontSize'] is num
            ? (json['fontSize'] as num).toDouble()
            : kDanmakuFontSizeAuto,
      ),
      travelSec: normalizeTravelSec(
        json['travelSec'] is num
            ? (json['travelSec'] as num).toDouble()
            : kDanmakuTravelSecDefault,
      ),
      borderWidth: normalizeBorderWidth(
        json['borderWidth'] is num
            ? (json['borderWidth'] as num).toDouble()
            : kDanmakuBorderWidthDefault,
      ),
      lineHeightRatio: normalizeLineHeightRatio(
        json['lineHeightRatio'] is num
            ? (json['lineHeightRatio'] as num).toDouble()
            : kDanmakuLineHeightRatioDefault,
      ),
      // AI 批：缺字段（老数据）→ 默认 600（原写死 w600，渲染逐值一致）；
      // 脏值（非数字）回默认 600，数字越界/非档位吸附到 100~900 的百位档。
      fontWeight: json['fontWeight'] is num
          ? normalizeFontWeight((json['fontWeight'] as num).toInt())
          : kDanmakuFontWeightDefault,
      // 彩色弹幕默认**开**（同 heatCurve/source*：老数据缺字段 → 原按 d.color
      // 渲染的行为不变；脏值非 bool 也回默认开）。
      colorEnabled: json['colorEnabled'] is bool
          ? json['colorEnabled'] as bool
          : kDanmakuColorEnabledDefault,
      // 顶/底停留时长默认 3.5s（= 原 kDanmakuStaySec）；缺字段/脏值回默认，
      // 数字越界 clamp 到 1.0~6.0。
      staySec: normalizeStaySec(
        json['staySec'] is num
            ? (json['staySec'] as num).toDouble()
            : kDanmakuStaySecDefault,
      ),
      // 来源开关默认**开**：老数据没有这三个字段 → 行为与以前一致
      // （不过滤任何来源）；脏值（非 bool）也回默认开。
      sourceBili: json['sourceBili'] is bool ? json['sourceBili'] as bool : true,
      sourceGamer:
          json['sourceGamer'] is bool ? json['sourceGamer'] as bool : true,
      sourceOther:
          json['sourceOther'] is bool ? json['sourceOther'] as bool : true,
      // 自动匹配弹幕默认**开**：老数据没有这个字段 → 行为照新功能默认；
      // 脏值（非 bool）也回默认开。
      autoMatchDanmaku: json['autoMatchDanmaku'] is bool
          ? json['autoMatchDanmaku'] as bool
          : true,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! DanmakuSettings) return false;
    if (blockWords.length != other.blockWords.length) return false;
    for (var i = 0; i < blockWords.length; i++) {
      if (blockWords[i] != other.blockWords[i]) return false;
    }
    return blockScroll == other.blockScroll &&
        blockTop == other.blockTop &&
        blockBottom == other.blockBottom &&
        enabled == other.enabled &&
        displayAreaPercent == other.displayAreaPercent &&
        opacity == other.opacity &&
        heatCurve == other.heatCurve &&
        dedup == other.dedup &&
        followSpeed == other.followSpeed &&
        timeOffsetSec == other.timeOffsetSec &&
        fontSize == other.fontSize &&
        travelSec == other.travelSec &&
        borderWidth == other.borderWidth &&
        lineHeightRatio == other.lineHeightRatio &&
        fontWeight == other.fontWeight &&
        colorEnabled == other.colorEnabled &&
        staySec == other.staySec &&
        sourceBili == other.sourceBili &&
        sourceGamer == other.sourceGamer &&
        sourceOther == other.sourceOther &&
        autoMatchDanmaku == other.autoMatchDanmaku;
  }

  @override
  int get hashCode => Object.hashAll([
        Object.hashAll(blockWords),
        blockScroll,
        blockTop,
        blockBottom,
        enabled,
        displayAreaPercent,
        opacity,
        heatCurve,
        dedup,
        followSpeed,
        timeOffsetSec,
        fontSize,
        travelSec,
        borderWidth,
        lineHeightRatio,
        fontWeight,
        colorEnabled,
        staySec,
        sourceBili,
        sourceGamer,
        sourceOther,
        autoMatchDanmaku,
      ]);

  @override
  String toString() =>
      'DanmakuSettings(enabled=${enabled ? '开' : '关'} '
      'area=$displayAreaPercent% '
      'words=$blockWords scroll=${blockScroll ? 'X' : '·'}'
      ' top=${blockTop ? 'X' : '·'} bottom=${blockBottom ? 'X' : '·'}'
      ' opacity=${(opacity * 100).round()}%'
      ' heat=${heatCurve ? '开' : '关'}'
      ' dedup=${dedup ? '开' : '关'}'
      ' followSpeed=${followSpeed ? '开' : '关'}'
      ' offset=${timeOffsetSec.toStringAsFixed(1)}s'
      ' fontSize=${fontSize <= 0 ? '自动' : fontSize.toStringAsFixed(1)}'
      ' travel=${travelSec.toStringAsFixed(1)}s'
      ' border=${borderWidth.toStringAsFixed(1)}'
      ' lineH=${lineHeightRatio.toStringAsFixed(2)}'
      ' weight=w$fontWeight'
      ' color=${colorEnabled ? '开' : '白'}'
      ' stay=${staySec.toStringAsFixed(1)}s'
      ' source=${sourceBili ? 'B' : '·'}${sourceGamer ? 'G' : '·'}'
          '${sourceOther ? 'O' : '·'}'
      ' autoMatch=${autoMatchDanmaku ? '开' : '关'})';
}
