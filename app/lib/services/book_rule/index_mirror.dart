/// 索引下载线路（镜像前缀）—— **纯函数，不碰 IO**。
///
/// ## 为什么会有这一层
/// 书源索引（`legado.aoaostar.com/sources/*.json` 那一类）大多放在
/// GitHub / raw.githubusercontent 上，国内直连经常超时。用户要的是「换一条
/// 能下到同一份文件的线路」，而不是「换一个索引站」—— 文件内容完全一样，
/// 只有域名不同。
///
/// ## 三条硬边界（改之前先读）
/// 1. **只对索引 JSON 的下载生效**（见 [isIndexDocumentUrl]）：书源站自身的
///    搜索 / 详情 / 目录 / 正文请求**绝不能被改写**。那些站点的地址是书源作者
///    按站点结构写的，前面加一个代理前缀只会得到一个 404 或者别人家的页面。
///    本模块只被 `book_source_index_service.dart` 调用，书源站请求走
///    `book_rule/rule_engine.dart`，两条路互不相通。
/// 2. **直连永远是最后一个候选**：镜像挂了不能让用户连原来能用的路也走不通。
/// 3. **镜像可能失效**：这些都是第三方公益代理，随时可能关停 / 限速 / 换域名。
///    所以默认是「直连」，镜像要用户自己在选择页显式选；选择页文案也写清
///    「镜像可能失效」。
library;

/// 模板里代表「原始地址」的占位符（`https://gh-proxy.com/<url>`）。
const String kMirrorUrlPlaceholder = '<url>';

/// 「直连」模板（空串 = 不改地址）。
const String kIndexMirrorDirect = '';

/// 一条下载线路。
class IndexMirror {
  /// 稳定标识（只用于 prefs 与测试，不参与拼地址）。
  final String id;

  /// 下拉里显示的名字。
  final String label;

  /// 前缀模板：空串 = 直连；含 [kMirrorUrlPlaceholder] = 原地替换；
  /// 不含占位符 = 当前缀拼在前面（用户手填的「自定义前缀」走这条）。
  final String template;

  const IndexMirror({
    required this.id,
    required this.label,
    required this.template,
  });

  bool get isDirect => template.trim().isEmpty;
}

/// 内置线路清单：**直连 + 三个公共 GitHub 加速前缀**。
///
/// 顺序即下拉顺序。公共代理的可用性不由本仓库保证（见文件头第 3 条），
/// 选它们只是「可能比直连快」，失败会自动回落到直连（[mirrorCandidates]）。
const List<IndexMirror> kIndexMirrors = <IndexMirror>[
  IndexMirror(
    id: 'direct',
    label: '直连（默认）',
    template: kIndexMirrorDirect,
  ),
  IndexMirror(
    id: 'gh-proxy',
    label: '镜像 1 · gh-proxy.com',
    template: 'https://gh-proxy.com/$kMirrorUrlPlaceholder',
  ),
  IndexMirror(
    id: 'ghfast',
    label: '镜像 2 · ghfast.top',
    template: 'https://ghfast.top/$kMirrorUrlPlaceholder',
  ),
  IndexMirror(
    id: 'ghproxy-net',
    label: '镜像 3 · ghproxy.net',
    template: 'https://ghproxy.net/$kMirrorUrlPlaceholder',
  ),
];

/// 单个索引地址最多试几次（防御性上限）。
///
/// 当前 [mirrorCandidates] 最多给 2 个候选（选中 + 直连），这个常量是
/// 「将来多列几个公共镜像」时的保险：候选再多也不该把一个坏链接拖成
/// 十几秒 × N 的等待。
const int kMaxIndexFetchAttempts = 3;

/// 下拉里「自定义前缀」那一项的 value（不是模板本身，选中后弹输入框）。
const String kIndexMirrorCustomId = 'custom';

/// 把 [url] 套进 [mirrorTemplate]。
///
/// - 空模板 → 原样返回（直连）；
/// - 模板里有 `<url>` → 原地替换（`https://gh-proxy.com/https://a/b.json`）；
/// - 没有占位符 → 当作前缀拼接，自动补一个 `/`（用户手填 `https://x.com`
///   也能用，不必记得写斜杠）。
///
/// 不做 URL 编码：代理要的是**原始地址**，编码后服务端拿到的是另一条路径。
String applyMirror(String url, String mirrorTemplate) {
  final target = url.trim();
  final template = mirrorTemplate.trim();
  if (template.isEmpty) return target;
  if (template.contains(kMirrorUrlPlaceholder)) {
    return template.replaceAll(kMirrorUrlPlaceholder, target);
  }
  final base = template.endsWith('/') ? template : '$template/';
  return '$base$target';
}

/// 这个地址是不是「书源索引文档」（`.json`，忽略 query / fragment）。
///
/// 这是文件头第 1 条边界的唯一实现点：**不是索引文档就不镜像** ——
/// 返回 false 时 [mirrorCandidates] 只给原地址，用户选了什么镜像都一样。
/// 判据故意写得保守（只看后缀）：索引站偶尔用 `/sources` 这种无扩展名的
/// 地址时，镜像不会生效，但直连那条路照旧能下 —— 少一个功能，不会弄坏。
bool isIndexDocumentUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  return uri.path.toLowerCase().endsWith('.json');
}

/// 一个索引地址按当前线路该试的候选序列：**选中优先、直连兜底、去重**。
///
/// - 选中直连（或模板为空）→ 只有一条（原地址），不重复试同一地址；
/// - 选中镜像 → `[镜像地址, 原地址]`；
/// - 不是索引文档（[isIndexDocumentUrl] 为 false）→ 只有原地址。
///
/// 顺序就是重试顺序：镜像先试（用户选它就是因为直连不通），直连兜底。
List<String> mirrorCandidates(String url, String selected) {
  final target = url.trim();
  if (target.isEmpty) return const [];
  if (!isIndexDocumentUrl(target)) return [target];
  final out = <String>[];
  void add(String candidate) {
    if (candidate.isEmpty || out.contains(candidate)) return;
    out.add(candidate);
  }

  add(applyMirror(target, selected));
  add(target); // 直连兜底（永远是最后一个）
  return out.length > kMaxIndexFetchAttempts
      ? out.sublist(0, kMaxIndexFetchAttempts)
      : out;
}

/// 模板 → 下拉里显示的名字（用于「当前线路」那一行小字）。
///
/// 内置模板按 [kIndexMirrors] 反查；自定义前缀原样显示（截短，避免把下拉
/// 撑成两行）。
String indexMirrorLabel(String template) {
  final t = template.trim();
  for (final m in kIndexMirrors) {
    if (m.template == t) return m.label;
  }
  if (t.isEmpty) return kIndexMirrors.first.label;
  return t.length <= 28 ? '自定义：$t' : '自定义：${t.substring(0, 27)}…';
}
