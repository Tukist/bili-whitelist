package com.biliwhitelist.bili_whitelist_app

import android.content.Context
import android.graphics.SurfaceTexture
import android.net.Uri
import android.util.Log
import android.view.Surface
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.HttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.MergingMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import io.flutter.view.TextureRegistry
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.UnknownHostException

/**
 * 单播放器封装：B 站 DASH 双流（video/audio 各一条 .m4s）合并播放。
 *
 * 设计保持"哑"：只响应 Dart 侧方法调用，前后台切换等生命周期由 Dart 播放页处理。
 * 防盗链（M0 实测）：流请求必须带 Referer + 浏览器 UA（双必需），流请求不带 cookie；
 * 流 URL 带 deadline/upsig 数分钟过期 → 播放时必须实时取，不可持久化缓存。
 * ⚠️ v2.51.0 起 **UA 是构造参数**（Dart 侧经 `create(userAgent:)` 传入，设置页
 * 「免流兼容（实验）」开关会把它换成官方 App 特征 UA）。
 * ⚠️ v2.52.0 起 **Referer 不再是恒定值**：开关打开时 Dart 侧改走 App gRPC
 * `PlayView`，它的直链签名是 `platform=android`，该 CDN 策略要求**不带 Referer**
 * （带了必 403）。因此 Referer 由 [networkFactoryFor] **按 URL 分流**——App 链走
 * [appStreamDataSourceFactory]（无 Referer），其余链走 [dataSourceFactory]
 * （带 Referer），两类链在同一次会话里可以并存。
 *
 * 本地缓存播放：Dart 侧传 `file://`（或本地绝对路径）时走 [DefaultDataSource]
 * （file scheme → FileDataSource，无需防盗链头），其余逻辑（MergingMediaSource/
 * 事件/onUrlExpired）不变；本地文件不产生 HttpDataSource 错误，onUrlExpired 不误报。
 *
 * 媒体通知 / 耳机按键（v2.25.x）：本类不管通知，只把 `playWhenReady` 与 seek 事件
 * 通过 [Listener] 上报（见 [Listener.onPlayWhenReadyChanged] / [Listener.onSeeked]）；
 * 通知与会话由 [DashMediaNotification] 持有，通过 [mediaPlayer] 直接驱动播放器。
 *
 * 直播（v2.27.0+）：Dart 侧 `setDataSource(..., isLive: true)` → [prepare] 走
 * `HlsMediaSource`（B 站直播是 HLS 媒体播放列表，见 [HlsMediaSource]），且
 * **seek 全链路关掉**——构建期就不设 `seekBack/ForwardIncrementMs`（[liveMode]），
 * 播放中也不上报 [Listener.onSeeked]（直播没有进度概念，地址约 58 分钟过期后
 * 由 Dart 侧换新地址续播）。
 */
private const val TAG = "DashExoPlayer"

/** 通知栏 / 耳机「快退、快进」步长（毫秒）：与 B 站媒体通知一致（15 秒）。 */
private const val kSeekIncrementMs = 15_000L

class DashExoPlayer(
    context: Context,
    private val surfaceTextureEntry: TextureRegistry.SurfaceTextureEntry,
    /**
     * 取流请求的 User-Agent（v2.51.0 起由 Dart 侧传入，见 `BiliDashPlayerPlugin`）。
     *
     * 视频流与音频流、直播 HLS 分片**共用**这一份头（同一个 [dataSourceFactory]）。
     * 默认是浏览器 UA；设置页「免流兼容（实验）」开关打开时是官方 App 特征 UA。
     */
    userAgent: String,
    private val listener: Listener,
    /**
     * 构建期的直播标记（Dart 侧 `create(isLive: true)`，见 [BiliDashPlayerPlugin]）。
     *
     * 为什么必须在**构建期**给：ExoPlayer 的 `seekBack/ForwardIncrementMs` 只在
     * `ExoPlayer.Builder` 上可设（ExoPlayerImpl 里那两个是 final 字段，构建后
     * 改不了），而「直播不设增量」正是让 `COMMAND_SEEK_BACK/FORWARD` 从根源上
     * 不进可用命令集的手段（通知栏 / 锁屏 / 系统媒体卡片因此都没有 seek）。
     */
    private val liveMode: Boolean = false,
) {
    /** 保留 applicationContext 供本地数据源使用（构造参数只在属性初始化期可用）。 */
    private val appContext: Context = context

    /**
     * 默认 UA（[userAgent] 构造参数的存档）。
     *
     * 为什么另存一份：第三方视频规则源（N1）会按次传 `headers`，那次请求要能
     * 在**默认 UA** 的基础上覆盖；而构造参数 `userAgent` 不是 `val`，过了
     * 初始化期就只剩 `dataSourceFactory` 里那一份。默认值仍是 Dart 侧
     * `create(userAgent:)` 传来的值（旧调用行为不变）。
     */
    private val defaultUserAgent: String = userAgent

    /**
     * 当前视频的展示信息：写进 [MediaItem] 的 [MediaMetadata]，供**会话侧**
     * 消费者（Android Auto / 车机 / Wear 的 MediaController、`dumpsys media_session`）
     * 读到；本 App 自己那条通知的标题 / 副标题 / 封面由 [DashMediaNotification]
     * 渲染（防盗链头不同）。
     */
    data class Meta(val title: String, val artist: String, val coverUrl: String)

    /** 播放器事件回调（主线程触发），由插件层转成 EventChannel 事件推给 Dart。 */
    interface Listener {
        /**
         * 准备完成：[width]/[height] 为视频像素尺寸，[durationMs] 为总时长（未知时为 0）。
         *
         * ⚠️ **每次进 `STATE_READY` 都会回调**（不只 setDataSource 之后：seek、
         * 重新缓冲后也会），所以 [playWhenReady] 必须带上——Dart 侧据此决定界面
         * 播放态，否则「暂停态下 seek」会被误报成「正在播放」（v2.25.0-r2 修复）。
         */
        fun onPrepared(width: Int, height: Int, durationMs: Long, playWhenReady: Boolean)

        /** 播放到结尾。 */
        fun onCompleted()

        /** 不可自动恢复的播放错误：[code] 为 ExoPlayer errorCode，[msg] 为可读信息。 */
        fun onError(code: Int, msg: String)

        /** 可自动恢复的数据源错误（URL 过期 / 瞬时网络错误）：Dart 侧重取 playurl
         *  后调 prepare 续播（保留位置），避免弹错误打断观看。 */
        fun onUrlExpired()

        /**
         * `playWhenReady` 变化：用户经**通知栏按钮 / 耳机媒体键**点了播放或暂停。
         * 用 playWhenReady（用户意图）而不是 isPlaying（缓冲中会翻成 false）——
         * 否则每次缓冲抖动都会让播放页的播放/暂停图标闪一下。
         */
        fun onPlayWhenReadyChanged(playWhenReady: Boolean)

        /** 发生 seek（通知栏快退/快进 15 秒、拖动、断点恢复等）：回传新位置（毫秒）。 */
        fun onSeeked(positionMs: Long)
    }

    private val surfaceTexture: SurfaceTexture = surfaceTextureEntry.surfaceTexture().apply {
        // 默认缓冲尺寸；onVideoSizeChanged 拿到真实分辨率后再精确更新
        setDefaultBufferSize(1920, 1080)
    }
    private val surface = Surface(surfaceTexture)

    /** 共享数据源工厂：video/audio 两个 ProgressiveMediaSource 共用防盗链头。
     *
     * 超时取值（v2.17.14）：Media3 DefaultHttpDataSource 默认 connect/read 均为 8s，
     * 弱网/抖动（慢速读流、秒级断流）容易在 8s 处被误判超时 → 弹「播放失败」
     * 打断观看。调大为 connect 15s / read 20s：
     * - connect 15s：弱网建连、首字节慢时不再误判连接失败；
     * - read 20s：单次 socket 读超时——正常传输数据是连续的，超过 20s 收不到任何
     *   字节 ≈ 连接已死；宁可多等，配合原生重试/自动续播兜底，不在慢网上误弹错。
     *
     * ⚠️ 错误码别写错（曾是本文件的错注释）：读超时（`SocketTimeoutException`）
     * 报的是 2002 `ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT`；2001 是
     * `ERROR_CODE_IO_NETWORK_CONNECTION_FAILED`（`HttpDataSourceException`
     * 的 IOException 兜底桶，见 [isRecoverableSourceError]）；1003
     * `ERROR_CODE_TIMEOUT` 才是「超时」这个名字，但网络读超时不会走它。
     */
    private val dataSourceFactory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(15_000)
        .setReadTimeoutMs(20_000)
        .setDefaultRequestProperties(
            mapOf(
                // Referer 恒定（防盗链必需）；UA 由 Dart 侧经 create(userAgent:) 传来
                // ——「免流兼容（实验）」开关只换这一个值，别顺手把 Referer 也改了
                "Referer" to "https://www.bilibili.com/",
                "User-Agent" to userAgent,
            )
        )

    /**
     * **App 形态直链**专用的数据源工厂：只有 UA，**故意不发 Referer**（v2.52.0+）。
     *
     * 「免流兼容（实验）」开关打开后，Dart 侧改走 App gRPC `PlayView` 取流，
     * 它下发的直链 CDN 签名是 `platform=android`。该链的防盗链策略与网页链
     * **相反**：必须是 Android 特征 UA **且不带 Referer**——带任何 Referer
     * （站点首页 / App 域名 / 视频页都试过）一律 403，去掉就是 206。
     * （2026-10 实测 10 组对照；网页链 `platform=pc` 恰好反过来：要浏览器 UA +
     * Referer，带 App UA 反而 403。）
     *
     * 由 [networkFactoryFor] 按 URL 自动分流，所以同一个播放器实例混播两种链
     * （例如 PlayView 取流失败回落网页接口、或番剧走 pgc 端点）也不会串味。
     */
    private val appStreamDataSourceFactory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(15_000)
        .setReadTimeoutMs(20_000)
        .setDefaultRequestProperties(
            mapOf(
                "User-Agent" to userAgent, // 无 Referer：App 链带了就 403
            )
        )

    /**
     * 网络流按 URL 选数据源工厂：CDN 签名里 `platform=android` = App 形态直链，
     * 走 [appStreamDataSourceFactory]（无 Referer）；其余（网页/番剧/REST 链一律
     * `platform=pc`，直播 HLS 无该参数）走 [dataSourceFactory]（带 Referer）。
     *
     * 判据取 URL 里的签名参数而不是「开关状态」：同一次会话里两种链可能并存
     * （PlayView 失败回落、番剧走 pgc），按开关判会误伤其中一条。
     *
     * [headers]（N1，第三方视频规则源）：非空时**本次调用**改用
     * [customHttpDataSourceFactory]（在默认 UA 上覆盖传入项），不再看上面的
     * `platform=android` 分流 —— 第三方站点与 B 站 CDN 的防盗链规则无关，
     * 拿 B 站那套分流只会发出错的头。
     */
    private fun networkFactoryFor(
        url: String,
        headers: Map<String, String> = emptyMap(),
    ): DefaultHttpDataSource.Factory =
        if (headers.isNotEmpty()) customHttpDataSourceFactory(headers)
        else if (url.contains("platform=android")) appStreamDataSourceFactory
        else dataSourceFactory

    /**
     * **按次**定制请求头的数据源工厂（N1）。
     *
     * 为什么每次新建而不是改共享工厂：`setDefaultRequestProperties` 是工厂级状态，
     * 改一次就会影响同一个播放器后续所有请求（包括下一次不带 headers 的
     * `setDataSource`）—— 而契约是「headers 只在本次生效，下一次不带就回到
     * 默认（Referer 仍是 B 站）」。新建一个工厂是唯一不污染全局的做法。
     *
     * 基线只放**默认 UA**，**故意不放 B 站 Referer**：定制头模式下调用方是
     * 第三方规则源，B 站 Referer 不在对方 CDN 的防盗链白名单里（不少站点
     * 「带错 Referer 就 403、不带反而放行」）。规则里没写 UA 时用默认浏览器 UA
     * 兜底；规则里写了 Referer 才发 Referer。
     */
    private fun customHttpDataSourceFactory(
        headers: Map<String, String>,
    ): DefaultHttpDataSource.Factory {
        val base = mapOf("User-Agent" to defaultUserAgent)
        return DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(15_000)
            .setReadTimeoutMs(20_000)
            .setDefaultRequestProperties(mergeRequestProperties(base, headers))
    }

    /**
     * 本地数据源：[DefaultDataSource] 自己按 scheme 分派 —— `file:` 走
     * FileDataSource、**`content:` 走 ContentDataSource**（media3 aar 自带，
     * SAF 授权后的 URI 由它读），都不设置防盗链头。
     */
    private val localDataSourceFactory = DefaultDataSource.Factory(appContext)

    /** 当前倍速（Dart 侧每次 setPlaybackSpeed 更新；prepare 兜底用，防止换源后被重置）。 */
    @Volatile
    private var speed: Float = 1f

    /**
     * 当前是否在播直播（[prepare] 按 Dart 侧的 `isLive` 写入）。
     *
     * 通知层（[DashMediaNotification.bind]）读它决定要不要挂「快退 / 快进」
     * 按钮与会话命令——直播不能 seek（见 [liveMode] 的说明）。
     */
    var isLive: Boolean = liveMode
        private set

    private val player: ExoPlayer = ExoPlayer.Builder(appContext).apply {
        // 通知栏「快退 15 秒 / 快进 15 秒」与耳机线控的 seekBack()/seekForward()
        // 都按这个步长走（默认 5s/15s 不符合 B 站习惯，这里统一 15s）。
        // ⚠️ 直播**不设**（见 [liveMode]）：设了就等于把
        // COMMAND_SEEK_BACK/FORWARD/SEEK_TO_PREVIOUS 声明为可用，锁屏 / 车机 /
        // 系统媒体卡片会据此渲染出快进快退按钮，点下去还会真的跳位置。
        if (!liveMode) {
            setSeekBackIncrementMs(kSeekIncrementMs)
            setSeekForwardIncrementMs(kSeekIncrementMs)
        }
    }.build().apply {
        setVideoSurface(surface)
        addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                when (state) {
                    Player.STATE_READY -> emitPrepared()
                    Player.STATE_ENDED -> listener.onCompleted()
                    else -> Unit
                }
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                // 按真实视频分辨率更新纹理缓冲尺寸，保证清晰度
                if (videoSize.width > 0 && videoSize.height > 0) {
                    Log.i(TAG, "onVideoSizeChanged ${videoSize.width}x${videoSize.height}")
                    surfaceTexture.setDefaultBufferSize(videoSize.width, videoSize.height)
                }
            }

            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                listener.onPlayWhenReadyChanged(playWhenReady)
            }

            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo,
                newPosition: Player.PositionInfo,
                reason: Int,
            ) {
                // 只回传 seek（通知栏快退快进 / 拖动 / 断点恢复）：其他原因（自动
                // 跳变、repeat）不是用户操作，不必让 Dart 侧刷新状态。
                // 直播一律不上报：直播没有进度条，Dart 侧收到只会是噪声
                // （换源 / 追直播窗口本身也会产生 SEEK 型的 discontinuity）。
                if (reason == Player.DISCONTINUITY_REASON_SEEK && !isLive) {
                    listener.onSeeked(newPosition.positionMs)
                }
            }

            override fun onPlayerError(error: PlaybackException) {
                if (isRecoverableSourceError(error.errorCode, error.cause)) {
                    // URL 过期或瞬时网络错误（超时/断连/5xx 等）：交给 Dart 侧重取
                    // playurl 续播（保留位置），不弹错误打断观看
                    listener.onUrlExpired()
                } else {
                    listener.onError(
                        error.errorCode,
                        error.message ?: error.cause?.message ?: "播放失败",
                    )
                }
            }
        })
    }

    /** 底层播放器：媒体会话（耳机媒体键）与媒体通知直接读它的播放状态。 */
    val mediaPlayer: Player get() = player

    /**
     * 组源并播放：video/audio 各建 ProgressiveMediaSource，再 MergingMediaSource 合并。
     * [audioUrl] 传空/Null 时退化为 mp4 单流（老视频降级）。[positionMs] 用于过期续播。
     *
     * 本地缓存（[isLocalUri]）走 [localDataSourceFactory]（无防盗链头）；
     * 网络流按 URL 分流（[networkFactoryFor]）：App 形态直链（`platform=android`）
     * 走 [appStreamDataSourceFactory]（UA、无 Referer），其余走 [dataSourceFactory]
     * （Referer + UA）。
     *
     * [meta] 非空时写进 video 源 MediaItem 的 MediaMetadata（标题 / UP 名 / 封面
     * URL）——系统媒体控件与「媒体续播」卡片据此显示，不影响解码与播放。
     *
     * [isLive] = true（v2.27.0+）：**直播分支**，只有一条 HLS 媒体播放列表
     * （B 站直播是 HLS，**不是** Dashboard 双流）——
     * - 用 [HlsMediaSource]（媒体3 的 HLS 解析器；需 media3-exoplayer-hls 依赖），
     *   **不用** [MergingMediaSource]；
     * - 片段的防盗链头复用同一个 [dataSourceFactory]（HLS 播放列表与 .m4s
     *   分片同一个 CDN 域，Referer/UA 缺一不可）；
     * - 定位用 `seekToDefaultPosition()`（直播窗口的默认位置 ≈ 最新处），
     *   而不是 VOD 那套 `seekTo(positionMs)`：直播没有"上次看到哪"的语义，
     *   续期换新地址后要回到最新，不能把旧位置带过去；
     * - 直播的 `player.duration == C.TIME_UNSET` → [emitPrepared] 报
     *   `durationMs = 0`，Dart 侧按「时长未知」处理（这是**预期**行为，
     *   不要改 emitPrepared 的语义）。
     *
     * [audioOnly] = true（v2.55.0+，App 内「听视频」）：**只听音频**——
     * 只用 [audioUrl] 建一条 [ProgressiveMediaSource]，不建视频源、不建
     * [MergingMediaSource]，因此**视频轨一个字节都不请求**。[videoUrl] 传空串
     * 即可（本分支不读它）。[audioUrl] 缺失 → 抛 [IllegalArgumentException]
     * （插件层回 error，Dart 侧提示「拿不到独立音频轨」并回落视频）。
     * 与 [isLive] 互斥（直播不会进这个分支：Dart 侧只有 VOD 会传 audioOnly）。
     *
     * [format]（N1，第三方视频规则源）：`dash` / `hls` / `progressive` / `auto`，
     * 解析见 [parseStreamFormat]（非法值当 `auto`）。语义：
     * - `hls`：VOD HLS（`.m3u8`）必须走 [HlsMediaSource] —— 以前只有直播分支
     *   用它，VOD 落 [ProgressiveMediaSource] 会直接解析失败；这里**保留 seek**
     *   （不套直播那套关 seek 的逻辑，[liveMode] / [isLive] 才是关 seek 的判据）；
     * - `progressive`：单文件直链（mp4/flv），建一条 [ProgressiveMediaSource]；
     * - `dash` / `auto`：保持原有判定（双流 [MergingMediaSource] / 单流）。
     * [isLive] 仍然优先走直播 HLS 分支（直播关 seek 的语义不变）。
     *
     * [headers]（N1）：**本次调用**的附加请求头（键名大小写不敏感，`userAgent` /
     * `referer` 会归一成 `User-Agent` / `Referer`）。只在本次生效 —— 下一次
     * 不带就回到默认（Referer 仍是 B 站）。本地 URI 仍走本地数据源、不发这些头。
     */
    fun prepare(
        videoUrl: String,
        audioUrl: String?,
        positionMs: Long,
        meta: Meta? = null,
        isLive: Boolean = false,
        audioOnly: Boolean = false,
        format: StreamFormat = StreamFormat.AUTO,
        headers: Map<String, String> = emptyMap(),
    ) {
        this.isLive = isLive
        // 归一一次：别名（userAgent / referer / User-Agent）在这一层就统一，
        // 后面的工厂 / 分支只看这一份，不会出现两个同名头一起上线的形态。
        val customHeaders = normalizeStreamHeaders(headers)
        val mediaSource = if (isLive) {
            // 直播：单条 HLS 源（网络流；直播不存在本地文件形态）
            HlsMediaSource.Factory(networkFactoryFor(videoUrl, customHeaders))
                .createMediaSource(buildMediaItem(videoUrl, meta))
        } else if (audioOnly) {
            // v2.55.0「听视频」：只有音频轨 → **只建一个** ProgressiveMediaSource。
            // 不建视频源，也就不会构造 MergingMediaSource → 视频轨零请求（省流量
            // 的全部意义在这里，别为了「少写一个分支」把视频源建了再丢弃）。
            // 音频地址缺失时**直接抛错**（由插件层回 error）：宁可让 Dart 侧提示
            // 「拿不到独立音频轨」，也不能静默播点别的把用户骗过去。
            val audio = audioUrl
            require(!audio.isNullOrEmpty()) { "audioOnly 模式必须给音频地址" }
            val audioFactory =
                if (isLocalUri(audio)) localDataSourceFactory
                else networkFactoryFor(audio, customHeaders)
            ProgressiveMediaSource.Factory(audioFactory)
                .createMediaSource(buildMediaItem(audio, meta))
        } else if (format == StreamFormat.HLS) {
            // VOD HLS（N1）：第三方规则源嗅探到的 `.m3u8`。以前这条链落到
            // ProgressiveMediaSource 会报「容器格式不支持」—— HLS 必须由
            // HlsMediaSource 解析。**不关 seek**：liveMode / isLive 才是那条判据。
            val factory =
                if (isLocalUri(videoUrl)) localDataSourceFactory
                else networkFactoryFor(videoUrl, customHeaders)
            HlsMediaSource.Factory(factory)
                .createMediaSource(buildMediaItem(videoUrl, meta))
        } else if (format == StreamFormat.PROGRESSIVE) {
            // 单文件直链（mp4 / flv）：与「mp4 无音轨」旧分支同形；给了音频轨
            // 也照旧合并（规则源通常不给，但别在这里静默丢掉一条轨）。
            val videoFactory =
                if (isLocalUri(videoUrl)) localDataSourceFactory
                else networkFactoryFor(videoUrl, customHeaders)
            val videoSource = ProgressiveMediaSource.Factory(videoFactory)
                .createMediaSource(buildMediaItem(videoUrl, meta))
            if (audioUrl.isNullOrEmpty()) {
                videoSource
            } else {
                val audioFactory =
                    if (isLocalUri(audioUrl)) localDataSourceFactory
                    else networkFactoryFor(audioUrl, customHeaders)
                val audioSource = ProgressiveMediaSource.Factory(audioFactory)
                    .createMediaSource(MediaItem.fromUri(audioUrl))
                MergingMediaSource(videoSource, audioSource)
            }
        } else {
            val videoFactory =
                if (isLocalUri(videoUrl)) localDataSourceFactory
                else networkFactoryFor(videoUrl, customHeaders)
            val videoSource = ProgressiveMediaSource.Factory(videoFactory)
                .createMediaSource(buildMediaItem(videoUrl, meta))
            if (audioUrl.isNullOrEmpty()) {
                videoSource
            } else {
                val audioFactory =
                    if (isLocalUri(audioUrl)) localDataSourceFactory
                    else networkFactoryFor(audioUrl, customHeaders)
                val audioSource = ProgressiveMediaSource.Factory(audioFactory)
                    .createMediaSource(MediaItem.fromUri(audioUrl))
                MergingMediaSource(videoSource, audioSource)
            }
        }
        // resetPosition=false：不重置位置，之后显式 seekTo（供 URL 过期续播）
        player.setMediaSource(mediaSource, /* resetPosition= */ false)
        if (isLive) {
            player.seekToDefaultPosition() // 直播：落到窗口默认位置（≈ 最新）
        } else {
            player.seekTo(positionMs)
        }
        player.prepare()
        player.play()
        // 兜底：换源（prepare）后按当前倍速重设，防被重置回 1x
        // （直播页没有倍速入口，恒为 1x，这里也不用特判）
        if (speed != 1f) player.setPlaybackSpeed(speed)
    }

    /** 组 MediaItem：带展示元信息（会话侧消费者读）；字段为空则不带，保持干净。 */
    private fun buildMediaItem(url: String, meta: Meta?): MediaItem {
        if (meta == null) return MediaItem.fromUri(url)
        val metadata = MediaMetadata.Builder()
            .setTitle(meta.title.ifEmpty { null })
            .setArtist(meta.artist.ifEmpty { null })
            .setArtworkUri(meta.coverUrl.takeIf { it.isNotEmpty() }?.let { Uri.parse(it) })
            .build()
        return MediaItem.Builder().setUri(url).setMediaMetadata(metadata).build()
    }

    /**
     * 是否为**本地**地址（走 [localDataSourceFactory]，不带防盗链头）。
     *
     * 认三种（v2.80.0 加 `content:`）：
     * - `file:` scheme（App 自己下载的离线缓存）；
     * - 不带 scheme 的绝对路径（`/data/user/0/…/x.m4s`）；
     * - **`content:` scheme**（SAF 给的 `content://com.android.externalstorage…`
     *   —— B 站客户端缓存视频那条路，URI 由 `BiliCachePlugin` 扫描得到）。
     *
     * 为什么 `content:` 必须显式认：不认就会落到 [networkFactoryFor] 的
     * `DefaultHttpDataSource`，它对 `content://` 会直接报
     * `Unsupported uri scheme`。而 [DefaultDataSource] 内部本来就能把
     * `content:` 分派给 media3 自带的 `ContentDataSource`，所以这里只要让它
     * 走本地工厂，播放链路不用动一行。
     */
    private fun isLocalUri(url: String?): Boolean {
        if (url.isNullOrEmpty()) return false
        if (url.startsWith("file:")) return true
        if (url.startsWith("content:")) return true
        return !url.contains("://") && url.startsWith("/")
    }

    fun play() = player.play()

    fun pause() = player.pause()

    /** 跳转定位。直播（[isLive]）下为**空操作**：直播没有进度可跳（见 [liveMode]）。 */
    fun seekTo(positionMs: Long) {
        if (isLive) return
        player.seekTo(positionMs)
    }

    /**
     * 设置播放倍速。ExoPlayer(Media3) 合法区间约 [0.25, 4.0]（PlaybackParameters），
     * 档位上限 3.0 在内；越界 clamp 到区间边界。
     */
    fun setPlaybackSpeed(speed: Float) {
        val clamped = speed.coerceIn(0.25f, 4.0f)
        this.speed = clamped
        player.setPlaybackSpeed(clamped)
        Log.i(TAG, "setPlaybackSpeed $clamped")
    }

    fun setVolume(volume: Float) {
        player.volume = volume
    }

    fun getPosition(): Long = player.currentPosition

    /** 准备完成：回报视频宽高与总时长（ms）+ 当前播放意图，Dart 侧据此初始化进度条与播放态。 */
    private fun emitPrepared() {
        val duration = if (player.duration == C.TIME_UNSET) 0L else player.duration
        val size = player.videoSize
        // playWhenReady（用户意图）而不是 isPlaying（缓冲中会翻成 false）：
        // 暂停态下 seek 也会走到这里，带上它 Dart 才不会把界面改成「正在播放」
        listener.onPrepared(size.width, size.height, duration, player.playWhenReady)
    }

    fun dispose() {
        player.release()
        surface.release()
        surfaceTexture.release()
        surfaceTextureEntry.release()
    }
}

/**
 * 可自动恢复的数据源错误判定：URL 过期或瞬时网络错误 → true（Dart 侧换源续播：
 * 先轮转备用线路，候选耗尽才重取 playurl）。
 *
 * 输入刻意只要 [errorCode] + [cause]（而不是 `PlaybackException` 本身）：这样它是
 * **纯函数**，JVM 单测（`android/app/src/test/...`）不需要构造 media3 的
 * `PlaybackException`（那个构造器内部要 `Clock.DEFAULT.elapsedRealtime()`，
 * 依赖 Android 的 `SystemClock`，纯 JVM 下跑不起来）就能覆盖分类逻辑。
 *
 * 两类特征（**先看错误码，再看 cause 链**）：
 * 1) media3 的 IO 错误码：`ERROR_CODE_IO_NETWORK_CONNECTION_FAILED`(2001) /
 *    `ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT`(2002)。**只看 cause 类型会漏**——
 *    media3 1.5.1 的 `HttpDataSourceException.createForIOException` 里
 *    `SocketTimeoutException`→2002、`InterruptedIOException`→1004、
 *    cleartext 文案→2007，**其余一切 IOException（EOFException、SSLException、
 *    通用 IOException）全归一成 2001**：2001 是「IO 兜底桶」，只有按错误码才认得住。
 *    ⚠️ 故意**不含** `ERROR_CODE_IO_UNSPECIFIED`(2000)：HTTP 取流路径上它会被
 *    `HttpDataSourceException.assignErrorCode` 就地改写成 2001（type=OPEN）本就走
 *    上面这条；真保持 2000 的是本地/其它数据源（FileDataSource 等），把它们也当
 *    可恢复只会「重取 playurl 再打开同一个坏文件」空转，把错误页推迟几秒。
 *    同理不含 `ERROR_CODE_IO_FILE_NOT_FOUND`(2005) 与解析/解码类（4001+）。
 * 2) cause 链上的 Java 原生异常（保留原有白名单，覆盖不走 HttpDataSource 包装
 *    或包装类型变化的历史/边界形态）：
 *    - URL 过期/被拦：`HttpDataSource.InvalidResponseCodeException` 的
 *      403/404/410/429 或 5xx（流地址 deadline/upsig 过期、防盗链、CDN/网关瞬时故障）；
 *    - 瞬时网络错误：读/建连超时（`SocketTimeoutException`）、域名解析失败
 *      （`UnknownHostException`）、连接被重置/拒绝/断开（`SocketException` 及其
 *      子类 `ConnectException`）。Media3 1.5.x 已移除 `HttpDataSource.TimeoutException`，
 *      超时以 `HttpDataSourceException` 包装 `SocketTimeoutException` 呈现（本函数沿
 *      cause 链可达内层），因此按 java.net 原生异常判定，不依赖 media3 具体包装类型。
 *
 * 其余（格式损坏/解码失败/本地文件缺失等）为真失败 → 走 onError 弹错误。
 *
 * ⚠️ Dart 侧有一份**等价的错误码镜像判定**（`lib/pages/player_page.dart` 的
 * `kRecoverableNativeErrorCodes`，用于「原生报错也先试一次自动续播」的兜底），
 * 两边改动必须同步。
 */
internal fun isRecoverableSourceError(errorCode: Int, cause: Throwable?): Boolean {
    // ① 先按 media3 的错误码判：2001/2002 是网络 IO 的两只「兜底桶」
    //    （2001 收 EOF/SSL/通用 IOException，2002 收 SocketTimeoutException）
    if (errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED ||
        errorCode == PlaybackException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT
    ) {
        return true
    }
    // ② 再沿 cause 链按 java.net 原生异常 / HTTP 状态码判
    var c: Throwable? = cause
    while (c != null) {
        if (c is HttpDataSource.InvalidResponseCodeException &&
            isRecoverableHttpStatus(c.responseCode)
        ) {
            return true
        }
        if (c is SocketTimeoutException || c is UnknownHostException ||
            c is SocketException
        ) {
            return true
        }
        c = c.cause
    }
    return false
}

/**
 * HTTP 状态码是否属于「可自动恢复」的数据源错误：403/404/410（流地址
 * deadline/upsig 过期、防盗链）+ 429/5xx（CDN/网关瞬时故障，重取流换新签名地址
 * 同样可自愈）；其余（400/401/402/418…）是真失败，不重试。
 *
 * 单独抽成纯函数是为了可单测：`HttpDataSource.InvalidResponseCodeException`
 * 在纯 JVM 单测里造不出来（它的构造参数要 `DataSpec`，而 `DataSpec` 对
 * `android.net.Uri` 做了 `checkNotNull`，JVM 单测里 `Uri` 恒为 null），所以把
 * **状态码策略**和**类型分派**分开——策略（本函数）有测试覆盖，分派那行是
 * 一眼可读的 `is` 判断。
 */
internal fun isRecoverableHttpStatus(code: Int): Boolean =
    code in setOf(403, 404, 410, 429) || code in 500..599

// ==================== N1：按次格式 / 请求头（纯函数，可 JVM 单测） ====================

/**
 * 播放源格式（Dart 侧 `setDataSource(format:)`）。
 *
 * 只有 [HLS] / [PROGRESSIVE] 会改变组源方式；[DASH] 与 [AUTO] 都保持
 * 「双流 Progressive + Merging」的原有判定（DASH 是 B 站 m4s 双轨的既有形态）。
 */
enum class StreamFormat {
    /** 保持原有判定（不传 / 非法值的落点）。 */
    AUTO,

    /** B 站 DASH 双轨（既有行为）。 */
    DASH,

    /** VOD HLS（`.m3u8`）：走 [HlsMediaSource]，**保留 seek**。 */
    HLS,

    /** 单文件直链（mp4 / flv）：单条 ProgressiveMediaSource。 */
    PROGRESSIVE,
}

/**
 * 解析 Dart 传来的 `format` 字符串；**非法值一律当 [StreamFormat.AUTO]**。
 *
 * 为什么宽容：格式串是 Dart 侧新参数，旧调用根本不传、手写规则也可能拼错
 * （`HLS ` / `m3u8`）。这里判失败只会让「本来能播的规则源」报参数错误，
 * 而回落到原判定至少还有机会播出来。
 */
internal fun parseStreamFormat(raw: String?): StreamFormat =
    when (raw?.trim()?.lowercase()) {
        "dash" -> StreamFormat.DASH
        "hls" -> StreamFormat.HLS
        "progressive" -> StreamFormat.PROGRESSIVE
        else -> StreamFormat.AUTO
    }

/**
 * 把 MethodChannel 传来的 `headers` 收成 `String: String`。
 *
 * 通道里是 `Map<Object?, Object?>`：数字键、null 值、嵌套 Map 都可能出现
 * （Dart 侧写错 / 未来别的调用方）。这些**逐项丢弃**而不是让整次 setDataSource
 * 失败 —— 一个坏 header 不该让视频播不出来。空键（含全空白）一并过滤。
 */
internal fun parseStreamHeaders(raw: Any?): Map<String, String> {
    if (raw !is Map<*, *>) return emptyMap()
    val out = LinkedHashMap<String, String>()
    for ((k, v) in raw) {
        if (k !is String || v !is String) continue
        if (k.isBlank()) continue
        out[k] = v
    }
    return out
}

/**
 * 请求头键名归一 + 空键过滤（本次调用专用）。
 *
 * `userAgent` / `user-agent` / `ua` 统一成 `User-Agent`，`referer` / `referrer`
 * 统一成 `Referer` —— 不归一的话 Dart 侧传 `{userAgent, User-Agent}` 会在
 * `setDefaultRequestProperties` 里变成**两个不同的头**，真正发出哪个由底层
 * 折叠决定（`Referer` / `referer` 那条坑在书源请求头合并里踩过）。
 * 其它键原样保留（规则源可能要给 `Origin` / `Cookie` 之类）。
 */
internal fun normalizeStreamHeaders(headers: Map<String, String>?): Map<String, String> {
    if (headers.isNullOrEmpty()) return emptyMap()
    val out = LinkedHashMap<String, String>()
    for ((rawKey, value) in headers) {
        val key = rawKey.trim()
        if (key.isEmpty()) continue
        val name = when (key.lowercase()) {
            "useragent", "user-agent", "ua" -> "User-Agent"
            "referer", "referrer" -> "Referer"
            else -> key
        }
        // 大小写不敏感的后者覆盖前者：同一语义的头只能留一个
        val existing = out.keys.firstOrNull { it.equals(name, ignoreCase = true) }
        if (existing != null) out.remove(existing)
        out[name] = value
    }
    return out
}

/**
 * 默认请求头 + 本次定制头（[custom] 覆盖同名项，键名大小写不敏感）。
 *
 * 单独抽成纯函数是为了可单测：`DashExoPlayer` 本身在纯 JVM 下构造不起来
 * （TextureRegistry / ExoPlayer 都要 Android 运行时），而「覆盖顺序」正是
 * 「headers 只在本次生效」这条契约的核心。
 */
internal fun mergeRequestProperties(
    defaults: Map<String, String>,
    custom: Map<String, String>,
): Map<String, String> {
    val out = LinkedHashMap(defaults)
    for ((key, value) in normalizeStreamHeaders(custom)) {
        val existing = out.keys.firstOrNull { it.equals(key, ignoreCase = true) }
        if (existing != null) out.remove(existing)
        out[key] = value
    }
    return out
}
