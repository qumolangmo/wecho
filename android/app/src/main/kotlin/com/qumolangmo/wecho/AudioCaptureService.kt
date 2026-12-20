/*
 * Copyright (C) 2026 qumolangmo
 *
 * This file is part of Wecho.
 *
 * Wecho is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * Wecho is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with Wecho.  If not, see <https://www.gnu.org/licenses/>.
 */

package com.qumolangmo.wecho

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.IBinder
import android.os.Process
import android.service.quicksettings.TileService
import android.util.Log
import androidx.annotation.RequiresPermission
import androidx.core.app.NotificationCompat
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import androidx.core.content.edit
import io.flutter.plugin.common.MethodChannel

class AudioCaptureService : Service() {

    companion object {
        const val TAG = "wecho-kotlin:AudioCaptureService"
        const val ACTION_START = "com.qumolangmo.wecho.action.START"
        const val ACTION_START_FROM_TILE = "com.qumolangmo.wecho.action.START_FROM_TILE"
        const val ACTION_STOP = "com.qumolangmo.wecho.action.STOP"
        const val EXTRA_RESULT_CODE = "resultCode"
        const val EXTRA_RESULT_DATA = "resultData"
        const val EXTRA_USE_LOOPBACK = "useLoopback"
        const val PROCESS_CHUNK_SIZE_PER_CHANNEL = 512
        const val POWER_SAVING_TIMEOUT_S = 60.0
        const val SILENT_BLOCK_CHECK_TIMEOUT_NS = 1000 * 1_000_000
        const val SILENCE_THRESHOLD = 1e-6f

        /** Upper bound on buffered loopback chunks (each ≈ 2048 frames). */
        const val LOOPBACK_QUEUE_CAPACITY = 64

        /** Shared PCM hand-off between the loopback callback and the DSP thread. */
        val loopbackQueue = java.util.concurrent.LinkedBlockingQueue<FloatArray>(LOOPBACK_QUEUE_CAPACITY)

        @Volatile
        var loopbackActive = false
            private set

        /** Invoked when the loopback stream dies mid-session (error/disconnect). */
        @Volatile
        var loopbackFailureHandler: (() -> Unit)? = null

        fun tryStartLoopback(context: Context): Boolean {
            loopbackQueue.clear()
            val client = LoopbackServiceClient.getInstance(context)
            val ok = client.start(object : LoopbackServiceClient.PcmListener {
                override fun onPcm(pcm: FloatArray) {
                    while (!loopbackQueue.offer(pcm)) {
                        loopbackQueue.poll()
                    }
                }

                override fun onError(msg: String?) {
                    Log.w(TAG, "loopback stream error: $msg")
                    loopbackActive = false
                    loopbackFailureHandler?.invoke()
                }

                override fun onDisconnected() {
                    Log.w(TAG, "loopback user service disconnected")
                    loopbackActive = false
                    loopbackFailureHandler?.invoke()
                }
            })
            loopbackActive = ok
            return ok
        }

        fun stopLoopback(context: Context) {
            loopbackActive = false
            loopbackFailureHandler = null
            loopbackQueue.clear()
            LoopbackServiceClient.getInstance(context).stop()
        }

        @Volatile
        var isCurrentlyCapturing = false
            private set

        @Volatile
        var processingLatencyMs = 0.0
            private set

        @Volatile
        var muteUntilNanos: Long = 0L
            private set

        @Volatile
        var needReloadConfig = false
            private set

        @Volatile
        var methodChannel: MethodChannel? = null

        @Volatile
        var powerSaving = true

        private var silentCount = 0
        private var nextCheckTime: Long = 0L
        private var muting = false

        fun startMutePeriod(durationMs: Long) {
            muteUntilNanos = System.nanoTime() + durationMs * 1_000_000L
        }
    }

    private var mediaProjectionManager: MediaProjectionManager? = null
    private var mediaProjection: MediaProjection? = null
    private var audioRecord: AudioRecord? = null
    private var audioTrack: AudioTrack? = null

    private var singleProcessThread: Thread? = null

    private var muteEffectFactory: MuteEffectFactory? = null
    private var isTileMode = false

    private var deviceWatchCallback: AudioDeviceCallback? = null

    @Volatile
    private var lastAppliedOutput: String = ""

    override fun onCreate() {
        super.onCreate()
        mediaProjectionManager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        AudioProcess.getInstance().init(48000, 512, 2, this)

        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        powerSaving = prefs.getBoolean("flutter.powerSaving", true)

        muteEffectFactory = MuteEffectFactory(this, packageName)
        Log.i(TAG, "MuteEffectFactory initialized")

        MuteEffectFactory.sessionLostStateListener = { sid, pkgName ->
            Log.i(TAG, "Audio session lost: sid=$sid, package=$pkgName")
        }
    }

    @RequiresPermission(Manifest.permission.RECORD_AUDIO)
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent != null && ACTION_STOP == intent.action) {
            stopAudioCapture()
            return START_NOT_STICKY
        }

        if (isCurrentlyCapturing) {
            return START_STICKY
        }

        if (intent != null && (ACTION_START == intent.action || ACTION_START_FROM_TILE == intent.action)) {
            val isFromTile = intent.getBooleanExtra("fromTile", false)
            
            if (isFromTile) {
                startForegroundWithNotification()
                startAudioCaptureFromTile(intent)
            } else {
                startForegroundWithNotification()

                val useLoopback = intent.getBooleanExtra(EXTRA_USE_LOOPBACK, false)
                if (useLoopback) {
                    startAudioCaptureInternal(null, useLoopback = true)
                } else {
                    val resultCode = intent.getIntExtra(EXTRA_RESULT_CODE, -1)
                    val resultData: Intent? = intent.getParcelableExtra(EXTRA_RESULT_DATA)

                    if (resultData != null) {
                        mediaProjection = mediaProjectionManager?.getMediaProjection(resultCode, resultData)
                        if (mediaProjection != null) {
                            startAudioCapture()
                        } else {
                            Log.e(TAG, "Failed to get MediaProjection.")
                            stopSelf()
                        }
                    } else {
                        Log.e(TAG, "No MediaProjection resultData provided")
                        stopSelf()
                    }
                }
            }

            return START_STICKY
        }
        return START_NOT_STICKY
    }

    private fun getBlacklistUids(): List<Int> {
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val json = prefs.getString("flutter.appBlacklist", "[]") ?: "[]"
        val arr = JSONArray(json)
        val uids = mutableListOf<Int>()
        for (i in 0 until arr.length()) {
            try {
                uids.add(packageManager.getApplicationInfo(arr.getString(i), 0).uid)
            } catch (_: PackageManager.NameNotFoundException) {}
        }
        return uids
    }

    private fun getBlacklistPackageNames(): Set<String> {
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        val json = prefs.getString("flutter.appBlacklist", "[]") ?: "[]"
        val arr = JSONArray(json)
        val names = mutableSetOf<String>()
        for (i in 0 until arr.length()) {
            val name = arr.optString(i, null)
            if (name != null) names.add(name)
        }
        return names
    }

    @RequiresPermission(Manifest.permission.RECORD_AUDIO)
    private fun startAudioCapture() {
        isTileMode = false

        /* init unmuteable packages */
        MuteEffectFactory.blacklistedPackages = getBlacklistPackageNames()

        val builder = AudioPlaybackCaptureConfiguration.Builder(mediaProjection!!)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            /* Exclude our own app's audio to prevent feedback loop */
            .excludeUid(Process.myUid())
        for (uid in getBlacklistUids()) { builder.excludeUid(uid) }
        val config = builder.build()

        startAudioCaptureInternal(config)
    }

    @RequiresPermission(Manifest.permission.RECORD_AUDIO)
    private fun startAudioCaptureFromTile(startIntent: Intent) {
        isTileMode = true

        if (muteEffectFactory == null) {
            Log.e(TAG, "MuteEffectFactory not initialized")
            abortStartFromTile()
            return
        }

        val resultCode = startIntent.getIntExtra(EXTRA_RESULT_CODE, 0)
        val resultData: Intent? = startIntent.getParcelableExtra(EXTRA_RESULT_DATA)

        Log.i(TAG, "Tile capture - resultCode=$resultCode, hasResultData=${resultData != null}")

        if (resultData == null) {
            Log.e(TAG, "No MediaProjection result data, cannot start capture from tile")
            abortStartFromTile()
            return
        }

        mediaProjection = mediaProjectionManager?.getMediaProjection(resultCode, resultData)
        if (mediaProjection == null) {
            Log.e(TAG, "Failed to get MediaProjection from tile")
            abortStartFromTile()
            return
        }

        Log.i(TAG, "MediaProjection obtained for tile capture")
        
        /* init unmuteable packages */
        MuteEffectFactory.blacklistedPackages = getBlacklistPackageNames()

        val builder = AudioPlaybackCaptureConfiguration.Builder(mediaProjection!!)
            .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
            .addMatchingUsage(AudioAttributes.USAGE_GAME)
            .excludeUid(Process.myUid())
        for (uid in getBlacklistUids()) { builder.excludeUid(uid) }
        val config = builder.build()

        startAudioCaptureInternal(config)
    }

    private fun abortStartFromTile() {
        isCurrentlyCapturing = false
        getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .edit().putBoolean("flutter.tileCapturing", false).apply()
        stopSelf()
    }

    @RequiresPermission(Manifest.permission.RECORD_AUDIO)
    private fun startAudioCaptureInternal(
        config: AudioPlaybackCaptureConfiguration?,
        useLoopback: Boolean = false,
    ) {

        val workRate = if (useLoopback) {
            val r = LoopbackServiceClient.getInstance(this).currentSampleRate()
                .takeIf { it > 0 } ?: 48000
            com.qumolangmo.wecho.AudioProcess.getInstance()
                .init(r, PROCESS_CHUNK_SIZE_PER_CHANNEL, 2, this)
            Log.i(TAG, "loopback workRate=$r (AudioProcess re-initialized)")
            r
        } else {
            48000
        }

        /* build an audioFormat with the working rate, 2 channels, float data */
        val audioFormat = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
            .setSampleRate(workRate)
            .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
            .build()

        /* calculate record and playback min buffer unit size */
        val recordBufferSizeInBytes = AudioRecord.getMinBufferSize(workRate, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_FLOAT)
        val playbackBufferSizeInBytes = AudioTrack.getMinBufferSize(workRate, AudioFormat.CHANNEL_OUT_STEREO, AudioFormat.ENCODING_PCM_FLOAT)

        Log.d(TAG, "AudioRecord minBufferSize: $recordBufferSizeInBytes")
        Log.d(TAG, "AudioTrack minBufferSize: $playbackBufferSizeInBytes")

        if (!useLoopback) {
            try {
                /* build audio recorder */
                audioRecord = AudioRecord.Builder()
                    .setAudioFormat(audioFormat)
                    .setBufferSizeInBytes(recordBufferSizeInBytes * 2)
                    .setAudioPlaybackCaptureConfig(config!!)
                    .build()
            } catch (e: Exception) {
                Log.e(TAG, "Failed to create AudioRecord", e)
                return
            }
        }

        /* set play stream attributes */
        val playbackAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()

        /* use the same param with recorder */
        val playbackFormat = AudioFormat.Builder()
            .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
            .setSampleRate(workRate)
            .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
            .build()

        try {
            audioTrack = AudioTrack.Builder()
                .setAudioAttributes(playbackAttributes)
                .setAudioFormat(playbackFormat)
                .setBufferSizeInBytes(playbackBufferSizeInBytes)
                .build()
        } catch (e: Exception) {
            Log.e(TAG, "Failed to create AudioTrack", e)
            audioRecord?.release()
            audioRecord = null
            return
        }

        val audioProcess = com.qumolangmo.wecho.AudioProcess.getInstance()
        audioProcess.masterEnabled = true

        /* load config from ConfigApplier */
        val currentOutput = AudioDeviceMonitor.getInstance(this).getCurrentOutput()
        lastAppliedOutput = currentOutput
        ConfigApplier.applyConfigForDevice(this, currentOutput)
        startWatchingOutputDevices()

        val samplesPerFrame = PROCESS_CHUNK_SIZE_PER_CHANNEL * 2

        var carry = FloatArray(0)
        var carryPos = 0
        fun fillFromLoopback(inBuffer: FloatArray) {
            var i = 0
            while (i < inBuffer.size) {
                if (carryPos >= carry.size) {
                    carry = loopbackQueue.take()
                    carryPos = 0
                }
                val n = minOf(carry.size - carryPos, inBuffer.size - i)
                System.arraycopy(carry, carryPos, inBuffer, i, n)
                carryPos += n
                i += n
            }
        }

        singleProcessThread = Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            try {
                val inBuffer = FloatArray(samplesPerFrame)
                val outBuffer = FloatArray(samplesPerFrame)
                var nonMute = 1e-7f

                while (!Thread.currentThread().isInterrupted) {
                    if (useLoopback) {
                        fillFromLoopback(inBuffer)
                    } else {
                        audioRecord?.read(inBuffer, 0, samplesPerFrame, AudioRecord.READ_BLOCKING)
                    }

                    if (powerSaving) {
                        val t = System.nanoTime()

                        if (t >= nextCheckTime) {
                            nextCheckTime = t + SILENT_BLOCK_CHECK_TIMEOUT_NS
                            
                            if (isSilent(inBuffer)) {
                                silentCount++

                                if (silentCount > 60 && !muting) {
                                    muting = true
                                    audioTrack?.stop()
                                    audioTrack?.flush()
                                }
                            } else {
                                silentCount = 0
                                if (muting) {
                                    muting = false
                                    audioTrack?.play()
                                }
                            }
                        }

                        if (muting) {
                            continue
                        }
                    } else if (muting) {
                        muting = false
                        audioTrack?.play()
                    }

                    for (i in 0 until inBuffer.size step 2) {
                        inBuffer[i] += nonMute
                        inBuffer[i+1] += nonMute
                        nonMute = -nonMute
                    }

                    val t0 = System.nanoTime()
                    audioProcess.process(inBuffer, outBuffer, samplesPerFrame)
                    processingLatencyMs = (System.nanoTime() - t0) / 1_000_000.0

                    val currentTime = System.nanoTime()
                    if (currentTime < muteUntilNanos) {
                        for (i in outBuffer.indices) {
                            outBuffer[i] = 0.0f
                        }
                    }

                    audioTrack?.write(outBuffer, 0, samplesPerFrame, AudioTrack.WRITE_BLOCKING)
                }
            } catch (e: Exception) {
                Log.d(TAG, e.toString())
            }
        }, "singleProcessThread")

        if (!useLoopback) {
            audioRecord?.startRecording()
        }
        audioTrack?.play()

        if (useLoopback) {
            loopbackFailureHandler = {
                Log.w(TAG, "loopback lost; stopping capture")
                stopAudioCapture()
            }
        }

        singleProcessThread?.start()

        if (useLoopback) {
            LoopbackServiceClient.getInstance(this).attachDeathWatcher()
        }

        if (muteEffectFactory != null && !useLoopback) {
            muteEffectFactory?.registerPlaybackCallback()
            muteEffectFactory?.dumpAudioSessions { sessions -> muteEffectFactory?.muteOtherSessions(sessions) }
        }

        isCurrentlyCapturing = true
        getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            .edit().putBoolean("flutter.tileCapturing", true).apply()

        refreshTileUi()
    }

    private fun refreshTileUi() {
        try {
            TileService.requestListeningState(
                this,
                ComponentName(this, WechoTileService::class.java)
            )
        } catch (e: Exception) {
            Log.d(TAG, "requestListeningState failed: $e")
        }
    }

    private fun startWatchingOutputDevices() {
        val monitor = AudioDeviceMonitor.getInstance(this)

        deviceWatchCallback = monitor.startWatching { output ->
            if (!isCurrentlyCapturing) {
                lastAppliedOutput = output
                return@startWatching
            }
            if (output == lastAppliedOutput) return@startWatching

            if (!ConfigApplier.isAutoOutputSwitchEnabled(this)) {
                Log.d(TAG, "Auto output switch disabled, ignore device change -> $output")
                lastAppliedOutput = output
                return@startWatching
            }

            Log.i(TAG, "Output device changed during capture: $lastAppliedOutput -> $output")
            lastAppliedOutput = output

            ConfigApplier.applyConfigForDevice(this, output)
            updateNotification(output)

            methodChannel?.invokeMethod("onOutputModeChanged", mapOf(
                "output" to output
            ))
        }

        Log.i(TAG, "Output device watcher registered (current output: $lastAppliedOutput)")
    }

    private fun stopWatchingOutputDevices() {
        deviceWatchCallback?.let { callback ->
            AudioDeviceMonitor.getInstance(this).stopWatching(callback)
        }
        deviceWatchCallback = null
    }

    private fun stopAudioCapture() {
        isCurrentlyCapturing = false
        loopbackFailureHandler = null

        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        prefs.edit { putBoolean("flutter.tileCapturing", false) }

        stopWatchingOutputDevices()

        muteEffectFactory?.unregisterPlaybackCallback()
        muteEffectFactory?.releaseAll()
        muteEffectFactory = null

        singleProcessThread?.interrupt()
        singleProcessThread = null

        audioRecord?.stop()
        audioRecord?.release()
        audioRecord = null

        audioTrack?.stop()
        audioTrack?.release()
        audioTrack = null

        if (loopbackActive) {
            stopLoopback(this)
        }

        mediaProjection?.stop()
        mediaProjection = null

        stopForeground(true)
        stopSelf()

        refreshTileUi()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (!isTileMode) {
            stopAudioCapture()
        }
        Log.d(TAG, "onTaskRemoved (tileMode=$isTileMode)")
        super.onTaskRemoved(rootIntent)
    }

    private fun buildNotification(deviceName: String): Notification {
        val channelId = "audio_capture_channel"
        return NotificationCompat.Builder(this, channelId)
            .setContentTitle("WEcho")
            .setContentText("Output - $deviceName")
            .setSmallIcon(R.drawable.ic_wecho_tile)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .setAutoCancel(false)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }

    private fun startForegroundWithNotification() {
        val channelId = "audio_capture_channel"
        val channel = NotificationChannel(
            channelId,
            "Audio Capture",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "Audio capture service notification"
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.createNotificationChannel(channel)

        val currentDevice = AudioDeviceMonitor.getInstance(this).getCurrentOutput()

        val fgsType = if (loopbackActive) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        } else {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        }
        startForeground(1, buildNotification(currentDevice), fgsType)
    }

    /* Updates the foreground notification text with the new device name. */
    private fun updateNotification(deviceName: String) {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.notify(1, buildNotification(deviceName))
    }

    override fun onBind(intent: Intent?): IBinder? {
        return null
    }

    private fun isSilent(buffer: FloatArray): Boolean {
        var peak = 0.0f
        for (v in buffer) {
            val a = if (v < 0) -v else v
            if (a > peak) peak = a
        }
        return peak <= SILENCE_THRESHOLD
    }

    fun getAllAudioSessionIds(): Set<Int> {
        val ids = mutableSetOf<Int>()
        audioRecord?.audioSessionId?.let { if (it != 0) ids.add(it) }
        audioTrack?.audioSessionId?.let { if (it != 0) ids.add(it) }
        return ids
    }

}