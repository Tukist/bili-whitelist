package com.biliwhitelist.bili_whitelist_app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * N1 原生播放器新增的两个纯函数（`DashExoPlayer.kt`）：流格式解析 + 按次请求头。
 *
 * 为什么不测 `DashExoPlayer` 本身：它要 TextureRegistry / ExoPlayer / Surface，
 * 纯 JVM 下构造不起来（与 `RecoverableSourceErrorTest` 同一个理由）。而「非法
 * format 当 auto」「headers 只收 String:String」「下一次不带就回默认」这三条
 * 契约恰好都能在纯函数上钉死。
 */
class StreamFormatHeadersTest {

    // ------------------------------------------------------------------
    // parseStreamFormat
    // ------------------------------------------------------------------

    @Test
    fun `format 四种取值映射`() {
        assertEquals(StreamFormat.AUTO, parseStreamFormat("auto"))
        assertEquals(StreamFormat.DASH, parseStreamFormat("dash"))
        assertEquals(StreamFormat.HLS, parseStreamFormat("hls"))
        assertEquals(StreamFormat.PROGRESSIVE, parseStreamFormat("progressive"))
    }

    @Test
    fun `format 大小写与前后空白容忍`() {
        assertEquals(StreamFormat.HLS, parseStreamFormat(" HLS "))
        assertEquals(StreamFormat.PROGRESSIVE, parseStreamFormat("Progressive"))
    }

    @Test
    fun `format 缺省非法值一律 auto`() {
        assertEquals(StreamFormat.AUTO, parseStreamFormat(null))
        assertEquals(StreamFormat.AUTO, parseStreamFormat(""))
        assertEquals(StreamFormat.AUTO, parseStreamFormat("   "))
        // `m3u8` / `mp4` 不是 format 取值：规则源的 prefer 才是那套词
        assertEquals(StreamFormat.AUTO, parseStreamFormat("m3u8"))
        assertEquals(StreamFormat.AUTO, parseStreamFormat("mp4"))
    }

    // ------------------------------------------------------------------
    // parseStreamHeaders（通道入参收口）
    // ------------------------------------------------------------------

    @Test
    fun `headers 只收 String 对 String 并过滤空键`() {
        val parsed = parseStreamHeaders(
            mapOf<Any?, Any?>(
                "userAgent" to "UA",
                "Origin" to "https://o.example",
                " " to "空键",
                "" to "空键",
                1 to "数字键",
                "referer" to 5, // 值不是 String
                "nested" to mapOf("a" to "b"),
            )
        )
        assertEquals(2, parsed.size)
        assertEquals("UA", parsed["userAgent"])
        assertEquals("https://o.example", parsed["Origin"])
    }

    @Test
    fun `headers 不是 Map 时回空表（不抛）`() {
        assertTrue(parseStreamHeaders(null).isEmpty())
        assertTrue(parseStreamHeaders("junk").isEmpty())
        assertTrue(parseStreamHeaders(listOf("a" to "b")).isEmpty())
    }

    // ------------------------------------------------------------------
    // normalizeStreamHeaders（键名归一）
    // ------------------------------------------------------------------

    @Test
    fun `UA 与 Referer 的别名归一成标准头名`() {
        val normalized = normalizeStreamHeaders(
            mapOf(
                "userAgent" to "UA-A",
                "ua" to "UA-B",       // 后者覆盖前者（大小写不敏感去重）
                "referer" to "https://r.example",
                "Origin" to "https://o.example",
            )
        )
        assertEquals("UA-B", normalized["User-Agent"])
        assertEquals("https://r.example", normalized["Referer"])
        assertEquals("https://o.example", normalized["Origin"])
        // 不能再留一个 `userAgent` 的副本
        assertEquals(3, normalized.size)
    }

    @Test
    fun `重复的大小写变体只留最后一个值`() {
        val normalized = normalizeStreamHeaders(
            mapOf(
                "User-Agent" to "first",
                "user-agent" to "second",
                "USER-AGENT" to "third",
            )
        )
        assertEquals(1, normalized.size)
        assertEquals("third", normalized.values.single())
    }

    @Test
    fun `空键与全空白键被丢掉`() {
        val normalized = normalizeStreamHeaders(
            mapOf(" " to "x", "\t" to "y", "User-Agent" to "UA")
        )
        assertEquals(setOf("User-Agent"), normalized.keys)
    }

    @Test
    fun `空表 null 都回空表`() {
        assertTrue(normalizeStreamHeaders(null).isEmpty())
        assertTrue(normalizeStreamHeaders(emptyMap()).isEmpty())
    }

    // ------------------------------------------------------------------
    // mergeRequestProperties（默认头 + 本次定制）
    // ------------------------------------------------------------------

    @Test
    fun `定制 heads 覆盖同名默认头_其余默认保留`() {
        val merged = mergeRequestProperties(
            defaults = mapOf(
                "Referer" to "https://www.bilibili.com/",
                "User-Agent" to "DefaultUA",
            ),
            custom = mapOf(
                "referer" to "https://rule.example/",
            ),
        )
        assertEquals("https://rule.example/", merged["Referer"])
        assertEquals("DefaultUA", merged["User-Agent"])
        assertEquals(2, merged.size)
    }

    @Test
    fun `定制头大小写变体同样覆盖默认值`() {
        val merged = mergeRequestProperties(
            defaults = mapOf("User-Agent" to "DefaultUA"),
            custom = mapOf("userAgent" to "RuleUA"),
        )
        assertEquals(1, merged.size)
        assertEquals("RuleUA", merged["User-Agent"])
    }

    @Test
    fun `默认表里没有的键原样加进去`() {
        val merged = mergeRequestProperties(
            defaults = mapOf("User-Agent" to "DefaultUA"),
            custom = mapOf("Origin" to "https://o.example"),
        )
        assertEquals("DefaultUA", merged["User-Agent"])
        assertEquals("https://o.example", merged["Origin"])
    }
}
