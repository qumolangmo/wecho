// Copyright (C) 2026 qumolangmo
//
// This file is part of Wecho.
//
// Wecho is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// Wecho is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with Wecho.  If not, see <https://www.gnu.org/licenses/>.

package com.qumolangmo.wecho;

import com.qumolangmo.wecho.ILoopbackCallback;

/**
 * Loopback capture service running as a Shizuku user service (shell uid=2000).
 *
 * Chain: Binder.clearCallingIdentity + VMRuntime.setHiddenApiExemptions(["L"])
 *   -> AudioMixingRule.Builder.addMixRule(USAGE_*)
 *   -> AudioMix(ROUTE_FLAG_LOOP_BACK)
 *   -> AudioPolicy -> AudioManager.registerAudioPolicy
 *   -> AudioPolicy.createAudioRecordSink(mix) / manual AudioRecord(REMOTE_SUBMIX)
 *   -> read loop.
 *
 * LOOP_BACK is a *copy* semantic: the original audio keeps playing; our copy
 * feeds the DSP. Phase 1 only implements probe(); start/stop land in Phase 2.
 */
interface ILoopbackService {
    /** Service process uid; expected 2000 (shell) when running under Shizuku. */
    int getServiceUid();

    /** Actual record sample rate after the fallback chain (0 when stopped). */
    int getSampleRate();

    /**
     * Probe LOOP_BACK feasibility: register a mix, build a sink record, read a
     * short window and report the RMS level. Returns a human-readable report;
     * steps are also logged under the wecho-kotlin tag so the existing log
     * channel shows the trail. Does not keep any resources alive.
     *
     * @param sampleRate preferred sample rate (fallback chain is applied)
     * @param excludeUid caller app uid, excluded from the mix to avoid feeding
     *        back our own playback output
     */
    String probe(int sampleRate, int excludeUid);

    /**
     * Start continuous capture and stream PCM to [cb] (Phase 2).
     * @param sampleRate preferred sample rate (fallback chain applied)
     * @param excludeUid caller app uid, excluded from the mix
     */
    boolean start(int sampleRate, int excludeUid, ILoopbackCallback cb);

    /** Stop capture and release everything (Phase 2). */
    void stop();

    /**
     * Start the heartbeat watchdog: the client must call [keepalive]
     * regularly; if it stops (process died or hung), the loopback chain is
     * torn down so audioserver fully reaps the submix ports and the
     * redirected routing falls back to the speaker.
     */
    void attachClient();

    /** Client heartbeat: refreshes the watchdog deadline (oneway). */
    oneway void keepalive();
}
