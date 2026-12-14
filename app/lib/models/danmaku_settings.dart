/// 弹幕显示设置（v2.16.6+，v2.16.13+ 显示区域/开关记忆）：
/// 是否开启 / 屏蔽词 / 屏蔽类型 / 全局透明度 / 显示区域 / 热度曲线（v2.61.0+）。
///
/// 纯数据 + 纯逻辑（无 Flutter UI 依赖，可单测）：
/// - [shouldBlock]：发射前过滤判定（命中任一屏蔽词 或 所属类型被屏蔽 → 不显示）
/// - [opacity]：全局绘制透明度系数（0.2~1.0），CustomPaint 绘制时乘到颜色 alpha
/// - [displayAreaPercent]：弹幕显示区域（10~100，10 步进，100=默认全屏带）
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
  });

  /// 时间偏移归一化：非有限值 → 0，越界 clamp 到 ±[kDanmakuTimeOffsetMax]。
  static double normalizeTimeOffset(double raw) {
    if (raw.isNaN || raw.isInfinite) return 0;
    return raw.clamp(-kDanmakuTimeOffsetMax, kDanmakuTimeOffsetMax).toDouble();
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
        timeOffsetSec == other.timeOffsetSec;
  }

  @override
  int get hashCode => Object.hash(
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
      );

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
      ' offset=${timeOffsetSec.toStringAsFixed(1)}s)';
}
