/// 视频规则源的**原生 HTML 解析**（N2）：极简 DOM 树 + CSS / XPath 子集求值。
///
/// ## 为什么自己写
/// 书源那套（`services/book_rule/rule_engine.dart`）把选择器交给隐藏的
/// `WebView` 用 `document.querySelectorAll` 求值。规则源的搜索 / 选集是
/// 「发一次 GET → 解析静态 HTML」，**不需要 JS 执行环境**；为了它专门常驻一个
/// 隐藏 WebView，既慢（每次搜索都要载页面等 readyState）又会跟阅读模块抢同
/// 一个引擎实例。项目里也没有 `html` / `csslib` 依赖（`pubspec.yaml` 刻意
/// 不引 HTML 解析包，EPUB 解析也是手写扫描），所以这里跟
/// `utils/bili_html.dart` 同一条路：**手写 tokenizer + 标签栈**，够用即可。
///
/// ## 支持范围（多一句都不做，避免「看起来支持其实静默取空」）
/// - HTML：标签 / 属性（单双引号与裸值）/ 文本 / 注释 / doctype /
///   自闭合与 void 标签 / 常见隐式闭合（`p` `li` `tr` `td` `th` `option`
///   `dt` `dd`）/ `<script>` `<style>` 的 raw text 整段跳过；
///   畸形输入一律「就近闭合」，**永不抛**；
/// - CSS：`tag` / `*` / `#id` / `.class` / `[attr]` / `[attr=v]` /
///   `[attr~=v]` / `[attr^=v]` / `[attr$=v]` / `[attr*=v]`，
///   后代（空格）与直接子（`>`）组合，逗号分组；`:xxx` 伪类**不支持**
///   （解析期判 unsupported，绝不猜语义）；
/// - XPath：`/`、`//`、`*`、`[N]`（1 基，按父节点分组）、`[@attr]`、
///   `[@attr='v']`、`[last()]`、`[contains(@attr,'v')]`、`[starts-with(@attr,'v')]`、
///   `[text()='v']`（单双引号）、轴 `parent::` / `following-sibling::` /
///   `preceding-sibling::` / `child::`、联合 `A | B`（文档顺序合并去重）。
///   `contains(text(),…)` / `following::` / `ancestor::` 等仍然不支持
///   —— 那类规则交给用户改写或等后续版本。
library;

import 'book_rule/selector.dart';

/// 一个元素 / 文本节点。
///
/// 文本节点用 [tag] == [kHtmlTextTag]、内容在 [textData]；元素节点的文字
/// 由 [children] 里的文本节点拼出来（[text]）。
class HtmlNode {
  /// 小写标签名；文本节点为 `#text`，文档根为 `#document`。
  final String tag;

  /// 属性表（键小写；值已做实体解码）。
  final Map<String, String> attributes;

  /// 子节点（保持文档顺序）。
  final List<HtmlNode> children;

  /// 文本节点内容（元素节点为 null）。
  final String? textData;

  /// 父节点（文档根为 null）。
  HtmlNode? parent;

  HtmlNode(
    this.tag, {
    Map<String, String>? attributes,
    List<HtmlNode>? children,
    this.textData,
  })  : attributes = attributes ?? <String, String>{},
        children = children ?? <HtmlNode>[];

  /// 是不是元素节点。
  bool get isElement => tag != kHtmlTextTag && tag != '#document';

  /// 自身文字（不含子元素）：legado 的 `@ownText`。
  ///
  /// 文本节点直接返回内容；元素节点只拼**直接**子文本节点。空白按 HTML
  /// 语义折叠（连续空白 → 一个空格）并去首尾。
  String get ownText {
    if (tag == kHtmlTextTag) return _collapse(textData ?? '');
    final buffer = StringBuffer();
    for (final child in children) {
      if (child.tag == kHtmlTextTag) buffer.write(child.textData ?? '');
    }
    return _collapse(buffer.toString()).trim();
  }

  /// 整棵子树的文字（不含 `script` / `style` / `noscript`）：legado 默认取值。
  String get text {
    if (tag == kHtmlTextTag) return _collapse(textData ?? '');
    final buffer = StringBuffer();
    _collectText(this, buffer);
    return _collapse(buffer.toString()).trim();
  }

  /// 取值助手：按 getter 返回字符串（[HtmlDom.value] 的唯一实现）。
  String? attribute(String name) => attributes[name.toLowerCase()];

  @override
  String toString() => tag == kHtmlTextTag
      ? 'HtmlText("${textData ?? ''}")'
      : 'HtmlNode($tag, ${attributes.length} attrs, '
          '${children.length} children)';
}

/// 文本节点的标签名。
const String kHtmlTextTag = '#text';

/// void 元素（没有结束标签，也不入栈）。
const Set<String> _kVoidTags = {
  'area',
  'base',
  'br',
  'col',
  'embed',
  'hr',
  'img',
  'input',
  'link',
  'meta',
  'param',
  'source',
  'track',
  'wbr',
};

/// 隐式闭合：遇到同名开始标签时先关掉栈顶同名的那个。
///
/// 只收最常见的几个（`<li>a<li>b` / `<p>a<p>b` / 表格行单元格）；其余标签
/// 照常入栈，最终的「就近闭合」处理能兜住多余结束标签。
const Set<String> _kAutoCloseTags = {
  'li',
  'p',
  'tr',
  'td',
  'th',
  'option',
  'dt',
  'dd',
};

/// raw text 元素：内容按纯文本读到对应结束标签为止（标签本身不入文本树）。
const Set<String> _kRawTextTags = {'script', 'style', 'textarea', 'title'};

/// 不参与 `text` 取值的标签（脚本 / 样式 / 兜底内容）。
const Set<String> _kTextSkipTags = {'script', 'style', 'noscript'};

/// 解析一份 HTML，返回 `#document` 根节点；**永不抛异常**。
HtmlNode parseHtml(String html) {
  final root = HtmlNode('#document');
  final stack = <HtmlNode>[root];
  final source = html;
  var i = 0;

  void addText(String raw) {
    if (raw.isEmpty) return;
    final decoded = decodeHtmlEntities(raw);
    if (decoded.trim().isEmpty) {
      // 纯空白文本：保留成单个空格。不保留的话 `a<b>b` 这种紧贴的标签会
      // 变成 `ab`，搜索结果里两个字段粘一起。
      stack.last.children.add(HtmlNode(kHtmlTextTag, textData: ' '));
      return;
    }
    stack.last.children.add(HtmlNode(kHtmlTextTag, textData: decoded));
  }

  while (i < source.length) {
    final lt = source.indexOf('<', i);
    if (lt < 0) {
      addText(source.substring(i));
      break;
    }
    if (lt > i) addText(source.substring(i, lt));
    // 注释 / doctype / 处理指令
    if (source.startsWith('<!--', lt)) {
      final end = source.indexOf('-->', lt + 4);
      i = end < 0 ? source.length : end + 3;
      continue;
    }
    if (source.startsWith('<!', lt) || source.startsWith('<?', lt)) {
      final end = source.indexOf('>', lt + 2);
      i = end < 0 ? source.length : end + 1;
      continue;
    }
    // 结束标签
    if (source.startsWith('</', lt)) {
      final end = source.indexOf('>', lt + 2);
      if (end < 0) {
        addText(source.substring(lt));
        break;
      }
      final name = source
          .substring(lt + 2, end)
          .trim()
          .split(RegExp(r'\s+'))
          .first
          .toLowerCase();
      _closeTag(stack, name);
      i = end + 1;
      continue;
    }
    // 开始标签：`<` 后面不是字母（也不是上面几种）→ 当纯文本
    final nameMatch = RegExp(r'[A-Za-z][\w:.-]*').matchAsPrefix(source, lt + 1);
    if (nameMatch == null) {
      addText('<');
      i = lt + 1;
      continue;
    }
    final tag = nameMatch.group(0)!.toLowerCase();
    final tagEnd = _findTagEnd(source, nameMatch.end);
    if (tagEnd < 0) {
      // 没有 `>` 的畸形片段：整段当文本，绝不吞掉后面的内容
      addText(source.substring(lt));
      break;
    }
    final rest = source.substring(nameMatch.end, tagEnd);
    final selfClosing = rest.trimRight().endsWith('/');
    final attrs = _parseAttributes(rest);

    // 隐式闭合：`<li>a<li>b` 里第二个 li 先关掉第一个
    if (_kAutoCloseTags.contains(tag) && stack.last.tag == tag) {
      stack.removeLast();
    }

    final node = HtmlNode(tag, attributes: attrs);
    node.parent = stack.last;
    stack.last.children.add(node);

    i = tagEnd + 1;
    if (selfClosing || _kVoidTags.contains(tag)) continue;

    if (_kRawTextTags.contains(tag)) {
      // raw text：找到 `</tag`（大小写不敏感），中间内容整段当文本
      final closeIndex = _indexOfCloseTag(source, tag, i);
      if (closeIndex < 0) {
        node.children
            .add(HtmlNode(kHtmlTextTag, textData: source.substring(i)));
        i = source.length;
        break;
      }
      node.children.add(HtmlNode(
        kHtmlTextTag,
        textData: decodeHtmlEntities(source.substring(i, closeIndex)),
      ));
      final after = source.indexOf('>', closeIndex);
      i = after < 0 ? source.length : after + 1;
      continue;
    }
    stack.add(node);
  }
  return root;
}

/// 找开始标签的 `>`（跳过引号里的 `>`）。
int _findTagEnd(String source, int from) {
  var quote = '';
  for (var i = from; i < source.length; i++) {
    final ch = source[i];
    if (quote.isNotEmpty) {
      if (ch == quote) quote = '';
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch == '>') {
      return i;
    }
  }
  return -1;
}

/// 找 `</tag`（大小写不敏感）的起始下标；没有返回 -1。
int _indexOfCloseTag(String source, String tag, int from) {
  final lower = source.toLowerCase();
  final needle = '</$tag';
  final index = lower.indexOf(needle, from);
  return index;
}

/// 解析属性串；重复键取第一个（与浏览器一致），值做实体解码。
Map<String, String> _parseAttributes(String raw) {
  final out = <String, String>{};
  var i = 0;
  final text = raw;
  while (i < text.length) {
    // 跳过空白与自闭合斜杠
    while (i < text.length &&
        (text[i].trim().isEmpty || text[i] == '/')) {
      i++;
    }
    if (i >= text.length) break;
    final nameStart = i;
    while (i < text.length &&
        text[i].trim().isNotEmpty &&
        text[i] != '=' &&
        text[i] != '/' &&
        text[i] != '>') {
      i++;
    }
    if (i == nameStart) {
      i++;
      continue;
    }
    final name = text.substring(nameStart, i).toLowerCase();
    while (i < text.length && text[i].trim().isEmpty) {
      i++;
    }
    var value = '';
    if (i < text.length && text[i] == '=') {
      i++;
      while (i < text.length && text[i].trim().isEmpty) {
        i++;
      }
      if (i < text.length && (text[i] == '"' || text[i] == "'")) {
        final quote = text[i];
        i++;
        final valueStart = i;
        while (i < text.length && text[i] != quote) {
          i++;
        }
        value = text.substring(valueStart, i);
        if (i < text.length) i++; // 跳过收尾引号
      } else {
        final valueStart = i;
        while (i < text.length &&
            text[i].trim().isNotEmpty &&
            text[i] != '>' &&
            text[i] != '/') {
          i++;
        }
        value = text.substring(valueStart, i);
      }
    }
    out.putIfAbsent(name, () => decodeHtmlEntities(value));
  }
  return out;
}

/// 关闭标签：从栈顶向下找最近的同名元素，把中间未闭合的一并收口。
void _closeTag(List<HtmlNode> stack, String tag) {
  if (tag.isEmpty) return;
  for (var i = stack.length - 1; i > 0; i--) {
    if (stack[i].tag == tag) {
      stack.length = i; // 弹出 i 及其之上的所有节点
      return;
    }
  }
  // 找不到对应开始标签（多余的 `</div>`）：忽略
}

/// 实体解码（够用即可：命名实体 + 十进制 / 十六进制数字实体）。
String decodeHtmlEntities(String raw) {
  if (!raw.contains('&')) return raw;
  return raw.replaceAllMapped(RegExp(r'&(#x?[0-9A-Fa-f]+|[A-Za-z]+);'), (m) {
    final body = m.group(1)!;
    if (body.startsWith('#x') || body.startsWith('#X')) {
      final code = int.tryParse(body.substring(2), radix: 16);
      return code == null ? m.group(0)! : String.fromCharCode(code);
    }
    if (body.startsWith('#')) {
      final code = int.tryParse(body.substring(1));
      return code == null ? m.group(0)! : String.fromCharCode(code);
    }
    return _kNamedEntities[body] ?? m.group(0)!;
  });
}

/// 常见命名实体（`&nbsp;` 是 U+00A0，折叠时按空白处理）。
const Map<String, String> _kNamedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': '\u00A0',
  'copy': '©',
  'reg': '®',
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'middot': '·',
  'laquo': '«',
  'raquo': '»',
  'ldquo': '“',
  'rdquo': '”',
  'lsquo': '‘',
  'rsquo': '’',
  'times': '×',
};

void _collectText(HtmlNode node, StringBuffer buffer) {
  if (node.tag == kHtmlTextTag) {
    buffer.write(node.textData ?? '');
    return;
  }
  if (_kTextSkipTags.contains(node.tag)) return;
  for (final child in node.children) {
    _collectText(child, buffer);
  }
}

String _collapse(String raw) =>
    raw.replaceAll(RegExp(r'[\s\u00A0]+'), ' ').trim();

/// 文档里所有元素（文档顺序，不含文本节点）。
Iterable<HtmlNode> allElements(HtmlNode root) sync* {
  for (final child in root.children) {
    if (child.tag == kHtmlTextTag) continue;
    yield child;
    yield* allElements(child);
  }
}

// ===========================================================================
// 取值：SelectorValue → 节点 / 字符串
// ===========================================================================

/// 一条选择器的求值结果：命中的节点 + 该节点按 getter 取到的值。
class HtmlHit {
  final HtmlNode node;

  /// 按 getter 取到的值（可能为空串；单测与调用方都看这个）。
  final String value;

  const HtmlHit(this.node, this.value);

  @override
  String toString() => 'HtmlHit(${node.tag} → "$value")';
}

/// 在 [root] 上求值一条 [SelectorValue]（**永不抛**）。
///
/// 语义按 legado 对齐：
/// - `css:` / `xpath:` 在 root 的子树里找**元素列表**；
/// - `@text` 这类只有后缀、没有查询串的规则（`kind: self`）取 root 自身；
/// - `children` 取 root 的直接子元素；
/// - `text.xxx` 按「自身文字包含 xxx」筛；
/// - `||` 结果为空才换下一支；`&&` 两支都取并拼接；`%%` 按行交错；
/// - `.N` / `!N` 在「本段」结果上选 / 排除；
/// - `@` 链式在上一段结果上继续收窄，最后一段照常取值。
///
/// 结果**保序**（文档顺序），同一节点不重复返回。
List<HtmlHit> evaluateSelector(HtmlNode root, SelectorValue selector) {
  try {
    return _evaluate(root, selector);
  } catch (_) {
    // 解析层/求值层自身的 bug 也不该冒到页面：当成「这一条取不到」
    return const [];
  }
}

List<HtmlHit> _evaluate(HtmlNode root, SelectorValue selector) {
  var out = _evaluateHead(root, selector);
  // `||` 回退链：前一支**取不到**才换下一支（空结果，不是空字符串）
  if (out.isEmpty) {
    for (final fallback in selector.fallbacks) {
      out = _evaluate(root, fallback);
      if (out.isNotEmpty) return _dedupeHits(out);
    }
  }
  // `&&` 并列：各支结果依次拼接（legado 是按 `\n` 拼字符串；列表这里按条目追加）
  if (selector.concat.isNotEmpty) {
    final merged = <HtmlHit>[...out];
    for (final branch in selector.concat) {
      merged.addAll(_evaluate(root, branch));
    }
    out = merged;
  }
  // `%%` 交叉：外层长度取**第一支**，后面的支多出来的行丢掉（legado 同义）
  if (selector.interleave.isNotEmpty) {
    final branches = <List<HtmlHit>>[
      out,
      for (final branch in selector.interleave) _evaluate(root, branch),
    ];
    final merged = <HtmlHit>[];
    for (var i = 0; i < branches.first.length; i++) {
      for (final branch in branches) {
        if (i < branch.length) merged.add(branch[i]);
      }
    }
    out = merged;
  }
  return _dedupeHits(out);
}

List<HtmlHit> _evaluateHead(HtmlNode root, SelectorValue selector) {
  switch (selector.kind) {
    case SelectorKind.none:
      return const [];
    case SelectorKind.self:
      return [HtmlHit(root, _getterValue(root, selector))];
    case SelectorKind.children:
      return [
        for (final child in root.children)
          if (child.isElement) HtmlHit(child, _getterValue(child, selector)),
      ];
    case SelectorKind.textFilter:
      final needle = selector.query;
      return [
        for (final node in allElements(root))
          if (node.ownText.contains(needle))
            HtmlHit(node, _getterValue(node, selector)),
      ];
    case SelectorKind.regex:
      final pattern = _compileRegExp(selector.query);
      if (pattern == null) return const [];
      final match = pattern.firstMatch(root.text);
      if (match == null) return const [];
      final value = match.groupCount >= 1 ? (match.group(1) ?? '') : match.group(0)!;
      return [HtmlHit(root, _applySuffix(value, selector))];
    case SelectorKind.css:
      final nodes = _selectCss(root, selector.query);
      return _hitsOf(nodes, selector);
    case SelectorKind.xpath:
      final nodes = selectXPath(root, selector.query);
      return _hitsOf(nodes, selector);
    case SelectorKind.jsonPath:
    case SelectorKind.js:
    case SelectorKind.unsupported:
      return const [];
  }
}

List<HtmlHit> _hitsOf(List<HtmlNode> nodes, SelectorValue selector) {
  var list = nodes;
  if (selector.indexes.isNotEmpty) {
    list = _applyIndexes(list, selector.indexes, selector.indexExclude);
  }
  // `@` 链式：在上一段命中的**节点**上继续收窄。
  //
  // ⚠️ 取值后缀（`@href` / `@text`）在 `parseSelector` 里挂在**整条规则**上
  // （见 `class.row@a.1@href` 的解析结果：attr 在 head、steps 只有查询串），
  // 所以最后一步取到节点后要用 **head 的 getter** 再取一次值 —— 拿 step 的
  // 默认 `text` 会把「链接」变成「链接文字」。
  if (selector.steps.isNotEmpty) {
    var current = list;
    for (final step in selector.steps) {
      final next = <HtmlNode>[];
      for (final node in current) {
        for (final hit in _evaluate(node, step)) {
          next.add(hit.node);
        }
      }
      current = _dedupeNodes(next);
    }
    list = current;
  }
  return [
    for (final node in list) HtmlHit(node, _getterValue(node, selector)),
  ];
}

List<HtmlNode> _dedupeNodes(List<HtmlNode> nodes) {
  final seen = <HtmlNode>{};
  return [
    for (final node in nodes)
      if (seen.add(node)) node,
  ];
}

List<HtmlHit> _dedupeHits(List<HtmlHit> hits) {
  final seen = <String>{};
  final out = <HtmlHit>[];
  for (final hit in hits) {
    final key = '${identityHashCode(hit.node)}|${hit.value}';
    if (!seen.add(key)) continue;
    out.add(hit);
  }
  return out;
}

String _getterValue(HtmlNode node, SelectorValue selector) {
  final getter = selector.getter;
  String raw;
  if (getter == 'text') {
    raw = node.text;
  } else if (getter == 'ownText') {
    raw = node.ownText;
  } else if (getter == 'html') {
    raw = innerHtml(node);
  } else if (getter == 'all') {
    raw = outerHtml(node);
  } else if (getter == 'textNodes') {
    raw = _textNodesOf(node);
  } else {
    raw = node.attribute(getter) ?? '';
  }
  return _applySuffix(raw, selector);
}

String _textNodesOf(HtmlNode node) => [
      for (final child in node.children)
        if (child.tag == kHtmlTextTag) child.textData ?? '',
    ].join('\n');

String _applySuffix(String value, SelectorValue selector) {
  final pattern = selector.suffixRegex;
  if (pattern == null) return value;
  final re = _compileRegExp(pattern);
  if (re == null) return value;
  final replacement = selector.suffixReplacement ?? '';
  try {
    if (selector.suffixReplaceFirst) {
      return value.replaceFirstMapped(re, (m) => _expandReplacement(m, replacement));
    }
    return value.replaceAllMapped(re, (m) => _expandReplacement(m, replacement));
  } catch (_) {
    return value;
  }
}

/// `$1` / `\1` 两种写法都认（legado 规则里两种都有）。
String _expandReplacement(Match match, String template) {
  final buffer = StringBuffer();
  var i = 0;
  while (i < template.length) {
    final ch = template[i];
    if ((ch == r'$' || ch == r'\') && i + 1 < template.length) {
      final next = template[i + 1];
      if (next == r'$') {
        buffer.write(r'$');
        i += 2;
        continue;
      }
      final digits = RegExp(r'\d+').matchAsPrefix(template, i + 1);
      if (digits != null) {
        final index = int.tryParse(digits.group(0)!);
        if (index != null && index <= match.groupCount) {
          buffer.write(match.group(index) ?? '');
          i = digits.end;
          continue;
        }
      }
    }
    buffer.write(ch);
    i++;
  }
  return buffer.toString();
}

RegExp? _compileRegExp(String source) {
  try {
    return RegExp(source, multiLine: true);
  } catch (_) {
    return null;
  }
}

List<HtmlNode> _applyIndexes(
  List<HtmlNode> nodes,
  List<int> indexes,
  bool exclude,
) {
  final out = <HtmlNode>[];
  final picked = <int>{};
  for (final raw in indexes) {
    final index = raw < 0 ? nodes.length + raw : raw;
    if (index < 0 || index >= nodes.length) continue;
    picked.add(index);
  }
  for (var i = 0; i < nodes.length; i++) {
    if (exclude ? !picked.contains(i) : picked.contains(i)) out.add(nodes[i]);
  }
  return out;
}

/// `innerHTML`（不含自身标签）。
String innerHtml(HtmlNode node) {
  final buffer = StringBuffer();
  for (final child in node.children) {
    _writeNode(child, buffer);
  }
  return buffer.toString();
}

/// `outerHTML`（含自身标签）。
String outerHtml(HtmlNode node) {
  final buffer = StringBuffer();
  _writeNode(node, buffer);
  return buffer.toString();
}

void _writeNode(HtmlNode node, StringBuffer buffer) {
  if (node.tag == kHtmlTextTag) {
    buffer.write(_escapeText(node.textData ?? ''));
    return;
  }
  if (node.tag == '#document') {
    for (final child in node.children) {
      _writeNode(child, buffer);
    }
    return;
  }
  buffer.write('<${node.tag}');
  node.attributes.forEach((key, value) {
    buffer.write(' $key="${_escapeAttr(value)}"');
  });
  if (_kVoidTags.contains(node.tag) && node.children.isEmpty) {
    buffer.write('>');
    return;
  }
  buffer.write('>');
  for (final child in node.children) {
    _writeNode(child, buffer);
  }
  buffer.write('</${node.tag}>');
}

String _escapeText(String raw) => raw
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _escapeAttr(String raw) => raw
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;');

// ===========================================================================
// CSS 选择器（子集）
// ===========================================================================

/// 一条复合选择器（`div.a#b[href]`）。
class _Compound {
  String? tag;
  String? id;
  final List<String> classes = [];
  final List<_AttrSelector> attrs = [];

  bool matches(HtmlNode node) {
    if (tag != null && node.tag != tag) return false;
    if (id != null && node.attribute('id') != id) return false;
    for (final cls in classes) {
      final raw = node.attribute('class') ?? '';
      if (!raw.split(RegExp(r'\s+')).contains(cls)) return false;
    }
    for (final attr in attrs) {
      if (!attr.matches(node)) return false;
    }
    return true;
  }
}

class _AttrSelector {
  final String name;
  final String? op;
  final String? value;

  const _AttrSelector(this.name, {this.op, this.value});

  bool matches(HtmlNode node) {
    final actual = node.attribute(name);
    if (actual == null) return false;
    if (op == null) return true;
    final expected = value ?? '';
    switch (op) {
      case '=':
        return actual == expected;
      case '~=':
        return actual.split(RegExp(r'\s+')).contains(expected);
      case '^=':
        return expected.isNotEmpty && actual.startsWith(expected);
      case r'$=':
        return expected.isNotEmpty && actual.endsWith(expected);
      case '*=':
        return expected.isNotEmpty && actual.contains(expected);
      case '|=':
        return actual == expected || actual.startsWith('$expected-');
      default:
        return false;
    }
  }
}

/// 解析并求值 CSS 选择器；解析失败返回空列表（不抛）。
List<HtmlNode> _selectCss(HtmlNode root, String query) {
  final groups = _parseCssGroups(query);
  if (groups.isEmpty) return const [];
  final out = <HtmlNode>[];
  final seen = <HtmlNode>{};
  for (final node in allElements(root)) {
    for (final group in groups) {
      if (_matchComplex(node, group.compounds, group.combinators,
          group.compounds.length - 1)) {
        if (seen.add(node)) out.add(node);
        break;
      }
    }
  }
  return out;
}

class _CssGroup {
  final List<_Compound> compounds;
  final List<String> combinators; // combinators[i] 连接 compounds[i] 与 [i+1]

  const _CssGroup(this.compounds, this.combinators);
}

/// 解析 selector-list；任何不认识的语法都让整组失效（宁可「不支持」）。
List<_CssGroup> _parseCssGroups(String query) {
  final groups = <_CssGroup>[];
  for (final part in query.split(',')) {
    final text = part.trim();
    if (text.isEmpty) continue;
    final compounds = <_Compound>[];
    final combinators = <String>[];
    var i = 0;
    var pendingCombinator = '';
    var sawSpace = false;
    var first = true;
    while (i < text.length) {
      final ch = text[i];
      if (ch.trim().isEmpty) {
        sawSpace = true;
        i++;
        continue;
      }
      if (ch == '>') {
        pendingCombinator = '>';
        sawSpace = false;
        i++;
        continue;
      }
      if (!first) {
        final comb = pendingCombinator.isNotEmpty
            ? pendingCombinator
            : (sawSpace ? ' ' : '');
        if (comb.isEmpty) return const []; // `divspan` 这种粘连视为语法错误
        combinators.add(comb);
      }
      final parsed = _parseCompound(text, i);
      if (parsed == null) return const [];
      compounds.add(parsed.compound);
      i = parsed.end;
      pendingCombinator = '';
      sawSpace = false;
      first = false;
    }
    if (compounds.isEmpty) continue;
    if (combinators.length != compounds.length - 1) return const [];
    groups.add(_CssGroup(compounds, combinators));
  }
  return groups;
}

class _ParsedCompound {
  final _Compound compound;
  final int end;

  const _ParsedCompound(this.compound, this.end);
}

_ParsedCompound? _parseCompound(String text, int start) {
  final compound = _Compound();
  var i = start;
  var consumed = false;
  // 标签 / 通配
  if (i < text.length && text[i] == '*') {
    i++;
    consumed = true;
  } else {
    final tag = RegExp(r'[A-Za-z][\w-]*').matchAsPrefix(text, i);
    if (tag != null) {
      compound.tag = tag.group(0)!.toLowerCase();
      i = tag.end;
      consumed = true;
    }
  }
  while (i < text.length) {
    final ch = text[i];
    if (ch == '.') {
      final name = RegExp(r'[\w-]+').matchAsPrefix(text, i + 1);
      if (name == null) return null;
      compound.classes.add(name.group(0)!);
      i = name.end;
      consumed = true;
    } else if (ch == '#') {
      final name = RegExp(r'[\w-]+').matchAsPrefix(text, i + 1);
      if (name == null) return null;
      compound.id = name.group(0)!;
      i = name.end;
      consumed = true;
    } else if (ch == '[') {
      final close = text.indexOf(']', i + 1);
      if (close < 0) return null;
      final body = text.substring(i + 1, close).trim();
      final attr = _parseAttrSelector(body);
      if (attr == null) return null;
      compound.attrs.add(attr);
      i = close + 1;
      consumed = true;
    } else {
      break;
    }
  }
  if (!consumed) return null;
  return _ParsedCompound(compound, i);
}

_AttrSelector? _parseAttrSelector(String body) {
  final match = RegExp(
    r'''^([\w:-]+)\s*(?:(~=|\^=|\$=|\*=|\|=|=)\s*(?:"([^"]*)"|'([^']*)'|([^\s"']+)))?$''',
  ).firstMatch(body);
  if (match == null) return null;
  final name = match.group(1)!.toLowerCase();
  final op = match.group(2);
  final value = match.group(3) ?? match.group(4) ?? match.group(5);
  return _AttrSelector(name, op: op, value: value);
}

bool _matchComplex(
  HtmlNode node,
  List<_Compound> compounds,
  List<String> combinators,
  int index,
) {
  if (!compounds[index].matches(node)) return false;
  if (index == 0) return true;
  final comb = combinators[index - 1];
  if (comb == '>') {
    final parent = node.parent;
    if (parent == null || !parent.isElement) return false;
    return _matchComplex(parent, compounds, combinators, index - 1);
  }
  for (var p = node.parent; p != null && p.isElement; p = p.parent) {
    if (_matchComplex(p, compounds, combinators, index - 1)) return true;
  }
  return false;
}

// ===========================================================================
// XPath（子集）
// ===========================================================================

/// 本版支持的 XPath 轴。
enum _XPathAxis { child, parent, followingSibling, precedingSibling }

/// 一条 XPath 步：`//` 或 `/` + 轴 + 标签名 + 谓词。
class _XPathStep {
  final bool descendant; // true = `//`，false = `/`
  final _XPathAxis axis;
  final String tag; // '*' = 任意
  final List<String> predicates;

  const _XPathStep(
    this.descendant,
    this.tag,
    this.predicates, {
    this.axis = _XPathAxis.child,
  });
}

/// 求值 XPath 子集；不支持的写法返回空列表。
///
/// 联合 `A | B`：各支分别求值，再按 **HTML 文档顺序**合并去重——不是按
/// 表达式里 A、B 的书写顺序（同一条规则换一下两支的先后，结果顺序不该变）。
List<HtmlNode> selectXPath(HtmlNode root, String query) {
  final branches = _splitXPathUnion(query);
  if (branches.isEmpty) return const [];
  final merged = <HtmlNode>[];
  final seen = <HtmlNode>{};
  for (final branch in branches) {
    final steps = _parseXPath(branch);
    if (steps == null) continue;
    for (final node in _evalXPathSteps(root, steps)) {
      if (seen.add(node)) merged.add(node);
    }
  }
  if (merged.isEmpty) return const [];
  return _sortInDocumentOrder(root, merged);
}

/// 按步骤求值单支 XPath。
List<HtmlNode> _evalXPathSteps(HtmlNode root, List<_XPathStep> steps) {
  var nodes = <HtmlNode>[root];
  for (final step in steps) {
    final candidates = <HtmlNode>[];
    for (final node in nodes) {
      switch (step.axis) {
        case _XPathAxis.child:
          if (step.descendant) {
            candidates.addAll(allElements(node));
          } else {
            for (final child in node.children) {
              if (child.isElement) candidates.add(child);
            }
          }
        case _XPathAxis.parent:
          final parent = node.parent;
          if (parent != null && parent.isElement) candidates.add(parent);
        case _XPathAxis.followingSibling:
          final parent = node.parent;
          if (parent != null) {
            final start = parent.children.indexOf(node);
            if (start >= 0) {
              for (var i = start + 1; i < parent.children.length; i++) {
                final sibling = parent.children[i];
                if (sibling.isElement) candidates.add(sibling);
              }
            }
          }
        case _XPathAxis.precedingSibling:
          final parent = node.parent;
          if (parent != null) {
            final end = parent.children.indexOf(node);
            if (end >= 0) {
              // 轴本身是反向轴，但节点集合按文档顺序收集（与最终结果一致）
              for (var i = 0; i < end; i++) {
                final sibling = parent.children[i];
                if (sibling.isElement) candidates.add(sibling);
              }
            }
          }
      }
    }
    final unique = _dedupeNodes(candidates);
    var result = <HtmlNode>[
      for (final node in unique)
        if (step.tag == '*' || node.tag == step.tag) node,
    ];
    // `[N]` / `[last()]` 按父节点分组（XPath 语义）；属性谓词不分
    for (final predicate in step.predicates) {
      result = _applyXPathPredicate(result, predicate);
      if (result.isEmpty) break;
    }
    nodes = result;
    if (nodes.isEmpty) return const [];
  }
  return nodes;
}

/// 顶层 `|` 切联合（引号 / `[]` / `()` 里的不算）。
List<String> _splitXPathUnion(String query) {
  final out = <String>[];
  final buffer = StringBuffer();
  var depth = 0;
  var quote = '';
  for (var i = 0; i < query.length; i++) {
    final ch = query[i];
    if (quote.isNotEmpty) {
      buffer.write(ch);
      if (ch == quote) quote = '';
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
      buffer.write(ch);
      continue;
    }
    if (ch == '[' || ch == '(') {
      depth++;
    } else if (ch == ']' || ch == ')') {
      if (depth > 0) depth--;
    } else if (ch == '|' && depth == 0) {
      final part = buffer.toString().trim();
      if (part.isNotEmpty) out.add(part);
      buffer.clear();
      continue;
    }
    buffer.write(ch);
  }
  final last = buffer.toString().trim();
  if (last.isNotEmpty) out.add(last);
  return out;
}

/// 联合结果按 HTML 文档顺序排序（同一节点只留一份，由调用方去重）。
List<HtmlNode> _sortInDocumentOrder(HtmlNode root, List<HtmlNode> nodes) {
  if (nodes.length <= 1) return nodes;
  final order = <HtmlNode, int>{};
  var index = 0;
  void visit(HtmlNode node) {
    order[node] = index++;
    for (final child in node.children) {
      visit(child);
    }
  }

  visit(root);
  final indexed = <(int, int, HtmlNode)>[
    for (var i = 0; i < nodes.length; i++)
      (order[nodes[i]] ?? ((1 << 30) + i), i, nodes[i]),
  ];
  indexed.sort((a, b) {
    final byOrder = a.$1.compareTo(b.$1);
    return byOrder != 0 ? byOrder : a.$2.compareTo(b.$2);
  });
  return [for (final item in indexed) item.$3];
}

List<HtmlNode> _applyXPathPredicate(List<HtmlNode> nodes, String predicate) {
  final text = predicate.trim();
  if (text == 'last()') {
    final byParent = <HtmlNode, List<HtmlNode>>{};
    for (final node in nodes) {
      final parent = node.parent ?? node;
      byParent.putIfAbsent(parent, () => []).add(node);
    }
    return [
      for (final entry in byParent.entries)
        if (entry.value.isNotEmpty) entry.value.last,
    ];
  }
  final position = int.tryParse(text);
  if (position != null) {
    final byParent = <HtmlNode, List<HtmlNode>>{};
    for (final node in nodes) {
      final parent = node.parent ?? node;
      byParent.putIfAbsent(parent, () => []).add(node);
    }
    final out = <HtmlNode>[];
    for (final entry in byParent.entries) {
      final idx = position - 1;
      if (idx >= 0 && idx < entry.value.length) out.add(entry.value[idx]);
    }
    return out;
  }
  final hasAttr = RegExp(r'^@([\w:-]+)$').firstMatch(text);
  if (hasAttr != null) {
    final name = hasAttr.group(1)!.toLowerCase();
    return [
      for (final node in nodes)
        if (node.attribute(name) != null) node,
    ];
  }
  final equals = RegExp(
    r'''^@([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')$''',
  ).firstMatch(text);
  if (equals != null) {
    final name = equals.group(1)!.toLowerCase();
    final value = equals.group(2) ?? equals.group(3) ?? '';
    return [
      for (final node in nodes)
        if (node.attribute(name) == value) node,
    ];
  }
  // `contains(@class,'x')` / `starts-with(@id,'play')`：XPath 1.0 的字符串函数，
  // 只看**属性值**（视频规则里最常见的两种写法，语义没有歧义）。
  // 说明：`contains(text(),'x')` 仍然不支持（那要看文本节点，见文件头的边界）。
  final fn = RegExp(
    r'''^(contains|starts-with)\s*\(\s*@([\w:-]+)\s*,\s*(?:"([^"]*)"|'([^']*)')\s*\)$''',
  ).firstMatch(text);
  if (fn != null) {
    final kind = fn.group(1)!;
    final name = fn.group(2)!.toLowerCase();
    final value = fn.group(3) ?? fn.group(4) ?? '';
    return [
      for (final node in nodes)
        if (_attrMatches(node.attribute(name), value, kind)) node,
    ];
  }
  // `text()='1'` / `text()="1"`：看节点自身文字（直接子文本节点，折叠空白后
  // 去首尾；`<a> 1 </a>` 与 `<a>1</a>` 都算 1）。
  final textEquals = RegExp(
    r'''^text\(\)\s*=\s*(?:"([^"]*)"|'([^']*)')$''',
    caseSensitive: false,
  ).firstMatch(text);
  if (textEquals != null) {
    final value = textEquals.group(1) ?? textEquals.group(2) ?? '';
    return [
      for (final node in nodes)
        if (node.ownText == value) node,
    ];
  }
  return const [];
}

/// `contains` / `starts-with` 的判定；属性不存在时一律不匹配。
bool _attrMatches(String? raw, String needle, String kind) {
  if (raw == null) return false;
  return kind == 'contains' ? raw.contains(needle) : raw.startsWith(needle);
}

List<_XPathStep>? _parseXPath(String query) {
  var text = query.trim();
  if (text.isEmpty) return null;
  // 去掉结尾的 `/text()` / `/@href` 这类取值（legado 里由后缀表达，不在这里）
  final steps = <_XPathStep>[];
  var i = 0;
  var descendant = false;
  if (text.startsWith('/')) {
    descendant = text.startsWith('//');
    i = descendant ? 2 : 1;
  } else {
    // 不以 / 开头：当成相对路径，按 `/` 处理
    descendant = false;
  }
  if (i >= text.length) return null;
  while (i < text.length) {
    // 可选轴前缀：`parent::` / `following-sibling::` / `preceding-sibling::` /
    // `child::`；其它轴（`following::` / `ancestor::` 等）明确判解析失败。
    var axis = _XPathAxis.child;
    final axisMatch = RegExp(r'([A-Za-z][\w-]*)::').matchAsPrefix(text, i);
    if (axisMatch != null) {
      final name = axisMatch.group(1)!.toLowerCase();
      switch (name) {
        case 'child':
          axis = _XPathAxis.child;
        case 'parent':
          axis = _XPathAxis.parent;
        case 'following-sibling':
          axis = _XPathAxis.followingSibling;
        case 'preceding-sibling':
          axis = _XPathAxis.precedingSibling;
        default:
          return null;
      }
      i = axisMatch.end;
    }
    final tagMatch = RegExp(r'(\*|[A-Za-z][\w:-]*)').matchAsPrefix(text, i);
    if (tagMatch == null) return null;
    final tag = tagMatch.group(1)!.toLowerCase();
    i = tagMatch.end;
    final predicates = <String>[];
    while (i < text.length && text[i] == '[') {
      final close = _matchingBracket(text, i);
      if (close < 0) return null;
      predicates.add(text.substring(i + 1, close));
      i = close + 1;
    }
    steps.add(_XPathStep(descendant, tag, predicates, axis: axis));
    if (i >= text.length) break;
    if (text[i] != '/') return null;
    descendant = i + 1 < text.length && text[i + 1] == '/';
    i += descendant ? 2 : 1;
    if (i >= text.length) return null;
  }
  return steps.isEmpty ? null : steps;
}

int _matchingBracket(String text, int open) {
  var depth = 0;
  var quote = '';
  for (var i = open; i < text.length; i++) {
    final ch = text[i];
    if (quote.isNotEmpty) {
      if (ch == quote) quote = '';
      continue;
    }
    if (ch == '"' || ch == "'") {
      quote = ch;
    } else if (ch == '[') {
      depth++;
    } else if (ch == ']') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}
