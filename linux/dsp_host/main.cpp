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

#include "audio_engine.hpp"
#include "control_server.hpp"
#include "../../native/utils/debug.hpp"

#include <AudioProcessor.hpp>

#include <atomic>
#include <chrono>
#include <csignal>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <string>
#include <thread>

#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace fs = std::filesystem;

// Matches AudioProcessor::init in audio_engine.cpp; must stay in sync because
// AudioStream pins samples_per_channel at singleton construction.
static constexpr int kChunkFrames = 512;

static std::atomic<bool> g_stop{false};

static void onSignal(int) {
    g_stop.store(true, std::memory_order_release);
}

static std::string socketPath() {
    const char* xdg = getenv("XDG_RUNTIME_DIR");
    if (xdg && *xdg) {
        return std::string(xdg) + "/wecho_dsp.sock";
    }
    return "/tmp/wecho_dsp.sock";
}

static bool anotherInstanceRunning(const std::string& path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        return false;
    }

    sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    if (path.size() >= sizeof(addr.sun_path)) {
        close(fd);
        return false;
    }
    std::strncpy(addr.sun_path, path.c_str(), sizeof(addr.sun_path) - 1);

    bool running = connect(fd, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) == 0;
    close(fd);
    return running;
}

static void stageTccAssets(const fs::path& cache_dir) {
    const fs::path tcc_dir = WECHO_HOST_TCC_DIR;
    const fs::path api_header = WECHO_DSP_API_HEADER;

    auto report = [](const std::string& what) {
        LOG_I("host: staged %s", what.c_str());
    };

    std::error_code ec;
    fs::create_directories(cache_dir, ec);

    fs::copy_file(tcc_dir / "libtcc1.a", cache_dir / "libtcc1.a",
                  fs::copy_options::overwrite_existing, ec);
    if (!ec) report("libtcc1.a");

    fs::copy_file(tcc_dir / "tcclib.h", cache_dir / "tcclib.h",
                  fs::copy_options::overwrite_existing, ec);
    if (!ec) report("tcclib.h");

    fs::copy_file(api_header, cache_dir / "wecho_dsp_c_api.h",
                  fs::copy_options::overwrite_existing, ec);
    if (!ec) report("wecho_dsp_c_api.h");

    fs::create_directories(cache_dir / "include", ec);
    fs::copy(tcc_dir / "include", cache_dir / "include",
             fs::copy_options::recursive | fs::copy_options::overwrite_existing, ec);
    if (!ec) report("tcc include/");
}

int main() {
    signal(SIGPIPE, SIG_IGN);
    signal(SIGINT, onSignal);
    signal(SIGTERM, onSignal);

    const std::string sock_path = socketPath();
    if (anotherInstanceRunning(sock_path)) {
        LOG_E("host: another wecho_dsp_host is already listening on %s", sock_path.c_str());
        return 1;
    }

    const char* xdg_cache = getenv("XDG_CACHE_HOME");
    fs::path cache_dir;
    if (xdg_cache && *xdg_cache) {
        cache_dir = fs::path(xdg_cache);
    } else {
        const char* home = getenv("HOME");
        cache_dir = fs::path(home && *home ? home : "/tmp");
        cache_dir /= ".cache";
    }
    cache_dir /= "wecho";
    cache_dir /= "dsp";

    stageTccAssets(cache_dir);

    LOG_I("host: init dsp (48 kHz, 2 ch, %d frames/chunk, cache=%s)", kChunkFrames, cache_dir.c_str());
    AudioProcessor::init(cache_dir.string(), 48000, kChunkFrames, 2);

    ControlServer server;
    server.start(sock_path);

    AudioEngine engine;
    engine.setTargetStore((cache_dir / "output_device").string());
    server.setAudioEngine(&engine);
    if (!engine.start()) {
        LOG_E("host: audio engine failed to start");
        server.stop();
        return 1;
    }

    LOG_I("host: running, control socket=%s", sock_path.c_str());
    LOG_I("host: route apps to the 'Wecho DSP' sink to enable processing");

    while (!g_stop.load(std::memory_order_acquire)) {
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }

    LOG_I("host: shutting down");
    engine.stop();
    server.stop();

    std::_Exit(0);
}
