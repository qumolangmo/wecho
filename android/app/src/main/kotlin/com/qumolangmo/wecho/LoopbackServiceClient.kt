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

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import rikka.shizuku.Shizuku
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * App-side client for the privileged [LoopbackUserService] (Shizuku user
 * service). Binds on demand and exposes the AIDL surface to callers.
 */
class LoopbackServiceClient private constructor(private val context: Context) {

    companion object {
        const val TAG = "wecho-kotlin:LoopbackClient"

        /** Bump when the AIDL surface changes so Shizuku restarts the process. */
        const val SERVICE_VERSION = 1

        const val KEEPALIVE_INTERVAL_MS = 100L

        const val PROCESS_SUFFIX = "loopback"

        /** DSP pipeline rate: loopback PCM is resampled to this if needed. */
        const val TARGET_SAMPLE_RATE = 48_000

        @Volatile
        private var instance: LoopbackServiceClient? = null

        fun getInstance(context: Context): LoopbackServiceClient =
            instance ?: synchronized(this) {
                instance ?: LoopbackServiceClient(context.applicationContext).also { instance = it }
            }
    }

    /** Consumer of the streamed loopback PCM (stereo, interleaved floats). */
    interface PcmListener {
        /** Stereo-interleaved float PCM at the record's actual rate. */
        fun onPcm(pcm: FloatArray)

        /** Capture-side error; the stream is dead after this. */
        fun onError(msg: String?)

        /** User service disconnected (Shizuku death etc.). */
        fun onDisconnected()
    }

    @Volatile
    private var service: ILoopbackService? = null
    private var connection: ServiceConnection? = null
    private var pcmListener: PcmListener? = null
    private val lock = Any()

    /** True when Shizuku is alive and the permission is granted. */
    fun isAvailable(): Boolean =
        Shizuku.pingBinder() && runCatching {
            Shizuku.checkSelfPermission() == android.content.pm.PackageManager.PERMISSION_GRANTED
        }.getOrDefault(false)

    /**
     * Bind the user service and wait for it to connect. Returns the bound
     * proxy or null on failure (reason is logged).
     */
    fun bind(): ILoopbackService? {
        synchronized(lock) {
            service?.let { return it }
            if (!isAvailable()) {
                Log.w(TAG, "bind: Shizuku not ready")
                return null
            }

            runCatching {
                ShizukuHelpMe.exec(arrayOf("pkill", "-f", "${context.packageName}:$PROCESS_SUFFIX"))
            }
            val latch = CountDownLatch(1)
            var connected: ILoopbackService? = null
            val conn = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                    connected = ILoopbackService.Stub.asInterface(binder)
                    latch.countDown()
                }

                override fun onServiceDisconnected(name: ComponentName) {
                    Log.w(TAG, "user service disconnected")
                    service = null
                    pcmListener?.onDisconnected()
                }
            }
            val args = buildArgs()
            return try {
                Shizuku.bindUserService(args, conn)
                connection = conn
                if (latch.await(10, TimeUnit.SECONDS)) {
                    connected.also { svc ->
                        Log.i(TAG, "bound: uid=${svc?.serviceUid}")
                        service = svc
                    }
                } else {
                    Log.e(TAG, "bind timed out")
                    unbind()
                    null
                }
            } catch (e: Exception) {
                Log.e(TAG, "bind failed: ${e.javaClass.simpleName}: ${e.message}")
                unbind()
                null
            }
        }
    }

    /**
     * Start streaming capture; PCM (48k stereo floats) is delivered to
     * [listener] from the privileged side via oneway binder callbacks.
     */
    fun start(listener: PcmListener): Boolean {
        val svc = bind() ?: return false
        synchronized(lock) {
            pcmListener = listener
            val stub = object : ILoopbackCallback.Stub() {
                override fun onPcm(data: ByteArray?, frames: Int) {
                    if (data == null || frames <= 0) return
                    val l = pcmListener ?: return
                    l.onPcm(convertPcm16ToFloat(data, frames))
                }

                override fun onError(msg: String?) {
                    Log.e(TAG, "loopback error: $msg")
                    pcmListener?.onError(msg)
                }
            }
            return try {
                val ok = svc.start(TARGET_SAMPLE_RATE, android.os.Process.myUid(), stub)
                Log.i(TAG, "start -> $ok")
                ok
            } catch (e: Exception) {
                Log.e(TAG, "start failed: ${e.javaClass.simpleName}: ${e.message}")
                false
            }
        }
    }

    /** Stop streaming capture (leaves the user service bound). */
    fun stop() {
        synchronized(lock) {
            stopKeepalive()
            try {
                service?.stop()
            } catch (e: Exception) {
                Log.w(TAG, "stop failed: ${e.javaClass.simpleName}: ${e.message}")
            }
            pcmListener = null
        }
    }

    /** Probe the loopback chain; blocks until the privileged side answers. */
    fun probe(sampleRate: Int = TARGET_SAMPLE_RATE): String? {
        val svc = bind() ?: return null
        return try {
            svc.probe(sampleRate, android.os.Process.myUid())
        } catch (e: Exception) {
            Log.e(TAG, "probe failed: ${e.javaClass.simpleName}: ${e.message}")
            null
        }
    }

    /** Actual record rate reported by the service (fallback chain applied). */
    fun currentSampleRate(): Int = synchronized(lock) {
        try {
            service?.sampleRate ?: 0
        } catch (_: Exception) {
            0
        }
    }

    /**
     * Start the heartbeat watchdog: when this app process dies (and the
     * keepalive pings stop), the privileged service tears down the loopback
     * chain so the redirected routing falls back to the speaker.
     */
    fun attachDeathWatcher() {
        Log.i(TAG, "attachDeathWatcher called")
        val svc = bind() ?: run {
            Log.w(TAG, "attachDeathWatcher: no service")
            return
        }
        runCatching { svc.attachClient() }
            .onFailure { Log.e(TAG, "attachClient failed: ${it.javaClass.simpleName}: ${it.message}") }
        startKeepalive(svc)
    }

    /** Explicit heartbeat sender: isBinderAlive() is unreliable on some ROMs,
     *  so the service watches for missing keepalive pings instead. */
    private val keepaliveHandler = android.os.Handler(android.os.Looper.getMainLooper())
    private var keepaliveRunnable: Runnable? = null

    private fun startKeepalive(svc: ILoopbackService) {
        keepaliveRunnable?.let { keepaliveHandler.removeCallbacks(it) }
        val run = object : Runnable {
            override fun run() {
                try {
                    svc.keepalive()
                } catch (_: Exception) {
                    return // service gone; watchdog handles teardown anyway
                }
                keepaliveHandler.postDelayed(this, KEEPALIVE_INTERVAL_MS)
            }
        }
        keepaliveRunnable = run
        keepaliveHandler.post(run)
    }

    private fun stopKeepalive() {
        keepaliveRunnable?.let { keepaliveHandler.removeCallbacks(it) }
        keepaliveRunnable = null
    }

    fun unbind() {
        synchronized(lock) {
            stopKeepalive()
            connection?.let { conn ->
                runCatching { Shizuku.unbindUserService(buildArgs(), conn, true) }
            }
            connection = null
            service = null
            pcmListener = null
        }
    }

    private fun buildArgs(): Shizuku.UserServiceArgs =
        Shizuku.UserServiceArgs(
            ComponentName(context.packageName, LoopbackUserService::class.java.name),
        )
            .daemon(false)
            .processNameSuffix(PROCESS_SUFFIX)
            .version(SERVICE_VERSION)
            .debuggable(false)

    /** PCM16 little-endian interleaved bytes -> interleaved float samples. */
    private fun convertPcm16ToFloat(data: ByteArray, frames: Int): FloatArray {
        val samples = frames * 2
        val out = FloatArray(samples)
        var bi = 0
        for (i in 0 until samples) {
            val lo = data[bi].toInt() and 0xFF
            val hi = data[bi + 1].toInt()
            val v = ((hi shl 8) or lo).toShort().toInt()
            out[i] = v / 32768.0f
            bi += 2
        }
        return out
    }
}
