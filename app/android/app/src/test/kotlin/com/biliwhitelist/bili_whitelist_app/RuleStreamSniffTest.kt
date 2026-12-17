package com.biliwhitelist.bili_whitelist_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * 无头 WebView 嗅探的**判定逻辑**单测（`RuleStreamSnifferPlugin.kt`）。
 *
 * 只测纯函数：URL / Content-Type 分类、`evaluateJavascript` 回调解码、
 * 请求头查找。真正的 WebView 行为要在模拟器上验（`flutter build` 只能保证
 * Kotlin 编译通过），但「哪些请求算媒体」正是最容易静默判错的一层 ——
 * 把 `.ts` 分片当候选会拿到第一片而不是播放列表，把 `blob:` 当候选则
 * ExoPlayer 直接打不开。
 */
class RuleStreamSniffTest {

    // ------------------------------------------------------------------
    // sniffKindFor：URL 扩展名
    // ------------------------------------------------------------------

    @Test
    fun `m3u8 结尾判 HLS`() {
        assertEquals(SniffKind.HLS, sniffKindFor("https://cdn.example/v/index.m3u8"))
        // query / fragment 不影响判定（真实站点的播放列表几乎都带 token）
        assertEquals(
            SniffKind.HLS,
            sniffKindFor("https://cdn.example/v/index.m3u8?token=abc&t=1"),
        )
        assertEquals(SniffKind.HLS, sniffKindFor("https://cdn.example/v/index.M3U8"))
    }

    @Test
    fun `mp4 flv m4v 结尾判 progressive`() {
        assertEquals(
            SniffKind.PROGRESSIVE,
            sniffKindFor("https://cdn.example/v/movie.mp4"),
        )
        assertEquals(
            SniffKind.PROGRESSIVE,
            sniffKindFor("https://cdn.example/v/live.flv?x=1"),
        )
        assertEquals(
            SniffKind.PROGRESSIVE,
            sniffKindFor("https://cdn.example/v/clip.M4V"),
        )
    }

    @Test
    fun `本地 file 与 content 的 m3u8 判 hlsLocal`() {
        assertEquals(SniffKind.HLS_LOCAL, sniffKindFor("file:///sdcard/a/index.m3u8"))
        assertEquals(
            SniffKind.HLS_LOCAL,
            sniffKindFor("content://com.android.providers/a/index.m3u8"),
        )
    }

    @Test
    fun `ts 分片不该被当成候选`() {
        // HLS 的 .ts 请求比播放列表多几十倍；命中第一片就回给 Dart 只会播不出来
        assertNull(sniffKindFor("https://cdn.example/v/seg-00001.ts"))
        assertNull(sniffKindFor("https://cdn.example/v/seg.m4s"))
    }

    @Test
    fun `非媒体地址返回 null`() {
        assertNull(sniffKindFor(null))
        assertNull(sniffKindFor(""))
        assertNull(sniffKindFor("   "))
        assertNull(sniffKindFor("https://site.example/play/123.html"))
        assertNull(sniffKindFor("https://site.example/cover.jpg"))
        assertNull(sniffKindFor("https://site.example/api/m3u8?format=json"))
    }

    // ------------------------------------------------------------------
    // sniffKindFor：Content-Type 兜底（WebView 运行时一般拿不到，留给调用方）
    // ------------------------------------------------------------------

    @Test
    fun `mpegurl 的 content type 判 HLS`() {
        assertEquals(
            SniffKind.HLS,
            sniffKindFor("https://cdn.example/playlist", "application/vnd.apple.mpegurl"),
        )
        assertEquals(
            SniffKind.HLS,
            sniffKindFor("https://cdn.example/playlist", "application/x-mpegURL"),
        )
    }

    @Test
    fun `video mp4 与 flv 的 content type 判 progressive`() {
        assertEquals(
            SniffKind.PROGRESSIVE,
            sniffKindFor("https://cdn.example/watch", "video/mp4"),
        )
        assertEquals(
            SniffKind.PROGRESSIVE,
            sniffKindFor("https://cdn.example/watch", "video/x-flv"),
        )
    }

    @Test
    fun `text html 的 content type 不算媒体`() {
        assertNull(sniffKindFor("https://site.example/play", "text/html; charset=utf-8"))
        assertNull(sniffKindFor("https://site.example/play", "application/json"))
    }

    @Test
    fun `扩展名优先于 content type`() {
        // 有些站把 m3u8 当 application/octet-stream 发；扩展名说它是播放列表就认
        assertEquals(
            SniffKind.HLS,
            sniffKindFor("https://cdn.example/a.m3u8", "application/octet-stream"),
        )
    }

    // ------------------------------------------------------------------
    // extractVideoUrlFromJsResult / unquoteJsString
    // ------------------------------------------------------------------

    @Test
    fun `evaluateJavascript 的 JSON 字符串回调能解出地址`() {
        assertEquals(
            "https://cdn.example/a.m3u8",
            extractVideoUrlFromJsResult("\"https://cdn.example/a.m3u8\""),
        )
    }

    @Test
    fun `JSON 转义（unicode 与斜杠）能还原`() {
        assertEquals(
            "https://cdn.example/a.m3u8?token=1",
            extractVideoUrlFromJsResult("\"https://cdn.example/a.m3u8\\u003ftoken=1\""),
        )
        assertEquals(
            "https://cdn.example/a/b.mp4",
            extractVideoUrlFromJsResult("\"https:\\/\\/cdn.example\\/a\\/b.mp4\""),
        )
    }

    @Test
    fun `null 空串 blob data 都返回 null`() {
        assertNull(extractVideoUrlFromJsResult(null))
        assertNull(extractVideoUrlFromJsResult(""))
        assertNull(extractVideoUrlFromJsResult("null"))
        assertNull(extractVideoUrlFromJsResult("undefined"))
        assertNull(extractVideoUrlFromJsResult("\"\""))
        assertNull(extractVideoUrlFromJsResult("\"blob:https://site.example/abc\""))
        assertNull(extractVideoUrlFromJsResult("\"data:video/mp4;base64,AAAA\""))
    }

    @Test
    fun `个别内核给裸串时原样使用`() {
        assertEquals(
            "https://cdn.example/a.mp4",
            extractVideoUrlFromJsResult("https://cdn.example/a.mp4"),
        )
    }

    @Test
    fun `unquoteJsString 对畸形输入不抛`() {
        assertNull(unquoteJsString("\"未闭合"))
        assertEquals("abc", unquoteJsString("\"abc\""))
        // 末尾两个反斜杠 = 一个转义后的字面反斜杠
        assertEquals("abc\\", unquoteJsString("\"abc\\\\\""))
    }

    // ------------------------------------------------------------------
    // findHeader
    // ------------------------------------------------------------------

    @Test
    fun `findHeader 大小写不敏感且忽略空白值`() {
        assertEquals(
            "Rule UA",
            findHeader(mapOf("userAgent" to "Rule UA"), "userAgent", "user-agent", "ua"),
        )
        assertEquals(
            "Rule UA",
            findHeader(mapOf("User-Agent" to "Rule UA"), "useragent"),
        )
        assertEquals(
            "https://r.example",
            findHeader(mapOf("Referer" to "https://r.example"), "referer"),
        )
    }

    @Test
    fun `findHeader 空表或全空白值返回 null`() {
        assertNull(findHeader(emptyMap(), "userAgent"))
        assertNull(findHeader(mapOf("userAgent" to "   "), "userAgent"))
        assertNull(findHeader(mapOf("Origin" to "https://o"), "referer"))
    }

    // ------------------------------------------------------------------
    // Y 批：多候选收集（addSniffCandidate / sniffCollectWindowMs / buildSniffPayload）
    // ------------------------------------------------------------------

    @Test
    fun `候选按 url 去重保序`() {
        val a = addSniffCandidate(emptyList(), "https://cdn.example/a.mp4", SniffKind.PROGRESSIVE)
        val ab = addSniffCandidate(a, "https://cdn.example/b.m3u8", SniffKind.HLS)
        // 同地址再来一次（页面与播放器各请求一次是常态）不新增
        val dup = addSniffCandidate(ab, "https://cdn.example/a.mp4", SniffKind.PROGRESSIVE)
        assertEquals(listOf("https://cdn.example/a.mp4", "https://cdn.example/b.m3u8"), dup.map { it.url })
        assertEquals(listOf(SniffKind.PROGRESSIVE, SniffKind.HLS), dup.map { it.kind })
        // trim 后相同也算重复
        val trimmed = addSniffCandidate(dup, "  https://cdn.example/b.m3u8  ", SniffKind.HLS)
        assertEquals(2, trimmed.size)
    }

    @Test
    fun `空地址空 kind 被忽略且候选封顶`() {
        val base = emptyList<SniffCandidate>()
        assertTrue(addSniffCandidate(base, null, SniffKind.HLS).isEmpty())
        assertTrue(addSniffCandidate(base, "   ", SniffKind.HLS).isEmpty())
        assertTrue(addSniffCandidate(base, "https://cdn.example/a.m3u8", null).isEmpty())
        var list = emptyList<SniffCandidate>()
        for (i in 0 until kMaxSniffCandidates + 3) {
            list = addSniffCandidate(list, "https://cdn.example/$i.m3u8", SniffKind.HLS)
        }
        assertEquals(kMaxSniffCandidates, list.size)
        assertEquals("https://cdn.example/0.m3u8", list.first().url)
    }

    @Test
    fun `收集窗口计入总 timeout 不叠加`() {
        // 首次命中时还没超时：窗口就是 collectMs
        assertEquals(800L, sniffCollectWindowMs(800L, 0L, 15_000L))
        // 快超时了：窗口被剩余总超时压短
        assertEquals(500L, sniffCollectWindowMs(800L, 14_500L, 15_000L))
        assertEquals(800L, sniffCollectWindowMs(800L, 14_200L, 15_000L))
        // 总超时已到 / 已超：不再等
        assertEquals(0L, sniffCollectWindowMs(800L, 15_000L, 15_000L))
        assertEquals(0L, sniffCollectWindowMs(800L, 20_000L, 15_000L))
        // collectMs=0 回到「命中即返回」
        assertEquals(0L, sniffCollectWindowMs(0L, 0L, 15_000L))
    }

    @Test
    fun `载荷保留旧 url kind 并带 candidates 列表`() {
        val candidates = listOf(
            SniffCandidate("https://cdn.example/a.mp4", SniffKind.PROGRESSIVE),
            SniffCandidate("https://cdn.example/a.m3u8", SniffKind.HLS),
        )
        val payload = buildSniffPayload(candidates, "video/mp4")
        assertEquals("https://cdn.example/a.mp4", payload["url"])
        assertEquals("progressive", payload["kind"])
        assertEquals("video/mp4", payload["contentType"])
        @Suppress("UNCHECKED_CAST")
        val list = payload["candidates"] as List<Map<String, String>>
        assertEquals(2, list.size)
        assertEquals("https://cdn.example/a.mp4", list[0]["url"])
        assertEquals("progressive", list[0]["kind"])
        assertEquals("https://cdn.example/a.m3u8", list[1]["url"])
        assertEquals("hls", list[1]["kind"])

        // 空候选 / 空 contentType 不出现在载荷里
        val empty = buildSniffPayload(emptyList(), "  ")
        assertTrue((empty["candidates"] as List<*>).isEmpty())
        assertTrue(!empty.containsKey("url"))
        assertTrue(!empty.containsKey("kind"))
        assertTrue(!empty.containsKey("contentType"))
    }
}
