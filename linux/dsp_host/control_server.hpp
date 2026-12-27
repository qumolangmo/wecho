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

#include "protocol.hpp"
#include "audio_engine.hpp"

#include <utils/debug.hpp>
#include <AudioProcessor.hpp>

#include <atomic>
#include <cstdint>
#include <cstring>
#include <cerrno>
#include <string>
#include <thread>
#include <vector>

#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

class ControlServer {
public:
    void start(const std::string& socket_path) {
        this->socket_path = socket_path;
        this->buffer.assign(kMaxPayload + sizeof(PipeMessageHeader), 0);
        this->running.store(true, std::memory_order_release);

        this->worker = std::thread([this] {
            run();
        });
    }

    void stop() {
        if (!running.exchange(false, std::memory_order_acq_rel)) {
            return;
        }

        if (listen_fd != -1) {
            shutdown(listen_fd, SHUT_RDWR);
        }

        if (client_fd.load(std::memory_order_acquire) != -1) {
            shutdown(client_fd.load(std::memory_order_acquire), SHUT_RDWR);
        }

        if (worker.joinable()) {
            worker.join();
        }

        if (!socket_path.empty()) {
            unlink(socket_path.c_str());
        }
    }

    void setAudioEngine(AudioEngine* engine) {
        audio_engine = engine;
    }

private:
    void run() {
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        if (fd < 0) {
            LOG_E("control: socket() failed: %s", strerror(errno));
            return;
        }

        listen_fd = fd;

        sockaddr_un addr{};
        addr.sun_family = AF_UNIX;
        if (socket_path.size() >= sizeof(addr.sun_path)) {
            LOG_E("control: socket path too long: %s, it must < %ld", socket_path.c_str(), sizeof(addr.sun_path));
            close(fd);
            listen_fd = -1;
            return;
        }

        std::strncpy(addr.sun_path, socket_path.c_str(), sizeof(addr.sun_path) - 1);
        unlink(socket_path.c_str());

        if (bind(fd, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) < 0) {
            LOG_E("control: bind(%s) failed: %s", socket_path.c_str(), strerror(errno));
            close(fd);
            listen_fd = -1;
            return;
        }
        if (listen(fd, 1) < 0) {
            LOG_E("control: listen() failed: %s", strerror(errno));
            close(fd);
            listen_fd = -1;
            return;
        }

        LOG_I("control: server started at %s", socket_path.c_str());

        while (running.load(std::memory_order_acquire)) {
            pollfd pfd{fd, POLLIN, 0};

            int pret = poll(&pfd, 1, 200);
            if (pret <= 0) {
                continue;
            }

            int client = accept(fd, nullptr, nullptr);
            if (client < 0) {
                if (errno == EINTR || !running.load(std::memory_order_acquire)) {
                    continue;
                }

                LOG_E("control: accept() failed: %s", strerror(errno));
                break;
            }

            LOG_I("control: client connected");
            client_fd.store(client, std::memory_order_release);

            while (running.load(std::memory_order_acquire) && serveClient(client));

            client_fd.store(-1, std::memory_order_release);
            close(client);
            LOG_I("control: client disconnected");
        }

        close(fd);
        listen_fd = -1;
        LOG_I("control: server stopped");
    }

    bool serveClient(int fd) {
        PipeMessageHeader hdr{};
        if (!readFull(fd, &hdr, sizeof(hdr))) {
            return false;
        }

        if (hdr.magic != PipeMessageHeader::MAGIC) {
            LOG_D("control: bad magic 0x%08x", hdr.magic);
            return false;
        }

        if (hdr.value_size > kMaxPayload) {
            LOG_D("control: payload too large %u", hdr.value_size);
            return false;
        }

        uint8_t* payload = buffer.data() + sizeof(hdr);

        if (hdr.value_size > 0 && !readFull(fd, payload, hdr.value_size)) {
            return false;
        }

        dispatch(fd, hdr, payload);
        return true;
    }

    void dispatch(int fd, const PipeMessageHeader& hdr, const uint8_t* payload) {
        auto& dsp = AudioProcessor::getInstance();

        if (hdr.value_type == PipeMessageHeader::CMD_GET_FREQ_RESPONSE) {
            auto bins = dsp.getDeviceSimulationFreqResponse();
            LOG_I("control: freq response request -> %zu bins", bins.size());

            reply(fd, hdr.param_id, PipeMessageHeader::CMD_FREQ_RESPONSE, bins.data(), bins.size() * sizeof(float));
            return;
        }

        /* Linux host extensions: the app's settings page manages the playback device; */
        if (hdr.value_type == PipeMessageHeader::CMD_GET_OUTPUT_DEVICES) {
            std::string payload;
            if (audio_engine && audio_engine->listOutputDevices(payload)) {
                reply(fd, hdr.param_id, PipeMessageHeader::CMD_OUTPUT_DEVICES, payload.data(), payload.size());
            }

            return;
        }

        if (hdr.value_type == PipeMessageHeader::CMD_SET_OUTPUT_DEVICE) {
            std::string name(reinterpret_cast<const char*>(payload), hdr.value_size);

            LOG_I("control: set output device request -> %s", name.c_str());
            if (audio_engine) {
                audio_engine->setPlaybackTarget(name);
            }

            uint8_t ok = audio_engine ? 1 : 0;
            reply(fd, hdr.param_id, PipeMessageHeader::CMD_OUTPUT_DEVICE_RESULT, &ok, 1);
            return;
        }

        if (hdr.value_type == PipeMessageHeader::CMD_GET_CURRENT_OUTPUT) {
            std::string current = audio_engine
                ? audio_engine->currentPlaybackTarget()
                : std::string();
            reply(fd, hdr.param_id, PipeMessageHeader::CMD_CURRENT_OUTPUT, current.data(), current.size());

            return;
        }

        auto id = static_cast<ParamID>(hdr.param_id);
        bool initialize = (hdr.flags & PipeMessageHeader::FLAG_INITIALIZE) != 0;

        try {
            switch (hdr.value_type) {
            case PARAM_TYPE_BOOL: {
                if (hdr.value_size != 1) {
                    LOG_D("control: bad bool size %u", hdr.value_size);
                    return;
                }

                dsp.setEffectParam(id, std::any(static_cast<bool>(payload[0] != 0)), initialize);
                break;
            }
            case PARAM_TYPE_INT: {
                if (hdr.value_size != sizeof(int32_t)) {
                    LOG_D("control: bad int size %u", hdr.value_size);
                    return;
                }

                int32_t v;
                std::memcpy(&v, payload, sizeof(v));

                dsp.setEffectParam(id, std::any(static_cast<int>(v)), initialize);
                break;
            }
            case PARAM_TYPE_FLOAT: {
                if (hdr.value_size != sizeof(float)) {
                    LOG_D("control: bad float size %u", hdr.value_size);
                    return;
                }

                float v;
                std::memcpy(&v, payload, sizeof(v));

                dsp.setEffectParam(id, std::any(v), initialize);
                break;
            }
            case PARAM_TYPE_STRING: {
                std::string s(reinterpret_cast<const char*>(payload), hdr.value_size);

                dsp.setEffectParam(id, std::any(std::move(s)), initialize);
                break;
            }
            case PARAM_TYPE_SCRIPT_PARAMS: {
                if (hdr.value_size != sizeof(ScriptParamsArray)) {
                    LOG_D("control: bad script params size %u", hdr.value_size); return;
                }

                static thread_local ScriptParamsArray buf;
                std::memcpy(&buf, payload, sizeof(buf));
                dsp.setEffectParam(id, std::any(static_cast<ScriptParams*>(buf)), initialize);
                break;
            }
            default:
                LOG_D("control: unknown value_type %u", hdr.value_type);
                break;
            }
        } catch (const std::bad_any_cast&) {
            LOG_E("control: bad any_cast for param id %d (type %u, size %u)", hdr.param_id, hdr.value_type, hdr.value_size);
        }
    }

    void reply(int fd, int param_id, int value_type, const void* payload, int size) {
        PipeMessageHeader hdr{};
        hdr.magic = PipeMessageHeader::MAGIC;
        hdr.param_id = param_id;
        hdr.value_type = value_type;
        hdr.value_size = size;
        hdr.flags = 0;

        std::vector<uint8_t> msg(sizeof(hdr) + size);
        std::memcpy(msg.data(), &hdr, sizeof(hdr));

        if (size > 0) {
            std::memcpy(msg.data() + sizeof(hdr), payload, size);
        }

        if (!writeAll(fd, msg.data(), msg.size())) {
            LOG_D("control: reply write failed (type 0x%08x)", value_type);
        }
    }

    bool writeAll(int fd, const void* buf, size_t len) {
        auto* p = static_cast<const uint8_t*>(buf);
        int sent = 0;

        while (sent < len) {
            auto n = send(fd, p + sent, len - sent, MSG_NOSIGNAL);

            if (n < 0) {
                if (errno == EINTR) {
                    continue;
                }

                return false;
            }

            sent += n;
        }

        return true;
    }

    bool readFull(int fd, void* buf, int len) {
        auto* p = static_cast<uint8_t*>(buf);
        int got = 0;

        while (got < len) {
            auto n = recv(fd, p + got, len - got, 0);

            if (n == 0) {
                return false;
            }

            if (n < 0) {
                if (errno == EINTR) {
                    continue;
                }
                return false;
            }

            got += n;
        }

        return true;
    }

    std::string socket_path;
    std::atomic<bool> running{false};

    std::thread worker;
    std::vector<uint8_t> buffer;
    AudioEngine* audio_engine = nullptr;

    std::atomic<int> client_fd{-1};
    int listen_fd = -1;
};
