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

#include <flutter_linux/flutter_linux.h>

#include "native/enum.h"

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

namespace wecho {

// Control-plane commands - must match the DSP host's socket server (and the
// Windows PipeServer protocol, which this bridge mirrors 1:1).
constexpr uint32_t cmd_get_freq_response = 0x80000001u;
constexpr uint32_t cmd_freq_response = 0x80000002u;
// Linux DSP host extensions (linux/dsp_host/protocol.hpp): playback-device
// management from the settings page.
constexpr uint32_t cmd_get_output_devices = 0x80000003u;
constexpr uint32_t cmd_output_devices = 0x80000004u;
constexpr uint32_t cmd_set_output_device = 0x80000005u;
constexpr uint32_t cmd_output_device_result = 0x80000006u;
constexpr uint32_t cmd_get_current_output = 0x80000007u;
constexpr uint32_t cmd_current_output = 0x80000008u;
constexpr int32_t master_enabled_id = MASTER_EFFECT_ENABLED;
constexpr int32_t device_simulation_config_id = DEVICE_SIMULATION_EFFECT_CONFIG;
constexpr int32_t reconnect_interval_ms = 100;
constexpr int32_t xfer_timeout_ms = 2000;

// Wire protocol header (20 bytes, little-endian, no padding). Identical to
// windows/apo/PipeServer.hpp.
//   +----------+------------+--------------+--------------+---------+---------------------+
//   | magic(4) | param_id(4)| value_type(4)| value_size(4)| flags(4)| payload(value_size) |
//   +----------+------------+--------------+--------------+---------+---------------------+
struct PipeMessageHeader {
    static constexpr uint32_t MAGIC = 0x57454348u;  // 'W''E''C''H'
    static constexpr uint32_t FLAG_INITIALIZE = 0x00000001u;
    uint32_t magic;
    int32_t param_id;
    uint32_t value_type;
    uint32_t value_size;
    uint32_t flags;
};
static_assert(sizeof(PipeMessageHeader) == 20, "PipeMessageHeader must be 20 bytes");

/* Bridges the Dart "wecho_dsp" method channel to the DSP host's Unix domain
 * socket ($XDG_RUNTIME_DIR/wecho_dsp.sock, fallback /tmp/wecho_dsp.sock):
 * pushes parameter updates down and prefetches the device-simulation
 * frequency response on a worker thread so the GTK main thread never blocks.
 * All state is process-wide; there is exactly one bridge per process.
 *
 * The wire protocol is byte-for-byte the Windows named-pipe protocol, so the
 * DSP host daemon shares the control-plane implementation with the APO.
 */
class DspBridge {
public:
    static void registerChannel(FlView* view) {
        instance().setup(view);
    }

private:
    DspBridge() = default;
    DspBridge(const DspBridge&) = delete;
    DspBridge& operator=(const DspBridge&) = delete;

    static DspBridge& instance() {
        static DspBridge bridge;
        return bridge;
    }

    struct ParamValue {
        uint32_t type = 0xFFFFFFFFu;
        std::vector<uint8_t> bytes;
    };

    FlMethodChannel* channel = nullptr;

    /* Single mutex around the socket + param cache, mirroring the Windows
     * pipe_mutex so cache order and wire order always agree. */
    std::mutex pipe_mutex;
    int sock = -1;
    std::map<int32_t, ParamValue> cache;

    std::mutex freq_mutex;
    std::vector<float> freq_response;
    bool freq_dirty = true;

    std::atomic<bool> running{false};
    std::atomic<bool> sock_connected{false};

    static std::string socketPath() {
        const char* xdg = getenv("XDG_RUNTIME_DIR");
        if (xdg && *xdg) {
            return std::string(xdg) + "/wecho_dsp.sock";
        }
        return "/tmp/wecho_dsp.sock";
    }

    static uint32_t paramTypeOf(int32_t id) {
        static constexpr uint32_t types[] = {
#define X(name, type, enum_type) enum_type,
            EFFECT_PARAMS
#undef X
        };

        if (id < 0 || id >= static_cast<int32_t>(MAX_EFFECT_PARAM)) {
            return 0xFFFFFFFFu;
        }

        return types[id];
    }

    // ── socket IO (all calls hold pipe_mutex) ────────────────────────────

    static void disconnectLocked() {
        instance().sock_connected.store(false, std::memory_order_release);
        if (instance().sock != -1) {
            close(instance().sock);
            instance().sock = -1;
        }
        instance().freq_dirty = true;
    }

    static bool connectLocked() {
        if (instance().sock != -1) {
            return true;
        }

        const std::string path = socketPath();
        const int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd == -1) {
            return false;
        }

        struct sockaddr_un addr{};
        addr.sun_family = AF_UNIX;
        // Leave room for the guaranteed trailing NUL.
        strncpy(addr.sun_path, path.c_str(), sizeof(addr.sun_path) - 1);

        if (connect(fd, reinterpret_cast<struct sockaddr*>(&addr), sizeof(addr)) != 0) {
            close(fd);
            return false;
        }

        instance().sock = fd;
        instance().sock_connected.store(true, std::memory_order_release);
        sendInitBatchLocked();
        return true;
    }

    /* poll-driven transfer; returns bytes transferred (0 / partial on
     * timeout or error, matching the Windows overlapped-IO semantics). */
    static size_t xferLocked(bool write, uint8_t* buf, size_t len, int timeout_ms) {
        if (instance().sock == -1) {
            return 0;
        }

        size_t done = 0;
        while (done < len) {
            struct pollfd pfd{};
            pfd.fd = instance().sock;
            pfd.events = write ? POLLOUT : POLLIN;

            const int ready = poll(&pfd, 1, timeout_ms);
            if (ready <= 0 || (pfd.revents & (POLLERR | POLLHUP | POLLNVAL))) {
                break;
            }

            const ssize_t n = write
                ? send(instance().sock, buf + done, len - done, MSG_NOSIGNAL)
                : recv(instance().sock, buf + done, len - done, 0);
            if (n <= 0) {
                break;
            }
            done += static_cast<size_t>(n);
        }
        return done;
    }

    static bool writeMessageLocked(int32_t id, uint32_t type,
                                   const std::vector<uint8_t>& payload, bool initialize) {
        if (instance().sock == -1) {
            return false;
        }

        PipeMessageHeader hdr{};
        hdr.magic = PipeMessageHeader::MAGIC;
        hdr.param_id = id;
        hdr.value_type = type;
        hdr.value_size = static_cast<uint32_t>(payload.size());
        hdr.flags = initialize ? PipeMessageHeader::FLAG_INITIALIZE : 0u;

        // Header and payload go out as one write so the reader's lock-step
        // framing stays intact on the stream socket.
        std::vector<uint8_t> msg(sizeof(hdr) + payload.size());
        std::memcpy(msg.data(), &hdr, sizeof(hdr));
        if (!payload.empty()) {
            std::memcpy(msg.data() + sizeof(hdr), payload.data(), payload.size());
        }

        const size_t written = xferLocked(true, msg.data(), msg.size(), xfer_timeout_ms);
        if (written != msg.size()) {
            disconnectLocked();
            return false;
        }
        return true;
    }

    /* caller holds pipe_mutex */
    static void sendInitBatchLocked() {
        for (auto it = instance().cache.rbegin(); it != instance().cache.rend(); ++it) {
            writeMessageLocked(it->first, it->second.type, it->second.bytes, true);
        }
    }

    /* Generic request/response exchange (caller holds pipe_mutex). Returns
     * false on transport failure; resp_type/resp_payload are filled on
     * success. Used by the Linux host extension commands. */
    static bool requestLocked(uint32_t req_type, const std::vector<uint8_t>& req_payload,
                              uint32_t& resp_type, std::vector<uint8_t>& resp_payload) {
        PipeMessageHeader hdr{};
        hdr.magic = PipeMessageHeader::MAGIC;
        hdr.param_id = 0;
        hdr.value_type = req_type;
        hdr.value_size = static_cast<uint32_t>(req_payload.size());
        hdr.flags = 0;

        std::vector<uint8_t> msg(sizeof(hdr) + req_payload.size());
        std::memcpy(msg.data(), &hdr, sizeof(hdr));
        if (!req_payload.empty()) {
            std::memcpy(msg.data() + sizeof(hdr), req_payload.data(), req_payload.size());
        }
        if (xferLocked(true, msg.data(), msg.size(), xfer_timeout_ms) != msg.size()) {
            disconnectLocked();
            return false;
        }

        PipeMessageHeader rh{};
        if (xferLocked(false, reinterpret_cast<uint8_t*>(&rh), sizeof(rh), xfer_timeout_ms) != sizeof(rh)) {
            disconnectLocked();
            return false;
        }
        if (rh.magic != PipeMessageHeader::MAGIC || rh.value_size > (1u << 20)) {
            return false;
        }

        resp_payload.resize(rh.value_size);
        if (rh.value_size > 0 &&
            xferLocked(false, resp_payload.data(), resp_payload.size(), xfer_timeout_ms) != resp_payload.size()) {
            disconnectLocked();
            return false;
        }
        resp_type = rh.value_type;
        return true;
    }

    static void refreshFreqResponseLocked() {
        PipeMessageHeader hdr{};
        hdr.magic = PipeMessageHeader::MAGIC;
        hdr.param_id = device_simulation_config_id;
        hdr.value_type = cmd_get_freq_response;
        hdr.value_size = 0;
        hdr.flags = 0;

        if (xferLocked(true, reinterpret_cast<uint8_t*>(&hdr), sizeof(hdr), xfer_timeout_ms) != sizeof(hdr)) {
            disconnectLocked();
            return;
        }

        PipeMessageHeader rh{};
        if (xferLocked(false, reinterpret_cast<uint8_t*>(&rh), sizeof(rh), xfer_timeout_ms) != sizeof(rh)) {
            disconnectLocked();
            return;
        }
        if (rh.magic != PipeMessageHeader::MAGIC || rh.value_type != cmd_freq_response ||
            rh.value_size > (1u << 20)) {
            return;
        }

        std::vector<uint8_t> payload(rh.value_size);
        const size_t got = xferLocked(false, payload.data(), payload.size(), xfer_timeout_ms);
        if (got != payload.size()) {
            disconnectLocked();
            return;
        }

        const size_t count = rh.value_size / sizeof(float);
        const auto* begin = reinterpret_cast<const float*>(payload.data());
        std::lock_guard<std::mutex> freq_lock(instance().freq_mutex);
        instance().freq_response.assign(begin, begin + count);
    }

    static void worker_loop() {
        while (instance().running.load(std::memory_order_acquire)) {
            {
                std::lock_guard<std::mutex> pipe_lock(instance().pipe_mutex);
                // no-op while connected; sends the init batch on (re)connect.
                connectLocked();
                if (instance().sock != -1 && instance().freq_dirty) {
                    instance().freq_dirty = false;
                    refreshFreqResponseLocked();
                }
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(reconnect_interval_ms));
        }
    }

    // ── param submission ─────────────────────────────────────────────────

    static void submitParam(int32_t id, uint32_t type, std::vector<uint8_t> payload, bool initialize) {
        const uint32_t wire_type = (type == 0xFFFFFFFFu) ? paramTypeOf(id) : type;
        if (wire_type == 0xFFFFFFFFu) {
            return;
        }

        std::lock_guard<std::mutex> pipe_lock(instance().pipe_mutex);
        ParamValue& entry = instance().cache[id];
        entry.type = wire_type;
        entry.bytes = std::move(payload);
        writeMessageLocked(id, wire_type, entry.bytes, initialize);
        if (id == device_simulation_config_id) {
            instance().freq_dirty = true;
        }
    }

    /* enc a Dart value (FlValue) into the wire payload for the param's type. */
    static bool encodePayload(uint32_t type, FlValue* value, std::vector<uint8_t>& out) {
        const FlValueType got = fl_value_get_type(value);
        switch (type) {
            case PARAM_TYPE_BOOL:
                if (got != FL_VALUE_TYPE_BOOL) return false;
                out.push_back(fl_value_get_bool(value) ? 1 : 0);
                return true;
            case PARAM_TYPE_INT: {
                int32_t v = 0;
                if (got == FL_VALUE_TYPE_INT) {
                    v = static_cast<int32_t>(fl_value_get_int(value));
                } else if (got == FL_VALUE_TYPE_FLOAT) {
                    v = static_cast<int32_t>(fl_value_get_float(value));
                } else {
                    return false;
                }
                out.resize(sizeof(v));
                std::memcpy(out.data(), &v, sizeof(v));
                return true;
            }
            case PARAM_TYPE_FLOAT: {
                float v = 0.0f;
                if (got == FL_VALUE_TYPE_FLOAT) {
                    v = static_cast<float>(fl_value_get_float(value));
                } else if (got == FL_VALUE_TYPE_INT) {
                    v = static_cast<float>(fl_value_get_int(value));
                } else {
                    return false;
                }
                out.resize(sizeof(v));
                std::memcpy(out.data(), &v, sizeof(v));
                return true;
            }
            case PARAM_TYPE_STRING: {
                if (got != FL_VALUE_TYPE_STRING) return false;
                const gchar* s = fl_value_get_string(value);
                if (!s) return false;
                out.assign(s, s + std::strlen(s));
                return true;
            }
            case PARAM_TYPE_SCRIPT_PARAMS: {
                // serialized by the Dart side (16 * 68 bytes: name[64] + float)
                if (got != FL_VALUE_TYPE_UINT8_LIST) return false;
                const uint8_t* data = fl_value_get_uint8_list(value);
                const size_t len = fl_value_get_length(value);
                out.assign(data, data + len);
                return true;
            }
            default:
                return false;
        }
    }

    // ── method channel ───────────────────────────────────────────────────

    static FlValue* mapArg(FlValue* args, const char* key) {
        g_autoptr(FlValue) k = fl_value_new_string(key);
        return fl_value_lookup(args, k);
    }

    static int32_t mapIntArg(FlValue* args, const char* key) {
        FlValue* v = mapArg(args, key);
        if (!v || fl_value_get_type(v) != FL_VALUE_TYPE_INT) return -1;
        return static_cast<int32_t>(fl_value_get_int(v));
    }

    static void methodCallHandler(FlMethodChannel* /*channel*/, FlMethodCall* call,
                                  gpointer user_data) {
        static_cast<DspBridge*>(user_data)->handleCall(call);
    }

    void handleCall(FlMethodCall* call) {
        const gchar* method = fl_method_call_get_name(call);
        FlValue* args = fl_method_call_get_args(call);

        if (strcmp(method, "setEffectParam") == 0) {
            bool ok = false;
            do {
                if (fl_value_get_type(args) != FL_VALUE_TYPE_MAP) break;
                const int32_t id = mapIntArg(args, "paramId");
                const uint32_t type = paramTypeOf(id);
                FlValue* value = mapArg(args, "value");
                FlValue* init = mapArg(args, "initialize");
                const bool initialize = init && fl_value_get_type(init) == FL_VALUE_TYPE_BOOL &&
                                        fl_value_get_bool(init);

                std::vector<uint8_t> payload;
                if (type == 0xFFFFFFFFu || !value || !encodePayload(type, value, payload)) break;
                submitParam(id, type, std::move(payload), initialize);
                ok = true;
            } while (false);
            respondSuccessBool(call, ok ? TRUE : FALSE);
            return;
        }

        if (strcmp(method, "setMasterEnabled") == 0) {
            if (fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
                std::vector<uint8_t> payload{static_cast<uint8_t>(fl_value_get_bool(args) ? 1 : 0)};
                submitParam(master_enabled_id, PARAM_TYPE_BOOL, std::move(payload), false);
            }
            respondSuccessBool(call, TRUE);
            return;
        }

        if (strcmp(method, "reloadConfig") == 0) {
            // Re-seed the DSP host from the cache (no-op when disconnected;
            // the worker replays the batch after its next successful connect).
            {
                std::lock_guard<std::mutex> pipe_lock(pipe_mutex);
                sendInitBatchLocked();
            }
            respondSuccessBool(call, TRUE);
            return;
        }

        if (strcmp(method, "getDeviceSimulationFreqResponse") == 0) {
            std::lock_guard<std::mutex> freq_lock(freq_mutex);
            g_autoptr(FlValue) list = fl_value_new_list();
            for (float v : freq_response) {
                fl_value_append_take(list, fl_value_new_float(static_cast<gdouble>(v)));
            }
            fl_method_call_respond_success(call, list, nullptr);
            return;
        }

        if (strcmp(method, "getPipeConnected") == 0) {
            respondSuccessBool(call, sock_connected.load(std::memory_order_acquire) ? TRUE : FALSE);
            return;
        }

        if (strcmp(method, "listOutputDevices") == 0) {
            std::vector<uint8_t> payload;
            uint32_t resp_type = 0;
            g_autoptr(FlValue) list = fl_value_new_list();
            {
                std::lock_guard<std::mutex> pipe_lock(pipe_mutex);
                std::vector<uint8_t> resp;
                if (requestLocked(cmd_get_output_devices, {}, resp_type, resp) &&
                    resp_type == cmd_output_devices) {
                    payload = std::move(resp);
                }
            }
            if (!payload.empty()) {
                // Lines of "name\tdescription\tis_default", \n-terminated.
                size_t start = 0;
                while (start < payload.size()) {
                    size_t eol = start;
                    while (eol < payload.size() && payload[eol] != '\n') eol++;
                    std::string line(reinterpret_cast<const char*>(payload.data()) + start, eol - start);
                    start = eol + 1;

                    const size_t tab1 = line.find('\t');
                    const size_t tab2 = (tab1 == std::string::npos) ? std::string::npos : line.find('\t', tab1 + 1);
                    if (tab1 == std::string::npos || tab2 == std::string::npos) continue;

                    g_autoptr(FlValue) entry = fl_value_new_map();
                    fl_value_set(entry, fl_value_new_string("name"),
                                 fl_value_new_string(line.substr(0, tab1).c_str()));
                    fl_value_set(entry, fl_value_new_string("description"),
                                 fl_value_new_string(line.substr(tab1 + 1, tab2 - tab1 - 1).c_str()));
                    const bool is_default = (tab2 + 1 < line.size() && line[tab2 + 1] == '1');
                    fl_value_set(entry, fl_value_new_string("isDefault"),
                                 fl_value_new_bool(is_default));
                    fl_value_append_take(list, fl_value_ref(entry));
                }
            }
            fl_method_call_respond_success(call, list, nullptr);
            return;
        }

        if (strcmp(method, "setOutputDevice") == 0) {
            bool ok = false;
            do {
                if (fl_value_get_type(args) != FL_VALUE_TYPE_MAP) break;
                FlValue* v = mapArg(args, "name");
                if (!v || fl_value_get_type(v) != FL_VALUE_TYPE_STRING) break;
                const char* name = fl_value_get_string(v);

                std::vector<uint8_t> req(name, name + strlen(name));
                uint32_t resp_type = 0;
                std::vector<uint8_t> resp;
                {
                    std::lock_guard<std::mutex> pipe_lock(pipe_mutex);
                    if (requestLocked(cmd_set_output_device, req, resp_type, resp) &&
                        resp_type == cmd_output_device_result && !resp.empty()) {
                        ok = (resp[0] != 0);
                    }
                }
            } while (false);
            respondSuccessBool(call, ok ? TRUE : FALSE);
            return;
        }

        if (strcmp(method, "getOutputDevice") == 0) {
            uint32_t resp_type = 0;
            std::vector<uint8_t> resp;
            {
                std::lock_guard<std::mutex> pipe_lock(pipe_mutex);
                requestLocked(cmd_get_current_output, {}, resp_type, resp);
            }
            const bool valid = resp_type == cmd_current_output;
            const std::string name(valid ? std::string(resp.begin(), resp.end()) : std::string());
            g_autoptr(FlValue) v = fl_value_new_string(name.c_str());
            fl_method_call_respond_success(call, v, nullptr);
            return;
        }

        if (strcmp(method, "getAppVersion") == 0) {
            g_autoptr(FlValue) v = fl_value_new_string(FLUTTER_VERSION);
            fl_method_call_respond_success(call, v, nullptr);
            return;
        }

        // Generic stubs mirroring win_dsp_bridge.hpp so the Dart side never
        // sees MissingPluginException on the desktop channels.
        if (strcmp(method, "getProcessingLatency") == 0) {
            g_autoptr(FlValue) v = fl_value_new_float(0.0);
            fl_method_call_respond_success(call, v, nullptr);
            return;
        }
        if (strcmp(method, "getCaptureStatus") == 0 || strcmp(method, "getAutoOutput") == 0) {
            respondSuccessBool(call, FALSE);
            return;
        }
        if (strcmp(method, "getInstalledApps") == 0) {
            g_autoptr(FlValue) v = fl_value_new_list();
            fl_method_call_respond_success(call, v, nullptr);
            return;
        }
        if (strcmp(method, "setPowerSaving") == 0 || strcmp(method, "setAutoOutputSwitch") == 0 ||
            strcmp(method, "startCapture") == 0 || strcmp(method, "stopCapture") == 0 ||
            strcmp(method, "requestShizukuPermission") == 0 || strcmp(method, "readAssetFile") == 0) {
            respondSuccessBool(call, TRUE);
            return;
        }

        g_autoptr(FlMethodResponse) response =
            FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
        fl_method_call_respond(call, response, nullptr);
    }

    static void respondSuccessBool(FlMethodCall* call, gboolean value) {
        g_autoptr(FlValue) v = fl_value_new_bool(value);
        fl_method_call_respond_success(call, v, nullptr);
    }

    void setup(FlView* view) {
        FlBinaryMessenger* messenger =
            fl_engine_get_binary_messenger(fl_view_get_engine(view));
        channel = fl_method_channel_new(
            messenger, "wecho_dsp",
            FL_METHOD_CODEC(fl_standard_method_codec_new()));
        fl_method_channel_set_method_call_handler(
            channel, methodCallHandler, this, nullptr);

        if (!instance().running.exchange(true, std::memory_order_acq_rel)) {
            std::thread(worker_loop).detach();
        }
    }
};

inline void RegisterDspBridge(FlView* view) {
    DspBridge::registerChannel(view);
}

}  // namespace wecho
