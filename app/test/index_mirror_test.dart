// 索引下载线路（镜像前缀）· 纯函数单测（v2.84.0）。
//
// 覆盖：
// - 模板拼接（`<url>` 占位符 / 裸前缀自动补斜杠 / 不编码原地址）；
// - 候选顺序（镜像优先、直连兜底、去重）；
// - 空镜像 = 直连；自定义前缀；
// - **非索引文档原样返回**（书源站自身的 URL 绝不会被套上代理）。
import 'package:flutter_test/flutter_test.dart';

import 'package:bili_whitelist_app/services/book_rule/index_mirror.dart';

const String _ghProxy = 'https://gh-proxy.com/<url>';
const String _indexUrl =
    'https://raw.githubusercontent.com/a/b/main/sources.json';

void main() {
  group('applyMirror', () {
    test('空模板 = 直连（原样返回）', () {
      expect(applyMirror(_indexUrl, ''), _indexUrl);
      expect(applyMirror('https://x/a.json', '   '), 'https://x/a.json');
    });

    test('<url> 占位符：原地替换，不动原地址里的内容', () {
      expect(
        applyMirror(_indexUrl, _ghProxy),
        'https://gh-proxy.com/https://raw.githubusercontent.com/a/b/main/sources.json',
      );
      // 模板里占位符在中间也能用（将来有别的代理形态）
      expect(
        applyMirror('https://a/b.json', 'https://p.example/proxy?u=<url>&x=1'),
        'https://p.example/proxy?u=https://a/b.json&x=1',
      );
    });

    test('没有占位符 = 前缀拼接，自动补一个斜杠', () {
      expect(
        applyMirror('https://a/b.json', 'https://ghfast.top'),
        'https://ghfast.top/https://a/b.json',
      );
      expect(
        applyMirror('https://a/b.json', 'https://ghfast.top/'),
        'https://ghfast.top/https://a/b.json',
      );
    });

    test('不 URL 编码原地址（代理要的是原始地址）', () {
      final url = 'https://a.com/书源/sources.json?x=1&y=2';
      expect(
        applyMirror(url, _ghProxy),
        'https://gh-proxy.com/https://a.com/书源/sources.json?x=1&y=2',
      );
    });

    test('前后空白会被 trim（用户从聊天里粘过来常带空格）', () {
      expect(
        applyMirror('  https://a/b.json  ', ' https://p.example/<url> '),
        'https://p.example/https://a/b.json',
      );
    });
  });

  group('mirrorCandidates', () {
    test('选中镜像：镜像优先、直连兜底', () {
      expect(mirrorCandidates(_indexUrl, _ghProxy), [
        'https://gh-proxy.com/$_indexUrl',
        _indexUrl,
      ]);
    });

    test('选中直连：只有一条（不重复试同一地址）', () {
      expect(mirrorCandidates(_indexUrl, ''), [_indexUrl]);
      expect(mirrorCandidates(_indexUrl, '   '), [_indexUrl]);
      // 模板求值后与原地址相同时也要去重
      expect(mirrorCandidates(_indexUrl, '<url>'), [_indexUrl]);
    });

    test('自定义前缀也按「前缀 + 直连」两条走', () {
      expect(
        mirrorCandidates('https://a.com/s.json', 'https://my.proxy/x?u=<url>'),
        ['https://my.proxy/x?u=https://a.com/s.json', 'https://a.com/s.json'],
      );
    });

    test('非索引文档（书源站页面）一律原样返回，不加代理', () {
      const bookPage = 'https://book.example/book/123.html';
      expect(mirrorCandidates(bookPage, _ghProxy), [bookPage]);
      // 搜索地址（带查询串、不是 .json）同样不改
      const searchUrl = 'https://book.example/s?q=abc';
      expect(mirrorCandidates(searchUrl, _ghProxy), [searchUrl]);
      // 空串 / 非法地址也不炸
      expect(mirrorCandidates('', _ghProxy), isEmpty);
      expect(mirrorCandidates('not a url', _ghProxy), ['not a url']);
    });

    test('候选数不超过防御上限', () {
      final list = mirrorCandidates(_indexUrl, _ghProxy);
      expect(list.length, lessThanOrEqualTo(kMaxIndexFetchAttempts));
    });
  });

  group('isIndexDocumentUrl', () {
    test('只认 http(s) + .json（忽略 query / 大小写）', () {
      expect(isIndexDocumentUrl(_indexUrl), isTrue);
      expect(isIndexDocumentUrl('https://a.com/SOURCES.JSON'), isTrue);
      expect(isIndexDocumentUrl('https://a.com/s.json?v=2'), isTrue);
      expect(isIndexDocumentUrl('https://a.com/s.jsonl'), isFalse);
      expect(isIndexDocumentUrl('https://a.com/s'), isFalse);
      expect(isIndexDocumentUrl('ftp://a.com/s.json'), isFalse);
      expect(isIndexDocumentUrl(''), isFalse);
    });
  });

  group('内置线路表与标签', () {
    test('第一条是直连，其余都带占位符', () {
      expect(kIndexMirrors.first.isDirect, isTrue);
      for (final m in kIndexMirrors.skip(1)) {
        expect(m.isDirect, isFalse);
        expect(m.template.contains(kMirrorUrlPlaceholder), isTrue);
        expect(m.template.startsWith('https://'), isTrue);
      }
    });

    test('indexMirrorLabel：内置反查名字，自定义显示前缀', () {
      expect(indexMirrorLabel(''), '直连（默认）');
      expect(indexMirrorLabel(_ghProxy), '镜像 1 · gh-proxy.com');
      expect(indexMirrorLabel('https://my.example/<url>'),
          startsWith('自定义：https://my.example/'));
    });
  });
}
