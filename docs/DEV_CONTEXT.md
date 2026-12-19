# amoTV 开发上下文（DEV_CONTEXT）

> **给接手的人 / 子智能体**：先读这份文件，再动手。它记录的是「现在代码长什么样」，
> 不是设计愿景。改完代码如果动了模块职责、红线、存储 key，**顺手改这里**
> （这份文档随开发维护；`CHANGELOG.md` 归发布脚本，别手改）。
>
> 最近一次对齐：v2.104.0（2026-12-19，**弹幕样式细化（AI 批）+ 选集页右滑评论区（AJ1 批）+ 规则搜索结果补封面/评分（AJ2 批）**：
> **AI 批**：`models/danmaku_settings.dart` 加 `fontWeight`（100~900 步进 100，默认 600 = 原 w600）、
> `colorEnabled`（默认 true 原色；false 统一白 `0xFFFFFFFF`）、`staySec`（1.0~6.0 步进 0.5，
> 默认 3.5 = 原 `kDanmakuStaySec`），各带 `kDanmakuFontWeight*` / `kDanmakuStaySec*` 常量与
> 吸附百位 / `normalizeStaySec` 归一化；`widgets/danmaku_overlay.dart` 新增 `danmakuFontWeightOf(int)`，
> `_spawn` 改用设置的字重 / 颜色 / 顶底停留（`staySec / _speedScale` 倍速联动），`didUpdateWidget`
> 字重进重算布局判据、设置变化走既有清屏重载，`DanmakuLanes(staySec:)` / `_lanes?.staySec` 同步；
> `widgets/danmaku_settings_sheet.dart`「外观」分区加字重滑杆（`danmaku-font-weight`，极细~黑体 + w 数字）、
> 彩色弹幕开关（`danmaku-color-enabled`）、顶/底停留时长滑杆（`danmaku-stay-sec`），预览文字颜色 / 字重同步。
> 测试 `test/danmaku_ai_batch_test.dart`（15 例）。
> **AJ1 批**：`pages/player_page.dart` 全屏抽屉 `PageView` 页序改为 `[评论(0), 选集(1)]`
> （`_drawerPageOf` / `_drawerTabOfPage`）：选集页**右滑**到评论、评论页**左滑**回选集，初始页按 tab，
> 评论页保持 `_drawerCommentsVisited` 懒建；非全屏 `_showEpisodeSheet()` 改为 `_EpisodeSheet`
> StatefulWidget（`showModalBottomSheet(isScrollControlled: true)`，高约屏高 65%，顶栏「评论 / 选集」
> 页签 + 关闭 ×（样式共用 `_DrawerTabButton`），双页 `PageView` `[评论懒建, 选集]` 初始页 1，
> 选集页右滑到评论；弹层内 `_commentSourceChoice` / `PageController` 自持不污染全屏抽屉；
> 点集 `Navigator.pop(i)` 后外层 `_switchToPage`；`_buildDrawerComments({source, onSourceChanged})`
> 加参数（全屏抽屉不传走原状态）。测试 `test/player_fullscreen_drawer_test.dart`（更新滑动方向）、
> `test/player_episode_sheet_test.dart`（3 例）。
> **AJ2 批**：`services/bgm_api.dart` 的 `BgmSubject` 加可选 `score / rank / eps / airDate`，
> `parseBgmSearch` 解析 large 字段，新增 `searchSubjectsLarge`（`?type=2&responseGroup=large&max_results=3`），
> 旧 `searchSubjects` 不动；新增 `services/rule_meta_service.dart`（`RuleSearchMeta`、
> `normalizeMetaTitle` 复用 `normalizeDanmakuTitle`、`pickBestBgmSubject`、`RuleMetaService.lookup`
> 缓存 TTL 7 天 → 搜索 → 挑选 → 写缓存、`enrichTitles` 并发 2 可取消、prefs `rule_meta:cache` 上限 500
> 按 `at` 淘汰）；`pages/rule_search_page.dart` 最多 40 个归一化去重标题异步渐进补元数据（token 丢弃晚到），
> 条目行有 cover 用 `CoverImage`（48×64）、副信息「★ 评分 · 全 N 话 · YYYY-MM」只拼存在字段，全无回退 host。
> 测试 `test/rule_meta_service_test.dart`、`test/rule_search_page_test.dart` +7、`test/bgm_api_test.dart` +2。
> 见第 3.2 / 3.3 / 3.4 / 3.6 / 5 节与第 8 节 v2.104.0）。
>
> 上一版：v2.103.0（2026-12-19，**工程批：门禁失败摘要 + 失败文件单跑复核 + `--no-retry` + GitHub Actions CI**：
> `app/tools/gate.sh` 批失败时打印失败摘要（步骤名 + 失败用例摘要 + 日志尾部），并解析失败测试文件
> 逐个单跑复核（单跑通过 → 「疑似偶发」视为该批通过；仍失败 → 稳定失败 + 该文件摘要并 GATE FAILED；
> `--no-retry` 关闭复核、失败即退出；`GATE_RETRY_TIMEOUT` 默认 900s）；新增 `.github/workflows/ci.yml`
> （push `main` / PR 跑 `gate.sh --no-build`）；`README.md` 同步到 v2.102.0。见第 2 节与第 8 节 v2.103.0）。
>
> 上一版：v2.101.0（2026-12-19，**规则源外部流自动匹配弹幕（AG 批）**：
> `models/danmaku_settings.dart` 加 `autoMatchDanmaku`（默认 true，缺字段 / 脏值回默认开）；
> `widgets/danmaku_settings_sheet.dart` 播放分区加「自动匹配弹幕（规则源）」开关
> （key `danmaku-auto-match`），面板里把它打开时立即对当前外部流补试一次。
> `services/bili_danmaku_match.dart`：`normalizeDanmakuTitle`（全角转半角 / 小写 /
> 去「第 N 季」「Season N」「全集」「完结」「官方」等装饰与标点，只留中英文数字）、
> `biliVideoTitleScore`（相等 1.0；一方包含另一方且长度比 ≥ 0.6 取该比；否则 0）、
> `pickBestBiliVideoForDanmaku`（阈值 0.6，同分取 `playCount` 高）、
> `BiliDanmakuMatchService.autoMatch({workTitle, episodeIndex})`（`searchVideo` 最多 2 次
> → 挑选 → `fetchVideoMeta` 取 cid / pages → `fetchDanmaku`；多 P 用 `pages[episodeIndex].cid`；
> 永不抛，结果为 `BiliAutoMatch`）。
> `pages/player_page.dart`：外部流起播后 / 弹幕设置读到后 / 打开开关时触发
> `_maybeAutoMatchExternalDanmaku()`；条件 = 外部流 + 已起播 + 设置已读 + 开关开 +
> 本集未尝试过（`_extAutoDanmakuTried`，切集 / 切源复位）+ 当前集缓存为空 + 标题非空 +
> prefs 无 `dandan:match` / `bili_dm_match` 映射；成功写 `bili_dm_match`
> （`ext:<episodeUrl>`）、打开弹幕显示、SnackBar「已自动匹配弹幕（来自 B 站 · <标题>）」；
> 失败静默只 `debugPrint`；每集只自动尝试一次。外部流切集 / 切源时清掉共享的
> `_danmakuCache[_currentCid]` 槽位（原来多集外部流切集会串上一集弹幕）。
> 见第 3.2 / 3.3 / 3.4 / 3.6 节、第 5 节与第 8 节 v2.101.0）。
>
> 上一版：v2.91.0（2026-12-15，**规则源健康检查 + 规则 JSON 在线编辑 + 跨源入口收尾（V 批）**：
> 新增 `services/video_rule_health_service.dart`：`check(rule, {keyword='test'})` 复用
> `VideoRuleService.searchAll` 跑单条规则，归类 `ok`（带条数）/ `noResult` /
> `unsupported` / `error`（含原因）、**永不抛**；`checkAll(rules, {concurrency=2,
> onProgress, isCancelled})` 并发 2、可取消；结果存 `video_rules:health`
> （`{ruleId: {status, count, message, at}}`，上限 200，读失败回空，**不存原始 HTML**）。
> `video_rule_page.dart`：每行健康角标（可用 N 条 / 无结果 / 不支持 / 失败 / 未检查）、
> ⋮「检查全部规则」（进度 + 取消）、行菜单「检查这个源」；点一行（或行菜单「编辑 JSON」）
> 打开 JSON 编辑框（预填 `toJson()`，`parseVideoRule` 校验失败在框内给原因）；
> 名称（id）变更**按新规则加入**并实时提示，原规则保留；编辑后启用状态保持。
> `rule_search_page.dart`：分组标题旁显示该源上次健康状态（已检查时），0 结果时区分
> 「没搜到」与「不支持 / 失败」（标题「部分源不可用」+ 坏源原因排前）。
> 播放页源面板「换源…」无候选文案改为「没找到其它可用的源」。
> 见第 3.4.5 节、第 5 节、第 7 节基线与第 8 节 v2.91.0）。
>
> 上一版：v2.90.0（2026-12-15，**规则源 JSON API 模式（U 批）**：
> 模型加 Kazumi 同名 `searchMode` / `chapterMode` / `searchApiConfig` /
> `chapterApiConfig`（索引逐字段透传）；新增 `services/video_rule_json.dart`
> （JSONPath 子集 `$.a.b` / `[0]` / `[*]` / `$['k']`，`..` / 过滤 / 切片静态报不支持）；
> `video_rule_service.dart` 接 API 模式搜索（GET/POST、query/headers/body JSON 或表单、
> `listPath`/`namePath`/`sourcePath`/`sourceTemplate`）与两种章节格式
> （`nested` / `delimited`，含 `episodePage` 模板）；`RuleSearchItem` 带原始
> `source` 传给详情页；API 规则跑不了时提示「规则用了本版不支持的写法：<原因>」。
> 13 条规则同步后 6 条 API 源实测 5 条出结果（见第 3.4.4 节、第 7 节基线与第 8 节 v2.90.0）。
>
> 上一版：v2.89.0（2026-12-15，**规则源离线下载（T 批）**：
> 新增 `services/rule_download_service.dart`：mp4/flv 直链流式落 `video.mp4`；
> m3u8 拉播放列表 + 并发 4 下全部分片（AES-128 密钥一起下），改写成本地
> `index.m3u8`（只含相对文件名）；目录 `<support>/rule_cache/<ruleId>/<episodeKey>/`，
> 单集上限 4GB / 分片 5000，失败 / 取消清理 `.tmp`；索引单 key
> `rule_downloads:list`（上限 500 条）。播放页源面板加「下载本集 / 已下载」，
> 下载中 SnackBar 进度 + 取消；「视频源」管理页顶部加「规则 / 已下载」分段，
> 已下载列表支持本地 `file://` 播放（不发嗅探）、单条删除连带删目录。
> 见第 3.4.3 节、第 5 节、第 7 节基线与第 8 节 v2.89.0）。
>
> 上一版：v2.88.0（2026-12-15，**规则源 XPath 补齐 + 规则源观看历史（S 批）**：
> `video_rule_html.dart` 的 XPath 子集补齐谓词 `text()='v'` / `text()="v"`、轴
> `parent::` / `following-sibling::` / `preceding-sibling::` / `child::` 与联合
> `A | B`（各支求值后按 **HTML 文档顺序**合并去重）；`contains(text(),…)` /
> `following::` / `ancestor::` / `descendant::` / `@*` 仍静态报不支持。
> 新增 `services/video_rule_history_store.dart`（单 key `video_history:list`，
> 上限 200 条、单条集列表截断 500 集）；播放页外部流在进度上报 / 退出 / 切集时
> 写入规则源历史（带 positionMs / durationMs）；历史页顶部新增「B 站历史 / 视频源」
> 分段切换，视频源段展示规则名 / 作品名 / 集名 / 进度条 / 时间，点击经规则重新嗅探后
> 打开 `PlayerPage`（带 episodes / episodeIndex / positionMs）续播，支持单条删除与
> 清空；切到视频源段**不触发 B 站同步**。
> 见第 3.4.2 节、第 5 节、第 7 节基线与第 8 节 v2.88.0）。
>
> 上一版：v2.87.0（2026-12-14，**规则同步的可达性与可见性（R 批）**：
> 规则索引与规则文件下载加**镜像回退**（用户选的镜像 → 上次成功的镜像 →
> 公共镜像 gh-proxy / ghfast / ghproxy.net → 直连兜底；**只对
> `github.com` / `githubusercontent.com` 域生效**；单个索引最多 3 个候选、每个
> 20s 超时；全失败报「直连与镜像均失败：<最后原因>」）；
> 失败原因写 `video_rules:index_last_error`、成功清空；规则页 AppBar 新增
> 显眼的一键「同步规则」按钮（空地址先播种默认仓库、同步中转圈禁用、
> 成功/失败 SnackBar、失败带「重试」），页面顶部常驻可点击的「上次同步失败：
> <原因>（点此重试）」；搜索页空态也给「同步规则」按钮；默认地址播种升级到
> `video_rules:index_seeded_v2`（老用户空地址重填一次，之后再清空不回填）。
> 见第 3.4.2 节、第 5 节、第 7 节基线与第 8 节 v2.87.0）。
>
> 上一版：v2.86.0（2026-12-14，**规则仓库自动同步 + 跨源自动切换（O2）**：
> 启动 8 秒后静默检查一次规则索引（**24 小时节流、没填地址不联网、失败不弹窗**），
> **首次启动自动填入内置默认仓库** —— 就是 Kazumi 那个仓库
> （`https://raw.githubusercontent.com/Predidit/KazumiRules/main/index.json`，
> 目录形态 `<name>.json`，字段名按 Kazumi 写法翻译，见第 3.4.2 节）；
> 用户清空地址后不再填回（`video_rules:index_seeded`）；
> 规则页索引对话框显示「上次同步」、页面顶部显示「内置 N 条 / 仓库 M 条」；
> 播放页外部流报错时按
> **① 重嗅当前集一次 → ② 跨源匹配（最多 2 个源）→ ③ 终局错误** 恢复，
> 总预算 20 秒、跨源起播**保留当前位置**，源面板新增「换源…」。
> **同一版 P 批**：弹幕同文合并（默认关）/ 倍速联动 / 时间偏移 ±180 / 屏蔽词 `/正则/`、
> 楼中楼预览默认 2 条 + 展开其余 N 条；**Q 批**：全屏（横屏）评论 / 选集改右侧滑入抽屉、
> 评论区刷新失败保留旧数据并挂顶部可重试 banner。
> 见第 3.2 / 3.3 / 3.4 / 3.4.2 节、第 5 节的 `video_rules:index_last_sync` /
> `video_rules:index_seeded`、坑 26 / 坑 27 / 坑 28 / 坑 29）。
>
> 上一版：未发布（2026-12-14，**内置规则包 + 远程索引（O1）**：规则清单
> 可以由 `app/tools/build_video_rules.dart` 生成一个 Dart 常量
> （`services/video_rule_bundle.dart`，**不用 assets**，因为 `pubspec.yaml` 是
> 红线），首次启动 / 升级时由 `services/video_rule_bundle_loader.dart` 合并进
> 本机；规则页 ⋮ 多一个「从索引地址更新…」。仓库里的内置清单**初始为空**，
> 生成工具是通用的（吃一个索引 URL，认三种形态），不认识任何具体站点。
> 见第 3.2 / 3.3 / 3.4 节、第 5 节的 `video_rules:bundle_version` /
> `video_rules:index_url`）。
>
> 更早：v2.85.0（2026-12-14，**视频规则源接通（N2）**：搜索 → 选线路 / 集 →
> 播放 → 手动换源 / 换线路。新增 `services/video_rule_html.dart`（手写极简 DOM +
> CSS / XPath 子集，**不引 html 包**）、`services/video_rule_service.dart`（Dio 抓页 +
> 原生解析 + 单源隔离）、3 个页面（搜索 / 详情选集 / 视频源管理）与
> `models/external_stream.dart`；播放页新增 `externalStream` 分支（跳过 B 站取流、
> 播完自动连播、`onUrlExpired` / `onError` 重新嗅探同一集、底栏「源 · 线路」面板），
> B 站专有能力（弹幕 / 字幕 / 评论 / 清晰度 / 下载）在该模式下**入口不渲染**。
> 合集页「本地缓存」卡下方多一张同规格「视频源」卡。见第 3.2 / 3.3 / 3.4 节、
> 第 6 节坑 25）。
>
> 上一版：v2.84.0（2026-12-14，**一键数据备份 / 恢复** + **索引下载镜像前缀**：
> 个人页设置里「导出备份 / 导入备份」，只带白名单里的本地偏好（黑名单再挡一层，
> 凭据一个都不导出），导入按「本机已有优先」逐类合并、任何校验不过就一个 key 都不写；
> 索引页多了「下载线路」下拉（直连 / 三个公共 GitHub 加速），**只改写索引 JSON 的
> 下载地址**，镜像失败自动回落直连。见第 3.4 / 3.5 节与第 5 节的
> `reader:index_mirror` / `backup:last_export_at`）。
>
> 更早：v2.83.0（2026-12-14，本地缓存视频**多选删除 + 删除提速**：进页面把
> `last_scan` 里的可删目录播种给原生白名单（`seedAllowedDeleteUris`），冷启动后
> 第一次删除不再重扫整棵树；列表加选择模式（长按进、组头全选、一次通道调用删
> 一批）。同批还含此前未发布的 v2.82.0：`last_scan` 加 `schema`、旧数据进页面自动
> 重扫一次、⋮ 始终渲染。详见第 3.3/3.4/3.9 节与坑 24 的补充）。
>
> 更早：v2.81.0（2026-12-03，本地缓存视频**删除**：单集删 `c_<cid>`、
> 整组删 avid 目录，原生递归删 + 写权限 + 扫描白名单，见第 3.9 节的
> `BiliCachePlugin` 与坑 24 的三条补充；v2.80.0 是这批缓存视频的扫描与播放
> （`entry.json` + `video.m4s` + `audio.m4s` + `danmaku.xml`，见第 3.3/3.4 节的
> `bili_cache_*`）；v2.79.0 是书源请求选项 POST + `{{…}}` 地址模板，同日补
> 分卷目录「字段 XPath 相对化」修复，见第 6 节坑 23）。

---

## 1. 项目是什么

一个「反短视频成瘾」的 B 站点播方案：只看白名单里的视频，没有推荐流（App 内的推荐页是
按自己的观看历史算的，不走 B 站首页算法）。三个部分：

| 部分 | 位置 | 作用 |
|------|------|------|
| Flutter App「amoTV」 | `app/` | 安卓端。5 个页签：合集 / 推荐 / 阅读 / 历史 / 个人 |
| PC 端 Python CLI | `whitelist.py` | 维护 `whitelist.json`：add / remove / list / serve / push |
| 油猴脚本 | `amotv.user.js` | 在 B 站网页上「一键加白」，POST 给本地 `whitelist.py serve` |

**同步方式**：`whitelist.json` 放在 GitHub Gist，App 通过 `api/github_api.dart` 读写
（token + gist_id 存 secure storage）。App 侧数据源抽象在 `sync/whitelist_source.dart`
（Gist 实时 API → Gist raw → LAN → 本地文件 → 缓存，逐级回退）。

数据格式：`whitelist.json` 当前 v4（`models/whitelist_video.dart` 顶部注释写了 v1→v4 的演进：
v2 分 P、v3 合集、v4 UP 主）。书源（阅读模块）**不进 Gist**，只在本机。

---

## 2. 快速上手

```bash
cd D:/pythoncode/bili-whitelist

# 开发中自查（analyze + 你改到的测试文件）
bash app/tools/gate.sh --quick test/history_store_test.dart
bash app/tools/gate.sh --quick history          # 简写：test/ 下找 *history*_test.dart
bash app/tools/gate.sh --quick                  # 只有 analyze

# 发版前全量门禁：analyze + 279 个测试文件分 7 批 + build apk --debug
bash app/tools/gate.sh
bash app/tools/gate.sh --no-build               # 不构建 APK
bash app/tools/gate.sh --no-retry               # 不做失败文件单跑复核（默认会复核）

# 单跑一个测试（不经过门禁）
cd app && flutter test test/history_store_test.dart

# 发布（版本自增 → CHANGELOG → 安全扫描 → commit → push commit → 打 tag 并 push
#       → 构建 → gh release create → 自检远端 main/tag/asset）
bash app/tools/release_all.sh 2.71.0 --notes C:/Users/HP/.kimi-tmp/v2710.md
```

- 门禁脚本：`app/tools/gate.sh`（见第 7 节）；批失败会打印失败摘要并单跑失败文件复核
  （`--no-retry` 关闭）；CI 见 `.github/workflows/ci.yml`（push `main` / PR 跑 `gate.sh --no-build`）
- 发布脚本：`app/tools/release_all.sh`（文件头有全部开关：`--all-abis` / `--with-screenshots` / `--no-push` / `--dry-run`）
- **push 走 SSH over 443**（`AMOTV_PUSH_REMOTE` 可覆盖，默认
  `ssh://git@ssh.github.com:443/Tukist/bili-whitelist.git`，不读 `git remote get-url origin`）；
  push 失败**立刻中止**并打印手工补救命令（不会继续跑到「发布完成」）；脚本末尾**自检**
  远端 `main`/tag 是否等于本地 HEAD、Release asset 是否 `state=uploaded` 且大小一致，不符即非零退出。
- **绝对不要**跑 `flutter test -d <设备>` / integration_test：会重装 App、清掉 B 站登录态与
  GitHub 配置（`flutter_secure_storage`）以及本地偏好。

---

## 3. 模块地图（`app/lib/`）

### 3.1 `api/` —— 网络接口层

| 文件 | 职责 |
|------|------|
| `api/bilibili_api.dart` | **红线文件**。全部 B 站 REST 接口：view / 搜索 / playurl / 评论 / 动态 / 专栏 / 字幕 / 收藏 / 历史 / 稍后再看 / 关注 / 直播等；全局请求头、Cookie、WBI 签名调用也在这里 |
| `api/github_api.dart` | Gist 配置（`github_token` / `gist_id`，secure storage）+ 只读写 `whitelist.json` |
| `api/playview_api.dart` | App gRPC `PlayView` 取流（「免流兼容」开关打开时走这条，配 `kBiliAppUA`） |
| `api/live_danmaku_client.dart` | 直播弹幕 WebSocket：认证 / 心跳 / 断线重连 |
| `api/translate_api.dart` | 翻译接口与配置（`translate_base_url` / `translate_api_key` / `translate_model`） |
| `api/sherpa_audio.dart`、`api/sherpa_model.dart` | 实时转写：音频预处理、模型下载/解压 |
| `wbi/wbi_signer.dart` | WBI 签名（img_key/sub_key → mixinKey → w_rid），纯函数 |

### 3.2 `models/` —— 数据模型（关键几个）

| 文件 | 职责 |
|------|------|
| `models/whitelist_video.dart` | 白名单 v4 结构：`WhitelistData` / `WhitelistVideo` / `CollectionInfo` / `PageInfo`，含 v1→v4 兼容解析 |
| `models/book_source.dart` | legado 书源模型：search / detail / toc / content 四段规则 + 原始 JSON |
| `models/video_rule.dart` | **N1 新增**：第三方「视频规则源」模型（搜索 / 剧集线路 / 播放页 / headers）。选择器**复用** `book_rule/selector.dart` 的 `parseSelector`，`<js>` / `@js:` / `@get:` 在 `validateVideoRuleSelectors` 里一律判 `js` 并给原因；`parseVideoRule` / `normalizeVideoRule` / `videoRuleIdFor` / `isUsableVideoRule` 都是纯函数。**不做 UI、不内置任何规则 JSON**。**O1**：加 `version`（字符串，`compareVideoRuleVersion` **按数字段**比较，`1.2 < 1.10`）与 `rebuildVideoRule`（只换一个字段的复制入口 —— 加字段时不用改一串调用点） |
| `models/external_stream.dart` | **N2 新增**：播放页的外部流参数（`ExternalStream`：url / audioUrl / format / headers / episodes / episodeIndex / sourceName / title / roadName / **rule + episodeUrl**（重新嗅探要用）/ timeoutMs）与最小集引用 `RuleEpisodeRef`。为什么带规则本体：直链几分钟就过期，`onUrlExpired` / `onError` 要用同一条规则重嗅同一集，页面不必回头查存储 |
| `models/search_result.dart` | B 站搜索单条结果（只用于展示与「加入白名单」，不参与同步） |
| `models/schedule.dart` | 日程（`ScheduleData`，本机 `schedule:data_v1`） |
| `models/playlist_context.dart` | 播放页的「当前播放上下文」（来自哪个合集 / 分 P 序号等） |
| `models/danmaku.dart`、`danmaku_lanes.dart`、`danmaku_settings.dart` | 弹幕数据、轨道排版、显示设置。**P 批**：`normalizeDanmakuText` / `mergeDuplicateDanmaku`（同文合并，窗口 5s，保留原文 `xN` 与首条 mode/color/fontSize）；设置新增 `dedup`（默认关）/ `followSpeed`（默认开）/ `timeOffsetSec`（±180）；`isTextBlocked` 支持 `/正则/`（≤64 字符、编译缓存、非法降级字面量）。渲染层 `DanmakuOverlay` 支持 `playbackSpeed` 倍速联动与时间偏移（游标与发射统一 `pos − offset` 口径）；热度曲线仍用缓存原始列表。**W 批**：设置新增 `fontSize`（0=按源档位自动映射，10~30=固定字号）、`travelSec`（2~8，默认 4.0 = `kDanmakuTravelSec`）、`borderWidth`（0.1~3.0，默认 1.0 四向阴影偏移）、`lineHeightRatio`（0~3，默认 1.6 = 17px×1.6）；缺字段回默认、脏值 normalize，默认设置逐值保持老行为。**v2.97.0（AB 批）**：`Danmaku` 加可选 `source`（默认 `''`，B 站本地/在线弹幕为空串）；新增纯函数 `parseDandanComments(String json)`（弹弹play `/api/v2/comment/{id}` 的 `{comments:[{p,m}]}` → `Danmaku`，按 Kazumi 口径 `p` = 时间,模式,颜色,来源，字号固定 `kDandanDanmakuFontSize = 25`，坏数据跳过、按时间升序）；设置加三个来源开关 `sourceBili` / `sourceGamer` / `sourceOther`（默认全开；缺字段/脏值回默认开）与 `allowsSource` / `filterBySource`（含 `BiliBili` / 含 `Gamer` / 其余归「其它聚合来源」）。**v2.104.0（AI 批）**：样式细化 —— `fontWeight`（100~900 步进 100，默认 600 = 原 w600；`kDanmakuFontWeightMin/Max/Step/Default`，归一化吸附百位再 clamp）、`colorEnabled`（默认 true 原色；false 统一白 `0xFFFFFFFF`）、`staySec`（1.0~6.0 步进 0.5，默认 3.5 = 原 `kDanmakuStaySec`；`kDanmakuStaySecMin/Max/Step/Default`、`normalizeStaySec`）；`kDanmakuStaySec` / `kDanmakuTravelSec` 常量值未动 |
| `models/comment.dart`、`dynamic_item.dart`、`article.dart`、`subtitle.dart`、`upowner.dart`、`live_*.dart`、`video_shot.dart`、`update_info.dart`、`float_window_prefs.dart` | 各自模块的数据结构 |

### 3.3 `pages/` —— 页面

页面不是「一页一文件」那么干净：`playlist_page.dart` 是首页壳（PageView + 底部导航 +
个人页），几个大页面单文件几千行。

| 功能组 | 文件 |
|--------|------|
| 首页壳 / 合集 | `playlist_page.dart`（**5 页签顺序的唯一定义处**：`kTabCollections`=0 / `kTabRecommend`=1 / `kTabReading`=2 / `kTabHistory`=3 / `kTabPersonal`=4；个人页 = `WatchStatsPage` 的统计 + 设置区；合集页「本地缓存」通栏卡下方**N2 起还有一张同规格「视频源」卡**，同宽同高、不塞进同一个 Row）、`collection_page.dart`（多层合集导航） |
| 播放 / 播放器 | `player_page.dart`（核心，约 1.2 万行：手势、倍速、弹幕、评论、取流、小窗、上报；**v2.80.0 起支持外部本地媒体** `LocalMedia`：只给 `content://` 音视频 URI + 本地弹幕，整段跳过取流（**AH 批**：新增可选参数 `progressScope`，默认 null；非空时 `PlaybackProgress` 键变成 `playback_progress:<bvid>#<scope>_<pageIndex>`（`_progressBvid` 拼 `'$bvid#$scope'`，7 处读写 / 清除 / 远程补查在途 key 全部同口径），为 null 时行为不变、键仍是 `playback_progress:<bvid>_<pageIndex>`；本地缓存页传 `entry.cid > 0 ? '${entry.cid}' : entry.dirName` 隔离同视频多分 P 的进度，只隔离 `PlaybackProgress`，`LastEpisodeStore` / B 站历史写入不变）；**v2.85.0（N2）加 `ExternalStream`**：外部规则源直链，跳过 B 站取流 / 分 P / 弹幕 / 字幕 / 评论 / 清晰度 / 下载，播完自动连播，`onUrlExpired` / `onError` 重嗅同一集，底栏只剩「倍速 / 源 · 线路」；**O2 加跨源恢复**：报错时 ① 重嗅当前集一次 → ② 其它已启用源里找同一集（最多 2 个）→ ③ 终局错误，总预算 20 秒，跨源起播带 `positionMs`，源面板「换源…」可手动选源；**Q 批：全屏（横屏）下「评论 / 选集」改为右侧滑入抽屉**（`_drawerOpen` / `_drawerTab`，宽 `min(0.9w, clamp(w/3,320,420))`、左侧圆角 `kRadiusLg`、点左侧遮罩关闭、系统返回键先关抽屉、视频继续播放；选集入口走「更多」→「选集」→ 抽屉选集页签；**AA 批**：抽屉内容区改 `PageView`（页序 **v2.104.0（AJ1 批）起为 `[评论(0), 选集(1)]`**（`_drawerPageOf` / `_drawerTabOfPage` 映射），原先「选集 0 / 评论 1」随 AJ1 批调整；选集页**右滑**到评论、评论页**左滑**回选集，初始页按当前 tab），抽屉内左右滑切页签、点标签 `animateToPage`、边界不越界不关抽屉、抽屉外滑动不参与；评论页仍按 `_drawerCommentsVisited` 懒建，开选集不构建 `CommentListView` / 不发评论请求；抽屉评论关 `enableSortSwipeGesture` 只保留排序词条；**v2.104.0（AJ1 批）**：非全屏 `_showEpisodeSheet()` 改为 `_EpisodeSheet` StatefulWidget（`showModalBottomSheet(isScrollControlled: true)`，高约屏高 65%，顶栏页签「评论 / 选集」+ 关闭 ×（样式共用 `_DrawerTabButton`）+ 双页 `PageView` `[评论懒建, 选集]` 初始页 1（选集），选集页右滑到评论；选集列表逐项保留原样式；`_commentSourceChoice` / `PageController` 弹层自持，不与全屏抽屉共享；点集 `Navigator.pop(i)` 后外层 `_switchToPage`；`_buildDrawerComments({source, onSourceChanged})` 加参数，全屏抽屉不传走原状态））；**v2.88.0（S 批）**：外部流播放中在进度上报（10s tick / 暂停 / 快进快退）/ 退出 / 切集 / 跨源切换时把 `positionMs`、`durationMs` 与当前线路集列表写入 `video_history:list`；`ExternalStream.positionMs` 作为起播位置（历史续播）；**v2.89.0（T 批）**：外部流分支「源 · 线路」面板加「下载本集 / 已下载」（key `player-ext-download`），下载中底部 SnackBar 进度 + 「取消」，完成提示「已下载：<集名>」；下载使用**当前实际在播**的流地址 / 格式 / 请求头（切集 / 重嗅 / 跨源后更新，见 `_extPlayUrl` / `_extPlayFormat` / `_extPlayHeaders`），本地已下载 `file://` 直接 `setDataSource`（`format` 为 `hls` / `progressive`，headers 空，不发嗅探）；**v2.97.0（AB 批）**：弹幕渲染过滤 `_displayDanmakuFor` 先按来源开关过滤；弹幕设置面板（长按弹幕）与外部流源面板都加「从弹弹play匹配弹幕…」入口（未配置凭据提示「请先在 个人 → 设置 → 弹幕源 填写 AppId / AppSecret」），匹配成功后写进 `_danmaku` + `_danmakuCache`、打开弹幕显示、SnackBar「已匹配 N 条弹幕（来自弹弹play）」、记 `dandan:match`；再次进入同一集且 B 站无弹幕 / 外部流时按映射自动命中；**v2.98.0（AC 批）**：全屏抽屉「评论」页签顶部加评论区来源切换（key `player-drawer-comment-source`：B站评论 / Bangumi 评论），B 站视频默认 B站评论（现有 `CommentListView` 不动）、切 Bangumi 渲染 `BangumiCommentsView`；外部流默认 Bangumi 且「B站评论」segment 置灰（无 cid）；外部流源面板加「Bangumi 评论」入口（key `player-ext-comments`，非全屏先切全屏再打开抽屉评论页签）；**v2.101.0（AG 批）**：外部流起播后 / 弹幕设置读到（含超时回默认）后 / 弹幕设置面板里把「自动匹配弹幕（规则源）」打开时调 `_maybeAutoMatchExternalDanmaku()`——条件 = 外部流 + 已起播 `_extPlayStarted` + 设置已读 `_danmakuSettingsLoaded` + 开关 `autoMatchDanmaku` 开 + 本集未尝试过 `_extAutoDanmakuTried` + 当前集 `_danmakuCache[_currentCid]` 为空 + 标题非空 + prefs 无 `dandan:match` / `bili_dm_match` 映射；命中 `BiliDanmakuMatchService.autoMatch(workTitle: ext.title, episodeIndex: _extEpisodeIndex)` → 写 `_danmakuCache` + `_danmaku`、亮弹幕、存 `bili_dm_match`（`ext:<episodeUrl>`，带 `bvid`）、SnackBar「已自动匹配弹幕（来自 B 站 · <标题>）」；失败静默只 `debugPrint`；每集只自动尝试一次（切集 / 切源复位），await 回来复核 mediaKey / 开关 / 缓存防覆盖；切集 / 切源时清共享的 `_danmakuCache[_currentCid]` 槽位（修多集外部流切集串上一集弹幕））、`live_player_page.dart`、`lib/player/bili_dash_player.dart`（原生 DASH 播放器的 Dart 封装） |
| 搜索 | `search_page.dart`（视频 / 番剧 / 专栏等 Tab）、`watch_later_page.dart`、`favorites_page.dart` + `favorite_videos_page.dart`（收藏夹三级浏览）、`followings_import_page.dart` |
| UP 主 | `upowner_page.dart`（详情 / 合集 / 动态 / 专栏）、`followings_import_page.dart` |
| 信箱 | `inbox_page.dart`（白名单 UP 的新视频，卡片堆 + 热度榜） |
| 历史 / 统计 | `history_page.dart`（**v2.88.0**：顶部分段切换「B 站历史 / 视频源」，视频源段展示规则源历史（规则名 / 作品名 / 集名 / 进度条 / 时间），点击按 ruleId 取回规则 → 重新嗅探该集 → 打开 `PlayerPage`（`ExternalStream` 带 `episodes` / `episodeIndex` / `positionMs`）续播；单条删除 / 清空与 B 站历史一致；切到视频源段不触发 B 站同步）、`daily_history_page.dart`、`watch_stats_page.dart`（**同时是个人页**：热力图 + 设置区） |
| 阅读（书源 / 本地书） | `reading_page.dart`（阅读页签；v2.72.0 起顶部还有「导入本地书」，本地书点进直接读）、`book_search_page.dart`、`book_detail_page.dart`（**只服务网络书**：本地书不会出现在搜索里，书架点本地书也不经详情页）、`book_reader_page.dart`（网络书与本地书共用：正文来源走 `ChapterContentLoader`；**三种呈现**：滚动 `SingleChildScrollView`+`SelectableText` / 左右翻页 `PageView`+`book_paginator` / **图片页** `Image.file`（PDF，v2.73.0，强制逐页滚动、按钮叫「上一页 / 下一页」））、`book_source_page.dart`、`book_source_picker_page.dart` |
| 视频规则源（第三方站，N2） | `rule_search_page.dart`（搜索：按源分组「源名 · N 条 · 状态」，可取消、离开即丢结果；空态指向视频源管理；**v2.91.0（V 批）**：分组标题旁显示该源上次健康状态（只读 prefs），0 结果时区分「没搜到」与「不支持 / 失败」（标题「部分源不可用」，坏源原因排前）；**v2.104.0（AJ2 批）**：搜索结果最多 40 个归一化去重标题经 `RuleMetaService.enrichTitles` 异步渐进补 Bangumi 元数据（token 取消、晚到丢弃；`RuleSearchPage.metaService` 可注入），条目行有 cover 用 `CoverImage`（48×64）否则保持原占位，副信息行「★ 评分 · 全 N 话 · YYYY-MM」只拼存在字段（score 1 位小数、eps>0、airDate 前 7 位），全无则回退 host）、`rule_detail_page.dart`（线路 chips + 集列表；**点某一集才嗅探**，失败按分类给话；解析不出线路说「规则可能已失效」而不是网络错误；**W 批**：>200 集显示每 100 集一段的分段条（key `rule-segment-N`，2018 集 → 21 段），段内懒加载、切线路回第 1 段；≤200 集不显示；**X 批**：长按集或右上角「批量下载」（key `rule-batch-download`）进选择模式，点集 = 切换勾选、不播放，底部条「下载选中的 N 集」（key `rule-select-bar` / `rule-batch-confirm`）一次排进 `RuleDownloadQueue`（服务层单例，入队后离开页面仍继续下；页面 dispose 摘监听、不再 setState）；队列在跑时底部显示进度条（当前集 + done/total + 取消，key `rule-queue-progress` / `rule-queue-cancel`）；切线路清空勾选）、`video_rule_page.dart`（规则管理：列表 / 启停 / 删除 / 长按看 JSON / 剪贴板 / 文件导入 / **O1 起 ⋮「从索引地址更新…」**；顶部一行「内置规则 N 条 · 版本 xxx」，N=0 时给「本版未内置，可填自己的索引」的说明；**v2.89.0（T 批）顶部加 `SegmentedButton`「规则 / 已下载」**（key `video-rule-segment`）：已下载列表显示封面占位 + 作品名 / 集名 / 大小 / 时间，空态「还没有下载」，点条目推 `PlayerPage` 直接播本地 `file://`（`ExternalStream` 带 `format` / 空 headers / 集列表，不发嗅探），行尾删除二次确认后 `remove(id)` 连带删目录；**v2.91.0（V 批）**：每行健康角标（可用 N 条 / 无结果 / 不支持 / 失败 / 未检查）、⋮「检查全部规则」（进度 + 取消）、行菜单「检查这个源 / 编辑 JSON / 查看 JSON」、点一行打开 JSON 编辑框（预填 `toJson()`，校验失败框内给原因，改名按新规则加入并实时提示，原规则保留，启用状态保持）；**X 批**：顶部「检查关键词：「…」（点此修改）」（key `video-rule-health-keyword`，弹框预填当前值，保存写 prefs `video_rules:health_keyword`，之后单条 / 全部检查都带它）、⋮「导出规则」（全部规则 `toJson()` 数组写 `<support>/rule_export/amoTV-rules-<YYYYMMDD-HHmmss>.json` → `ShareService.shareFile`；空列表提示「还没有视频规则可导出」不调分享；规则里无凭据）） |
| 日程 | `schedule_screen.dart`（全屏页，入口在个人 → 设置 → 日程）、`schedule_page.dart`（日程本体） |
| 杂项 | `comment_page.dart`、`article_page.dart`、`dynamic_detail_page.dart`、`image_viewer_page.dart`、`offline_page.dart`、`bili_cache_page.dart`（**v2.80.0**：播放 B 站安卓客户端下载的缓存视频 —— 选一个 SAF 目录 → 递归扫 `entry.json` → 列表按 bvid 归组 → 点开播 `content://` 双轨 + 本地弹幕；**v2.102.0（AH 批）**：打开播放页传 `progressScope: entry.cid > 0 ? '${entry.cid}' : entry.dirName`，同一视频多个分 P（同一个 bvid）的进度彼此隔离（之前共用 `(bvid, 0)`）；空态写清「Android 11 读不到 Android/data」的三条路；**v2.81.0 加删除**：分 P 行 ⋮「删除这一集」、组头 ⋮「删除整个视频」，都有二次确认；**v2.82.0**：⋮ 始终渲染（没有可删目录时菜单里是「重新扫描以启用删除」），旧 `last_scan` 进页面自动重扫一次；**v2.83.0 加多选**：长按进选择模式（不再弹底部菜单），每行左侧复选框、顶部「已选 N 项 / 全选」、底部「取消 / 删除整组 / 删除选中的 N 集」，一次通道调用删一批；进页面与删除前把可删目录播种给原生（见坑 24）；**没有「清空全部」**，误触代价太大）、`update_dialog.dart`、`login_page.dart`（**红线**）、`cmcc_page.dart`（移动掌厅流量抓取） |

### 3.4 `services/` —— 业务服务（按用途分组）

| 分组 | 文件 |
|------|------|
| 白名单写入 | `whitelist_writer.dart`（构造 + 查重 + 写 Gist + 写本地缓存）、`whitelist_write_queue.dart`（**乐观写入**：本地立刻生效、远端排队）、`upowner_writer.dart`、`followings_auto_sync.dart`、`service_locator.dart` |
| 历史 / 统计 | `history_store.dart`、`watch_stats.dart`、`bili_history_api.dart`、`bili_history_reporter.dart`、`remote_watch_stats.dart`、`heat_curve.dart`（弹幕密度曲线） |
| 信箱 | `inbox_service.dart`、`inbox_heat.dart`、`inbox_handled_store.dart`、`inbox_sort_store.dart`、`inbox_card_style_store.dart` |
| 搜索 / 推荐 | `search_history_store.dart`、`recommend_service.dart`（兴趣标签 + 推荐池 + 30 分钟 TTL） |
| 播放辅助 | `stream_status_store.dart`、`video_shot_service.dart`（进度条预览雪碧图）、`last_episode_store.dart`、`danmaku_settings_store.dart`、`float_window_store.dart`、`keep_screen_on.dart`、`pip_service.dart`、`live_danmaku_service.dart`、`realtime_transcriber.dart`、`device_media.dart` |
| 阅读 / 书源 | `book_source_store.dart`（上限 200 个源）、`book_source_health_service.dart`（**v2.73.0 新建**：书源可用性检测 —— `probe` 对一个源**真搜一次**并归类成 `ok` / `noResult` / `blocked` / `networkError` / `unsupportedJs` / `badRule`，`probeAll` 并发 2 + 可取消 + 进度回调，结果存 `reader:source_health`；抓取逻辑**全部复用** `BookSearchService`，本文件只做编排与归类；`classifyGroup` / `summarizeSearchFailures` 是纯函数）、`book_source_index_service.dart`（**v2.84.0**：下载线路按 `book_rule/index_mirror.dart` 的候选序列走 —— 选中镜像优先、**直连兜底**，`mirrorTemplateOverride` 是测试注入点，`IndexUrlOutcome` 加 `usedUrl` / `attempts`）、`book_search_service.dart`、`book_detail_service.dart`、`book_content_service.dart`（`restoreParagraphs` 是正文清洗的**唯一**实现，EPUB 也复用它；v2.73.0 `BookContentResult` 加 `imagePath`，非空 = 图片页）、`bookshelf_store.dart`（书架 / 进度 / 阅读设置，`reader:*` 三个 key 都在这里）、`chapter_cache_store.dart`、`file_import_service.dart`、`book_paginator.dart`（**v2.72.0**：左右翻页的分页纯函数 `paginateText` + `pageText/pageStart/pageEnd`，不碰 Widget 树，可单测）、`chapter_content_loader.dart`（**v2.72.0**：`ChapterContentLoader.load(int)` 抽象 + `NetworkChapterLoader`，阅读页正文来源的唯一入口）、`local_chapter_loader.dart`（**v2.72.0**：`LocalChapterLoader` 读本地文件、`localBookToc` 把 manifest 拼成 `TocChapter`，不发网络；v2.73.0 起 PDF 书走 `pageImagePath` 返回图片页）、`local_book_parser.dart`（**v2.73.0**：`LocalBookParser` 抽象 + `TxtBookParser` / `EpubBookParser` + `LocalBookParsers.dispatcher`，统一产出 `ParsedLocalBook`；EPUB 用**手写极简 XML 扫描**，理由见文件头；加 `PdfBookParser`（实现 `FileBasedLocalBookParser`，只读页数、每页一章 `imagePage: true`）+ `ParsedChapter.imagePage` / `ParsedLocalBook.sourcePath` / `pageWidth` / `pageHeight`；**v2.74.0 加 `MobiBookParser`**：PalmDB → PalmDOC LZ77 → UTF-8/cp1252 → HTML，按 `<mbp:pagebreak>` + `<h1>`–`<h3>` 启发式分章，退化到 `splitTxtChapters`；HUFF/CDIC 与 AZW3/KF8 明确拒绝）、`pdf_renderer_bridge.dart`（**v2.73.0**：`PdfRendererBridge` 抽象 + `NativePdfRenderer` 包 `bili_whitelist/pdf` 通道，错误码→中文只在这里做；测试注入假实现）、`pdf_cache_policy.dart`（**v2.73.0**：纯函数 `planPdfCacheEviction`，300MB / 每本 500 页，按 mtime 最旧先删，`keepPath` 永不被删）、`local_book_store.dart`（**v2.72.0 新建 / v2.73.0 升 schema 2 + 支持 PDF**：本地书落盘 `<support>/reader/local/<id>/manifest.json` + `chapters/N.txt` + 可选封面 + `book.pdf`，含 v1 惰性迁移；`local:<id>` 伪 URL 是全项目识别本地书的唯一键；`pageImagePath(id,index)` 惰性渲染 + 缓存淘汰）、`local_book_import_service.dart`（**v2.72.0 新建 / v2.73.0 按格式分派 + 文件路径分派（PDF）**：选文件 → 读字节（PDF 直接给路径）→ dispatcher 解析 → 落盘 → 上书架的编排，错误文案只在这里） |
| 视频规则源 | `rule_download_service.dart`（**v2.89.0 新增（T 批）**：规则源离线下载 —— mp4/flv 流式落 `video.mp4`、m3u8 并发 4 下分片 + 可选 AES-128 密钥并改写本地 `index.m3u8`；目录 `<support>/rule_cache/<ruleId>/<episodeKey>/`（`.tmp` 先写、成功才 rename）；单集上限 4GB / 分片 5000；索引单 key `rule_downloads:list`（`RuleDownloadEntry{id, ruleId, ruleName, workTitle, episodeName, episodeIndex, kind, filePath, sizeBytes, durationMs, savedAt, episodes}`，上限 500 条、集列表截断 500、读失败回空 / 写失败静默）；`getAll` / `remove(id)`（连带删目录）/ `clear()` / `localStreamOf(entry)`（hls→`file://…/index.m3u8` + `hlsLocal`，progressive→`file://…/video.mp4`，headers 空）；纯函数 `ruleCacheEpisodeKey` / `parseHlsPlaylist` / `rewriteM3u8Local`；**永不抛**，失败 / 取消折成 `RuleDownloadResult`；**X 批新增批量下载队列 `RuleDownloadQueue`**：`instance` 全局单例、`enqueueBatch({rule, episodes, startIndex, endIndex, selectedIndices, workTitle})` 串行逐集「嗅探 → `downloadEpisode`」，已下载按 `ruleDownloadEntryId(ruleId, episodeUrl)` 跳过、单集失败（嗅探失败 / 下载失败）不阻塞后续、`cancel()` 中断当前集并清理 `.tmp` 且剩余集不处理、队列在跑时再入队返回 `busy: true`；嗅探函数注入（`RuleStreamSniffFn`，默认 `liveRuleSniff` 懒建 `VideoRuleService`）；状态用不可变 `RuleDownloadQueueSnapshot`（`isRunning` / `total` / `doneCount` / `succeeded` / `skipped` / `failed` / `currentPosition` / `currentName` / `receivedBytes` / `totalBytes` / `cancelling`）经 `addListener` 广播，另有 `isRunning` / `current` / `doneCount` / `total` / `failed` 裸 getter；**Y 批新增 pending 持久化 / 恢复 / 失败重试**：单 key `rule_download_queue:pending`（`RuleDownloadPending{ruleId, ruleName, workTitle, episodes, remaining, doneCount, failed:[{episodeUrl, name, message}], updatedAt}`）；每集跑完写一次、结束 / 取消删 key；`loadPending(ruleId)` 只读不跑、`resumePending(rule)` 重跑未完成 + 失败的、`retryFailed()` 只重跑上一批失败集、`clearPending()`；纯函数 `parseRuleDownloadPending`）、`video_rule_history_store.dart`（**v2.88.0 新增**：规则源观看历史，单 key `video_history:list`；`VideoRuleHistoryEntry{ruleId, ruleName, workTitle, episodeName, episodeIndex, episodeUrl, episodes: List<RuleEpisodeRef>, positionMs, durationMs, updatedAt}`，`maxEntries = 200` 按 `updatedAt` 倒序裁剪、单条 `episodes` 截断到 `maxEpisodesPerEntry = 500`，读失败 / 坏 JSON 回空、写失败静默、脏条目过滤；写法照 `history_store.dart`）、`video_rule_store.dart`（**N1 新增**：规则整表落 `video_rules:list` 单 key，上限 100 条，读失败回空 / 脏数据逐条过滤，写法照 `book_source_store.dart`）、`video_rule_health_service.dart`（**v2.91.0 新增（V 批）**：规则健康检查 —— `check(rule, {keyword='test'})` 复用 `VideoRuleService.searchAll` 跑单条规则，归类 `ok`（带条数）/ `noResult` / `unsupported`（含原因）/ `error`（网络 / HTTP 含原因），检查前显式翻 `enabled: true`，**永不抛**；`checkAll(rules, {concurrency=2, onProgress, isCancelled})` 并发 2、可取消；结果存 `video_rules:health`（`{ruleId: {status, count, message, at}}`，上限 200，读失败回空，**不存原始 HTML**）；纯函数 `videoRuleHealthFromGroup`；**X 批**：检查关键词可配置 —— `loadKeyword()` / `setKeyword(String)` 读写 prefs `video_rules:health_keyword`（空 / 读失败回落 `test`，setKeyword 空串归一成 `test`），`check` / `checkAll` 的 `keyword` 改为可空（不传读 prefs，显式传优先、空串回落默认；`checkAll` 整批只读一次））、`rule_stream_resolver.dart`（**N1 新增**：通道 `bili_whitelist/rule_stream` 的封装；`resolve` **永不抛**，失败分类成 `timeout` / `cancelled` / `notFound` / `network`；`parseRuleStreamResponse` / `ruleStreamErrorCode` / `guessRuleStreamKind` / `ruleStreamHeaders` 是纯函数）、`video_rule_html.dart`（**N2 新增**：手写 tokenizer + 标签栈的极简 DOM（实体解码 / 隐式闭合 / raw text / 畸形输入不抛）+ CSS 子集（tag / `*` / `#id` / `.class` / 属性 6 种比较符 / 后代与 `>` / 逗号分组）+ XPath 子集（`/` `//` `*` `[N]` `[@a='v']` `last()`、O2 的 `contains(@attr,'v')` / `starts-with(@attr,'v')`、**v2.88.0** 的 `[text()='v']` / `[text()="v"]`、轴 `parent::` / `following-sibling::` / `preceding-sibling::` / `child::`、联合 `A | B` 按文档顺序合并去重）；求值层支持 `@text/@html/@href/@src/@ownText/@textNodes/@all`、`.N` / `!N`、`&&`、`%%`、`@` 链式、`##正则##替换`。**伪类 / `contains(text(),…)` / `following::` / `ancestor::` / `descendant::` / `@*` / 变量表仍静态判不支持**）、`video_rule_service.dart`（**N2 新增**：`searchAll`（Dio 按字节抓 + `decodeTextBytes` 解码、并发默认 4、单源 20s、单源失败隔离、永不抛）/ `loadDetail`（线路 + 集，按 URL 去重保序、空线路丢弃、名字重排「线路 N」）/ `resolveStream`（转调 N1 嗅探器）；纯函数 `applyRuleKeyword` / `resolveRuleUrl` / `dedupeRuleEpisodes` / `dedupeRuleRoads` / `videoRuleSelectorProblem`；**O2 加跨源**：`normalizeEpisodeName`（全角 / 中文数字归一）、`episodeNumberOf`、`matchEpisode`（归一相等 → 集号 → 包含，匹配不到返回 null）、`findAlternativeSources`（按作品名逐源搜索 → 详情 → 找集，并发 2、总预算 8 秒、最多 2 条、永不抛））、`video_rule_index_core.dart`（**O1，零依赖纯 Dart**：索引文档**四种**形态的识别 —— 数组 / `{"rules":[…]}` / `{"index":[…]} 引用列表` / **O2 目录形态**（`[{name,version,…}]` → 同目录 `<name>.json`，KazumiRules 就是这个形态），另认单条规则文件；**O2** 加 `normalizeVideoRuleSourceEntry`（Kazumi 字段名 → 本项目字段名，幂等）；`resolveVideoRuleIndexRef` 与 `applyVideoRuleIndexMirror` 也是纯函数。生成工具与 App 共用这一份，避免「工具下得下来、App 下不下来」）、`video_rule_merge.dart`（**O1，纯函数**：`mergeVideoRuleBundle` —— 按 id 合并、只有 `version` 更高才替换字段、**永远保留本地 `enabled`**、超上限优先留本地；`parseVideoRuleEntries` 逐条解析并计坏条目）、`video_rule_bundle.dart`（**O1 生成物，勿手改**：`kBundledVideoRuleVersion` + `kBundledVideoRules`，由 `app/tools/build_video_rules.dart` 生成；仓库里初始为空数组）、`video_rule_bundle_loader.dart`（**O1**：`seedBundledVideoRulesIfNeeded` —— `video_rules:bundle_version >= 当前版本` 直接 skipped，否则一批 `upsertAll` 合并后写版本号；**永不抛**，坏条目计数；挂在 `playlist_page` 启动路径，**只此一处**）、`video_rule_index_service.dart`（**O1**：`fetchIndex` 拉远程索引并合并 —— Dio 按字节抓 + `decodeTextBytes`、引用文件并发 4 / 单文件 ≤2MB、失败逐条进 `errors`、**永不抛**；结果文案「新增 X / 更新 Y / 跳过 Z / 失败 N（原因）」；成功后写 `video_rules:index_url` / `video_rules:index_last_sync`；**O2 加 `autoUpdateIfDue`**：启动路径静默调用，24 小时节流、没填地址不联网、失败不写时间；节流判定抽成纯函数 `isVideoRuleIndexSyncDue`） |
| 视频规则源（API 模式） | `video_rule_json.dart`（**v2.90.0 新增（U 批）**，纯 Dart）：Kazumi API 规则的 JSONPath 子集 —— `jsonPathProblem` 静态判定 + `evalJsonPath` / `evalJsonPathAll` 求值；支持 `$.a.b`（属性名 `[A-Za-z0-9_$-]`）、`[0]`、`[*]`、`$['k']` / `$["k"]`（含引号转义）；`..` 递归、`[?(...)]` 过滤、`[a:b]` 切片、`.*`、负下标、缺 `$` / 缺 `]` 一律返回可读原因；求值永不抛、解析失败回 null / 空列表 |
| 弹幕源（弹弹play） | `dandan_api.dart`（**v2.97.0 新增（AB 批）**：弹弹play 开放平台客户端 —— `https://api.dandanplay.net`，三个接口 `searchEpisodes`（`/api/v2/search/episodes?anime=&v2=true` → `{animes:[{animeId,animeTitle,typeDescription,episodeCount}]}`）/ `fetchBangumiEpisodes`（`/api/v2/bangumi/{animeId}` → `bangumi.episodes[]`）/ `fetchEpisodeComments`（`/api/v2/comment/{episodeId}?withRelated=true&chConvert=0` → 解析 `{comments:[{p,m}]}`，空列表归 `noComments`）；鉴权头 `X-AppId` / `X-Timestamp` / `X-Signature`，纯函数 `dandanSignature` = `base64(sha256(utf8(appId+timestamp+path+appSecret)))`（path 不含域名与 query，用 `package:crypto`，与 Kazumi `generateDandanSignature` 一致）；凭据用户自填存 secure storage `dandan_app_id` / `dandan_app_secret`（**不内置任何 AppId/AppSecret**，日志不打印凭据与签名头）；**永不抛**，统一 `DandanResult<T>` + `DandanErrorKind`（`notConfigured` 文案「请先在设置里填写弹弹play AppId / AppSecret」/ `auth` 401·403 / `rateLimited` 429 / `network` / `noComments`「这一集没有弹幕」/ `badResponse`）；弹幕按 episodeId 内存缓存；prefs 单 key `dandan:match` 存媒体键→episodeId 映射（`loadDandanMatch` / `saveDandanMatch`，上限 300 丢最旧，读失败回 null）） |
| 弹幕源（B 站按标题匹配） | `bili_danmaku_match.dart`（**v2.99.0 新增（AD 批）**：不需要凭据的第二个弹幕源 —— 复用既有 `BiliApi`（红线文件只调用不改）：`searchMedia(keyword, searchType: media_bangumi / media_ft)` 两边合并按 seasonId 去重（单边失败不阻塞另一边，两边都失败按 `BiliApiException`→`api` / `DioException`→`network` 给可读文案）；`fetchPgcSeason(seasonId:)` → `PgcEpisode.cid` 映射 `BiliDmEpisode{cid, title, index}`（过滤 cid<=0，标题 = `title · longTitle`，空则「第 N 集」）；`fetchDanmaku(cid)` → 弹幕（空列表归 `empty`「这一集没有弹幕」）；**永不抛**，统一 `BiliDmResult<T>` + `BiliDmErrorKind`（`none` / `empty` / `network` / `api`）；prefs 单 key `bili_dm_match` 的 `loadBiliDanmakuMatch` / `saveBiliDanmakuMatch`（`{媒体键: {seasonId, episodeCid, episodeTitle, subjectTitle, bvid?, at}}`，媒体键口径同 `dandan:match`：B 站 `cid:<cid>` / 外部流 `ext:<episodeUrl>`，上限 `kBiliDmMatchMaxEntries = 300` 丢最旧、同键覆盖移到最新、坏数据容错、读失败回 null、写失败静默（`bvid` 可选，仅 `searchVideo` 回退的视频条目写，此时 `seasonId=0` 哨兵，序列化只在非空时输出）；**v2.101.0（AG 批）**：加自动匹配纯函数 `normalizeDanmakuTitle`（全角转半角 / 小写 / 去「第 N 季」「Season N」「全集」「完结」「官方」等装饰与标点，只留中英文数字，空 / 全装饰回空串）、`biliVideoTitleScore`（归一相等 1.0；一方包含另一方且长度比 ≥ `kBiliDmTitleMinLengthRatio = 0.6` 取该比；否则 0，任一为空回 0）、`pickBestBiliVideoForDanmaku`（跳过空 `bvid` / 空标题，低于 `kBiliDmTitleMatchMinScore = 0.6` 不算，同分取 `playCount` 高）；`BiliDanmakuMatchService.autoMatch({workTitle, episodeIndex})`：`searchVideo(workTitle)`（结果为空且归一化短标题不同再搜一次，最多 2 次）→ 挑选（没高置信度命中归 `empty`）→ `fetchVideoMeta(bvid)` 取 cid / pages（多 P 且 `episodeIndex` 合法用 `pages[episodeIndex].cid`、`part` 作 `episodeTitle`，否则主 cid）→ `fetchDanmaku(cid)`（空归 `empty`），永不抛，返回 `BiliAutoMatch{episodeCid, comments, subjectTitle, episodeTitle, bvid, seasonId=0, score}`）、`widgets/bili_danmaku_match_sheet.dart`（**v2.99.0 新增（AD 批）**：B 站按标题匹配弹层 `BiliDanmakuMatchSheet` —— 关键词（默认当前作品标题，可改）→ 条目列表（标题 + 封面 / 类型 / 简介行）→ 分集列表（集号 + 标题）→ 点一集拉弹幕回调 `onMatched(subject, episode, comments)`；加载 / 空 / 错误态用 `AppStateView` / `AppErrorView`（失败可重试），拉弹幕失败保留分集列表行内提示；底部固定说明「弹幕来自 B 站番剧/影视条目（按标题匹配，可能不是同一部）」；关闭不触发回调） |
| Bangumi 评论 | `bgm_api.dart`（**v2.98.0 新增（AC 批）**：Bangumi 匿名只读客户端 —— `https://api.bgm.tv` 搜条目 `/search/subject/<kw>?type=2&responseGroup=small&max_results=10`（`{list:[{id,name,name_cn,images}]}`）、分集 `/v0/episodes?subject_id=<id>&type=0&limit=100&offset=0`（按 `total` 翻页、上限 500 集，`{data:[{id,ep,sort,name,name_cn}],total}`）、`https://next.bgm.tv/p1/episodes/<episodeId>/comments`（JSON 数组，`{id,createdAt,content(BBCode 原文),user:{id,nickname,avatar},replies:[{id,createdAt,content,user}]}`）；Dio 干净实例（不继承 B 站定制头）+ UA `amoTV/1.0 (https://github.com/Tukist/bili-whitelist)` + 15s 超时，响应按字节收走 `decodeTextBytes`；**永不抛**，统一 `BgmResult<T>` + `BgmErrorKind`（`notFound` / `network` / `parse` / `empty`）；评论按 episodeId 内存缓存（空结果不缓存，便于重试）；纯函数 `parseBgmSearch` / `parseBgmEpisodes` / `parseBgmComments`；prefs 单 key `bgm:match` 的 `loadBgmMatch` / `saveBgmMatch`（`{媒体键: {subjectId, episodeId, subjectName, episodeTitle, at}}`，媒体键口径 `cid:<cid>` / `ext:<episodeUrl>`，上限 300 丢最旧，坏数据容错）；**v2.104.0（AJ2 批）**：`BgmSubject` 加可选 `score` / `rank` / `eps` / `airDate`（`parseBgmSearch` 解析 large 字段：`rating.score` / `rank` / `eps` 或 `eps_count` / `air_date`，缺省或 ≤0 为 null / 空串），新增 `searchSubjectsLarge(keyword)`（`?type=2&responseGroup=large&max_results=3`，供 `RuleMetaService` 补封面 / 评分），旧 `searchSubjects`（small）不动） |
| 规则元数据（Bangumi 补封面/评分，AJ2 批） | `rule_meta_service.dart`（**AJ2 批新增**：规则源搜索结果的 Bangumi 条目元数据 —— `RuleSearchMeta{cover, score, rank, eps, airDate, subjectId}`（toJson/fromJson 容错）；纯函数 `normalizeMetaTitle`（复用 `normalizeDanmakuTitle`）、`pickBestBgmSubject`（归一相等优先，其次包含且短/长 ≥ 0.6，否则 null 防错评分）；`lookup(title)` 先读 prefs 缓存（TTL 7 天）→ 调 `BgmApi.searchSubjectsLarge`（`responseGroup=large&max_results=3`）→ 挑最佳 → 写缓存，空标题 / 归一化为空不发请求、失败静默 null、**永不抛**；`enrichTitles(titles, {concurrency:2, isCancelled, onResult})` 归一化去重保序、并发 2、可取消、每条到达即回调；缓存单 key `rule_meta:cache` 上限 500 按 `at` 最旧淘汰；`rule_search_page.dart` 搜索结果最多取 40 个去重标题异步补元数据（token 丢弃旧回调），条目行有 cover 用 `CoverImage`（48×64）、副信息行显示「★ 评分 · 全N话 · YYYY-MM」（只拼存在字段，全无则回退 host） |
| 存储 / 偏好 | `secure_store.dart`（flutter_secure_storage 统一封装）、`ui_prefs_store.dart`、`ui_copy_store.dart`、`theme_store.dart`、`collection_cover_store.dart`、`traffic_snapshot_store.dart`、`cmcc_session_store.dart` |
| 备份 / 恢复 | `data_backup_service.dart`（**v2.84.0 新建**：把「不进 Gist 的本机数据」打成一个 JSON 走系统分享，换机 / 重装后选文件导入。三条硬规矩：**只导出白名单 `kBackupKeys`，再叠一层黑名单 `kBackupBlockedSubstrings`**（token / secret / cookie / sessdata / jct / api_key / phone… 命中即拒，且**只读 SharedPreferences、不碰 secure storage**）；每个 key 存成 `{type, value}`，**不反序列化再序列化**（书源原始 JSON 一字不改）；**解析 → 全量校验 → 再写**，任何一步不过一个 key 都不写。合并逐类（`mergeBookSources` / `mergeShelfBooks` / `mergeReadingProgress` / `mergeHistoryEntries` / `mergeWatchStats` / `mergeLastEpisode` / `mergeSearchKeywords` / `mergeSchedule` 都是纯函数）：**本机已有优先**，源与书架只补缺、进度与记忆取 `updatedAt` 新的、历史取 `watchedAt` 新的、**观看时长逐日取大不相加**、日程只在本地为空时导入、UI 偏好整条保留本地；各上限（200 / 500 / 100 / 1000 / 400 天 / 200 / 20）超出即裁剪并给说明。导出文件落 `<应用支持目录>/backup/`（FileProvider 只映射 `getFilesDir()`，**不能用缓存目录**），保留最近 5 份） |
| 基础设施 | `diag_log.dart`（环形日志落盘 + 导出）、`crash_guard.dart`、`loading_copy.dart`、`update_service.dart` + `update_storage.dart` + `apk_installer.dart`、`share_service.dart`、`xlsx_reader.dart`、`gallery_saver.dart`、`image_pick_service.dart`、`schedule_import.dart`、`traffic_stats_service.dart`、`cmcc_*.dart`（掌厅抓取：AES / 驱动 / 注入脚本 / 解析 / 轮询 / 会话）、`bili_cache_service.dart`（**v2.80.0**：本地缓存视频的通道封装 —— 对应原生 `bili_whitelist/bili_cache`，`pickDir` / `scan` / `readText` / `forget`，**永不抛** + 错误码集中映射；`parseBiliEntry` 是 `entry.json` → `BiliCacheEntry` 的唯一纯函数实现（字段全容错，cid 可从 `c_<cid>` 目录名兜底）；`BiliCacheStore` 管 `bili_cache:*` 两个 key。**v2.81.0 加删除**：`deleteEntry` / `deleteGroup` / `deleteDirs` → `deleteEntries`，`remainingAfterDelete` 是「删完摘哪些条目」的唯一纯函数，`applyDelete` 负责「摘条目 + 刷新 `last_scan`」的收尾；新增错误码 `NO_WRITE_PERMISSION` / `NOT_ALLOWED` / `NOT_SUPPORTED` / `PARTIAL` / `DELETE_FAILED`。**v2.82.0**：`CachedBiliScan` 加 `schema`（`BiliCacheStore.lastScanSchema = 2`）与 `needsUpgrade`，旧数据（无版本号 / 条目缺删除入口）页面自动重扫。**v2.83.0**：`seedAllowedDeleteUris(List<String>)`（过滤 `content://` + 去重 + 上限 `kBiliCacheMaxSeedUris = 2000`，**一次通道调用**，失败回 0 不抛）、`deletableUrisOf(entries)` 纯函数（从条目里凑 `entryDirUri` / `groupDirUri`）、`remainingAfterDeleteDirs(entries, targets, result)` 与 `applyDeleteDirs(...)`（批量版「摘条目 + 刷新 `last_scan`」，成功的目录由「目标 − 硬失败」推出，`PARTIAL` 算已删）） |

### 3.4.1 内置视频规则包（O1）

规则清单**不手改**，由工具从索引地址生成成 Dart 常量（与 `utils/gbk_table.dart`
同一做法：`pubspec.yaml` 是红线，所以不能用 `assets/`）：

```bash
dart run app/tools/build_video_rules.dart                    # 生成空清单（清空内置）
dart run app/tools/build_video_rules.dart --index <索引地址>  # 从索引生成（也吃本地路径 / file:）
dart run app/tools/build_video_rules.dart --index <url> --limit 50 --out <路径>
```

- 四种索引形态（含 O2 的 Kazumi 目录形态）与 Kazumi 字段名映射由
  `services/video_rule_index_core.dart` 识别 / 翻译，**生成工具与 App 共用
  同一份**；索引拉不到 / 坏 JSON / 一条可用都没有 → **非零退出，且已有输出文件
  一个字节都不动**（先写 `.tmp` 再改名）。
- 合并语义只有一处（`services/video_rule_merge.dart`）：内置包灌入与「从索引地址
  更新」完全一致 —— 同 id 只有 `version` 更高才替换字段，`enabled` 永远保留本地。
- 工具里有一份**最小字段清洗 + id 算法**（工具不能 import Flutter 侧代码）；
  **改 `models/video_rule.dart` 的字段 / 默认值 / id 算法 / `|text` 归一时必须同步
  工具**，文件头写了要同步的四处。
- 仓库里的清单**初始为空数组**，所以 `video_rule_page` 顶部显示「本版未内置规则…」；
  `test/video_rule_bundle_loader_test.dart` 有一条断言钉住「清单为空」。

### 3.4.2 规则仓库自动同步与跨源切换（O2）

**内置默认仓库（O2，与 Kazumi 同一个仓库）**：

- 常量 `kDefaultVideoRuleIndexUrl`（`services/video_rule_index_service.dart`）
  = `https://raw.githubusercontent.com/Predidit/KazumiRules/main/index.json`。
  依据是 Kazumi 自己的实现：`lib/request/config/api_endpoints.dart` 的
  `pluginShop = 'https://raw.githubusercontent.com/Predidit/KazumiRules/main/'`，
  `lib/request/config/rules_repository_config.dart` 的 `catalogUri` 把仓库根
  `resolve('index.json')`、`ruleUri` 拼 `<name>.json`（分支是 `main`）。
- 首次启动：`seedDefaultIndexUrlIfNeeded()` 在 `video_rules:index_url` 为空且
  `video_rules:index_seeded_v2` 未设时写入默认值；**写完就置 seeded_v2**（同时
  补写老的 `index_seeded`），所以用户**清空地址后不会被填回**（清空是有效
  选择）。老版本只置了 `index_seeded`：升级后若地址为空会**重填一次**默认值
  （网络失败 / 手动清空的老用户），之后再清空就不回填了。启动序列
  `playlist_page._startupVideoRules()`：内置包灌入 → 播种地址 → 自动同步，
  **必须串行**（第一次启动要同步的地址正是刚播种的）。
- 索引是**目录形态**：`[{"name":"AGE","version":"1.6",…}, …]` —— 只有名字和
  版本，正文在 `<索引目录>/<name>.json`。`video_rule_index_core.dart` 的
  `_looksLikeKazumiCatalog` 认这一形态（判据是「整份数组每条都只有名字与
  元信息」），`_catalogRefs` 拼 `<name>.json`；**只要有一条像规则，就仍按规则
  数组处理**（避免「一堆忘了写 baseUrl 的坏规则」被误当目录）。
- 规则文件是 **Kazumi 字段名**，由 `normalizeVideoRuleSourceEntry` 翻成本项目
  字段名（**纯函数、幂等**，生成工具与 App 共用这一份）：`baseURL`→`baseUrl`、
  `searchURL`→`search.url`、`searchList`/`searchName`/`searchResult`→
  `search.list`/`name`/`href`、`chapterRoads`/`chapterResult`→
  `chapters.roads`/`episodes`、`userAgent`/`referer`→`headers.*`、
  `usePost: true`→`search.method = POST`。两处直译：`searchResult` 结尾没有
  取值后缀时补 `@href`（Kazumi 取的是节点 `href` 属性）；`…/text()` 这种
  **末尾**文本节点写法去掉（本项目取文字本来就是默认行为）。
- 规则页：对话框 URL 预填「已存值 → 否则默认仓库」，用默认值时多一行
  「默认仓库（与 Kazumi 同一个规则仓库）」小字；页面顶部一行
  `内置 N 条 / 仓库 M 条 · 上次同步：…`（`videoRuleInventoryText`，仓库数 =
  本机总数 − 内置数）。

**自动同步**（`services/video_rule_index_service.dart`）：

- `autoUpdateIfDue()`：读 `video_rules:index_url` → **空则直接返回**（不联网、
  不提示）；读 `video_rules:index_last_sync.at`，`isVideoRuleIndexSyncDue`
  判距上次 **< 24 小时**则返回；过期才走 `fetchIndex`，合并语义与手动更新
  完全一致（`video_rule_merge.dart`：只有 `version` 更高才替换字段，
  **永远保留本地 `enabled`**）。成功才写 `index_last_sync`，失败只
  `debugPrint` 一行，**永不抛**。
- 触发点只有一处：`playlist_page` 启动的 **8 秒延迟块**（与
  `seedBundledVideoRulesIfNeeded` 同一个 `Timer`，`unawaited`），避开信箱 /
  关注自动同步抢启动网络；`dispose` 取消。
- 规则页：索引对话框显示「上次同步：YYYY-MM-DD HH:mm / 未同步」
  （`videoRuleLastSyncText`），页面顶部补一句「填一次索引地址后，启动时会
  自动检查更新（每天最多一次）」。

**镜像回退与失败可见（v2.87.0，R 批）**：

- **镜像回退**（只用于规则索引与规则文件下载；规则本身请求的站点不受影响）：
  - 纯函数 `isVideoRuleMirrorableUrl(url)`：**只有** `github.com` /
    `githubusercontent.com` 及其子域才套镜像，普通域名只有直连；
  - 纯函数 `videoRuleIndexCandidates(url, selected:, last:)`：顺序 =
    **用户选的镜像**（`video_rules:index_mirror`，空 = 跳过）→ **上次成功的
    镜像**（`video_rules:index_last_mirror`，下次优先）→ **公共镜像**
    （`kPublicVideoRuleMirrorPrefixes`：gh-proxy.com / ghfast.top / ghproxy.net，
    `<url>` 模板写法照 `book_rule/index_mirror.dart`）→ **直连兜底**（永远最后）；
    单个索引最多 `kMaxVideoRuleIndexAttempts = 3` 个候选（镜像最多 2 个 +
    直连），每个候选 20s 超时（`kVideoRuleIndexTimeout`）；
  - `fetchIndex` 逐个候选尝试：拉不到 / 不是合法 JSON / 索引报错就换下一个；
    全部失败才返回 `fatalError = '直连与镜像均失败：<最后原因>'`（只有单个
    直连候选时保留原原因，不带前缀）；
  - 身份证：`fetchIndex(url:, mirrorPrefix:)` 显式传非空 `mirrorPrefix` 是
    强制的旧行为（覆盖候选与域限制，测试 / 调用方用）；自动路径（空串）才走
    上面的候选顺序与域判定；
  - 成功后把用的前缀记到 `video_rules:index_last_mirror`（直连成功删 key）；
    引用列表的规则文件沿用成功镜像前缀：只对 GitHub 域套，镜像失败回落直连
    再试一次；
  - 失败原因写 `video_rules:index_last_error`（单 key JSON `{at, message}`），
    成功后删 key；`loadLastError()` 读回给页面。
- **一键同步**（`video_rule_page.dart`）：AppBar 加显眼的「同步规则」按钮
  （`Icons.sync`，key `video-rule-sync`）：`index_url` 为空先调
  `seedDefaultIndexUrlIfNeeded()` 填默认仓库；同步中按钮转圈 + 禁用 + 顶部
  「正在同步…」；成功 SnackBar「规则已同步：新增 X / 更新 Y / 跳过 Z」；
  失败 SnackBar「同步失败：<原因>」+「重试」action；页面顶部常驻
  「上次同步失败：<原因>（点此重试）」（key `video-rule-last-error`，点击
  重试），失败不再静默。
- **搜索页空态**（`rule_search_page.dart`）：一条规则都没有时主按钮是
  「同步规则」（点击同上），下方保留「去管理视频源」；`RuleSearchPage` 可注入
  `indexService`。

**跨源切换**（`services/video_rule_service.dart` + `player_page.dart`）：

| 层 | 规则 |
|---|---|
| 集名归一 | `normalizeEpisodeName`：全角→半角、中文数字→阿拉伯数字（十/百/千）、去空白/括号/标点/`高清·蓝光·HD` 等装饰、小写；保留「第…集」前缀 |
| 找集 | `matchEpisode`：① 归一后**完全相等** → ② **集号相等**（`episodeNumberOf`；集名无号码时用 1 起的 `index`）→ ③ **双向包含**；都失败返回 **null**（宁可不切） |
| 找源 | `findAlternativeSources`：用作品名逐源 `searchAll` → 取第一条 → `loadDetail` → 线路内 `matchEpisode`；**并发 2、总预算 8 秒、最多 2 条**、单源失败跳过并 debugPrint、永不抛 |
| 播放恢复 | `_recoverExternal`：**① 重嗅当前集 1 次 → ② 跨源（最多 2 个命中源，每个再试嗅探）→ ③ 终局错误**；总预算 **20 秒**（嗅探超时按剩余预算压缩）；`_extRecoverStage` 记步数，重嗅成功但播放再报错时下一次继续跨源，`onPrepared` 清零 |
| 切源 | `_applySourceMatch`：先取当前 `positionMs`，用新规则嗅探命中集，**带位置起播**；`_extOverride` 换掉页面内的 `ExternalStream`（源名 / 线路 / 集列表一起换），SnackBar「已自动切换到 X」；源面板新增「换源…」（名字 + 集数，点了就切） |

**规则源 XPath 子集（v2.88.0，S 批）**：

| 写法 | 状态 | 说明 |
|---|---|---|
| `//a[text()='1']` / `text()="1"` | **支持** | 谓词比较节点自身文字（`ownText`，空白折叠后去首尾） |
| `parent::` / `following-sibling::` / `preceding-sibling::` / `child::` | **支持** | `child::` 等价 `/`；`parent::` 返回父元素；兄弟轴按文档顺序收集；未知轴返回空 |
| `A \| B` | **支持** | 各支分别求值后按 **HTML 文档顺序**合并去重（不是表达式书写顺序） |
| `contains(@attr,'v')` / `starts-with(@attr,'v')` | **支持**（O2） | 只看属性值 |
| `contains(text(),'x')` | **不支持（静态报错）** | `videoRuleSelectorProblem` 返回「XPath 的 contains(text(),…) 暂不支持」 |
| `following::` / `ancestor::` / `descendant::` / `@*` | **不支持（静态报错）** | 返回「XPath 的 `<轴>::` 轴暂不支持」/「XPath 的 @* 暂不支持」 |

- `[N]` / `[last()]` 仍按父节点分组；`text()` 只在谓词等值写法里支持，其它 `text()` 用法判不支持。
- 对应实现：`video_rule_html.dart` 的 `selectXPath` / `_evalXPathSteps` / `_parseXPath` / `_applyXPathPredicate`；静态判定在 `video_rule_service.dart` 的 `_selectorProblem`。

**规则源观看历史（v2.88.0，S 批）**：

- 存储：`services/video_rule_history_store.dart`，单 key `video_history:list`（**不进 Gist**）。
- 录制：`player_page.dart` 的外部流分支复用既有进度保存钩子（10s tick / 暂停 / 退出 / 切集 / 跨源切换），写入 `positionMs`、`durationMs`、当前线路集列表与集下标；不另起定时器。
- 展示与续播：`history_page.dart` 顶部 `SegmentedButton`「B 站历史 / 视频源」（key `history-segment`）；视频源段按 `updatedAt` 倒序列出规则名 / 作品名 / 集名 / 进度条 / 时间；点击时按 `ruleId` 从 `VideoRuleStore` 取回规则 → 重新嗅探该集 → 打开 `PlayerPage`（`ExternalStream` 带 `episodes` / `episodeIndex` / `positionMs`）续播；单条删除 / 清空与 B 站历史一致（确认弹窗）；切到视频源段不触发 B 站同步，视频源段下拉只重读本地历史。

### 3.4.3 规则源离线下载（T 批，v2.89.0）

- **服务**：`services/rule_download_service.dart`
  - `downloadEpisode({rule, stream, title, episodeName, episodeUrl?, episodeIndex?, episodes?, durationMs?, onProgress?, isCancelled?})`
    → `RuleDownloadResult`（`.ok` / `.cancelled` / `.error`，**永不抛**）。
  - **progressive（mp4/flv）**：Dio `ResponseType.stream` 流式写 `video.mp4.part`
    → rename `video.mp4`；带规则 UA / Referer（`userAgent`/`referer` 归一成
    `User-Agent`/`Referer`）。
  - **hls（m3u8）**：拉播放列表（支持相对 / 绝对 URI 与 master → 第一条子列表）→
    并发 `kRuleDownloadConcurrency = 4` 下分片到 `seg_00000.ts…`（每片先 `.part`
    再 rename）；`#EXT-X-KEY METHOD=AES-128,URI=…` 的密钥一起下成 `key.bin` 并把
    URI 改成本地名；`SAMPLE-AES` / 其他 DRM / 多密钥 / `EXT-X-MAP` →
    **明确返回不支持**；`#EXT-X-BYTERANGE` → 明确拒绝（改写函数也会丢弃该行）；
    最后 `rewriteM3u8Local` 写 `index.m3u8`（只含相对文件名）。
  - **目录**：`<应用支持目录>/rule_cache/<ruleId>/<episodeKey>/`，`episodeKey =
    ruleCacheEpisodeKey(episodeUrl)`（FNV-1a 双段 16 位十六进制，不把 URL 当
    文件名）。先写 `<episodeKey>.tmp/`，**成功才 rename 到正式目录**；失败 / 取消
    删除临时目录（不毁旧下载）。
  - **上限**：单集 `kRuleDownloadMaxBytes = 4GB`（Content-Length 超限或流式累计
    超限都拒）、分片数 `kRuleDownloadMaxSegments = 5000`。
  - **索引**：shared_preferences 单 key `rule_downloads:list`，模型
    `RuleDownloadEntry{id, ruleId, ruleName, workTitle, episodeName,
    episodeIndex, kind, filePath, sizeBytes, durationMs, savedAt, episodes}`；
    上限 `maxEntries = 500`，单条 `episodes` 截断 500；`getAll()` 读失败 / 坏 JSON
    回空、脏条目过滤；`remove(id)` 同时删整个集目录；`clear()` 删 key +
    `rule_cache/` 目录；`localStreamOf(entry)` → hls `file://…/index.m3u8`
    （kind `hlsLocal`）/ progressive `file://…/video.mp4`（kind `progressive`），
    headers 空。
  - `id = <ruleId>#<episodeKey>`（`ruleDownloadEntryId`）。
- **批量下载队列（X 批）**：`RuleDownloadQueue`（`instance` 全局单例）
  `enqueueBatch({rule, episodes, startIndex, endIndex, selectedIndices, workTitle})`
  **串行**逐集「嗅探（注入的 `RuleStreamSniffFn`）→ `downloadEpisode`」，已下载按
  `ruleDownloadEntryId(ruleId, episodeUrl)` 跳过、单集失败不阻塞后续；`cancel()`
  中断当前集（下载服务清理 `.tmp`）且剩余集连嗅探都不做；队列在跑时再入队返回
  `busy: true`；每步变化推 `RuleDownloadQueueSnapshot`（`currentPosition` /
  `currentName` / `doneCount` / `total` / `receivedBytes` / `totalBytes` /
  `cancelling`）给 `addListener` 的监听者（详情页 dispose 时摘掉）。
- **队列持久化 + 失败重试（Y 批）**：单 key `rule_download_queue:pending`；
  - 开跑 / 每集跑完（成功 / 跳过 / 失败）写一次（**不在字节回调里写**）；
    队列正常结束（含失败）或取消后删 key，只有 App 被杀才留下；
  - `loadPending(ruleId)` 只读不跑（坏数据 / 不匹配 → null）；`resumePending(rule)`
    重跑「未跑到的 + 失败的」集；`retryFailed()` 只重跑上一批失败的下标；
    `clearPending()` 删 key；
  - `rule_detail_page.dart`：进页面若 pending 匹配，顶部 banner
    `rule-pending-banner`「上次下载中断：还剩 N 集（失败 M 集）」+「继续下载」
    (`rule-pending-resume`) /「忽略」(`rule-pending-dismiss`)，**不自动恢复**；
    队列从运行 → 结束且 `failed > 0` 时 SnackBar「重试失败的 M 集」→ `retryFailed()`。
- **下载整部（Z 批）**：`rule_detail_page.dart` 右上角「下载整部」（key
  `rule-download-all`，队列在跑时禁用）→ 确认弹窗「下载当前线路的全部 N 集
  （已下载的 M 集会跳过）？」（M 由 `RuleDownloadQueue.downloadedIndices(rule,
  episodes)` 只读索引统计，M=0 不带括号）→ 确认后
  `enqueueBatch(startIndex: 0, endIndex: episodes.length)` 下当前线路全部集（复用
  串行 / 跳过已下载 / 失败不阻塞 / 可取消）；全部已下载只提示「当前线路的集都已下载」
  不弹确认不入队；确认时先退出选择模式。
- **嗅探多候选 + `play.prefer` 选流（Y 批）**：
  - 原生 `sniff(url, headers, timeoutMs, collectMs?)` 首次命中后继续等
    `collectMs`（默认 800ms，clamp 0–3000；**计入总 timeout，不叠加**）收集其它
    命中，回 `{candidates: [{url, kind}], url, kind, contentType?}`（旧字段保留，
    取第一个候选）；重复 URL 不重置窗口；总 timeout 到点已有候选则回候选而非
    `TIMEOUT`；候选上限 `kMaxSniffCandidates = 12`；
  - Dart `rule_stream_resolver.dart`：`resolve` 把 `rule.play.prefer` 传给原生；
    `parseRuleStreamCandidates` 兼容旧格式（无 `candidates`）并**按 url 去重**；
    `selectRuleStreamCandidate` 按 prefer 选（`hls` → `kind=='hls'`、`mp4` /
    `progressive` → `kind=='progressive'`、`hlsLocal` 精确匹配），prefer 为空 /
    都不匹配取第一条。
- **播放页**：`player_page.dart` 外部流「源 · 线路」面板加「下载本集 / 已下载」
  （key `player-ext-download`）；下载中底部 SnackBar 显示进度 + 「取消」，完成
  「已下载：<集名>」，失败给原因；**必须用当前实际在播的流**（`_extPlayUrl` /
  `_extPlayFormat` / `_extPlayHeaders`，切集 / 重嗅 / 跨源后更新 —— 不用
  `ExternalStream.url`，它在切集后仍是首集地址）。
- **已下载列表**：`video_rule_page.dart` 顶部 `SegmentedButton`「规则 / 已下载」
  （key `video-rule-segment`）；空态「还没有下载」；条目显示封面占位 + 作品名 /
  集名 / 大小 / 时间；点击构造本地 `ExternalStream` 推 `PlayerPage`（`format` =
  `hls` / `progressive`、headers 空、集列表来自 entry），**不发嗅探**；删除二次
  确认后 `remove(id)` 连目录一起删。

### 3.4.4 规则源 API 模式（U 批，v2.90.0）

Kazumi 规则仓库 13 条里有 **6 条** `searchMode: api`（`cyfz` / `dalvdm` /
`giriGiriLove` / `mgnacg` / `moonci` / `zakoway`），以前因为没有 `searchURL`
被当成「不支持」。本批按 Kazumi 源码（`lib/plugins/api_rule_config.dart`、
`lib/services/plugin/api_rule_strategy.dart`、`lib/plugins/plugins.dart`）
接上 API 模式：

- **模型**（`models/video_rule.dart`）：`searchMode` / `chapterMode`（`xpath` 默认 |
  `api`）、`searchApiConfig` / `chapterApiConfig`（Map 或 JSON 字符串，内部字段
  不改写，只做深拷贝；`toJson` / `parseVideoRule` / `normalizeVideoRule` /
  `rebuildVideoRule` 全覆盖）。索引层 `normalizeVideoRuleSourceEntry` 显式透传
  这四个字段（大小写归一 + 深拷贝），同步后不丢。
- **JSONPath 子集**（`services/video_rule_json.dart`）：只做 Kazumi 用到的
  `$.a.b` / `[0]` / `[*]` / `$['k']`；`..` / 过滤 / 切片 / `.*` / 负下标静态返回
  可读原因（不静默 null）。
- **API 搜索**（`video_rule_service.dart`）：`searchApiConfig.request` 支持
  GET/POST、`headers`、`query`、`bodyType: json|form`、`body`（模板变量
  `@keyword`，整值 `@name` 保留数字类型）；响应解 JSON → `listPath` 取数组 →
  `namePath` / `sourcePath` 取字段 → `sourceTemplate` 做普通 `@source` 替换
  （`Uri.encodeComponent`，空则用原始 source）→ 按 `baseUrl` 归一。`RuleSearchItem`
  新增 `source`（原始 source）并传给 `RuleDetailPage` / `loadDetail(source:)`；
  跨源匹配同样传。
- **API 章节**：`nested`（`roadsPath` / `roadNamePath` / `episodesPath` /
  `episodeNamePath` / `episodeUrlPath`、`variables`、`episodePage` 的 url 模板 +
  query，变量含 `source` / `episodeUrl` / `roadIndex` / `roadNumber` /
  `episodeIndex` / `episodeNumber`）与 `delimited`（`roadNamesPath` /
  `roadEpisodesPath`、`roadSeparator` 默认 `$$$`、`episodeSeparator` 默认 `#`、
  `fieldSeparator` 默认 `$`）。线路名仍按现有 UI 口径重排成「线路 N」，集按 URL
  去重保序。既有 xpath 搜索/章节路径零行为变化。
- **失败归类**：配置缺失 / 不支持的 JSONPath / 缺模板变量 / 模板没引用 `@source`
  → `unsupported`，文案统一带「规则用了本版不支持的写法：<原因>」（详情页
  `ruleLikelyBroken = true`）；坏 JSON / 网络 / 超时 → 普通失败；`listPath` 为空 →
  `noResult`；有节点但全取不到 name/source → 失败并指名字段。
- **UI**：搜索页沿用现有分组状态（API 源显示正常/无结果/不支持/失败与原因）；
  规则管理页列表副标题对 API 源追加「搜索 API / 章节 API」标记（xpath 源文案不变）。
- **实测（2026-12-15，模拟器 `bili_test`，`adb install -r` x86_64 debug）**：
  启动自动同步（本地 HTTP 镜像 13 条真实 KazumiRules）→ `新增 13 / 更新 0 / 跳过 0 / 失败 0`，
  prefs 里 6 条 API 源配置完整。关键词「进击的巨人」逐个源结果：

  | 源 | 状态 | 说明 |
  |---|---|---|
  | cyfz | 正常 21 条 | `searchApiConfig` GET + `chapterApiConfig` delimited；详情「线路 1 · 25 集」，点第 1 集嗅探超时（SnackBar「这一集取不到可播放的流：嗅探超时…」） |
  | dalvdm | 正常 18 条 | 搜索 API + 章节 xpath |
  | mgnacg | 正常 12 条 | 搜索 API + 章节 xpath |
  | moonci | 正常 12 条 | 搜索 API（`sourceTemplate`）；详情走 xpath 页未解析出剧集（站点页面问题，非 API 引擎） |
  | zakoway | 正常 20 条 | 搜索 POST JSON（`bodyType: json`）+ 章节 nested |
  | giriGiriLove | 失败（连不上站点：域名解析或网络不可用） | 模拟器 DNS 能解析到 `207.174.28.3`，但连接失败；宿主机 curl 同接口（进击的巨人）能拿到 10 条，属于模拟器网络环境 |

  关键词「三国演义」时 5 条 API 源均返回空列表（接口 `total: 0` → 无结果），
  不是解析错误。

### 3.4.5 规则源健康检查与规则编辑（V 批，v2.91.0）

- **服务**：`services/video_rule_health_service.dart`
  - `check(rule, {keyword = 'test'})`：对单条规则跑一次 `VideoRuleService.searchAll`
    （检查前把 `enabled` 显式翻成 true，停用源也能测；结果只存状态 / 条数 / 原因 /
    时间，**不存原始 HTML**），归类 `ok`（`count` = 命中条数）/ `noResult` /
    `unsupported`（含原因）/ `error`（网络 / HTTP 状态，含原因），**永不抛**。
  - `checkAll(rules, {concurrency = 2, keyword, onProgress, isCancelled})`：并发 2、
    可取消、带 `(done, total)` 进度；取消后没轮到的规则不检查也不写盘，返回已完成项
    （按入参顺序）。
  - 存储单 key `video_rules:health`：`{ruleId: {status, count, message, at}}`
    （`at` 为毫秒时间戳），上限 `kVideoRuleHealthMaxEntries = 200`（按 `at` 裁最旧），
    读失败 / 坏 JSON / 脏条目一律当空表；写盘串行且失败静默。
  - 纯函数 `videoRuleHealthFromGroup` 把 `RuleSearchGroup` 翻译成健康状态，单测直接可钉。
- **管理页**（`video_rule_page.dart`）：每行副标题下方健康角标（绿「可用 N 条」/
  灰「无结果」/ 黄「不支持」/ 红「失败」/ 灰「未检查」，检查中显示「检查中…」）；
  AppBar ⋮「检查全部规则」（顶部进度「正在检查规则 done/total…」+「取消」，完成
  SnackBar 汇总）；行菜单（`video-rule-row-menu-<ruleId>`）「检查这个源 / 编辑 JSON /
  查看 JSON」（长按仍是查看 JSON 弹窗）。
- **规则编辑**：点一行（或行菜单「编辑 JSON」）打开 `_RuleEditDialog`，预填
  `toJson()` 的格式化 JSON；「保存」→ `jsonDecode` → `parseVideoRule` →
  `isUsableVideoRule`，不合法在弹窗里写原因（不关窗、不落库）；「取消」原样退出。
  **名称（id）变更按新规则加入**（原规则保留），输入时实时提示；预填里带 `enabled`，
  没改它保存后启用状态保持。保存后按 id `upsertAll` 回 store。
- **检查关键词（X 批）**：`loadKeyword()` / `setKeyword(String)` 读写 prefs
  `video_rules:health_keyword`（默认 / 空串 / 读失败 = `test`）；`check` /
  `checkAll` 的 `keyword` 可空（不传读 prefs；显式传优先；空串回落默认）。
  管理页顶部一行「检查关键词：「…」（点此修改）」（key `video-rule-health-keyword`）
  打开 `_HealthKeywordDialog`，保存后单条 / 全部检查都把当前关键词显式传给服务。
- **导出规则（X 批）**：管理页 ⋮「导出规则」把全部规则 `toJson()` 数组写到
  `<应用支持目录>/rule_export/amoTV-rules-YYYYMMDD-HHmmss.json`
  （`writeVideoRuleExportFile`，纯函数 `videoRuleExportJson` /
  `videoRuleExportFileName`），再走 `ShareService.shareFile`（`application/json`）；
  空列表提示「还没有视频规则可导出」不调分享。规则里没有凭据（只有 URL / 选择器 /
  headers 的 UA、Referer）。
- **搜索页**（`rule_search_page.dart`）：分组标题右侧显示 `上次：<健康标签>`（只读
  prefs，没检查过不显示）；0 结果时区分「没搜到」与「不支持 / 失败」——标题为
  「没有找到「关键词」（部分源不可用）」（全部源都是失败时仍为「所有视频源都失败了」），
  副标题里坏源（不支持 / 失败）原因排前面并带状态标签。
- **播放页**：源面板「换源…」入口与自动切换提示沿用 O2（`_applySourceMatch` 保留
  `positionMs`、SnackBar「已自动切换到 <源名>」、源面板源名随 `_extOverride` 更新）；
  无候选文案统一为「没找到其它可用的源」。

### 3.5 `services/book_rule/` —— 书源规则引擎

| 文件 | 职责 |
|------|------|
| `selector.dart` | 选择器语法解析：`css:` / `xpath:` / `class.xxx` / **`text.xxx`（v2.78.0 起真支持）** / `@text` / `@html` / `@href` / `@src` / `@ownText` / `@textNodes` / `@all` / `@attr:` / **`@属性名`**（`@content`）/ `regex:` / `##正则##替换`（含 `###` = 只替换第一个）/ `\|\|` 回退链 / **`&&` 并列** / **`%%` 交叉合并（v2.78.0）** / **`@` 链式** / **`.N` 选索引** / **`!N` 排除索引** / `children`。JS 规则单独 `kind: js`（`<js>` / `@js:` / `{{…}}` / `@get:`），脚本正文、前置选择器与被拦 API 挂在 `jsInfo` 上 |
| `js_rule.dart` | **I3a 新增 / I3b 收紧**，静态 JS 内核（纯函数，不碰 WebView）：`classifyJsRule` 认三种写法并列出白名单外的 API、`kSupportedJavaApis`（base64 / md5 / timeFormat / htmlFormat / strToBytes / bytesToStr / log，**不含** ajax / put / get / getString）、`buildJsRunnerScript` / **`buildJsRunnerFactory`（跑一行的函数工厂）** / **`jsRuleRuntimePrelude`** / **`jsBindings`（四个服务共用的绑定拼装）**、`parseJsRunOutput`。**v2.78.0 新增三类拦路判定**：`result.select()/attr()/parentNode()` 这类 DOM 桥、`book.xxx`/`source.xxx`/`chapter.xxx` 里**没绑定**的属性（避免拼出 `xundefined` 这种静默错值）、`cookie.`/`cache.`/`eval(`；`{{…}}` 内层是**嵌套选择器规则**（`{{@@id.intro@text}}`）时 `templateIsRule`；`while(true)`/`for(;;)` 这类**可见死循环** `hasDeadLoop`（执行会把整个 WebView 卡死，只能静态拦）。`blockReason` 给审计工具分档 |
| `js_builder.dart` | 选择器 → 待求值 JS 表达式（纯函数，可单测）。v2.77.0 起 `queryAll` 自己走链式 + 索引（`applyIndex`），`firstValue` 处理 `&&` 并列；**v2.78.0**：`textFilter`（按 ownText 筛）、`%%` 按行交错（`pickNodes`）、`buildQueryFieldsMixedJs`（选择器 + **逐行**静态 JS 一次求值）、`buildExtractHtmlWithJsJs`（正文规则本身是 JS 时的「删节点 → 取值 → 跑脚本」）。**书源 JS 的 `result` 初值不转绝对**（语料里 `'https://x'+result` 的 result 是页面里的相对 href） |
| `legado_compat.dart` | legado 字段名映射 + `jsUsageOf(source, {stage})`（**v2.76.0 建，v2.78.0 分阶段**：`SourceStage.search/detail/toc/content` 各管自己那一段，JS 目录地址不再挡住搜索）；`JsUsage{executedJs, unexecutedJs, runnableJs, executedFields, blockedApis}`（`runnableJs` = 执行字段的 JS **全部**静态可跑，**v2.79.0 起地址模板里可求值的 `{{…}}` 也算可跑**）+ `kNetworkJsApis` / `jsNeedsAjax` / **`sourceCapabilityOf`（书源管理页三态角标：可搜索 / 静态 JS / 需 JS）** + `normalizeUrl`。**v2.77.0 起 `legadoSelector` 是 `parseSelector` 的薄别名** |
| `request_options.dart` | **v2.79.0（I4）新增，纯 Dart**：`parseRequestSpec` 把 legado 的「地址 + `,{…}` 请求选项」拆开（`method` / `body` / `headers` / `charset` / `webView` / `type`；坏 JSON **退回整串当地址 + warning**，不报错）；`applyUrlTemplate` / `applyUrlPlaceholders` 处理两种 `{{…}}`（白名单变量同步替换、`{{key}}` URL 编码；JS 表达式交给注入的 `UrlJsEvaluator` 在空白页求值，结果**原样拼接**）；`inspectUrlTemplate` / `urlTemplateJsProblem` 是静态判定（`document`/`window`、ajax、变量表、DOM 桥、JSONPath 一律判不可跑）；`resolveRequestField` 是四个服务共用的「字段 → 可发请求」出口；`inferContentType` 判 POST 的 content-type |
| `index_mirror.dart` | **v2.84.0 新增，纯函数不碰 IO**：书源索引（`.json`）的下载线路。`IndexMirror{id,label,template}` + `kIndexMirrors`（直连 + gh-proxy.com / ghfast.top / ghproxy.net）、`applyMirror(url, template)`（`<url>` 占位符原地替换；无占位符当前缀拼并自动补斜杠；**不做 URL 编码**）、`isIndexDocumentUrl`（**只认 http(s) + `.json`**）、`mirrorCandidates(url, selected)`（选中优先 + **直连永远兜底** + 去重 + `kMaxIndexFetchAttempts=3`）、`indexMirrorLabel`。**边界**：只被 `book_source_index_service.dart` 调用，书源站自身的请求走 `rule_engine.dart`，两条路不相通 —— 非索引文档 `mirrorCandidates` 只回原地址 |
| `rule_engine.dart` | 引擎接口 + WebView 实现；**I3a 加 `evalJsRule`**（复用当前页面、`base` 前置选择器取值当 `result` 初值、`checkJsRuleAllowed` 纯函数安全门、3 秒超时 + 超时重载空白页终止脚本、执行期禁止导航）；**I3b**：`queryFieldMap` 支持**选择器 + 逐行 JS 混在一次求值**（`bindings` 为新增可选参数）、`extractHtml` 支持 JS 正文规则、`_loadPage`/`_runJsRaw` 拆开；**载页不再死等 `onPageFinished`**（v2.78.0：轮询 `document.readyState` + `amotv-load` 标记，见「已知坑 20」）。**v2.79.0（I4）**：`fetchHtml` 加 `method` / `body`（POST 真发；content-type 显式 > JSON > 表单串；GET 路径一行没改）、新增 `evalUrlTemplateJs`（**空白页**上求值地址模板的 JS）；`FakeRuleEngine` 记录 `fetchedRequests`（方法 / body / 头）。**v2.75.0 起 `fetchHtml` 的字节解码交给 `utils/text_decoding.dart`**，结果带出 `lastDecodeEncoding` / `lastDecodeWarning`。**controller 懒建**（`fetchHtml` 不需要 WebView），单测能注入假 Dio 直接验 GBK 字节；`loadHtmlString` 求值仍走同一个串行队列 |
| `engine_holder.dart` | 全 App 唯一引擎单例（一个实例一个 WebView 页面），求值必须串行 |
| `example_sources.dart` | **内置书源清单**（常量名仍是 `kExampleBookSources`）：维基文库（中文经典）+ 标准电子书（英文经典）。每条的搜索 / 详情 / 目录 / 正文选择器都是**先 curl 真页、再写规则**（证据写在文件头注释里）；改动前必须重新抓页面 |

### 3.6 `widgets/` —— 通用组件

| 文件 | 职责 |
|------|------|
| `app_state_view.dart` | `AppStateView`（空/加载/错误三态）、`AppErrorView`、`AppLoadingHero`。**宿主有 `RefreshIndicator` 时 `scrollable: true`** |
| `cover_image.dart` | 封面图（**必须带防盗链 Referer + 浏览器 UA**），加载/失败占位 |
| `expandable_text.dart` | 按**行数**折叠的长文本（简介、评论、标题共用） |
| `video_tile.dart` | 视频列表项（封面 + 标题 + 时长 + UP + 发布时间 + 播放量 + 角标） |
| `app_block.dart`、`app_snack.dart`、`add_success_button.dart` | 块化容器、提示条、加入成功按钮 |
| `staggered_entrance.dart`、`dot_halftone.dart`、`dot_illustration.dart`、`smoke_silhouette.dart` | 装饰动效（测试环境由 `MotionControl` 自动关掉） |
| `collection_dialogs.dart`、`manage_panel.dart`、`collection_*` | 合集选择 / 管理面板 / 移动与排序 |
| `inbox_card_stack.dart`、`inbox_swipe_card.dart`、`inbox_card_styles.dart` | 信箱卡片堆与滑动手势 |
| `player` 相关 | `danmaku_overlay.dart`（**P 批**：`playbackSpeed` 倍速联动 + `timeOffsetSec` 时间偏移，游标与发射统一 `pos − offset` 口径；同文合并开启时用合并后的列表，热度曲线仍用原始缓存；**W 批**：`_spawn` / `_ensureLayout` 读 `fontSize` / `travelSec` / `borderWidth` / `lineHeightRatio`，字号与行高变化走 `_needRelayout` 清屏重算；**v2.104.0（AI 批）**：新增 `danmakuFontWeightOf(int)`；`_spawn` 用设置的 `fontWeight` / `colorEnabled`（false 统一白 `0xFFFFFFFF`）/ `staySec`，倍速联动按 `staySec / _speedScale`；`didUpdateWidget` 字重进重算布局判据，设置变化走既有清屏重载；`DanmakuLanes(staySec:)` / `_lanes?.staySec` 更新）、`danmaku_settings_sheet.dart`（**P 批**：同文合并开关（默认关）/ 跟随倍速开关（默认开）/ 时间校准滑杆 ±180s / 屏蔽词 `/正则/` 提示；**W 批**：顶部 `SegmentedButton` 切「外观 / 播放」两分区，外观含显示区域 / 透明度 / 字号（按源档位·固定字号）/ 描边粗细 / 滚动穿越时长 / 弹幕行高，播放含屏蔽类型 / 屏蔽词 / 合并 / 跟随倍速 / 时间校准 / 热度曲线；**v2.97.0**：加「弹幕来源」三项开关（key `danmaku-source-bili` / `danmaku-source-gamer` / `danmaku-source-other`）与可选「从弹弹play匹配弹幕…」入口 `onMatchDandan`，为 null 时不渲染；**v2.101.0（AG 批）**：播放分区加「自动匹配弹幕（规则源）」开关（key `danmaku-auto-match`，副标题「用作品标题在 B 站搜同名视频取弹幕；配不准时不会应用，可手动匹配」，`autoMatchDanmaku` 默认开）；**v2.104.0（AI 批）**：「外观」分区新增字重滑杆（key `danmaku-font-weight`，极细~黑体 + w 数字）、彩色弹幕开关（key `danmaku-color-enabled`）、顶/底停留时长滑杆（key `danmaku-stay-sec`），预览文字颜色 / 字重同步）、`dandan_match_sheet.dart`（**v2.97.0 新增**：手动匹配弹弹play 弹幕弹层 —— 搜索框（默认当前作品名）→ 番剧列表 → 点番剧看分集 → 点某一集拉弹幕，错误红字展示 API 可读文案，成功后回调宿主）、`floating_player_window.dart`、`stream_status_view.dart`、`heat_curve_bar.dart`、`swipe_action_box.dart` |
| Bangumi 评论 | `bangumi_comments_view.dart`（**v2.98.0 新增（AC 批）**：播放页全屏抽屉「Bangumi 评论」来源 —— `BangumiCommentsView`（读 `bgm:match` 映射直接拉评论；无映射空态 + 「匹配 Bangumi 条目」按钮；有映射顶部「来自 Bangumi · 条目 · 集名」+ 刷新 + 「换一集 / 重选」；评论卡片 = 头像 / 昵称 / 相对时间 + BBCode 正文 + 回复前 2 条折叠；加载 / 空 / 错误用 `AppStateView` / `AppErrorView`，刷新失败保留旧数据 + 顶部 banner，**只读**）、`BbcodeText` + 纯函数 `parseBbcode`（`[b]`/`[i]`/`[s]`/`[url=…]` 链接可点、`[img]` 点击看大图复用 `ImageViewerPage`、普通换行、未知标签与 `(bgmNN)` 原样保留；非 http(s) 链接降级为文本）、`BgmMatchSheet`（搜番剧 → 选条目 → 选分集，返回 `BgmMatch`）） |
| 其他 | `history_tile.dart`、`upowner_tile.dart`、`upowner_badge.dart`、`season_tile.dart`、`stale_sync_banner.dart`、`traffic_panel.dart`、`charging_badge.dart`、`comment_list.dart`（评论区列表：**P 批**楼中楼预览默认显示 2 条，多于 2 条给「展开其余 N 条回复 / 收起回复」；**Q 批**已有数据时刷新失败保留旧列表 + 顶部可重试 banner「刷新失败，已保留当前内容」；**AA 批**加 `enableSortSwipeGesture`：外层横滑分页接管时可只保留「热门 | 最新」词条、关掉整片横滑切排序）、`cover_hero.dart` |

### 3.7 `theme/` —— 设计 token 与配色

| 文件 | 职责 |
|------|------|
| `app_tokens.dart` | 间距 / 圆角 / 字号 / 动效节奏。**页面不写间距与圆角字面量** |
| `app_palette.dart` | `AppPalette` + `context.palette` 扩展。**页面不写颜色字面量** |
| `ink_recipes.dart` | 双墨配色配方表（用户可选的几套墨色） |
| `app_theme.dart` | `ThemeData` 组装与页面转场 |
| `app_motion.dart` | 内容入场动效参数（与 `app_tokens` 的交互反馈节奏分开） |
| `motion_control.dart` | 装饰性动画全局开关；**`flutter test` 下自动 false**，否则 `pumpAndSettle` 会挂死 |
| `route_names.dart` | `kPlayerRouteName = 'player'` 等；**值不可改**（`RouteObserver` 靠字符串对齐） |
| `theme_rebuild.dart` | 切换明暗后把已挂载元素全标脏（底材是模块级 getter，不是 InheritedWidget） |

### 3.8 `sync/`、`cache/`、`utils/`

- `sync/whitelist_source.dart`：`GistSource` → `LanSource` → `LocalFileSource` → `CacheSource` 回退链
- `sync/whitelist_freshness.dart`：数据新鲜度门禁（v2.43.0）
- `cache/download_manager.dart`：离线缓存下载 / 索引 / 占用统计；`cache/playback_progress.dart`：按 `(bvid,page)` 存播放位置
- `utils/`：`bili_html.dart`、`import_parser.dart`（BV 号解析）、`book_source_import.dart`、`log_redact.dart`（日志脱敏）、`share_text.dart`、`relative_time.dart`、`sentence_splitter.dart`、`comment_links.dart`、`clipboard_link.dart`
- `utils/` 里的**纯函数**（v2.72.0，本地书导入）：
  - `text_decoding.dart`：`decodeBytes` / `decodeTextBytes` / `looksLikeGbk` / `looksLikeUtf8` /
    `isGbkCharset` / `replacementRatio`。**本地书导入与网络书源抓取共用同一套**
    （v2.75.0 起网络链路也走它，不再各写一份）。判定顺序 BOM → UTF-16（提示 /
    嗅探）→ **严格 UTF-8** → UTF-8 只坏 ≤1% 字节 → GBK → 兜底（UTF-8 宽松 vs
    GBK 取坏字符少的那个；提示是 gbk 时优先给 GBK）。
    严格 UTF-8 排在「声明 gbk」之前是关键：中文站大量声明 gbk 实际吐 UTF-8。
    GBK 解码用 `Uint16List` + `String.fromCharCodes`，5MB 文本不到 1 秒。
  - `gbk_table.dart`：**生成物，勿手改**（`app/tools/gen_gbk_table.py` 生成，
    `python tools/gen_gbk_table.py --check` 可校验是否最新）。24066 = 126×191 项，
    索引 `(lead-0x81)*191 + (trail-0x40)`，未映射位置是 U+FFFD。
  - `txt_chapter_splitter.dart`：`splitTxtChapters` / `isChapterTitleLine`。
    逐行认「第X章/回/节/卷/集」「楔子/序章/…/番外」「Chapter N」「CHAPTER 罗马数字」
    （行首允许空白，行 ≤ 40 字）；一个标题都没有时按 3000 字分块（「第 N 节」）；
    返回的偏移**连续覆盖全文、没有空段**，超过 5000 章就合并相邻章。
  - `mobi_reader.dart`（**v2.74.0 新建**，纯 Dart、不依赖 Flutter）：MOBI/AZW 的
    字节级工具 —— `PdbFile.parse`（PalmDB 头 + 记录表，任何越界都抛可读异常）、
    `parseMobiHeader`（PalmDOC 头 + MOBI 头：压缩/正文长度/记录数/编码/版本）、
    `palmdocDecompress`（LZ77，截断 / 回溯距离 0 或越界 / 解出超长都抛异常）、
    `trimTrailingEntries`（记录尾部附加数据，反向变长整数）、
    `exthValue`（作者 100 / 书名 503，坏了返回 null 而不是让整本失败）、
    `decodeCp1252`（0x80–0x9F 单独一张 32 项表，**不能拿 latin1 顶替**）。

### 3.9 原生（Android）

`app/android/app/src/main/kotlin/com/biliwhitelist/bili_whitelist_app/`

`MainActivity.kt` **手动注册**本项目自带的原生插件（依赖包仍由 `GeneratedPluginRegistrant` 注册），加播放插件：

| 文件 | 职责 |
|------|------|
| `MainActivity.kt` | `configureFlutterEngine` 里逐个注册下面的插件；PIP 的 `onPictureInPictureModeChanged` 必须在这里接 |
| `BiliDashPlayerPlugin.kt` / `DashExoPlayer.kt` / `MediaController.kt` / `DashMediaNotification.kt` | DASH 双流（video/audio 各一条 m4s）播放、倍速/字幕轨、音量与亮度、媒体通知卡片。**v2.80.0**：`DashExoPlayer.isLocalUri` 认 `content:`（SAF 的 URI）→ 走 `DefaultDataSource`（内部自动分派到 `ContentDataSource`），播放链路一行没改。**N1**：`setDataSource` 新增 `format`（`dash`/`hls`/`progressive`/`auto`，非法值当 `auto`；`hls` 走 **VOD `HlsMediaSource` 且保留 seek**，只有 `isLive` / `liveMode` 才关 seek）与**按次** `headers`（只收 `String:String`、过滤空键，`userAgent`/`referer` 归一成标准头名；本次调用新建数据源工厂，下一次不带就回到默认的 B 站 Referer，**不污染共享工厂**）。纯函数 `parseStreamFormat` / `parseStreamHeaders` / `normalizeStreamHeaders` / `mergeRequestProperties` 有 Kotlin 单测 |
| `RuleStreamSnifferPlugin.kt` | **N1 新增**：第三方视频规则源的**无头 WebView 嗅探**（通道 `bili_whitelist/rule_stream`）。`sniff(url, headers, timeoutMs)` 用**不在视图树里**的 `WebView` 打开播放页：`shouldInterceptRequest`（IO 线程）命中 `.m3u8` / `.mp4` / `.m4v` / `.flv` 即回 `{url, kind, contentType?}`，DOM 兜底每 500ms 查 `<video currentSrc\|src>` / `<source src>`（排除 `blob:` / `data:`）；**单实例串行**（新请求先取消旧请求，旧的回 `CANCELLED`）、超时默认 15s / clamp 1–60s、取消立即 `about:blank` + `stopLoading` + `destroy`、空闲 60s 销毁且下一次复用同一个 WebView。没有新增任何权限（只要 INTERNET）。判定纯函数 `sniffKindFor` / `extractVideoUrlFromJsResult` / `unquoteJsString` / `findHeader` 有 Kotlin 单测。**Y 批**：`sniff` 加 `collectMs`（默认 800ms）先收集候选再回 `{candidates, url, kind}`（旧字段兼容），纯函数 `addSniffCandidate` / `sniffCollectWindowMs` / `buildSniffPayload` 有单测 |
| `ApkInstaller.kt` | 应用内更新：触发系统 APK 安装 |
| `GalleryController.kt` / `ImagePickPlugin.kt` / `FilePickerPlugin.kt` / `ScheduleImportPlugin.kt` | 系统相册保存、相册选图、SAF 选文件（`pickTextFile` 读成 UTF-8 字符串回传，8MB，v2.70 书源导入；`pickBookFile` **流式拷到 `<filesDir>/reader/incoming/` 只回路径**，100MB，v2.72 本地书导入，v2.73.0 的 MIME 加 `application/pdf`，v2.74.0 再加 `application/x-mobipocket-ebook` 与 `application/vnd.amazon.ebook`（MIME→扩展名兜底认 `mobi` / `azw3`），requestCode 9050/9051）、SAF 选 Excel |
| `PdfRenderPlugin.kt` | **v2.73.0**：系统 `PdfRenderer` 把 PDF 一页渲染成 PNG 落盘（`<filesDir>/reader/pdfcache/<书id>/<页号>@<宽>.png`），通道 `bili_whitelist/pdf`；`openPdf` / `renderCover` / `renderPage` / `clearCache` / `cacheFiles` / `deleteCacheFiles`。**单线程串行**（PdfRenderer 不能并发）+ `openPage/close` 成对；位图不回传只回路径 |
| `BiliCachePlugin.kt` | **v2.80.0**：本地缓存视频的目录扫描，通道 `bili_whitelist/bili_cache`。`pickDir`（`ACTION_OPEN_DOCUMENT_TREE` + `takePersistableUriPermission`，requestCode **9052**）/ `scan`（`buildChildDocumentsUriUsingTree` + `contentResolver.query` 递归，深度 ≤3、跳过隐藏目录，凡含 `entry.json` 的目录算一条；多清晰度目录取目录名数字最大的那份；单次 ≤500 条 / ≤4000 个目录并回 `truncated`）/ `readText`（弹幕 XML，≤8MB）/ `forget`。**只回 `content://` URI、不拷大文件**；扫描在单线程 executor 上跑（上千次 query 不能卡主线程）。错误码 `PERMISSION_DENIED` / `BAD_URI` / `FILE_TOO_LARGE` / `READ_FAILED` / `SCAN_FAILED` / `BUSY` / `NO_PICKER`。**v2.81.0**：`pickDir` 同时要 `FLAG_GRANT_WRITE_URI_PERMISSION` 并持久化 `READ\|WRITE`（旧版本只授读的目录降级成只读持久化）；`scan` 每条多回 `entryDirUri`（`c_<cid>` 目录）与 `groupDirUri`（avid 目录，条目就长在授权根上时不给），并把这两个目录记进 `allowedDeleteUris`（扫描白名单）；`deleteEntries(dirUris)` 递归删（先子项后目录、深度 ≤4、单目录 ≤3000 个文档，超限回 `PARTIAL`），返回 `{deleted, failed:[{uri,code,message}], freedBytes, partial}`；白名单为空时（App 重启后页面用 `last_scan` 缓存）先重扫补建，再核一遍才删。**v2.83.0**：新增 `seedAllowedDeleteUris(dirUris)` —— Dart 侧进页面 / 删除前把 `last_scan` 里的目录**一次性播种**进 `allowedDeleteUris`（只收 `content://` + `DocumentContract` 树内 URI、只服务**同一棵树**（换树先清空）、去重、上限 2000），正常路径不再触发补扫；`deleteDirectories` 先 `pruneNestedTargets`（去重 + 去掉被上层目标覆盖的子目录），整组删成功后连带把子孙 URI 从白名单摘掉；每层**只 query 一次**（`DELETE_PROJECTION` 一次拿 DOCUMENT_ID + MIME_TYPE + SIZE），`SIZE` 只在文件上累加；logcat 标签 `bili_cache` 留 `白名单播种 N 条` / `触发补扫` / `删除完成`（含失败码）三行便于验证 |
| `TrafficStatsPlugin.kt` | `NetworkStatsManager` 移动数据统计 + 使用情况访问引导 |
| `KeepScreenOnPlugin.kt` | `FLAG_KEEP_SCREEN_ON`（不用 WakeLock） |
| `SharePlugin.kt` | 系统分享面板（文本 + 文件） |
| `PipPlugin.kt` | 系统画中画 + 进出小窗事件回推 |
| `DiagInfoPlugin.kt` | 机型 / Android 版本（导出日志的 `meta.txt`） |
| `NativeCrashRecorder.kt` | JVM 未捕获异常落盘，下次启动合入 diag 日志 |

---

## 4. 红线 / 不变量

违反这几条会直接坏功能，不是风格问题。

1. **`api/bilibili_api.dart` 的请求头、图片头、弹幕 WS、`login_page.dart` 不改**。
   可以新增方法，但不要动既有头的组合（B 站防盗链与风控实测过：非浏览器 UA / 缺 Referer
   一律 403 或 -412）。
2. **这几个文件由发布脚本 / 既有流程维护，手改会打架**：
   `CHANGELOG.md`、`app/pubspec.yaml` 的 `version:`（构建号由 `release_all.sh` 自增）、
   `app/tools/` 下的发布脚本、`amotv.user.js`、`whitelist.py`。
   要改代码逻辑请先确认不是发布脚本生成的段落。
3. **不随意新增 Dart 依赖**。当前策略：优先用已有的 `webview_flutter` / `dio` /
   `shared_preferences` / `path_provider` / `flutter_secure_storage` / `video_player`。
   新增依赖要说明体积、维护状态、能否用现有能力替代。
4. **页面颜色一律 `context.palette`，间距 / 圆角 / 动效用 `app_tokens.dart`**。
   页面里不写 `Colors.xxx` / `Color(0x...)` 字面量（没有 lint 强制，靠 review 与本约束）。
5. **空 / 加载 / 错误态用 `AppStateView` / `AppErrorView`**；外层有 `RefreshIndicator`
   时必须 `scrollable: true`，否则下拉手势收不到。
6. **Android 15 edge-to-edge**：底部 / 顶部容器要「背景铺满 + 内容按
   `MediaQuery.viewPadding` 内缩」，不能只包 `SafeArea`（会把背景一起缩短，系统栏位置
   露出硬边）。用 `viewPadding` 不用 `padding`（键盘弹出时 `padding` 归零）。
7. **既有测试断言不许删或放宽**。只有明确的设计契约变更才能改，并在提交信息里写清原因。

---

## 5. 本地存储 key 一览

`shared_preferences`（非敏感）。key 都是从代码里 grep 出来的原样字符串。

| key | 内容 | 上限 / 裁剪 |
|-----|------|-------------|
| `history_store:entries` | 观看历史整表（一条 JSON） | `maxEntries = 1000`，按 watchedAt 倒序裁最早 |
| `history_store:last_sync_at` | 上次与 B 站历史同步时间 | — |
| `video_history:list` | 规则源观看历史整表（一条 JSON；`ruleId` / `ruleName` / `workTitle` / `episodeName` / `episodeIndex` / `episodeUrl` / `episodes` / `positionMs` / `durationMs` / `updatedAt`，**不进 Gist**） | v2.88.0；`maxEntries = 200` 按 updatedAt 倒序裁最早，单条 `episodes` 截断到 `maxEpisodesPerEntry = 500`，`ruleId` / `episodeUrl` 为空的脏条目跳过 |
| `rule_downloads:list` | 规则源离线下载索引整表（一条 JSON；`RuleDownloadEntry`：`id` = `ruleId#episodeKey`、`ruleId` / `ruleName` / `workTitle` / `episodeName` / `episodeIndex` / `kind`（`hls`/`progressive`）/ `filePath` / `sizeBytes` / `durationMs` / `savedAt` / `episodes`，**不进 Gist**） | v2.89.0（T 批）；`RuleDownloadService.maxEntries = 500` 按 savedAt 倒序裁最早，单条 `episodes` 截断 500；读失败 / 坏 JSON 回空、写失败静默、缺 `id`/`ruleId`/`filePath` 的脏条目过滤；`remove(id)` 连带删整个集目录 |
| `rule_download_queue:pending` | 规则源批量下载队列中断快照（单 key JSON：`ruleId` / `ruleName` / `workTitle` / `episodes`（`{name,url}`）/ `remaining`（未跑到集的下标）/ `doneCount` / `failed`（`[{episodeUrl, name, message}]`）/ `updatedAt`，**不进 Gist**） | Y 批；每集完成 / 失败写一次（不在字节回调里写），队列正常结束 / 取消删 key；详情页进页面只读挂 banner「上次下载中断：还剩 N 集（失败 M 集）」不自动恢复；坏数据 / `ruleId` 不匹配 → 忽略 |
| `watch_stats:days` | 每日观看秒数 | `maxDays = 400` 天；单次 tick 上限 5000ms |
| `playback_progress:<bvid>_<page>` | 该分 P 的播放位置（毫秒）；本地缓存视频带 `#<cid>` 作用域：`playback_progress:<bvid>#<cid>_0` | 每个 (bvid,page) 独立 key；作用域来自 `PlayerPage.progressScope`（v2.102.0） |
| `last_episode:map` | 「上次看到第几 P」整表 | `maxEntries = 200`，按 `updatedAt` 裁最久未看 |
| `search_history:keywords` | 搜索关键词列表 | `maxEntries = 20` |
| `recommend:tag_cache` | bvid → 标签缓存（含 `__order` 写入顺序） | `kMaxTagCacheEntries = 800`，最久未写入淘汰 |
| `recommend:last_fetch_at` | 上次算推荐的时间 | 只做诊断 / 跨进程节流；内存 TTL 30 分钟单独判定 |
| `inbox:upowner:<mid>:unseen` | 每个 UP 主的未读视频 | 每 UP 只留最新 5 条（`inbox_service` 内部） |
| `inbox:meta:total_unseen` / `last_check_at` / `checked_mids` / `rotate_cursor` / `known_mids` | 信箱扫描元数据 | — |
| `inbox:handled_bvids` | 已滑过的 bvid | `maxEntries = 500` |
| `reader:sources` | 书源列表（单 key 整份 JSON，**不进 Gist**） | 上限 200 个源 |
| `video_rules:list` | 第三方视频规则源整表（单 key 整份 JSON，**不进 Gist**；N1；每条都带 `version` 字段，O1） | `VideoRuleStore.maxRules = 100`，超出**拒绝整次写入**；缺 name / baseUrl 的脏条目逐条过滤 |
| `video_rules:bundle_version` | 上次灌入的内置包版本（`int`，`yyyyMMddHHmm`） | O1；`>=` 当前 `kBundledVideoRuleVersion` 时启动路径直接跳过（幂等）；只在**写盘成功**后才落 |
| `video_rules:index_url` | 规则索引地址（对话框预填） | O1；**O2**：首次启动由 `seedDefaultIndexUrlIfNeeded` 填入内置默认值（`kDefaultVideoRuleIndexUrl` = KazumiRules 的 `index.json`）；更新成功后由 `VideoRuleIndexService` 写 |
| `video_rules:index_seeded` | 默认地址**已经播种过**（`bool`） | O2；只在 `seedDefaultIndexUrlIfNeeded` 里写。用户清空地址后不会因为缺这个 key 又被填回默认值（v2.87.0 起判定改用 `seeded_v2`，这个仍一并写） |
| `video_rules:index_seeded_v2` | 默认地址播种的**第二版**标记（`bool`） | v2.87.0；`seedDefaultIndexUrlIfNeeded` 仅在 `index_url` 为空且本 key 未设时写一次默认地址（老用户升级重填一次），之后清空不回填 |
| `video_rules:index_mirror` | 用户选的规则索引下载镜像（前缀模板；空 / 缺省 = 直连） | v2.87.0；**只对 GitHub 域生效**（`isVideoRuleMirrorableUrl`） |
| `video_rules:index_last_mirror` | 上次成功下载规则索引用的镜像前缀 | v2.87.0；下次候选顺序优先试它；直连成功时删 key |
| `video_rules:index_last_error` | 上次规则索引同步失败原因：`{at: ISO, message: "…"}`（**不进 Gist**） | v2.87.0；失败写、成功删；规则页顶部「上次同步失败：…」读它 |
| `video_rules:index_last_sync` | 上次索引同步：`{at: ISO, summary: "新增 X / 更新 Y / 跳过 Z / 失败 N"}`（**不进 Gist**） | O1；只在索引更新成功时写。**O2**：启动自动同步按它做 **24 小时节流**；失败不写（下次启动重试） |
| `video_rules:health` | 视频规则源健康检查结果：`{ruleId: {status, count, message, at}}`（**不进 Gist**；V 批 v2.91.0） | `kVideoRuleHealthMaxEntries = 200`，按 `at` 裁最旧；读失败 / 坏 JSON / 脏条目回空；**不存原始 HTML** |
| `video_rules:health_keyword` | 健康检查用的搜索关键词（X 批；空 / 缺省 / 读失败 = 默认 `test`） | `VideoRuleHealthService.loadKeyword` / `setKeyword`；`setKeyword` 空串归一成 `test` 后写回 |
| `reader:source_health` | 书源可用性检测结果：`{源名小写: {status, at, count, message, keyword}}`（**不进 Gist**） | `kSourceHealthMaxEntries = 200`，按 `at` 裁最旧 |
| `reader:index_urls` | 索引下载地址（每行一个 .json） | — |
| `reader:index_mirror` | 索引下载线路（镜像模板字符串；空串 / 缺省 = 直连） | v2.84.0；空串时**删 key 不落盘**（`BookSourceStore.saveIndexMirror`）；在备份白名单里，合并按「本地已有保留本地」 |
| `reader:books` | 书架 | `maxBooks = 500` |
| `reader:progress` | 阅读进度（`chapterIndex` / `chapterName` / `chapterUrl` / `scrollOffset`（滚动模式）/ `pageIndex`（分页模式，v2.72.0）/ `updatedAt`） | `maxProgress = 100` |
| `reader:settings` | 阅读设置：`fontSize`（12–32，默认 18）/ `lineHeight`（1.2–2.6，默认 1.8）/ `theme`（`auto`/`paper`/`dark`，默认 `auto`）/ `pageMode`（`scroll` 默认 / `paged`，v2.72.0；非法值与缺失一律回落 `scroll`） | — |
| `schedule:data_v1` | 日程整表 | — |
| `ui:theme_id` / `ui:theme_mode` | 配色配方 id / 明暗模式 | 只存 id，色值在 `ink_recipes.dart` |
| `ui:inbox_card_style_id` / `ui:inbox_sort_mode` | 信箱卡片样式 / 排序偏好 | 只存 id |
| `ui:show_tips` / `ui:write_actions` / `ui:history_write` / `ui:stream_compat` / `ui:keep_screen_on` | 各类开关 | — |
| `ui:fav_folder_id` / `ui:preferred_quality` | 默认收藏夹、默认清晰度 | — |
| `ui:clipboard_open_enabled` / `ui:clipboard_open_last_url` | 冷启动读剪贴板开关 / 上次处理的链接 | — |
| `ui_copy:overrides` | 用户改过的空态/错误态文案 | 只存被改过的条目 |
| `stream:last_source` / `last_quality` / `last_cookie` / `last_at` | 最近一次取流的实测事实 | — |
| `player:float_window` | 应用内小窗状态 | — |
| `danmaku:settings` | 弹幕显示设置（含 P 批 `dedup` / `followSpeed` / `timeOffsetSec`；v2.97.0 三个来源开关 `sourceBili` / `sourceGamer` / `sourceOther`，缺字段 / 脏值回默认开；v2.101.0 `autoMatchDanmaku` 默认开；v2.104.0（AI 批）`fontWeight`（默认 600）/ `colorEnabled`（默认 true）/ `staySec`（默认 3.5）；老数据缺字段回默认） | — |
| `dandan:match` | 弹弹play 手动匹配映射：`{媒体键: episodeId}`（B 站 `cid:<cid>` / 外部流 `ext:<episodeUrl>`；**不进 Gist**） | v2.97.0（AB 批）；`kDandanMatchMaxEntries = 300` 超限按写入顺序丢最旧，读失败 / 坏 JSON 回 null；再次进入同一集且 B 站无弹幕 / 外部流时自动按映射拉弹弹play 弹幕 |
| `bgm:match` | Bangumi 手动匹配映射：`{媒体键: {subjectId, episodeId, subjectName, episodeTitle, at}}`（媒体键同 `dandan:match` 口径：B 站 `cid:<cid>` / 外部流 `ext:<episodeUrl>`；`at` 毫秒时间戳；**不进 Gist**） | v2.98.0（AC 批）；`kBgmMatchMaxEntries = 300` 超限按写入顺序丢最旧（同键覆盖移到最新），读失败 / 坏 JSON / 坏条目回 null 或自动过滤；`loadBgmMatch` / `saveBgmMatch` 永不抛；再次进入同一媒体键直接按映射拉 Bangumi 评论 |
| `bili_dm_match` | B 站按标题匹配弹幕映射：`{媒体键: {seasonId, episodeCid, episodeTitle, subjectTitle, bvid?, at}}`（媒体键同 `dandan:match` 口径：B 站 `cid:<cid>` / 外部流 `ext:<episodeUrl>`；`bvid` 可选，仅 `searchVideo` 回退的视频条目写（此时 `seasonId=0` 哨兵），非空才序列化；`at` 毫秒时间戳；**不进 Gist**） | v2.99.0（AD 批）；`kBiliDmMatchMaxEntries = 300` 超限按写入顺序丢最旧（同键覆盖移到最新），读失败 / 坏 JSON / 坏条目回 null 或自动过滤；`loadBiliDanmakuMatch` / `saveBiliDanmakuMatch` 永不抛；再次进入同一集且 B 站无弹幕 / 外部流时自动按映射 `fetchDanmaku(episodeCid)`；B 站已有弹幕不覆盖；v2.101.0（AG 批）：规则源外部流自动匹配成功后也写此 key（`ext:<episodeUrl>`、`seasonId=0`、带 `bvid`），下次进同一集按映射直接命中、不重复搜 |
| `rule_meta:cache` | 规则搜索结果的 Bangumi 元数据缓存：`{归一化标题: {cover, score, rank, eps, airDate, subjectId, at}}`（**不进 Gist**；AJ2 批） | `kRuleMetaMaxEntries = 500` 按 `at` 最旧淘汰；TTL 7 天（`kRuleMetaTtlMs`）；读失败 / 坏 JSON / 非对象回空、脏条目（缺 `subjectId` / `at` 非法等）逐条过滤；写盘串行、失败静默；`RuleMetaService.lookup` / `enrichTitles` 永不抛 |
| `traffic:carrier_snapshots` | 运营商流量快照（算差值） | `maxSnapshots = 8`，只留最近几条 |
| `pc_watch_stats:state` | PC 端观看时长估算 | — |
| `collection_covers` | 合集路径 → 本机封面文件名映射 | — |
| `cmcc:session` | 掌厅抓取的非敏感状态（登录态 / 尾号 / 读数） | 手机号全号不进这里 |
| `update:last_check_at` | 上次检查更新（24h 节流） | — |
| `backup:last_export_at` | 上次导出备份的时间（ISO 串；个人页「上次导出：…」那行） | v2.84.0；**刻意不在备份白名单里**（导进另一台机器只会显示错的"上次导出"） |
| `bili_cache:tree_uri` | 本地缓存视频选的 SAF 目录树 URI（`takePersistableUriPermission` 拿到的那份） | 单 key 字符串 |
| `bili_cache:last_scan` | 上次扫描结果：`{treeUri, dirName, truncated, entries:[…]}`；每条 entry 里还有 `entryDirUri` / `groupDirUri`（v2.81.0，删除入口；老数据没有这两个字段 → 页面隐藏删除入口） | 条目 ≤ 500（`kBiliCacheMaxEntries`）；与 `bili_cache:tree_uri` 不一致时整份忽略；**删除成功后要重写这份**（`BiliCacheService.applyDelete`），否则切页回来删掉的又出现 |

`flutter_secure_storage`（敏感，**别往 prefs 搬**）：
`bili_sessdata` / `bili_jct` / `bili_refresh_token`（登录态）、`github_token` / `gist_id`、
`translate_api_key`、`cmcc_phone`、**`dandan_app_id` / `dandan_app_secret`（v2.97.0 弹弹play 弹幕源凭据，用户自填，不内置、不进备份白名单）**。

本地文件 / 其他：离线缓存走 `path_provider`（`DownloadManager`），诊断日志 `logs/diag-YYYYMMDD.log`
（512KB × 4 轮转，目录上限 5MB），章节正文缓存、合集自定义封面等也在应用支持目录。
**规则源离线下载（v2.89.0）**：`<应用支持目录>/rule_cache/<ruleId>/<episodeKey>/`
（hls = `index.m3u8` + `seg_00000.ts…` + 可选 `key.bin`；progressive = `video.mp4`），
`episodeKey = ruleCacheEpisodeKey(episodeUrl)`；下载时先写同级 `<episodeKey>.tmp/`，
成功才 rename。索引 `rule_downloads:list` 里的 `filePath` 存绝对路径，所以换机 /
重装后旧条目引用的文件不存在（`localStreamOf` 仍返回 `file://`，播放失败时页面
给错误态；用户可删掉重下）。

### 书源（网络书）：内置清单与可用性检测（v2.73.0）

**内置书源**（`services/book_rule/example_sources.dart` 的 `kExampleBookSources`，
书源管理页右上角「添加内置书源」一键导入；**同名源不覆盖**，只补缺的那几条）：

| 源 | 站点 | 搜索 | 目录 | 正文 |
|---|---|---|---|---|
| 维基文库（中文经典） | `zh.wikisource.org` | `/w/index.php?search={{key}}&ns0=1&fulltext=1`；`ul.mw-search-results > li.mw-search-result`，书名/链接用 `div.mw-search-result-heading a:not([title*="/"])` 排掉章节子页面 | 目录就在图书页：`ul li a[title*="/"]`（子页面链接的 title 一定含 `/`） | `div.mw-content-ltr.mw-parser-output`（**不能只写 `.mw-parser-output`**，页顶指示器 div 也用这个 class），删 `.ws-header` / `.ws-footer` / `sup.reference` / `ol.references` / `div.licenseContainer` / `div.licensetpl` |
| 标准电子书（示例） | `standardebooks.org` | `/ebooks?query={{key}}`；`ol.ebooks-list > li` | 详情页地址 + `/text` 的 `nav#toc a[href*="chapter"]` | `main section`，删章首 `hgroup` / `h2` |

**评估过但没收录**：Project Gutenberg（实测整站 503 维护页）、ctext.org
（Cloudflare Turnstile 验证页）、en.wikisource（版本页没有子页面目录，英文已有
Standard Ebooks 覆盖）。盗版 / 聚合爬站一律不接。

**本机实测记录（2026-11-23，模拟器 bili_test）**：标准电子书能搜、能读（`alice`
→ 12 条 → 详情 → 正文，检测显示「可用 12 条」）；**维基文库在这台机器的网络上
不可用** —— `nslookup zh.wikisource.org` 被解析到 `205.164.50.x`（校园网 DNS 劫持，
`en.wikisource.org` / `wikisource.org` 同样），TLS 是中间人证书，App 侧报
`HandshakeException`，检测结果「连不上」。这不是源写错了（`curl -k` 能拿到真实
页面），换网络（手机流量 / 代理）就会好 —— 排查时先分清「站点挂了」与「本机网络拦了」。

**检测状态**（`BookSourceHealthService`，结果存 `reader:source_health`）：

| 状态 | 含义 | 判据 |
|---|---|---|
| `ok` | 可用，`count` = 命中条数 | 分组 ok |
| `noResult` | 通了但 0 条 | 分组 noResult（或 `empty` 类错误） |
| `blocked` | 被拦 | 401/403/407/412/429/451，或 HTTP 200 的验证页（Cloudflare / Turnstile 特征串；`noResult` 时**多抓一次**复核） |
| `networkError` | 连不上 | 超时 / DNS / 连接失败 / 其它 5xx |
| `unsupportedJs` | 缺本版没有的 JS 能力，**不发请求** | v2.78.0 语义收窄：只指「补个函数也补不出来」的（变量表 / 嵌套规则模板 / DOM 桥 / 死循环）。**纯静态 JS 的源不再判死，会真去探测** |
| `needsAjax`（v2.78.0 新增） | 需要 `java.ajax` / `Packages.` 这类**发网络请求**的 JS | `jsNeedsAjax(usage)`：`blockedApis` 命中 `kNetworkJsApis` |
| `badRule` | 规则本身跑不起来 | 地址拼不出、没配列表规则、JSONPath |

- 管理页每行两个角标：**能力档**（绿「可搜索」/ 橙「静态 JS」/ 红「需 JS（ajax）」，
  `sourceCapabilityOf` 只看**搜索**那一段）+ **检测结果**（绿「可用 N 条」/ 灰「没结果」/
  红「被拦」/ 红「连不上」/ 黄「需 JS」/ 黄「需 ajax」/ 黄「规则坏」/ 灰「未检测」），
  长按菜单「检测这个源」；AppBar 溢出菜单「检测全部书源（较慢）」只测
  `enabled && 能力档 != needsJs`（**静态 JS 的源照常检测**），并发 **2**、可取消。
- 搜索页分组标题右侧显示该源上次检测结果；某源 0 条时用一行小字区分
  「这个源没搜到」与「这个源可能已失效（上次检测：被拦）」；整页 0 条时区分
  「所有源都没搜到」与「所有源都失败」（后者把原因归类成「3 个源连不上、2 个被拦」）。
  跳过列表脚注写「已跳过 N 个需要 JS 的书源（ajax / 变量表）」，点「查看」看名单。
- 检测结果**只在本机**，不进 Gist；「清空书源」会连带清掉（免得同名源复用时
  带着旧状态）。
- 探测复用 `BookSearchService`（不复制抓取代码）；为此 `RuleEngineException`
  加了 `statusCode`、`BookSearchGroup` 加了 `httpStatus` / `errorKind` 两个
  可空字段（纯增量，既有调用点不用改）。
- `noResult` 时会**换一门语言的关键词再搜一次**（默认「历史」→ 备选 `love`）：
  否则英文站点会稳定显示「没结果」，被当成坏源。仍 0 条才判 `noResult`，
  之后才做验证页复核。

**JS 判定的真实抽样（v2.76.0，I1 批）**

工具 `app/tools/js_rule_audit.dart`（纯 `dart:` 标准库，`dart run` 直接跑）：

```bash
dart run app/tools/js_rule_audit.dart                       # 用内置 4 个公开索引
dart run app/tools/js_rule_audit.dart --json /tmp/a.json     # 额外落机读结果
dart run app/tools/js_rule_audit.dart https://x/a.json       # 只测指定索引
```

**下载到的 32MB 语料与统计产物都不入库**（`--json` 指到仓外目录）。分类口径
按「本 App 实际执行的字段」：`search.*` / `detail.*` / `toc.*` / `content.*`
里真的拿去抓页面的那些；`exploreUrl` / `loginUrl` / `checkKeyWord` / `init` /
`preUpdateJs` / `ruleExplore.*` / `ruleContent.replaceRegex` 一律算「不执行」。

2026-11-23 实跑（4 个索引：22 / 128 / 3907 / 2117 条，跨文件同名去重 1994 个，
**去重后 2483 个源**）：

| 分类 | 数量 | 占比 |
|---|---|---|
| `noJs` | 1212 | 48.8% |
| `jsInUnexecutedField`（只在发现页 / 登录页 / init / isVip 等处用 JS） | 60 | 2.4% |
| `jsTransformOnly`（执行字段有 JS，但没有网络调用） | 503 | 20.3% |
| `jsUnsupportedApi`（执行字段的 JS 用了白名单外的 `java.*`） | 70 | 2.8% |
| `jsNeedsJsonPath`（`@json:` / `$.`，本版未接） | 358 | 14.4% |
| `jsNeedsAjax`（`java.ajax` / `connect` / `post` / `Packages.` / `org.jsoup`） | 280 | 11.3% |

- **旧口径（扫整份 raw）判死 1256 个（50.6%）≈ 流传的「51% 需要 JS」**；
  新口径（只看执行字段）1196 个（48.2%）。P0 本身只救回 **60 个（2.4%）**，
  数字不大但每一个都是白丢的源。
- 门槛：`jsInUnexecutedField + jsTransformOnly = 22.7% ≥ 20%` → **P0+P1 值得做**；
  `jsNeedsAjax + jsNeedsJsonPath = 25.7% < 60%` → **P2 不是唯一有意义的路**。
- `jsTransformOnly` 里 **496 / 503 一个 `java.*` 都不调**（纯字符串变换），
  这是 P1 的主要工作面。`java.*` 频次 top：`ajax` 235 / `put` 195 / `get` 171 /
  `getString` 129 / `timeFormat` 58 / `log` 53。
- 写法占比：`<js>` 26.3%、`@js:` 28.1%、`{{…}}` 26.4%（一个源可多种）。
- 需 ajax 的 280 个里 **115 个（41.1%）同时需要 JSONPath**。
- **抽样之外还有一道门**：很多源即使不依赖 JS，规则也用了 `@tag.` / `@a.0` /
  `p.1@a.0@text` 这类本版选择器不认的写法（`class.x@tag.a@href` 很常见）。
  P0/P1 只解决 JS，不解决这些；要评估「真正可搜」的比例得再抽一次语法样本。

**选择器语法抽样与补语法（v2.77.0，I2 批）**

I1 的数字只说「多少源需要 JS」。这一批量的是**第二道门**：规则本身没坏，
但选择器写法本版解析不了，于是取不到值。工具加了 `--selectors` 模式：

```bash
# 用本地语料（反复调口径时不必每次重下 33MB；参数是 URL 也行）
dart run app/tools/js_rule_audit.dart --selectors /tmp/a.json /tmp/b.json
dart run app/tools/js_rule_audit.dart --selectors --json /tmp/out.json ...
```

这个模式**直接 import `lib/services/book_rule/selector.dart`**（纯 Dart，没有
Flutter 依赖），所以「能不能解析」问的是**真的那个解析器**，不再维护第二份判定
逻辑 —— I1 的 JS 字段表还是两处各写一份（口径同源但无法共用），而语法这块从
v2.77.0 起只有一处。

2026-11-23 实跑（同一份 2483 个去重源、27175 条非 JS 执行字段规则串）：

| 语法特征 | 出现源数 | 占比 |
|---|---|---|
| 前缀 无（纯 CSS） | 1765 | 71.1% |
| 取值 `@text` | 1620 | 65.2% |
| 取值 `@href` | 1496 | 60.2% |
| `##正则##替换` | 1488 | 59.9% |
| 索引 `.N` | 1475 | 59.4% |
| 链式（`@` ≥ 2 个） | 1454 | 58.6% |
| 取值 `@html` | 1186 | 47.8% |
| 取值 `@src` | 1105 | 44.5% |
| 取值 `@属性名`（`@content` 等） | 1044 | 42.0% |
| 前缀 `class.` | 1029 | 41.4% |
| 前缀 `tag.` | 787 | 31.7% |
| 前缀 `id.` | 673 | 27.1% |
| 组合子 `&&` | 622 | 25.1% |
| 取值 `@textNodes` | 452 | 18.2% |
| 索引 `!N` | 389 | 15.7% |
| 组合子 `\|\|` | 378 | 15.2% |
| 前缀 `//`（XPath） | 89 | 3.6% |
| 前缀 `@其它`（基本是 `@get:`） | 90 | 3.6% |
| 取值 `@ownText` | 57 | 2.3% |
| 前缀 `@css:` | 48 | 1.9% |
| 前缀 `text.` | 36 | 1.4% |
| 索引 `[N]` | 32 | 1.3% |
| 前缀 `@json:` | 27 | 1.1% |
| 取值 `@all` | 12 | 0.5% |
| 前缀 `@tag.` | 7 | 0.3% |
| 组合子 `%%` | 5 | 0.2% |

**本批实现 / 不实现的依据就是这张表**（只做高频且语义能从 legado 源码确认的）：

| 语法 | 语料 | 决定 | 依据 |
|---|---|---|---|
| `@` 链式（`p.1@a.0@text`） | 1454 源 / 58.6% | **做** | legado `getElements` 按 `@` 切段、逐段 `getElementsSingle` |
| `.N` 选索引 | 1475 源 / 59.4% | **做** | `AnalyzeByJSoup`：`split == '.'` → 选择 |
| `!N` 排除索引 | 389 源 / 15.7% | **做** | 同上：`split == '!'` → **排除**（与 `.N` 语义相反） |
| `&&` 并列 | 622 源 / 25.1% | **做** | `getStringList` 里 `results` 按顺序 `addAll`，`getString` 再 `join("\n")` |
| `@属性名`（`@content`） | 1044 源 / 42.0% | **做** | `getResultLast` 的 `else` 分支就是 `element.attr(lastRule)` |
| 段尾裸标签名（`@li` / `@a`） | 660 源 / 26.6% | **做**（当链式段） | 这些规则在 legado 里是 `attr("li")` → 恒空，当链式只会多跑通、不会弄坏 |
| `@textNodes` / `@ownText` / `@all` | 452 / 57 / 12 源 | **做** | `getResultLast` 的三个具名分支 |
| `children` | 7 源 | **做** | `ElementsSingle`：`beforeRule == "children" → temp.children()` |
| `##…##替换###` | 语料里遍地 | **做** | legado `rule.split("##")` 第 4 段 = `replaceFirst` |
| `text.xxx`（按自身文字筛） | 36 源 / 1.4% | **不做**，报 `text` | 语义确定但占比低；新增一种 kind 不值当 |
| `%%` 交叉合并 | 5 源 / 0.2% | **不做**，报 `interleave` | 只有 5 个源，交错顺序记错就是整列表错位 |
| `@get:` / `@put:` | 27 源「只差这条」 | **不做**，算「需要 JS」 | 它们读写 `java.put` 的变量表，没有 JS 就没有那张表 |
| `[N]` 索引 | 32 源 | **不做** | 语料里这 32 条全是 JSONPath `$.a[0]` 或 XPath `text()[1]`，不是 legado 的 `[N]` 索引 |

**「真正可搜」的比例（同一份语料，前后对比）**

定义：不靠 JS（执行字段没有 JS）+ 所有会执行的选择器都能解析 + 配了搜索地址与
列表规则。口径只认这三条，**不看站点当下是否可达**（那是健康检测的事）。

| | 修复前（= I1 时点口径） | v2.77.0 之后 |
|---|---|---|
| 去重源 | 2483 | 2483 |
| **可搜索** | **495（19.9%）** | **754（30.4%）** |
| 被 JS 挡 | 1176（47.4%） | 1176（47.4%） |
| 被选择器语法挡 | 302（12.2%） | **43（1.7%）** |
| 缺搜索规则 | 510（20.5%） | 510（20.5%） |

- 净增 **+259 个源（+10.4 个百分点，相对提升 52%）**。这 259 个源一个 JS 都没碰，
  纯粹是「写法认不出来」—— 这就是 I1 报告里说的「第二道门」。
- 剩下的 43 个按原因：`@get:` 31（算需要 JS）、`text.` 9、`%%` 3。
- 被选择器挡的源里，修之前「只差一条就能跑」的最高频写法是
  `[property="og:novel:category"]@content&&…`（29 源）、`@get:{n}`（27）、
  `[property=og:novel:update_time]@content&&…`（26）；修之后只剩长尾。
- `@get:` 从「语法不认识」改判「需要 JS」后，UI 上的原因终于说得对了
  （原来会显示「写法暂不支持」，用户看不出这是 JS 缺能力）。

**新语法的三条硬约定**

1. **`!N` 是排除，`.` 是选**，两者语义相反。`class.grid@tag.tr!0` 是「除第一行
   之外的所有 tr」（跳过表头），不是「取第一行」。这条是查 legado 源码定的，
   语料里 389 个源用 `!N`、1475 个源用 `.N`，猜错一个就是整列错位。
2. **最后一段永远是「取值」**：`@text` / `@html` / `@href` / `@src` / `@ownText` /
   `@textNodes` / `@all`，其余裸词是**属性名**（`@content`）。唯一例外是
   `kLegadoChainTags` 里那些结构标签（`@li` / `@a` / `@tr`…）—— 它们当链式段，
   因为在 legado 里按属性读恒为空。
3. **链上任一段不支持 → 整条不支持**。半条链跑出来的是错值，比「明确说不支持」
   更难排查。

**JS 侧怎么验的**：`flutter test` 里没有 JS 引擎，所以单测只断言脚本文本；
真正跑一遍是拿 `node` + 一个几十行的假 DOM 跑生成的脚本，验了六件事：
`tr!0` 跳过第一行、`#info → p.2` 选中第 3 个、`&&` 两属性按 `\n` 拼、
`@textNodes`、`children` 只取直接子元素、`###` 只替换第一个匹配。
这一步不进仓库（脚本在仓外临时目录），但它比文本断言可信得多。

**静态 JS 接线与 `text.` / `%%`（v2.78.0，I3b 批）**

I3a 只做了内核（判定 + 沙箱），用户可见行为没变。这一批把静态 JS 真的接进了
搜索 / 详情 / 目录 / 正文，并按 legado 源码补了 `text.xxx` 与 `%%`：

| 能力 | 口径 | 依据 |
|---|---|---|
| 静态 JS（**能跑**） | 三种写法（`<js>` / `@js:` / `{{…}}`）+ 白名单 `java.*` + 前置选择器简单 + 模板里是 JS 表达式 + 没有可见死循环 | `JsRuleInfo.runnable` |
| 静态 JS（**跑不了**） | `java.ajax` 等网络调用 / 变量表（`java.put`/`get`/`getString`）/ `result.select()` 这类 DOM 桥 / `book.`·`source.`·`chapter.` 上没绑定的属性 / `cookie.`·`cache.`·`eval(` / `{{@@a@text}}` 这种**嵌套规则模板** / `while(true)`·`for(;;)` 死循环 / 前置选择器里带 `\|\|`·`&&` | 上面几条都是真实语料里见过的形态，逐条对照过 |
| `text.xxx` | 按「**自身文字**包含 xxx」筛元素（legado `ElementsSingle` 的 `"text" -> getElementsContainingOwnText`）；needle 只取到第一个 `.`（`beforeRule.split(".")[1]`） | 语料 36 源；v2.77.0 判死 → v2.78.0 真支持 |
| `%%` | 各支结果按**行**交错，外层长度取**第一支**（后面的支多出来的行丢掉）；`%%` 与 `&&` 同时出现时按**先出现的那个**切 | `AnalyzeByJSoup.getStringList` / `getElements` 的原码；语料 5 源 |

- **一次查询只载一次页**：`queryFieldMap` 把「选择器列 + 逐行 JS 列」合成一段
  脚本（`buildQueryFieldsMixedJs`）：列表节点只查一遍，JS 字段**每个节点各跑一次**
  （`buildJsRunnerFactory` 编一次、调 N 次）。逐字段载页是 6 倍等待，逐行
  `evalJsRule` 是 N 倍往返，两条都不走。
- **`result` 初值是「页面里的原值」**：`h2@a@href@js:'https://www.x.com'+result`
  里作者期望 result 是 `/book/123/`，所以 JS 字段的 result **不做相对转绝对**
  （选择器字段照旧转）。先转绝对再拼会得到 `https://www.x.comhttps://m.x.../book/123/`
  —— 整列详情页打不开。
- **裸表达式脚本也能跑**：语料里 `'https://m.x'+result`、`result.match(...)[1]`
  这类没有赋值语句的脚本很多，`new Function` 会把它们当语句丢掉（返回 undefined）。
  工厂先用 `eval(__src)` 取**完成值**（Rhino `script.eval` 的语义），取不到再退回
  `new Function`（那条路支持顶层 `return`）。
- **绑定**（`jsBindings`，四个服务共用一份）：`result` / `baseUrl` / `key` / `page` /
  `book{name, author, origin, bookUrl}` / `source{bookSourceUrl, name, bookSourceComment, getKey()}` /
  `chapter{title}` / `title` / `java`（白名单）。
- **阶段判定**：`jsUsageOf(source, stage: …)` 只看那一段。一个源可能只有
  **目录地址**是 JS（`toc.url`），搜索完全正常 —— 用整源口径判死会白丢能搜的源。
  能力角标、健康检测、搜索页筛选都用 `SourceSearch` 那一段。

**审计重算（同一份 2483 个去重源，三组数字）**

| | I1 时点（v2.76.0） | I2 后（v2.77.0） | **I3b 后（v2.78.0）** |
|---|---|---|---|
| 可搜索 | 495（19.9%） | 754（30.4%） | **1079（43.5%）** |
| 被 JS 能力挡 | 1176（47.4%） | 1176（47.4%） | **889（35.8%）** |
| 被选择器语法挡 | 302（12.2%） | 43（1.7%） | **5（0.2%）** |
| 缺搜索规则 | 510（20.5%） | 510（20.5%） | 510（20.5%） |

- 分类表：`jsStaticRunnable` **252**（执行字段的 JS 全静态可跑，单列一档）、
  `jsTransformOnly` 从 503 降到 252（剩下的不是「纯字符串变换」：模板套规则 /
  DOM 桥 / 变量表）、`noJs` 1212、`jsInUnexecutedField` 60。
- 净增 **+325 个源（+13.1pp，相对提升 43%）**；其中 `text.`/`%%` 让「被选择器
  挡」从 43 收到 5。
- 剩余不可搜的构成（一个源可命中多个原因）：地址模板里是 JS 504、变量表 358、
  JS 与 `||`/`&&` 混写 329、列表规则本身是 JS 192、`{{…}}` 套规则 153、
  ajax 148、其它不支持接口 145、JSONPath 27。
- **审计数字的口径边界**（写清楚，免得被当成「实测能搜」）：不算站点可达性、
  不算「搜索地址带请求选项」（`,{ "method":"POST", ... }` 这种 legado 写法
  **v2.79.0 才接上**，见下一节）、也不区分「少一个字段」与「整源不可用」。

**本机实测（2026-11-24，模拟器 `bili_test`，`adb install -r`）**

- 真实语料源 **零零小说**（`https://www.00shu.la`，`jsStaticRunnable`，`coverUrl`
  是 `<js>` 算封面地址）：导入后搜「凡人」→ **100 条**，封面全部是
  `@js:` 逐行算出来的（`/files/article/image/41/41151/41151s.jpg`）。
- 自建源 `search.name = <js>while(true){}</js>` → **静态拦下**，搜索页脚注
  「已跳过 1 个需要 JS 的书源（ajax / 变量表）：死循环测试源」。为什么不是
  「跑 3 秒然后报超时」：**WebView 里的同步死循环没法被打断**（实测：引擎
  超时后 `loadHtmlString('')` 排在一个永不空闲的渲染线程后面，整个 App 的
  书源搜索全部卡死，只能重启 App）。所以死循环改成解析阶段判死。
- 自建源 `search.name = <js>var t=Date.now(); while(Date.now()-t<6000){}; …</js>`
  → 报 **「JS 规则执行超过 3 秒，已终止（脚本里可能有死循环）」**，同一次搜索里
  零零小说**照常返回 100 条** —— 证明超时之后引擎还能继续干活。
- 取证图（`docs/screenshots/v*/*.png` 默认不入库）：
  `i3b_capability_badges.png`（可搜索 / 静态 JS 三态）、
  `i3b_real_source_100.png`（真实语料 100 条 + 封面）、
  `i3b_js_timeout_and_results.png`（超时文案 + 同批其它源正常）。

**请求选项与 `{{…}}` 地址模板（v2.79.0，I4 批）**

这一批补的是「挡住搜索的两块地基」，都比 JS 能力更靠底层：

| 问题 | 语料规模 | 以前的后果 |
|---|---|---|
| `searchUrl` 是「地址 + `,{…}` 请求选项」 | 617 个源能解析出合法选项（413 POST / 204 GET），另有 99 个 `,{` 后面不是合法 JSON | 整串当 URL，拼出带花括号的**非法地址**，请求从来没正确过；其中 400 个还被算进「可搜索」 |
| 地址模板里是 JS（`{{page-1}}` / `{{book.name}}`） | 105 个源现在可静态求值（另有 431 个仍跑不了：整条 `<js>`/`@js:`、ajax、变量表、JSONPath） | 一律判「地址模板里是 JS」，整源判死 |

**请求选项字段**（`request_options.dart`，拆开规则见 `parseRequestSpec`）：

| 字段 | 语义 | 本版怎么用 |
|---|---|---|
| `method` | `GET` / `POST`（大小写不敏感） | 真发；其它方法退回 GET 并给 warning |
| `body` | 请求体模板（可含 `{{key}}` / `{{page}}` / JS 表达式） | 真发（替换后再发；`{{key}}` 保持**原文**，不做 URL 编码） |
| `headers` | 附加请求头 | 真发，**覆盖**书源级 `headers` 的同名项（按小写键去重，`Referer` / `referer` 只算一个） |
| `charset` | 请求 / 响应编码 | 只当**解码提示**（响应头仍然优先） |
| `webView` | legado 的「用 WebView 打开」 | 忽略，只记录 |
| `type` | 请求体类型（`json` …） | 忽略，只记录（content-type 按 body 形状判） |

**数字口径（唯一来源）**：本节所有「多少个源」的数字，以
`cd app && dart run tools/js_rule_audit.dart --selectors` 的**表⑨**为准
（2026-11-24 实跑：带合法选项 **617**（413 POST / 204 GET），`,{` 后不是合法
JSON **99**；合计 716 个源的 `searchUrl` 写成「地址 + 逗号花括号」，其中 617
个能真当成选项解析）。旧文档 / 注释里出现过的 **745 / 749** 是早期口径，
统一废弃，别再引用。

- **切分点是最后一个 `,{`**（中间允许空白），不是第一个：地址本身可能带逗号 /
  花括号（`/s?q=a,{"junk":1}`），逐个 `,{` 往后试、取**最后一个能整段 jsonDecode
  成对象**的那个。
- **坏 JSON 退回「整串当地址」+ warning**，不报错：很多源只是地址里恰好有 `,{`，
  或者写的是 JS 对象字面量（单引号）。`parseRequestSpec` 的 `hasOptions` 为假。
- **整条地址是 `<js>` / `@js:` 时不拆选项**：选项往往写在脚本字符串里
  （`url=baseUrl+"/s?q="+key+",{'method':'GET'}"`），拆了只会切坏脚本。
  这类源仍判「跑不了」（I4 只接 `{{…}}` 表达式模板）。

**`{{…}}` 的两种语义**（`applyUrlTemplate`）：

1. **白名单变量**（同步）：**地址里** `key` / `keyword` **URL 编码**（进 query）；
   `page` / `searchPage` / `searchKey`（页码，不编码）、`baseUrl`（站点根，不编码）；
   `tab` 仍不替换（页签语义，搜索侧明确报不支持）。老式 `%s` 只换第一个，保持
   原行为。**请求体走同一套替换但不编码**（`encodeKeyword: false`）：JSON 体
   `{"q":"{{key}}"}` 的值必须是书名本身，编码后变成 `%E6%96%97…` 是错的；而且
   编码后 body 成了纯 ASCII，引擎里「body 含中文 + 声明 GBK → 明确拒绝」那条
   守卫就永远不触发，又回到「200 但 0 条」。
2. **JS 表达式**（异步，空白页求值）：`{{page-1}}` / `{{(page-1)*15}}` /
   `{{book.name}}` / `{{baseUrl.match(/\d+/)[0]}}`。绑定只有 `baseUrl` / `key` /
   `page` / `book` / `source`（+ `sourceComment`），**没有 DOM**：
   `document` / `window` / `location` / `localStorage` 一律判不可跑并提示
   「URL 模板里的 JS 不能访问页面或网络」；`java.ajax` / `Packages` / `java.put`
   / `{{$.id}}`（JSONPath）/ 整条 `<js>` 同样不可跑。
3. 求值结果**原样拼接**（legado 也不编码；“要编码就自己在脚本里 `java.encodeURI`”）。
   `{{key}}` 这种明确的关键词变量仍然编码 —— 两条规则别混。
4. **求值为空 / 求值抛错 → 该源报「地址拼不出来」且不发请求**：半截地址
   （`https://host/`）发出去只会让用户以为「站点没这本书」。

**POST 的 content-type 判据**（`inferContentType`，在引擎里拼）：

| 情况 | content-type |
|---|---|
| 选项 / 书源 `headers` 里显式写了 `content-type`（大小写不敏感） | 用显式的 |
| body 是合法 JSON（`{…}` / `[…]`） | `application/json` |
| 其它（表单串 / 空 / 半截 JSON） | `application/x-www-form-urlencoded` |

- **GET 路径一行没改**：`body == null` 且 `method == GET` 时仍走 `dio.get`，
  请求头 / 超时 / 重定向 / UA / GBK 解码链路完全不变。
- **`charset` 只做解码提示**：优先级仍是「响应头 > 选项 charset > 书源 charset >
  自动判定」。**但 POST 的 body 编码是另一回事**：Dart 没有 GBK 编码器，
  body 里有中文且 charset 是 GBK 时**明确报不支持**（`请求体里有中文且声明为 GBK
  编码…`），不硬发 UTF-8 字节 —— 站点按 GBK 解只会回一个 200 的空结果页，
  「搜得到但 0 条」比报错难查得多。语料里 134 个 POST + gbk 源会命中这条
  （英文关键词不受影响）。

**接线范围**：搜索 `search.url`、目录 `toc.url` / `toc.pages`、正文 `content.url` /
`content.nextPage`、详情 `detail.url` 四处都走同一个 `resolveRequestField`；
`@detailUrl` / `@chapterUrl` / `@page` 这些**本模型自己的**占位符先替换，再交给
`request_options`。健康检测的「验证页复核」也改成与真实搜索同形（POST 源不再用
GET 复核，否则拿到的是另一个页面、会把「被拦」判错）。

**审计重算（同一份 2483 个去重源，四组数字）**

| | I1（v2.76.0） | I2（v2.77.0） | I3b（v2.78.0） | **I4（v2.79.0）** |
|---|---|---|---|---|
| 可搜索 | 495（19.9%） | 754（30.4%） | 1079（43.5%） | **1100（44.3%）** |
| 被 JS 能力挡 | 1176（47.4%） | 1176（47.4%） | 889（35.8%） | **868（35.0%）** |
| 被选择器语法挡 | 302（12.2%） | 43（1.7%） | 5（0.2%） | **5（0.2%）** |
| 缺搜索规则 | 510（20.5%） | 510（20.5%） | 510（20.5%） | **510（20.5%）** |

- 「可搜索」只 +21（+0.8pp），**但这不是本批的实际收益**：审计口径问的是「规则
  能不能被解释」，从来不问「请求发得对不对」。**1100 个可搜索源里有 400 个带请求
  选项（266 个是 POST）** —— 这批以前算「可搜索」却一次都没发出过正确请求，
  这一批之后才真的能搜。地址模板 JS 让「地址模板里是 JS」的源从 504 降到 431，
  其中 105 个源的模板现在可静态求值，73 个源因此摆脱这一条、21 个源整源变可搜索
  （其余被变量表 / `{{…}}` 套规则 / 列表规则 JS 继续挡住）。
- 剩余阻塞构成（一个源可命中多个原因）：地址模板里是 JS **431**、变量表 358、
  与 `\|\|`/`&&` 混写 329、列表规则本身是 JS 192、`{{…}}` 里套选择器规则 153、
  ajax 148、其它不支持接口 145、JSONPath 27。
- 统计口径的两个细节：①「431 + 105 ≠ 504」是因为判据从「整串里有 JS 痕迹」改成
  「拆选项后逐段判」（请求体里的 `{{…}}` 现在也算模板）；② 审计不算
  「POST + GBK 中文 body」这条运行时限制（见上一节），也不算站点可达性。

**本机实测（2026-11-24，模拟器 `bili_test`，`adb install -r`）**

- **真实语料里的 POST 源这批网络下一个都到不了**（先如实记下来）：`69shu`
  连接超时、`ishuquge` 301 到 `xshuquge` 且搜不到、`biquge2023` 域名已变成影视站、
  `qishuzw` 200 但页内 0 条 —— 所以**真实 POST 源未被验证**。
- 改用**宿主机自建 POST 接口**（`10.0.2.2:8899`，模拟器到宿主机回环）验证
  「POST 真的发出去且 body 正确」，两个测试源（用完已从设备上删掉、恢复到原 5 个源）：
  - `searchUrl = http://10.0.2.2:8899/search,{"method":"POST","body":"searchkey={{key}}&p={{page}}","headers":{"X-Opt":"i4"}}`
    → 搜索页 **`I4-POST 测试源 · 2 条`**；服务端日志原文
    `POST /search body=searchkey=i4&p=1 content_type=application/x-www-form-urlencoded x_opt=i4`
    （UA 是引擎的桌面 Chrome UA）—— 方法、body 模板替换、选项 headers、content-type
    四件事一次验全。
  - `searchUrl = http://10.0.2.2:8899/js?p={{page-1}}&q={{key}}`（地址模板 JS）
    → **`I4-JS模板测试源 · 1 条`**；服务端收到 `GET /js?p=0&q=i4`，
    说明 `{{page-1}}` 在第 1 页真的求值成 `0`（服务端只认 `p=0` 才返回结果）。
  - 同一次搜索里 5 个真实源照常各自报「没搜到 / 被拦 / 连不上」，互不影响。
- 取证图（`docs/screenshots/v*/*.png` 默认不入库）：
  `v2.79.0/i4_post_and_js_template_search.png`（两个测试源分组 + 共 3 条）。

**网络抓取的编码判定（v2.75.0）**

网络书一直是「搜得到、点进去满屏 `��`」：`fetchHtml` 拿 `ResponseType.bytes` 后
一律 `utf8.decode(allowMalformed: true)`，而中文书站大量是 GBK。现在字节交给
`utils/text_decoding.dart`（与本地 TXT 导入同一套，**没有第二份判定**）：

| 顺序 | 判据 | 说明 |
|---|---|---|
| 1 | BOM / UTF-16 | `EF BB BF`、`FF FE`、`FE FF`；无 BOM 的 UTF-16 靠零字节分布嗅探 |
| 2 | **严格 UTF-8** | `allowMalformed: false` 解得通就是 UTF-8 —— **排在「声明 gbk」之前** |
| 3 | UTF-8 只坏 ≤1% 字节 | 按字节截断的页面仍算 UTF-8，不整页转 GBK |
| 4 | GBK 码表 | 到这一步只剩 GBK 一种可能；提示只在「两边都解不通」的兜底里起作用（是 gbk 就优先给 GBK） |
| 5 | 兜底 | 两边都是 U+FFFD 时取坏字符少的 |

- **hint 优先级：HTTP 响应头的 `charset` > 书源的 `charset` 字段 > 自动判定**。
  响应头是站点在这次响应里自己说的，比书源作者手抄的声明更贴近事实。
- **为什么很多源声明是错的**：站点改版只改输出没改 `<meta>` / `content-type`，
  「声明 gbk 实际 utf-8」比反过来更常见。所以声明只当提示，不当命令；声明写错
  （任一边）时自动判定会纠正，纠正完**不报警**（结果是好的）。
- **告警只有两句**（`decodeWarningFor`，文案是常量 `kDecodeGbkGuessWarning` /
  `kDecodeGarbledWarning`）：「这个书源疑似 GBK，已按 GBK 解码」（站点没声明、
  我们猜对了，是**好消息**）与「解码后仍有乱码，正文可能不完整」（解完还剩一堆
  U+FFFD，多半是繁中 / 日文等本版没接的编码）。站点自己声明了 GBK 不提示 ——
  声明对了是正常情况。
- **带出去的三个事实**：引擎上的 `lastDecodeEncoding` / `lastDecodeWarning`，
  以及 `BookSearchGroup.decodeNote`（`decodeNoteFor` 压成「编码：GBK」/
  「解码有乱码」/「编码：GBK（仍有乱码）」；**「疑似 GBK」不算乱码**）。
  两个引擎字段都只记**最近一次**抓取，所以多页抓取必须**每页抓完当场收下**
  （正文 / 目录服务都是这么做的，后一页成功不会盖掉前一页的告警）。
- UI：搜索页**分组标题下**一行小字（每源一次，不逐条）；详情页复用
  `BookDetailResult.warning`；阅读页在正文末尾（滚动模式一段小字、分页模式并进
  最后一页）；书源管理页每行一行「编码：GBK / 编码：自动」。
- `charsetLabelOf`：`gbk` / `gb2312` / `gb18030` / `cp936` → 显示 `GBK`；
  **`utf-8` 与没写都显示「自动」**（模型默认值就是 utf-8，无法区分「显式写了
  utf-8」与「没写」，而两者在判定上行为完全一样）；其它名字原样大写。
- legado（开源阅读）的书源**没有 charset 字段**（它自己按 BOM / 字节分布嗅探），
  所以 `fromLegado` 里的 `bookSourceCharset` 读取只是兼容少数第三方导出，
  正常 legado 源一律自动判定。

**本机实测（2026-11-23，模拟器 `bili_test`，debug 包 `adb install -r`）**：宿主机起
一个只吐 GBK 字节、`Content-Type: text/html`（**不带 charset**）的本地页面
（`10.0.2.2:8899`，脚本 `C:/Users/HP/.kimi-tmp/gbk_test_server.py`，不入库），
书源声明 `utf-8`、搜索地址走绝对 `http://`（`normalizeUrl` 会把「与 baseUrl 同站
的 http」升级成 https，所以把 baseUrl 写成 `http://x.invalid` 绕开这一步）。
搜索 → 分组标题「GbkLocal · 2 条」+ 一行「编码：GBK」+ 书名 **斗罗大陆 / 吞噬星空**
正常显示（以前这里是一屏 `��`）。取证图 `docs/screenshots/v2.75.0/h_gbk_search_emulator.png`
与书源页的「编码：自动」`h_source_charset_label.png`（`.gitignore` 里
`docs/screenshots/v*/*.png` 默认不入库）。

**本地书（v2.72.0 导入与阅读；v2.73.0 起 parser 分派 + schema 2 + EPUB + PDF；
v2.74.0 加 MOBI）**：
`<ApplicationSupport>/reader/local/<bookId>/` 下 `manifest.json` +
`chapters/<index>.txt`（一章一个 UTF-8 文本文件）+ 可选 `cover.jpg|png`
+ PDF 专有的 `book.pdf`（原文件，渲染时要它）。
- **解析层按格式分派**（`services/local_book_parser.dart`）：一个格式一个
  `LocalBookParser`（当前 `TxtBookParser` / `EpubBookParser` / `PdfBookParser` /
  `MobiBookParser`），
  统一产出 `ParsedLocalBook{title, author, format, chapters[{title,text,imagePage}],
  coverBytes, idSeed, warnings, meta, sourcePath, pageWidth, pageHeight}`。
  需要**原文件路径**的格式（PDF）实现能力接口 `FileBasedLocalBookParser`
  （`parseFile(path)`），导入服务用 `is FileBasedLocalBookParser` 分流，
  TXT / EPUB / MOBI 照旧走 `parse(bytes)`。加 AZW3 / UMD 只需新增实现 + 在
  `LocalBookParsers.parsers` 挂一行，存储 / 书架 / 阅读 / 删除全都不用动。
  分派认的扩展名：`txt` / `epub` / `pdf` / `mobi` / `azw` / `prc`；**`azw3` 故意不认**
  （KF8 正文布局不同，分派层直接给「在 Calibre 里转 EPUB」的提示）。
- **schema 2 存储**：manifest 记 `{schema:2, id, name, author, format,
  chapters:[{title,file} | {title,image:true}], coverFile?, sourceFile?,
  pageWidth?, pageHeight?, sizeBytes, importedAt, encoding}`。
  章节各自一个文件（不再「一份全文 + 字符偏移」）：EPUB 本来就是一章一个
  XHTML，且独立文件没有偏移错位这种耦合，坏一章只坏一章。PDF 的章节是
  **图片页**（`image: true`，没有 `.txt`），原文件另存 `book.pdf`。
- **v1 惰性迁移**：读到 `schema` 缺失或 != 2 的旧 manifest（`book.txt` +
  `start/end`）时就地切开写 `chapters/`，**最后**才写新 manifest；
  任一步失败就原样返回 v1 书（继续读 `book.txt`）—— 迁移失败绝不能让
  用户已导入的书变成打不开。迁移成功后删掉 `book.txt`。
- **书 id**：`localBookIdFor(书名, idSeed)`（64 位哈希的 16 位小写十六进制）。
  TXT 的 idSeed 是全文（与 v2.72.0 **完全一致**，老书重复导入仍命中同一个
  目录）；EPUB 是 `epub|<文件名>|<zip 字节数>|<首 2KB>`（压缩包不适合按解压
  后的正文算指纹）；PDF 是 `pdf|<文件名>|<字节数>`；MOBI 是
  `mobi|<文件名>|<字节数>|<首 2KB>`（与 EPUB 同口径：压缩过的容器不适合按解压
  后的正文算指纹）。**不含导入时间** →
  同一份内容重复导入是覆盖，不是多一本。
- 正文上限：单本按**章节文本累计字符数** ≤ `LocalBookStore.maxTextChars`
  （20M 字）；TXT 原始文件 ≤ 32MB；EPUB 原始文件 ≤ 100MB 且解压后单章
  ≤ 8MB / 全本 ≤ 200MB（`EpubLimits`，防 zip bomb）；PDF 原始文件 ≤ 100MB
  且**页数 ≤ 3000**（`PdfBookParser.defaultMaxPages`）；MOBI 原始文件 ≤ 100MB
  且**解压后正文 ≤ 64MB**（`MobiBookParser.defaultMaxTextBytes`，在拼接阶段就
  停住，不先把几百 MB 拼进内存）。
- 书架里的本地书用伪 URL **`local:<bookId>`** 当唯一键（`normalizeUrl` 不动
  非 http(s) 地址，所以它原样进 `reader:books`）。全项目靠 `isLocalBookUrl()` /
  `localBookIdFromUrl()` 区分本地书与网络书；**改前缀等于让用户已导入的书
  全部从书架消失**。书架行显示「本地」+ 格式角标（`TXT` / `EPUB` / `PDF` / `MOBI`），
  有封面显示 `Image.file`（失败回退占位）。书名取**文件名去扩展名**（后缀名单只在
  `titleFromFileName` 一处维护）；解析器给出的 `ParsedLocalBook.title`（EPUB 的
  dc:title、MOBI 的 EXTH/full name）目前**不参与落盘命名**，只做诊断。
- 原生选文件的临时副本在 `<filesDir>/reader/incoming/<uuid>.<ext>`，Dart 读完即删，
  超过 24 小时的残留会在下次选书时清掉。
- **阅读链路（E2，v2.72.0）**：`book_reader_page.dart` 里抽了 `ChapterContentLoader`
  （`services/chapter_content_loader.dart`）——`load(int chapterIndex)` 一个方法：
  - `NetworkChapterLoader`：原样包 `BookContentService.loadContent`（含离线缓存），
    行为与改动前一致；不传 loader 时阅读页自己构造它，**既有调用点一个字都不用改**。
  - `LocalChapterLoader`（`services/local_chapter_loader.dart`）：读
    `LocalBookStore.readChapter(id, index)`，章名取 manifest，`pageCount: 1`、
    `partial: false`、`warning: null`，**不发网络请求**；越界 / 文件缺失折成
    `RuleEngineException`（「不在目录里」/「本地书籍文件已丢失」）。
  - 阅读页新增可选参数 `localBookId` / `loader` / `localStore`，`source` 改为可空
    （本地书没有书源）。本地书模式：不建 WebView 引擎、不查 `ChapterCacheStore`、
    不显示缓存入口，其余（目录 / 进度 / 翻页方式 / 字号 / 主题）与网络书完全一致。
- **书架分流**：`reading_page._openBook` 先看 `localBookIdFromUrl`，为真走
  `_openLocalBook`：`getBook(id)` 取 manifest → `localBookToc(book)` 拼 `TocChapter`
  （`url = local:<id>#<index>`，不用于请求）→ push 阅读页（带 `initialIndex` =
  `reader:progress` 的 `chapterIndex`，页内位置由阅读页按 offset / pageIndex 还原）。
  `getBook` 为空时弹「本地书籍文件已丢失」+「从书架移除」，不白屏。
  同一份 `reload()` 还会把本地 manifest 收进 `_localBooksById`，供书架行显示
  格式角标与封面（`ShelfBook` **故意**不加格式字段，那是本地书专属概念）。
- **删除连带清理**：长按书架行 → 二次确认（本地书文案明确「文件与章节缓存一起删」）→
  `LocalBookStore.removeBook(id)` → `ChapterCacheStore.removeBook(bookKeyFor(detailUrl))`
  → `BookshelfStore.removeBook`。**先删文件**：文件删不掉就不动书架并提示，避免
  「书不见了、几百 MB 还占着」。
- **导入提示**：`已导入《书名》（EPUB，共 N 章）`；EPUB 有章文件缺失时追加
  「另有 N 章文件缺失已跳过」（`LocalBookImportResult.skippedChapters`）。
- **PDF（v2.73.0）：下拉式漫画，一页一张图**
  - **渲染方式**：Android 自带的 `android.graphics.pdf.PdfRenderer`（API 21+，
    项目 minSdk 26），一页渲染成 PNG。**不引 pdfium / pdfx / mupdf**（体积十几 MB，
    而这里只需要「把页面画成图」）。阅读页纵向滚动，图片按可用宽铺满
    （`BoxFit.fitWidth`），页比屏幕长时继续往下拖。
  - **为什么不解析文本**：PDF 的文字是内容流里的绘制指令，要还原阅读顺序需要
    字体表 + 编码映射 + 位置启发式，纯 Dart 做不到；扫描版 PDF（漫画 / 老书）
    根本没有文字层；而用户对 PDF 的期待本来就是「看得见的排版」。
    代价明确：**PDF 里的文字选不中**（画面是像素），这是渲染路线的天花板。
  - **目录与进度**：`chapters` 就是页，标题「第 N 页」，`LocalChapter.image = true`
    （**没有** `chapters/N.txt`）；`reader:progress` 的 `chapterIndex` 即页号。
    书架格式角标自动显示 `PDF`（`format.toUpperCase()`），封面是第一页 400 宽
    的渲染图（`cover.png`）。
  - **原文件必须留在书目录**：`<support>/reader/local/<id>/book.pdf`（manifest
    的 `sourceFile`），导入时从原生临时副本拷进来（`LocalBook.importParsedBook`
    的 `sourcePath`）；manifest 另记首页尺寸 `pageWidth` / `pageHeight` 供占位。
  - **惰性渲染 + 磁盘缓存**：不预渲染全书，读到哪页渲染哪页。缓存不在书目录，
    而在 `<filesDir>/reader/pdfcache/<书id>/<页号>@<宽>.png`（`cacheKey` = 书 id，
    删书时同一个 key 清干净）。宽度固定 **1080**（同页同宽直接命中缓存；不按屏幕
    宽算是因为旋转屏幕会让缓存翻倍），上限 2048；单页位图超 **8MB** 时自动缩窄。
    **上限 300MB / 每本 500 页**，按文件 mtime 最旧先删，**当前正在看的那页
    永不删**（`planPdfCacheEviction` 纯函数，2 分钟节流一次，见
    `services/pdf_cache_policy.dart`）。
  - **上限与错误**：PDF 原始文件 ≤ 100MB、页数 ≤ 3000（超了拒绝并说明）；密码
    保护的 PDF 明确报「PDF 有密码保护，暂不支持」（原生 `SecurityException`）。
  - **分页模式不适用**：`pageMode == 'paged'` 时 PDF 仍按逐页滚动渲染，并提示
    「PDF 只能逐页浏览」；开关不藏（与网络书一致），点了给说明但不改设置。
  - **删书连带清理**：`LocalBookStore.removeBook` 先删书目录，再按 id 清
    `pdfcache/<id>/`（缓存可以重建，不该跟着书目录一起被当成「书」）。
    **覆盖导入同一本 PDF 时也清一次**（书 id 相同 → 缓存 key 相同，不清会沿用
    上一版页面的截图）。
- **MOBI（v2.74.0）：手写 PalmDB + PalmDOC，不引依赖**
  - **容器**：PalmDB（PDB）—— 78 字节头（`type`/`creator` = `BOOK`/`MOBI`）+ 记录表
    （每项 8 字节：offset u32 / attributes u8 / uniqueID u24）+ 2 字节 padding。
    记录**没有长度字段**，每条的范围是「本条 offset → 下一条 offset（末条到文件尾）」，
    所以任何越界都只能报「不是有效的 MOBI 文件」，不能顺着坏偏移读下去
    （`utils/mobi_reader.dart` 的 `PdbFile.parse`）。
  - **record 0**：16 字节 PalmDOC 头（compression / textLength / recordCount /
    recordSize / encryption）+ MOBI 头（`textEncoding` / `fileVersion` / EXTH flags /
    `extraDataFlags`）+ 可选 EXTH + 完整书名。正文在 record 1..recordCount。
  - **压缩**：只支持 `1`（不压缩）与 `2`（PalmDOC LZ77：`0x01–0x08` 字面量组、
    `0x80–0xBF`「空格 + 字符」、`0xC0–0xFF` 短回溯，距离 11 位 / 长度 3–10）。
    **`17480`（HUFF/CDIC）明确报不支持**并提示用 Calibre 转 EPUB —— 那是在 PalmDOC
    之上再套霍夫曼 + CDIC 字典，纯 Dart 实现代价（且容易解错）与收益不成比例。
  - **截断与附加数据**：按 `textLength` 截断（最后一条记录可能带 padding）；记录
    尾部若有 trailing entry（由 MOBI 头的 `extraDataFlags` 置位数决定，长度是写在
    末尾的反向变长整数），**必须先剥掉再解压**，否则正文尾会多出几个字节的垃圾。
  - **编码**：`textEncoding` 1252 → cp1252（0x80–0x9F 单独一张表，**不能拿 latin1
    顶替**，否则弯引号 / 破折号 / 省略号会变成控制字符）；65001 → UTF-8，解出
    大量 U+FFFD 时回退 cp1252 并记 warning。
  - **章节标题是启发式（没解析 NCX）**：按 `<mbp:pagebreak>` 切段，每段第一个
    `<h1>`–`<h3>`（或 `class` 含 `chapter`/`ctitle`/`title` 的 `<p>`）当章名；
    有 ≥ 2 个段带标题才用这套，否则把整本当纯文本交给 `splitTxtChapters`
    （它自己还会退到 3000 字分块）。Mobipocket 的目录在 INDX 记录里（索引压缩 +
    二进制偏移），本批不做，理由写在 `MobiBookParser` 的类注释。
  - **AZW3 / KF8 明确拒绝**：`fileVersion >= 8`，或记录里出现 `BOUNDARY` / `FDST`
    （双格式 AZW 的 KF8 部分）→ 抛「暂不支持 AZW3/KF8，请在 Calibre 里转成 EPUB
    再导入」。**不要尝试半解析**：KF8 的正文布局与 MOBI 6 不同，半解析只会得到
    「能打开但全是乱码」的书。`dispatcher` 也不认 `azw3` 扩展名，文案同上。
  - **作者 / 书名**：作者取 EXTH 100；书名优先级 EXTH 503 > record 0 的 full name >
    PalmDB 的 32 字节数据库名 > 文件名。EXTH 解析失败只让作者空着，**不让整本书
    导入失败**。注意书架上的书名仍按「文件名去扩展名」（见上文书架那一条）。
  - **本机实测（2026-11-23，模拟器 `bili_test`）**：用 Python 按 PalmDB / PalmDOC
    语法现造的 3 章中文 MOBI（`compression=2`，905 字节，脚本
    `C:/Users/HP/.kimi-tmp/gen_mobi.py`，不入库）经 SAF 导入 → 书架出现「MOBI」角标
    → 阅读页正文中文正常、目录三章（起风 / 落雨 / 转晴）全对；`run-as` 看到的
    `manifest.json` 是 `format:"mobi"`、`author` 来自 EXTH，`chapters/0..2.txt`
    与原文逐字一致。DocumentsUI 里 `.mobi` 可直接选中（MIME 白名单生效）。

---

## 6. 已知坑（踩过的，别再踩）

1. **`runJavaScriptReturningResult` 返回值层数随平台变**（Android 两层 / iOS 一层）。
   必须按类型循环剥，设上限（`rule_engine.dart` 的 `_unwrapJsValue(maxLayers: 4)`）；
   正文以 `<` 开头时**不能**当 JSON 解，直接放行。v2.69.0 的「正文显示成 JSON 转义串」就是只剥一层。
2. **`flutter test` 宿主没有 `path_provider` 实现，通道会永不返回**。
   任何碰 `getApplicationSupportDirectory()` 的代码必须有超时或测试早退
   （范例：`diag_log.dart` 的 2s `.timeout(...)`、`chapter_cache_store.dart` 的 `rootTimeout`
   与 `rootDirOverride`、v2.72.0 的 `local_book_store.dart`（同款 `rootTimeout` +
   `isTestHost` 早退 + `rootDirOverride`））。写新的落盘逻辑时先想「测试环境怎么走」。
3. **推荐页 TTL 30 分钟内直接返回内存结果**，所以「刚看完的视频要等 TTL 过期才消失」，
   这是设计行为。`force`（下拉刷新 / 换一批）才绕过。
4. **书源规则引擎一个实例一个 WebView 页面，求值必须串行**。宿主用
   `Offstage(offstage: true)` 包在 `SizedBox(width: 1, height: 1)` 里——尺寸不能为 0，
   否则 WebView 不布局、JS 不执行（见 `book_search_page.dart` 的 `_hiddenHost`）。
5. **`@js` 书源：静态子集能跑，其余仍然不支持**（v2.78.0 接线后，v2.79.0 扩到地址模板）。
   `legado_compat.jsUsageOf(source, stage)` 判定，服务层按「能跑就真跑」执行。
   **能跑**：白名单内的纯字符串变换（base64 / md5 / timeFormat / htmlFormat /
   strToBytes / bytesToStr / log）+ 逐行（每个列表节点各跑一次）；**v2.79.0 起**
   地址 / 请求体里的 `{{…}}` 表达式（`{{page-1}}` / `{{book.name}}`）在空白页上求值。
   **不行**：`java.ajax` / `java.connect` / `java.post`（同步 XHR 被 CORS 拦）、
   变量表 `java.put`/`get`/`getString`、`result.select()` 这类 DOM 桥、
   `{{@@a@text}}` 这种「模板里套选择器规则」、列表规则本身是 JS、整条地址是
   `<js>` / `@js:`、`while(true)`/`for(;;)`。UI 上分别标「静态 JS」/「需 JS」/「需 ajax」。
   只在发现页 / 登录页 / init 里用 JS 的源照旧能搜（`JsUsage.unexecutedJs`）。
6. **发布脚本的 push 必须走 SSH over 443**（v2.74.0 起）：https remote 会走本机 Clash
   代理 `127.0.0.1:7897`，代理没起时 push 直接连不上。脚本现在 push 用
   `AMOTV_PUSH_REMOTE`（默认 `ssh://git@ssh.github.com:443/Tukist/bili-whitelist.git`），
   **失败即停**并打印手工补救命令（旧的「`if` 兜住、仍然跑到发布完成」已删除）；
   末尾自检 `git ls-remote` 的 main/tag 与 `gh release view --json assets`，不符即非零退出。
   看到「发布中止：推送失败」就是真的没发出去，按提示补推即可，别当成功。
7. **测试环境下装饰动画默认关闭**（`MotionControl`）。要测动画本身得显式
   `MotionControl.enabled = true`，用完 `reset()`；否则 `pumpAndSettle` 超时。
8. **不要用 `adb shell input` 做不可逆操作**（滑删 / 拖拽），坐标会随列表滚动漂移。
   模拟器上覆盖安装用 `adb install -r`，绝不 `uninstall`——登录态在 secure storage 里。
9. **分页（`book_paginator.dart`）的四条红线**（v2.72.0，踩过就整页错位）：
   - **测量用的 style 必须和 `Text` 真实渲染的 style 逐字段一致**，这是本批最贵的坑：
     `Text` 默认会把 `DefaultTextStyle`（主题 bodyMedium）合并进来，带上
     `letterSpacing: 0.3` / `fontFamily: Roboto` / `leadingDistribution: even`。
     只拿「字号 + 行高」的裸 `TextStyle` 去 `TextPainter` 量，字宽/行高都对不上，
     实机表现是**页尾多折一行、被裁掉半行字**（字宽偏窄）或**一页只塞 14 行、
     底下留一大片空白**（行高偏大）。做法：`book_reader_page` 里用
     `TextStyle(inherit: false, fontSize, height, color, letterSpacing: base.letterSpacing,
     wordSpacing: base.wordSpacing)` 把样式写全，**字体留空**（显式写 `Roboto`
     在某些 ROM 上会落到另一套字体，行高字宽全变），同一个 style 对象同时喂
     `paginateText` 和 `Text`。
   - `TextScaler` 也要同口径（`MediaQuery.textScalerOf(context)`）；系统字号放到 1.3×
     而测量按 1.0 算，同样会溢出一行。
   - 宽 / 高 ≤ 0、或可用高度不足一行时**必须**整章一页：二分里没有「一个字符都
     放不下」的解，不兜底就是死循环（真机上出现在旋转中途、可用高被算成 0 的那一帧）。
   - `PageView` 的 item 下标**不是**页号：前后各有一张「哨兵页」（滑过去 = 切章），
     `PageController(initialPage:)` 要传 `页号 + lead`，否则进章先停在哨兵上。
   - 分页模式的页面几何**固定**（不随控制层显隐内缩），因为高度变一点就要重新分页，
     用户点一下屏幕就会看到文字换页。
10. **widget 测试里不要 `await` 真文件 IO**（v2.72.0 踩到并挂死）。
    `testWidgets` 跑在 FakeAsync 区里，dart:io 的 Future 不会自己推进，`await` 会一直挂着
    （表现是整个测试进程不出结果）。凡是页面里会碰 `LocalBookStore` / `ChapterCacheStore`
    的用例，要么注入**内存假库**（`test/reading_page_local_import_test.dart` 的
    `_FakeLocalStore`），要么把「真目录删没删」这类断言放进纯 `test()` 里用真 store 跑。
11. **EPUB 的章节顺序看 `spine`，不要按文件名 / manifest 顺序排**（v2.73.0）。
    `manifest` 只是「包里有哪些文件」，顺序任意（实际文件里常按写入顺序甚至名字排序）；
    **`spine` 里的 itemref 顺序才是作者声明的阅读顺序**。序章叫 `x9.xhtml`、第一章叫
    `a1.xhtml` 的书写处都是，按文件名排会把整本读乱。同理：章节**标题**要去
    `nav.xhtml`（EPUB3）或 `toc.ncx`（EPUB2）里按 href 找，找不到才退化成「第 N 章」。
12. **不要 `import 'package:xml/xml.dart'`**（v2.73.0）。`xml` 在本项目只是
    **间接依赖**（`pubspec.lock` 里 `dependency: transitive`），直接 import 会触发
    `depend_on_referenced_packages`，而 `flutter analyze` 默认 `--fatal-infos` 是开的
    → 门禁直接红；而 `pubspec.yaml` 归发布流程管（红线 2），不能随手加一行。
    需要解析 XML 时沿用 `xlsx_reader.dart` / `local_book_parser.dart` 的做法：
    **按标签名扫一遍的极简扫描器**，任何畸形输入都不抛到上层。
13. **`PdfRenderer` 不能并发用，`openPage/close` 必须成对**（v2.73.0）。
    同一个文档同时 `openPage` 两个页会抛异常，多个实例并发也容易在 native 崩溃。
    `PdfRenderPlugin` 的做法是「单线程 executor + `synchronized(renderLock)`」两层；
    `PdfRenderer` / `ParcelFileDescriptor` / `Page` 全部 `use` 或 `try-finally`。
    **文件描述符泄漏的后果是「这本 PDF 后面再也打不开」**（实测），
    所以别写「正常路径才 close」那种代码。
14. **PDF 选不中文字是设计边界**（v2.73.0）。正文是渲染出来的位图，没有文本层；
    滚动模式下的 `SelectableText` 只服务 TXT / EPUB。要在 PDF 上复制文字只能
    换「抽文本」的方案，而那需要引 pdfium / mupdf（硬约束不许），别在 issue 里
    当成 bug 修。
15. **PDF 的 `parse(bytes)` 在测试宿主上会早退**（v2.73.0）。它要把字节落成临时
    文件才能交给 `PdfRenderer`，而 `flutter test` 没有 `path_provider` 实现 ——
    解析器用 `FLUTTER_TEST` 早退（同 `LocalBookStore.isTestHost`）。所以 PDF 的
    单测一律走 `parseFile()` + 假 `PdfRendererBridge`，别在 widget 测试里等真文件。
16. **内置书源的选择器会随站点改版失效 —— 改之前必须 `curl` 真实页面**
    （v2.73.0）。`example_sources.dart` 里每条规则旁边都写了「这条对应页面里的
    什么结构」，改规则时按同一套位置重新抓一遍、用 `python + bs4` 点数命中条数，
    不要凭印象改。踩过的具体坑：
    - 维基文库搜索 URL **必须带 `fulltext=1`**：不带时关键词恰好等于某个页面
      标题，MediaWiki 会 302 直接跳到那个页面，我们拿到的是图书页而不是结果
      列表 —— 表现是「搜得到却显示 0 条」。
    - 正文容器 **不能只写 `.mw-parser-output`**：页顶还有一个只带这个 class 的
      指示器 div，`querySelector` 先命中它，正文取出来是空的。要写
      `div.mw-content-ltr.mw-parser-output`。
    - 本机 `curl`（schannel）抓 `zh.wikisource.org` 会报
      `SEC_UNTRUSTED_ROOT`，只能 `-k`；部分书名（如「史記」）会被中间设备
      直接 403。抓页失败先分清「站点挂了」和「本机网络拦了」，别急着改规则。
17. **MOBI 没解析 NCX，章节标题是启发式**（v2.74.0）。目录在本批是「`<mbp:pagebreak>`
    \+ 每段第一个 `<hN>`」猜出来的，不是原书 INDX 记录里的真目录 —— 所以
    「章名和原书不完全一致」「某些书按段切得太碎」都是已知行为，不是 bug。
    要改准只能实现 INDX 解析（索引压缩 + 二进制偏移），代价很高；改启发式之前
    先用真书（`docs` 里没有样本，自己用 `gen_mobi.py` 那套语法造）跑一遍。
    同一批里还踩过/要记住两条 MOBI 细节：
    - **记录尾部 trailing entry 必须先剥再解压**（`extraDataFlags` 的置位数就是
      条数，长度是末尾的反向变长整数）。不剥就是「前几章正常、最后几个字是乱码」，
      极难查。
    - **cp1252 不能用 latin1 解**：0x80–0x9F 是弯引号 / 破折号 / 省略号 / €，
      latin1 会解成 C1 控制字符，正文看上去像坏了，其实只是编码表错了。
18. **网络书源的编码判定：严格 UTF-8 必须排在「声明 gbk」之前**（v2.75.0）。
    书源的 `charset` 字段与站点的 `<meta>` / `content-type` 都**只是提示**，
    抄错的比例很高（改版只改输出不改声明）。踩过的具体形态：
    - **声明 gbk、实际 utf-8**：按提示硬解 GBK 会得到一整页生僻字，而且
      `replacementRatio` 很低（GBK 码表几乎能解一切双字节），错误**不会**被
      「乱码比例」兜住 —— 只能靠「严格 UTF-8 能不能解通」挡住。反过来的
      （声明 utf-8 实际 GBK）由严格解码必然失败接住。
    - **响应头 charset 优先于书源声明**：`content-type: text/html; charset=gbk`
      是站点这次响应自己说的，比书源作者写的准。两条提示都错时自动判定纠正。
    - **引擎上的 `lastDecodeWarning` / `lastDecodeEncoding` 只记最近一次抓取**：
      多页抓取（正文分页、目录分页）必须**每页抓完就当场收下**，否则后一页成功
      就把前一页的告警盖掉了（`book_content_service` / `book_detail_service`
      都按这个写法）。别在循环外面读一次就当整章的结果。
    - **`WebViewController` 在 `flutter test` 里构造即抛**，所以 v2.75.0 把引擎的
      controller 改成**懒建**（`fetchHtml` 只走 Dio）。想在单测里验编码，构造
      `WebViewRuleEngine(dio: Dio()..httpClientAdapter = 假适配器)` 就行，
      不要为了测一行字节去开 WebView。
    - GBK 字节**只能写字面量**（`[0xC4,0xE3,0xBA,0xC3]`）：Dart 没有 GBK 编码器，
      「源码写中文再 encode」这条路本身就不存在。
    - **「疑似 GBK」不能在 UI 上显示成「仍有乱码」**：自动纠正成功是好消息，
      两条告警必须分开压成小字（`kDecodeGbkGuessWarning` → 「编码：GBK」，
      `kDecodeGarbledWarning` → 「编码：GBK（仍有乱码）」）。2026-11-23 实机第一次
      就是把两句合成一句，GBK 页面明明正常显示、小字却写着「仍有乱码」。
    - **`normalizeUrl` 会把同站的 `http` 升级成 `https`**（去重与重定向口径需要），
      所以拿本地 HTTP 服务做实测时 baseUrl 不能与被请求 URL 同 host，否则请求被
      改成 https 直接 `HandshakeException`。
19. **选择器语法三条反直觉的点（v2.77.0，都踩过）**：
    - **`!N` 是「排除」，不是「取第 N 个」**。legado 源码里 `.` 才是选择
      （`split == '.'` → 逐个 add），`!` 是把这些下标置空再 `removeAll`。
      `class.grid@tag.tr!0` 的意思是「除第一行之外的所有 tr」，写成「取第一个」
      会让搜索列表只剩一行。
    - **最后一段 `@某词` 是取值名，不是选择器**。`@content` 是取 `content` 属性
      （`getResultLast` 的 `else` 分支 = `element.attr(name)`）。所以
      `[property=og:novel:category]@content` 能取到值，而
      `class.txt-list@li` 这种「想取 li」的写法在 legado 里其实拿不到东西
      （`attr("li")` 恒空）—— 本版把**结构标签名**当链式段处理（见
      `kLegadoChainTags`），只多跑通、不会弄坏。反过来 `title` / `style` /
      `value` 这些**不能**进那张表：它们作属性名远比作标签名常见。
    - **`##正则##替换###` 尾巴多一个 `##` 是「只替换第一个」**（legado
      `rule.split("##")` 的第 4 段 → `replaceFirst`）。按全局替换处理会把
      `#` / `##` 拼进 URL 尾巴 —— 语料里用 `###` 结尾的规则很多，而且大半是
      在改 URL。
    - 另外：`@get:{x}`（读 `java.put` 的变量）**明确不支持**，解析器报 `js`
      （算「需要 JS」）。`text.xxx` 与 `%%` **v2.78.0 起已支持**（见下一条）。
      绝不「当 CSS 硬跑」—— 那只会静默返回空值。

20. **`text.` 与 `%%` 的语义是查 legado 源码定的，别凭直觉改**（v2.78.0）：
    - `%%` 是**按行交错**：`for (i in results[0].indices) for (temp in results) if (i < temp.size) add(temp[i])`
      —— 外层长度是**第一支**，后面的支更长时多出来的行被丢掉。当成 `&&` 那样
      `addAll` 会把「目录左右两栏」排成「左栏全部、再右栏全部」，整本目录顺序全错。
    - `%%` 与 `&&` 同时出现时，legado `RuleAnalyzer.splitRule("&&","||","%%")` 取
      **先出现**的那个当分隔符（`elementsType`），本版照抄。
    - `text.xxx` 筛的是**自身文字**（jsoup `ownText`），不是子树 text；needle 只取
      第一个 `.` 之前那段（legado 是 `beforeRule.split(".")[1]`）。
    - `text.` 作为**链式段**（`class.a@text.作者`）同样生效，不再整条判死 ——
      v2.77.0 把它当「不支持」的断言已按契约变更加注释改写。

21. **WebView 载页不能死等 `onPageFinished`，JS 字段的 `result` 也不能先转绝对**（v2.78.0）：
    - **死等 `onPageFinished` 会被真实书站拖死**：它要等**全部子资源**（外链 jQuery、
      封面图、统计脚本）。实机实测：阅友小说 / 零零小说的搜索页都因此报
      「页面在 8 秒内没有加载完成」。现在的做法是轮询 `document.readyState`：
      `complete` 立刻放行；2.5 秒后是 `interactive` 也放行（我们只要 DOM）。
    - **轮询必须认「哪一页」**：`loadHtmlString` 的 Future 在平台调用返回时就完成，
      新文档还没 commit —— 直接读 `document.readyState` 可能读到**上一页**
      （尤其是超时后那张空白页）的 `complete`。所以每次载页注入
      `<meta name="amotv-load" content="<token>">`，标记对不上就继续等。
    - **JS 字段的 `result` 不做相对转绝对**：语料里 `h2@a@href@js:'https://x'+result`
      期望 result 是 `/book/123/`；先转绝对再拼会得到 `https://xhttps://m…`。
    - **同步死循环没法打断**：`while(true)` 会把渲染线程占死，超时后
      `loadHtmlString('')` 排不进去，整个 WebView（全 App 共用一个）从此不可用，
      只能重启 App。所以死循环在**解析阶段**就拦（`hasDeadLoop`），不要幻想
      「超时 + 空白页」能救回来。
    - **裸表达式脚本**（`'https://m.x'+result`、`result.match(...)[1]`）要用
      `eval` 取完成值；`new Function` 会把它们当语句丢掉、返回 undefined。

22. **legado 的「地址 + 请求选项」四条硬约定**（v2.79.0，I4 批，都踩过）：
    - **切分点是最后一个 `,{`，而且必须整段能 jsonDecode**。地址本身可能带逗号 /
      花括号；选项里也可能有 JS（`@js:url=baseUrl+"…,{'method':'GET'}"`，单引号）。
      做法是逐个 `,{` 往后试、取最后一个能解成对象的；一个都解不出就**退回整串
      当地址 + warning**（不报错）—— 语料里 99 个源就是这种情况，报错只会让人
      以为源写坏了。
    - **整条地址是 `<js>` / `@js:` 时不要拆选项**：选项在脚本字符串里，拆了就切坏
      脚本。这类源本批仍判「跑不了」（只接了 `{{…}}` 表达式模板）。
    - **POST 的 content-type 不能只看 body 开头是不是 `{`**：显式 `content-type`
      优先；body 是合法 JSON 才算 `application/json`；半截 JSON 仍是表单串。
      GET 路径必须保持原样（`dio.get`、不塞 content-type），否则老源的请求形态
      全变。
    - **GBK 的 POST body 是能力边界，不是 bug**：Dart 没有 GBK 编码器（本地 TXT 那条
      路也只有一个**解码**码表）。body 里有中文 + charset 是 GBK 时明确报不支持；
      硬发 UTF-8 字节，站点按 GBK 解只回一个 200 的空结果页 —— 「搜得到但 0 条」
      比报错难查得多。**这条守卫依赖 body 里还能看见中文**：body 模板若像 URL
      一样做 URL 编码，`斗罗` 变成 `%E6%96%97%E7%BD%97`（纯 ASCII），守卫永远不
      触发，又回到它想避免的 0 条。所以 `resolveRequestField` 对 body 传
      `encodeKeyword: false`，URL 保持编码（2026-11-24 复核修的回归）。
    - **headers 合并要按小写键**：`{...source.headers, ...选项headers}` 只认完全同名，
      `Referer` / `referer` 会**两个都进** Dio，真正发出去哪个由底层折叠决定。
      统一走 `request_options.mergeHeaders`（小写键去重、选项优先、保留选项的大小写），
      搜索 / 详情 / 目录 / 正文 / 健康检测五处共用。
    - **翻页失败不该丢已拿到的结果**：第 2 页起「地址拼不出来 / 抓取失败 / 字段解析
      失败」一律 `break` 保留前面几页，并在分组上挂 `BookSearchGroup.warning`
      （搜索页分组标题下一行小字）。只有**第 1 页**失败才是整源失败 —— 以前第 2 页
      拼不出地址会整组判 unsupported，第 1 页的条目一起消失。
    - **验证页复核要与真实搜索同形**：POST 源用 GET 复核，拿到的是另一个页面
      （有的站 GET 直接回首页），会把「被拦」判成「可用」或反过来。
    - **本地 HTTP 假接口的 baseUrl 不能与被请求 URL 同 host**：`normalizeUrl` 会把
      同站 `http` 升级成 `https`（见坑 18 最后一条）。实测时 baseUrl 写
      `https://example.com`、请求写绝对 `http://10.0.2.2:8899/...`，两者不同 host
      才不会被升级。

23. **「字段相对节点」对 XPath 曾经是假的：`//x` 要补 `.` 才相对**（v2.79.0 实机 bug）：
    - `document.evaluate(query, node, …)` 的第二个参数只是**上下文节点**；规则以 `/`
      开头时 XPath 1.0 规定从**文档根**求值，上下文节点被忽略。于是字段规则里的 `//dt`
      在**每一行**都取到文档里第一个 `dt` —— 「字段相对节点」这条契约对绝对 XPath 不成立。
    - 用户可见表现（真机《闪光的哈萨维》，57 章）：章名规则写成「卷名 + 章名」
      （`//dt[@class='vcss']/text()&&tag.a@text`），结果**每一章都变成「第一卷 琪琪 /
      第一卷 休息室 …」**——第一卷的卷名被刷到全部 57 章上。为什么中间有个空格：`&&`
      两支按 `\n` 拼，`_cleanLine` 把换行压成空格，所以看着像「卷名 空格 章名」。
    - 修法：`js_builder._specMap(v, relative: true)` 在**字段位置**（含链式段 / 回退链 /
      `&&` 与 `%%` 分支）把 `//x` 补成 `.//x`、`/x` 补成 `./x`；**列表规则不补**（它本来
      就该整页查）。带括号的整段表达式 `(//div)[1]` 不补（补了是语法错误 `.(//div)`），
      作者写括号时通常就是要「整页第一个」。单测 `book_rule_js_builder_test` 钉住四种形态。
    - **例外：容器本身是整篇文档时不补**（2026-11-24 复核补的）：详情页拿
      `@css:body` 当容器（没有列表概念），`//meta[@property="og:image"]/@content`
      这类取封面 / 作者的规则里，meta 在 `<head>`、不在 body 里 —— 补成 `.//meta`
      就永远取不到。判据在 `js_builder._fieldsAreRelative`：`body` / `html` /
      空选择器 / `self` 保持绝对，其它选择器照旧相对化。单测同时钉住
      「`@css:body` + `//meta` 仍绝对」与「列表节点里的 `//dt` 仍相对」。
    - **有意的副作用**：把绝对 XPath 写在字段位置的源，以前每行拿到同一个值（看着像能用、
      其实是错数据），现在取不到（null）。按本模块契约这是修正，不是退化。
    - **分卷的卷名与卷容器必须同源对齐**：`_loadVolumes` 以前是两次 `queryFields`（先卷名、
      再每卷 `@html`），两列只能靠下标对齐；现在合成**一次** `queryFieldMap`（`name` +
      `html` 两列出自同一批节点），对齐由构造保证、还少载一次页面。卷名取不到时用
      「第 N 卷」占位，**绝不把第一条卷名刷到所有卷上**。
    - 复现/验证方法（可重跑）：宿主机起三卷 57 章的分卷页（`dt.vcss` 卷名 + `dd > a` 章节）
      + `adb reverse tcp:8080 tcp:8080`，导一条 `toc.volume` 源与一条「平铺 + `//dt` 章名」
      源；回退修法时平铺源逐条「第一卷 XXX」，恢复后为「琪琪 / 休息室 / …」。

24. **Android 11 起读不到别的 App 的 `Android/data`（含 `MANAGE_EXTERNAL_STORAGE`）**
    （v2.80.0，本地缓存视频踩到的第一道墙）：`Android/data/tv.danmaku.bili/download`
    是 B 站客户端缓存视频的默认位置，但
    - 系统对第三方 App **一律**屏蔽 `Android/data` 下的内容，`MANAGE_EXTERNAL_STORAGE`
      （「所有文件访问」）也**不例外**（官方文档明确把 `Android/data` 排除在外）；
    - `ACTION_OPEN_DOCUMENT_TREE` 也**不允许**把 `Android/data` 选成根；`Download/`
      根本身同样不能选（DocumentsUI 会直接显示「Can't use this folder」+ 只能新建子目录）。
    
    所以现实路径只有：① 把整个 `download` 目录复制到 `Download/<子目录>/` 再选那个
    子目录；② 电脑上 `adb pull` 出来再拷进手机。**不要为此加任何权限**（加了也没用，
    还会让用户看到一个永远不会生效的授权弹窗）——空态文案必须把这条前提写清楚。
    顺带的两条：
    - `contentResolver.takePersistableUriPermission` 拿到的读权限**跨进程重启有效**
      （实测 `am force-stop` 后重开仍能播），这是「不用每次重选目录」的全部依据；
      换目录时要把旧 URI `release` 掉（持久化权限有配额）。
    - **`content://` 必须让 `DashExoPlayer.isLocalUri` 认**：不认就落到
      `DefaultHttpDataSource`，它对 `content:` 直接报 `Unsupported uri scheme`。
      `DefaultDataSource` 内部本来就能分派到 `ContentDataSource`，所以播放链路一行
      不用改，只需要这一个分支（别去自己 new `ContentDataSource`，那样 `file:` 又得
      再来一份）。

    **删除（v2.81.0，踩在同一个目录上）**：

    - **SAF 授权默认只读，删文件要重新授权**：v2.80.0 的 `pickDir` 只请求
      `FLAG_GRANT_READ_URI_PERMISSION`、`takePersistableUriPermission` 只传 READ。
      写权限**只能**在选目录那一刻一起拿（事后补不了），所以 v2.81.0 的 `pickDir`
      同时要 WRITE 并持久化 `READ|WRITE`。只授了读的目录上 `deleteDocument` 会抛
      `SecurityException` → 回 `NO_WRITE_PERMISSION`，页面提示「这个目录当初只授了
      只读权限，请重新选择目录（会请求写入权限）」，**不能**显示成已删除。
      provider 只给读（云盘 / 只读卡）时降级成只读持久化：还能扫能播，只是删不了。
      > 实测备注（2026-12，模拟器 API 35）：用 v2.80.0 只授读的旧授权 **仍然删得掉**
      > —— 那台机器上 DocumentsUI 的持久化授权实际带了写。所以这条不是「必然复现」的
      > 现象，代码按最坏情况处理（抛了就如实报），别拿「旧授权也能删」当契约。
    - **删除必须在扫描白名单内**：通道是公开的、URI 可以被构造，原生侧维护
      `allowedDeleteUris`（扫描 / 播种见过的 `c_<cid>` 与 avid 目录），不在名单里的
      直接回 `NOT_ALLOWED`。注意**白名单是内存的**：App 重启后页面用的是
      `last_scan` 缓存，名单是空的。
      **v2.83.0 起改成「删除前播种」，不再靠重扫补建**：页面进页面 / 删除前调
      `seedAllowedDeleteUris(dirUris)`，把 `last_scan` 里每条的 `entryDirUri` /
      `groupDirUri` 一次性塞给原生（纯内存、一次通道调用）。重新扫描（`scan`）仍然
      会**整体替换**白名单；播种只**累加**，但换了目录树会先清空（白名单只服务一棵树）。
      `deleteEntries` 里那条「不在白名单 → `scanTree` 补建」**保留兜底**（v2.81.0
      的路径），正常路径不会走到；logcat 用 `adb logcat -s bili_cache` 看：
      - `白名单播种 N 条`：播种成功（N=0 表示这份列表已经播过，属正常）；
      - `触发补扫`：走兜底了（**不该经常出现**，出现就意味着这次删除会慢一整次扫描）；
      - `删除完成：目标 X 个，成功 Y，失败 Z，释放 B 字节`：每次删除一行。
      > 实测（2026-12-14，模拟器 `bili_test`，26 条缓存 / 51 个可删 URI）：
      > force-stop 冷启动后进页面 → `白名单播种 51 条`、**没有** `扫描重建白名单` /
      > `触发补扫`；删一集从点确认到 `删除完成` **728 ms**（原生段 435 ms）。
      > 对照：同样的 26 条缓存 `重新扫描` 一次要 ~2.6 s —— 这正是 v2.81.0 首次删除
      > 之前要白等的那段（用户报的「删一个视频要加载很久」）。
      > **播种不降低安全性**：原生只收 `content://` + 树内 document URI、只服务
      > 同一棵树，SAF 写权限仍由 provider 判（抛 `SecurityException` →
      > `NO_WRITE_PERMISSION`）。这次实测还复现了只读授权的失败路径：v2.80.0 留下的
      > 授权在这台机器上**确实只读**，删除逐条回 `NO_WRITE_PERMISSION`
      > （`Permission Denial: ... requires android.permission.MANAGE_DOCUMENTS`），
      > 重新「选择缓存目录」授一次写权限后立刻能删 —— 所以 v2.81.0 那条「旧授权也能删」
      > 的实测备注只是那台机器当时的状态，别当契约。
    - **先递归删子项、再删目录**：`deleteDocument` 对目录的支持看 provider
      （`ExternalStorageProvider` 会递归，别的可能直接失败）。顺序反了就是
      「目录非空」→ 失败。深度上限 4、单目录 3000 个文档，超了回 `PARTIAL`
      （已经删掉的那部分如实算释放量，不假装没动）。
    - **多选删除一次通道调用传全部目录**（v2.83.0）：逐集调用就是 N 次跨线程往返
      + N 次原生队列排队，而且「删了几集」要自己拼。`deleteDirs(List)` 一次传完，
      原生在同一个 worker 上顺着删；成功的目录由 Dart 侧按「目标 − 硬失败」推出
      （`PARTIAL` 算已删，条目要从列表摘掉，否则点进去必然打不开）。
    - **`COLUMN_SIZE` 先取后删**：删完就 query 不到了；部分 provider 返回 -1，
      那种按 0 计（宁少报释放量，不瞎猜）。
    - 删除入口只挂在列表项上，且只在条目带 `entryDirUri` / `groupDirUri` 时出现；
      老 `last_scan` 没有这两个字段 → 入口隐藏（不是给一个点了必然失败的按钮）。
25. **规则源取流只能靠原生 WebView 的请求拦截，`webview_flutter` 做不到**（N2 实测）：
    - `RuleStreamSnifferPlugin.kt` 用的是 `WebViewClient.shouldInterceptRequest`
      —— 这是「抓住页面自己发出的 `.m3u8` / `.mp4` 请求」的唯一可靠手段；
      `webview_flutter` 的 Dart API 没有对应回调，也做不了 document-start 注入，
      所以**别想着用现有依赖替换这个插件**。
    - **http 站点的播放页会被 Android 的明文策略直接拦掉**（targetSdk 28+ 默认
      `usesCleartextTraffic=false`）：Dart 的 dio 走裸 socket 不受影响（搜索 / 详情
      能成），但 WebView 主文档加载会立刻回 `ERR_CLEARTEXT_NOT_PERMITTED`，Dart 侧
      只看到 `NETWORK`（「网络错误」）。实测证据：`adb logcat` 里插件打的
      `主文档加载失败 ... code=-10 desc=net::ERR_CLEARTEXT_NOT_PERMITTED`。
      **正式包没有开这个开关**（不给全 App 降级），所以**规则源的播放页必须是
      https**；本地 mock 实测时只在 `src/debug/AndroidManifest.xml` 临时加
      `android:usesCleartextTraffic="true"`，测完还原。
    - 嗅探命中的那一刻，**页面自己的请求和播放器的请求会各打一次**媒体地址
      （日志里同一条 `/media/epX.mp4` 出现两次是正常的，不是重复播放）。
    - 别把 HLS 的 `.ts` 分片当候选（命中它只会拿到第一片）；插件只认
      `.m3u8` / `.mp4` / `.m4v` / `.flv` 与 `mpegurl` / `video/mp4` 响应类型。
    - 宿主机自建 mock 时**必须用多线程 HTTP 服务**：嗅探命中后会 `about:blank`
      掐断页面，那条半开连接会把单线程服务器的下一请求挡住，实测播放要等 60 秒
      才起播（`socketserver.ThreadingTCPServer` 后立刻正常）。

26. **「重嗅成功」不等于「播得了」：外部流恢复必须按步数走，不能只看嗅探返回值**（O2 实测）：
    - 页面里的 `<video src="…/ep1.mp4">` 还在时，重嗅**每次都能成功**返回同一个
      地址；如果媒体本身 404，播放器会再报一次错。用「本集已重试过一次」的布尔
      会在第二次报错直接落终局，**永远走不到跨源**。现在用 `_extRecoverStage`
      （0 未试 / 1 已重嗅 / 2 已跨源）：重嗅成功但播放再报错时，下一次错误接着
      跨源；只有 `onPrepared`（真的起播）才清零。
    - 跨源匹配**宁可不切也不乱配**：集名先归一（全角 / 中文数字 / 装饰），
      「归一相等 → 集号相等 → 包含」三级都匹配不到就返回 null；只按「搜索结果
      第一条」直接换源会在同站多部剧之间串集。
    - 自动同步**不要放在 initState 立刻跑**：它和信箱 / 关注同步抢启动网络；
      挂在 `playlist_page` 的 8 秒延迟块里，配合「无 URL 不联网 + 24 小时节流 +
      失败只留 debugPrint」，启动期不会因为索引站挂了而弹窗。

27. **上真机验证前先分清「Dart 的网络」和「平台的网络」**（O2 实测，校园网环境）：
    - Dart 的 `HttpClient` / `dio` 用自己的根证书集，**不读 Android 的
      `network_security_config`、也不读用户装的 CA**。这台机器出口被校园网 TLS
      中间人代理拦过（链上是 `Scholar Root CA v1`）：`api.bilibili.com` 与几个
      番剧站都正常，但 `raw.githubusercontent.com` 在 App 里必定
      `HandshakeException`。给调试包加 `@raw/proxy_ca` 信任 **也不能救 Dart**
      （WebView / ExoPlayer 走平台 TLS，能被它救）。
    - 所以「自动同步拉不到索引」不等于代码坏了：先在宿主机用
      `VideoRuleIndexService(dio: <信任证书的 Dio>).fetchIndex(kDefaultVideoRuleIndexUrl)`
      验一遍（O2 实测 `新增 13 / 更新 0 / 跳过 0 / 失败 0`，共 13 条规则），
      再用 `adb reverse` + 本地 HTTP 镜像把**同一份真实索引 / 规则文件**喂给真机，
      证明导入、搜索、详情、播放四段都通。
    - `flutter test` 会把测试体内创建的 `HttpClient` 换成「一律 400」的 mock
      （防测试联网），探针要在 `TestWidgetsFlutterBinding.ensureInitialized()`
      **之前**把 `HttpClient` 建好。
    - Kazumi 规则的 XPath 是**标准 XPath 1.0**（`xpath_selector_html_parser`），
      大量规则用了 `text()` / 轴（`parent::` `following-sibling::` `preceding-sibling::`）/
      联合 `|` / `contains(text(),…)`。v2.88.0（S 批）补齐了谓词 `text()='v'`、
      三种轴 + `child::`、联合 `|`（按文档顺序合并去重）；`contains(text(),…)` /
      `following::` / `ancestor::` / `descendant::` / `@*` 仍静态判「不支持」。
      DM84 的 `chapterResult` 正是靠这批补齐跑通（3 条线路 / 2018 集）；
      该站播放页 iframe 在模拟器上因 TLS 握手 -202 嗅探超时，属于站点 / 证书环境问题
      （见第 8 节 v2.88.0 的实测记录）。

28. **全屏底栏 8 格被既有测试钉死，选集入口只能走「更多」**（Q 批）：
    - `player_bottom_bar_items_test.dart` 钉着全屏底栏 **8 格**：倍速 / 清晰度 /
      听视频 / 字幕 / 弹幕 / 评论 / 下载 / 更多。Q 批的「选集」不能塞第 9 格，
      只能从「更多」菜单 →「选集」（`player-more-episodes`）打开全屏右侧抽屉并切到
      选集页签；「评论」键（`player-comments-button`）打开同一个抽屉的评论页签。
    - 抽屉只在全屏（横屏）态出现，非全屏（竖屏 / 横屏置顶）的布局与弹层一个像素都
      不能变；返回键先关抽屉（仍留在全屏），再按一次才退全屏。
29. **评论区刷新失败保留旧数据只认「`reset=true` 且已有数据」**（Q 批）：
    - 触发条件 `hadData = _pinned.isNotEmpty || _roots.isNotEmpty` 且本次是
      `reset=true` 的第一页加载：失败时旧列表原样保留、不落整块 `AppErrorView`，
      只在列表顶部挂 banner「刷新失败，已保留当前内容」+「重试」（重试即再走一次
      `_loadMain(reset: true)`，再失败 banner 仍在，成功清空并整体替换列表）。
    - **首次加载失败（没有数据）行为不变**：仍走 `_error` 整块错误态 + 重试；
      翻页失败仍走脚部「加载失败，点击重试」+ SnackBar。别把三者混成一条路径。
30. **规则源 m3u8 只能按本地相对文件改写，DRM / BYTERANGE 直接拒绝**（v2.89.0，T 批）：
    - `rewriteM3u8Local` 把分片行换成 `seg_00000.ts…`、把 `#EXT-X-KEY` 的
      `URI=…` 换成 `URI="key.bin"`；**`#EXT-X-BYTERANGE` 行必须去掉**（本版按
      整片下载，不做字节区间），并且服务层遇到带 `#EXT-X-BYTERANGE` 的播放列表
      **直接报不支持**（解析出 `hasByteRange` 就拒，避免下出来播不了）。
    - `METHOD=SAMPLE-AES` / `SAMPLE-AES-CTR` / `SAMPLE-AES-CENC` 等 DRM 类、
      `EXT-X-MAP`（fMP4 分片）、多密钥一律**明确返回不支持**，不要静默当普通
      分片下。
    - **切集后下载必须用当前实际在播的流**：`ExternalStream.url` 是进入播放页时
      首集的地址，`_switchExternalEpisode` 只在 `setDataSource` 传新地址、不改
      `ExternalStream`；拿 `ext.url` 会把第 1 集的流下成第 2 集的文件（模拟器
      实测踩到：ep2 下成了 ep1 的 m3u8）。播放页用 `_extPlayUrl` /
      `_extPlayFormat` / `_extPlayHeaders`（每次 `_playExternalStream` 更新）。
    - 本地 `file://` 的 `index.m3u8` 走 `format: 'hls'`，原生
      `DashExoPlayer.isLocalUri` 认 `file:` → 本地数据源 + `HlsMediaSource`，
      模拟器断网实测能播（见第 8 节 v2.89.0）。

---

## 7. 测试与门禁

- 测试目录：`app/test/`，共 **308** 个 `*_test.dart`（O1 加
  `video_rule_bundle_loader_test` / `video_rule_index_service_test`；v2.80.0 加 `bili_cache_parse_test` /
  `bili_cache_service_test` / `bili_cache_page_test` / `player_local_media_test`；
  N1 加 `video_rule_test` / `video_rule_store_test` / `rule_stream_resolver_test` /
  `bili_dash_player_test`；N2 加 `video_rule_service_test` / `rule_search_page_test` /
  `rule_detail_page_test` / `video_rule_page_test` / `player_external_stream_test`；
  P 批加 `danmaku_p_batch_test`；Q 批加 `player_fullscreen_drawer_test` /
  `comment_refresh_banner_test`；S 批加 `video_rule_history_store_test` /
  `video_rule_history_page_test`；T 批加 `rule_download_service_test`；
  **U 批加 `video_rule_json_test`**；**V 批加 `video_rule_health_service_test`**；
  **X 批加 `rule_download_queue_test`**；Y 批在这几份文件追加（未新增文件）；
  **AB 批加 `dandan_api_test` / `danmaku_source_filter_test` / `player_dandan_match_test`**；
  **AC 批加 `bgm_api_test` / `bgm_match_store_test` / `bangumi_comments_view_test` / `player_bgm_comments_test`**）；
  `test/live_danmaku_fakes.dart` 与 `test/mobi_test_builder.dart` 是辅助文件（没有
  `main()`；后者文件名不匹配 `*_test.dart`，门禁根本不会把它当测试文件）。
  - **X 批顺手修的既有偶发假红**（断言未动）：`player_seek_preview_test.dart` 的
    `_SeekDrag.toX` 之前调 `_settleFrames(tester)`（不轮询），并行跑全量时雪碧图
    解码晚到会报 `Found 0 widgets with key 'seek-preview-thumb'`（单跑必过）；
    改为 `_settleFrames(tester, until: find.byKey(_kThumb), maxRounds: 10)`，与
    同文件 `_VideoSwipe.by` 的「轮询到条件成立」同一套做法。
- 当前基线：**308 个文件、7 批、通过用例数见下**（AC 批全量实跑，2026-12-18）：

| 项 | 结果 |
|----|------|
| `flutter analyze` | 0 issue（10–95s，冷启动更久；O1 本次 35s / 95s；R 批 14s；S 批 18s；T 批 20s；U 批 31s；V 批 19s；AB 批 47s；AC 批 77s） |
| `flutter test` 分批 | 7 批全部通过，合计 **4927** 个用例（**O1 内置规则包 / 远程索引 +37**；v2.76.0 是 4153，I2 批 +32，I3a 批 +53，I3b 批 +31，I4 批 +50，v2.79.0 分卷修复 +6，2026-11-24 复核修复 +11，v2.80.0 本地缓存视频 +58，v2.81.0 缓存删除 +25，v2.83.0 多选删除 / 白名单播种 +20，v2.84.0 备份 / 索引镜像 +65，N1 视频规则地基 +40，**N2 规则源搜索 / 选集 / 播放 +51**（含合集页入口 2 条），**O2 自动同步 / 跨源切换 +20**，**P 批弹幕同文合并 / 倍速联动 / 时间偏移 / 正则屏蔽 / 楼中楼折叠**，**Q 批全屏右侧抽屉 / 评论刷新失败 banner**，**R 批镜像回退 / 一键同步 / 失败可见 / 升级重植 +13**，**S 批 XPath 补齐 / 规则源历史 +20**，**T 批规则源离线下载 +25**（`rule_download_service_test` 17 + `player_external_stream_test` +4 + `video_rule_page_test` +4），**U 批 API 模式规则 +27**（`video_rule_json_test` 6 + `video_rule_test` +5 + `video_rule_service_test` +12 + `rule_search_page_test` +2 + `video_rule_page_test` +2），**V 批健康检查 / 规则编辑 / 换源无候选 +19**（`video_rule_health_service_test` 10 + `video_rule_page_test` +6 + `rule_search_page_test` +2 + `player_external_stream_test` +1），**X 批批量下载队列 / 健康检查关键词 / 规则导出导入 +23**（`rule_download_queue_test` 7 + `rule_detail_page_test` +3 + `video_rule_health_service_test` +4 + `video_rule_page_test` +9），**Y 批队列持久化 / 失败重试 / 嗅探多候选 +14**（`rule_download_queue_test` +4 + `rule_stream_resolver_test` +6 + `rule_detail_page_test` +4），**AB 批弹弹play 弹幕源 +46**（`dandan_api_test` 22 + `danmaku_source_filter_test` 11 + `player_dandan_match_test` 6 + `player_external_stream_test` +2 + `manage_panel_test` +5）；**AC 批 Bangumi 评论多源 +27**（`bgm_api_test` 15 + `bgm_match_store_test` 4 + `bangumi_comments_view_test` 6 + `player_bgm_comments_test` 2）；基线按 2026-12-18 全量结果更新为 4927） |
| `flutter build apk --debug` | 通过（O1 本次 130s；R 批 69s；S 批 82s；T 批 97s；U 批 117s；V 批 109s；AB 批 146s；AC 批 243s） |

- 原生 Kotlin 单测（`app/android/app/src/test/kotlin/...`，纯 JVM）：
  `./gradlew :app:testDebugUnitTest`。当前两组：`RecoverableSourceErrorTest`（错误码
  可恢复判定）+ N1 的 `StreamFormatHeadersTest` / `RuleStreamSniffTest`（流格式与
  按次请求头 / 嗅探 URL 与 JS 回调判定；Y 批加 `addSniffCandidate` /
  `sniffCollectWindowMs` / `buildSniffPayload` 多候选单测）。

- 分层策略：
  - **开发中**：`bash app/tools/gate.sh --quick test/你改的_test.dart`（analyze + 目标文件）
  - **提交前 / 发版前**：`bash app/tools/gate.sh`（全量 + 构建）
- `gate.sh` 的行为：每批 ≤45 个测试文件；批失败时先打印失败用例摘要（`[E]` 块：
  文件 / 用例名 / Expected·Actual / 堆栈，约 40 行），再把日志里解析出的失败测试文件
  逐个单跑复核——单跑通过打印「⚠️ 疑似偶发（单跑通过）」并视为该批通过继续，单跑仍失败
  打印「❌ 稳定失败」并 `GATE FAILED`，解析不出失败文件则按失败处理；`--no-retry` 关闭
  复核（失败即退出，只看摘要）；`GATE_TEST_JOBS=N` 可给 `flutter test` 加 `-j N`（CI 用）。
  最后一行 `GATE OK` 或 `GATE FAILED`；临时文件在 `mktemp -d` 里，`trap` 清理。
- CI：`.github/workflows/ci.yml`（push `main` / `pull_request`：Flutter 3.32.6 + Java 17 →
  `flutter pub get` → `bash app/tools/gate.sh --no-build`，即 analyze + 分批全量测试，
  不构建 APK；同分支旧运行会被 `concurrency` 取消）。
- **永远不要**：`flutter test -d <设备>`、在模拟器上跑 `integration_test`（会重装清数据）。

---

## 8. 版本变更记录（最近几个版本）

| 版本 | 主题 | 关键文件 |
|------|------|----------|
| v2.104.0 | **弹幕样式细化（AI 批）+ 选集页右滑评论区（AJ1 批）+ 规则搜索结果补封面/评分（AJ2 批）**。① **AI 批（弹幕样式）**：`models/danmaku_settings.dart` 加 `fontWeight`（100~900 步进 100，默认 600 = 原 w600；`kDanmakuFontWeightMin/Max/Step/Default`，归一化吸附百位再 clamp）、`colorEnabled`（默认 true 原色；false 统一白 `0xFFFFFFFF`）、`staySec`（1.0~6.0 步进 0.5，默认 3.5 = 原 `kDanmakuStaySec`；`kDanmakuStaySecMin/Max/Step/Default`、`normalizeStaySec`），`kDanmakuStaySec` / `kDanmakuTravelSec` 常量值未动；`widgets/danmaku_overlay.dart` 加 `danmakuFontWeightOf(int)`，`_spawn` 用设置的字重 / 颜色 / 停留（倍速联动 `staySec / _speedScale`），`didUpdateWidget` 字重进重算布局判据、设置变化走既有清屏重载，`DanmakuLanes(staySec:)` / `_lanes?.staySec` 更新；`widgets/danmaku_settings_sheet.dart`「外观」分区加 `danmaku-font-weight`（极细~黑体 + w 数字）、`danmaku-color-enabled`（彩色弹幕）、`danmaku-stay-sec`（顶/底停留时长），预览文字颜色 / 字重同步；测试 `test/danmaku_ai_batch_test.dart`（15 例）。② **AJ1 批（选集页右滑评论区）**：`pages/player_page.dart` 全屏抽屉 PageView 页序改 `[评论(0), 选集(1)]`（`_drawerPageOf` / `_drawerTabOfPage`）：选集页右滑到评论、评论页左滑回选集，初始页按 tab，评论页懒建保持（未访问不构建 `CommentListView`）；非全屏 `_showEpisodeSheet()` 改 `_EpisodeSheet` StatefulWidget（`showModalBottomSheet(isScrollControlled: true)`、高约屏高 65%、顶栏「评论 / 选集」页签 + 关闭 ×（样式共用 `_DrawerTabButton`）、双页 PageView `[评论懒建, 选集]` 初始页 1，选集页右滑到评论；选集列表逐项保留原样式；弹层内 `_commentSourceChoice` / `PageController` 自持不与全屏抽屉共享；点集 `Navigator.pop(i)` 后外层 `_switchToPage`；`_buildDrawerComments({source, onSourceChanged})` 加参数，全屏抽屉不传走原状态）；测试 `test/player_fullscreen_drawer_test.dart` 更新滑动方向、`test/player_episode_sheet_test.dart` 新增 3 例。③ **AJ2 批（规则搜索结果补封面/评分）**：`services/bgm_api.dart` 的 `BgmSubject` 加可选 `score / rank / eps / airDate`，`parseBgmSearch` 解析 large 字段，新增 `searchSubjectsLarge`（`?type=2&responseGroup=large&max_results=3`），旧 `searchSubjects` 不动；新增 `services/rule_meta_service.dart`（`RuleSearchMeta{cover, score, rank, eps, airDate, subjectId}`；`normalizeMetaTitle` 复用 `normalizeDanmakuTitle`、`pickBestBgmSubject`（归一相等 1.0，包含且短/长 ≥ 0.6，否则 null）、`RuleMetaService.lookup` 缓存 TTL 7 天 → 搜索 → 挑选 → 写缓存，失败静默 null、永不抛；`enrichTitles(titles, concurrency: 2, isCancelled, onResult)`；prefs `rule_meta:cache` 上限 500 按 `at` 旧淘汰）；`pages/rule_search_page.dart` 搜索完成后最多 40 个归一化去重标题异步渐进查询（token 取消、晚到丢弃；`metaService` 可注入），条目行有 cover 用 `CoverImage` 48×64 否则原占位，副信息「★ 8.2 · 全25话 · 2013-04」只拼存在字段（score 1 位小数、eps>0 全 N 话、airDate 前 7 位），都没有则回 host；测试 `test/rule_meta_service_test.dart`、`test/rule_search_page_test.dart` +7、`test/bgm_api_test.dart` +2。 | `models/danmaku_settings.dart`、`widgets/danmaku_overlay.dart`、`widgets/danmaku_settings_sheet.dart`、`pages/player_page.dart`、`services/bgm_api.dart`、`services/rule_meta_service.dart`（新增）、`pages/rule_search_page.dart`、`test/danmaku_ai_batch_test.dart`（新增）、`test/player_fullscreen_drawer_test.dart`、`test/player_episode_sheet_test.dart`（新增）、`test/rule_meta_service_test.dart`（新增）、`test/rule_search_page_test.dart`、`test/bgm_api_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.103.0 | **工程批：门禁失败摘要 + 失败测试文件单跑复核 + `--no-retry` + GitHub Actions CI**。① **`app/tools/gate.sh`**：批次失败时打印失败摘要（步骤名 + 失败用例摘要 + 日志尾部）；从日志解析失败测试文件逐个单跑复核 —— 单跑通过 → 「⚠️ 疑似偶发（单跑通过）」视为该批通过继续（计入用例数），仍失败 → 「❌ 稳定失败」+ 该文件摘要并 GATE FAILED；解析不出失败文件按失败处理；`--no-retry` 关闭复核（失败即只看摘要退出）；单跑复核超时 `GATE_RETRY_TIMEOUT` 默认 900s。② **`.github/workflows/ci.yml`**（新增）：push `main` / PR 跑 `gate.sh --no-build`。③ **`README.md`** 同步到 v2.102.0。 | `app/tools/gate.sh`、`.github/workflows/ci.yml`（新增）、`README.md`、`docs/DEV_CONTEXT.md` |
| v2.102.0 | **本地缓存多 P 进度分离（AH 批）：同一视频的多个分 P 不再共用播放进度**。① **`PlayerPage`**（`pages/player_page.dart`）：新增可选参数 `progressScope`（默认 null）；作用域非空时 `PlaybackProgress` 的键变成 `playback_progress:<bvid>#<scope>_<pageIndex>`（实现：`PlayerPage._progressBvid` 拼 `'$bvid#$scope'`，7 处读写 / 清除 / 远程补查在途 key 全部同口径）；为 null 时行为不变、键格式仍是 `playback_progress:<bvid>_<pageIndex>`。② **本地缓存页**（`pages/bili_cache_page.dart`）：打开播放页时传 `progressScope: entry.cid > 0 ? '${entry.cid}' : entry.dirName`，这样同一视频的多个分 P（同一个 bvid）进度彼此隔离（之前共用）。只隔离 `PlaybackProgress`；`LastEpisodeStore` / B 站历史写入保持原逻辑。 | `pages/player_page.dart`、`pages/bili_cache_page.dart`、`docs/DEV_CONTEXT.md` |
| v2.101.0 | **规则源外部流自动匹配弹幕（AG 批）：起播后按作品标题搜 B 站同名视频，高置信度才挂弹幕**。① **设置**（`models/danmaku_settings.dart`）：加 `autoMatchDanmaku`（默认 true，缺字段 / 脏值回默认开，`toJson` / `fromJson` / `copyWith` / `==` / `toString` 全覆盖）；`widgets/danmaku_settings_sheet.dart` 播放分区加「自动匹配弹幕（规则源）」开关（key `danmaku-auto-match`，副标题「用作品标题在 B 站搜同名视频取弹幕；配不准时不会应用，可手动匹配」）；面板里把它打开时宿主立即补试一次（`s.autoMatchDanmaku && !old.autoMatchDanmaku` → `_maybeAutoMatchExternalDanmaku()`）。② **归一化 / 打分 / 自动匹配**（`services/bili_danmaku_match.dart`）：`normalizeDanmakuTitle`（全角转半角 / 小写 / 去「第 N 季 / 期 / 部 / 话 / 集」「Season N」「全集」「完结」「官方」「完整版」「高清」等装饰与标点，只留中英文数字；空 / 全装饰回空串）、`biliVideoTitleScore`（归一相等 1.0；一方包含另一方且长度比 ≥ `kBiliDmTitleMinLengthRatio = 0.6` 取该比；否则 0）、`pickBestBiliVideoForDanmaku`（跳过空 `bvid` / 空标题，低于 `kBiliDmTitleMatchMinScore = 0.6` 不算，同分取 `playCount` 高）；`BiliDanmakuMatchService.autoMatch({workTitle, episodeIndex})`：`searchVideo` 最多 2 次（结果为空且归一化短标题不同再试）→ 挑选（没高置信度命中 → `empty`）→ `fetchVideoMeta(bvid)` 取 cid / pages（多 P 且 `episodeIndex` 合法用 `pages[episodeIndex].cid` 与 `part`，越界 / 单 P 回退主 cid）→ `fetchDanmaku(cid)`；永不抛，返回 `BiliAutoMatch{episodeCid, comments, subjectTitle, episodeTitle, bvid, seasonId=0, score}`；`BiliDanmakuMatch` 加可选 `bvid`（v2.100.0 / AF 批：`searchVideo` 回退的视频条目 `seasonId=0` 靠它保存 / 读回，非空才序列化）。③ **播放页接线**（`pages/player_page.dart`）：外部流起播后（`_extPlayStarted = true`）/ 弹幕设置读到（含超时回默认）后 / 打开开关时调 `_maybeAutoMatchExternalDanmaku()`；条件 = 外部流 + 已起播 + 设置已读 + 开关开 + 本集未尝试过（`_extAutoDanmakuTried`，切集 / 切源复位）+ 当前集缓存空 + 标题非空 + prefs 无 `dandan:match` / `bili_dm_match` 映射；成功写 `_danmakuCache` + `_danmaku`、打开弹幕显示、存 `bili_dm_match`（`ext:<episodeUrl>`，带 `bvid`）、SnackBar「已自动匹配弹幕（来自 B 站 · <标题>）」；失败静默只 `debugPrint`；每集只自动尝试一次；每次 await 回来复核 mediaKey / 开关 / 缓存防覆盖。**外部流切集 / 切源时清共享的 `_danmakuCache[_currentCid]` 槽位**（原来多集外部流切集会串上一集弹幕）。④ **测试**：+13 例（`bili_danmaku_match_test` +9：归一化 / 打分与挑选 / 同分取 `playCount` / autoMatch 正常链路 / 多 P 取 `pages[i].cid` 与越界回退 / 无高置信度不取 meta / 空结果最多搜 2 次 / 空弹幕与异常可读且不抛 / `autoMatchDanmaku` 默认与序列化；`player_external_stream_test` +4：默认开启自动匹配挂弹幕 + 存映射 + 提示 / 开关关不搜不挂 / 已有 `bili_dm_match` 映射不搜按映射命中 / 切集各自动匹配一次且切回按映射命中；`player_bgm_comments_test` 仅把准备数据改成关自动匹配以免触发 B 站请求） | `models/danmaku_settings.dart`、`widgets/danmaku_settings_sheet.dart`、`services/bili_danmaku_match.dart`、`pages/player_page.dart`、`test/bili_danmaku_match_test.dart`、`test/player_external_stream_test.dart`、`test/player_bgm_comments_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.99.0 | **B 站按标题匹配弹幕源（AD 批）：不需要凭据的第二个弹幕源 + 手动匹配 + 映射记忆**。① **新服务 `services/bili_danmaku_match.dart`**：只调用既有 `BiliApi`（红线文件不改）—— `searchSubjects(keyword)` 调 `searchMedia` 的 `media_bangumi` + `media_ft` 合并按 seasonId 去重（单边失败不阻塞另一边，两边都失败才回错误）、`fetchEpisodes(seasonId:)` 调 `fetchPgcSeason` 映射 `BiliDmEpisode{cid, title, index}`（过滤 cid<=0，标题 `title · longTitle`，空则「第 N 集」）、`fetchComments(cid:)` 调 `fetchDanmaku(cid)`（空列表 → `empty`「这一集没有弹幕」）；**永不抛**，统一 `BiliDmResult<T>` + `BiliDmErrorKind`（`none` / `empty` / `network` / `api`）；模型 `BiliDanmakuMatch{seasonId, episodeCid, episodeTitle, subjectTitle, at}`；prefs 单 key `bili_dm_match` 的 `loadBiliDanmakuMatch` / `saveBiliDanmakuMatch`（同 `bgm:match` 写法：媒体键 `cid:<cid>` / `ext:<episodeUrl>`，上限 300 丢最旧、同键覆盖移到最新、坏数据容错、读失败回 null、写失败静默）。② **新弹层 `widgets/bili_danmaku_match_sheet.dart`**：`BiliDanmakuMatchSheet` 三步（关键词默认当前作品标题 → 条目列表（标题 + 封面 / 类型 / 简介行）→ 分集列表）→ 点一集拉弹幕回调宿主；加载 / 空 / 错误态用 `AppStateView` / `AppErrorView`（失败可重试），拉弹幕失败保留分集列表行内提示；底部固定说明「弹幕来自 B 站番剧/影视条目（按标题匹配，可能不是同一部）」；关闭不回调。③ **播放页接线 `player_page.dart`**：弹幕设置面板（`danmaku_settings_sheet.dart` 新增 `onMatchBiliDm`，key `danmaku-bili-dm-match`）与外部流源面板（key `player-ext-bili-dm-match`）都加「B站匹配弹幕…」入口（在已有弹弹play 匹配入口旁，两者都显示、不需要凭据）；匹配成功写 `_danmaku` + `_danmakuCache`、打开 `_danmakuEnabled`、记 `bili_dm_match`、SnackBar「已匹配 N 条弹幕（来自 B 站）」；再次进入同一集且 B 站 cid 无弹幕 / 外部流时按映射自动 `fetchDanmaku(episodeCid)`（弹弹play 映射优先、B 站已有弹幕不被覆盖）；`PlayerPage` 新增测试注入 `biliDmMatchService`（默认复用页面 `_api`）。④ **测试**：+25 例（`bili_danmaku_match_test` 12：搜索合并去重 / 单边失败 / 错误分类 / 分集映射 / 空与异常 / 映射存储往返与上限、坏数据；`bili_danmaku_match_sheet_test` 7：三步流程 / 返回改写关键词 / 关闭取消 / 空关键词与无结果 / 搜索失败重试 / 分集失败重试 / 拉弹幕失败保留列表；`player_bili_dm_match_test` 4：入口与免凭据打开 / 匹配成功写入与记映射 / 再次进入自动命中 / B 站已有弹幕不被覆盖；`player_external_stream_test` +2：源面板入口与外部流匹配写 `ext:` 映射 / 再次进入自动命中） | `services/bili_danmaku_match.dart`（新）、`widgets/bili_danmaku_match_sheet.dart`（新）、`widgets/danmaku_settings_sheet.dart`、`pages/player_page.dart`、`test/bili_danmaku_match_test.dart`（新）、`test/bili_danmaku_match_sheet_test.dart`（新）、`test/player_bili_dm_match_test.dart`（新）、`test/player_external_stream_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.98.0 | **Bangumi 多源评论（AC 批）：评论区第二个来源 + 匿名只读接口 + 手动匹配 + BBCode 渲染**。① **新客户端**（`services/bgm_api.dart`）：Bangumi 匿名只读 —— `GET https://api.bgm.tv/search/subject/<urlencoded kw>?type=2&responseGroup=small&max_results=10`、`GET https://api.bgm.tv/v0/episodes?subject_id=<id>&type=0&limit=100&offset=0`（按 `total` 翻页、上限 500 集）、`GET https://next.bgm.tv/p1/episodes/<episodeId>/comments`（JSON 数组）；干净 Dio（不碰 B 站定制头）+ UA `amoTV/1.0 (https://github.com/Tukist/bili-whitelist)` + 15s 超时，响应按字节收走 `decodeTextBytes`（带 BOM 也能解）；**永不抛**，统一 `BgmResult<T>` + `BgmErrorKind`（`notFound` 404·搜索无结果 / `network` / `parse` / `empty`）；评论按 episodeId 内存缓存（空结果不缓存，便于重试）；纯函数 `parseBgmSearch` / `parseBgmEpisodes` / `parseBgmComments`（坏条目跳过、结构不符抛 `FormatException`）；prefs 单 key `bgm:match` 的 `loadBgmMatch` / `saveBgmMatch`（`{媒体键: {subjectId, episodeId, subjectName, episodeTitle, at}}`，媒体键口径 `cid:<cid>` / `ext:<episodeUrl>`，上限 300 丢最旧、坏数据容错）。② **新组件**（`widgets/bangumi_comments_view.dart`）：`BangumiCommentsView`（有映射直接拉评论；无映射空态 + 「匹配 Bangumi 条目」→ `BgmMatchSheet` 搜番剧 → 选条目 → 选分集 → 写 `bgm:match` → 拉评论；有映射顶部「来自 Bangumi · 条目 · 集名」+ 刷新 + 「换一集 / 重选」；评论 = 头像 / 昵称 / 相对时间 + BBCode 正文 + 回复先显示前 2 条可展开其余 / 收起；加载 / 空 / 错误用 `AppStateView` / `AppErrorView`，刷新失败保留旧数据 + 顶部可重试 banner；**只读**）、`BbcodeText` + 纯函数 `parseBbcode`（`[b]`/`[i]`/`[s]`/`[url=…]` 链接可点、`[img]` 点击看大图复用 `ImageViewerPage`、换行保留、未知标签与 `(bgmNN)` 原样、非 http(s) 链接降级文本）；状态视图在小高度抽屉（横屏 ~280）用 `SingleChildScrollView` + 居中兜底防溢出。③ **播放页**（`player_page.dart`）：全屏抽屉「评论」页签顶部 `SegmentedButton`「B站评论 / Bangumi 评论」（key `player-drawer-comment-source`）；B 站视频默认 B站评论（现有 `CommentListView` 不动）、切回仍渲染；外部流默认 Bangumi、「B站评论」segment 置灰（无 cid），源面板加「Bangumi 评论」入口（key `player-ext-comments`，非全屏先切全屏再打开抽屉评论页签）；非全屏内嵌评论区不改；`PlayerPage` 新增测试注入 `bgmApi`。④ **测试**：+27 例（`bgm_api_test` 15：三段解析纯函数 / 请求路径与 query / UA / BOM 解码 / 分页与 500 上限 / 缓存 / 错误分类；`bgm_match_store_test` 4：读写往返 / 覆盖与上限 300 / 坏数据容错 / 脏条目过滤；`bangumi_comments_view_test` 6：BBCode 纯函数与渲染 / 有映射渲染 + 回复折叠 / 无映射匹配全流程 / 失败重试 + 保留旧数据 banner + 空态；`player_bgm_comments_test` 2：抽屉来源切换 / 外部流默认 Bangumi 且 B站不可选）。`gate.sh --quick bgm player_fullscreen comment` 通过 232 例；`gate.sh --quick player_external_stream player_dandan_match player_fullscreen_orientation` 通过 37 例；全量 `gate.sh` → 308 文件 / 7 批（927 / 789 / 691 / 553 / 652 / 693 / 622）合计 **4927** 用例 / GATE OK（analyze 77s；debug 构建 243s） | `services/bgm_api.dart`（新）、`widgets/bangumi_comments_view.dart`（新）、`pages/player_page.dart`、`test/bgm_api_test.dart`（新）、`test/bgm_match_store_test.dart`（新）、`test/bangumi_comments_view_test.dart`（新）、`test/player_bgm_comments_test.dart`（新）、`docs/DEV_CONTEXT.md` |
| v2.97.0 | **弹弹play 弹幕源（AB 批）：用户自填凭据的第三方弹幕源 + 三个来源开关 + 手动匹配**。① **模型**（`models/danmaku.dart`）：`Danmaku` 加可选 `source`（默认 `''`，B 站本地/在线为 `''`）；`parseDanmakuXml` 原样；新增纯函数 `parseDandanComments(String json)` —— 按 Kazumi `danmaku_module.dart` 核实的 `p` 口径：**`p` = 时间(秒), 模式, 颜色(十进制 RGB), 来源字符串**（Kazumi 只读 `parts[0..3]`，`parts[3]` 是来源、`toJson` 也写回去；**没有字号段**），字号固定 `kDandanDanmakuFontSize = 25`，坏数据（非 Map / 少于 4 段 / 数字非法 / 空文本）跳过不抛，按时间升序；`models/danmaku_settings.dart`：加 `sourceBili` / `sourceGamer` / `sourceOther` 三个开关（默认全开、缺字段/脏值回默认开、toJson/fromJson/copyWith/== 全覆盖）与 `allowsSource` / `filterBySource`（口径照 Kazumi `player_item.dart` `_isDanmakuSourceEnabled`：含 `BiliBili` → BiliBili；否则含 `Gamer` → Gamer；其余归「其它聚合来源」，空 source 归其它）。② **新客户端 `services/dandan_api.dart`**：弹弹play 开放平台 `https://api.dandanplay.net`；`loadCredentials` / `saveCredentials` / `clearCredentials` / `hasCredentials` 读写 secure storage `dandan_app_id` / `dandan_app_secret`（**不内置任何 AppId/AppSecret**）；纯函数 `dandanSignature` = `base64(sha256(utf8(appId + timestamp + path + appSecret)))`（`package:crypto`，path 用 `Uri.path` 不含域名与 query，与 Kazumi `generateDandanSignature` 一致）；请求头 `X-Auth: 1` / `X-AppId` / `X-Timestamp`（秒）/ `X-Signature`，不打印凭据与签名头；`searchEpisodes`（`/api/v2/search/episodes?anime=&v2=true` → `animes[]`）/ `fetchBangumiEpisodes`（`/api/v2/bangumi/{animeId}` → `bangumi.episodes[]`，缺集号按顺序兜底）/ `fetchEpisodeComments`（`/api/v2/comment/{episodeId}?withRelated=true&chConvert=0`，结果按 episodeId 内存缓存，清凭据/手动可清缓存）；**永不抛**，统一 `DandanResult<T>` + `DandanErrorKind`：`notConfigured`（「请先在设置里填写弹弹play AppId / AppSecret」）/ `auth`（401·403）/ `rateLimited`（429）/ `network` / `noComments`（「这一集没有弹幕」）/ `badResponse`（含 `success=false` / 业务 `errorCode` / 响应体坏 JSON）；prefs 单 key `dandan:match` 的 `loadDandanMatch` / `saveDandanMatch`（媒体键 → episodeId，上限 300 丢最旧，坏 JSON 容错）。③ **凭据 UI**（`widgets/manage_panel.dart`）：设置区加「弹幕源（弹弹play）」一节（说明「用于给没有 B 站弹幕的视频补弹幕…本 App 不内置任何凭据」+「已配置 / 未配置」+ 配置按钮）；弹窗里两个输入框 AppId / AppSecret（Secret 默认 obscured）、保存（两项必填，空给提示不落盘）/ 清除 / 取消；凭据只走 secure storage（备份白名单不碰），日志与文案不输出凭据内容。④ **来源过滤与开关 UI**：`player_page.dart` `_displayDanmakuFor` 先 `filterBySource` 再按 `dedup` 合并；`widgets/danmaku_settings_sheet.dart`「播放」分区加「弹幕来源」三项开关（key `danmaku-source-bili/gamer/other`，文案 ≤42 非空白字符）与可选 `onMatchDandan` 入口（为 null 时直播页不渲染）；切来源开关即时按缓存原始列表重算渲染列表。⑤ **手动匹配**：新增 `widgets/dandan_match_sheet.dart`（搜索框默认当前作品名 → `searchEpisodes` 番剧列表 → 点番剧 `fetchBangumiEpisodes` 分集列表 → 点一集 `fetchEpisodeComments` 成功后回调宿主，失败在弹层内红字展示 API 可读文案）；弹幕设置面板（长按弹幕）与外部流源面板（key `player-ext-dandan-match`「弹幕源：弹弹play 匹配…」）都有入口；未配置凭据时入口仍可见，点按提示「请先在 个人 → 设置 → 弹幕源 填写 AppId / AppSecret」；匹配成功后把弹幕写进 `_danmaku` + `_danmakuCache`、打开弹幕显示、SnackBar「已匹配 N 条弹幕（来自弹弹play）」、记 `dandan:match`（B 站 `cid:<cid>` / 外部流 `ext:<episodeUrl>`）；再次进入同一集且 B 站无弹幕 / 外部流时按映射自动命中弹弹play 弹幕（免手动再点）。⑥ **测试 +46 例**：新增 `dandan_api_test` 22（签名固定值独立复核 / 凭据往返与半凭据/存储异常 / `parseDandanComments` 各段与坏数据/排序/source 为空 / search·episodes·comments 解析与 `chConvert` / 缓存不重复请求 / 401·403·429·网络·500·空弹幕·坏 JSON·业务错误码·未配置文案 / `dandan:match` 往返与 300 上限）、`danmaku_source_filter_test` 11（来源开关默认值/脏值/往返/copyWith/==、Kazumi 口径过滤、面板三项开关与匹配入口有/无回调）、`player_dandan_match_test` 6（渲染列表来源过滤默认全开/关 Gamer/面板关其它聚合；未配置提示；匹配成功写 `_danmaku` + 提示 + 记映射；再次进入自动命中），`player_external_stream_test` +2（外部流源面板入口与未配置提示、匹配成功显示弹幕并记 `ext:` 映射）、`manage_panel_test` +5（分区渲染与未配置状态、保存写两个 secure key 并显示已配置、清除回未配置、只填一项提示不落盘、备份白名单不含凭据 key）；既有断言零删改。`gate.sh --quick test/dandan_api_test.dart` 22 例通过；全量 `gate.sh` → 304 文件 / 7 批 / 4900 用例 / GATE OK（analyze 47s；debug 构建 146s） | `services/dandan_api.dart`（新）、`models/danmaku.dart`、`models/danmaku_settings.dart`、`widgets/manage_panel.dart`、`widgets/danmaku_settings_sheet.dart`、`widgets/dandan_match_sheet.dart`（新）、`pages/player_page.dart`、`test/dandan_api_test.dart`（新）、`test/danmaku_source_filter_test.dart`（新）、`test/player_dandan_match_test.dart`（新）、`test/manage_panel_test.dart`、`test/player_external_stream_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.91.0 | **规则源健康检查 + 规则 JSON 在线编辑 + 跨源切换可见性收尾（V 批）**。① **新增 `services/video_rule_health_service.dart`**：`check(rule, {keyword='test'})` 复用 `VideoRuleService.searchAll`（检查前显式翻 `enabled: true`，停用源也能测），归类 `ok`（带条数）/ `noResult` / `unsupported`（含原因）/ `error`（网络 / HTTP 状态含原因），**永不抛**；`checkAll(rules, {concurrency=2, keyword, onProgress, isCancelled})` 并发 2、可取消，取消后没轮到的规则不检查不写盘；结果存 prefs 单 key `video_rules:health`（`{ruleId: {status, count, message, at}}`，`kVideoRuleHealthMaxEntries = 200` 按 `at` 裁最旧，读失败 / 坏 JSON / 脏条目回空，写盘串行失败静默，**不存原始 HTML**）；纯函数 `videoRuleHealthFromGroup`。② **规则管理页**（`video_rule_page.dart`）：每行副标题下方健康角标（绿「可用 N 条」/ 灰「无结果」/ 黄「不支持」/ 红「失败」/ 灰「未检查」，检查中「检查中…」）；AppBar ⋮ 新增「检查全部规则」（顶部进度「正在检查规则 done/total…」+「取消」，完成 SnackBar 汇总）；行菜单 `video-rule-row-menu-<ruleId>`「检查这个源 / 编辑 JSON / 查看 JSON」（长按仍是查看 JSON 弹窗）。③ **规则编辑**：点一行（或行菜单「编辑 JSON」）打开 `_RuleEditDialog`，预填 `toJson()` 格式化 JSON；保存时 `jsonDecode` → `parseVideoRule` → `isUsableVideoRule`，非法在框内显示原因（不关窗不落库），取消不改；**id 变更按新规则加入**（原规则保留）且输入时实时提示；预填带 `enabled`，未改则编辑后启用状态保持；合法后按 id `upsertAll` 回 store。④ **搜索页**（`rule_search_page.dart`）：分组标题右侧显示 `上次：<健康标签>`（只读 prefs，没检查过不显示）；0 结果区分「没搜到」与「不支持 / 失败」——标题「没有找到「关键词」（部分源不可用）」（全失败仍「所有视频源都失败了」），副标题坏源原因排前并带状态标签。⑤ **播放页**：源面板「换源…」与自动切换提示沿用 O2（`_applySourceMatch` 保留 `positionMs`、SnackBar「已自动切换到 <源名>」、源面板源名随 `_extOverride` 更新），无候选文案统一为「没找到其它可用的源」。⑥ **测试**：+19 例（新增 `video_rule_health_service_test` 10：四种状态 / 假服务抛异常不崩 / 停用源也检查 / `checkAll` 并发上限 2 与进度 / 取消不写盘 / prefs 写入与 200 条裁剪 / 坏数据回空 / `clear`；`video_rule_page_test` +6：健康角标 / 检查全部进度与取消 / 行菜单单查 / 编辑保存保留停用 / 非法 JSON 与缺字段提示不落库 / 改 id 提示与新规则加入；`rule_search_page_test` +2：分组标题健康状态 / 0 结果区分；`player_external_stream_test` +1：无候选文案）。`gate.sh --quick test/rule_search_page_test.dart test/video_rule_health_service_test.dart test/video_rule_page_test.dart test/player_external_stream_test.dart` 通过 75 例；全量 `gate.sh` → 298 文件 / 4798 用例 / GATE OK（analyze 19s；debug 构建 109s） | `services/video_rule_health_service.dart`（新）、`pages/video_rule_page.dart`、`pages/rule_search_page.dart`、`pages/player_page.dart`、`test/video_rule_health_service_test.dart`（新）、`test/video_rule_page_test.dart`、`test/rule_search_page_test.dart`、`test/player_external_stream_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.90.0 | **规则源 JSON API 模式（U 批）：6 条 Kazumi API 规则从「不支持」到能搜能取章节**。① **模型**（`models/video_rule.dart`）：新增 Kazumi 同名 `searchMode` / `chapterMode`（`xpath` 默认 / `api`）、`searchApiConfig` / `chapterApiConfig`（Map 或 JSON 字符串，内部不改写、深拷贝；`toJson` / `parseVideoRule` / `normalizeVideoRule` / `rebuildVideoRule` 全覆盖）；索引 `normalizeVideoRuleSourceEntry` 显式透传这四项（大小写归一 + 深拷贝），同步不丢。② **JSONPath 子集**（新增 `services/video_rule_json.dart`，纯 Dart）：`jsonPathProblem` 静态判定 + `evalJsonPath` / `evalJsonPathAll`；支持 `$.a.b` / `[0]` / `[*]` / `$['k']`（引号转义），`..` 递归 / `[?(...)]` 过滤 / `[a:b]` 切片 / `.*` / 负下标 / 缺 `$` / 缺 `]` 返回可读原因；求值永不抛。③ **API 搜索/章节**（`video_rule_service.dart`）：`RuleApiRequest` + `RuleApiFetcher`（默认 `dioApiFetcher` 复用字节抓取 + `decodeTextBytes`）；按 Kazumi `ApiRuleStrategy` 渲染 GET/POST、`headers`/`query`/`bodyType: json|form`/`body`（`@keyword` 等模板变量、整值保留类型）；搜索 `listPath`/`namePath`/`sourcePath`/`sourceTemplate`（`@source` 编码替换）→ 结果 `RuleSearchItem.source` 带原始 source，页面 / `loadDetail(source:)` / 跨源匹配都传；章节支持 `nested`（`roadsPath`/`episodesPath`/`episodeNamePath`/`episodeUrlPath`/`variables`/`episodePage` 模板 + query）与 `delimited`（`$$$` / `#` / `$`，含 `episodePage`）。静态不支持（缺配置 / 不支持的 JSONPath / 缺模板变量）统一提示「规则用了本版不支持的写法：<原因>」，坏 JSON / 网络 / 超时算普通失败；既有 xpath 路径零行为变化。④ **UI**：搜索页显示 API 源正常/无结果/不支持/失败与原因；规则管理页 API 源副标题追加「搜索 API / 章节 API」（xpath 文案不变）。⑤ **测试**：+27 例（`video_rule_json_test` 6；`video_rule_test` +5；`video_rule_service_test` +12：GET/POST JSON/表单 / 相对归一 / nested / nested+episodePage / delimited / 不支持与坏 JSON 归类；`rule_search_page_test` +2；`video_rule_page_test` +2）。`gate.sh --quick ...` 通过 109 例；全量 `gate.sh` → 297 文件 / 4779 用例 / GATE OK（analyze 31s；debug 构建 117s）。⑥ **模拟器实测（`bili_test`，`adb install -r` x86_64 debug，本地 HTTP 镜像 13 条真实 KazumiRules）**：启动自动同步 `新增 13 / 更新 0 / 跳过 0 / 失败 0`，6 条 API 源配置完整；关键词「进击的巨人」→ cyfz 21 条正常（详情「线路 1 · 25 集」，点第 1 集嗅探超时）、dalvdm 18 条、mgnacg 12 条、moonci 12 条、zakoway 20 条（POST JSON）、giriGiriLove 失败（模拟器连不上站点，宿主机 curl 同接口能拿 10 条，属校园网 TLS / 网络环境）；关键词「三国演义」时接口 `total: 0` 均显示无结果。⑦ **文档**：第 3.4.4 节、第 7 节基线、第 8 节本条 | `models/video_rule.dart`、`services/video_rule_json.dart`（新）、`services/video_rule_service.dart`、`services/video_rule_index_core.dart`、`pages/rule_search_page.dart`、`pages/rule_detail_page.dart`、`pages/video_rule_page.dart`、`test/video_rule_json_test.dart`（新）、`test/video_rule_test.dart`、`test/video_rule_service_test.dart`、`test/rule_search_page_test.dart`、`test/video_rule_page_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.89.0 | **规则源离线下载 + 已下载列表与本地播放（T 批）**。① **新增 `services/rule_download_service.dart`**：目录 `<support>/rule_cache/<ruleId>/<episodeKey>/`（`episodeKey = ruleCacheEpisodeKey(episodeUrl)`，FNV-1a 双段 16 位十六进制）；progressive（mp4/flv）用 Dio 流式写到 `video.mp4.part` → rename `video.mp4`，带规则 UA/Referer；hls（m3u8）拉播放列表（支持相对 / 绝对 URI、master → 第一条子列表）→ 并发 4 下分片 `seg_00000.ts…`（先 `.part` 再 rename）+ `AES-128` 密钥下成 `key.bin` 并把 `URI=` 改成本地名 → `rewriteM3u8Local` 写只含相对文件名的 `index.m3u8`；`SAMPLE-AES` 等 DRM / `EXT-X-MAP` / 多密钥明确返回不支持，`#EXT-X-BYTERANGE` 拒绝且改写时丢弃该行；单集上限 4GB、分片数上限 5000；先写 `<episodeKey>.tmp/`，失败 / 取消清理临时目录、成功才 rename。② **索引**：shared_preferences 单 key `rule_downloads:list`，`RuleDownloadEntry{id, ruleId, ruleName, workTitle, episodeName, episodeIndex, kind, filePath, sizeBytes, durationMs, savedAt, episodes}`，上限 500 条、集列表截断 500、脏数据过滤、读失败回空 / 写失败静默；`getAll` / `remove(id)`（连带删集目录）/ `clear()` / `localStreamOf(entry)`（hls→`file://…/index.m3u8` + `hlsLocal`，progressive→`file://…/video.mp4` + `progressive`，headers 空）；全部**永不抛**，折成 `RuleDownloadResult`。③ **播放页**（`player_page.dart`）：外部流「源 · 线路」面板加「下载本集 / 已下载」（`player-ext-download`），下载中底部 SnackBar 显示进度 + 「取消」，完成后「已下载：<集名>」；**下载使用当前实际在播的流**（新增 `_extPlayUrl` / `_extPlayFormat` / `_extPlayHeaders`，每次 `_playExternalStream` 更新）——模拟器实测发现切到第 2 集后用 `ExternalStream.url` 会把第 1 集的 m3u8 下成第 2 集，已修并加回归用例。④ **「视频源」管理页**（`video_rule_page.dart`）：顶部 `SegmentedButton`「规则 / 已下载」（`video-rule-segment`），空态「还没有下载」，条目显示封面占位 + 作品名 / 集名 / 大小 / 时间，点击推 `PlayerPage` 播本地 `file://`（`format` hls / progressive、headers 空、集列表来自 entry，**不发嗅探**），单条删除二次确认后连带删目录。⑤ **测试**：+25 例（新增 `rule_download_service_test` 17：纯函数 / mp4 成功失败取消 4GB / m3u8 分片+密钥改写 / 缺分片 / SAMPLE-AES / BYTERANGE / 5000 上限 / master / 索引与 localStreamOf；`player_external_stream_test` +4：下载入口与完成提示 / 进度取消 / 本地 hls 不发嗅探 / 切集后下载用当前流；`video_rule_page_test` +4：空态 / 渲染 / 删除 / 点条目本地播不发嗅探）。`gate.sh --quick rule_download player_external video_rule` 通过 190 例；全量 `gate.sh` → 296 文件 / 4752 用例 / GATE OK（analyze 0 issue 20s；debug 构建 97s）。⑥ **模拟器实测（`bili_test`，`adb install -r` x86_64 debug，宿主机 mock 8080 + adb reverse）**：mock 只有 `/search` / `/detail` / `/play/1`（JS fetch `/media/ep1.m3u8`，3 个 ts 分片）/ `/play/2`（JS fetch `/media/ep2.mp4`）；规则通过 `run-as` 写入 `video_rules:list` 预置（**未走剪贴板 / 文件选择 UI**，避免 adb 中文输入与 SAF 坐标），rule `timeoutMs` 调 60000 适配 debug 模拟器 WebView 慢启动；搜索 `test` 得「T离线Mock源 · 1 条 · 正常」→ 详情「1 条线路 · 2 集」→ 第 1 集播放成功（画面测试图 0:03）；源面板点「下载本集」→ `files/rule_cache/rule_tmock/1d2d23cdc3830004/{index.m3u8,seg_00000..00002.ts}` 落盘、`index.m3u8` 为相对分片名、`rule_downloads:list` 写入第1集 hls；切第 2 集原实现误下成 ep1 m3u8（见上文修复），重装修复包后第 2 集下载出 `1a2d1f14c382fc25/video.mp4`（79446 B，progressive）；**关 mock 服务 + `adb reverse --remove-all` + 关闭数据/WiFi** 后进「已下载」点第 1 集，PlayerPage 显示「本地 · 第1集」并出画面（本地 `file://index.m3u8` 走 `HlsMediaSource`）；删除第 1 集二次确认后 `ls` 只剩另一集目录（第1集目录消失），再删第 2 集后 `rule_cache/rule_tmock/` 为空 | `services/rule_download_service.dart`（新）、`pages/player_page.dart`、`pages/video_rule_page.dart`、`test/rule_download_service_test.dart`（新）、`test/player_external_stream_test.dart`、`test/video_rule_page_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.88.0 | **规则源 XPath 补齐 + 规则源观看历史（S 批）**。① **XPath 子集**（`video_rule_html.dart`）：`selectXPath` 支持谓词 `text()='v'` / `text()="v"`（比较 `ownText`，空白折叠后去首尾）、轴 `parent::` / `following-sibling::` / `preceding-sibling::` / `child::`、联合 `|`（各支求值后按 **HTML 文档顺序**合并去重）；`contains(text(),…)` / `following::` / `ancestor::` / `descendant::` / `@*` 在 `video_rule_service.dart` 的 `_selectorProblem` 仍静态报不支持。DM84 的 `chapterResult` 整条表达式现在能解析（实测 3 条线路 / 2018 集）。② **规则源观看历史**：新增 `services/video_rule_history_store.dart`（单 key `video_history:list`，`maxEntries = 200`、单条集列表截断 500、脏数据过滤、读失败回空 / 写失败静默）；`player_page.dart` 外部流在 10s tick / 暂停 / 退出 / 切集 / 跨源切换时写入历史（含 `positionMs` / `durationMs` / `episodes`）；`ExternalStream` 加 `positionMs`（历史续播起播位置）；`history_page.dart` 顶部 `SegmentedButton`「B 站历史 / 视频源」（key `history-segment`），视频源段展示规则名 / 作品名 / 集名 / 进度条 / 时间，点击按 `ruleId` 取回规则 → 重新嗅探 → 打开 `PlayerPage` 带 `episodes` / `episodeIndex` / `positionMs` 续播，支持单条删除 / 清空；切到视频源段不触发 B 站同步，下拉只重读本地历史。③ **测试**：+20 例（`video_rule_service_test` +5：text()/轴/联合文档顺序去重/DM84 整条/不支持静态报错；新增 `video_rule_history_store_test` 8：往返 / 去重 / 裁剪 200 / 集截断 500 / 删除清空 / 脏数据 / 损坏；`player_external_stream_test` +3：positionMs 起播 / 退出写历史 / 切集写旧集；新增 `video_rule_history_page_test` 4：分段切换不触发同步 / 点击续播参数 / 删除清空 / 360dp 不溢出）。`gate.sh --quick video_rule history player_external` 通过 318 例；全量 `gate.sh` → 295 文件 / 4727 用例 / GATE OK（`flutter analyze` 0 issue；debug 构建通过）。④ **模拟器实测（`bili_test`，`adb install -r` x86_64 debug）**：走现有同步按钮从本地真实规则镜像导入 13 条规则（含 DM84，页面显示上次同步 15:29）；DM84 搜索 `naruto` → 「DM84 · 3 条 · 正常」→ 详情「火影忍者」解析出 3 条线路 2018 集（578 / 720 / 720）；点第 1 集嗅探超时（SnackBar「这一集取不到可播放的流：嗅探超时（页面可能加载太慢，或这个源的地址已经变了）」），logcat 有 WebView 加载 ArtPlayer 后连续 `handshake failed ... net_error -202`（播放页/媒体 TLS 握手失败，非 XPath 回归）。改用同批同步的真实源 Fantuan 播放成功（画面截图 1280x720 / 0:06，HLS `vip.ffzy-online2.com/.../index.m3u8`），退出后 `video_history:list` 写入 `positionMs=12980` / `durationMs=5776278` / `episodes`；历史页「视频源」段显示「Fantuan · HD中字 · 上次看到 0:13 / 1:36:16」，点击后 logcat 出现 `action=seek positionMs=12980`、进度从 0:13 续播到 0:17；测试产生的 `video_history:list` 已清空。 | `services/video_rule_html.dart`、`services/video_rule_service.dart`、`models/external_stream.dart`、`services/video_rule_history_store.dart`（新）、`pages/player_page.dart`、`pages/history_page.dart`、`test/video_rule_service_test.dart`、`test/video_rule_history_store_test.dart`（新）、`test/player_external_stream_test.dart`、`test/video_rule_history_page_test.dart`（新）、`docs/DEV_CONTEXT.md` |
| v2.87.0 | **规则同步的可达性与可见性（R 批）**。① **镜像回退**（`video_rule_index_service.dart`）：`isVideoRuleMirrorableUrl` **只对 `github.com` / `githubusercontent.com` 域套镜像**；`videoRuleIndexCandidates` 顺序 = 用户选的镜像（`video_rules:index_mirror`，空 = 跳过）→ 上次成功的镜像（`video_rules:index_last_mirror`）→ 公共镜像（`kPublicVideoRuleMirrorPrefixes`：gh-proxy.com / ghfast.top / ghproxy.net，`<url>` 模板照 `book_rule/index_mirror.dart`）→ **直连兜底**；单个索引最多 3 个候选、每个 20s 超时；`fetchIndex` 逐候选失败继续，全部失败才报「直连与镜像均失败：<最后原因>」；成功记 `index_last_mirror`（直连成功删 key），失败写 `index_last_error`（`{at, message}`）、成功删 key；引用列表的规则文件沿用成功镜像（只对 GitHub 域），镜像失败回落直连再试一次；显式传 `mirrorPrefix` 保留旧强制行为（兼容既有测试）。② **一键同步 + 失败可见**：`video_rule_page` AppBar 加「同步规则」按钮（`video-rule-sync`，同步中转圈禁用 + 顶部「正在同步…」；地址为空先 `seedDefaultIndexUrlIfNeeded`），成功 SnackBar「规则已同步：新增 X / 更新 Y / 跳过 Z」，失败 SnackBar「同步失败：<原因>」+「重试」action，页面顶部常驻可点击的「上次同步失败：<原因>（点此重试）」（`video-rule-last-error`）；`rule_search_page` 空态主按钮改「同步规则」（保留「去管理视频源」），可注入 `indexService`。③ **升级重植**：`seedDefaultIndexUrlIfNeeded` 改用 `video_rules:index_seeded_v2`（老用户空地址重填一次默认仓库，之后再清空不回填；老 `index_seeded` 一并写）。④ **测试**：`video_rule_index_service_test` +9（域判定、候选顺序/上限、逐候选回退与直连成功、全失败文案 + 错误记录、成功记 last_mirror / 清错、失败后成功清错、规则文件镜像与普通域不套、升级重植、seeded_v2 不回填）；`video_rule_page_test` +3（一键成功 / 同步中禁用 / 失败 SnackBar + 顶部失败行重试）；`rule_search_page_test` +1（空态按钮 → 服务 → 列表刷新）。`gate.sh --quick video_rule` 通过 133 例；全量门禁结果见第 7 节。⑤ **文档**：第 5 节加 4 个 `video_rules:index_*` key；第 3.4.2 节写清镜像顺序与域判定 | `services/video_rule_index_service.dart`、`pages/video_rule_page.dart`、`pages/rule_search_page.dart`、`test/video_rule_index_service_test.dart`、`test/video_rule_page_test.dart`、`test/rule_search_page_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.86.0 | **规则仓库自动同步 + 跨源自动切换（O2）+ P 批弹幕能力 + Q 批全屏抽屉 / 评论刷新 banner**。① **自动同步**：`VideoRuleIndexService.autoUpdateIfDue` —— 没填过 `video_rules:index_url` **完全不联网**；`index_last_sync` 距今不足 24 小时直接返回（`isVideoRuleIndexSyncDue`，未来时间算过期）；过期才 `fetchIndex`，沿用 O1 合并语义（**保留本地 enabled**），成功写同步时间、失败只 `debugPrint`、永不抛。挂在 `playlist_page` 启动的 **8 秒延迟块**（与内置包灌入同一个 `Timer`，dispose 取消）。规则页索引对话框显示「上次同步 / 未同步」，顶部补「填一次地址后，启动时会自动检查更新」。② **跨源切换**：`video_rule_service.dart` 新增纯函数 `normalizeEpisodeName`（全角 / 中文数字 / 装饰归一）、`episodeNumberOf`、`matchEpisode`（**归一相等 → 集号 → 包含**，匹配不到返回 null）与 `findAlternativeSources`（作品名逐源搜索 → 详情 → 找集；并发 2、总预算 8 秒、最多 2 条、永不抛）。播放页外部流恢复改为 **① 重嗅当前集 1 次 → ② 跨源（最多 2 个）→ ③ 终局错误**，总预算 20 秒；用 `_extRecoverStage` 记步数（重嗅成功但播放再报错仍继续跨源）；跨源起播**带当前 `positionMs`**，SnackBar「已自动切换到 X」，源面板显示新源名并新增「换源…」（名字 + 集数）。③ **测试**：三份测试文件追加 **20 条**（normalize / 三级匹配 / null / 搜索失败继续 / 预算用尽 / 最多 2 条；autoUpdate 无 URL、24h、过期、失败不写时间、保留 enabled；播放页跨源成功保留位置 / 跨源失败终局 / 换源面板）。`gate.sh --quick video_rule player_external` 通过 118 例。④ **内置默认仓库（同一批补齐）**：`kDefaultVideoRuleIndexUrl` = KazumiRules 的 `index.json`（依据 Kazumi `api_endpoints.dart` 的 `pluginShop` + `rules_repository_config.dart` 的 `catalogUri` / `ruleUri`，分支 `main`）；`seedDefaultIndexUrlIfNeeded` 首次启动写入并置 `video_rules:index_seeded`，**清空后不回填**；启动序列改成「内置包 → 播种 → 自动同步」串行；规则页对话框预填「已存值 → 默认仓库」并标「默认仓库」小字，页面顶部显示「内置 N 条 / 仓库 M 条 · 上次同步：…」。⑤ **认 Kazumi 的索引与字段**：`video_rule_index_core.dart` 新增**目录形态**（`[{name,version,…}]` → `<name>.json`）与 `normalizeVideoRuleSourceEntry`（`baseURL`/`searchURL`/`searchList`/`searchName`/`searchResult`/`chapterRoads`/`chapterResult`/`userAgent`/`usePost` → 本项目字段，`searchResult` 补 `@href`、末尾 `/text()` 去掉，幂等）；XPath 补 `contains(@attr,'v')` / `starts-with(@attr,'v')`；`resolveRuleUrl` 同主机同端口时按 baseUrl 的协议（Kazumi `normalizeEpisodeUrl` 同义）。⑥ **实测（真实数据）**：宿主机走 `VideoRuleIndexService.fetchIndex(kDefaultVideoRuleIndexUrl)` → `新增 13 / 更新 0 / 跳过 0 / 失败 0`，13 条真实规则入库；真机（`bili_test`，`adb install -r`，`adb reverse` + 本地 HTTP 镜像同一份索引）→ 同样 13 条，`naruto` 一次搜索的真实结果：正常 3（AGE 6 条 / DM84 3 条 / Fantuan 14 条）、无结果 3（7sefun / LMM / xzh 原本 403 记失败）、不支持 6（api 模式没有 `search.url`）、失败 2（mutefun / xzh 403）；**AGE 与 Fantuan 走完搜索 → 详情 → 选集 → 播放**（AGE《博人传》1461 集、Fantuan《火影忍者》3599 集，播放时截图有画面）。校园网 TLS 中间人对 `raw.githubusercontent.com` 的拦截、以及 Dart 不认平台 CA 的结论见坑 27。⑦ **同版 P / Q 批**：**P 批弹幕** —— `mergeDuplicateDanmaku` 同文合并（默认关，窗口 5s，保留原文 `xN` 与首条 mode/color/fontSize）、`playbackSpeed` 倍速联动（`followSpeed` 默认开）、`timeOffsetSec` 时间偏移（±180）、屏蔽词支持 `/正则/`（≤64 字符、非法降级字面量）、楼中楼预览默认 2 条 + 「展开其余 N 条回复 / 收起回复」；**Q 批全屏抽屉 + 评论刷新 banner** —— 全屏（横屏）下「评论 / 选集」改为右侧滑入抽屉（`_drawerOpen` / `_drawerTab`，宽 `min(0.9w, clamp(w/3,320,420))`、左侧圆角 `kRadiusLg`、遮罩点击关闭、返回键先关抽屉、视频继续播放；选集入口走「更多」→「选集」），`CommentListView` 已有数据时 `reset=true` 刷新失败保留旧列表 + 顶部可重试 banner（`_refreshError`），首次加载失败仍走整块错误态。新增测试 `danmaku_p_batch_test` / `player_fullscreen_drawer_test` / `comment_refresh_banner_test`，并在 `comment_block_flow_test` / `player_heat_curve_test` 各补一条 | `services/video_rule_index_service.dart`、`services/video_rule_index_core.dart`、`services/video_rule_service.dart`、`services/video_rule_html.dart`、`pages/video_rule_page.dart`、`pages/playlist_page.dart`、`pages/player_page.dart`、`widgets/comment_list.dart`、`widgets/danmaku_overlay.dart`、`widgets/danmaku_settings_sheet.dart`、`models/danmaku.dart`、`models/danmaku_settings.dart`、`models/danmaku_lanes.dart`、`test/video_rule_index_service_test.dart`、`test/video_rule_page_test.dart`、`test/video_rule_service_test.dart`、`test/danmaku_p_batch_test.dart`、`test/player_fullscreen_drawer_test.dart`、`test/comment_refresh_banner_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.85.0 | **视频规则源接通（N2）：搜索 → 选线路 / 集 → 播放 → 手动换源 / 换线路**。① **原生 HTML 解析**（`services/video_rule_html.dart`，纯 Dart、**不引 html 包**）：手写 tokenizer + 标签栈（实体解码 / void 与自闭合 / `p` `li` `tr` `td` `option` 等隐式闭合 / `script` `style` raw text 整段跳过 / 畸形输入就近闭合、永不抛），CSS 子集（tag / `*` / `#id` / `.class` / `[attr]` 与 `= ~= ^= $= *= \|=` / 后代与 `>` / 逗号分组）+ XPath 子集（`/` `//` `*` `[N]` `[last()]` `[@a]` `[@a='v']`）；求值层复用 `parseSelector` 的结果，支持 `@text/@html/@href/@src/@ownText/@textNodes/@all`、`.N` / `!N`、`||`、`&&`、`%%`、`@` 链式、`##正则##替换`。**伪类 / `contains()` / JSONPath / JS 一律静态判不支持**（`videoRuleSelectorProblem`），绝不「静默取空」。② **`services/video_rule_service.dart`**：`searchAll`（Dio **按字节抓**再走 `decodeTextBytes`，并发默认 4 / 单源 20s / 单源独立 try-catch / **永不抛**；`@keyword` URL 编码替换，没有占位符则追加 `keyword=`）、`loadDetail`（`chapters.roads` 出线路、每条线路内 `chapters.episodes` 出集；按 URL **去重保序**、空线路丢弃、名字重排「线路 N」；抓取失败与「解析不出线路」分开：后者 `ruleLikelyBroken`）、`resolveStream`（转调 N1 嗅探器）。纯函数 `applyRuleKeyword` / `resolveRuleUrl` / `dedupeRuleEpisodes` / `dedupeRuleRoads` 单独可测。③ **三个页面**：`rule_search_page.dart`（按源分组「源名 · N 条 · 状态」、可取消、离开即丢结果、复用 `search_history:keywords`；空态写「规则由你自己导入；本 App 不内置任何视频源」）、`rule_detail_page.dart`（线路 chips + 集列表；**点集才嗅探**，失败按 `timeout/cancelled/notFound/network` 给不同话）、`video_rule_page.dart`（列表 / 启停 / 删除二次确认 / 长按看 JSON / 剪贴板与文件导入；支持单个对象、数组与 `{"rules":[…]}`；同名 id 覆盖时**保留原 enabled**；跳过条目给原因）。④ **播放页 `ExternalStream` 分支**：跳过 B 站取流 / 分 P / 进度 / 历史 / 弹幕 / 雪碧图 / UP 主元数据，`setDataSource(url, format, headers, positionMs)` 直接播；`onCompleted` **自动连播下一集**（失败落错误态）；`onUrlExpired` / `onError` 用同一条规则**重嗅同一集一次**（成功 READY 后预算复位）；底栏只剩「倍速 / 源 · 线路」，面板列出本线路集 + 「重新解析本集」；非全屏下方用「源 + 集列表」替代评论区。**既有三条路径（网络 / 离线缓存 / 本地媒体）零行为变化**（5 格底栏断言与本地媒体用例照旧）。⑤ **合集页**：「本地缓存」卡下方加一张**同规格**「视频源 / 规则驱动的在线视频」通栏卡（同宽同高、不进同一个 Row —— 360dp 三列必然挤爆）。代价是列表头部高 ~113dp：`collection_page_test` / `collection_card_stats_test` / `collection_meta_render_test` 三个文件把测试视口从默认 800×600 改成手机比例 800×1400（**断言一条没改**，只是让「未分类」卡在懒建列表里仍被构建、可拖拽）；`watch_later_entry_test` 新增两条：视频源卡在本地缓存卡下方、同宽同高、点进去是规则搜索页。⑥ **实测（模拟器 `bili_test`，API 35，`adb install -r`，`adb reverse tcp:8080 tcp:8080`）**：宿主机 mock 站点（`/search` → `/detail` 两条线路共 4 集 → `/play/N` 的**媒体地址只写在 JS 的 `fetch()` 里** → `/media/epN.mp4` 真彩条视频）。规则从 SharedPreferences 直灌（`video_rules:list`）→ 搜索得到「N2 Mock 源 · 1 条 · 正常」→ 详情「共 2 条线路 · 4 集」→ 选线路 1 第 2 集：嗅探命中 `/media/ep2.mp4`（页面里没有 `<video>`，证明靠请求拦截）、起播可见画面→ 播完自动切第 2 集（日志 `外部流嗅探 … /play/2`）→ 回详情播第 1 集（8 秒彩条）并在 0:02 截图、拖动进度条 `seekTo 602ms` → 播完自动连播 → 切「线路 2」播第 3 集（`/play/3`、`ep3.mp4`、rgbtestsrc 画面）→ 底栏「源 · 线路」面板（「N2 Mock 源 · 线路 1 / 共 2 集 · 当前第 2 集 / 重新解析本集」）点集切回第 1 集成功。⑦ **实测踩到的两个外部问题（已写进坑 25）**：http 播放页会被 Android 明文策略拦（`ERR_CLEARTEXT_NOT_PERMITTED`，正式包不开 cleartext，规则源必须是 https）；mock 服务单线程时被嗅探掐断的半开连接挡住，起播要等 60 秒（改 `ThreadingTCPServer` 后正常）。测完已清掉 mock 规则 / `adb reverse` / 临时 debug manifest 的 cleartext 开关。 | `services/video_rule_html.dart`（新）、`services/video_rule_service.dart`（新）、`models/external_stream.dart`（新）、`pages/rule_search_page.dart`（新）、`pages/rule_detail_page.dart`（新）、`pages/video_rule_page.dart`（新）、`pages/player_page.dart`、`pages/playlist_page.dart`、`RuleStreamSnifferPlugin.kt`（主文档失败留痕）、`test/video_rule_service_test`（新）、`test/rule_search_page_test`（新）、`test/rule_detail_page_test`（新）、`test/video_rule_page_test`（新）、`test/player_external_stream_test`（新）、`test/watch_later_entry_test`、`docs/DEV_CONTEXT.md` |
| v2.83.0 | **本地缓存视频：多选删除 + 删除提速（含未发布的 v2.82.0 旧数据修复）**。① **冷启动首次删除不再重扫整棵树**（用户报「每次删一个视频要加载很久」）：原生白名单是内存的，App 重启后为空，v2.81.0 的第一次删除会先 `scanTree` 全盘扫描（几百条缓存 = 上千次 query，实测 26 条就要 ~2.6 s）。现在 **页面进页面与每次删除前**把 `last_scan` 里每条的 `entryDirUri` / `groupDirUri` 经新通道方法 `seedAllowedDeleteUris` **一次性播种**（纯内存、去重、只收 `content://` 树内 URI、只服务同一棵树、上限 2000）；原生 `deleteEntries` 的「不在白名单就补扫」**保留兜底**并留 `触发补扫` 日志。实测冷启动后首次删除 **728 ms**（原生 435 ms），logcat 只有 `白名单播种 51 条`、无补扫。② **删除本身**：`deleteDirectories` 先 `pruneNestedTargets`（去重 + 去掉被上层目标覆盖的子目录，避免同文件删两次产生假失败），整组删成功后把子孙 URI 一并从白名单摘掉；`deleteTree` 每层**只 query 一次**（DOCUMENT_ID + MIME_TYPE + SIZE），`SIZE` 只累加文件、目录的 -1 不参与；失败逐条打码（`NO_WRITE_PERMISSION` / `NOT_SUPPORTED` / `PARTIAL` …）便于现场定位。③ **多选删除**：长按任一行进选择模式并选中该行（原长按底部菜单取消，单条删除仍走行尾 ⋮）；顶部「已选 N 项」+「全选/取消全选」，底部「取消 / 删除整组（M 个视频）/ 删除选中的 N 集」；组头复选框 = 选中该组全部分 P（删除仍按集列 `c_*`），「删除整组」传 avid 目录；确认弹窗写清「N 集 / M 个整组」与「释放空间 —（删完才知道）」「不可恢复」；**一次通道调用**传全部目录，部分失败按目录列出且不计入成功数，成功的立刻从列表摘掉并刷新 `last_scan`；选择模式下点行 = 切换勾选、**不播放**；删除期间只把目标行置灰 + 转圈（其它行照常可点，不整页锁死）。④ **v2.82.0（同批未发布）**：`bili_cache:last_scan` 加 `schema`（=2），旧数据（无版本号 / 条目缺删除入口）进页面**自动重扫一次**补齐，失败保留旧列表 + 顶部提示；⋮ **始终渲染**（没有可删目录时菜单里是「重新扫描以启用删除」），避免用户面对一个「没有删除按钮」的列表自己猜。⑤ **实机（模拟器 `bili_test`，API 35，`adb install -r`）**：夹具 = 真实 `96093419`（2 集）+ 24 个改过 bvid/avid/cid 的合成副本（共 26 条 / 174 MB）。冷启动播种 51 条 → 单集删除 728 ms 且释放 6309248 B；多选 3 集一次调用 `目标 3 个，成功 3，释放 18927744 字节`（1.3 s），三个 `c_*` 目录消失、其余 21 个 avid 目录不动；勾满整组后「删除整组」一次 `目标 21 个，成功 21，释放 156117773 字节`（6.6 s），`96093419` 与全部合成目录消失。**顺带实测出只读授权**：这台机器上 v2.80.0 留下的 SAF 授权确实只读，删除逐条回 `NO_WRITE_PERMISSION`（`Permission Denial ... requires MANAGE_DOCUMENTS`），重新选一次目录（授写）后立刻能删 —— 坑 24 的旧备注据此更正 | `BiliCachePlugin.kt`、`services/bili_cache_service.dart`、`pages/bili_cache_page.dart`、`test/bili_cache_service_test`、`test/bili_cache_page_test`、`docs/DEV_CONTEXT.md` |
| v2.81.0 | **本地缓存视频的删除（单集 / 整组，递归删干净）**。① **原生 `BiliCachePlugin`**：`pickDir` 同时要 `FLAG_GRANT_WRITE_URI_PERMISSION` 并持久化 `READ\|WRITE`（SAF 的写权限只能在选目录那一刻一起拿）；`scan` 每条多回 `entryDirUri`（`c_<cid>`）与 `groupDirUri`（avid，条目就长在授权根上时不给），并把这两个目录记进**扫描白名单** `allowedDeleteUris`；新增 `deleteEntries(dirUris)`：**先递归删子项、再删目录**（深度 ≤4、单目录 ≤3000 个文档，超限回 `PARTIAL`）、`COLUMN_SIZE` **先取后删**算释放量（拿不到按 0）、白名单为空时（App 重启后页面用的是 `last_scan`）**先重扫补建**再核一遍才删；错误码 `NO_WRITE_PERMISSION` / `NOT_ALLOWED` / `NOT_SUPPORTED` / `PARTIAL` / `DELETE_FAILED`。② **`services/bili_cache_service.dart`**：模型加 `entryDirUri` / `groupDirUri`（可空 → 老 `last_scan` 隐藏删除入口，条目照常能播），`deleteEntry` / `deleteGroup` / `deleteDirs`，纯函数 `remainingAfterDelete`（整组按 `groupDirUri` + 目录前缀兜底，祖先删了但自己没 `groupDirUri` 的条目也要摘），`applyDelete` 统一做「算剩余列表 + 刷新 `last_scan`」（删完不写缓存，切页回来又冒出来）；`NO_WRITE_PERMISSION` 映射成「这个目录当初只授了只读权限，请重新选择目录（会请求写入权限）」。③ **页面**：分 P 行 ⋮「删除这一集」、组头 ⋮「删除整个视频」（单 P 的组头两个都有），二次确认把范围写死 —— 单集列 `video.m4s / audio.m4s / entry.json / danmaku.xml`，整组写「全部分 P（共 N 集）… 不可恢复」；删除中该行右侧转圈 + 顶部细进度条 + 选目录/重扫置灰；成功 SnackBar「已删除 N 集，释放 X MB」（删空追加「目录已清空」），失败**逐条列原因且不计入成功数**，`NO_WRITE_PERMISSION` 不当成已删除。**故意不做「清空全部」**（一次误触就是几百集，代价太大）。④ **实机（模拟器 `bili_test`，API 35，`adb install -r`）**：真实夹具 `96093419`（`c_164041745` / `c_299371290` 两个 `c_` 目录）→ 单集删除后 `adb shell ls` 只剩 `c_164041745`（`c_299371290` 整个目录连同 `80/`、两个 m4s、`entry.json`、`danmaku.xml` 全没了），`last_scan` 同步成 1 条、`am force-stop` 重开不再出现；整组删除后 `ls /sdcard/Download/amoTV` 为空（`96093419/` 整个消失）；SnackBar 实测「已删除 1 集，释放 22.5 MB」。**旧只读授权的失败路径未能复现** —— 这台机器上 v2.80.0 留下的「只授读」的持久化授权实际带写，删除直接成功了；该分支由 service/page 单测覆盖，代码按最坏情况处理（抛 `SecurityException` 就回 `NO_WRITE_PERMISSION`），见坑 24 的实测备注 | `BiliCachePlugin.kt`、`services/bili_cache_service.dart`、`pages/bili_cache_page.dart`、`test/bili_cache_parse_test`、`test/bili_cache_service_test`、`test/bili_cache_page_test`、`docs/DEV_CONTEXT.md` |
| v2.80.0 | **本地缓存视频（播放 B 站安卓客户端下载的缓存）**。用户手机里 `Download/…/96093419/c_164041745/{entry.json, 80/video.m4s, 80/audio.m4s, danmaku.xml}` 这一套以前在 App 里完全看不见（`Android/data/tv.danmaku.bili/download` 自 Android 11 起任何 App 都读不到，`MANAGE_EXTERNAL_STORAGE` 也不行）。本批：① **原生 `BiliCachePlugin.kt`**（通道 `bili_whitelist/bili_cache`，requestCode **9052**）：`pickDir` 走 `ACTION_OPEN_DOCUMENT_TREE` + `takePersistableUriPermission`（跨进程重启仍可读）；`scan` 用 `buildChildDocumentsUriUsingTree` + `contentResolver.query` **递归**（深度 ≤3、跳过隐藏目录、≤500 条 / ≤4000 个目录并回 `truncated`），凡含 `entry.json` 的目录算一条，多清晰度目录取目录名数字最大的那份（80 > 64 > 32），**只回 `content://` URI、大文件一个字节都不搬**；`readText` 读弹幕 XML（≤8MB）；`forget` 释放持久授权。扫描在单线程 executor 上跑（上千次 query 不能卡主线程）。② **`DashExoPlayer.isLocalUri` 认 `content:`** → 走 `DefaultDataSource`（内部自动分派到 media3 自带的 `ContentDataSource`），播放链路一行没改；不认的话 `DefaultHttpDataSource` 会直接报 `Unsupported uri scheme`。③ **`services/bili_cache_service.dart`**：通道封装（**永不抛** + 错误码集中映射，同 `file_import_service` 约定）、纯函数 `parseBiliEntry`（`entry.json` → `BiliCacheEntry`；`title` 空 → `page_data.part` → 目录名，`cid` 优先 `page_data.cid`、回退目录名 `c_<cid>`，`page` 1 基 → 0 基）、`BiliCacheStore` 管 `bili_cache:tree_uri` / `bili_cache:last_scan`（进页先秒显上次结果、要最新点「重新扫描」）。④ **`pages/bili_cache_page.dart`**：选目录 / 重新扫描 / 已选目录名 + 条目数；按 bvid 归组（同视频多 P 一组，复用 `groupCachedByBvid` 口径）；点条目读 `danmaku.xml` → 进播放页。空态**必须写清三条路**（Android 11 限制不是本 App 权限问题 / 复制到 `Download/amoTV/` / `adb pull`）。⑤ **`PlayerPage` 新增 `LocalMedia`**（`videoUri` + 可选 `audioUri` + 可选本地弹幕）：非空时 `_loadStreamAndPlay` **整段跳过取流**、直接把两条 URI 交给原生 `MergingMediaSource`；进页把弹幕预塞进 `_danmakuCache[cid]`（`_loadDanmaku` 自然命中，取弹幕逻辑零改动）；构造 `WhitelistVideo` 时带**单元素 `pages`**（把 cid 钉死，防进页 view 请求按 P1 串号）。⑥ **合集页入口**：通栏卡「本地缓存 / B 站下载的视频」放在有数据时的**列表 `header`** 与空名单空态的**内容末尾**（数量上等价于「两张账号卡下方」）—— ⚠️ **不放进固定头部**：那一摞每加一行都从列表视口里抠，800×600 的测试宿主上多 68dp 就会把空态/加载态标题顶出视口（`stale_read_visibility_test` 两条断言实测红过）。⑦ **实机（模拟器 `bili_test`，API 35，`adb install -r`）**：把真实夹具 `96093419.zip`（两个 `c_` 目录、同一个 bvid 的 P1/P2）`adb push` 到 `/sdcard/Download/amoTV/` → DocumentsUI 选 `Download/amoTV` → **扫出 2 条**（组头「女装王者 · 1:24 · 1080P · 2 个分 P」）→ 播放**有画面有声音**（logcat `onVideoSizeChanged 1920x1080`，`dumpsys audio` 里本 App uid 的 `AudioPlaybackConfiguration state:started`、44100Hz 立体声）→ 拖进度（`seekTo 60207ms`）→ 退出重进 `已从上次 1:14 继续` → **force-stop 后重开**目录与列表仍在且能直接播第 2 集（持久授权生效）→ 弹幕开关一开就是本地 `danmaku.xml` 的 600 条（`弹幕缓存命中 cid=164041745 600 条`，无网络请求）。⑧ 新增 57 个用例（`bili_cache_parse_test` / `bili_cache_service_test` / `bili_cache_page_test` / `player_local_media_test` 四个新文件 + `watch_later_entry_test` 两条入口断言），既有断言一条没删没放宽 | `BiliCachePlugin.kt`（新）、`MainActivity.kt`、`DashExoPlayer.kt`、`services/bili_cache_service.dart`（新）、`pages/bili_cache_page.dart`（新）、`pages/player_page.dart`、`pages/playlist_page.dart`、`test/bili_cache_*_test.dart`（新）、`test/player_local_media_test.dart`（新）、`test/watch_later_entry_test.dart` |
| v2.79.0 | **书源请求选项（POST / body / headers / charset）+ `{{…}}` 地址模板 JS（I4 批）**。这两项比 JS 能力更靠底层：`searchUrl` 写成 `"…?q={{key}},{"method":"POST","body":"…"}"`（617 源能解析出合法选项、413 个是 POST）以前被整串当 URL，拼出来的地址带花括号、从来没发出过正确请求；地址模板里是 JS（`{{page-1}}` / `{{book.name}}`）的源被整源判死。① **`request_options.dart`（纯 Dart）**：`parseRequestSpec` 按**最后一个能 jsonDecode 的 `,{`** 拆「地址 / 选项」，坏 JSON **退回整串当地址 + warning**（99 个源是这种），整条 `<js>`/`@js:` 不拆；字段 `method` / `body` / `headers` / `charset` / `webView` / `type`（后两个只记录）。② **两种 `{{…}}`**：白名单变量同步替换（`{{key}}` URL 编码、`{{page}}`/`{{baseUrl}}` 不编码、`{{tab}}` 仍不换）；JS 表达式交给引擎新增的 `evalUrlTemplateJs` 在**空白页**上求值（绑定只有 baseUrl / key / page / book / source），`document`/`window`/`location`、ajax、变量表、DOM 桥、JSONPath、整条 `<js>` 一律判不可跑并说清原因；求值结果原样拼接，**为空 / 抛错就不发请求**（不发半截地址）。③ **引擎 `fetchHtml` 加 `method` / `body`**：POST 的 content-type 判据 = 显式 header > body 是合法 JSON → `application/json` > `application/x-www-form-urlencoded`；GET 路径一行没改；`charset` 仍只做解码提示，**但 body 有中文 + GBK 时明确报不支持**（Dart 没有 GBK 编码器，硬发 UTF-8 字节只会得到 200 的空结果页）。④ **接线**：搜索 / 目录（`toc.url` + `toc.pages`）/ 正文（`content.url` + `content.nextPage`）/ 详情（`detail.url`，以前根本没执行这个字段）四处共用 `resolveRequestField`；`@detailUrl` / `@chapterUrl` / `@page` 先替换再拆选项；健康检测的验证页复核改成与真实搜索同形（POST 源不再用 GET 复核）。⑤ **判定同源**：`legado_compat.jsUsageOf` 先拆选项再判模板，`urlTemplateUsesJs` 删除（改为 `inspectUrlTemplate` + `resolveRequestField` 报具体原因）；`runnableJs` 起把「地址模板可求值」算进可跑。⑥ **审计重算**（同一份 2483 源）：可搜索 1079（43.5%）→ **1100（44.3%）**，被 JS 挡 889→868；地址模板 JS 从 504 降到 431，其中 105 个源的模板现在可求值。**「可搜索」只 +21 是因为审计口径只看「规则能不能被解释」——1100 个里 400 个带请求选项（266 个 POST），这批以前算可搜索却发不出正确请求，本批之后才真能搜**。⑦ **实机（模拟器 `bili_test`，`adb install -r`）**：真实 POST 源这批网络下一个都到不了（69shu 超时 / ishuquge 301 / biquge2023 域名已变影视站 / qishuzw 无匹配），改用宿主机自建 POST 接口：POST 源搜到 2 条、地址模板 JS 源搜到 1 条，服务端日志留下 `POST /search body=searchkey=i4&p=1 content_type=application/x-www-form-urlencoded x_opt=i4` 与 `GET /js?p=0&q=i4`。新增 56 个用例（`request_options_test` 新文件 + 引擎 POST 形态 / 搜索 POST 与模板 / 目录 / 正文），既有断言只改了一条（URL 字段 JS 从「一定不可跑」改为「表达式可跑、整条 JS 不可跑」，已按契约变更加注释）。⑧ **同版本内另修：分卷目录「每一章都带第一卷」**。字段位置的 XPath 是**绝对路径**（`//x` 从文档根求值，`document.evaluate` 传节点无效），于是章名规则`//dt[@class='vcss']/text()&&tag.a@text`（卷名 + 章名）让 57 章全变成「第一卷 XXX」；`js_builder._specMap(..., relative: true)` 在字段 / 链式段 / 回退链 / 并列分支里把`//x` 补成 `.//x`（列表规则保持整页查询，`(//div)[1]` 原样），`_loadVolumes` 把「卷名」与「每卷 innerHTML」从两次 `queryFields` 合成一次 `queryFieldMap`（同一批节点，对齐由构造保证）。实机（模拟器 `bili_test`，宿主机三卷 57 章夹具 + `adb reverse`）：回退修复时平铺源逐条「第一卷 琪琪 / 第一卷 休息室 …」（与用户截图逐字一致），恢复后为「琪琪 / 休息室 / …」；分卷源显示「3 卷 · 第一卷 11 章 / 第二卷 23 章 / 第三卷 23 章」。新增 6 个用例（`book_rule_js_builder_test` 4 / `book_detail_service_test` 2），既有分卷用例只按新的「一次查询」形态改了夹具，断言一条没放宽。 | `services/book_rule/request_options.dart`（新）、`services/book_rule/rule_engine.dart`、`services/book_rule/legado_compat.dart`、`services/book_search_service.dart`、`services/book_detail_service.dart`、`services/book_content_service.dart`、`services/book_source_health_service.dart`、`app/tools/js_rule_audit.dart`、`test/request_options_test.dart`（新）、`test/book_rule_engine_test.dart`、`test/book_search_service_test.dart`、`test/book_detail_service_test.dart`、`test/book_content_service_test.dart`、`test/legado_compat_test.dart`、`services/book_rule/js_builder.dart`、`test/book_rule_js_builder_test.dart` |
| v2.78.0 | **书源静态 JS 接线 + `text.` / `%%`（I3b 批）**。I3a 的内核（分类器 / 白名单 / 沙箱）此前只产判定、不接线，用户可见行为为零；这一批把它接进搜索 / 详情 / 目录 / 正文，并按 legado 源码补两种语法。① **一次查询只载一次页**：`queryFieldMap` 新增可选 `bindings`，选择器列与**逐行** JS 列合成一段脚本（`js_builder.buildQueryFieldsMixedJs`）—— 节点只查一遍，JS 字段**每个节点各跑一次**（`js_rule.buildJsRunnerFactory` 编一次调 N 次）；逐字段载页是 6 倍等待，逐行 `evalJsRule` 是 N 倍往返。② **两种脚本形态都能跑**：语料里大量脚本是裸表达式（`'https://m.x'+result`、`result.match(/(\d+)\/)[1]`），`new Function` 会把它们当语句丢掉（返回 undefined）→ 工厂先用 `eval(__src)` 取**完成值**（Rhino `script.eval` 语义），取不到再退回 `new Function`（那条路支持顶层 `return`）。③ **`result` 初值不转绝对**：`h2@a@href@js:'https://x'+result` 的 result 应是页面里的 `/book/123/`；先转绝对会拼出 `https://xhttps://m…`（整列详情页打不开，实测踩到）。④ **`text.` / `%%` 按 legado 源码实现**：`text` = `getElementsContainingOwnText`（ownText、needle 只取到第一个 `.`）；`%%` = **按行交错**、外层取第一支长度、后面的支多出来的行丢掉；`%%` 与 `&&` 同时出现按**先出现的**切（`elementsType`）。⑤ **收紧判定**（避免静默错值）：`result.select()/attr()/parentNode()` 这类 DOM 桥、`book.`/`source.`/`chapter.` 上**没绑定**的属性（`'x'+book.tocUrl` 会得到 `xundefined`）、`cookie.`/`cache.`/`eval(`、`{{@@a@text}}` 这种**嵌套规则模板**、**可见死循环**（`while(true)`/`for(;;)`，实测会把整个 WebView 卡死、只能重启 App）；`blockReason` 给审计工具分档。⑥ **阶段判定**：`jsUsageOf(source, stage)` 只看那一段（只有 `toc.url` 是 JS 的源不再被搜索判死）；能力档 `sourceCapabilityOf` = 可搜索 / 静态 JS / 需 JS。⑦ **健康状态**加 `needsAjax`（与「需 JS」分开：一个等版本、一个要改源），`unsupportedJs` 语义收窄成「补个函数也补不出来」；**静态 JS 的源真的去探测**，「检测全部」不再跳过它；书源页每行加能力角标，搜索页脚注改成「需要 JS 的书源（ajax / 变量表）」。⑧ **载页不再死等 `onPageFinished`**：真实书站挂外链 jQuery / 封面图，8 秒都等不到（阅友小说、零零小说实测都卡这一步）→ 改成轮询 `document.readyState`（`complete` 立刻放行，2.5 秒后 `interactive` 也放行），并用注入的 `<meta name="amotv-load" content="token">` 确认「是这一页」（`loadHtmlString` 的 Future 早于 commit，否则会读到上一页的 `complete`）。⑨ **审计重算**（同一份 2483 源）：可搜索 **754（30.4%）→ 1079（43.5%）**，被 JS 挡 1176→889，被选择器语法挡 43→**5**；分类表新增 `jsStaticRunnable` **252**、`jsTransformOnly` 503→252。剩余不可搜：地址模板是 JS 504、变量表 358、与 `\|\|`/`&&` 混写 329、列表规则是 JS 192、`{{…}}` 套规则 153、ajax 148、其它接口 145、JSONPath 27。⑩ **实机（模拟器 bili_test，`adb install -r`）**：真实语料源 **零零小说**（`jsStaticRunnable`，封面地址是 `<js>` 算的）搜「凡人」→ **100 条 + 封面**；`while(true)` 源被静态拦下（脚注点名）；`var t=Date.now(); while(Date.now()-t<6000){}` 源报「JS 规则执行超过 3 秒，已终止」而**同批的零零小说照常 100 条**。⑫ **索引选择页**同样分三档：`BookSourceIndexResult` 加 `staticJsKeys`（`staticJs` / `staticJsCount`），行角标「静态 JS」不再被「只看能直接搜索的」筛掉，汇总写「另有 N 个用静态 JS，本版能搜」。⑬ 契约变更（既有断言改写，不是删）：`text.` / `%%` 从 `unsupported` 改为可执行；`book_rule_selector_test` 的「链上任一段不支持」改用 `regex:` 空源验证同一铁律；页面 / 健康测试里「静态 JS 源被判死」的夹具换成 `java.ajax` | `services/book_rule/selector.dart`、`js_rule.dart`、`js_builder.dart`、`legado_compat.dart`、`rule_engine.dart`、`services/book_search_service.dart`、`book_detail_service.dart`、`book_content_service.dart`、`book_source_health_service.dart`、`pages/book_search_page.dart`、`pages/book_source_page.dart`、`app/tools/js_rule_audit.dart`、`test/js_rule_test.dart`、`test/book_rule_selector_test.dart`、`test/book_rule_js_builder_test.dart`、`test/legado_compat_test.dart`、`test/book_search_service_test.dart`、`test/book_detail_service_test.dart`、`test/book_content_service_test.dart`、`test/book_source_health_service_test.dart`、`test/book_search_page_test.dart`、`test/book_source_page_test.dart` |
| v2.77.0 | **书源选择器补语法（I2 批）：链式 / 索引 / `&&` 并列 / 扩展取值**。先量后做 —— `app/tools/js_rule_audit.dart` 加 `--selectors` 模式（**import 真的 `selector.dart`**，不再维护第二份判定；参数可以是 URL 也可以是本地文件），对同一份 2483 个去重源、27175 条非 JS 执行字段规则串统计出语法特征：链式 58.6%、`.N` 59.4%、`!N` 15.7%、`&&` 25.1%、`@属性名` 42.0%、`@textNodes` 18.2%、`text.` 1.4%、`%%` 0.2%。按这张表只做高频且语义能从 legado 源码确认的：① **`@` 链式**（`p.1@a.0@text` / `class.grid@tag.tr!0`）：`selector.dart` 按 `@` 切段逐段收窄（引号 / 括号 / `##` 内不切，XPath 属性轴 `/@content` 不切），`js_builder` 的 `queryAll` 递归展开；② **索引**：`.N` = **选**、`!N` = **排除**（legado `ElementsSingle` 两个分支的原义，`.0:1:2` 是索引列表，负数从末尾数），`applyIndex` 在每一段上生效；③ **`&&` 并列**：各支取一遍后按 `\n` 拼（`getStringList` 的 `addAll` + `getString` 的 `join("\n")`），`legadoSelector` 不再把 `&&` 判死；④ **取值后缀扩展**：最后一段裸词当属性名（`@content` / `@data-original`，语料 1044 源）、`@ownText` / `@textNodes` / `@all`、`children`、只有 `##正则##替换` 的规则退化成「取自身」、`##…##替换###` 按 legado 的第 4 段切「只替换第一个」；⑤ 段尾裸标签名（`@li` / `@a` / `@tr`，660 源）当**链式段**而不是属性名 —— 那些规则在 legado 里是 `attr("li")` 恒空，当链式只多跑通不会弄坏（`kLegadoChainTags` 故意不收 `title` / `style` / `value`）。**明确不做**：`text.xxx`（1.4%，报 `text`）、`%%`（0.2%，报 `interleave`）、`@get:` / `@put:`（改判「需要 JS」，原来错报「语法不认识」）。⑥ **效果**：真正可搜索的源 **495（19.9%）→ 754（30.4%）**，被选择器语法挡的源 302（12.2%）→ **43（1.7%）**；剩下 43 个里 `@get:` 31、`text.` 9、`%%` 3。⑦ 验证：新增 34 个用例（真实语料规则串做夹具，不是理想形态）；`flutter test` 没有 JS 引擎，所以另用 `node` + 几十行假 DOM 跑生成的脚本，验了「`!0` 跳过第一行 / `.2` 选中第 3 个 / `&&` 按 `\n` 拼 / `@textNodes` / `children` / `###` 只替换一次」六件事。⑧ 契约变更（一条既有断言）：`legadoSelector('… && …')` 从 `unsupported` 改为可执行（`&&` 真支持），断言改成「两支都在 `concat` 里」并补 `%%` 仍不支持的断言 | `services/book_rule/selector.dart`、`services/book_rule/js_builder.dart`、`services/book_rule/legado_compat.dart`、`app/tools/js_rule_audit.dart`、`test/book_rule_selector_test.dart`、`test/book_rule_js_builder_test.dart`、`test/legado_compat_test.dart` |
| v2.76.0 | **书源 JS 判定精确化（P0）+ 真实语料抽样审计（I1 批）**。① 新工具 `app/tools/js_rule_audit.dart`（纯 `dart:` 标准库，`dart run app/tools/js_rule_audit.dart` 直接跑，可选 `--json <仓外路径>`）：拉 4 个公开索引、按**本 App 实际执行的字段**把每个源分成 `noJs` / `jsInUnexecutedField` / `jsTransformOnly` / `jsUnsupportedApi` / `jsNeedsJsonPath` / `jsNeedsAjax`，打五张表（总量、各分类 top10、`java.*` 频次、三种 JS 写法占比、需 ajax 的源里同时需 JSONPath 的比例）。**语料与产物不入库**。② 真实数字（2483 个去重源，2026-11-23）：`noJs` 48.8%、`jsInUnexecutedField` 2.4%、`jsTransformOnly` 20.3%、`jsUnsupportedApi` 2.8%、`jsNeedsJsonPath` 14.4%、`jsNeedsAjax` 11.3%。旧口径（扫整份 raw）判死 50.6% ≈ 流传的「51%」；新口径 48.2%，P0 净救回 **60 个（2.4%）**。门槛：P0+P1 覆盖 22.7% ≥ 20% → 值得做；ajax+jsonPath 25.7% < 60% → P2 不是唯一路径。`jsTransformOnly` 里 496/503 不调任何 `java.*`。③ `legado_compat.dart` 新增 `JsUsage{executedJs, unexecutedJs, executedFields, blockedApis}` 与 `jsUsageOf(source)`：只有 `search.*` / `detail.*` / `toc.*` / `content.*` 里会执行的字段有 JS 才判死；`exploreUrl` / `loginUrl` / `checkKeyWord` / `init` / `preUpdateJs` / `ruleExplore.*` / `ruleContent.replaceRegex` 里的 JS 不算（`raw` 里已映射字段仍扫一遍并按模型字段名去重，手搓源也不漏判）。`usesJs` 变成 `jsUsageOf(...).executedJs` 的**薄视图**（签名不变，5 处调用点零改动）。④ UI 口径统一：书源管理页每行加「部分 JS（不影响搜索）」小字（这类源照常被「检测全部」探测）；索引选择页筛选文案改「只看能直接搜索的」，`BookSourceIndexResult` 加纯增量 `partialJsKeys` / `partialJs(s)` / `partialJsCount`，行角标分「需 JS」（红）与「部分 JS」（accent）；健康检测与搜索失败文案改成点名具体字段（`search.list 等需要 JS 规则…`）。⑤ 契约变更（两条既有断言）：`checkKeyWord` 里的 JS 从「判死」改为「不判死 + 记 `unexecutedJs`」；并补 `ruleSearch.bookList` 用 JS 仍判死的断言。原以为会冲突的 `detail.wordCount` 断言**保持原样**——`book_detail_service._detailFields` 确实会执行它，属于执行字段。⑥ 端到端：抽样里的 `手机小说下载网`（`ruleBookInfo.init` 里 `org.jsoup` + `java.ajax`，搜索/目录/正文全是普通 CSS）作为真实语料 fixture 进单测；真实页面 `curl` 验证 `search.php?...searchkey=凡人` 200、`.listBox ul li` 命中 100 条（书名可读）。**已知边界**：不少源在不依赖 JS 的同时还用了 `@tag.` / `@a.0` / `p.1@a.0@text` 这类本版不认的选择器写法，P0/P1 不解决这些 | `services/book_rule/legado_compat.dart`、`app/tools/js_rule_audit.dart`（新）、`services/book_source_index_service.dart`、`services/book_source_health_service.dart`、`services/book_search_service.dart`、`pages/book_source_page.dart`、`pages/book_source_picker_page.dart`、`pages/book_search_page.dart`、`test/legado_compat_test.dart`、`test/book_source_index_service_test.dart`、`test/book_source_picker_page_test.dart`、`test/book_source_page_test.dart`、`test/book_search_page_test.dart`、`docs/DEV_CONTEXT.md` |
| v2.75.0 | **网络书源接 GBK 解码 + 自动判定**（H 批）。① `WebViewRuleEngine.fetchHtml` 不再 `utf8.decode(allowMalformed: true)` 一把梭，字节交给 `utils/text_decoding.dart` 的 `decodeTextBytes`（与本地 TXT 导入**同一套判定**，不写第二份）：BOM → UTF-16 → **严格 UTF-8** → UTF-8 只坏 ≤1% 字节 → GBK（先信提示、再自动）→ 兜底；关键改动是**严格 UTF-8 排在「声明 gbk」之前**（站点改版只改输出不改声明，「声明 gbk 实际 utf-8」比反过来常见，硬解 GBK 得到的是「能解但全是生僻字」——乱码比例兜不住这种错）。hint 优先级 **HTTP 响应头 charset > 书源 `charset` 字段**（响应头是站点这次响应自己说的），`parseHeaderCharset` 解析 `content-type` 的 `charset=`（引号 / 大小写 / 多余参数都容忍）。② 判定事实带出两个字段：`lastDecodeEncoding`（实际编码）与 `lastDecodeWarning`（两句人话：「这个书源疑似 GBK，已按 GBK 解码」/「解码后仍有乱码，正文可能不完整」；站点自己声明了 GBK 不提示）；两者都只记**最近一次**抓取，所以正文 / 目录服务改成**每页抓完当场收下**（后一页成功不会盖掉前一页的告警；正文服务还顺手去掉了循环外那次重复收集）。③ UI：`BookSearchGroup` 加纯增量字段 `decodeNote`（`decodeNoteFor` 压成「编码：GBK」/「解码有乱码」/「编码：GBK（仍有乱码）」，正常 UTF-8 为 null），搜索页只在**分组标题下**显示一行小字；阅读页滚动模式在正文末尾加一段小字、分页模式并进最后一页（原来只显示 `partial`，`warning` 根本没渲染）；详情页复用既有 `warning` 链路。④ 书源管理页每行加一行「编码：GBK / 编码：自动」（`charsetLabelOf`：GBK 家族别名统一显示 GBK，utf-8 与没写都显示「自动」——模型默认值就是 utf-8，两者在判定上行为一致）；`fromLegado` 加注释说明 legado 的 BookSource 没有 charset 字段（它自己嗅探），正常 legado 源一律自动判定，读 `bookSourceCharset` 只为兼容少数第三方导出。⑤ 可测性：`WebViewController` 在 `flutter test` 里构造即抛，所以引擎的 controller 改成**懒建**（`fetchHtml` 只走 Dio），单测能注入假 Dio 适配器直接断言「GBK 字节 → 正确中文」。⑥ 实机（模拟器 `bili_test`，2026-11-23，`adb install -r`）：宿主机起一个只吐 GBK 字节、不带 charset 的页面 → 搜索得到 2 条中文书名（斗罗大陆 / 吞噬星空），分组标题下显示「编码：GBK」；实机上发现「疑似 GBK」被压成「仍有乱码」，于是把两句告警抽成 `kDecodeGbkGuessWarning` / `kDecodeGarbledWarning` 常量分开处理。新增 21 个用例（`text_decoding` 5 / `book_rule_engine` 9 / `book_search_service` 4 / `book_search_page` 1 / `book_source_page` 1 / `book_source_import` 1），既有断言一条没删没放宽 | `services/book_rule/rule_engine.dart`、`utils/text_decoding.dart`、`services/book_search_service.dart`、`services/book_content_service.dart`、`services/book_detail_service.dart`、`models/book_source.dart`、`pages/book_search_page.dart`、`pages/book_source_page.dart`、`pages/book_reader_page.dart`、`test/book_rule_engine_test`、`test/text_decoding_test`、`test/book_search_service_test`、`test/book_search_page_test`、`test/book_source_page_test`、`test/book_source_import_test` |
| v2.74.0 | 一次发版覆盖三批：**PDF 本地书**（F1）、**MOBI 本地书**（G，本条）与 EPUB / 解析器分派那批的收尾。**MOBI**：① `utils/mobi_reader.dart`（纯 Dart，无 Flutter 依赖）：`PdbFile.parse`（78 字节头 + 记录表，记录无长度字段 → 任何偏移越界都抛可读异常）、`parseMobiHeader`（compression / textLength / recordCount / recordSize / encryption / textEncoding / fileVersion / extraDataFlags / full name）、`palmdocDecompress`（LZ77：`0x01–0x08` 字面量组、`0x80–0xBF` 空格 + 字符对、`0xC0–0xFF` 11 位距离 + 3–10 长度；截断 / 回溯距离 0 或越界 / 解出超长都抛异常，不会死循环）、`trimTrailingEntries`（记录尾部附加数据，条数 = `extraDataFlags` 置位数、长度 = 末尾反向变长整数）、`exthValue`（100 作者 / 503 书名，坏了返回 null）、`decodeCp1252`（0x80–0x9F 单独一张 32 项表，**不用 latin1**）。② `MobiBookParser`：支持 compression 1 / 2；**17480（HUFF/CDIC）明确拒绝**并提示用 Calibre 转 EPUB；按 `textLength` 截断、逐条剥 trailing entry 再解压；UTF-8 解出大量 U+FFFD 回退 cp1252 并记 warning；正文复用 `restoreParagraphs(html,'block')`（先删 `<head>`，与 EPUB 同一套清洗）；章节按 `<mbp:pagebreak>` 切段 + 每段首个 `<h1>`–`<h3>`（或 class 含 `chapter`/`ctitle`/`title` 的 `<p>`）启发式命名，≥2 段带标题才用这套，否则退 `splitTxtChapters`，再不行按 3000 字分块；书名 EXTH 503 > full name > PalmDB 名 > 文件名，作者 EXTH 100；**AZW3/KF8 明确拒绝**（`fileVersion >= 8`，或记录里出现 `BOUNDARY` / `FDST`）——不半解析，避免「能打开但全是乱码」；原文件 ≤ 100MB、解压后正文 ≤ 64MB。③ 接入：`dispatcher` 认 `mobi` / `azw` / `prc`（`azw3` 故意不认，`unsupportedMessage` 直接给「在 Calibre 里转成 EPUB 再导入」）；`FilePickerPlugin` 的 `EXTRA_MIME_TYPES` 加 `application/x-mobipocket-ebook` / `application/vnd.amazon.ebook`，MIME→扩展名兜底认 `mobi` / `azw3`；书架角标与导入提示复用 `format.toUpperCase()`（自动出现「MOBI」「共 N 章」）；`_cleanName` 改为复用 `titleFromFileName`（原来另抄了一份 txt/epub/pdf 后缀名单，导致书架出现「mobi_g_test.mobi」）。④ 测试：`test/mobi_reader_test.dart`（PDB 边界 / PalmDOC roundtrip + 畸形输入 / cp1252 / EXTH / trailing entry / KF8）、`test/mobi_book_parser_test.dart`（3 章中文书、无标题退化、cp1252、HUFF / DRM / KF8、损坏文件）、`test/mobi_test_builder.dart`（现造夹具，**不往仓库放二进制样本**），本地书导入链路另加 MOBI 两条（落盘 format/书名/目录 + 重复导入幂等）。**已知限制**：没解析 NCX，章节标题是启发式 | `utils/mobi_reader.dart`（新）、`services/local_book_parser.dart`（`MobiBookParser`）、`services/local_book_store.dart`（`_cleanName` 复用后缀表）、`services/local_book_import_service.dart`、`pages/reading_page.dart`（提示文案）、`android/.../FilePickerPlugin.kt`、`test/mobi_reader_test.dart`（新）、`test/mobi_book_parser_test.dart`（新）、`test/mobi_test_builder.dart`（新，辅助文件）、`test/local_book_parser_test.dart`、`test/book_local_import_test.dart` |
| v2.73.0 | 一次发版覆盖三批：**EPUB + PDF 本地书** 与 **内置精选书源 + 可用性检测**。① **解析器按格式分派**：新抽象 `LocalBookParser`（`format` / `canParse` / `parse`）+ `TxtBookParser` / `EpubBookParser` / `PdfBookParser` + `LocalBookParsers.dispatcher`，统一产出 `ParsedLocalBook{title, author, format, chapters[{title,text,imagePage}], coverBytes, idSeed, warnings, meta, sourcePath, pageWidth, pageHeight}`；需要**原文件路径**的格式（PDF）实现能力接口 `FileBasedLocalBookParser.parseFile`，导入服务用 `is` 分流，TXT / EPUB 照旧 `parse(bytes)`；加 MOBI / AZW3 / UMD 只需新增实现并在 `parsers` 挂一行。② **EPUB**：`archive` 解 zip → `META-INF/container.xml` → OPF 的 `dc:title` / `dc:creator` / manifest / **spine 顺序**（章节顺序只看 spine，不看文件名）→ 标题取 EPUB3 `nav.xhtml`、退 EPUB2 `toc.ncx`、再退「第 N 章」→ 每章 XHTML 复用 `restoreParagraphs(html,'block')`（先删 `<head>`）→ 封面取 `<meta name="cover">` 或 `properties="cover-image"`；路径按 OPF / nav 各自目录解析（`%20` 解码、`..` 归一、大小写兜底）；**手写极简 XML 扫描器**（`xml` 只是间接依赖，直接 import 会红门禁）；防 zip bomb 按 entry 声明的 size 记账（单章 8MB / 全本 200MB，`EpubLimits` 可注入），解压后再校验一次。③ **存储 schema 2**：`manifest.json` + `chapters/N.txt`（一章一文件）+ 可选 `cover.jpg|png`，`LocalChapter` 从 `{start,end}` 变 `{file}`；**v1 惰性迁移**（读到旧 manifest 时按偏移切开写新章文件、**最后**才写新清单，任一步失败原样退回 v1 可读路径，成功后删 `book.txt`）；书 id 仍 `localBookIdFor(书名, idSeed)` —— TXT 的 seed 是全文（与 v2.72.0 逐字节一致），EPUB 是「文件名 + zip 字节数 + 首 2KB」，PDF 是「文件名 + 字节数」。④ **PDF（下拉式漫画）**：新 `PdfRenderPlugin.kt`（通道 `bili_whitelist/pdf`，`MainActivity` 手动注册）用系统 `PdfRenderer` 把一页渲染成 PNG 写进 `<filesDir>/reader/pdfcache/<书id>/<页号>@<宽>.png`，**只回路径**；单线程 executor + `synchronized` 串行，`PdfRenderer` / `ParcelFileDescriptor` / `Page` 全部成对关闭；`PdfBookParser` **不解析文字**，`chapters` = 每页一条 `{title: 第 N 页, imagePage: true}`（没有 `chapters/N.txt`），封面取第一页 400 宽，页数 ≤ 3000、原文件 ≤ 100MB，原文件另存 `book.pdf`（manifest 的 `sourceFile`）；`BookContentResult.imagePath` 非空即图片页 → `Image.file` 铺满可用宽、纵向可滚、失败可重试，按钮换「上一页 / 下一页」+「第 N / M 页」，`pageMode == paged` 强制逐页滚动并提示「PDF 只能逐页浏览」；`planPdfCacheEviction` 纯函数（300MB / 每本 500 页，mtime 最旧先删，`keepPath` 即当前页永不删，2 分钟节流）；删书按同一 cacheKey 清 `pdfcache/<id>/`，覆盖导入也清一次；`FilePickerPlugin` 的 MIME 加 `application/pdf`，导入提示「（PDF，共 N 页）」、书架角标 `PDF`。⑤ **内置书源**：`example_sources.dart`（常量名仍是 `kExampleBookSources`）从 1 条变 2 条 —— 新增 **维基文库（中文经典）**（搜索 `/w/index.php?search={{key}}&ns0=1&fulltext=1` + `ul.mw-search-results > li`，书名/链接用 `div.mw-search-result-heading a:not([title*="/"])` 排掉章节子页面；目录直接取图书页 `ul li a[title*="/"]`；正文 `div.mw-content-ltr.mw-parser-output` + 6 条清洗规则），**标准电子书**保留并复核；每条选择器都 `curl` 真页点数（维基：搜索 20 条 / 三國演義目录 123 条 / 正文 1 容器；SE：搜索 12 条 / 目录 12 章 / 正文 1 个 section），评估后排除 Gutenberg（503）/ ctext（Cloudflare）/ en.wikisource（版本页无目录）；管理页文案改「添加内置书源」，同名源不覆盖。⑥ **可用性检测**：`book_source_health_service.dart` 的 `probe` 复用 `BookSearchService` **真搜一次** → `ok` / `noResult` / `blocked`（401/403/407/412/429/451 或 HTTP 200 验证页，`noResult` 时**多抓一次**复核）/ `networkError` / `unsupportedJs`（`usesJs` 判定，不发请求）/ `badRule`；`probeAll` 并发 2、可取消、带进度；结果单 key `reader:source_health` 存 200 条（按 `at` 裁最旧，坏数据回空表，**不进 Gist**）；纯函数 `classifyGroup` / `summarizeSearchFailures`；管理页每行状态角标 + 长按「检测这个源」、AppBar「检测全部书源（较慢）」只测 `enabled && !usesJs`，清空书源连带清检测结果；搜索页分组标题显示上次检测结果、0 条时区分「没搜到」与「可能已失效（上次检测：被拦）」、整页 0 条给归类汇总；增量字段 `RuleEngineException.statusCode`、`BookSearchGroup.httpStatus` / `errorKind`（既有调用点零改动） | `services/local_book_parser`（新）、`services/local_book_store`（升 schema 2 + v1 惰性迁移 + PDF）、`services/local_book_import_service`、`services/local_chapter_loader`、`services/chapter_content_loader`、`services/book_content_service`、`services/pdf_renderer_bridge`（新）、`services/pdf_cache_policy`（新）、`services/book_source_health_service`（新）、`services/book_rule/example_sources`、`services/book_search_service`、`services/book_rule/rule_engine`、`pages/book_reader_page`、`pages/reading_page`、`pages/book_source_page`、`pages/book_search_page`、`android/.../PdfRenderPlugin.kt`（新）、`MainActivity.kt`、`FilePickerPlugin.kt`、`test/txt_book_parser_test`（新）、`test/epub_book_parser_test`（新）、`test/local_book_parser_test`（新）、`test/local_book_store_test`、`test/book_local_import_test`、`test/reading_page_local_import_test`、`test/pdf_book_parser_test`（新）、`test/pdf_cache_policy_test`（新）、`test/pdf_local_book_test`（新）、`test/pdf_book_import_test`（新）、`test/book_source_health_service_test`（新）、`test/example_book_source_test`、`test/book_source_page_test`、`test/book_search_page_test`、`docs/DEV_CONTEXT.md` |
| v2.72.0 | 一次发版覆盖三批：左右翻页 + 本地 TXT 导入 + 本地书阅读与删除。① **左右翻页**：`reader:settings` 加 `pageMode`（`scroll` 默认 / `paged`），正文按可用宽高用 `TextPainter` 二分切页、`PageView` 承载，前后哨兵页实现「末页再滑 = 下一章 / 首页前滑 = 上一章」，页码 `3 / 12`；分页模式不可选中（横滑与选字抢手势，取舍写进注释）；`ReadingProgress.pageIndex` 存页内位置，字号变化按比例落回相近页；顶栏加「翻页方式」切换并落盘。② **本地 TXT 导入**：纯 Dart GBK 解码（码表由 Python 生成）+ 自动编码判定（BOM / UTF-16 嗅探 / 严格 UTF-8 / GBK）、中文网文章节切分（第X章·回·节·卷·集 / 楔子番外 / Chapter N；无标题按 3000 字分「第 N 节」）、本地书落盘 `reader/local/<id>/`（正文一份 + 章节偏移）+ 书架伪 URL `local:<id>`、原生 `pickBookFile`（流式拷到私有目录，100MB，requestCode 9051）、阅读页「导入本地书」（Wrap 防溢出、导入中禁用）。③ **本地书阅读与删除**：阅读页抽 `ChapterContentLoader`（网络 / 本地两种实现），本地书与网络书共用同一页（不建 WebView 引擎、不查章节缓存、不请求网络、不显示缓存入口），`source` 改为可空但既有调用点零改动；书架点本地书按 `getBook(id).chapters` 拼目录直接进阅读页并按 `reader:progress` 续读，文件丢失弹「本地书籍文件已丢失」+「从书架移除」；长按删除连带清 `reader/local/<id>/` + 章节缓存 + 书架项（先删文件，删不掉不动书架）；书架行加「本地」角标 | `services/book_paginator`（新）、`services/chapter_content_loader`（新）、`services/local_chapter_loader`（新）、`services/local_book_store`（新）、`services/local_book_import_service`（新）、`utils/text_decoding`（新）、`utils/gbk_table`（生成物）、`utils/txt_chapter_splitter`（新）、`app/tools/gen_gbk_table.py`（新）、`book_reader_page`、`reading_page`、`bookshelf_store`、`FilePickerPlugin.kt`、`test/book_paginator_test`（新）、`test/local_chapter_loader_test`（新）、`test/book_reader_page_local_test`（新）、`test/reading_page_local_import_test`（新）、`test/book_reader_page_test`、`test/bookshelf_store_test` |
| v2.71.0 | 离线缓存（章节级 / 原子写 / 双校验）+ 阅读进度条 + 4 处实机修复；首版工程文档与本机门禁脚本 | `book_content_service`、`chapter_cache_store`、`book_reader_page`、`app/tools/gate.sh`、`AGENTS.md`、`docs/DEV_CONTEXT.md` |
| v2.70.0 | 阅读模块收尾：底栏 edge-to-edge 修复（`viewPadding` 内缩，不是只包 SafeArea）；书源从本地文件导入（SAF，8MB 上限，BOM 处理）；书源索引下载 + 选择页（2486 个去重源，上限 200，标出 `@js` 不支持）；书源名清洗；「清空书源」 | `reading_page` / `book_detail_page` / `book_search_page` / `book_source_page` / `book_source_picker_page`、`file_import_service`、`book_source_index_service`、`FilePickerPlugin.kt` |
| v2.69.0 | 底栏「日程」换成「阅读」（书源驱动阅读器）；多源搜索（并发 4、单源 20s）、分组/合并视图；详情目录、正文阅读、书架；规则四段 + 选择器语法；示例书源；修 `runJavaScriptReturningResult` 多层剥壳 | `models/book_source`、`services/book_rule/*`、`book_*_service`、`book_*_page`、`bookshelf_store`、`chapter_cache_store`、`playlist_page`（页签下标） |
| v2.68.0 | 底栏「UP 主」换成「推荐」：从最近 20 个看过的视频拉标签，14 天半衰 × 完播率打分，取前 5 标签；热力球（黄金角螺旋）；交叉区；推荐池 60 条，已看剔除；30 分钟 TTL；UP 主管理迁到个人 → 设置 | `recommend_service`、`recommend_page`、`playlist_page`、`watch_stats_page` |

更早的版本看 `CHANGELOG.md`（只读，不要手改）。

---

## 9. 给子智能体的工作流

1. **先读这份文件**（尤其第 3 节模块地图、第 4 节红线、第 6 节已知坑），不要一上来全库 grep。
2. 按模块地图**只读相关文件**；需要确认事实时用 `grep -n` 定位，不要重复调研已写在这里的事实。
3. 小步改，改完先跑 `bash app/tools/gate.sh --quick test/相关_test.dart`。
4. 涉及多个模块 / 发版前，跑 `bash app/tools/gate.sh`（全量，本机实测约 9 分钟）。
5. 交付时说明：改了哪些文件、为什么、跑了什么命令、结果如何。**没跑过的检查不要写成跑过。**
6. 如果发现这份文档与代码不一致（路径、常量、key 变了），**顺手改正文档**；如果只是
   新增模块，补一行到模块地图。
