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

/**
 * Loopback PCM delivery callback (privileged service -> app process).
 *
 * Must be oneway: the capture thread delivers a batch every ~20ms; a
 * synchronous binder round-trip would block the capture thread and overflow
 * the AudioRecord FIFO (audible periodic glitches).
 *
 * Data format: PCM16 little-endian, interleaved, stereo.
 */
oneway interface ILoopbackCallback {
    /** @param data interleaved PCM16 bytes; @param frames frame count */
    void onPcm(in byte[] data, int frames);

    void onError(String msg);
}
