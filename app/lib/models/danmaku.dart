/// 弹幕数据模型：单条弹幕 + B 站弹幕 XML 解析。
///
/// 数据来源（编码员 2026-09 curl 实测）：
/// - 接口：`https://api.bilibili.com/x/v1/dm/list.so?oid=<cid>`（匿名可得，
///   无防盗链要求；老视频弹幕被关闭时返回 `state=2 + text=本视频弹幕功能已被关闭`，
///   无任何 `<d>` 节点 → 解析结果为空列表，行为与「无弹幕」一致）
/// - 响应体：UTF-8 XML，但 HTTP 层固定 `Content-Encoding: deflate`（**raw
///   deflate，非 zlib 包装**），dio 只自动解 gzip，故取 bytes 手动解压
/// - 单条：`<d p="time,mode,fontsize,color,ctime,pool,mid_hash,rowid,...">text</d>`
///   - time：弹幕时间点（秒，小数）
///   - mode：1=滚动 4=底部 5=顶部（其它值按滚动处理）
///   - fontsize：字号档（常见 25 普通 / 18 小号 / 36 特大）
///   - color：十进制 **RGB**（无 alpha，如 16776960 = 0xFFFF00 黄）
///   - ctime：发送时间戳（渲染不需要，忽略）
///   - 2026-08 后 p 属性新增 rowid 等字段（字段数 ≥ 8），按前几个解析即可
library;

import 'dart:convert';

/// 单条弹幕。
class Danmaku {
  /// 弹幕出现时间点（秒，来自 `p` 第一段）。
  final double timeSec;

  /// 弹幕模式：1=滚动、4=底部、5=顶部（其它值按滚动处理）。
  final int mode;

  /// 原始字号档（B 站 25 普通 / 18 小号 / 36 特大…），渲染时经
  /// [danmakuDisplayFontSize] 换算为实际像素字号。
  final int fontSize;

  /// 颜色（ARGB int，解析时由十进制 RGB 补全 alpha 0xFF）。
  final int color;

  /// 弹幕文本（已做 XML 实体反转义）。
  final String text;

  /// 弹幕来源（v2.97.0 起；弹弹play 的 `p` 第 4 段原样保留，如 `BiliBili` /
  /// `Gamer` / 其它聚合来源）。B 站本地 / 在线弹幕为空串 `''`（按「其它来源」
  /// 口径处理，默认三个来源开关全开时不过滤）。
  final String source;

  const Danmaku({
    required this.timeSec,
    required this.mode,
    required this.fontSize,
    required this.color,
    required this.text,
    this.source = '',
  });

  /// 是否顶部弹幕（mode 5）。
  bool get isTop => mode == 5;

  /// 是否底部弹幕（mode 4）。
  bool get isBottom => mode == 4;

  /// 是否滚动弹幕（非顶部/底部一律按滚动处理）。
  bool get isScroll => !isTop && !isBottom;
}

/// B 站字号档 → 实际渲染字号（px/sp）换算。
///
/// 简单映射：常见档位 25（普通）→ 17、18（小）→ 15、36（特大）→ 22；
/// 未知档位按 25→17 的比例线性缩放并夹在 11~24，保证不超界。
int danmakuDisplayFontSize(int raw) {
  const exact = {12: 12, 16: 14, 18: 15, 25: 17, 36: 22};
  final hit = exact[raw];
  if (hit != null) return hit;
  final scaled = (raw * 17 / 25).round();
  return scaled.clamp(11, 24);
}

/// XML 实体反转义：`&amp;` `&lt;` `&gt;` `&quot;` `&apos;`。
String _unescapeXml(String s) => s
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&apos;', "'")
    .replaceAll('&amp;', '&');

/// 解析单条 `<d>` 文本 → [Danmaku]；p 属性缺字段/类型非法/文本空 → 抛
/// [FormatException]（由 [parseDanmakuXml] 跳过该条）。
Danmaku _parseDanmakuD(String pAttr, String rawText) {
  final parts = pAttr.split(',');
  // p 至少有 time,mode,fontsize,color 前四段（ctime/pool/mid_hash/rowid 可缺）
  if (parts.length < 4) {
    throw const FormatException('弹幕 p 属性字段不足');
  }
  final time = double.tryParse(parts[0]);
  final mode = int.tryParse(parts[1]);
  final fontSize = int.tryParse(parts[2]);
  // color 十进制（RGB，无 alpha）→ ARGB；>0xFFFFFF（如带 alpha）只取低 24 位
  final colorRaw = int.tryParse(parts[3]);
  if (time == null || mode == null || fontSize == null || colorRaw == null) {
    throw const FormatException('弹幕 p 属性类型非法');
  }
  final text = _unescapeXml(rawText).trim();
  if (text.isEmpty) {
    throw const FormatException('弹幕文本为空');
  }
  final color = (colorRaw & 0xFFFFFF) | 0xFF000000;
  return Danmaku(
    timeSec: time,
    mode: mode,
    fontSize: fontSize,
    color: color,
    text: text,
  );
}

/// 全角 → 半角：全角空格（U+3000）→ 半角空格，全角 ASCII 可见区
/// （U+FF01~FF5E）→ 对应 ASCII；其余字符原样保留。
String _toHalfWidth(String s) {
  final buf = StringBuffer();
  for (final r in s.runes) {
    if (r == 0x3000) {
      buf.writeCharCode(0x20);
    } else if (r >= 0xFF01 && r <= 0xFF5E) {
      buf.writeCharCode(r - 0xFEE0);
    } else {
      buf.writeCharCode(r);
    }
  }
  return buf.toString();
}

/// 归一化后保留的字符：ASCII 单词字符（a-z/0-9/下划线）+ 中日文汉字与假名。
final RegExp _danmakuKeepRegExp =
    RegExp(r'[a-z0-9_\u4e00-\u9fff\u3040-\u309f\u30a0-\u30ff]');

/// 连续 ≥3 个相同字符（用于压成 3 个）。
final RegExp _danmakuRepeatRegExp = RegExp(r'(.)\1{2,}');

/// 弹幕文本归一化（同文合并用）：trim + 小写、全角→半角、去空白、
/// 只保留单词字符与中日文假名，连续 ≥3 个相同字符压成 3 个。
///
/// 例：`「 ＨＡＨＡ哈哈！！！ 」` → `haha哈哈`；`666666` → `666`。
String normalizeDanmakuText(String raw) {
  final lower = _toHalfWidth(raw).trim().toLowerCase();
  final kept = StringBuffer();
  for (final r in lower.runes) {
    final c = String.fromCharCode(r);
    if (_danmakuKeepRegExp.hasMatch(c)) kept.write(c);
  }
  return kept.toString().replaceAllMapped(_danmakuRepeatRegExp, (m) {
    final ch = m.group(1)!;
    return '$ch$ch$ch';
  });
}

/// 同文弹幕合并：按归一化文本分桶 → 组内按 [Danmaku.timeSec] 排序 →
/// 相邻时间差 ≤ [windowSec] 秒归为一组 → 组内多于 1 条合并成一条
/// （文本 = `原文 xN`，时间为组首；mode/color/fontSize 取组内第一条）。
///
/// - 单条组原样保留（不改文本、不改字段）；
/// - 归一化为空（纯表情/符号）的弹幕各自成桶、不参与合并；
/// - 返回结果按 timeSec 升序（与渲染层游标假设一致）。
List<Danmaku> mergeDuplicateDanmaku(
  List<Danmaku> list, {
  int windowSec = 5,
}) {
  if (list.length <= 1) return List<Danmaku>.of(list);
  // 分桶：用原始下标做空归一化桶的 key，保证互不合并
  final buckets = <String, List<MapEntry<int, Danmaku>>>{};
  for (var i = 0; i < list.length; i++) {
    final key = normalizeDanmakuText(list[i].text);
    if (key.isEmpty) {
      buckets['\u0000$i'] = [MapEntry(i, list[i])];
    } else {
      buckets.putIfAbsent(key, () => []).add(MapEntry(i, list[i]));
    }
  }
  final out = <Danmaku>[];
  for (final entries in buckets.values) {
    if (entries.length == 1) {
      out.add(entries.single.value);
      continue;
    }
    entries.sort((a, b) {
      final c = a.value.timeSec.compareTo(b.value.timeSec);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
    var groupStart = 0;
    for (var i = 1; i <= entries.length; i++) {
      final split = i == entries.length ||
          entries[i].value.timeSec - entries[i - 1].value.timeSec > windowSec;
      if (!split) continue;
      final group = entries.sublist(groupStart, i);
      final first = group.first.value;
      if (group.length == 1) {
        out.add(first);
      } else {
        out.add(Danmaku(
          timeSec: first.timeSec,
          mode: first.mode,
          fontSize: first.fontSize,
          color: first.color,
          text: '${first.text} x${group.length}',
          source: first.source,
        ));
      }
      groupStart = i;
    }
  }
  out.sort((a, b) => a.timeSec.compareTo(b.timeSec));
  return out;
}

/// 解析 B 站弹幕 XML 文本 → 弹幕列表（按出现时间升序）。
///
/// 容错：
/// - 非法 XML / 顶层异常 → 空列表（视为无弹幕，不抛）
/// - 单条 `<d>` 解析失败（p 字段缺/类型异常/文本空）→ 跳过该条
/// - 返回列表已按 [Danmaku.timeSec] 升序排序（渲染层按游标顺序发射）
///
/// 不引入 xml 解析依赖：B 站弹幕 XML 结构极简（只有 `<i>` 与 `<d>`），
/// 用正则逐条提取即可，脏数据由解析函数丢弃。
List<Danmaku> parseDanmakuXml(String xml) {
  if (xml.isEmpty) return const [];
  // 提取所有 <d p="...">text</d>；p 属性顺序固定，先取引号内属性再取正文
  final dRegExp = RegExp(
    r'<d\s+p="([^"]*)"[^>]*>([\s\S]*?)</d>',
  );
  final list = <Danmaku>[];
  for (final m in dRegExp.allMatches(xml)) {
    try {
      list.add(_parseDanmakuD(m.group(1) ?? '', m.group(2) ?? ''));
    } on FormatException {
      // 脏行跳过，不影响其余弹幕
    }
  }
  list.sort((a, b) => a.timeSec.compareTo(b.timeSec));
  return list;
}

/// 弹弹play 弹幕响应的 `p` 字段口径（v2.97.0 按 Kazumi 源码核实）：
/// Kazumi `lib/modules/danmaku/danmaku_module.dart` 的 `DanmakuEntry.fromJson`
/// 只读前三/四段：
/// - `parts[0]`：时间（秒，小数）
/// - `parts[1]`：模式（1=滚动 / 4=底部 / 5=顶部，与 B 站同义）
/// - `parts[2]`：颜色（十进制 RGB，无 alpha）
/// - `parts[3]`：**来源**（字符串，如 `BiliBili` / `Gamer`；Kazumi 的 `toJson`
///   也把 source 写回第 4 段）
///
/// 弹弹play 的 `p` **不带字号档**，这里统一按 B 站普通档 `25`（渲染 17px）
/// 映射，保证既有的「按源档位」设置口径不变。
const int kDandanDanmakuFontSize = 25;

/// 解析弹弹play `/api/v2/comment/{episodeId}` 的 JSON 文本 → 弹幕列表。
///
/// 结构：`{"comments": [{"cid": 1, "p": "1.5,1,16777215,BiliBili", "m": "文本"}]}`。
/// - 非法 JSON / 顶层不是 Map / 缺 `comments` → 空列表（视为无弹幕，不抛）
/// - 单条坏数据（非 Map / `p` 段不足 4 段 / 时间或模式或颜色非数字 / 文本空）
///   → 跳过该条，不影响其余
/// - 返回列表按 [Danmaku.timeSec] 升序；[Danmaku.source] 取 `p` 第 4 段
///   （trim 后原样保留，大小写不折叠）
List<Danmaku> parseDandanComments(String json) {
  if (json.trim().isEmpty) return const [];
  dynamic decoded;
  try {
    decoded = jsonDecode(json);
  } catch (_) {
    return const [];
  }
  if (decoded is! Map) return const [];
  final comments = decoded['comments'];
  if (comments is! List) return const [];
  final list = <Danmaku>[];
  for (final item in comments) {
    if (item is! Map) continue;
    final textRaw = item['m'];
    final pRaw = item['p'];
    if (textRaw is! String || pRaw is! String) continue;
    final text = textRaw.trim();
    if (text.isEmpty) continue;
    final parts = pRaw.split(',');
    // 前四段：时间 / 模式 / 颜色 / 来源（来源缺失按坏数据跳过，Kazumi 同口径）
    if (parts.length < 4) continue;
    final time = double.tryParse(parts[0].trim());
    final mode = int.tryParse(parts[1].trim());
    final colorRaw = int.tryParse(parts[2].trim());
    if (time == null || mode == null || colorRaw == null) continue;
    if (time.isNaN || time.isInfinite) continue;
    final color = (colorRaw & 0xFFFFFF) | 0xFF000000;
    list.add(Danmaku(
      timeSec: time,
      mode: mode,
      fontSize: kDandanDanmakuFontSize,
      color: color,
      text: text,
      source: parts[3].trim(),
    ));
  }
  list.sort((a, b) => a.timeSec.compareTo(b.timeSec));
  return list;
}
