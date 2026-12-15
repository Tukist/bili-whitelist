// 规则源 JSONPath 子集（U 批）：给 Kazumi API 模式规则用。
//
// 关注三件事：
// 1. Kazumi 用到的四种写法（`.a` / `[0]` / `[*]` / `['k']`）求值正确；
// 2. 不支持的写法（`..` / 过滤 / 切片 / `.*` / 负下标）返回**可读原因**，
//    不是静默 null；
// 3. 脏输入（null / 数字 / 非 Map 根）永不抛。
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/services/video_rule_json.dart';

void main() {
  group('JSONPath 子集求值', () {
    final doc = <String, dynamic>{
      'a': {'b': 1},
      'list': [
        {'name': '甲', 'id': 1},
        {'name': '乙', 'id': 2},
      ],
      'odd-key': 'x',
      'nested': {'k': 'v'},
      'merged': {
        'primary': 'p',
        'extra': 'e',
      },
    };

    test(r'$.a.b / [0] / [*] / 键引号', () {
      expect(evalJsonPath(doc, r'$.a.b'), 1);
      expect(evalJsonPath(doc, r'$.list[0].name'), '甲');
      expect(evalJsonPath(doc, r'$.list[1].id'), 2);
      expect(evalJsonPathAll(doc, r'$.list[*].id'), [1, 2]);
      expect(evalJsonPathAll(doc, r'$.list[*]'), hasLength(2));
      expect(evalJsonPath(doc, r"$['odd-key']"), 'x');
      expect(evalJsonPath(doc, r'$["nested"]["k"]'), 'v');
      // Map 上的 [*] 按值集合处理
      expect(evalJsonPathAll(doc, r'$.merged[*]').toSet(), {'p', 'e'});
    });

    test('无命中 / 越界返回 null 或空列表', () {
      expect(evalJsonPath(doc, r'$.missing'), isNull);
      expect(evalJsonPath(doc, r'$.list[9]'), isNull);
      expect(evalJsonPath(doc, r'$.a.b.c'), isNull);
      expect(evalJsonPathAll(doc, r'$.missing[*]'), isEmpty);
      expect(evalJsonPathAll(doc, r'$'), [doc]);
    });
  });

  group('静态判定：不支持特性返回原因', () {
    test('递归 / 过滤 / 切片 / 通配点 / 负下标', () {
      expect(jsonPathProblem(r'$..a'), contains('..'));
      expect(jsonPathProblem(r'$.a[?(@.x)]'), contains('过滤'));
      expect(jsonPathProblem(r"$.a[?(@.name=='甲')]"), contains('过滤'));
      expect(jsonPathProblem(r'$.a[0:2]'), contains('切片'));
      expect(jsonPathProblem(r'$.a[-1]'), contains('不支持'));
      expect(jsonPathProblem(r'$.a.*'), contains('不支持'));
    });

    test('语法错：空串 / 缺 \$ / 缺 ]', () {
      expect(jsonPathProblem(''), isNotNull);
      expect(jsonPathProblem('a.b'), contains(r'$'));
      expect(jsonPathProblem(r'$.a['), contains(']'));
      expect(jsonPathProblem(r'$.a[abc]'), contains('不支持'));
    });

    test('受支持的写法返回 null', () {
      expect(jsonPathProblem(r'$'), isNull);
      expect(jsonPathProblem(r'$.a.b'), isNull);
      expect(jsonPathProblem(r'$.a[0]'), isNull);
      expect(jsonPathProblem(r'$.a[*]'), isNull);
      expect(jsonPathProblem(r"$['k']"), isNull);
      expect(jsonPathProblem(r'$["k"]["x"]'), isNull);
      expect(jsonPathProblem(r'$.list[0].name'), isNull);
    });
  });

  test('脏输入永不抛', () {
    for (final root in <Object?>[null, 123, 'x', true, <Object?>[]]) {
      expect(() => evalJsonPath(root, r'$.a.b'), returnsNormally);
      expect(() => evalJsonPathAll(root, r'$.a[*]'), returnsNormally);
    }
    expect(evalJsonPath(null, r'$.a.b'), isNull);
    expect(evalJsonPathAll(null, r'$..x'), isEmpty);
    expect(evalJsonPath(docWithNull(), r'$.a.b'), isNull);
  });
}

Map<String, dynamic> docWithNull() => {'a': null};
