package com.biliwhitelist.bili_whitelist_app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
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
 * - `pickDir()`：`ACTION_OPEN_DOCUMENT_TREE` + 持久化读权限 →
 *   `{treeUri, displayName}`；**用户取消回 null**（不是错误）。
 * - `scan(treeUri)`：递归列目录（深度 ≤ [MAX_DEPTH]，跳过隐藏目录），凡含
 *   `entry.json` 的目录算一条，读 entry.json（≤ [MAX_ENTRY_JSON_BYTES]）并找
 *   音视频 / 弹幕 URI → `{items: [...], truncated: bool}`。**不拷贝大文件**。
 * - `readText(uri, maxBytes)`：读小文件（弹幕 XML 等）→ `{content, bytes}`。
 * - `forget(treeUri)`：`releasePersistableUriPermission`（换目录 / 撤销授权用）。
 *
 * 错误码（中文只在 Dart 侧映射）：`PERMISSION_DENIED` / `BAD_URI` /
 * `FILE_TOO_LARGE` / `READ_FAILED` / `BUSY` / `NO_PICKER` / `SCAN_FAILED`。
 */
class BiliCachePlugin(private val activity: Activity) {

    /** 挂起中的目录选择（一次只允许一个）。 */
    private var pendingPick: MethodChannel.Result? = null

    /** 上次选中的树 URI（`forget()` 不带参数时用它）。 */
    private var lastTreeUri: Uri? = null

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
            // 只要读；不写用户的下载目录（播放器只读）
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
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
        try {
            activity.contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
        } catch (e: SecurityException) {
            // 没拿到持久权限：本次会话仍可用（临时授权还在），但重启后失效。
            // 不当成失败——用户至少能扫一次；Dart 侧下次启动会提示重新选择。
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
     */
    private fun scanTree(treeUri: Uri): Map<String, Any> {
        val items = mutableListOf<Map<String, Any?>>()
        var truncated = false
        var visitedDirs = 0
        val resolver = activity.contentResolver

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

        fun walk(docId: String, path: String, depth: Int) {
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
                if (item != null) items.add(item)
                // entry 目录内部只有清晰度子目录，继续往下没有意义
                return
            }
            if (depth >= MAX_DEPTH) return
            for (kid in kids) {
                if (!kid.isDir) continue
                // 隐藏目录（.thumbnails 之类）不算缓存
                if (kid.name.startsWith(".")) continue
                val childPath = if (path.isEmpty()) kid.name else "$path/${kid.name}"
                walk(kid.docId, childPath, depth + 1)
            }
        }

        walk(DocumentsContract.getTreeDocumentId(treeUri), "", 0)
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
     * 释放持久化读权限。返回是否真的释放了一次（false = 本来就没授权过）。
     *
     * 不传参数时用本次会话选过的那个（Dart 侧正常都会传存下来的 URI）。
     * `SecurityException` 吞掉：没授权过就释放是 no-op，不该让「清理」动作报错。
     */
    private fun forget(treeUriString: String?): Boolean {
        val uri = treeUriString?.takeIf { it.isNotEmpty() }?.let { Uri.parse(it) }
            ?: lastTreeUri
            ?: return false
        return try {
            activity.contentResolver.releasePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION,
            )
            if (uri == lastTreeUri) lastTreeUri = null
            true
        } catch (_: Exception) {
            false
        }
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

    companion object {
        private const val CHANNEL = "bili_whitelist/bili_cache"

        /** 与 ScheduleImport(9048) / ImagePick(9049) / FilePicker(9050/9051) 错开。 */
        private const val REQ_PICK_DIR = 9052

        private val PROJECTION = arrayOf(
            DocumentsContract.Document.COLUMN_DOCUMENT_ID,
            DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_MIME_TYPE,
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
    }
}
