package com.biliwhitelist.bili_whitelist_app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.random.Random

private const val TAG = "RuleStreamSniffer"

/** 通道名：Dart 侧 `services/rule_stream_resolver.dart` 的同一个常量。 */
private const val CHANNEL = "bili_whitelist/rule_stream"

/** 默认超时（毫秒）：与 `VideoPlayRule.timeoutMs` 的默认值一致。 */
private const val kDefaultTimeoutMs = 15_000L

/** 空闲多久销毁 WebView（避免常驻一份渲染进程内存）。 */
private const val kIdleDestroyMs = 60_000L

/** 页面加载后轮询 `<video src>` 的间隔。 */
private const val kPollIntervalMs = 500L

/**
 * 首次命中后继续收集其它候选的窗口（毫秒，Y 批）。
 *
 * 规则可以写 `play.prefer: ["hls","mp4"]`；只抓第一个命中时，页面先请求的
 * 往往是 mp4、稍后才发 m3u8，prefer 根本用不上。等一个短窗口再回去，让
 * Dart 侧按偏好挑；窗口**计入总 timeout**（不叠加，见 [sniffCollectWindowMs]）。
 */
private const val kDefaultCollectMs = 800L

/** `collectMs` 入参上限（用户传太大也不能把一次嗅探拖太久）。 */
private const val kMaxCollectMs = 3_000L

/** 一次嗅探最多收集多少条候选（去重后的上限，防止页面反复请求撑爆载荷）。 */
internal const val kMaxSniffCandidates = 12

private const val kDesktopUA =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
private const val kMobileUA =
    "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36"

/**
 * 嗅探命中的流类型（回给 Dart 的 `kind`）。
 *
 * [HLS_LOCAL] 只用于本地 `file:` / `content:` 的 `.m3u8`（播放器走本地数据源），
 * 规则源正常嗅到的是 [HLS] / [PROGRESSIVE]。
 */
internal enum class SniffKind(val wire: String) {
    HLS("hls"),
    PROGRESSIVE("progressive"),
    HLS_LOCAL("hlsLocal"),
}

/**
 * 纯函数：一个请求地址（可选响应 `Content-Type`）是不是媒体流。
 *
 * 判定顺序：
 * 1. 去掉 `?query` / `#fragment` 后按**扩展名**认：`.m3u8` → HLS（本地
 *    `file:` / `content:` 给 [SniffKind.HLS_LOCAL]）；`.mp4` / `.m4v` / `.flv`
 *    → [SniffKind.PROGRESSIVE]；
 * 2. 再按 `Content-Type` 认（`mpegurl` / `vnd.apple.mpegurl` → HLS，
 *    `video/mp4` / `video/x-flv` → 单文件）。
 *
 * ⚠️ WebView 的 `shouldInterceptRequest` **拿不到响应头**（它只有请求），所以
 * 运行时这条 `contentType` 一般传 null；保留参数是为了「以后能拿到时直接用」
 * 以及可单测（真站点里 `playlist` 不带 `.m3u8` 扩展名、只靠 content-type
 * 识别的形态很常见）。
 *
 * 不是媒体返回 null。**注意别把 `.ts` 分片当候选**：HLS 的 `.ts` 请求比
 * `.m3u8` 多几十倍，命中 `.ts` 只会拿到第一片而不是播放列表。
 */
internal fun sniffKindFor(url: String?, contentType: String? = null): SniffKind? {
    if (url.isNullOrBlank()) return null
    val trimmed = url.trim()
    val local = trimmed.startsWith("file:") || trimmed.startsWith("content:")
    val path = trimmed.substringBefore('#').substringBefore('?').lowercase()
    if (path.endsWith(".m3u8")) {
        return if (local) SniffKind.HLS_LOCAL else SniffKind.HLS
    }
    if (path.endsWith(".mp4") || path.endsWith(".m4v") || path.endsWith(".flv")) {
        return SniffKind.PROGRESSIVE
    }
    val ct = contentType?.trim()?.lowercase().orEmpty()
    if (ct.contains("mpegurl")) {
        return if (local) SniffKind.HLS_LOCAL else SniffKind.HLS
    }
    if (ct.contains("video/mp4") || ct.contains("video/x-flv") || ct.contains("video/flv")) {
        return SniffKind.PROGRESSIVE
    }
    return null
}

/** 一条嗅探候选（`candidates` 数组里的一项）。 */
internal data class SniffCandidate(val url: String, val kind: SniffKind)

/**
 * 纯函数：把一条命中并入候选列表（按 url 去重、保序、封顶 [kMaxSniffCandidates]）。
 *
 * 去重按 **trim 后的完整 URL**（同一个地址被页面和播放器各请求一次是常态，
 * 见 DEV_CONTEXT 坑 25）；空地址 / 空 kind / 重复 / 已满时原样返回入参。
 */
internal fun addSniffCandidate(
    candidates: List<SniffCandidate>,
    url: String?,
    kind: SniffKind?,
): List<SniffCandidate> {
    if (url.isNullOrBlank() || kind == null) return candidates
    val trimmed = url.trim()
    if (candidates.any { it.url == trimmed }) return candidates
    if (candidates.size >= kMaxSniffCandidates) return candidates
    return candidates + SniffCandidate(trimmed, kind)
}

/**
 * 纯函数：首次命中后的收集窗口（毫秒）。
 *
 * `collectMs` 计入总 timeout（`timeoutMs`），**不叠加**：已经过了 [elapsedMs]
 * 时窗口最多只剩 `timeoutMs - elapsedMs`；已经超时返回 0（调用方应立即收尾）。
 */
internal fun sniffCollectWindowMs(collectMs: Long, elapsedMs: Long, timeoutMs: Long): Long {
    if (collectMs <= 0L) return 0L
    val remaining = timeoutMs - elapsedMs
    if (remaining <= 0L) return 0L
    return if (collectMs > remaining) remaining else collectMs
}

/**
 * 纯函数：回给 Dart 的载荷。
 *
 * 新字段 `candidates` = `[{url, kind}]`；**保留旧的 `url` / `kind` 做兼容**
 * （取第一个候选）。`contentType` 非空才带。
 */
internal fun buildSniffPayload(
    candidates: List<SniffCandidate>,
    contentType: String? = null,
): Map<String, Any> {
    val out = mutableMapOf<String, Any>()
    out["candidates"] = candidates.map { mapOf("url" to it.url, "kind" to it.kind.wire) }
    val first = candidates.firstOrNull()
    if (first != null) {
        out["url"] = first.url
        out["kind"] = first.kind.wire
    }
    if (!contentType.isNullOrBlank()) out["contentType"] = contentType
    return out
}

/**
 * 纯函数：解 `WebView.evaluateJavascript` 的回调值。
 *
 * 回调是 JSON 编码的字符串（`"https://…"`）或字面量 `null`；个别内核 / 测试
 * 直接给裸串，所以这里对「不以引号包裹」的输入原样返回。解析失败返回 null，
 * **不抛异常**（一条坏脚本不该让整个嗅探结束）。
 */internal fun extractVideoUrlFromJsResult(raw: String?): String? {
    val url = unquoteJsString(raw)?.trim() ?: return null
    if (url.isEmpty()) return null
    val lower = url.lowercase()
    // blob: 是 MSE 的本地句柄、data: 是内联数据，两者都不是可交给 ExoPlayer 的地址
    if (lower.startsWith("blob:") || lower.startsWith("data:")) return null
    return url
}

/**
 * 纯函数：剥掉 JSON 字符串字面量的引号并处理常见转义。
 *
 * 为什么不用 `org.json.JSONTokener`：它在纯 JVM 单测里是「not mocked」的桩，
 * 而这段逻辑值得单测（URL 里出现 `\/` / `\uXXXX` 时按原文丢掉会让地址打不开）。
 */
internal fun unquoteJsString(raw: String?): String? {
    val text = raw?.trim() ?: return null
    if (text.isEmpty() || text == "null" || text == "undefined") return null
    if (text.length < 2 || !text.startsWith("\"") || !text.endsWith("\"")) {
        // 以引号开头却没闭合 = 回调被截断，宁可当「没取到」也别把半截地址交给播放器
        if (text.startsWith("\"")) return null
        return text
    }
    val body = text.substring(1, text.length - 1)
    val out = StringBuilder(body.length)
    var i = 0
    while (i < body.length) {
        val c = body[i]
        if (c != '\\') {
            out.append(c)
            i++
            continue
        }
        i++
        if (i >= body.length) break
        when (val esc = body[i]) {
            'n' -> out.append('\n')
            'r' -> out.append('\r')
            't' -> out.append('\t')
            'b' -> out.append('\b')
            'f' -> out.append('\u000C')
            '"' -> out.append('"')
            '\'' -> out.append('\'')
            '\\' -> out.append('\\')
            '/' -> out.append('/')
            'u' -> {
                if (i + 4 < body.length) {
                    body.substring(i + 1, i + 5).toIntOrNull(16)?.let { out.append(it.toChar()) }
                    i += 4
                }
            }
            else -> out.append(esc)
        }
        i++
    }
    return out.toString()
}

/**
 * 纯函数：按名字（大小写不敏感）找请求头值；没有 / 全空白返回 null。
 *
 * 规则模型的 `headers` 用 `userAgent` / `referer` 这两个驼峰键，而真正发请求
 * 要标准头名（`User-Agent` / `Referer`）—— 两边都认，调用方不必自己归一。
 */
internal fun findHeader(headers: Map<String, String>, vararg names: String): String? {
    if (headers.isEmpty()) return null
    // 归一成「小写、去掉 -/_」再比：`User-Agent` / `userAgent` / `user_agent`
    // 在 HTTP 头语义上是同一个东西，调用方不必把所有变体都列一遍。
    val wanted = names.map { it.lowercase().replace("-", "").replace("_", "") }
    for ((key, value) in headers) {
        if (value.isBlank()) continue
        val norm = key.trim().lowercase().replace("-", "").replace("_", "")
        if (wanted.contains(norm)) return value
    }
    return null
}

/**
 * 「第三方视频规则源」的无头 WebView 嗅探插件（N1，通道
 * `bili_whitelist/rule_stream`）。
 *
 * ## 为什么必须写原生 WebView
 * 项目里的 `webview_flutter` **做不了** document-start 注入与请求拦截
 * （没有 `shouldInterceptRequest` 对应 API），而规则源的核心就是「打开播放页 →
 * 抓住页面自己发出的 `.m3u8` / `.mp4` 请求」。所以这里照 `BiliCachePlugin`
 * 的结构写一个自包含插件：框架 API（`WebView` + `WebViewClient`），不新增依赖。
 *
 * ## 接口
 * - `sniff(url, headers, timeoutMs, collectMs?)` → `{candidates: [{url, kind}],
 *   url, kind, contentType?}`；失败回 `BAD_URL` / `TIMEOUT` / `NETWORK` /
 *   `NOT_FOUND` / `CANCELLED`（Dart 侧 `rule_stream_resolver.dart` 折成
 *   `timeout / cancelled / notFound / network`，永不抛到 UI）。
 *   **Y 批**：首次命中后不立刻返回，再等 `collectMs`（默认 800ms，可传参，
 *   clamp 0–3000）收集其它候选；窗口计入 `timeoutMs` 不叠加。「超时」时若
 *   已有候选则回候选（不是 TIMEOUT）。`url` / `kind` 保留为第一个候选（兼容旧 Dart）。
 * - `cancel()`：取消当前嗅探（旧调用回 `CANCELLED`）。
 * - `dispose()`：取消 + 立即销毁 WebView（引擎/页面退出时用）。
 *
 * ## 单实例串行
 * 同一时刻只允许一个嗅探：新请求进来先 `cancelActive()`（旧的回 `CANCELLED`），
 * 再开始新的。规则源搜索/播放本来也会排队，多开只会让几个页面抢同一份
 * WebView 状态。
 *
 * ## 嗅探手段
 * 1. **请求拦截**（主路径）：`shouldInterceptRequest` 在 IO 线程被调用，命中
 *    `.m3u8` / `.mp4` / `.flv` 就 post 回主线程回调 Dart，并 `loadUrl("about:blank")`
 *    停止后续请求；
 * 2. **DOM 兜底**：页面 `onPageFinished` 后每 500ms 查一次
 *    `<video currentSrc|src>` / `<source src>`（排除 `blob:` / `data:`），最多到
 *    超时。有些站点把播放地址放在 JS 里、由播放器自己请求，请求拦截仍会命中；
 *    兜底主要服务「视频已经挂在 DOM 上但还没请求」的形态。
 *
 * ## 生命周期
 * - 命中 / 超时：`stopLoading` + `about:blank`，WebView **留着复用**；
 * - 取消：立即 `about:blank` + `destroy`（契约：1 秒内不再有网络请求）；
 * - 空闲 60 秒：`destroy`（避免一个常驻的渲染进程一直占内存）；
 * - 下一次 `sniff` 会取消空闲销毁并复用同一个 WebView。
 *
 * ## 不要加权限
 * 只需要网络（manifest 已有 INTERNET）。**不加**任何存储 / 定位权限：
 * 嗅探只是打开一个网页，与浏览器做的是同一件事。
 */
class RuleStreamSnifferPlugin(private val context: Context) {

    private var channel: MethodChannel? = null
    private var handler: Handler? = null

    /** 当前正在跑的嗅探（主线程读写；IO 线程只 post 回调，不直接碰）。 */
    private var session: SniffSession? = null

    /** 复用的无 widget WebView（不在视图树里，不占界面）。 */
    private var idleWebView: WebView? = null
    private var idleDestroyTask: Runnable? = null

    /** 一次嗅探的上下文。 */
    private class SniffSession(
        val result: MethodChannel.Result,
        val webView: WebView,
        val startedAtMs: Long,
        val timeoutMs: Long,
        val collectMs: Long,
    ) {
        /** 只允许 settle 一次（请求拦截 / DOM 轮询 / 超时 / 取消会竞争）。 */
        val done = AtomicBoolean(false)
        var timeoutTask: Runnable? = null
        var pollTask: Runnable? = null
        var finishTask: Runnable? = null

        /** 已命中的候选（只在主线程读写；按 url 去重）。 */
        val candidates = mutableListOf<SniffCandidate>()
        var firstContentType: String? = null
    }

    fun register(engine: FlutterEngine) {
        handler = Handler(Looper.getMainLooper())
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "sniff" -> sniff(call, result)
                    "cancel" -> {
                        cancelActive()
                        result.success(null)
                    }
                    "dispose" -> {
                        cancelActive()
                        destroyIdleWebView()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun sniff(call: MethodCall, result: MethodChannel.Result) {
        val url = call.argument<String>("url")?.trim().orEmpty()
        if (!url.startsWith("http://") && !url.startsWith("https://")) {
            result.error("BAD_URL", "播放页地址必须是 http(s)", null)
            return
        }
        val headers = parseStreamHeaders(call.argument<Any>("headers"))
        val timeoutMs = (call.argument<Number>("timeoutMs")?.toLong() ?: kDefaultTimeoutMs)
            .coerceIn(1_000L, 60_000L)
        val collectMs = (call.argument<Number>("collectMs")?.toLong() ?: kDefaultCollectMs)
            .coerceIn(0L, kMaxCollectMs)
        val h = handler
        if (h == null) {
            result.error("NO_CONTEXT", "插件尚未绑定引擎", null)
            return
        }
        // 单实例串行：旧请求先取消（旧调用方拿到 CANCELLED）
        cancelActive()
        val view = obtainWebView(context)
        val s = SniffSession(result, view, SystemClock.uptimeMillis(), timeoutMs, collectMs)
        session = s
        cancelIdleDestroy()

        configure(view, headers)
        view.clearHistory()
        view.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView?,
                request: WebResourceRequest?,
            ): WebResourceResponse? {
                // ⚠️ 这个回调在 IO 线程：只做纯函数判定 + post，绝不直接碰 WebView
                val requestUrl = request?.url?.toString()
                val kind = sniffKindFor(requestUrl)
                if (requestUrl != null && kind != null) {
                    h.post { onCandidate(s, requestUrl, kind, null) }
                }
                return null
            }

            override fun onPageFinished(view: WebView?, pageUrl: String?) {
                if (view !== s.webView) return
                startPolling(s)
            }

            override fun onReceivedError(
                view: WebView?,
                request: WebResourceRequest?,
                error: WebResourceError?,
            ) {
                // 只有主文档失败才算「这个站打不开」；子资源失败（图片 / 广告）
                // 是常态，拿它判失败会把能播的页面误杀。
                if (request?.isForMainFrame == true) {
                    // 留痕：主文档加载失败是「这个站打不开」的唯一证据。最常见的是
                    // ERR_CLEARTEXT_NOT_PERMITTED（http 站点被 Android 明文策略拦），
                    // 没有这行日志时 Dart 侧只看到一句「网络错误」，很难自查。
                    Log.w(
                        TAG,
                        "主文档加载失败 url=${request.url} code=${error?.errorCode} " +
                            "desc=${error?.description}",
                    )
                    h.post {
                        // 已经抓到候选就别因为主文档报错丢掉它们（收集窗口内页面可能被掐）
                        if (s.candidates.isEmpty()) {
                            finishError(s, "NETWORK", error?.description?.toString() ?: "页面加载失败")
                        }
                    }
                }
            }

            override fun onReceivedHttpError(
                view: WebView?,
                request: WebResourceRequest?,
                errorResponse: WebResourceResponse?,
            ) {
                if (request?.isForMainFrame == true) {
                    val code = errorResponse?.statusCode ?: 0
                    if (code >= 400) {
                        Log.w(TAG, "主文档 HTTP $code url=${request.url}")
                        h.post {
                            if (s.candidates.isEmpty()) {
                                finishError(s, "NETWORK", "播放页返回 HTTP $code")
                            }
                        }
                    }
                }
            }
        }

        // 初始导航带上规则源要的 UA / Referer（WebView 只对主文档支持自定义头；
        // 子请求的 Referer 由内核按页面地址自动补，这正是真实浏览器行为）。
        val extra = mutableMapOf<String, String>()
        findHeader(headers, "userAgent", "user-agent", "ua")?.let { extra["User-Agent"] = it }
        findHeader(headers, "referer", "referrer")?.let { extra["Referer"] = it }
        try {
            view.loadUrl(url, extra)
        } catch (e: Exception) {
            finishError(s, "NETWORK", e.message ?: "打开播放页失败")
            return
        }

        s.timeoutTask = Runnable {
            h.post {
                if (s.candidates.isNotEmpty()) {
                    // 收集窗口还没结束但总超时先到：已有候选就用候选收尾（collectMs 计入总 timeout）
                    finishSuccess(s)
                } else {
                    finishError(
                        s,
                        "TIMEOUT",
                        "在 ${timeoutMs / 1000} 秒内没有发现可播放的媒体地址",
                    )
                }
            }
        }.also { h.postDelayed(it, timeoutMs) }
    }

    /** 设置无头 WebView 的开关（每次 sniff 都重设，防止复用残留状态）。 */
    @SuppressLint("SetJavaScriptEnabled")
    private fun configure(view: WebView, headers: Map<String, String>) {
        val settings = view.settings
        // 纯 no-op 的 WebChromeClient：JS 的 alert/confirm 在无 chrome client 时
        // 行为依内核而异（个别页面会卡在弹窗上），挂一个空实现即可。
        view.webChromeClient = WebChromeClient()
        settings.javaScriptEnabled = true
        settings.domStorageEnabled = true
        settings.blockNetworkImage = true
        settings.loadsImagesAutomatically = false
        settings.mediaPlaybackRequiresUserGesture = false
        settings.javaScriptCanOpenWindowsAutomatically = false
        // https 页面里的 http 媒体请求也必须发得出去（很多小站就是这样混排）；
        // 这里没有用户输入、也不渲染界面，放开 mixed content 的风险面很小。
        settings.mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
        settings.userAgentString = findHeader(headers, "userAgent", "user-agent", "ua")
            ?: if (Random.nextBoolean()) kDesktopUA else kMobileUA
    }

    /** 页面加载完成后轮询 `<video src>`（DOM 兜底，见类注释）。 */
    private fun startPolling(s: SniffSession) {
        if (s.done.get() || s.pollTask != null) return
        val h = handler ?: return
        val task = object : Runnable {
            override fun run() {
                if (s.done.get()) return
                s.webView.evaluateJavascript(kVideoSrcPollScript) { raw ->
                    if (s.done.get()) return@evaluateJavascript
                    val url = extractVideoUrlFromJsResult(raw)
                    val kind = sniffKindFor(url)
                    if (!url.isNullOrEmpty() && kind != null) {
                        onCandidate(s, url, kind, null)
                    }
                }
                if (!s.done.get()) h.postDelayed(this, kPollIntervalMs)
            }
        }
        s.pollTask = task
        h.postDelayed(task, kPollIntervalMs)
    }

    /**
     * 收到一条命中（主线程）：并入候选；**第一条**命中时起收集窗口。
     *
     * 窗口长度 = `min(collectMs, timeoutMs - 已过时间)`（[sniffCollectWindowMs]）：
     * 窗口 0（collectMs=0 或总超时已到）直接收尾，回到旧版「命中即返回」。
     * 重复 URL 不重置窗口（否则页面反复请求同一地址会把窗口无限续命）。
     */
    private fun onCandidate(
        s: SniffSession,
        rawUrl: String?,
        kind: SniffKind?,
        contentType: String?,
    ) {
        if (s.done.get()) return
        val next = addSniffCandidate(s.candidates, rawUrl, kind)
        if (next.size == s.candidates.size) return
        val first = s.candidates.isEmpty()
        s.candidates.clear()
        s.candidates.addAll(next)
        if (!first) return
        s.firstContentType = contentType
        val h = handler
        if (h == null) {
            finishSuccess(s)
            return
        }
        val elapsed = SystemClock.uptimeMillis() - s.startedAtMs
        val window = sniffCollectWindowMs(s.collectMs, elapsed, s.timeoutMs)
        if (window <= 0L) {
            finishSuccess(s)
            return
        }
        val task = Runnable { finishSuccess(s) }
        s.finishTask = task
        h.postDelayed(task, window)
    }

    /** 收尾成功：回全部候选（旧字段 `url` / `kind` = 第一个候选）。 */
    private fun finishSuccess(s: SniffSession) {
        if (!s.done.compareAndSet(false, true)) return
        cleanupTimers(s)
        if (session === s) session = null
        val payload = buildSniffPayload(s.candidates.toList(), s.firstContentType)
        // 先回 Dart，再停页面：命中之后页面继续跑只会多发请求
        s.result.success(payload)
        stopAndBlank(s.webView)
        scheduleIdleDestroy()
    }

    private fun finishError(s: SniffSession, code: String, message: String) {
        if (!s.done.compareAndSet(false, true)) return
        cleanupTimers(s)
        if (session === s) session = null
        s.result.error(code, message, null)
        stopAndBlank(s.webView)
        scheduleIdleDestroy()
    }

    /** 取消当前嗅探：立即销毁 WebView（1 秒内不再有网络请求）。 */
    private fun cancelActive() {
        val s = session ?: return
        session = null
        if (!s.done.compareAndSet(false, true)) return
        cleanupTimers(s)
        destroyWebView(s.webView)
        if (idleWebView === s.webView) idleWebView = null
        s.result.error("CANCELLED", "嗅探已取消", null)
    }

    private fun cleanupTimers(s: SniffSession) {
        val h = handler ?: return
        s.timeoutTask?.let { h.removeCallbacks(it) }
        s.pollTask?.let { h.removeCallbacks(it) }
        s.finishTask?.let { h.removeCallbacks(it) }
        s.timeoutTask = null
        s.pollTask = null
        s.finishTask = null
    }

    private fun obtainWebView(ctx: Context): WebView {
        idleWebView?.let { return it }
        return WebView(ctx).also { idleWebView = it }
    }

    private fun stopAndBlank(view: WebView) {
        try {
            view.stopLoading()
            view.loadUrl("about:blank")
        } catch (e: Exception) {
            Log.w(TAG, "停止页面失败：${e.message}")
        }
    }

    private fun destroyWebView(view: WebView) {
        try {
            view.stopLoading()
            view.webViewClient = WebViewClient()
            view.loadUrl("about:blank")
            view.destroy()
        } catch (e: Exception) {
            Log.w(TAG, "销毁 WebView 失败：${e.message}")
        }
    }

    private fun scheduleIdleDestroy() {
        val h = handler ?: return
        cancelIdleDestroy()
        val task = Runnable { destroyIdleWebView() }
        idleDestroyTask = task
        h.postDelayed(task, kIdleDestroyMs)
    }

    private fun cancelIdleDestroy() {
        val h = handler
        val task = idleDestroyTask
        if (h != null && task != null) h.removeCallbacks(task)
        idleDestroyTask = null
    }

    /** 空闲销毁：停页面 + `destroy`，下一次 sniff 会重新建一个。 */
    private fun destroyIdleWebView() {
        cancelIdleDestroy()
        val view = idleWebView ?: return
        idleWebView = null
        destroyWebView(view)
    }

    private companion object {
        /**
         * DOM 兜底脚本：取 `<video>` 的 currentSrc / src，再退 `<source src>`。
         * 必须 try/catch —— 页面里的 `video` 可能是被替换过的假对象。
         */
        const val kVideoSrcPollScript = """
            (function () {
              try {
                var v = document.querySelector('video');
                var u = v ? (v.currentSrc || v.src || '') : '';
                if (!u) {
                    var s = document.querySelector('source[src]');
                    u = s ? (s.src || '') : '';
                }
                return u || '';
              } catch (e) {
                return '';
              }
            })()
        """
    }
}
