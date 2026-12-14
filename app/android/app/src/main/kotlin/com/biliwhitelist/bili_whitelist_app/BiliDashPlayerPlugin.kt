package com.biliwhitelist.bili_whitelist_app

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.FlutterPlugin.FlutterPluginBinding
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.view.TextureRegistry

/// 浏览器 UA 兜底值：与 lib/config.dart 的 kBrowserUA 完全一致（防盗链双必需之一）。
///
/// ⚠️ v2.51.0 起播放器用的 UA **以 Dart 侧 `create(userAgent:)` 传进来的为准**
/// （设置页「免流兼容（实验）」开关决定传浏览器 UA 还是官方 App 特征 UA）——
/// 本常量只剩两个用途：① Dart 没传 / 传空时的兜底；② **通知封面**下载
/// （[DashMediaNotification]，那是图片请求，实测非浏览器 UA 取 i*.hdslb.com 会
/// 403，所以刻意不跟着开关走）。
private const val kBrowserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

private const val TAG = "BiliDashPlayerPlugin"

/// Android 13+ 通知运行时权限的请求码（结果不需要处理，只为不与相册的码冲突）。
private const val kReqNotification = 9048

/**
 * B 站 DASH 双流播放原生插件（MethodChannel: `bili_dash_player`）。
 *
 * - `create(isLive, userAgent)`：创建播放器 + TextureRegistry 纹理，返回 textureId
 *   （Dart 侧 Texture 渲染）。`isLive`（v2.27.0+）必须在**创建期**告知：直播不设
 *   seekBack/ForwardIncrementMs（那两个只能在 ExoPlayer.Builder 上设，见
 *   [DashExoPlayer]），旧调用不带该参数 → 默认 false（VOD，行为不变）。
 *   `userAgent`（v2.51.0+）为取流请求的 UA，**由 Dart 侧传**（设置页「免流兼容
 *   （实验）」开关决定值）；缺省 / 空串 → 回退 [kBrowserUA]（旧调用行为不变）
 * - `setDataSource(videoUrl, audioUrl, positionMs, title, artist, coverUrl, isLive, audioOnly,
 *   format, headers)`：
 *   VOD 走 MergingMediaSource 组源后播放；`isLive` = true 走 HlsMediaSource
 *   （B 站直播是 HLS）；`audioOnly` = true（v2.55.0+）**只听音频**——只用
 *   audioUrl 建一条 ProgressiveMediaSource（视频轨零请求，App 内「听视频」用）。
 *   后三个字段只写进 MediaItem 元信息，供会话侧消费者 /
 *   Android Auto 读；通知文案见 `updateNowPlaying`。`isLive` / `audioOnly`
 *   缺省 false（容错旧调用）
 * - `format`（N1，第三方视频规则源）：`dash` / `hls` / `progressive` / `auto`，
 *   缺省 / 非法值 = `auto`（保持原有判定）。`hls` 走 **VOD HlsMediaSource**
 *   且保留 seek（只对 `.m3u8` 规则源有意义，B 站 VOD 不走这条）
 * - `headers`（N1）：**本次调用**的附加请求头，只收 `String: String`、过滤空键；
 *   `userAgent` / `referer` 归一成标准头名。下一次不带就回到默认（Referer 仍是
 *   B 站），不污染全局
 * - `play` / `pause` / `seekTo` / `setVolume` / `setPlaybackSpeed` / `getPosition` / `dispose`
 * - `updateNowPlaying(textureId, title, artist, coverUrl, status, playing, positionMs,
 *   durationMs, hasPrev, hasNext)`：同步媒体通知内容（v2.25.x，见 [DashMediaNotification]）。
 *   `hasPrev`/`hasNext`（v2.30.0-r2）缺省 false = 没有上下集：通知收起行维持
 *   `快退15s / 暂停 / 快进15s`；两者都为 true 时才换成 `上一集 / 暂停 / 下一集`
 * - `requestNotificationPermission`：Android 13+ 通知权限（v2.25.0-r2 起通知**不再**
 *   绑媒体会话 token，因此不再享受「媒体会话通知」的权限豁免，这条请求是必需的）
 * - 事件通过 EventChannel `bili_dash_player/events` 回推（载荷带 textureId 区分播放器）：
 *   onPrepared(width,height,durationMs,playWhenReady) / onCompleted /
 *   onError(code,message) / onUrlExpired / onMediaAction(action,positionMs)
 *
 * 注册方式：应用内嵌插件（写在 app 模块）不走 GeneratedPluginRegistrant，在
 * MainActivity.configureFlutterEngine 里 `plugins.add(BiliDashPlayerPlugin())` 显式注册。
 * 纹理从 FlutterPluginBinding.textureRegistry 获取（v2 embedding 官方途径，
 * 与 video_player_android 一致）；ActivityAware 用于请求通知权限（Android 13+）。
 */
class BiliDashPlayerPlugin : FlutterPlugin, MethodCallHandler, ActivityAware {
    private var context: android.content.Context? = null
    private var messenger: BinaryMessenger? = null
    private var textureRegistry: TextureRegistry? = null
    private var channel: MethodChannel? = null
    private var eventChannel: EventChannel? = null

    /** 当前 Activity（仅用于请求通知权限；detach 时置空防泄漏）。 */
    private var activity: Activity? = null

    /** 媒体通知 + 媒体会话（懒建：第一次 updateNowPlaying 时才需要）。 */
    private var notification: DashMediaNotification? = null

    private val players = HashMap<Long, DashExoPlayer>()
    private val eventSink = QueuingEventSink()

    override fun onAttachedToEngine(binding: FlutterPluginBinding) {
        context = binding.applicationContext
        messenger = binding.binaryMessenger
        textureRegistry = binding.textureRegistry
        channel = MethodChannel(binding.binaryMessenger, "bili_dash_player").also {
            it.setMethodCallHandler(this)
        }
        eventChannel = EventChannel(binding.binaryMessenger, "bili_dash_player/events").also {
            it.setStreamHandler(eventSink)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        notification?.release()
        notification = null
        for (player in players.values) player.dispose()
        players.clear()
        eventSink.clear()
        context = null
        messenger = null
        textureRegistry = null
    }

    // ---- ActivityAware：仅记录 Activity（Android 13+ 请求通知权限用） ----

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: Result) {
        try {
            when (call.method) {
                "create" -> result.success(
                    createPlayer(
                        isLive = call.argument<Boolean>("isLive") ?: false,
                        // 取流 UA（v2.51.0+）：Dart 侧传（「免流兼容（实验）」开关
                        // 决定值）；缺省 / 空串回退浏览器 UA，旧调用行为不变
                        userAgent = call.argument<String>("userAgent")
                            ?.takeIf { it.isNotBlank() } ?: kBrowserUA,
                    )
                )
                "setDataSource" -> {
                    val id = call.argument<Number>("textureId")!!.toLong()
                    // videoUrl 在「只听音频」（v2.55.0）下是空串：容错成 ""，
                    // 不再 `!!` 强解（旧 Dart 调用一直传非空，行为不变）
                    val videoUrl = call.argument<String>("videoUrl") ?: ""
                    val audioUrl = call.argument<String>("audioUrl")
                    val positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L
                    // 直播标记（v2.27.0+）：**容错**——旧 Dart 侧不带该参数时
                    // 默认 false（保持 VOD 行为，旧测试也不会因此崩）
                    val isLive = call.argument<Boolean>("isLive") ?: false
                    // 只听音频（v2.55.0+）：缺省 false = 旧的「视频(+音频)」行为
                    val audioOnly = call.argument<Boolean>("audioOnly") ?: false
                    // 流格式（N1）：缺省 / 非法值当 auto（旧调用行为不变）
                    val format = parseStreamFormat(call.argument<String>("format"))
                    // 按次请求头（N1）：只收 String:String、过滤空键；
                    // 下一调用不带就回到默认头（不污染共享工厂）
                    val headers = parseStreamHeaders(call.argument<Any>("headers"))
                    // 展示元信息（可空）：只影响 MediaItem 元数据，不影响取流/解码
                    val meta = DashExoPlayer.Meta(
                        title = call.argument<String>("title") ?: "",
                        artist = call.argument<String>("artist") ?: "",
                        coverUrl = call.argument<String>("coverUrl") ?: "",
                    )
                    player(id).prepare(
                        videoUrl, audioUrl, positionMs, meta, isLive, audioOnly,
                        format, headers,
                    )
                    result.success(null)
                }
                "play" -> {
                    player(idOf(call)).play()
                    result.success(null)
                }
                "pause" -> {
                    player(idOf(call)).pause()
                    result.success(null)
                }
                "seekTo" -> {
                    val positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L
                    player(idOf(call)).seekTo(positionMs)
                    result.success(null)
                }
                "setVolume" -> {
                    val volume = call.argument<Number>("volume")?.toFloat() ?: 1f
                    player(idOf(call)).setVolume(volume)
                    result.success(null)
                }
                "setPlaybackSpeed" -> {
                    val speed = call.argument<Number>("speed")?.toFloat() ?: 1f
                    player(idOf(call)).setPlaybackSpeed(speed)
                    result.success(null)
                }
                "getPosition" -> result.success(player(idOf(call)).getPosition())
                "updateNowPlaying" -> {
                    updateNowPlaying(call)
                    result.success(null)
                }
                "requestNotificationPermission" -> {
                    requestNotificationPermission()
                    result.success(null)
                }
                "dispose" -> {
                    disposePlayer(idOf(call))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("bili_dash_player", e.message ?: e.toString(), null)
        }
    }

    /**
     * 同步媒体通知内容（Dart 侧播放状态变化时调用）。
     *
     * 播放器已被释放（换页/换源竞态）时静默返回：通知只是增强，不能因此报错。
     */
    private fun updateNowPlaying(call: MethodCall) {
        val id = idOf(call)
        val player = players[id] ?: run {
            Log.d(TAG, "updateNowPlaying 忽略：播放器不存在（textureId=$id）")
            return
        }
        notifier().bind(
            id = id,
            player = player.mediaPlayer,
            title = call.argument<String>("title") ?: "",
            artist = call.argument<String>("artist") ?: "",
            coverUrl = call.argument<String>("coverUrl") ?: "",
            status = call.argument<String>("status") ?: "",
            playing = call.argument<Boolean>("playing") ?: false,
            positionMs = call.argument<Number>("positionMs")?.toLong() ?: 0L,
            durationMs = call.argument<Number>("durationMs")?.toLong() ?: 0L,
            // 直播：通知层据此不挂快退/快进按钮、会话命令里也摘掉 seek
            isLive = player.isLive,
            // 上一集/下一集是否可用（缺省 false：旧 Dart 调用、单集入口都不变）
            hasPrev = call.argument<Boolean>("hasPrev") ?: false,
            hasNext = call.argument<Boolean>("hasNext") ?: false,
        )
    }

    /** 懒建媒体通知控制器（一个插件实例只持有一套会话 + 通知）。
     *
     * ⚠️ 封面 UA 固定 [kBrowserUA]：那是**图片**请求（通知 largeIcon），
     * 与「免流兼容（实验）」开关无关，也不该跟着走 —— 实测非浏览器 UA 取
     * `i*.hdslb.com` 封面会 403（见 `lib/config.dart` 的 kBrowserUA 注释）。 */
    private fun notifier(): DashMediaNotification =
        notification ?: DashMediaNotification(
            context!!,
            kBrowserUA,
            onAction = { textureId, action, positionMs ->
                // 通知/会话上的操作 → 回推 Dart（Dart 据此对齐界面状态）
                eventSink.success(
                    mapOf(
                        "event" to "onMediaAction",
                        "textureId" to textureId,
                        "action" to action,
                        "positionMs" to positionMs,
                    )
                )
            },
        ).also { notification = it }

    /**
     * Android 13+ 的通知运行时权限。
     *
     * v2.25.0-r2 起播放通知**不再**绑媒体会话 token（见 [DashMediaNotification.bind]
     * 的说明：绑了就会被系统媒体卡片接管、四个按钮点不到），因此它不再享受
     * 「媒体会话通知豁免 POST_NOTIFICATIONS」那条规则 —— 这条请求是**必需**的，
     * 用户在系统设置里关掉本 App 通知后通知就不会显示（播放本身不受影响）。
     */
    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val act = activity ?: return
        if (act.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        try {
            act.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), kReqNotification)
        } catch (e: Exception) {
            // 权限请求失败（Activity 已在销毁等）：不影响播放，通知可能不显示
            Log.w(TAG, "请求通知权限失败：${e.message}")
        }
    }

    private fun idOf(call: MethodCall): Long =
        call.argument<Number>("textureId")!!.toLong()

    private fun player(id: Long): DashExoPlayer =
        players[id] ?: throw IllegalStateException("播放器不存在（textureId=$id）")

    /**
     * [userAgent]（v2.51.0+）：播放器取流请求（DASH/mp4/HLS）使用的 UA，由 Dart
     * 侧传入；缺省值是浏览器 UA（旧调用 / Dart 没传时的兜底）。
     */
    private fun createPlayer(
        isLive: Boolean = false,
        userAgent: String = kBrowserUA,
    ): Long {
        val registry = textureRegistry
            ?: throw IllegalStateException("插件尚未绑定 TextureRegistry")
        val entry = registry.createSurfaceTexture()
        // Dart 侧 Texture(textureId:) 必须用引擎分配的纹理 id（entry.id()），
        // 而非自增序号——否则 Texture 找不到对应纹理 → 有声音无画面（黑屏）。
        // 与 video_player_android 同源（surfaceTextureEntry.id()）。
        val id = entry.id()
        Log.i(
            TAG,
            "createPlayer: Dart textureId=$id (engine surfaceTexture) " +
                "isLive=$isLive ua=${if (userAgent == kBrowserUA) "browser" else "app"}"
        )

        players[id] = DashExoPlayer(
            context!!,
            entry,
            userAgent,
            object : DashExoPlayer.Listener {
                override fun onPrepared(
                    width: Int,
                    height: Int,
                    durationMs: Long,
                    playWhenReady: Boolean,
                ) {
                    eventSink.success(
                        mapOf(
                            "event" to "onPrepared",
                            "textureId" to id,
                            "width" to width,
                            "height" to height,
                            "durationMs" to durationMs,
                            // 真实播放意图：Dart 侧据此决定界面播放态（暂停态下
                            // seek 也会走到 onPrepared，不能无条件当成「正在播放」）
                            "playWhenReady" to playWhenReady,
                        )
                    )
                }

                override fun onCompleted() {
                    eventSink.success(mapOf("event" to "onCompleted", "textureId" to id))
                }

                override fun onError(code: Int, msg: String) {
                    eventSink.success(
                        mapOf(
                            "event" to "onError",
                            "textureId" to id,
                            "code" to code,
                            "message" to msg,
                        )
                    )
                }

                override fun onUrlExpired() {
                    eventSink.success(mapOf("event" to "onUrlExpired", "textureId" to id))
                }

                override fun onPlayWhenReadyChanged(playWhenReady: Boolean) {
                    // 通知栏按钮 / 耳机媒体键触发的播放暂停 → 回推 Dart 对齐界面状态
                    eventSink.success(
                        mapOf(
                            "event" to "onMediaAction",
                            "textureId" to id,
                            "action" to if (playWhenReady) "play" else "pause",
                            "positionMs" to 0L,
                        )
                    )
                }

                override fun onSeeked(positionMs: Long) {
                    // 通知栏快退/快进 15 秒、拖动等 → 回推新位置
                    eventSink.success(
                        mapOf(
                            "event" to "onMediaAction",
                            "textureId" to id,
                            "action" to "seek",
                            "positionMs" to positionMs,
                        )
                    )
                }
            },
            isLive,
        )
        return id
    }

    private fun disposePlayer(id: Long) {
        // 先摘通知（通知的会话正驱动这个播放器，必须比播放器先释放）
        if (notification?.boundTextureId == id) notification?.release()
        players.remove(id)?.dispose()
    }

    /**
     * 事件队列：Dart 侧 EventChannel 订阅可能晚于原生事件（如 onPrepared），
     * 先入队，onListen 建立 sink 后统一冲刷。
     */
    private class QueuingEventSink : EventChannel.StreamHandler {
        private val queue = ArrayList<Any>()
        private var sink: EventChannel.EventSink? = null

        @Synchronized
        fun success(event: Any) {
            if (sink != null) sink!!.success(event) else queue.add(event)
        }

        @Synchronized
        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            sink = events
            for (e in queue) events.success(e)
            queue.clear()
        }

        @Synchronized
        override fun onCancel(arguments: Any?) {
            sink = null
        }

        @Synchronized
        fun clear() {
            sink = null
            queue.clear()
        }
    }
}
