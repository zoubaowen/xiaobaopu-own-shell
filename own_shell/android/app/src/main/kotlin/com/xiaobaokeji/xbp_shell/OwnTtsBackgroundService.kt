package com.xiaobaokeji.xbp_shell

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder

/**
 * 自研独立壳听书前台服务：保持进程存活并在通知/锁屏提供上一段/播放暂停/下一段/停止。
 *
 * 控制指令只通过 [actionSink] 回传给 Flutter 的 OwnTtsPage（由 flutter_tts 朗读），
 * 不引用原 GPL 主壳的任何服务或通道。
 */
class OwnTtsBackgroundService : Service() {
    companion object {
        const val CHANNEL_ID = "xbp_shell_tts"
        const val NOTIFICATION_ID = 7181
        const val ACTION_UPDATE = "com.xiaobaokeji.xbp_shell.action.TTS_UPDATE"
        const val ACTION_PREV = "com.xiaobaokeji.xbp_shell.action.TTS_PREV"
        const val ACTION_TOGGLE = "com.xiaobaokeji.xbp_shell.action.TTS_TOGGLE"
        const val ACTION_NEXT = "com.xiaobaokeji.xbp_shell.action.TTS_NEXT"
        const val ACTION_STOP = "com.xiaobaokeji.xbp_shell.action.TTS_STOP"

        @Volatile
        var actionSink: ((String) -> Unit)? = null
    }

    private var title: String = ""
    private var episode: String = ""
    private var playing: Boolean = false
    private var hasPrev: Boolean = false
    private var hasNext: Boolean = false
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "小宝噗听书",
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
        session = MediaSession(this, "xbp_shell_tts").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() { actionSink?.invoke("play") }
                override fun onPause() { actionSink?.invoke("pause") }
                override fun onStop() { actionSink?.invoke("stop") }
                override fun onSkipToNext() { actionSink?.invoke("next") }
                override fun onSkipToPrevious() { actionSink?.invoke("prev") }
            })
            isActive = true
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                actionSink?.invoke("stop")
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_PREV -> {
                actionSink?.invoke("prev")
                return START_STICKY
            }
            ACTION_NEXT -> {
                actionSink?.invoke("next")
                return START_STICKY
            }
            ACTION_TOGGLE -> {
                actionSink?.invoke(if (playing) "pause" else "play")
                return START_STICKY
            }
            else -> {
                title = intent?.getStringExtra("title") ?: title
                episode = intent?.getStringExtra("episode") ?: episode
                playing = intent?.getBooleanExtra("playing", playing) ?: playing
                hasPrev = intent?.getBooleanExtra("hasPrev", hasPrev) ?: hasPrev
                hasNext = intent?.getBooleanExtra("hasNext", hasNext) ?: hasNext
                updateSession()
                startForeground(NOTIFICATION_ID, buildNotification())
                return START_STICKY
            }
        }
    }

    private fun updateSession() {
        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title.ifBlank { "小宝噗听书" })
            .putString(MediaMetadata.METADATA_KEY_ARTIST, episode)
            .build()
        session?.setMetadata(metadata)
        val state = if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        session?.setPlaybackState(
            PlaybackState.Builder()
                .setState(state, PlaybackState.PLAYBACK_POSITION_UNKNOWN, if (playing) 1f else 0f)
                .setActions(
                    PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                        PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_STOP or
                        PlaybackState.ACTION_SKIP_TO_NEXT or PlaybackState.ACTION_SKIP_TO_PREVIOUS
                )
                .build()
        )
    }

    private fun servicePendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, OwnTtsBackgroundService::class.java).setAction(action)
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun buildNotification(): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val prev = Notification.Action.Builder(
            Icon.createWithResource(this, android.R.drawable.ic_media_previous),
            "上一段",
            servicePendingIntent(ACTION_PREV, 1),
        ).build()
        val toggle = Notification.Action.Builder(
            Icon.createWithResource(
                this,
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
            ),
            if (playing) "暂停" else "播放",
            servicePendingIntent(ACTION_TOGGLE, 2),
        ).build()
        val next = Notification.Action.Builder(
            Icon.createWithResource(this, android.R.drawable.ic_media_next),
            "下一段",
            servicePendingIntent(ACTION_NEXT, 3),
        ).build()
        val stop = Notification.Action.Builder(
            Icon.createWithResource(this, android.R.drawable.ic_menu_close_clear_cancel),
            "停止",
            servicePendingIntent(ACTION_STOP, 4),
        ).build()
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(title.ifBlank { "小宝噗听书" })
            .setContentText(episode)
            .setContentIntent(contentIntent)
            .setOngoing(playing)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(prev)
            .addAction(toggle)
            .addAction(next)
            .addAction(stop)
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session?.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )
            .build()
    }

    override fun onDestroy() {
        session?.isActive = false
        session?.release()
        session = null
        super.onDestroy()
    }
}
