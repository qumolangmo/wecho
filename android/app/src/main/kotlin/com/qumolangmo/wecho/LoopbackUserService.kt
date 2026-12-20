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

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.os.Binder
import android.os.Process
import android.os.SystemClock
import android.util.Log
import kotlin.math.sqrt
import kotlin.system.exitProcess

/**
 * Privileged loopback capture service, run as a Shizuku user service so the
 * process runs as shell (uid=2000) with CAPTURE_AUDIO_OUTPUT.
 *
 * Chain: Binder.clearCallingIdentity + VMRuntime.setHiddenApiExemptions(["L"])
 *   -> AudioMixingRule (target role first, then usage rules)
 *   -> AudioMix(ROUTE_FLAG_LOOP_BACK)
 *   -> AudioPolicy -> AudioManager.registerAudioPolicy
 *   -> AudioPolicy.createAudioRecordSink(mix) / manual AudioRecord(REMOTE_SUBMIX)
 *   -> read loop.
 *
 * LOOP_BACK is a *copy* semantic: the original audio keeps playing; our copy
 * feeds the DSP. Steps are logged with the wecho-kotlin tag so the existing
 * log channel shows the trail from Flutter.
 */
class LoopbackUserService(
    private val ctx: Context,
) : ILoopbackService.Stub() {

    @Volatile
    private var running = false

    @Volatile
    private var record: AudioRecord? = null

    @Volatile
    private var registeredPolicy: Any? = null

    @Volatile
    private var currentSampleRate = 0

    @Volatile
    private var streamCallback: ILoopbackCallback? = null

    private var readThread: Thread? = null

    private var watchdogThread: Thread? = null

    /** Last received keepalive timestamp (elapsedRealtime ms). */
    @Volatile
    private var lastKeepaliveAt = 0L

    private var audioManager: AudioManager? = null

    override fun getServiceUid(): Int = Process.myUid()

    override fun getSampleRate(): Int = currentSampleRate

    override fun probe(sampleRate: Int, excludeUid: Int): String {
        if (running) return "busy: already running uid=${Process.myUid()}"
        val report = StringBuilder()
        val callingToken = Binder.clearCallingIdentity()
        try {
            for (rate in fallbackRates(sampleRate)) {
                report.append("try sr=$rate: ")
                val rec = buildChain(rate, excludeUid)
                if (rec == null) {
                    report.append("chain failed (see log)\n")
                    continue
                }
                rec.startRecording()
                if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    runCatching { rec.release() }
                    teardown(exit = false)
                    report.append("startRecording failed\n")
                    continue
                }
                val rms = readRmsWindow(rec, PROBE_READ_MS)
                log("probe rms=$rms")
                runCatching { rec.stop(); rec.release() }
                teardown(exit = false)
                report.append(if (rms > MIN_RMS) "ok sr=$rate rms=$rms" else "silent sr=$rate rms=$rms")
                    .append('\n')
                if (rms > MIN_RMS) return report.toString()
            }
            return report.toString()
        } catch (t: Throwable) {
            teardown(exit = false)
            Log.w(TAG, "probe failed", t)
            return report.append("fail ${t.javaClass.simpleName}: ${t.message}").toString()
        } finally {
            Binder.restoreCallingIdentity(callingToken)
        }
    }

    override fun start(sampleRate: Int, excludeUid: Int, cb: ILoopbackCallback?): Boolean {
        synchronized(this) {
            if (cb == null) return false
            if (running) {
                log("start: already running")
                return false
            }
            val callingToken = Binder.clearCallingIdentity()
            try {
                streamCallback = cb
                var rec: AudioRecord? = null
                var usedRate = 0
                for (rate in fallbackRates(sampleRate)) {
                    rec = buildChain(rate, excludeUid)
                    if (rec != null) {
                        usedRate = rate
                        break
                    }
                }
                if (rec == null) {
                    streamCallback = null
                    return false
                }
                rec.startRecording()
                if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    runCatching { rec.release() }
                    teardown()
                    streamCallback = null
                    return false
                }
                record = rec
                currentSampleRate = usedRate
                running = true
                startReadThread(rec, cb)
                log("started sr=$usedRate uid=${Process.myUid()}")
                return true
            } catch (t: Throwable) {
                teardown()
                Log.w(TAG, "start failed", t)
                return false
            } finally {
                Binder.restoreCallingIdentity(callingToken)
            }
        }
    }

    override fun stop() {
        synchronized(this) {
            teardown()
        }
    }

    override fun attachClient() {
        Log.i(TAG, "attachClient called")
        /* Explicit heartbeat: isBinderAlive() proved unreliable on this ROM
         * (stays true after the client process dies), so the client must
         * send keepalive() pings instead. Missing pings tear the chain down
         * so audioserver fully reaps the submix ports and the redirected
         * routing falls back to the speaker. */
        synchronized(this) {
            lastKeepaliveAt = SystemClock.elapsedRealtime()
            watchdogThread?.interrupt()
            watchdogThread = Thread({
                try {
                    while (running) {
                        val idle = SystemClock.elapsedRealtime() - lastKeepaliveAt
                        if (idle > WATCHDOG_TIMEOUT_MS) {
                            log("heartbeat lost (${idle}ms) → stop")
                            synchronized(this@LoopbackUserService) { teardown() }
                            return@Thread
                        }
                        Thread.sleep(WATCHDOG_POLL_MS)
                    }
                } catch (_: InterruptedException) {
                }
            }, "loopback-watchdog").apply { isDaemon = true; start() }
        }
    }

    override fun keepalive() {
        lastKeepaliveAt = SystemClock.elapsedRealtime()
    }

    // ── chain establishment ────────────────────────────────────────────────

    /**
     * Builds the whole loopback chain at [sampleRate] and returns a ready
     * (initialized but not started) sink record, or null.
     */
    private fun buildChain(sampleRate: Int, excludeUid: Int): AudioRecord? {
        try {
            // 1. Hidden API full exemption (audiopolicy internals are greylisted)
            val exempted = runCatching { setHiddenApiExemptions() }.getOrDefault(false)
            log("hiddenApiExemptions=$exempted")

            // 2. Shell process identity: patch the process attribution to
            //    (uid=2000, pkg=com.android.shell) so AppOps uid-package checks
            //    pass when the sink AudioRecord is built.
            val shellCtx = installShellProcessIdentity()
            log("shellIdentityCtx=${shellCtx?.packageName ?: "null"}")

            // 3. Load the hidden audiopolicy classes
            val ruleCls = Class.forName("android.media.audiopolicy.AudioMixingRule")
            val ruleBuilderCls = Class.forName("android.media.audiopolicy.AudioMixingRule\$Builder")
            val mixCls = Class.forName("android.media.audiopolicy.AudioMix")
            val mixBuilderCls = Class.forName("android.media.audiopolicy.AudioMix\$Builder")
            val policyCls = Class.forName("android.media.audiopolicy.AudioPolicy")
            val policyBuilderCls = Class.forName("android.media.audiopolicy.AudioPolicy\$Builder")

            val routeLoopBack = mixCls.getField("ROUTE_FLAG_LOOP_BACK").getInt(null)
            val ruleUsage = ruleCls.getField("RULE_MATCH_ATTRIBUTE_USAGE").getInt(null)
            val ruleUid = runCatching { ruleCls.getField("RULE_MATCH_UID").getInt(null) }.getOrDefault(-1)

            // 4. Mixing rule: target role BEFORE any addMixRule (decisive order);
            //    match USAGE_UNKNOWN + MEDIA + GAME, exclude the caller uid.
            val ruleBuilder = ruleBuilderCls.getDeclaredConstructor().newInstance()
            val mixRole = runCatching { ruleCls.getField("MIX_ROLE_PLAYERS").getInt(null) }.getOrDefault(0)
            findMethod(ruleBuilderCls, "setTargetMixRole", Int::class.javaPrimitiveType!!)
                ?.invoke(ruleBuilder, mixRole)
            val addMixRule = findMethod(ruleBuilderCls, "addMixRule", Int::class.javaPrimitiveType!!, Any::class.java)
                ?: return failChain("no addMixRule")
            for (usage in intArrayOf(
                AudioAttributes.USAGE_UNKNOWN,
                AudioAttributes.USAGE_MEDIA,
                AudioAttributes.USAGE_GAME,
            )) {
                addMixRule.invoke(
                    ruleBuilder,
                    ruleUsage,
                    AudioAttributes.Builder().setUsage(usage).build(),
                )
            }
            val excludeMixRule = findMethod(ruleBuilderCls, "excludeMixRule", Int::class.javaPrimitiveType!!, Any::class.java)
            if (ruleUid >= 0 && excludeUid > 0 && excludeMixRule != null) {
                excludeMixRule.invoke(ruleBuilder, ruleUid, excludeUid)
                log("excludeMixRule uid=$excludeUid applied (ruleUid=$ruleUid)")
            } else {
                // Without the exclusion our own playback output (USAGE_MEDIA)
                // matches the mix and forms a feedback loop / routing theft.
                log("WARN excludeMixRule NOT applied: ruleUid=$ruleUid excludeMixRule=${excludeMixRule != null}")
            }
            val rule = ruleBuilderCls.getMethod("build").invoke(ruleBuilder)

            // 5. AudioMix(ROUTE_FLAG_LOOP_BACK). The mix format must be
            //    compatible with the playback source; only 48k/44.1k are tried.
            val mixFormat = AudioFormat.Builder()
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .build()
            val mixBuilder = mixBuilderCls.getDeclaredConstructor(ruleCls).newInstance(rule)
            findMethod(mixBuilderCls, "setRouteFlags", Int::class.javaPrimitiveType!!)
                ?.invoke(mixBuilder, routeLoopBack)
                ?: return failChain("no setRouteFlags")
            findMethod(mixBuilderCls, "setFormat", AudioFormat::class.java)?.invoke(mixBuilder, mixFormat)
            val mix = runCatching { mixBuilderCls.getMethod("build").invoke(mixBuilder) }.getOrElse { e ->
                val c = (e as? java.lang.reflect.InvocationTargetException)?.cause ?: e
                return failChain("AudioMix build failed: ${c.javaClass.simpleName}: ${c.message}")
            }

            // 6. AudioPolicy.Builder requires a Context; use the shell one so the
            //    registration attribution matches the process uid.
            val am = ctx.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
                ?: return failChain("no AudioManager")
            audioManager = am
            val pb = runCatching {
                policyBuilderCls.getDeclaredConstructor(Context::class.java)
                    .newInstance(shellCtx ?: ctx)
            }.getOrElse {
                policyBuilderCls.getDeclaredConstructor().newInstance()
            }
            findMethod(policyBuilderCls, "addMix", mixCls)?.invoke(pb, mix)
                ?: return failChain("no addMix on policy builder")
            val policy = policyBuilderCls.getMethod("build").invoke(pb)

            // 7. Register: prefer registerAudioPolicyStatic, fall back to the
            //    instance method. Registration must precede record creation:
            //    a pre-registration record (no addr tag) binds the system
            //    default submix (@:0) instead of our mix port, which both
            //    misses the mix data and can form a feedback loop with our
            //    own playback track.
            var regMethod = findMethod(am.javaClass, "registerAudioPolicyStatic", policyCls)
                ?: findMethod(am.javaClass, "registerAudioPolicy", policyCls)
                ?: return failChain("no registerAudioPolicy")
            val isStatic = java.lang.reflect.Modifier.isStatic(regMethod.modifiers)
            val ret = runCatching {
                if (isStatic) regMethod.invoke(null, policy) else regMethod.invoke(am, policy)
            }.getOrElse { e ->
                val c = (e as? java.lang.reflect.InvocationTargetException)?.cause ?: e
                return failChain("register threw: ${c.javaClass.simpleName}: ${c.message}")
            }
            val accepted = when (ret) {
                is Int -> ret == 0
                is Boolean -> ret
                is String -> ret.isNotEmpty()
                else -> ret != null
            }
            log("register($sampleRate, ${if (isStatic) "static" else "instance"}) -> $ret accepted=$accepted")
            if (!accepted) return failChain("register rejected: $ret")
            registeredPolicy = policy

            val registration = runCatching {
                mixCls.getMethod("getRegistration").invoke(mix) as? String
            }.getOrNull()
            log("registration=${registration ?: "null"}")

            // 8. Wait for the Remote Submix Out port to appear in the policy dump
            //    (APM builds it asynchronously; up to 1.5s) plus a settle margin.
            if (registration != null) {
                waitForSubmixPort(registration)
            }

            // 9. Sink record: manual AudioRecord(REMOTE_SUBMIX, addr=<registration>)
            //    binds exactly our mix port; the canonical sink is the fallback.
            val recFormat = AudioFormat.Builder()
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .build()
            val rec = createSinkRecord(policyCls, policy, mixCls, mix, recFormat, registration, shellCtx)
                ?: return failChain("sink record failed after retries")
            rec.startRecording()
            if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                runCatching { rec.release() }
                return failChain("startRecording failed state=${rec.recordingState}")
            }
            log("chain ready sr=$sampleRate")
            return rec
        } catch (t: Throwable) {
            val c = (t as? java.lang.reflect.InvocationTargetException)?.cause ?: t
            return failChain("${c.javaClass.simpleName}: ${c.message}")
        }
    }

    /** Tear down whatever the last chain attempt left behind (no process
     *  exit: the caller may still try further fallback rates). */
    private fun failChain(msg: String): AudioRecord? {
        log("chain failed: $msg")
        teardown(exit = false)
        return null
    }

    // ── streaming read loop ────────────────────────────────────────────────

    private fun startReadThread(rec: AudioRecord, cb: ILoopbackCallback) {
        readThread = Thread({
            runCatching {
                Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO)
            }
            val buf = ShortArray(STREAM_CHUNK_FRAMES * 2)
            val pcm = ByteArray(STREAM_CHUNK_FRAMES * 2 * 2)
            while (running) {
                val n = runCatching { rec.read(buf, 0, buf.size) }.getOrDefault(-1)
                if (n < 0) {
                    runCatching { cb.onError("read returned $n (record dead)") }
                    break
                }
                if (n == 0) continue
                // PCM16 little-endian, interleaved stereo.
                for (i in 0 until n) {
                    val v = buf[i].toInt()
                    pcm[i shl 1] = (v and 0xFF).toByte()
                    pcm[(i shl 1) + 1] = ((v shr 8) and 0xFF).toByte()
                }
                runCatching { cb.onPcm(pcm.copyOf(n * 2), n / 2) }
            }
        }, "loopback-read").apply {
            isDaemon = true
            start()
        }
    }

    // ── teardown ───────────────────────────────────────────────────────────

    /** Stop everything; safe to call from any state. With [exit] (stop and
     *  client-death paths) the service process also terminates so audioserver
     *  fully reaps the submix ports — see the comment inside. */
    private fun teardown(exit: Boolean = true) {
        running = false
        readThread?.let { t ->
            runCatching { t.join(300) }
        }
        readThread = null
        runCatching { record?.stop(); record?.release() }
        record = null
        currentSampleRate = 0
        streamCallback = null
        unregisterPolicyQuietly()
        if (!exit) return

        log("teardown done; exiting service process")
        runCatching { Process.killProcess(Process.myPid()) }
        exitProcess(0)
    }

    private fun unregisterPolicyQuietly() {
        val policy = registeredPolicy ?: return
        registeredPolicy = null
        runCatching {
            val am = audioManager ?: return@runCatching
            findMethod(am.javaClass, "unregisterAudioPolicy", policy.javaClass)?.invoke(am, policy)
            log("policy unregistered")
        }.onFailure { log("unregister failed: ${it.javaClass.simpleName}") }
    }

    // ── helpers ────────────────────────────────────────────────────────────

    private fun fallbackRates(preferred: Int): List<Int> =
        linkedSetOf(preferred, 48_000, 44_100).filter { it in 8_000..192_000 }

    private fun createSinkRecord(
        policyCls: Class<*>,
        policy: Any,
        mixCls: Class<*>,
        mix: Any,
        recFormat: AudioFormat,
        registration: String?,
        shellCtx: Context?,
    ): AudioRecord? {
        val recBuf = maxOf(
            AudioRecord.getMinBufferSize(
                recFormat.sampleRate, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT,
            ),
            4096,
        )
        // Manual record FIRST (data plane known-good on this ROM family);
        // canonical sink is the last-resort fallback.
        val manual = createManualRecord(recFormat, registration, shellCtx, attempts = 16)
        if (manual != null) return manual
        // Canonical fallback: AudioPolicy.createAudioRecordSink(mix)
        val sinkMethod = findMethod(policyCls, "createAudioRecordSink", mixCls)
        if (sinkMethod != null) {
            for (i in 1..8) {
                val r = runCatching { sinkMethod.invoke(policy, mix) as? AudioRecord }.getOrNull()
                if (r != null && r.state == AudioRecord.STATE_INITIALIZED) {
                    log("createAudioRecordSink ok on attempt $i")
                    return r
                }
                runCatching { r?.release() }
                log("sink attempt $i state=${r?.state ?: -1}")
                runCatching { Thread.sleep(150) }
            }
        }
        return null
    }

    /**
     * Creates a manual AudioRecord bound to the REMOTE_SUBMIX preset, with an
     * optional mix address tag. First half of the attempts use the patched
     * shell context; the second half retries with a fake-package context
     * ("anroid") for ROMs where the AppOps strict uid-package check still
     * rejects the shell identity.
     */
    private fun createManualRecord(
        recFormat: AudioFormat,
        registration: String?,
        shellCtx: Context?,
        attempts: Int,
    ): AudioRecord? {
        val recBuf = maxOf(
            AudioRecord.getMinBufferSize(
                recFormat.sampleRate, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT,
            ),
            4096,
        )
        val fakePkgCtx = object : android.content.ContextWrapper(ctx) {
            override fun getPackageName(): String = FAKE_ATTR_PKG
            override fun getOpPackageName(): String = FAKE_ATTR_PKG
            override fun getApplicationContext(): Context = this
        }
        for (attempt in 1..attempts) {
            val ctxForRecord = if (attempt <= attempts / 2) (shellCtx ?: ctx) else fakePkgCtx
            val r = runCatching {
                val aaB = Class.forName("android.media.AudioAttributes\$Builder")
                    .getDeclaredConstructor().newInstance()
                findMethod(aaB.javaClass, "setInternalCapturePreset", Int::class.javaPrimitiveType!!)
                    ?.invoke(aaB, PRESET_REMOTE_SUBMIX)
                if (!registration.isNullOrEmpty()) {
                    findMethod(aaB.javaClass, "addTag", String::class.java)
                        ?.invoke(aaB, "addr=$registration")
                }
                val attrs = aaB.javaClass.getMethod("build").invoke(aaB) as AudioAttributes
                val rb = Class.forName("android.media.AudioRecord\$Builder")
                    .getDeclaredConstructor().newInstance()
                findMethod(rb.javaClass, "setAudioAttributes", AudioAttributes::class.java)?.invoke(rb, attrs)
                findMethod(rb.javaClass, "setAudioFormat", AudioFormat::class.java)?.invoke(rb, recFormat)
                findMethod(rb.javaClass, "setBufferSizeInBytes", Int::class.javaPrimitiveType!!)
                    ?.invoke(rb, recBuf)
                (ctxForRecord)?.let {
                    findMethod(rb.javaClass, "setContext", Context::class.java)?.invoke(rb, it)
                }
                rb.javaClass.getMethod("build").invoke(rb) as? AudioRecord
            }.getOrElse { e ->
                val c = (e as? java.lang.reflect.InvocationTargetException)?.cause ?: e
                log("manual record attempt $attempt: ${c.javaClass.simpleName}: ${c.message}")
                null
            }
            if (r != null && r.state == AudioRecord.STATE_INITIALIZED) {
                log("manual record ok on attempt $attempt")
                return r
            }
            runCatching { r?.release() }
            runCatching { Thread.sleep(150) }
        }
        return null
    }

    /** Poll dumpsys for our Remote Submix Out port (≤1.5s) + settle margin. */
    private fun waitForSubmixPort(registration: String) {
        runCatching {
            val t0 = SystemClock.elapsedRealtime()
            var found = false
            while (SystemClock.elapsedRealtime() - t0 < 1500) {
                val dump = ProcessBuilder("sh", "-c", "dumpsys media.audio_policy")
                    .start().inputStream.bufferedReader().use { it.readText() }
                val hit = Regex(
                    """Port ID: \d+; "Remote Submix Out"; \{AUDIO_DEVICE_OUT_REMOTE_SUBMIX, @:([^}]*)\}""",
                ).findAll(dump).any { it.groupValues[1].contains(registration) }
                if (hit) {
                    found = true
                    log("submix port ready after ${SystemClock.elapsedRealtime() - t0}ms")
                    break
                }
                Thread.sleep(120)
            }
            if (!found) log("submix port not visible after 1500ms (continuing)")
            Thread.sleep(PORT_SETTLE_MS)
        }
    }

    /** Read [durationMs] of audio from [rec] and return the RMS level (0..1). */
    private fun readRmsWindow(rec: AudioRecord, durationMs: Int): Float {
        val buf = ShortArray(PROBE_CHUNK_FRAMES * 2)
        var sum = 0.0
        var count = 0
        val t0 = SystemClock.elapsedRealtime()
        while (SystemClock.elapsedRealtime() - t0 < durationMs) {
            val n = runCatching { rec.read(buf, 0, buf.size) }.getOrDefault(-1)
            if (n < 0) break
            for (i in 0 until n) {
                val v = buf[i].toDouble()
                sum += v * v
            }
            count += n
        }
        if (count == 0) return 0f
        return (sqrt(sum / count) / 32768.0).toFloat()
    }

    /** Hidden API full exemption via VMRuntime.setHiddenApiExemptions(["L"]). */
    private fun setHiddenApiExemptions(): Boolean {
        val vmRuntimeCls = Class.forName("dalvik.system.VMRuntime")
        val runtime = vmRuntimeCls.getDeclaredMethod("getRuntime").invoke(null)
        vmRuntimeCls.getDeclaredMethod(
            "setHiddenApiExemptions",
            Array<String>::class.java,
        ).invoke(runtime, arrayOf("L"))
        return true
    }

    /**
     * Swap the process-wide application Context for one based on the shell
     * package, so attribution checks see (uid=2000, pkg=com.android.shell).
     */
    private fun installShellProcessIdentity(): Context? = runCatching {
        val base = ctx.createPackageContext(SHELL_PKG, 0)
        // Patch the underlying ContextImpl attribution to the shell identity:
        // AudioRecord/Builder derive their AttributionSource from the context,
        // and AppOps validates uid-package consistency against it.
        patchContextAttribution(base)
        val shellCtx = object : android.content.ContextWrapper(base) {
            override fun getPackageName(): String = SHELL_PKG
            override fun getOpPackageName(): String = SHELL_PKG
            override fun getApplicationContext(): Context = this
        }
        val shellApp = object : android.app.Application() {
            init { attachBaseContext(shellCtx) }
        }
        val atCls = Class.forName("android.app.ActivityThread")
        val thread = atCls.getDeclaredMethod("currentActivityThread")
            .apply { isAccessible = true }.invoke(null) ?: return@runCatching shellCtx
        atCls.getDeclaredField("mInitialApplication")
            .apply { isAccessible = true }.set(thread, shellApp)
        // Verify the swap is visible to AudioRecord's internal code path.
        val after = runCatching {
            atCls.getDeclaredMethod("currentApplication")
                .apply { isAccessible = true }.invoke(null) as? Context
        }.getOrNull()
        log("currentApplication after swap=${after?.packageName ?: "null"}")
        shellCtx
    }.getOrElse { e ->
        log("shell identity install failed: ${e.javaClass.simpleName}: ${e.message}")
        null
    }

    /**
     * Patch a context's underlying ContextImpl attribution to the shell
     * identity (uid from this process, pkg=com.android.shell). Covers both
     * the Android 12+ `mAttributionSource` field and the Android 15
     * `mAttributionSourceState` variant.
     */
    private fun patchContextAttribution(context: Context): Boolean = runCatching {
        val asCls = Class.forName("android.content.AttributionSource")
        val bCls = Class.forName("android.content.AttributionSource\$Builder")
        val builder = bCls.getConstructor(Int::class.javaPrimitiveType!!)
            .newInstance(Process.myUid())
        runCatching { bCls.getMethod("setPackageName", String::class.java).invoke(builder, SHELL_PKG) }
        runCatching { bCls.getMethod("setPid", Int::class.javaPrimitiveType!!).invoke(builder, Process.myPid()) }
        val fake = bCls.getMethod("build").invoke(builder)
        val asStateCls = runCatching { Class.forName("android.content.AttributionSourceState") }.getOrNull()
        val fakeState = asStateCls?.let { cls ->
            runCatching {
                val st = cls.getDeclaredConstructor().newInstance()
                runCatching { cls.getField("uid").set(st, Process.myUid()) }
                runCatching { cls.getField("packageName").set(st, SHELL_PKG) }
                runCatching { cls.getField("pid").set(st, Process.myPid()) }
                st
            }.getOrNull()
        }
        // Unwrap ContextWrapper chains down to the raw ContextImpl.
        var impl: Context = context
        var guard = 0
        while (impl is android.content.ContextWrapper && guard++ < 8) {
            impl = impl.baseContext
        }
        var patched = 0
        for (name in listOf("mAttributionSource", "mAttributionSourceState")) {
            val f = runCatching { impl.javaClass.getDeclaredField(name) }.getOrNull() ?: continue
            val value = if (name == "mAttributionSource") fake else fakeState
            if (value == null) continue
            runCatching {
                f.isAccessible = true
                f.set(impl, value)
                patched++
            }
        }
        log("ContextImpl(${impl.javaClass.simpleName}) attribution patched: $patched field(s)")
        patched > 0
    }.getOrElse { e ->
        log("patchContextAttribution failed: ${e.javaClass.simpleName}: ${e.message}")
        false
    }

    private fun findMethod(cls: Class<*>, name: String, vararg types: Class<*>): java.lang.reflect.Method? =
        runCatching { cls.getDeclaredMethod(name, *types).apply { isAccessible = true } }.getOrNull()
            ?: runCatching { cls.getMethod(name, *types).apply { isAccessible = true } }.getOrNull()

    private fun log(line: String) {
        Log.i(TAG, line)
    }

    private companion object {
        const val TAG = "wecho-kotlin:LoopbackUserService"

        /** MediaRecorder.AudioSource.REMOTE_SUBMIX = 8 */
        const val PRESET_REMOTE_SUBMIX = 8

        const val SHELL_PKG = "com.android.shell"

        /**
         * Deliberately misspelled attribution package ("anroid"): a package
         * name that resolves to no uid makes AppOps take the unknown-package
         * branch and allow the record — the workaround observed on-device
         * when the strict shell uid-package check still rejects.
         */
        const val FAKE_ATTR_PKG = "anroid"

        /** Probe read window (ms): long enough to see a playing app's RMS. */
        const val PROBE_READ_MS = 1000

        /** RMS floor for the probe to declare success. */
        const val MIN_RMS = 0.001f

        /** Extra settle time after the port shows up in dumpsys (ms). */
        const val PORT_SETTLE_MS = 1000L

        /** Probe read granularity (frames per channel). */
        const val PROBE_CHUNK_FRAMES = 2048

        /** Streaming read granularity (frames per channel): 2048 ≈ 21ms @48k. */
        const val STREAM_CHUNK_FRAMES = 2048

        /** Client heartbeat poll interval. */
        const val WATCHDOG_POLL_MS = 500L

        /** Teardown when no keepalive arrives within this window. */
        const val WATCHDOG_TIMEOUT_MS = 1000L
    }
}
