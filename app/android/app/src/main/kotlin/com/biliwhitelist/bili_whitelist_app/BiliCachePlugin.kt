package com.biliwhitelist.bili_whitelist_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * 「B 站安卓客户端下载的缓存视频」扫描插件（v2.80.0）。
 *
 * 结构（已用真实 zip 核实，见 `docs/DEV_CONTEXT.md` 的 v2.80.0 条目）：
 * ```
 * <父目录>/96093419/c_164041745/entry.json
 * <父目录>/96093419/c_164041745/80/video.m4s
 * <父目录>/96093419/c_164041745/80/audio.m4s
 * <父目录>/96093419/c_164041745/80/index.json
 * <父目录>/96093419/c_164041745/danmaku.xml
 * ```
 * 上层目录是 avid（或 mid），`c_<cid>` 是单个分 P，`80` 是清晰度目录。
 *
 * ## 为什么只能走 SAF（`ACTION_OPEN_DOCUMENT_TREE`）
 * `Android/data/tv.danmaku.bili/` 从 **Android 11 起任何 App 都读不到**
 * （`MANAGE_EXTERNAL_STORAGE` 也不行，官方明确把 `Android/data` 排除在外）。
 * 而且 `ACTION_OPEN_DOCUMENT_TREE` **不能**把 `Android/data` 选为根（系统直接
 * 拒绝），`Download/` 根本身也不能选（只能选它的子目录）。所以 App 侧的现实
 * 路径是：用户把整个 `download` 目录复制到 `Download/<某个子目录>/` 再选那个
 * 子目录（或用 `adb pull` 拉出来再拷进手机）。**不申请任何权限**：SAF 授权
 * 本身就是权限，清单里绝不为此加 `READ_EXTERNAL_STORAGE`（分区存储下也已失效）。
 *
 * ## 为什么用 content:// 而不是先拷一份
 * 缓存视频动辄几百 MB，拷一份既费时间又费空间。SAF 的 `takePersistableUriPermission`
 * 让这批 `content://` URI 在 App 重启后仍可读，播放器的 `DefaultDataSource`
 * 内部会分派到 `ContentDataSource`（media3 aar 自带），所以「只回 URI、不拷文件」
 * 是可行的 —— 前提是 `DashExoPlayer.isLocalUri` 认 `content:`（v2.80.0 已加）。
 *
 * ## 通道
 * `bili_whitelist/bili_cache`，Dart 侧封装见 `lib/services/bili_cache_service.dart`：
 * - `pickDir()`：`ACTION_OPEN_DOCUMENT_TREE` + 持久化**读+写**权限 →
 *   `{treeUri, displayName}`；**用户取消回 null**（不是错误）。
 * - `scan(treeUri)`：递归列目录（深度 ≤ [MAX_DEPTH]，跳过隐藏目录），凡含
 *   `entry.json` 的目录算一条，读 entry.json（≤ [MAX_ENTRY_JSON_BYTES]）并找
 *   音视频 / 弹幕 URI → `{items: [...], truncated: bool}`。**不拷贝大文件**。
 *   每条另带 `entryDirUri`（`c_<cid>` 目录）与 `groupDirUri`（avid 目录）。
 * - `readText(uri, maxBytes)`：读小文件（弹幕 XML 等）→ `{content, bytes}`。
 * - `deleteEntries(dirUris)`（v2.81.0）：把每个目录**连同全部子项**递归删掉 →
 *   `{deleted, failed: [{uri, code, message}], freedBytes, partial}`。
 * - `seedAllowedDeleteUris(dirUris)`（v2.83.0）：把 Dart 侧 `last_scan` 里记着的
 *   可删目录一次性播种进 [allowedDeleteUris] → 回播种条数。见下面「冷启动的第一次删除」。
 * - `forget(treeUri)`：`releasePersistableUriPermission`（换目录 / 撤销授权用）。
 *
 * ## 删除为什么需要写权限（v2.81.0）
 * SAF 的授权默认**只读**：v2.80.0 的 `pickDir` 只请求
 * `FLAG_GRANT_READ_URI_PERMISSION`，`takePersistableUriPermission` 也只持久化
 * READ。删文件要写权限，所以现在 pick 时同时要 WRITE、持久化 READ|WRITE。
 * **旧版本授过只读权限的目录**在升级后删除会抛 `SecurityException` —— 那种情况
 * 回 `NO_WRITE_PERMISSION`，Dart 侧提示「重新选择目录（会请求写入权限）」，
 * 绝不把失败说成已删除。
 *
 * ## 只删「扫描见过的目录」
 * 通道是公开的，URI 可以被构造。删除前必须核一遍目标是否在
 * [allowedDeleteUris]（本次扫描收集的 `c_*` 与 avid 目录）里，否则回
 * `NOT_ALLOWED`。
 *
 * ## 冷启动的第一次删除（v2.83.0，用户报「每次删一个视频要加载很久」）
 * App 重启后内存白名单是空的（页面用的是 `last_scan` 缓存）。v2.81.0 的做法是
 * 第一次删除时**先 `scanTree` 把整棵树重扫一遍**再删 —— 几百条缓存就是上千次
 * `contentResolver.query`，用户看到的是「点了删除，转圈好几秒」。
 * v2.83.0 起 Dart 侧进页面时把 `last_scan` 里的每个 `entryDirUri` / `groupDirUri`
 * 通过 [seedAllowedDeleteUris] 一次性播种进来，正常路径**不再触发补扫**；
 * `deleteEntries` 里那条「不在白名单就重扫」的分支保留兜底（播种失败 / 老 App
 * 数据 / 进程被回收后 Dart 侧还没播种），日志里能看出走的是哪条路：
 * - `[bili_cache] 白名单播种 N 条`：播种成功，删除不会扫；
 * - `[bili_cache] 触发补扫`：兜底生效（这一次会慢，但不该经常出现）。
 *
 * 播种只接受 `content://` 且属于**同一棵树**的 document URI：换目录时白名单
 * 整体清掉，旧目录的 URI 不能留在能删的名单里。SAF 写权限仍在的最终判据还是
 * provider 自己（抛 `SecurityException` 就回 `NO_WRITE_PERMISSION`），播种
 * **不降低**这层检查。
 *
 * 错误码（中文只在 Dart 侧映射）：`PERMISSION_DENIED` / `BAD_URI` /
 * `FILE_TOO_LARGE` / `READ_FAILED` / `BUSY` / `NO_PICKER` / `SCAN_FAILED` /
 * `NO_WRITE_PERMISSION` / `NOT_ALLOWED` / `NOT_SUPPORTED` / `PARTIAL` /
 * `DELETE_FAILED`。
 */
class BiliCachePlugin(private val activity: Activity) {

    /** 挂起中的目录选择（一次只允许一个）。 */
    private var pendingPick: MethodChannel.Result? = null

    /** 上次选中的树 URI（`forget()` 不带参数时用它）。 */
    private var lastTreeUri: Uri? = null

    /**
     * 本次扫描 / 播种见过的目录 URI（可以删的那批：`c_<cid>` 与它的上一层 avid）。
     *
     * 只在 [worker] 线程读写（`scan` / `seedAllowedDeleteUris` / `deleteEntries`
     * 都跑在那里，单线程不会交错），主线程一个字节都不碰 —— 所以这里不用加锁，
     * 加了反而掩盖线程假设。
     */
    private val allowedDeleteUris = mutableSetOf<String>()

    /**
     * 当前白名单属于哪一棵目录树（worker 线程专用）。
     *
     * 播种 / 扫描时更新；播种发现换了树就先清空 —— 用户在页面里换过目录以后，
     * 旧目录的 URI 不该还留在「可以删」的名单里。
     */
    private var allowedTreeUri: String? = null

    /**
     * 扫描队列：单线程。
     *
     * 为什么不在主干跑：一次扫描要对每个候选目录发 `contentResolver.query`，
     * 一个几百条缓存的 `download` 目录轻松上千次查询。放主线程就是「点扫描 →
     * 界面卡住几百毫秒到几秒」（用户会以为 App 死了）。
     */
    private val worker = Executors.newSingleThreadExecutor { r ->
        Thread(r, "bili-cache-scan").apply { isDaemon = true }
    }

    /** 结果必须回主线程（MethodChannel 的约定，同 [PdfRenderPlugin]）。 */
    private val handler = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickDir" -> pickDir(result)
                    "scan" -> scan(call.argument<String>("treeUri") ?: "", result)
                    "readText" -> readText(
                        call.argument<String>("uri") ?: "",
                        (call.argument<Number>("maxBytes")?.toLong() ?: MAX_TEXT_BYTES),
                        result,
                    )
                    "forget" -> {
                        val uri = call.argument<String>("treeUri")
                        result.success(forget(uri))
                    }
                    "deleteEntries" -> deleteEntries(
                        call.argument<List<String>>("dirUris"),
                        result,
                    )
                    "seedAllowedDeleteUris" -> seedAllowedDeleteUris(
                        call.argument<List<String>>("dirUris"),
                        result,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    // -------------------------------------------------------------------------
    // 选目录
    // -------------------------------------------------------------------------

    private fun pickDir(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("BUSY", "上一次选择目录还没结束", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            // 读：扫描 / 播放 / 读弹幕都要；写：v2.81.0 起要在页面里删缓存。
            // 少要了写权限的后果是「列表能看、删不了」，而 SAF 的写权限只能
            // 在选目录那一刻一起拿（事后没法补授）——所以这里必须同时要。
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            // 没有它，takePersistableUriPermission 一定抛 SecurityException
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        pendingPick = result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQ_PICK_DIR)
        } catch (e: Exception) {
            pendingPick = null
            result.error("NO_PICKER", e.message ?: "没有可用的目录选择器", null)
        }
    }

    /** MainActivity.onActivityResult 转发；返回值只表示"是不是我的结果"。 */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_PICK_DIR) return false
        val result = pendingPick ?: return true
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            // 用户取消：**不是错误**，回 null 让 Dart 静默
            result.success(null)
            return true
        }
        // 先按 READ|WRITE 持久化（用户要删缓存，写权限是刚需）。provider 只给
        // 读（云盘 / 只读卡）时会抛，此时降级成只读持久化：这目录仍可扫描 /
        // 播放，删除时由 [deleteEntries] 如实报 NO_WRITE_PERMISSION。
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (_: SecurityException) {
            try {
                activity.contentResolver.takePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            } catch (_: Exception) {
                // 没拿到持久权限：本次会话仍可用（临时授权还在），但重启后失效。
                // 不当成失败——用户至少能扫一次；Dart 侧下次启动会提示重新选择。
            }
        } catch (_: Exception) {
            // 同上：权限持久化失败不影响本次使用
        }
        lastTreeUri = uri
        result.success(mapOf("treeUri" to uri.toString(), "displayName" to displayNameOf(uri)))
        return true
    }

    /** Activity 销毁（进程退出 / 配置变更重造）时收尾，避免 Dart 侧永远挂着。 */
    fun onActivityDestroyed() {
        val result = pendingPick
        pendingPick = null
        result?.success(null)
    }

    // -------------------------------------------------------------------------
    // 扫描
    // -------------------------------------------------------------------------

    private fun scan(treeUriString: String, result: MethodChannel.Result) {
        worker.execute {
            try {
                val treeUri = Uri.parse(treeUriString)
                if (!DocumentsContract.isTreeUri(treeUri)) {
                    handler.post { result.error("BAD_URI", "不是目录树地址", null) }
                    return@execute
                }
                val payload = scanTree(treeUri)
                handler.post { result.success(payload) }
            } catch (e: SecurityException) {
                handler.post {
                    result.error("PERMISSION_DENIED", e.message ?: "没有读取这个目录的权限", null)
                }
            } catch (e: Exception) {
                handler.post {
                    result.error(
                        "SCAN_FAILED",
                        "扫描失败（${e.javaClass.simpleName}）：${e.message ?: "未知原因"}",
                        null,
                    )
                }
            }
        }
    }

    /**
     * 递归扫一遍，返回 `{items: [...], truncated: bool}`。
     *
     * 深度语义：`walk(docId, depth)` 的 [depth] 是**正在列的这一层**的深度。
     * 真实结构 `amoTV(0)/96093419(1)/c_x(2)/80(3)` 里 `entry.json` 在
     * 深度 2 的那层被看到，所以 [MAX_DEPTH] = 3 足够，再多一层纯属浪费查询。
     *
     * 顺带把「这次真的见过的可删目录」记进 [allowedDeleteUris]：`c_<cid>`
     * 目录（单独删一集）与它的上一层 avid 目录（删整个视频）。
     */
    private fun scanTree(treeUri: Uri): Map<String, Any> {
        val items = mutableListOf<Map<String, Any?>>()
        val seenDirs = mutableSetOf<String>()
        var truncated = false
        var visitedDirs = 0
        val resolver = activity.contentResolver
        val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)

        // 局部函数递归：Kotlin 的递归 lambda 要写 lateinit 自引用，不值得
        fun childrenOf(docId: String): List<DocRow> {
            val childrenUri =
                DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
            val rows = mutableListOf<DocRow>()
            resolver.query(childrenUri, PROJECTION, null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    rows.add(
                        DocRow(
                            docId = c.getString(0) ?: continue,
                            name = c.getString(1) ?: "",
                            mime = c.getString(2) ?: "",
                        )
                    )
                }
            }
            return rows
        }

        fun walk(
            docId: String,
            path: String,
            depth: Int,
            dirUri: String,
            parentUri: String?,
        ) {
            if (truncated) return
            if (visitedDirs >= MAX_DIRS) {
                truncated = true
                return
            }
            visitedDirs++
            val kids = childrenOf(docId)
            val entryRow = kids.firstOrNull { it.isFile && it.name.equals(ENTRY_JSON, true) }
            if (entryRow != null) {
                if (items.size >= MAX_ENTRIES) {
                    truncated = true
                    return
                }
                val item = readEntry(treeUri, kids, entryRow, path)
                if (item != null) {
                    val out = item.toMutableMap()
                    // 这一集 = 当前目录（`c_<cid>`）；整组 = 上一层（avid）。
                    out["entryDirUri"] = dirUri
                    if (parentUri != null && docId != rootDocId) {
                        // 条目就长在用户选的根上时没有「上一层」：这时不给
                        // groupDirUri，Dart 侧就不显示「删除整个视频」——
                        // 否则那个动作会把整棵授权树删掉。
                        out["groupDirUri"] = parentUri
                    }
                    items.add(out)
                    seenDirs.add(dirUri)
                    if (parentUri != null && docId != rootDocId) seenDirs.add(parentUri)
                }
                // entry 目录内部只有清晰度子目录，继续往下没有意义
                return
            }
            if (depth >= MAX_DEPTH) return
            for (kid in kids) {
                if (!kid.isDir) continue
                // 隐藏目录（.thumbnails 之类）不算缓存
                if (kid.name.startsWith(".")) continue
                val childPath = if (path.isEmpty()) kid.name else "$path/${kid.name}"
                walk(
                    kid.docId,
                    childPath,
                    depth + 1,
                    docUri(treeUri, kid.docId),
                    dirUri,
                )
            }
        }

        walk(rootDocId, "", 0, docUri(treeUri, rootDocId), null)
        // 白名单整体替换（不是累加）：一次扫描就是一份新的「现在有什么」，
        // 上一次扫到、这次没了的目录不该还能删。
        allowedDeleteUris.clear()
        allowedDeleteUris.addAll(seenDirs)
        allowedTreeUri = treeUri.toString()
        Log.i(TAG, "[bili_cache] 扫描重建白名单 ${seenDirs.size} 条")
        return mapOf("items" to items, "truncated" to truncated)
    }

    /**
     * 读一个 entry 目录：entry.json 文本 + 音视频 / 弹幕 URI。
     *
     * 多清晰度目录（`32` / `64` / `80`）取**最高**（目录名数字最大）——用户要的
     * 是能看的最清楚那一份，而不是随机一份。没有 `audio.m4s` 允许为 null
     * （老缓存 / 只有视频轨的条目），Dart 侧会退化成单流播放。
     */
    private fun readEntry(
        treeUri: Uri,
        kids: List<DocRow>,
        entryRow: DocRow,
        path: String,
    ): Map<String, Any?>? {
        val entryUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, entryRow.docId)
        val entryJson = try {
            readTextCapped(entryUri, MAX_ENTRY_JSON_BYTES)
        } catch (_: Exception) {
            // entry.json 读不出来（个别 provider 的怪行为）：这条跳过，不中断整次扫描
            return null
        }
        if (entryJson.isEmpty()) return null

        var video: DocRow? = null
        var audio: DocRow? = null
        var danmaku: DocRow? = null
        for (k in kids) {
            if (!k.isFile) continue
            when (k.name.lowercase()) {
                VIDEO_M4S -> video = k
                AUDIO_M4S -> audio = k
                DANMAKU_XML -> danmaku = k
            }
        }

        // 多清晰度子目录：数字名按数值降序（80 > 64 > 32），取第一个真的带视频的
        if (video == null) {
            val qualityDirs = kids
                .filter { it.isDir && it.name.isNotEmpty() && it.name.all { ch -> ch.isDigit() } }
                .sortedByDescending { it.name.toIntOrNull() ?: -1 }
            for (dir in qualityDirs) {
                val inner = try {
                    childRowsOf(treeUri, dir.docId)
                } catch (_: Exception) {
                    continue
                }
                val v = inner.firstOrNull { it.isFile && it.name.lowercase() == VIDEO_M4S }
                val a = inner.firstOrNull { it.isFile && it.name.lowercase() == AUDIO_M4S }
                if (v != null) {
                    video = v
                    audio = a
                    break
                }
                // 只有音频的清晰度目录不选：优先能出画面的那一份
                if (audio == null && a != null) audio = a
            }
        }
        // 兜底：非数字子目录（极少数旧版 / 第三方缓存）
        if (video == null) {
            for (dir in kids.filter { it.isDir }) {
                val inner = try {
                    childRowsOf(treeUri, dir.docId)
                } catch (_: Exception) {
                    continue
                }
                val v = inner.firstOrNull { it.isFile && it.name.lowercase() == VIDEO_M4S }
                if (v != null) {
                    video = v
                    audio = inner.firstOrNull { it.isFile && it.name.lowercase() == AUDIO_M4S }
                    break
                }
            }
        }
        if (video == null) return null // 没有视频文件：不是可播放的缓存条目
        val videoFile: DocRow = video

        val out = mutableMapOf<String, Any?>(
            "entryJson" to entryJson,
            "videoUri" to docUri(treeUri, videoFile.docId),
            "dirPath" to path,
            "dirName" to path.substringAfterLast('/'),
        )
        if (audio != null) out["audioUri"] = docUri(treeUri, audio.docId)
        if (danmaku != null) out["danmakuUri"] = docUri(treeUri, danmaku.docId)
        return out
    }

    private fun childRowsOf(treeUri: Uri, docId: String): List<DocRow> {
        val childrenUri =
            DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
        val rows = mutableListOf<DocRow>()
        activity.contentResolver
            .query(childrenUri, PROJECTION, null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    rows.add(
                        DocRow(
                            docId = c.getString(0) ?: continue,
                            name = c.getString(1) ?: "",
                            mime = c.getString(2) ?: "",
                        )
                    )
                }
            }
        return rows
    }

    private fun docUri(treeUri: Uri, docId: String): String =
        DocumentsContract.buildDocumentUriUsingTree(treeUri, docId).toString()

    // -------------------------------------------------------------------------
    // 白名单播种（v2.83.0）
    // -------------------------------------------------------------------------

    /**
     * 把一批目录 URI 播种进 [allowedDeleteUris]。
     *
     * 为什么需要它：App 重启后内存白名单是空的，而页面手里有 `last_scan`（里面
     * 每条都带 `entryDirUri` / `groupDirUri`）。不播种的话第一次删除会先
     * [scanTree] 整棵树重扫一遍 —— 几百条缓存就是上千次 query，这就是用户说的
     * 「每次删一个视频要加载很久」。播种是纯内存操作，一次通道调用就够。
     *
     * 只收：非空、`content://`、`DocumentsContract` 认的树内 document URI
     * （`.../tree/<id>/document/<id>`）、且属于同一棵树。条数上限
     * [MAX_SEEDED_URIS]：正常页面最多 500 条 × 2 个 URI，2000 是留的余量，
     * 超了就忽略（不报错 —— 播种只是提速，失败了删除还能走兜底补扫）。
     */
    private fun seedAllowedDeleteUris(dirUris: List<String>?, result: MethodChannel.Result) {
        worker.execute {
            var seeded = 0
            var rejected = 0
            var tree: String? = null
            for (raw in dirUris.orEmpty()) {
                val key = raw.trim()
                if (key.isEmpty() || key.length > MAX_URI_LEN) {
                    rejected++
                    continue
                }
                val uri = try {
                    Uri.parse(key)
                } catch (_: Exception) {
                    rejected++
                    continue
                }
                if (uri.scheme != "content" || !DocumentsContract.isTreeUri(uri)) {
                    rejected++
                    continue
                }
                // 白名单只服务一棵树：第一次见到有效 URI 时确定树，换了就整体换代。
                val uriTree = treeUriOf(uri)?.toString()
                if (uriTree == null) {
                    rejected++
                    continue
                }
                if (tree == null) {
                    tree = uriTree
                    if (allowedTreeUri != uriTree) {
                        allowedDeleteUris.clear()
                        allowedTreeUri = uriTree
                    }
                } else if (uriTree != tree) {
                    rejected++
                    continue
                }
                if (allowedDeleteUris.size >= MAX_SEEDED_URIS &&
                    key !in allowedDeleteUris
                ) {
                    rejected++
                    continue
                }
                if (allowedDeleteUris.add(key)) seeded++
            }
            Log.i(
                TAG,
                "[bili_cache] 白名单播种 $seeded 条（拒绝 $rejected，现共 ${allowedDeleteUris.size} 条）",
            )
            handler.post { result.success(seeded) }
        }
    }

    // -------------------------------------------------------------------------
    // 删除（v2.81.0）
    // -------------------------------------------------------------------------

    /**
     * 删除若干目录（每个目录连同全部子项一起删掉）。
     *
     * 为什么递归放在原生、而不是 Dart 侧一条条调 `deleteDocument`：
     * 1. 一个 `c_<cid>` 目录下有清晰度目录 + entry.json + danmaku.xml，整组
     *    删更是几十个文件；逐条往返 MethodChannel 就是几十次跨线程跳转；
     * 2. 「先删子项、再删目录」这个顺序必须由同一段代码保证 —— 拆到两侧只会
     *    有一边写错，而顺序反了 provider 会因「目录非空」直接失败。
     *
     * 返回 `{deleted, failed, freedBytes, partial}`；单条失败不抛错（否则前面
     * 删掉的就白删了），失败原因按目录粒度回到 Dart 侧分类展示。
     */
    private fun deleteEntries(dirUris: List<String>?, result: MethodChannel.Result) {
        val targets = dirUris?.map { it.trim() }?.filter { it.isNotEmpty() }.orEmpty()
        if (targets.isEmpty()) {
            result.error("BAD_URI", "没有指定要删除的目录", null)
            return
        }
        worker.execute {
            try {
                val payload = deleteDirectories(targets)
                handler.post { result.success(payload) }
            } catch (e: SecurityException) {
                handler.post {
                    result.error(
                        "NO_WRITE_PERMISSION",
                        e.message ?: "没有写入这个目录的权限",
                        null,
                    )
                }
            } catch (e: Exception) {
                handler.post {
                    result.error(
                        "DELETE_FAILED",
                        "删除失败（${e.javaClass.simpleName}）：${e.message ?: "未知原因"}",
                        null,
                    )
                }
            }
        }
    }

    private fun deleteDirectories(rawTargets: List<String>): Map<String, Any> {
        // 去重 + 去掉「已被更上层目标覆盖」的子目录：多选时用户可能同时勾到
        // 整组和它的某一集（UI 上不会，但通道是公开的），重复删同一个文件只会
        // 让第二条报 FileNotFoundException、在界面上多出一条假失败。
        val uris = mutableListOf<Uri>()
        for (raw in pruneNestedTargets(rawTargets)) {
            val uri = Uri.parse(raw)
            if (uri.scheme != "content") throw IllegalArgumentException("不是可删除的目录地址")
            uris.add(uri)
        }

        // 白名单补建（兜底）：正常路径下 Dart 侧进页面时已经用
        // `seedAllowedDeleteUris` 播种过，这里不会走进来。播种没发生（老数据 /
        // 播种失败 / 进程刚被回收）时才重扫一次 —— 那一次是「几千次 query」，
        // 日志里留一条 `触发补扫` 便于验证是不是真的只发生在兜底。
        if (uris.any { it.toString() !in allowedDeleteUris }) {
            val tree = treeUriOf(uris.first())
                ?: throw IllegalArgumentException("目录地址无效")
            Log.i(TAG, "[bili_cache] 触发补扫（有目标不在白名单里）")
            scanTree(tree)
        }

        var deleted = 0
        var freed = 0L
        var partial = false
        val failed = mutableListOf<Map<String, String>>()

        for (uri in uris) {
            val key = uri.toString()
            if (key !in allowedDeleteUris) {
                failed.add(failure(key, "NOT_ALLOWED", "这个目录不在扫描结果里，已拒绝删除"))
                continue
            }
            val tree = treeUriOf(uri)
            if (tree == null) {
                failed.add(failure(key, "NOT_ALLOWED", "目录地址无效"))
                continue
            }
            val budget = DeleteBudget()
            try {
                deleteTree(tree, uri, 0, budget)
                deleted++
                freed += budget.freedBytes
                // 删掉的目录连同它下面所有「可以删」的条目一起从白名单摘掉：
                // 整组删完以后，那一批 c_* 已经不存在了，留着只会让下一次
                // 删除多走一次无用的尝试。
                allowedDeleteUris.removeAll { it == key || isInsideUri(it, key) }
            } catch (e: DeleteBudgetExceeded) {
                // 已经删掉一部分：回 PARTIAL（既不能说成功，也不能说没动）
                partial = true
                freed += budget.freedBytes
                Log.w(TAG, "[bili_cache] 删除中止（PARTIAL）$key：${e.message}")
                failed.add(
                    failure(
                        key,
                        "PARTIAL",
                        e.message ?: "条目太多，只删除了一部分（上限 $MAX_DELETE_DOCS 个文件）",
                    )
                )
            } catch (e: SecurityException) {
                freed += budget.freedBytes
                Log.w(TAG, "[bili_cache] 删除失败（无写权限）$key：${e.message}")
                failed.add(
                    failure(key, "NO_WRITE_PERMISSION", e.message ?: "没有写入这个目录的权限")
                )
            } catch (e: UnsupportedOperationException) {
                freed += budget.freedBytes
                Log.w(TAG, "[bili_cache] 删除失败（不支持）$key：${e.message}")
                failed.add(failure(key, "NOT_SUPPORTED", e.message ?: "这个位置不支持删除"))
            } catch (e: Exception) {
                freed += budget.freedBytes
                Log.w(
                    TAG,
                    "[bili_cache] 删除失败（${e.javaClass.simpleName}）$key：${e.message}",
                )
                failed.add(failure(key, "DELETE_FAILED", e.message ?: e.javaClass.simpleName))
            }
        }

        Log.i(
            TAG,
            "[bili_cache] 删除完成：目标 ${uris.size} 个，成功 $deleted，失败 ${failed.size}，" +
                "释放 $freed 字节（partial=$partial）",
        )
        return mapOf(
            "deleted" to deleted,
            "failed" to failed,
            "freedBytes" to freed,
            "partial" to partial,
        )
    }

    /**
     * 去掉重复目标与「被更上层目标覆盖」的子目标（`c_x` 在 `96093419` 里）。
     *
     * URI 的 docId 是 URL 编码的，父子关系有两种写法（`/` 或 `%2F`），都认。
     */
    private fun pruneNestedTargets(targets: List<String>): List<String> {
        val out = mutableListOf<String>()
        for (raw in targets) {
            val key = raw.trim()
            if (key.isEmpty()) continue
            if (out.any { key == it || isInsideUri(key, it) }) continue
            out.removeAll { isInsideUri(it, key) }
            out.add(key)
        }
        return out
    }

    /** [child] 是不是 [dir] 自己或它里面的文档（两种分隔符都认）。 */
    private fun isInsideUri(child: String, dir: String): Boolean =
        child == dir || child.startsWith("$dir/") || child.startsWith("$dir%2F")

    private fun failure(uri: String, code: String, message: String): Map<String, String> =
        mapOf("uri" to uri, "code" to code, "message" to message)

    /**
     * 递归删一个目录：先删子项，再删目录本身。
     *
     * **每层只 query 一次**：`deleteRowsOf` 一次就拿到这一层的完整子项列表
     * （DOCUMENT_ID + MIME_TYPE + SIZE），循环里不再对同一层补查。子目录往下
     * 递归时才查它自己的那一层 —— 这是「删一棵 c_* 目录 = 2 次 query」的下限
     * （`c_x` 一层、`80` 一层），多查一次都是白等。
     *
     * `SIZE` **只在文件上累加**：目录的 `COLUMN_SIZE` 要么是 -1、要么是
     * provider 自己算的子树大小，算进去会把释放量报成两倍。
     *
     * [depth] 从 0 起；`c_<cid>/80/video.m4s` 只到 2，[MAX_DELETE_DEPTH] = 4
     * 是给异常深的目录留的余量（超了按 PARTIAL 中止，免得把整块存储扫一遍）。
     */
    private fun deleteTree(treeUri: Uri, dirUri: Uri, depth: Int, budget: DeleteBudget) {
        if (depth > MAX_DELETE_DEPTH) {
            throw DeleteBudgetExceeded("目录层级超过 $MAX_DELETE_DEPTH 层，已中止")
        }
        val dirDocId = try {
            DocumentsContract.getDocumentId(dirUri)
        } catch (_: Exception) {
            null
        } ?: throw UnsupportedOperationException("读不到目录标识")

        for (row in deleteRowsOf(treeUri, dirDocId)) {
            budget.consume()
            val childUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, row.docId)
            if (row.isDir) {
                deleteTree(treeUri, childUri, depth + 1, budget)
            } else {
                deleteOne(childUri)
                // 大小**先取后删**：删完就 query 不到了。部分 provider 返回 -1
                // （读不出大小），那种情况按 0 计 —— 宁少报释放量，不瞎猜。
                if (row.size > 0) budget.freedBytes += row.size
            }
        }
        deleteOne(dirUri)
    }

    /** 删一个文档/目录；`false` 或「不支持」都归到 NOT_SUPPORTED。 */
    private fun deleteOne(uri: Uri) {
        val ok = try {
            DocumentsContract.deleteDocument(activity.contentResolver, uri)
        } catch (_: java.io.FileNotFoundException) {
            // 已经不在了 = 目的达到（并发删除 / 上次删到一半）。
            // 这里报错会让用户以为整条没删干净。
            return
        }
        if (!ok) throw UnsupportedOperationException("这个位置不支持删除")
    }

    private fun deleteRowsOf(treeUri: Uri, docId: String): List<DelRow> {
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(treeUri, docId)
        val rows = mutableListOf<DelRow>()
        activity.contentResolver
            .query(childrenUri, DELETE_PROJECTION, null, null, null)?.use { c ->
                while (c.moveToNext()) {
                    val id = c.getString(0) ?: continue
                    val mime = c.getString(1) ?: ""
                    val size = if (c.isNull(2)) -1L else c.getLong(2)
                    rows.add(
                        DelRow(
                            docId = id,
                            isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR,
                            size = size,
                        )
                    )
                }
            }
        return rows
    }

    /** 从 document URI 反推它所属的目录树 URI（`.../tree/<id>/document/<docId>`）。 */
    private fun treeUriOf(docUri: Uri): Uri? {
        val authority = docUri.authority ?: return null
        return try {
            val treeDocId = DocumentsContract.getTreeDocumentId(docUri)
            if (treeDocId.isEmpty()) null
            else DocumentsContract.buildTreeDocumentUri(authority, treeDocId)
        } catch (_: Exception) {
            null
        }
    }

    /** 一次删除的记账（文件数上限 + 已释放字节）。 */
    private class DeleteBudget {
        var docs = 0
        var freedBytes = 0L

        fun consume() {
            docs++
            if (docs > MAX_DELETE_DOCS) {
                throw DeleteBudgetExceeded("文件太多（超过 $MAX_DELETE_DOCS 个），只删除了一部分")
            }
        }
    }

    private class DeleteBudgetExceeded(message: String) : Exception(message)

    // -------------------------------------------------------------------------
    // 读小文件（弹幕 XML）
    // -------------------------------------------------------------------------

    private fun readText(uriString: String, maxBytes: Long, result: MethodChannel.Result) {
        worker.execute {
            try {
                val uri = Uri.parse(uriString)
                if (uri.scheme != "content" && uri.scheme != "file") {
                    handler.post { result.error("BAD_URI", "不是可读的文件地址", null) }
                    return@execute
                }
                val effectiveMax = if (maxBytes in 1..MAX_TEXT_BYTES) maxBytes else MAX_TEXT_BYTES
                val bytes = readBytesCapped(uri, effectiveMax)
                var content = String(bytes, Charsets.UTF_8)
                if (content.startsWith('\uFEFF')) content = content.substring(1)
                handler.post {
                    result.success(
                        mapOf("content" to content, "bytes" to bytes.size)
                    )
                }
            } catch (e: TooLargeException) {
                handler.post {
                    result.error("FILE_TOO_LARGE", "文件超过 ${e.limitBytes / 1024 / 1024}MB", null)
                }
            } catch (e: SecurityException) {
                handler.post {
                    result.error("PERMISSION_DENIED", e.message ?: "没有读取这个文件的权限", null)
                }
            } catch (e: Exception) {
                handler.post {
                    result.error(
                        "READ_FAILED",
                        "读取文件失败：${e.message ?: "未知原因"}",
                        null,
                    )
                }
            }
        }
    }

    private fun readTextCapped(uri: Uri, maxBytes: Long): String {
        val bytes = readBytesCapped(uri, maxBytes)
        var text = String(bytes, Charsets.UTF_8)
        if (text.startsWith('\uFEFF')) text = text.substring(1)
        return text
    }

    /**
     * 读字节，超限即断。
     *
     * 为什么不全信 `OpenableColumns.SIZE`：部分 provider（网盘 / 虚拟文档）
     * 返回 -1，只能边读边数；数到超限立刻抛，绝不把整个文件吞进内存。
     */
    private fun readBytesCapped(uri: Uri, maxBytes: Long): ByteArray {
        val input = activity.contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("打不开这个文件")
        return input.use { ins ->
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(64 * 1024)
            var total = 0L
            while (true) {
                val n = ins.read(buf)
                if (n <= 0) break
                total += n
                if (total > maxBytes) throw TooLargeException(maxBytes)
                out.write(buf, 0, n)
            }
            out.toByteArray()
        }
    }

    private class TooLargeException(val limitBytes: Long) : Exception("文件超过上限")

    // -------------------------------------------------------------------------
    // 撤销授权
    // -------------------------------------------------------------------------

    /**
     * 释放持久化权限。返回是否真的释放了一次（false = 本来就没授权过）。
     *
     * 不传参数时用本次会话选过的那个（Dart 侧正常都会传存下来的 URI）。
     * `SecurityException` 吞掉：没授权过就释放是 no-op，不该让「清理」动作报错。
     *
     * v2.81.0 起授权是 READ|WRITE：一次 release 带着两个 flag 就够（系统按
     * 位收），不行再退回只释放 READ（旧版本只授过读的目录）。
     */
    private fun forget(treeUriString: String?): Boolean {
        val uri = treeUriString?.takeIf { it.isNotEmpty() }?.let { Uri.parse(it) }
            ?: lastTreeUri
            ?: return false
        val readWrite = Intent.FLAG_GRANT_READ_URI_PERMISSION or
            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val released = try {
            activity.contentResolver.releasePersistableUriPermission(uri, readWrite)
            true
        } catch (_: Exception) {
            try {
                activity.contentResolver.releasePersistableUriPermission(
                    uri,
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
                true
            } catch (_: Exception) {
                false
            }
        }
        if (released && uri == lastTreeUri) lastTreeUri = null
        return released
    }

    /** 目录树的显示名（DocumentsUI 里那个名字，给页面顶部显示用）。 */
    private fun displayNameOf(treeUri: Uri): String {
        val docId = try {
            DocumentsContract.getTreeDocumentId(treeUri)
        } catch (_: Exception) {
            ""
        }
        if (docId.isNotEmpty()) {
            try {
                val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, docId)
                activity.contentResolver
                    .query(docUri, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
                    ?.use { c ->
                        if (c.moveToFirst() && !c.isNull(0)) {
                            val name = c.getString(0)
                            if (!name.isNullOrEmpty()) return name
                        }
                    }
            } catch (_: Exception) {
                // 落到下面的兜底
            }
        }
        // 兜底：`primary:Download/amoTV` → `amoTV`
        val path = docId.substringAfter(':', docId)
        return path.substringAfterLast('/').ifEmpty { "已选目录" }
    }

    /** 一次 query 的一行（只取扫描要用的三列）。 */
    private data class DocRow(val docId: String, val name: String, val mime: String) {
        val isDir: Boolean
            get() = mime == DocumentsContract.Document.MIME_TYPE_DIR
        val isFile: Boolean
            get() = !isDir
    }

    /**
     * 删除时 query 的一行：文档 ID + 是否目录 + 声明大小。
     *
     * 与 [DocRow] 分开是因为投影不同 —— 扫描不带 `COLUMN_SIZE`（它只认名字与
     * MIME，多取一列对某些 provider 是纯开销），删除要拿它算「释放了多少」。
     */
    private data class DelRow(val docId: String, val isDir: Boolean, val size: Long)

    companion object {
        private const val CHANNEL = "bili_whitelist/bili_cache"

        /** logcat 标签：`adb logcat -s bili_cache` 就能看播种 / 补扫 / 删除。 */
        private const val TAG = "bili_cache"

        /** 与 ScheduleImport(9048) / ImagePick(9049) / FilePicker(9050/9051) 错开。 */
        private const val REQ_PICK_DIR = 9052

        private val PROJECTION = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
        )

        /** 删除用的投影（多一列大小，算释放量）。 */
        private val DELETE_PROJECTION = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
            DocumentsContract.Document.COLUMN_SIZE,
        )

        private const val ENTRY_JSON = "entry.json"
        private const val VIDEO_M4S = "video.m4s"
        private const val AUDIO_M4S = "audio.m4s"
        private const val DANMAKU_XML = "danmaku.xml"

        /** 递归深度上限（见 [scanTree] 的说明）。 */
        private const val MAX_DEPTH = 3

        /** 单次扫描最多回多少条（Dart 侧也按同一个数再截一次）。 */
        private const val MAX_ENTRIES = 500

        /** 目录访问总数上限：防止用户在根目录误选整个存储空间时扫到天荒地老。 */
        private const val MAX_DIRS = 4000

        /** entry.json 正常只有 1~2KB；64KB 是给异常大文件的硬上限。 */
        private const val MAX_ENTRY_JSON_BYTES = 64L * 1024

        /** readText 的默认 / 最大上限（弹幕 XML 通常几十 KB ~ 几 MB）。 */
        private const val MAX_TEXT_BYTES = 8L * 1024 * 1024

        /** 删除的目录层级上限（正常只到 2；超过 4 层按 PARTIAL 中止）。 */
        private const val MAX_DELETE_DEPTH = 4

        /**
         * 播种白名单的条数上限。
         *
         * 页面最多 500 条缓存 × 2 个 URI（`c_*` + avid）= 1000，2000 是余量。
         * 超了只忽略多余的（播种是提速手段，不是正确性依赖）。
         */
        private const val MAX_SEEDED_URIS = 2000

        /** 单条 URI 的长度上限（正常一条 150~250 字符，2000 已经异常）。 */
        private const val MAX_URI_LEN = 2000

        /**
         * 单次（每个目录）最多删多少个文档。
         *
         * 3000 是「一个 c_<cid> 目录 ~5 个文件 × 几百集」的量级上限：正常情况下
         * 远远用不到，真撞上了说明用户选了个巨大的目录树 —— 那种情况删一半就
         * 停下、如实回 PARTIAL，比闷头删几万个文件（用户以为卡死）安全。
         */
        private const val MAX_DELETE_DOCS = 3000
    }
}
