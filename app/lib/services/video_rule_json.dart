/// 规则源 JSONPath 子集（U 批）：给 Kazumi `api` 模式规则用。
///
/// ## 只做 Kazumi 真用到的子集
/// 对照 Kazumi `lib/services/plugin/api_rule_strategy.dart` 的 `RestrictedJsonPath`：
/// - `$.a.b`（属性名允许 `[A-Za-z0-9_$-]`）；
/// - `$.a[0]`（非负整数下标）；
/// - `$.a[*]`（数组通配；Map 上按值集合处理）；
/// - `$['k']` / `$["k"]`（带引号的键，支持 `\` 转义）。
///
/// 其余写法一律**静态判不支持并给出可读原因**（不静默返回 null）：
/// - `..` 递归下降；
/// - `[?(...)]` 过滤表达式；
/// - `[a:b]` 切片；
/// - `.*`、负下标、空片段、缺 `$` 开头、缺 `]` 等。
///
/// 求值失败 / 解析失败**永不抛**：`evalJsonPath` 返回 null，
/// `evalJsonPathAll` 返回空列表。静态判定用 [jsonPathProblem]。
library;

/// JSONPath 静态检查：支持返回 null，不支持 / 语法错返回一句可读原因。
String? jsonPathProblem(String path) {
  if (path.isEmpty) return 'JSONPath 不能为空';
  if (!path.startsWith(r'$')) return 'JSONPath 必须以 \$ 开头：$path';
  var index = 1;
  while (index < path.length) {
    final char = path[index];
    if (char == '.') {
      if (index + 1 < path.length && path[index + 1] == '.') {
        return 'JSONPath 的递归下降 .. 暂不支持：$path';
      }
      index++;
      final start = index;
      while (index < path.length &&
          RegExp(r'[A-Za-z0-9_$-]').hasMatch(path[index])) {
        index++;
      }
      if (index == start) return '不支持的 JSONPath：$path';
      continue;
    }
    if (char == '[') {
      final end = _findBracketEnd(path, index);
      if (end < 0) return 'JSONPath 缺少 ]：$path';
      final content = path.substring(index + 1, end).trim();
      if (content == '*') {
        index = end + 1;
        continue;
      }
      if (content.startsWith('?')) {
        return 'JSONPath 的过滤表达式 [?(…)] 暂不支持：[$content]';
      }
      if (_looksLikeSlice(content)) {
        return 'JSONPath 的切片 [a:b] 暂不支持：[$content]';
      }
      if (RegExp(r'^\d+$').hasMatch(content)) {
        index = end + 1;
        continue;
      }
      if (content.length >= 2 &&
          ((content.startsWith("'") && content.endsWith("'")) ||
              (content.startsWith('"') && content.endsWith('"')))) {
        index = end + 1;
        continue;
      }
      return '不支持的 JSONPath 片段：[$content]';
    }
    return '不支持的 JSONPath：$path';
  }
  return null;
}

/// 求值 JSONPath 子集，返回**全部**命中值（保序；解析失败返回空列表）。
List<Object?> evalJsonPathAll(Object? root, String path) {
  final tokens = _parseTokens(path);
  if (tokens == null) return const [];
  var current = <Object?>[root];
  for (final token in tokens) {
    final next = <Object?>[];
    for (final value in current) {
      if (token.kind == _TokenKind.property) {
        if (value is Map && value.containsKey(token.key)) {
          next.add(value[token.key]);
        }
      } else if (token.kind == _TokenKind.position) {
        if (value is List && token.index >= 0 && token.index < value.length) {
          next.add(value[token.index]);
        }
      } else {
        if (value is List) {
          next.addAll(value);
        } else if (value is Map) {
          next.addAll(value.values);
        }
      }
    }
    current = next;
    if (current.isEmpty) break;
  }
  return current;
}

/// 求值 JSONPath 子集，返回第一个命中值；失败 / 无命中返回 null。
Object? evalJsonPath(Object? root, String path) {
  final all = evalJsonPathAll(root, path);
  return all.isEmpty ? null : all.first;
}

// ==================== 内部 ====================

enum _TokenKind { property, position, wildcard }

class _JsonPathToken {
  final _TokenKind kind;
  final String key;
  final int index;

  const _JsonPathToken.property(this.key)
      : kind = _TokenKind.property,
        index = 0;
  const _JsonPathToken.position(this.index)
      : kind = _TokenKind.position,
        key = '';
  const _JsonPathToken.wildcard()
      : kind = _TokenKind.wildcard,
        key = '',
        index = 0;
}

/// 解析成 token 列表；不支持 / 语法错返回 null（不抛）。
List<_JsonPathToken>? _parseTokens(String path) {
  if (jsonPathProblem(path) != null) return null;
  final out = <_JsonPathToken>[];
  var index = 1;
  while (index < path.length) {
    final char = path[index];
    if (char == '.') {
      index++;
      final start = index;
      while (index < path.length &&
          RegExp(r'[A-Za-z0-9_$-]').hasMatch(path[index])) {
        index++;
      }
      out.add(_JsonPathToken.property(path.substring(start, index)));
      continue;
    }
    if (char == '[') {
      final end = _findBracketEnd(path, index);
      if (end < 0) return null;
      final content = path.substring(index + 1, end).trim();
      if (content == '*') {
        out.add(const _JsonPathToken.wildcard());
      } else if (RegExp(r'^\d+$').hasMatch(content)) {
        final value = int.tryParse(content);
        if (value == null) return null;
        out.add(_JsonPathToken.position(value));
      } else {
        out.add(_JsonPathToken.property(_unquote(content)));
      }
      index = end + 1;
      continue;
    }
    return null;
  }
  return out;
}

/// 找 `[` 对应的 `]`（跳过引号内的 `]` 与转义）；找不到返回 -1。
int _findBracketEnd(String path, int start) {
  String? quote;
  var escaped = false;
  for (var i = start + 1; i < path.length; i++) {
    final char = path[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (char == '\\') {
      escaped = true;
      continue;
    }
    if (quote != null) {
      if (char == quote) quote = null;
      continue;
    }
    if (char == "'" || char == '"') {
      quote = char;
      continue;
    }
    if (char == ']') return i;
  }
  return -1;
}

/// 是不是切片（引号外有 `:`）。
bool _looksLikeSlice(String content) {
  var quote = '';
  var escaped = false;
  for (var i = 0; i < content.length; i++) {
    final char = content[i];
    if (escaped) {
      escaped = false;
      continue;
    }
    if (char == '\\') {
      escaped = true;
      continue;
    }
    if (quote.isNotEmpty) {
      if (char == quote) quote = '';
      continue;
    }
    if (char == "'" || char == '"') {
      quote = char;
      continue;
    }
    if (char == ':') return true;
  }
  return false;
}

/// 去掉引号并处理 `\'` / `\"` / `\\` 转义。
String _unquote(String content) {
  if (content.length < 2) return content;
  final quote = content[0];
  if (quote != "'" && quote != '"') return content;
  final body = content.substring(1, content.length - 1);
  final buffer = StringBuffer();
  var escaped = false;
  for (var i = 0; i < body.length; i++) {
    final char = body[i];
    if (escaped) {
      buffer.write(char);
      escaped = false;
      continue;
    }
    if (char == '\\') {
      escaped = true;
      continue;
    }
    buffer.write(char);
  }
  if (escaped) buffer.write('\\');
  return buffer.toString();
}
