/// 一键数据备份 / 恢复（v2.84.0）。
///
/// ## 解决什么
/// 换手机 / 重装 / 清数据之后，本机独享的东西全丢：书源、书架、阅读进度、
/// 观看历史、观看时长、搜索历史、日程、界面偏好。这些**都不进 Gist**
/// （每种都有各自"不该同步"的理由，见各 store 的注释），所以以前只能
/// 「自己再导一遍」。这一层把它们打成一个 JSON，走系统分享发给自己；
/// 换机后选那个文件导入，按下面的规则合并。
///
/// ## 三条硬规矩
/// 1. **绝不导出任何凭据**。白名单（[kBackupKeys]）只列本地偏好，
///    并在其**之上**再过一遍黑名单（[blockingSubstringOf]）—— 双保险。
///    secure storage 里的东西（B 站登录态 / GitHub token / 翻译服务 key）
///    连读都不读：本文件只碰 `SharedPreferences`。
/// 2. **原样保留存储形态**：每个 key 存成 `{type, value}`（string / bool /
///    int / double / stringList），**不做「反序列化再序列化」** —— 用户的书源
///    原始 JSON 里字段顺序 / 精度 / 未知字段都必须一模一样的回来。
/// 3. **解析 → 全量校验 → 再写**：任何一步不过就一个 key 都不写，绝不半截导入。
///
/// ## 合并规则（为什么不是整体覆盖）
/// 备份来自**另一台设备**，可以是三天前的，也可能比本机旧。整体覆盖等于
/// 「用旧数据擦掉新数据」。所以逐类合并，原则是**本机已有的优先**，
/// 只有本机确实缺的才补：
///
/// | key | 规则 |
/// |-----|------|
/// | `reader:sources` | 按 name（小写）合并，**已存在的保留本地**（用户可能改过规则 / 关过源），只补缺；超 200 个上限的部分跳过并提示 |
/// | `reader:books` | 按 `detailUrl`（归一化）合并，已存在保留本地；超 500 本的部分跳过并提示 |
/// | `reader:progress` | 同一本书取 `updatedAt` 新的；按 `updatedAt` 只留最近 100 本 |
/// | `reader:settings` | 本地已有则保留本地（阅读设置是"这台设备看着舒服"的值） |
/// | `history_store:entries` | 按 `(bvid,pageIndex)` 合并，取 `watchedAt` 新的；上限 1000 |
/// | `history_store:last_sync_at` | 取两者中较晚的（它只是"上次同步时间"） |
/// | `watch_stats:days` | **逐日取较大值，不相加**（跨设备相加会把同一段时间算两遍，数字翻倍）；再按 400 天窗口裁剪 |
/// | `last_episode:map` | 同一 bvid 取 `updatedAt` 新的；上限 200 |
/// | `search_history:keywords` | 去重后**备份里的排在前面**；上限 20 |
/// | `schedule:data_v1` | **本地已有非空内容就不覆盖**（只在本地为空时导入），结果里明说「已保留本机数据」 |
/// | `ui:*` / `reader:index_urls` / `reader:index_mirror` / `bili_cache:tree_uri` | 本地已有则保留本地 |
///
/// `schedule` 与 `ui:*` 之所以特殊：日程是用户手写的私人表格（两边都改过时
/// 没有合并语义，最后写入者赢等于静默丢一半），UI 偏好则是"这台设备当下的
/// 选择"，被另一台设备的老值改写只会让人莫名其妙。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/schedule.dart';
import 'book_source_store.dart';
import 'bookshelf_store.dart';
import 'history_store.dart';
import 'last_episode_store.dart';
import 'search_history_store.dart';
import 'watch_stats.dart';

// ==================== 格式常量 ====================

/// 备份格式版本。**只增不改**：读到比自己大的版本一律拒绝（见 [DataBackup.parse]）。
const int kBackupSchemaVersion = 1;

/// 备份文件里的应用标记（防止用户选错文件，比如把白名单 JSON 丢进来）。
const String kBackupAppTag = 'amoTV';

/// 「上次导出时间」的存储 key —— **刻意不在白名单里**，它不进备份本身
/// （否则导入后"上次导出"会变成导出那台机器的时间，比没有更误导）。
const String kBackupLastExportKey = 'backup:last_export_at';

/// 备份白名单：**只有这些 key 会进备份**。
///
/// 每一项都是「本机独享、丢了找不回、且不含凭据」的偏好/内容：
/// 书源（不进 Gist）、索引链接与书架、阅读进度与设置、日程、历史、观看时长、
/// 搜索历史、上次看到第几 P、界面偏好、本地缓存视频选的目录。
const List<String> kBackupKeys = <String>[
  'reader:sources',
  'reader:index_urls',
  'reader:index_mirror',
  'reader:books',
  'reader:progress',
  'reader:settings',
  'schedule:data_v1',
  'history_store:entries',
  'history_store:last_sync_at',
  'watch_stats:days',
  'search_history:keywords',
  'last_episode:map',
  'ui:theme_id',
  'ui:write_actions',
  'ui:show_tips',
  'bili_cache:tree_uri',
];

/// 黑名单子串（**大小写不敏感**，命中即拒绝）。
///
/// 这道过滤跑在白名单**之上**：即使将来有人手滑把某个凭据 key 加进
/// [kBackupKeys]，只要名字带这些词就不会被导出/导入。凭据本身在
/// `flutter_secure_storage` 里（本文件根本读不到），这里是第二道保险。
const List<String> kBackupBlockedSubstrings = <String>[
  'token',
  'secret',
  'cookie',
  'sessdata',
  'jct',
  'api_key',
  'apikey',
  'password',
  'credential',
  'phone',
];

// ==================== 值类型 ====================

/// 每个白名单 key 期望的存储类型（导入时据此校验，别的类型一律拒绝）。
///
/// 为什么需要这张表：`{'type':'string','value':'yes'}` 本身是一个**合法**的
/// BackupPref，但它写进 `ui:write_actions`（bool）之后，读侧 `getBool` 拿到的
/// 是 null → 开关默默回到默认值。类型必须与 key 对得上才有意义。
const Map<String, String> kBackupKeyTypes = <String, String>{
  'reader:sources': kBackupTypeString,
  'reader:index_urls': kBackupTypeStringList,
  'reader:index_mirror': kBackupTypeString,
  'reader:books': kBackupTypeString,
  'reader:progress': kBackupTypeString,
  'reader:settings': kBackupTypeString,
  'schedule:data_v1': kBackupTypeString,
  'history_store:entries': kBackupTypeString,
  'history_store:last_sync_at': kBackupTypeString,
  'watch_stats:days': kBackupTypeString,
  'search_history:keywords': kBackupTypeString,
  'last_episode:map': kBackupTypeString,
  'ui:theme_id': kBackupTypeString,
  'ui:write_actions': kBackupTypeBool,
  'ui:show_tips': kBackupTypeBool,
  'bili_cache:tree_uri': kBackupTypeString,
};

/// 允许的五种存储类型名（与 `SharedPreferences` 的 getter 一一对应）。
const String kBackupTypeString = 'string';
const String kBackupTypeBool = 'bool';
const String kBackupTypeInt = 'int';
const String kBackupTypeDouble = 'double';
const String kBackupTypeStringList = 'stringList';

const Set<String> _kBackupTypes = <String>{
  kBackupTypeString,
  kBackupTypeBool,
  kBackupTypeInt,
  kBackupTypeDouble,
  kBackupTypeStringList,
};

/// 「本地有值就整条不动」的 key（见文件头合并规则表的最后一行）。
const Set<String> _kLocalFirstKeys = <String>{
  'reader:settings',
  'reader:index_urls',
  'reader:index_mirror',
  'bili_cache:tree_uri',
  'ui:theme_id',
  'ui:write_actions',
  'ui:show_tips',
};

/// 备份里的一个 key：**类型 + 原值**。
///
/// 为什么把类型也存下来：`SharedPreferences` 是按类型分 getter 的
/// （`getInt` / `getString` / `getStringList`），导入时必须用**同一个**
/// setter 写回去，否则 `ui:write_actions`（bool）会被写成字符串 `"true"`，
/// 而读侧 `getBool` 拿到 null → 默默回落到默认值。存类型是最省事的自描述。
class BackupPref {
  final String type;
  final Object value;

  const BackupPref({required this.type, required this.value});

  Map<String, dynamic> toJson() => {'type': type, 'value': value};

  /// 从 `SharedPreferences.get()` 的返回值推断类型；不支持的类型 → null
  /// （不认识的类型**不导出**，绝不猜）。
  static BackupPref? fromPrefsValue(Object? raw) {
    if (raw is String) return BackupPref(type: kBackupTypeString, value: raw);
    if (raw is bool) return BackupPref(type: kBackupTypeBool, value: raw);
    if (raw is int) return BackupPref(type: kBackupTypeInt, value: raw);
    if (raw is double) return BackupPref(type: kBackupTypeDouble, value: raw);
    if (raw is List) {
      // SharedPreferences 只支持 List<String>；混进别的类型说明数据脏了
      if (raw.every((e) => e is String)) {
        return BackupPref(
          type: kBackupTypeStringList,
          value: List<String>.from(raw),
        );
      }
    }
    return null;
  }

  /// 解析一个备份条目；**不合法返回 null**（由调用方给可读原因）。
  static BackupPref? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type'];
    if (type is! String || !_kBackupTypes.contains(type)) return null;
    if (!raw.containsKey('value')) return null;
    final value = raw['value'];
    switch (type) {
      case kBackupTypeString:
        return value is String
            ? BackupPref(type: type, value: value)
            : null;
      case kBackupTypeBool:
        return value is bool ? BackupPref(type: type, value: value) : null;
      case kBackupTypeInt:
        return value is int ? BackupPref(type: type, value: value) : null;
      case kBackupTypeDouble:
        // JSON 里 2.0 解出来是 double、2 是 int：两种都当 double 收
        // （手写备份 / 别的语言生成的 JSON 不会管这个区分）
        return value is num
            ? BackupPref(type: type, value: value.toDouble())
            : null;
      case kBackupTypeStringList:
        if (value is! List) return null;
        if (!value.every((e) => e is String)) return null;
        return BackupPref(
          type: type,
          value: List<String>.from(value),
        );
      default:
        return null;
    }
  }
}

/// 备份内容本身（[DataBackupService.buildBackup] 的产物，也是 `toJson` 的形状）。
class DataBackup {
  final int schemaVersion;
  final String app;
  final DateTime exportedAt;

  /// 只含白名单（且未命中黑名单）的 key。
  final Map<String, BackupPref> prefs;

  const DataBackup({
    this.schemaVersion = kBackupSchemaVersion,
    this.app = kBackupAppTag,
    required this.exportedAt,
    required this.prefs,
  });

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'app': app,
        'exportedAt': exportedAt.toIso8601String(),
        'prefs': {
          for (final e in prefs.entries) e.key: e.value.toJson(),
        },
      };

  /// 落盘用的 JSON 文本（缩进 2 空格：用户可能自己打开看一眼）。
  String encode({bool pretty = true}) {
    final json = toJson();
    return pretty
        ? const JsonEncoder.withIndent('  ').convert(json)
        : jsonEncode(json);
  }

  /// 空备份（一个 key 都没读到）。
  bool get isEmpty => prefs.isEmpty;

  /// 解析并**全量校验**；任何问题都抛 [BackupFormatException]（带可读中文）。
  ///
  /// 校验顺序：JSON 能解 → 顶层是对象 → app 标记对 → 版本不高于本机
  /// → 每个 key 的类型与值合法。**只要有一条不对就整体拒绝** ——
  /// 半截导入比不导入更难收拾（用户以为恢复了，其实少了一半）。
  static DataBackup parse(String json) {
    Object? decoded;
    try {
      decoded = jsonDecode(json);
    } catch (e) {
      throw const BackupFormatException('这个文件不是合法的 JSON（可能选错了文件）');
    }
    if (decoded is! Map) {
      throw const BackupFormatException('备份文件的顶层不是对象，格式不对');
    }
    final app = decoded['app'];
    if (app is String && app.isNotEmpty && app != kBackupAppTag) {
      throw BackupFormatException('这是「$app」的备份，不是本 App 的');
    }
    final version = decoded['schemaVersion'];
    if (version is! int) {
      throw const BackupFormatException('备份文件缺少版本号，无法确认能不能读');
    }
    if (version > kBackupSchemaVersion) {
      throw BackupFormatException(
        '这个备份来自更新版本的 App（格式 v$version，本机只认到 v$kBackupSchemaVersion），'
        '请先升级 App 再导入',
      );
    }
    if (version < 1) {
      throw BackupFormatException('备份格式版本不合法（v$version）');
    }
    final rawPrefs = decoded['prefs'];
    if (rawPrefs is! Map) {
      throw const BackupFormatException('备份文件里没有偏好数据（prefs 不是对象）');
    }
    final prefs = <String, BackupPref>{};
    for (final entry in rawPrefs.entries) {
      final key = entry.key.toString();
      // 不在白名单 / 命中黑名单的 key **直接忽略**：它们不该出现在本 App 的
      // 备份里，出现了就是被别人改过（或老版本写进来的），照单全收等于给了
      // 一个「往 prefs 里塞任意 key」的入口。
      if (!isBackupKeyAllowed(key)) continue;
      final pref = BackupPref.fromJson(entry.value);
      if (pref == null) {
        throw BackupFormatException('「$key」的类型不认识或值不合法，已中止导入');
      }
      final expected = kBackupKeyTypes[key];
      if (expected != null && pref.type != expected) {
        throw BackupFormatException(
          '「$key」的类型不对（应该是 $expected，备份里是 ${pref.type}），已中止导入',
        );
      }
      prefs[key] = pref;
    }
    final rawAt = decoded['exportedAt'];
    final at = rawAt is String ? DateTime.tryParse(rawAt) : null;
    return DataBackup(
      schemaVersion: version,
      app: app is String && app.isNotEmpty ? app : kBackupAppTag,
      exportedAt: at ?? DateTime.fromMillisecondsSinceEpoch(0),
      prefs: prefs,
    );
  }
}

/// 备份文件格式错误（[DataBackup.parse] 抛它，[DataBackupService.importBackup] 转成一句话）。
class BackupFormatException implements Exception {
  final String message;
  const BackupFormatException(this.message);

  @override
  String toString() => message;
}

// ==================== 白名单 / 黑名单（纯函数） ====================

/// [key] 命中的黑名单子串（没命中 → null）。
String? blockingSubstringOf(String key) {
  final lower = key.toLowerCase();
  for (final bad in kBackupBlockedSubstrings) {
    if (lower.contains(bad)) return bad;
  }
  return null;
}

/// 这个 key 允许进备份吗：**先过白名单，再过黑名单**（双保险）。
///
/// [whitelist] 只给测试用（验证"白名单里的 key 若改个名字带 token 也必须被挡"）；
/// 生产一律用默认的 [kBackupKeys]。
bool isBackupKeyAllowed(
  String key, {
  Iterable<String> whitelist = kBackupKeys,
}) {
  if (!whitelist.contains(key)) return false;
  return blockingSubstringOf(key) == null;
}

// ==================== 合并结果 ====================

/// 一个 key 的合并结果（纯函数产出，导入流程只负责写盘）。
class PrefMergeResult {
  /// 合并后的存储字符串；**null = 本机保持不动**（没有可写的内容）。
  final String? value;

  /// 新增条数（书源 / 书架 / 历史 / 时长天 / 记忆 / 关键词）。
  final int added;

  /// 合并时被更新（备份那份更新）的条数。
  final int updated;

  /// 因已存在 / 超上限 / 脏数据而跳过的条数。
  final int skipped;

  /// 本机有数据、按规则保留本地（日程 / UI 偏好）。
  final bool keptLocal;

  /// 给用户看的补充说明（超上限、日程保留本机…）。
  final List<String> notes;

  const PrefMergeResult({
    this.value,
    this.added = 0,
    this.updated = 0,
    this.skipped = 0,
    this.keptLocal = false,
    this.notes = const [],
  });

  bool get changed => value != null;
}

/// 一次导入的结果（UI 拿它拼 SnackBar）。
class DataBackupImportResult {
  final bool ok;

  /// 失败时给用户看的**一句可读原因**（成功时空串）。
  final String error;

  final int sourcesAdded;
  final int sourcesSkipped;
  final int booksAdded;
  final int booksSkipped;
  final int progressMerged;
  final int historyMerged;
  final int watchDaysMerged;
  final int lastEpisodeMerged;
  final int searchKeywordsMerged;

  /// 日程是否真导入了（本机为空时才会为 true）。
  final bool scheduleImported;

  /// 日程被保留在本机（备份里有日程，但本机已有内容）。
  final bool scheduleKeptLocal;

  /// 界面偏好 / 阅读设置等"本地优先"的 key 里被保留本地的个数。
  final int localPrefsKept;

  /// 补充说明（上限裁剪、日程保留…），逐条显示。
  final List<String> notes;

  const DataBackupImportResult({
    required this.ok,
    this.error = '',
    this.sourcesAdded = 0,
    this.sourcesSkipped = 0,
    this.booksAdded = 0,
    this.booksSkipped = 0,
    this.progressMerged = 0,
    this.historyMerged = 0,
    this.watchDaysMerged = 0,
    this.lastEpisodeMerged = 0,
    this.searchKeywordsMerged = 0,
    this.scheduleImported = false,
    this.scheduleKeptLocal = false,
    this.localPrefsKept = 0,
    this.notes = const [],
  });

  const DataBackupImportResult.failed(String message)
      : this(ok: false, error: message);

  /// SnackBar 正文：`已导入：书源 +12、书架 +3、进度合并 5 条…`
  String get summary {
    if (!ok) return error;
    final parts = <String>[];
    if (sourcesAdded > 0) parts.add('书源 +$sourcesAdded');
    if (booksAdded > 0) parts.add('书架 +$booksAdded');
    if (progressMerged > 0) parts.add('进度合并 $progressMerged 条');
    if (historyMerged > 0) parts.add('历史合并 $historyMerged 条');
    if (watchDaysMerged > 0) parts.add('观看时长 $watchDaysMerged 天');
    if (lastEpisodeMerged > 0) parts.add('上次看到 $lastEpisodeMerged 条');
    if (searchKeywordsMerged > 0) parts.add('搜索记录 $searchKeywordsMerged 个');
    if (scheduleImported) parts.add('日程');
    if (scheduleKeptLocal) parts.add('日程已保留本机数据');
    if (parts.isEmpty) {
      return localPrefsKept > 0
          ? '备份里的内容本机都有了（界面偏好保留本机设置）'
          : '备份里的内容本机都有了，没有需要导入的';
    }
    return '已导入：${parts.join('、')}';
  }
}

// ==================== 服务 ====================

/// 备份 / 恢复服务。读写都**不抛**（失败转成 [DataBackupImportResult.failed]）。
class DataBackupService {
  /// 取 SharedPreferences 的方式（测试注入点，同 `ScheduleStore` 的约定）。
  final Future<SharedPreferences> Function() _prefs;

  const DataBackupService({Future<SharedPreferences> Function()? prefs})
      : _prefs = prefs ?? SharedPreferences.getInstance;

  /// 测试注入：导出文件写到哪里（null → `<应用支持目录>/backup/`）。
  ///
  /// 为什么必须是**应用支持目录**（而不是 `getTemporaryDirectory()` 的
  /// 缓存目录）：`ShareService.shareFile` 走 FileProvider，而
  /// `res/xml/file_paths.xml` 只把 `getFilesDir()` 根映射成 `support`；
  /// 缓存目录下的文件会让 `FileProvider.getUriForFile` 直接抛
  /// 「Failed to find configured root」，分享面板根本起不来。缓存目录会被系统
  /// 随时清空，而"导出后立刻分享"本来也不该赌那一刻还在。
  static Directory? exportRootOverride;

  /// 读全部白名单 key → 一份 [DataBackup]。
  ///
  /// 读不到 / 类型不认识的 key **跳过**（备份是"尽量带走"，不是"必须完整"）。
  Future<DataBackup> buildBackup({DateTime? now}) async {
    final prefs = <String, BackupPref>{};
    try {
      final store = await _prefs();
      for (final key in kBackupKeys) {
        if (!isBackupKeyAllowed(key)) continue;
        Object? raw;
        try {
          raw = store.get(key);
        } catch (_) {
          // 某个 key 的存储类型坏了不影响其它 key
          continue;
        }
        if (raw == null) continue;
        final pref = BackupPref.fromPrefsValue(raw);
        if (pref == null) continue;
        prefs[key] = pref;
      }
    } catch (_) {
      // 存储读不出来：给一份空备份（UI 会提示「没有可导出的数据」）
    }
    return DataBackup(
      exportedAt: now ?? DateTime.now(),
      prefs: prefs,
    );
  }

  /// 把备份写成文件，返回路径；失败 → null。
  ///
  /// 目录：`<应用支持目录>/backup/amoTV-backup-YYYYMMDD-HHmmss.json`
  /// （同一目录保留最近 [maxExportFiles] 份，旧的删掉 —— 备份文件会一直涨）。
  Future<String?> writeExportFile(DataBackup backup, {Directory? root}) async {
    try {
      final dir = await _exportDir(root: root);
      if (dir == null) return null;
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file = File('${dir.path}/${backupFileName(backup.exportedAt)}');
      file.writeAsStringSync(backup.encode(), flush: true);
      _pruneExports(dir);
      return file.path;
    } catch (_) {
      return null;
    }
  }

  /// 导出后记一笔「上次导出时间」（写失败静默：只是少显示一行）。
  Future<void> markExported(DateTime at) async {
    try {
      final store = await _prefs();
      await store.setString(kBackupLastExportKey, at.toIso8601String());
    } catch (_) {
      // 写失败静默
    }
  }

  /// 读「上次导出时间」（读不到 / 没导出过 → null）。
  Future<DateTime?> lastExportedAt() async {
    try {
      final store = await _prefs();
      final raw = store.getString(kBackupLastExportKey);
      if (raw == null || raw.isEmpty) return null;
      return DateTime.tryParse(raw);
    } catch (_) {
      return null;
    }
  }

  /// 解析 + 校验 + 合并 + 写回。**永不抛**。
  ///
  /// 顺序是硬要求：**解析 → 全量校验 → 全部合并算完 → 才开始写**。
  /// 任何一步失败都直接返回失败，一个 key 都没动过（见文件头第 3 条）。
  Future<DataBackupImportResult> importBackup(String json, {DateTime? now}) async {
    final DataBackup backup;
    try {
      backup = DataBackup.parse(json);
    } on BackupFormatException catch (e) {
      return DataBackupImportResult.failed(e.message);
    } catch (e) {
      return DataBackupImportResult.failed('备份文件读取失败：$e');
    }
    if (backup.prefs.isEmpty) {
      return const DataBackupImportResult(
        ok: false,
        error: '备份里没有可导入的数据（可能是空备份，或选的不是备份文件）',
      );
    }

    // ---- 第一步：全部合并算完（只读，不写） ----
    final writes = <String, BackupPref>{};
    final notes = <String>[];
    var sourcesAdded = 0, sourcesSkipped = 0;
    var booksAdded = 0, booksSkipped = 0;
    var progressMerged = 0, historyMerged = 0, watchDaysMerged = 0;
    var lastEpisodeMerged = 0, searchKeywordsMerged = 0;
    var scheduleImported = false, scheduleKeptLocal = false;
    var localPrefsKept = 0;

    SharedPreferences store;
    try {
      store = await _prefs();
    } catch (e) {
      return DataBackupImportResult.failed('打不开本机存储：$e');
    }

    String? localOf(String key) {
      try {
        final v = store.get(key);
        return v is String ? v : null;
      } catch (_) {
        return null;
      }
    }

    /// 本机这个 key 有没有值（bool / int / 字符串都算；读失败当没有）。
    bool localHas(String key) {
      try {
        return store.get(key) != null;
      } catch (_) {
        return false;
      }
    }

    try {
      for (final entry in backup.prefs.entries) {
        final key = entry.key;
        final incoming = entry.value;
        // ---- 本地优先的一组：本机有值就整条不动（不看类型）----
        // 日程 / UI 偏好的理由见文件头；`bili_cache:tree_uri` 是另一台设备
        // 的 SAF 授权 URI，本机没有对应权限，导进来只会多一条读不通的路径，
        // 本机已有就更不该被替换。
        if (_kLocalFirstKeys.contains(key)) {
          if (localHas(key)) {
            localPrefsKept++;
            continue;
          }
          writes[key] = incoming;
          continue;
        }
        // ---- 其余都是「一份 JSON 文本」，类型不对就没法合并 ----
        if (incoming.type != kBackupTypeString) {
          return DataBackupImportResult.failed(
            '「$key」的类型不对（应该是一段文本），已中止导入',
          );
        }
        final localRaw = localOf(key);
        PrefMergeResult result;
        switch (key) {
          case 'reader:sources':
            result = mergeBookSources(localRaw, incoming.value as String);
            sourcesAdded = result.added;
            sourcesSkipped = result.skipped;
          case 'reader:books':
            result = mergeShelfBooks(localRaw, incoming.value as String);
            booksAdded = result.added;
            booksSkipped = result.skipped;
          case 'reader:progress':
            result = mergeReadingProgress(
              localRaw,
              incoming.value as String,
              now: now,
            );
            progressMerged = result.added + result.updated;
          case 'history_store:entries':
            result = mergeHistoryEntries(localRaw, incoming.value as String);
            historyMerged = result.added + result.updated;
          case 'history_store:last_sync_at':
            result = mergeLastSyncAt(localRaw, incoming.value as String);
          case 'watch_stats:days':
            result = mergeWatchStats(
              localRaw,
              incoming.value as String,
              now: now,
            );
            watchDaysMerged = result.added + result.updated;
          case 'last_episode:map':
            result = mergeLastEpisode(localRaw, incoming.value as String);
            lastEpisodeMerged = result.added + result.updated;
          case 'search_history:keywords':
            result = mergeSearchKeywords(localRaw, incoming.value as String);
            searchKeywordsMerged = result.added + result.updated;
          case 'schedule:data_v1':
            result = mergeSchedule(localRaw, incoming.value as String);
            scheduleImported = result.changed;
            scheduleKeptLocal = result.keptLocal;
          default:
            // 白名单之外的 key 在 parse 阶段就被过滤了，走不到这里；
            // 保守起见也不写（避免给"往 prefs 塞任意 key"留口子）。
            continue;
        }
        if (result.changed) {
          writes[key] = BackupPref(
            type: incoming.type,
            value: result.value!,
          );
        }
        notes.addAll(result.notes);
      }
    } catch (e) {
      // 合并阶段出错：还没写任何东西，直接失败
      return DataBackupImportResult.failed('备份内容无法合并：$e');
    }

    // ---- 第二步：写回（到这里数据已经全部校验过） ----
    var written = 0;
    for (final entry in writes.entries) {
      final value = entry.value;
      try {
        bool ok;
        switch (value.type) {
          case kBackupTypeString:
            ok = await store.setString(entry.key, value.value as String);
          case kBackupTypeStringList:
            ok = await store.setStringList(
              entry.key,
              List<String>.from(value.value as List),
            );
          case kBackupTypeBool:
            ok = await store.setBool(entry.key, value.value as bool);
          case kBackupTypeInt:
            ok = await store.setInt(entry.key, value.value as int);
          case kBackupTypeDouble:
            ok = await store.setDouble(entry.key, value.value as double);
          default:
            ok = false;
        }
        if (ok) written++;
      } catch (_) {
        // 单个 key 写失败：继续写其余（已写成功的不会回滚，重试导入是幂等的）
      }
    }
    if (writes.isNotEmpty && written == 0) {
      return const DataBackupImportResult(
        ok: false,
        error: '写入失败：本机存储也拒绝了这次导入（没有改动任何数据），请重试',
      );
    }

    return DataBackupImportResult(
      ok: true,
      sourcesAdded: sourcesAdded,
      sourcesSkipped: sourcesSkipped,
      booksAdded: booksAdded,
      booksSkipped: booksSkipped,
      progressMerged: progressMerged,
      historyMerged: historyMerged,
      watchDaysMerged: watchDaysMerged,
      lastEpisodeMerged: lastEpisodeMerged,
      searchKeywordsMerged: searchKeywordsMerged,
      scheduleImported: scheduleImported,
      scheduleKeptLocal: scheduleKeptLocal,
      localPrefsKept: localPrefsKept,
      notes: notes,
    );
  }

  // ==================== 内部：导出目录 ====================

  /// 导出目录：注入优先，否则 `<应用支持目录>/backup`。
  ///
  /// 2 秒上限（同 `DiagLog` 的理由）：`flutter test` 宿主没有 path_provider
  /// 实现，通道会**永不返回**；没有超时的话"导出备份"按钮会一直转圈。
  Future<Directory?> _exportDir({Directory? root}) async {
    final override = root ?? exportRootOverride;
    if (override != null) return Directory('${override.path}/backup');
    try {
      final support = await getApplicationSupportDirectory()
          .timeout(const Duration(seconds: 2));
      return Directory('${support.path}/backup');
    } catch (_) {
      return null;
    }
  }

  /// 只留最近 [maxExportFiles] 份导出文件（按文件名里的时间戳排序）。
  static const int maxExportFiles = 5;

  void _pruneExports(Directory dir) {
    try {
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      if (files.length <= maxExportFiles) return;
      for (final f in files.take(files.length - maxExportFiles)) {
        try {
          f.deleteSync();
        } catch (_) {
          // 单个删不掉不影响其它
        }
      }
    } catch (_) {
      // 列目录失败不用管：下次导出再清
    }
  }
}

/// 导出文件名：`amoTV-backup-20261214-103000.json`（可读 + 可排序）。
String backupFileName(DateTime at) {
  String two(int v) => v.toString().padLeft(2, '0');
  final date = '${at.year}${two(at.month)}${two(at.day)}';
  final time = '${two(at.hour)}${two(at.minute)}${two(at.second)}';
  return 'amoTV-backup-$date-$time.json';
}

// ==================== 纯函数：逐类合并 ====================

/// `reader:sources`：按 name（小写）合并，**已存在的保留本地**，只补缺。
///
/// 为什么不让备份覆盖本地：用户很可能在换机前改过规则 / 关过某个源
/// （`enabled=false`）。备份里那条是旧版本，覆盖回去等于把改动撤销掉。
PrefMergeResult mergeBookSources(String? localRaw, String? incomingRaw) {
  final local = _decodeList(localRaw);
  final incoming = _decodeList(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final out = <Object?>[...local ?? const []];
  final seen = <String>{};
  for (final e in out) {
    final key = _sourceKeyOf(e);
    if (key.isNotEmpty) seen.add(key);
  }
  var added = 0;
  var skipped = 0;
  var overflow = 0;
  for (final e in incoming) {
    final key = _sourceKeyOf(e);
    if (key.isEmpty || !seen.add(key)) {
      skipped++;
      continue;
    }
    if (out.length >= BookSourceStore.maxSources) {
      overflow++;
      skipped++;
      continue;
    }
    out.add(e);
    added++;
  }
  final notes = <String>[
    if (overflow > 0)
      '书源上限 ${BookSourceStore.maxSources} 个，另外 $overflow 个没有导入',
  ];
  if (added == 0) {
    return PrefMergeResult(skipped: skipped, notes: notes);
  }
  return PrefMergeResult(
    value: jsonEncode(out),
    added: added,
    skipped: skipped,
    notes: notes,
  );
}

/// `reader:books`：按归一化 `detailUrl` 合并，已存在保留本地；上限 500。
PrefMergeResult mergeShelfBooks(String? localRaw, String? incomingRaw) {
  final local = _decodeList(localRaw);
  final incoming = _decodeList(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final out = <Object?>[...local ?? const []];
  final seen = <String>{};
  for (final e in out) {
    final key = _bookKeyOf(e);
    if (key.isNotEmpty) seen.add(key);
  }
  var added = 0;
  var skipped = 0;
  var overflow = 0;
  for (final e in incoming) {
    final key = _bookKeyOf(e);
    if (key.isEmpty || !seen.add(key)) {
      skipped++;
      continue;
    }
    if (out.length >= BookshelfStore.maxBooks) {
      overflow++;
      skipped++;
      continue;
    }
    out.add(e);
    added++;
  }
  final notes = <String>[
    if (overflow > 0)
      '书架上限 ${BookshelfStore.maxBooks} 本，另外 $overflow 本没有导入',
  ];
  if (added == 0) return PrefMergeResult(skipped: skipped, notes: notes);
  return PrefMergeResult(
    value: jsonEncode(out),
    added: added,
    skipped: skipped,
    notes: notes,
  );
}

/// `reader:progress`：同一本书取 `updatedAt` 新的；按 `updatedAt` 留最近 100 本。
PrefMergeResult mergeReadingProgress(
  String? localRaw,
  String? incomingRaw, {
  DateTime? now,
}) {
  final local = _decodeMap(localRaw);
  final incoming = _decodeMap(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final merged = <String, Object?>{};
  final order = <String>[];
  for (final e in (local ?? const <String, Object?>{}).entries) {
    final key = _progressKeyOf(e.key);
    if (key.isEmpty) continue;
    merged[key] = e.value;
    order.add(key);
  }
  var updated = 0;
  var added = 0;
  var skipped = 0;
  for (final e in incoming.entries) {
    final key = _progressKeyOf(e.key);
    if (key.isEmpty) {
      skipped++;
      continue;
    }
    final cur = merged[key];
    if (cur == null) {
      merged[key] = e.value;
      order.add(key);
      added++;
      continue;
    }
    // 备份那份更新时间更晚才替换（本地刚读过的进度不能被旧备份按回去）
    if (_intOf(_fieldOf(e.value, 'updatedAt')) >
        _intOf(_fieldOf(cur, 'updatedAt'))) {
      merged[key] = e.value;
      updated++;
    } else {
      skipped++;
    }
  }
  final trimmed = _trimByUpdatedAt(merged, order, BookshelfStore.maxProgress);
  if (added == 0 && updated == 0) {
    return PrefMergeResult(skipped: skipped);
  }
  return PrefMergeResult(
    value: jsonEncode(trimmed),
    added: added,
    updated: updated,
    skipped: skipped,
  );
}

/// `history_store:entries`：按 `(bvid,pageIndex)` 合并，取 `watchedAt` 新的；
/// 按 `watchedAt` 倒序、上限 [HistoryStore.maxEntries]。
PrefMergeResult mergeHistoryEntries(String? localRaw, String? incomingRaw) {
  final local = _decodeList(localRaw);
  final incoming = _decodeList(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final byKey = <String, Object?>{};
  for (final e in local ?? const []) {
    final key = _historyKeyOf(e);
    if (key.isEmpty) continue;
    byKey[key] = e;
  }
  var added = 0;
  var updated = 0;
  var skipped = 0;
  for (final e in incoming) {
    final key = _historyKeyOf(e);
    if (key.isEmpty) {
      skipped++;
      continue;
    }
    final cur = byKey[key];
    if (cur == null) {
      byKey[key] = e;
      added++;
      continue;
    }
    // 只看 watchedAt：更近的那次才是"最后看到哪"
    if (_dateOf(_fieldOf(e, 'watchedAt'))
        .isAfter(_dateOf(_fieldOf(cur, 'watchedAt')))) {
      byKey[key] = e;
      updated++;
    } else {
      skipped++;
    }
  }
  if (added == 0 && updated == 0) {
    return PrefMergeResult(skipped: skipped);
  }
  final list = byKey.values.toList()
    ..sort((a, b) => _dateOf(_fieldOf(b, 'watchedAt'))
        .compareTo(_dateOf(_fieldOf(a, 'watchedAt'))));
  final capped = list.length > HistoryStore.maxEntries
      ? list.sublist(0, HistoryStore.maxEntries)
      : list;
  return PrefMergeResult(
    value: jsonEncode(capped),
    added: added,
    updated: updated,
    skipped: skipped,
  );
}

/// `history_store:last_sync_at`：取两者中较晚的 ISO 时间。
PrefMergeResult mergeLastSyncAt(String? localRaw, String? incomingRaw) {
  final localAt = localRaw == null ? null : DateTime.tryParse(localRaw);
  final incomingAt = incomingRaw == null ? null : DateTime.tryParse(incomingRaw);
  if (incomingAt == null) return const PrefMergeResult();
  if (localAt != null && !incomingAt.isAfter(localAt)) {
    return const PrefMergeResult(keptLocal: true);
  }
  return PrefMergeResult(
    value: incomingAt.toIso8601String(),
    updated: 1,
  );
}

/// `watch_stats:days`：**逐日取较大值**（不相加），再按 400 天窗口裁剪。
///
/// 为什么不相加：同一天在两台设备上都看过时，相加会把「今天看了 40 分钟」
/// 变成「80 分钟」—— 那是两台设备的时长之和，不是任何一台的事实。
PrefMergeResult mergeWatchStats(
  String? localRaw,
  String? incomingRaw, {
  DateTime? now,
}) {
  final local = _decodeMap(localRaw);
  final incoming = _decodeMap(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final merged = <String, int>{};
  for (final e in (local ?? const <String, Object?>{}).entries) {
    final v = _intOf(e.value);
    if (v > 0) merged[e.key] = v;
  }
  var updated = 0;
  var added = 0;
  for (final e in incoming.entries) {
    final v = _intOf(e.value);
    if (v <= 0) continue;
    final cur = merged[e.key];
    if (cur == null) {
      merged[e.key] = v;
      added++;
    } else if (v > cur) {
      merged[e.key] = v;
      updated++;
    }
  }
  if (added == 0 && updated == 0) return const PrefMergeResult();
  final pruned = WatchStats.prune(merged, now: now);
  return PrefMergeResult(
    value: jsonEncode(pruned),
    added: added,
    updated: updated,
  );
}

/// `last_episode:map`：同一 bvid 取 `updatedAt` 新的；上限 200。
PrefMergeResult mergeLastEpisode(String? localRaw, String? incomingRaw) {
  final local = _decodeMap(localRaw);
  final incoming = _decodeMap(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final merged = <String, Object?>{};
  for (final e in (local ?? const <String, Object?>{}).entries) {
    merged[e.key] = e.value;
  }
  var added = 0;
  var updated = 0;
  var skipped = 0;
  for (final e in incoming.entries) {
    final cur = merged[e.key];
    if (cur == null) {
      merged[e.key] = e.value;
      added++;
      continue;
    }
    if (_intOf(_fieldOf(e.value, 'updatedAt')) >
        _intOf(_fieldOf(cur, 'updatedAt'))) {
      merged[e.key] = e.value;
      updated++;
    } else {
      skipped++;
    }
  }
  if (added == 0 && updated == 0) {
    return PrefMergeResult(skipped: skipped);
  }
  final order = merged.keys.toList();
  final trimmed = _trimByUpdatedAt(merged, order, LastEpisodeStore.maxEntries);
  return PrefMergeResult(
    value: jsonEncode(trimmed),
    added: added,
    updated: updated,
    skipped: skipped,
  );
}

/// `search_history:keywords`：去重后**备份里的排在前面**，再按上限 20 截断。
///
/// 取舍：备份里的顺序是"导出那台设备上的新→旧"，本机的也是。没有时间戳就
/// 无法真正按新旧交错，这里按任务约定把备份整段前置 —— 本机独有的关键词
/// 接在后面，超出 20 个时先丢的是**最旧的本机关键词**。
PrefMergeResult mergeSearchKeywords(String? localRaw, String? incomingRaw) {
  final local = _decodeStringList(localRaw);
  final incoming = _decodeStringList(incomingRaw);
  if (incoming == null || incoming.isEmpty) return const PrefMergeResult();
  final localSet = local?.toSet() ?? const <String>{};
  final merged = <String>[];
  final seen = <String>{};
  var added = 0;
  for (final k in incoming) {
    if (!seen.add(k)) continue;
    merged.add(k);
    if (!localSet.contains(k)) added++;
  }
  for (final k in local ?? const <String>[]) {
    if (!seen.add(k)) continue;
    merged.add(k);
  }
  final capped = merged.length > SearchHistoryStore.maxEntries
      ? merged.sublist(0, SearchHistoryStore.maxEntries)
      : merged;
  if (added == 0 &&
      capped.length == (local?.length ?? 0) &&
      capped.length == merged.length) {
    return const PrefMergeResult(keptLocal: true);
  }
  return PrefMergeResult(
    value: jsonEncode(capped),
    added: added,
  );
}

/// `schedule:data_v1`：**本地已有非空内容就不覆盖**，只在本地为空时导入。
///
/// 判据是「有没有真的写过字/上过色的格子」（[scheduleHasData]），不是
/// "存过没有"：`ScheduleStore.load` 首次使用就会把一张 3 列 × 8 空的
/// 默认表落库，按"存过"判会让新手机永远导不进日程。
PrefMergeResult mergeSchedule(String? localRaw, String? incomingRaw) {
  final incoming = incomingRaw?.trim() ?? '';
  if (incoming.isEmpty) return const PrefMergeResult();
  if (!_isParsableSchedule(incoming)) {
    return const PrefMergeResult(
      notes: ['备份里的日程数据不完整，已跳过（没有覆盖本机日程）'],
    );
  }
  if (scheduleHasData(localRaw)) {
    return const PrefMergeResult(
      keptLocal: true,
      notes: ['日程已保留本机数据'],
    );
  }
  if (!scheduleHasData(incoming)) {
    return const PrefMergeResult();
  }
  return PrefMergeResult(value: incoming, updated: 1);
}

/// 本机日程里有没有"真内容"（任一格子有字或上过色）。
///
/// 解析不了 → **当作有内容**：坏数据可能是用户唯一的一份，宁可这次不导入
/// 也不拿备份去覆盖它（用户仍可以在日程页手动修改，改完再导）。
bool scheduleHasData(String? raw) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return false;
  try {
    final data = ScheduleData.fromJson(jsonDecode(text));
    return data.rows.any((r) => !r.isEmpty);
  } catch (_) {
    return true;
  }
}

bool _isParsableSchedule(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return false;
    return decoded['rows'] is List || decoded['columns'] is List;
  } catch (_) {
    return false;
  }
}

// ==================== 内部：解码 / 取值小工具 ====================

List<Object?>? _decodeList(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is List ? List<Object?>.from(decoded) : null;
  } catch (_) {
    return null;
  }
}

Map<String, Object?>? _decodeMap(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    return {
      for (final e in decoded.entries) e.key.toString(): e.value,
    };
  } catch (_) {
    return null;
  }
}

List<String>? _decodeStringList(String? raw) {
  final list = _decodeList(raw);
  if (list == null) return null;
  return [
    for (final e in list)
      if (e is String && e.trim().isNotEmpty) e.trim(),
  ];
}

String _sourceKeyOf(Object? e) {
  if (e is! Map) return '';
  return (e['name'] ?? '').toString().trim().toLowerCase();
}

String _bookKeyOf(Object? e) {
  if (e is! Map) return '';
  final url = e['detailUrl'];
  if (url is! String) return '';
  return bookKeyFor(url);
}

String _progressKeyOf(String raw) {
  final key = raw.trim();
  if (key.isEmpty) return '';
  // 存储里已经是归一化过的键；这里再归一一次，吃掉手改 / 老版本留下的差异
  return bookKeyFor(key);
}

String _historyKeyOf(Object? e) {
  if (e is! Map) return '';
  final bvid = e['bvid'];
  if (bvid is! String || bvid.isEmpty) return '';
  final page = e['pageIndex'];
  final index = page is num ? page.toInt() : 0;
  return '${bvid}_$index';
}

Object? _fieldOf(Object? e, String name) {
  if (e is! Map) return null;
  return e[name];
}

int _intOf(Object? v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? 0;
  return 0;
}

DateTime _dateOf(Object? v) {
  if (v is String) {
    return DateTime.tryParse(v) ?? DateTime.fromMillisecondsSinceEpoch(0);
  }
  return DateTime.fromMillisecondsSinceEpoch(0);
}

/// 按 `updatedAt` 倒序保留 [limit] 条（**稳定**：同时间戳按原顺序）。
Map<String, Object?> _trimByUpdatedAt(
  Map<String, Object?> map,
  List<String> order,
  int limit,
) {
  if (map.length <= limit) return map;
  final index = <String, int>{
    for (var i = 0; i < order.length; i++) order[i]: i,
  };
  final entries = map.entries.toList();
  entries.sort((a, b) {
    final diff =
        _intOf(_fieldOf(b.value, 'updatedAt')) -
            _intOf(_fieldOf(a.value, 'updatedAt'));
    if (diff != 0) return diff;
    return (index[a.key] ?? 0) - (index[b.key] ?? 0);
  });
  return {
    for (final e in entries.take(limit)) e.key: e.value,
  };
}
