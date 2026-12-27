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

#pragma once

#include <cstddef>
#include <cstdint>

#include "enum.h"

// Control-plane wire protocol. Byte-for-byte identical to
// windows/apo/PipeServer.hpp and linux/runner/dsp_bridge.hpp.
//
//   +----------+------------+--------------+--------------+---------+---------------------+
//   | magic(4) | param_id(4)| value_type(4)| value_size(4)| flags(4)| payload(value_size) |
//   +----------+------------+--------------+--------------+---------+---------------------+
//
// value_type : ParamType (BOOL/INT/FLOAT/STRING/SCRIPT_PARAMS), see enum.h.
// flags      : bit 0 (FLAG_INITIALIZE) marks an init-batch write so the
//              receiver passes initialize=true to setEffectParam.
struct PipeMessageHeader {
    static constexpr uint32_t MAGIC = 0x57454348u;            // 'W''E''C''H'
    static constexpr uint32_t FLAG_INITIALIZE = 0x00000001u;  // flags bit 0
    static constexpr uint32_t CMD_GET_FREQ_RESPONSE = 0x80000001u;
    static constexpr uint32_t CMD_FREQ_RESPONSE = 0x80000002u;
    // Linux DSP host extensions
    static constexpr uint32_t CMD_GET_OUTPUT_DEVICES = 0x80000003u;
    static constexpr uint32_t CMD_OUTPUT_DEVICES = 0x80000004u;
    static constexpr uint32_t CMD_SET_OUTPUT_DEVICE = 0x80000005u;
    static constexpr uint32_t CMD_OUTPUT_DEVICE_RESULT = 0x80000006u;
    static constexpr uint32_t CMD_GET_CURRENT_OUTPUT = 0x80000007u;
    static constexpr uint32_t CMD_CURRENT_OUTPUT = 0x80000008u;
    uint32_t magic;
    int32_t  param_id;
    uint32_t value_type;
    uint32_t value_size;
    uint32_t flags;
};
static_assert(sizeof(PipeMessageHeader) == 20, "PipeMessageHeader must be 20 bytes");

inline constexpr size_t kMaxPayload = 1u << 20;
