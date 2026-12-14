package com.biliwhitelist.bili_whitelist_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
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
}
