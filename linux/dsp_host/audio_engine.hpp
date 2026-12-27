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

#pragma once

#include <string>

struct EngineState;

class AudioEngine {
public:
    bool start();
    void stop();

    /* choose playback device. (during wecho settings page.)*/
    void setPlaybackTarget(const std::string& device_name);

    std::string currentPlaybackTarget();

    void setTargetStore(const std::string& path) {
        target_store_path = path;
    }

    bool listOutputDevices(std::string& payload);

private:
    EngineState* engine_state = nullptr;
    std::string target_store_path;
};
