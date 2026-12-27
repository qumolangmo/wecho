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

#include "audio_engine.hpp"
#include "../../native/utils/debug.hpp"

#include <AudioProcessor.hpp>

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include <pulse/pulseaudio.h>

extern "C" {
#include <pipewire/pipewire.h>
#include <pipewire/core.h>
#include <pipewire/filter.h>
#include <pipewire/keys.h>
#include <pipewire/link.h>
#include <pipewire/node.h>
#include <pipewire/port.h>
#include <pipewire/thread-loop.h>
#include <spa/utils/defs.h>
#include <spa/utils/dict.h>
}

namespace {

constexpr int chunk_frames = 512;
constexpr int channels = 2;
constexpr uint32_t sample_rate = 48000;  // expected graph rate; logged if different
constexpr const char* sink_name = "wecho_dsp";
constexpr const char* sink_desc = "Wecho DSP";
constexpr const char* app_id = "com.qumolangmo.wecho.engine";
constexpr const char* group_name = "wecho_dsp";
constexpr const char* host_name = "wecho_dsp_host";
constexpr const char* filter_name = "wecho_dsp.filter";

/* Synchronous pa_mainloop wrapper for device enumeration; callbacks flip
 * op_done and the caller pumps the loop. */
struct PulseWrap {
    pa_mainloop* ml = nullptr;
    pa_context* ctx = nullptr;
    bool op_done = false;
    bool op_ok = false;

    std::string default_sink;
    std::vector<std::string> sink_names;
    std::vector<std::string> sink_descs;
};

std::mutex g_pump_mutex;

/* Runs the pa_mainloop until the pending operation flips op_done (5 s cap).
 * One call covers exactly one control operation. */
void pump(PulseWrap& w) {
    std::lock_guard<std::mutex> lock(g_pump_mutex);

    int deadline_ms = 5000;
    while (!w.op_done && deadline_ms-- > 0) {
        int retval = 0;
        pa_mainloop_iterate(w.ml, 0, &retval);
        std::this_thread::sleep_for(std::chrono::milliseconds(1));
    }
    if (!w.op_done) {
        LOG_E("audio: control operation timed out");
        w.op_done = true;
    }
}

/* Connection-state callback: unblocks pump() once the context settles. */
void ctxStateCb(pa_context* c, void* userdata) {
    auto* w = static_cast<PulseWrap*>(userdata);
    pa_context_state_t st = pa_context_get_state(c);
    if (st == PA_CONTEXT_READY || st == PA_CONTEXT_FAILED || st == PA_CONTEXT_TERMINATED) {
        w->op_done = true;
        w->op_ok = (st == PA_CONTEXT_READY);
    }
}

/* server-info callback: captures the system default sink for the reply's
 * is_default flag. */
void serverInfoCb(pa_context*, const pa_server_info* info, void* userdata) {
    auto* w = static_cast<PulseWrap*>(userdata);
    w->default_sink = info->default_sink_name ? info->default_sink_name : "";
    w->op_done = true;
    w->op_ok = true;
}

/* sink-list callback: collects every sink until the eol marker arrives. */
void sinkListCb(pa_context*, const pa_sink_info* info, int eol, void* userdata) {
    auto* w = static_cast<PulseWrap*>(userdata);
    if (eol != 0) {
        w->op_done = true;
        w->op_ok = (eol > 0);  // eol == -1 marks a failed lookup
    } else if (info) {
        w->sink_names.emplace_back(info->name);
        w->sink_descs.emplace_back(info->description ? info->description : info->name);
    }
}

/* One-shot query of the current system default sink. */
bool defaultSink(PulseWrap& w, std::string& name) {
    w.op_done = false;
    w.op_ok = false;
    pa_operation* op = pa_context_get_server_info(w.ctx, serverInfoCb, &w);
    if (!op) return false;
    pa_operation_unref(op);
    pump(w);
    if (!w.op_ok || w.default_sink.empty()) return false;
    name = w.default_sink;
    return true;
}

/* Refreshes the sink list; false on lookup failure. */
bool refreshSinkList(PulseWrap& w) {
    w.sink_names.clear();
    w.sink_descs.clear();
    w.op_done = false;
    w.op_ok = false;
    pa_operation* op = pa_context_get_sink_info_list(w.ctx, sinkListCb, &w);
    if (!op) return false;
    pa_operation_unref(op);
    pump(w);
    return w.op_ok;
}

/* One node in the registry snapshot (loop thread, read under the loop
 * lock). */
struct NodeEntry {
    std::string name;
    std::string media_class;
};

struct PortEntry {
    uint32_t port_id = 0;  // port.id: index inside its node (the link key)
    uint32_t node_id = 0;  // node.id this port belongs to
    std::string direction;  // "in" or "out"
    std::string channel;    // audio.channel: FL, FR, MONO, ...
};

/* One bound pw link; the gating opens only while a link into the sink is
 * ACTIVE. */
struct LinkEntry {
    uint32_t out_node = 0;
    uint32_t in_node = 0;
    pw_link* proxy = nullptr;
    spa_hook hook{};
    int state = PW_LINK_STATE_UNLINKED;
};

}  // namespace

/* All engine state, owned by AudioEngine between start() and stop(). */
struct EngineState {
    PulseWrap w;

    pw_thread_loop* loop = nullptr;
    pw_context* ctx = nullptr;
    pw_core* core = nullptr;
    pw_registry* registry = nullptr;
    spa_hook core_hook{};
    spa_hook registry_hook{};
    bool core_hooked = false;
    bool registry_hooked = false;

    // The server-side adapter node ("wecho_dsp") and the DSP filter. The
    // sink proxy is the only handle that keeps the virtual device alive.
    pw_proxy* sink_proxy = nullptr;
    pw_filter* filter = nullptr;
    spa_hook filter_hook{};
    bool filter_hooked = false;
    void* port_in_l = nullptr;  // port_data handles from pw_filter_add_port
    void* port_in_r = nullptr;
    void* port_out_l = nullptr;
    void* port_out_r = nullptr;

    std::map<uint32_t, NodeEntry> nodes;  // global id -> node
    std::map<uint32_t, PortEntry> ports;  // global id -> port
    std::map<uint32_t, LinkEntry> links;  // global id -> link (gating input)

    // link-factory proxies held by this client; destroying one unlinks.
    std::vector<pw_proxy*> capture_links;   // sink monitor -> filter input
    std::vector<pw_proxy*> playback_links;  // filter output -> device

    std::atomic<bool> running{false};
    std::thread router;

    std::set<uint32_t> wp_client_gids;
    std::chrono::steady_clock::time_point wp_client_seen_at;
    std::chrono::steady_clock::time_point sink_created_at;
    bool bounce_pending = false;
    std::chrono::steady_clock::time_point bounce_at;
    std::mutex target_mutex;
    std::string pending_target;
    std::string applied_target;

    std::vector<float> in_tmp;   // chunk_frames * channels, fixed after start()
    std::vector<float> out_tmp;

    uint32_t last_rate = 0;  // logged when the graph rate deviates
};

namespace {

/* ---------------------------------------------------------------------------
 * pw core / registry / filter events (all fire on the thread loop)
 * ------------------------------------------------------------------------- */

/* The core fires "done" for PW_ID_CORE after every sync round trip; the
 * syncWait() helper parks on this. */
void onCoreDone(void* data, uint32_t id, int) {
    auto* s = static_cast<EngineState*>(data);
    if (id == PW_ID_CORE) {
        pw_thread_loop_signal(s->loop, false);
    }
}

/* Core error callback: logs and unblocks a parked syncWait(). */
void onCoreError(void* data, uint32_t id, int, int res, const char* message) {
    auto* s = static_cast<EngineState*>(data);
    if (id == PW_ID_CORE) {
        LOG_E("audio: pipewire core error res=%d: %s", res, message ? message : "");
        pw_thread_loop_signal(s->loop, false);
    }
}

/* Static vtable of core events. */
const struct pw_core_events* coreEvents() {
    static const struct pw_core_events ev = [] {
        struct pw_core_events e{};
        e.version = PW_VERSION_CORE_EVENTS;
        e.done = onCoreDone;
        e.error = onCoreError;
        return e;
    }();
    return &ev;
}

/* Link-info callback: refreshes endpoints and state for the gating logic. */
void onLinkInfo(void* object, const struct pw_link_info* info) {
    auto* e = static_cast<LinkEntry*>(object);
    e->out_node = info->output_node_id;
    e->in_node = info->input_node_id;
    e->state = static_cast<int>(info->state);
}

/* Static vtable of link events. */
const struct pw_link_events* linkEvents() {
    static const struct pw_link_events ev = [] {
        struct pw_link_events e{};
        e.version = PW_VERSION_LINK_EVENTS;
        e.info = onLinkInfo;
        return e;
    }();
    return &ev;
}

/* Registry callback: maintains the node/port/link/client snapshot for the
 * whole engine lifetime (loop thread). Link globals are bound so their info
 * events drive the gating; WirePlumber client globals schedule the restart
 * bounce. */
void onRegistryGlobal(void* data, uint32_t id, uint32_t, const char* type, uint32_t,
                      const struct spa_dict* props) {
    auto* s = static_cast<EngineState*>(data);
    if (std::strcmp(type, PW_TYPE_INTERFACE_Node) == 0) {
        NodeEntry e;
        if (const char* v = spa_dict_lookup(props, PW_KEY_NODE_NAME)) e.name = v;
        if (const char* v = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS)) e.media_class = v;
        s->nodes[id] = std::move(e);
    } else if (std::strcmp(type, PW_TYPE_INTERFACE_Port) == 0) {
        PortEntry e;
        if (const char* v = spa_dict_lookup(props, PW_KEY_NODE_ID)) {
            e.node_id = static_cast<uint32_t>(std::atoi(v));
        }
        if (const char* v = spa_dict_lookup(props, PW_KEY_PORT_ID)) {
            e.port_id = static_cast<uint32_t>(std::atoi(v));
        }
        if (const char* v = spa_dict_lookup(props, PW_KEY_PORT_DIRECTION)) e.direction = v;
        if (const char* v = spa_dict_lookup(props, PW_KEY_AUDIO_CHANNEL)) e.channel = v;
        s->ports[id] = std::move(e);
    } else if (std::strcmp(type, PW_TYPE_INTERFACE_Link) == 0) {
        auto* proxy = static_cast<pw_link*>(
            pw_registry_bind(s->registry, id, PW_TYPE_INTERFACE_Link, PW_VERSION_LINK, 0)
        );

        if (proxy) {
            LinkEntry& e = s->links[id];
            e.proxy = proxy;
            pw_link_add_listener(proxy, &e.hook, linkEvents(), &e);
        }
    } else if (std::strcmp(type, PW_TYPE_INTERFACE_Client) == 0 && props) {
        const char* name = spa_dict_lookup(props, PW_KEY_APP_NAME);
        if (name && std::strncmp(name, "WirePlumber", 11) == 0 &&
            s->wp_client_gids.insert(id).second && s->wp_client_gids.size() == 1) {
            s->wp_client_seen_at = std::chrono::steady_clock::now();
            s->bounce_at = s->wp_client_seen_at + std::chrono::seconds(4);
            s->bounce_pending = true;
        }
    }
}

/* Registry removal callback: drops the snapshot entry and unbinds the link
 * proxy. */
void onRegistryGlobalRemoved(void* data, uint32_t id) {
    auto* s = static_cast<EngineState*>(data);
    s->nodes.erase(id);
    s->ports.erase(id);
    s->wp_client_gids.erase(id);
    auto it = s->links.find(id);
    if (it != s->links.end()) {
        spa_hook_remove(&it->second.hook);
        pw_proxy_destroy(reinterpret_cast<pw_proxy*>(it->second.proxy));
        s->links.erase(it);
    }
}

/* Static vtable of registry events. */
const struct pw_registry_events* registryEvents() {
    static const struct pw_registry_events ev = [] {
        struct pw_registry_events e{};
        e.version = PW_VERSION_REGISTRY_EVENTS;
        e.global = onRegistryGlobal;
        e.global_remove = onRegistryGlobalRemoved;
        return e;
    }();
    return &ev;
}

/* Filter state callback: log only. */
void onFilterState(void*, enum pw_filter_state old, enum pw_filter_state state, const char* error) {
    LOG_I("audio: filter state %s -> %s%s%s", pw_filter_state_as_string(old),
          pw_filter_state_as_string(state), error ? ": " : "", error ? error : "");
}

/* RT process callback, once per graph cycle while the filter is connected:
 * feeds the sink input through AudioProcessor in chunk_frames blocks and
 * writes the device output. An unlinked side is silenced. */
void onFilterProcess(void* data, struct spa_io_position* position) {
    auto* s = static_cast<EngineState*>(data);
    if (!position) {
        return;
    }
    const uint32_t n = position->clock.duration;
    const uint32_t rate = position->clock.rate.denom;
    if (n == 0 || rate == 0) {
        return;
    }
    if (rate != sample_rate && rate != s->last_rate) {
        LOG_E("audio: graph rate is %u Hz, effects are configured for %u Hz "
              "(system-level setting; audio will be pitch-shifted)",
              rate, sample_rate);
    }
    s->last_rate = rate;

    auto* in_l = static_cast<float*>(pw_filter_get_dsp_buffer(s->port_in_l, n));
    auto* in_r = static_cast<float*>(pw_filter_get_dsp_buffer(s->port_in_r, n));
    auto* out_l = static_cast<float*>(pw_filter_get_dsp_buffer(s->port_out_l, n));
    auto* out_r = static_cast<float*>(pw_filter_get_dsp_buffer(s->port_out_r, n));

    if (!out_l || !out_r) {
        return;  // device side not linked yet: nothing to drive
    }
    if (!in_l || !in_r) {
        std::memset(out_l, 0, n * sizeof(float));
        std::memset(out_r, 0, n * sizeof(float));
        return;
    }

    uint32_t done = 0;
    while (done < n) {
        // Feed AudioProcessor in chunk_frames blocks (AudioStream pins
        // samples_per_channel); the last block may be smaller.
        const uint32_t chunk = SPA_MIN(static_cast<uint32_t>(chunk_frames), n - done);
        for (uint32_t i = 0; i < chunk; i++) {
            const float l = in_l[done + i];
            const float r = in_r[done + i];
            s->in_tmp[i * 2] = l;
            s->in_tmp[i * 2 + 1] = r;
        }
        AudioProcessor::getInstance().process(s->in_tmp.data(), s->out_tmp.data(),
                                              static_cast<int>(chunk * channels));
        for (uint32_t i = 0; i < chunk; i++) {
            const float l = s->out_tmp[i * 2];
            const float r = s->out_tmp[i * 2 + 1];
            out_l[done + i] = l;
            out_r[done + i] = r;
        }
        done += chunk;
    }
}

/* Static vtable of filter events. */
const struct pw_filter_events* filterEvents() {
    static const struct pw_filter_events ev = [] {
        struct pw_filter_events e{};
        e.version = PW_VERSION_FILTER_EVENTS;
        e.state_changed = onFilterState;
        e.process = onFilterProcess;
        return e;
    }();
    return &ev;
}

/* Round trip to the server so a failed link creation surfaces before the
 * caller stores the proxy. Caller holds the loop lock. */
void syncWait(EngineState* s) {
    if (pw_core_sync(s->core, PW_ID_CORE, 0) >= 0) {
        pw_thread_loop_wait(s->loop);
    }
}

/* Looks up a node by name among the Audio/Sink globals. Caller holds the
 * loop lock. */
const NodeEntry* findNode(const EngineState* s, const std::string& name, uint32_t* gid) {
    for (const auto& [gid_it, n] : s->nodes) {
        if (n.name == name && n.media_class == "Audio/Sink") {
            if (gid) {
                *gid = gid_it;
            }
            return &n;
        }
    }
    return nullptr;
}

/* Collects the snapshot ports of one node in one direction. Caller holds the
 * loop lock. */
std::vector<PortEntry> nodePorts(const EngineState* s, uint32_t node_id, const char* direction) {
    std::vector<PortEntry> out;
    for (const auto& [gid, p] : s->ports) {
        if (p.node_id == node_id && p.direction == direction) {
            out.push_back(p);
        }
    }
    return out;
}

/* Pairs ports by audio.channel when both sides are known stereo channels,
 * else by port index; MONO matches anything. Pure function. */
std::vector<std::pair<PortEntry, PortEntry>> matchPorts(const std::vector<PortEntry>& outs,
                                                        const std::vector<PortEntry>& ins) {
    const auto known = [](const std::string& ch) {
        return ch == "FL" || ch == "FR" || ch == "MONO";
    };
    bool by_channel = true;
    for (const auto& p : outs) {
        if (!known(p.channel)) by_channel = false;
    }
    for (const auto& p : ins) {
        if (!known(p.channel)) by_channel = false;
    }

    std::vector<std::pair<PortEntry, PortEntry>> pairs;
    for (const auto& o : outs) {
        for (const auto& i : ins) {
            const bool ok = by_channel ? (o.channel == i.channel || o.channel == "MONO" ||
                                          i.channel == "MONO")
                                       : (o.port_id == i.port_id);
            if (ok) {
                pairs.emplace_back(o, i);
            }
        }
    }
    return pairs;
}

/* Creates one link-factory link between two ports; the proxy lives as long
 * as we hold it (object.linger=false). Caller holds the loop lock. */
pw_proxy* createLink(EngineState* s, const PortEntry& out, const PortEntry& in) {
    pw_properties* props = pw_properties_new(nullptr, nullptr);
    if (!props) {
        return nullptr;
    }
    pw_properties_set(props, PW_KEY_OBJECT_LINGER, "false");
    pw_properties_setf(props, PW_KEY_LINK_OUTPUT_NODE, "%u", out.node_id);
    pw_properties_setf(props, PW_KEY_LINK_OUTPUT_PORT, "%u", out.port_id);
    pw_properties_setf(props, PW_KEY_LINK_INPUT_NODE, "%u", in.node_id);
    pw_properties_setf(props, PW_KEY_LINK_INPUT_PORT, "%u", in.port_id);
    auto* proxy = static_cast<pw_proxy*>(pw_core_create_object(
        s->core, "link-factory", PW_TYPE_INTERFACE_Link, PW_VERSION_LINK, &props->dict, 0));
    pw_properties_free(props);
    if (!proxy) {
        return nullptr;
    }
    syncWait(s);
    return proxy;
}

/* Destroys every held link proxy, unlinking the chain. Caller holds the loop
 * lock. */
void destroyLinks(std::vector<pw_proxy*>& list) {
    for (auto* proxy : list) {
        if (proxy) {
            pw_proxy_destroy(proxy);
        }
    }
    list.clear();
}

/* Links every matched port pair between two nodes; returns the created
 * proxies for the caller to verify (stereo pair) and own. Caller holds the
 * loop lock. */
std::vector<pw_proxy*> linkSide(EngineState* s, const char* what, uint32_t out_node,
                                uint32_t in_node) {
    std::vector<pw_proxy*> created;
    auto outs = nodePorts(s, out_node, "out");
    auto ins = nodePorts(s, in_node, "in");
    if (outs.empty() || ins.empty()) {
        return created;
    }
    auto pairs = matchPorts(outs, ins);
    if (pairs.empty()) {
        LOG_E("audio: no matching %s port pairs between node %u and %u", what, out_node, in_node);
        return created;
    }
    for (const auto& [o, i] : pairs) {
        pw_proxy* proxy = createLink(s, o, i);
        if (!proxy) {
            LOG_E("audio: %s link %u:%u -> %u:%u failed", what, o.node_id, o.port_id, i.node_id,
                  i.port_id);
            break;
        }
        created.push_back(proxy);
    }
    return created;
}

/* Creates the server-side adapter sink; re-callable after a bounce. Caller
 * holds the loop lock; the proxy keeps the device alive for the engine
 * lifetime. */
bool createSink(EngineState* s) {
    pw_properties* props = pw_properties_new(nullptr, nullptr);
    if (!props) {
        return false;
    }
    pw_properties_set(props, PW_KEY_APP_ID, app_id);
    pw_properties_set(props, PW_KEY_MEDIA_CLASS, "Audio/Sink");
    pw_properties_set(props, PW_KEY_NODE_NAME, sink_name);
    pw_properties_set(props, PW_KEY_NODE_DESCRIPTION, sink_desc);
    pw_properties_set(props, PW_KEY_NODE_VIRTUAL, "true");
    pw_properties_set(props, PW_KEY_NODE_GROUP, group_name);
    pw_properties_set(props, PW_KEY_NODE_LINK_GROUP, group_name);
    pw_properties_set(props, "factory.name", "support.null-audio-sink");
    pw_properties_set(props, "audio.position", "FL,FR");
    pw_properties_set(props, "monitor.channel-volumes", "false");
    pw_properties_set(props, "monitor.passthrough", "true");
    pw_properties_set(props, "priority.session", "0");
    s->sink_proxy = static_cast<pw_proxy*>(pw_core_create_object(
        s->core, "adapter", PW_TYPE_INTERFACE_Node, PW_VERSION_NODE, &props->dict, 0));
    pw_properties_free(props);
    if (!s->sink_proxy) {
        LOG_E("audio: failed to create the Wecho DSP adapter sink");
        return false;
    }
    s->sink_created_at = std::chrono::steady_clock::now();
    return true;
}

/* Tears down every pw object in reverse creation order: held links, bound
 * link snapshots, filter, sink, registry, core, context. Caller holds the
 * loop lock; called from stop() and the start() failure path. */
void teardownLocked(EngineState* s) {
    destroyLinks(s->playback_links);
    destroyLinks(s->capture_links);
    for (auto& [id, e] : s->links) {
        spa_hook_remove(&e.hook);
        pw_proxy_destroy(reinterpret_cast<pw_proxy*>(e.proxy));
    }
    s->links.clear();
    if (s->filter) {
        if (s->filter_hooked) {
            spa_hook_remove(&s->filter_hook);
        }
        pw_filter_destroy(s->filter);
        s->filter = nullptr;
    }
    if (s->sink_proxy) {
        pw_proxy_destroy(s->sink_proxy);
        s->sink_proxy = nullptr;
    }
    if (s->registry) {
        if (s->registry_hooked) {
            spa_hook_remove(&s->registry_hook);
        }
        pw_proxy_destroy(reinterpret_cast<pw_proxy*>(s->registry));
        s->registry = nullptr;
    }
    if (s->core) {
        if (s->core_hooked) {
            spa_hook_remove(&s->core_hook);
        }
        pw_core_disconnect(s->core);
        s->core = nullptr;
    }
    if (s->ctx) {
        pw_context_destroy(s->ctx);
        s->ctx = nullptr;
    }
}

/* Router thread body, from start() until stop(): a 100 ms tick that bounces
 * the sink after a WirePlumber restart, applies the EE gating (chain
 * attached only while an app link into the sink is ACTIVE) and (re)builds
 * the link-factory chain towards pending_target. Takes the loop lock each
 * tick. */
void routerLoop(EngineState* s) {
    while (s->running.load(std::memory_order_acquire)) {
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
        if (!s->running.load(std::memory_order_acquire)) {
            break;
        }

        std::string want;
        {
            std::lock_guard<std::mutex> lock(s->target_mutex);
            want = s->pending_target;
        }

        pw_thread_loop_lock(s->loop);
        if (!s->core) {
            pw_thread_loop_unlock(s->loop);
            continue;
        }

        const uint32_t fid = s->filter ? pw_filter_get_node_id(s->filter) : 0;
        uint32_t sink_gid = 0;
        const NodeEntry* sink = findNode(s, sink_name, &sink_gid);

        if (s->bounce_pending &&
            std::chrono::steady_clock::now() >= s->bounce_at) {
            s->bounce_pending = false;
            // 2 s margin against the client globals that arrive right after
            // our own startup.
            if (sink && s->sink_proxy &&
                s->sink_created_at + std::chrono::seconds(2) <
                    s->wp_client_seen_at) {
                destroyLinks(s->playback_links);
                destroyLinks(s->capture_links);
                pw_proxy_destroy(s->sink_proxy);
                s->sink_proxy = nullptr;
                if (createSink(s)) {
                    LOG_I("audio: sink recreated for a fresh item activation after the WirePlumber restart");
                    pw_thread_loop_unlock(s->loop);
                    continue;
                }
                // Creation failed: try again shortly.
                s->bounce_pending = true;
                s->bounce_at = std::chrono::steady_clock::now() + std::chrono::seconds(2);
            }
        }

        // ---- gating: does at least one app want to play into the sink? ----
        bool want_play = false;
        if (sink_gid != 0) {
            for (const auto& [id, l] : s->links) {
                if (l.in_node == sink_gid && l.state == PW_LINK_STATE_ACTIVE) {
                    want_play = true;
                    break;
                }
            }
        }

        if (!want_play) {
            if (!s->capture_links.empty() || !s->playback_links.empty()) {
                destroyLinks(s->playback_links);
                destroyLinks(s->capture_links);
                LOG_I("audio: no app linked to the sink wants to play, chain unlinked");
            }
            pw_thread_loop_unlock(s->loop);
            continue;
        }

        // ---- gating open: rebuild() ----
        const bool sink_ready = sink && fid != 0 && !nodePorts(s, sink_gid, "out").empty() &&
                                !nodePorts(s, fid, "in").empty();
        uint32_t dev_gid = 0;
        const NodeEntry* dev = want.empty() ? nullptr : findNode(s, want, &dev_gid);
        const bool dev_ready = dev && fid != 0 && !nodePorts(s, dev_gid, "in").empty() &&
                               !nodePorts(s, fid, "out").empty();

        // Device switched or the applied device / sink side vanished: drop
        // everything so the next pass links against the fresh state.
        bool stale = false;
        {
            std::lock_guard<std::mutex> lock(s->target_mutex);
            stale = !s->playback_links.empty() || !s->capture_links.empty();
            stale = stale && (want != s->applied_target || !dev_ready || !sink_ready);
            if (stale) {
                destroyLinks(s->playback_links);
                destroyLinks(s->capture_links);
                LOG_I("audio: chain unlinked (target=%s applied=%s dev_ready=%d sink_ready=%d)",
                      want.c_str(), s->applied_target.c_str(), dev_ready, sink_ready);
            }
        }

        if (s->playback_links.empty() && s->capture_links.empty() && dev_ready && sink_ready) {
            // Playback side first, capture side second: the chain is built
            // in reverse order towards the output device.
            auto playback = linkSide(s, "playback", fid, dev_gid);
            if (playback.size() < 2) {
                // Device ports still forming or not a stereo pair: retry.
                destroyLinks(playback);
            } else {
                auto capture = linkSide(s, "capture", sink_gid, fid);
                if (capture.size() < 2) {
                    destroyLinks(capture);
                    destroyLinks(playback);
                } else {
                    s->playback_links = std::move(playback);
                    s->capture_links = std::move(capture);
                    std::lock_guard<std::mutex> lock(s->target_mutex);
                    s->applied_target = want;
                    LOG_I("audio: playback linked to %s", want.c_str());
                }
            }
        }

        pw_thread_loop_unlock(s->loop);
    }
}

/* Adds one mono DSP port to the filter; props ownership moves to the
 * filter. */
void* addPort(pw_filter* filter, enum pw_direction dir, const char* name, const char* channel) {
    pw_properties* props = pw_properties_new(nullptr, nullptr);
    if (!props) {
        return nullptr;
    }
    pw_properties_set(props, PW_KEY_FORMAT_DSP, "32 bit float mono audio");
    pw_properties_set(props, PW_KEY_PORT_NAME, name);
    pw_properties_set(props, PW_KEY_AUDIO_CHANNEL, channel);
    // Props ownership moves to the filter; the returned port_data is the
    // handle used by pw_filter_get_dsp_buffer() in the process callback.
    return pw_filter_add_port(filter, dir, PW_FILTER_PORT_FLAG_MAP_BUFFERS, 0,
                              props, nullptr, 0);
}

}  // namespace

/* Builds the whole audio plane (pulse control context, pw thread loop,
 * registry snapshot, adapter sink, DSP filter) and starts the router thread.
 * The engine state lives until stop(); on any failure everything created so
 * far is released and false is returned. */
bool AudioEngine::start() {
    auto* state = new EngineState();
    engine_state = state;

    // Pulse control context for device enumeration.
    PulseWrap& w = state->w;

    // Shared failure path: release whatever pulse pieces were created and
    // reset the engine pointer.
    auto fail = [this, state, &w]() -> bool {
        if (w.ctx) {
            pa_context_disconnect(w.ctx);
            pa_context_unref(w.ctx);
        }
        if (w.ml) {
            pa_mainloop_free(w.ml);
        }
        delete state;
        engine_state = nullptr;
        return false;
    };

    w.ml = pa_mainloop_new();
    if (!w.ml) {
        LOG_E("audio: pa_mainloop_new failed");
        return fail();
    }
    w.ctx = pa_context_new(pa_mainloop_get_api(w.ml), host_name);
    if (!w.ctx) {
        LOG_E("audio: pa_context_new failed");
        return fail();
    }
    pa_context_set_state_callback(w.ctx, ctxStateCb, &w);

    if (pa_context_connect(w.ctx, nullptr, PA_CONTEXT_NOFLAGS, nullptr) < 0) {
        LOG_E("audio: pa_context_connect failed: %s", pa_strerror(pa_context_errno(w.ctx)));
        return fail();
    }

    pump(w);
    if (!w.op_ok) {
        LOG_E("audio: server connection failed: %s", pa_strerror(pa_context_errno(w.ctx)));
        return fail();
    }

    std::string saved;
    std::ifstream store(target_store_path);
    if (store) {
        std::getline(store, saved);
    }
    if (saved == sink_name) {
        saved.clear();
    }

    float warm[chunk_frames * channels]{};
    AudioProcessor::getInstance().process(warm, warm, chunk_frames * channels);

    pw_init(nullptr, nullptr);

    state->loop = pw_thread_loop_new("wecho-dsp", nullptr);
    if (!state->loop) {
        LOG_E("audio: pw_thread_loop_new failed");
        return fail();
    }
    pw_thread_loop_start(state->loop);

    bool ok = true;
    pw_thread_loop_lock(state->loop);

    if (ok) {
        state->ctx = pw_context_new(pw_thread_loop_get_loop(state->loop), nullptr, 0);
        if (!state->ctx) {
            LOG_E("audio: pw_context_new failed");
            ok = false;
        }
    }
    if (ok) {
        state->core = pw_context_connect(state->ctx, nullptr, 0);
        if (!state->core) {
            LOG_E("audio: pw_context_connect failed");
            ok = false;
        }
    }
    if (ok) {
        pw_core_add_listener(state->core, &state->core_hook, coreEvents(), state);
        state->core_hooked = true;
        state->registry = pw_core_get_registry(state->core, PW_VERSION_REGISTRY, 0);
        if (!state->registry) {
            LOG_E("audio: pw_core_get_registry failed");
            ok = false;
        } else {
            pw_registry_add_listener(state->registry, &state->registry_hook, registryEvents(), state);
            state->registry_hooked = true;
        }
    }
    if (ok) {
        if (!createSink(state)) {
            ok = false;
        }
    }
    if (ok) {
        pw_properties* props = pw_properties_new(nullptr, nullptr);
        if (!props) {
            ok = false;
        } else {
            pw_properties_set(props, PW_KEY_APP_ID, app_id);
            pw_properties_set(props, PW_KEY_NODE_NAME, filter_name);
            pw_properties_set(props, PW_KEY_NODE_DESCRIPTION, "Wecho DSP engine");
            pw_properties_set(props, PW_KEY_MEDIA_TYPE, "Audio");
            pw_properties_set(props, PW_KEY_MEDIA_CATEGORY, "Duplex");
            pw_properties_set(props, PW_KEY_MEDIA_ROLE, "DSP");
            pw_properties_set(props, PW_KEY_NODE_GROUP, group_name);
            pw_properties_set(props, PW_KEY_NODE_LINK_GROUP, group_name);
            /* Passive links: the chain must not keep the output device awake when nothing plays into the sink. */
            pw_properties_set(props, PW_KEY_NODE_PASSIVE, "true");
            state->filter = pw_filter_new(state->core, filter_name, props);
            if (!state->filter) {
                LOG_E("audio: failed to create the DSP filter");
                ok = false;
            }
        }
    }
    if (ok) {
        state->port_in_l = addPort(state->filter, PW_DIRECTION_INPUT, "input_FL", "FL");
        state->port_in_r = addPort(state->filter, PW_DIRECTION_INPUT, "input_FR", "FR");
        state->port_out_l = addPort(state->filter, PW_DIRECTION_OUTPUT, "output_FL", "FL");
        state->port_out_r = addPort(state->filter, PW_DIRECTION_OUTPUT, "output_FR", "FR");
        if (!state->port_in_l || !state->port_in_r || !state->port_out_l || !state->port_out_r) {
            LOG_E("audio: failed to add the DSP filter ports");
            ok = false;
        }
    }
    if (ok) {
        if (pw_filter_connect(state->filter, PW_FILTER_FLAG_RT_PROCESS, nullptr, 0) != 0) {
            LOG_E("audio: failed to connect the DSP filter");
            ok = false;
        } else {
            pw_filter_add_listener(state->filter, &state->filter_hook, filterEvents(), state);
            state->filter_hooked = true;
        }
    }
    if (ok) {
        syncWait(state);
    }

    pw_thread_loop_unlock(state->loop);

    if (!ok) {
        LOG_E("audio: audio plane setup failed");
        pw_thread_loop_lock(state->loop);
        teardownLocked(state);
        pw_thread_loop_unlock(state->loop);
        pw_thread_loop_stop(state->loop);
        pw_thread_loop_destroy(state->loop);
        return fail();
    }

    state->in_tmp.resize(chunk_frames * channels);
    state->out_tmp.resize(chunk_frames * channels);
    {
        std::lock_guard<std::mutex> lock(state->target_mutex);
        state->pending_target = saved;
    }
    state->running.store(true, std::memory_order_release);
    state->router = std::thread(routerLoop, state);

    if (!saved.empty()) {
        LOG_I("audio: restored playback target %s", saved.c_str());
    }
    LOG_I("audio: sink '%s' (server adapter, FL/FR) + DSP filter registered (%u Hz, %d frames/chunk)",
          sink_name, sample_rate, chunk_frames);
    return true;
}

/* Control-plane entry, called from the ControlServer thread: records the
 * pending target and persists it; the router thread applies it within one
 * tick. No-op before start() or for the sink's own name. */
void AudioEngine::setPlaybackTarget(const std::string& device_name) {
    auto* state = engine_state;
    if (!state || device_name.empty() || device_name == sink_name) {
        return;
    }
    {
        std::lock_guard<std::mutex> lock(state->target_mutex);
        state->pending_target = device_name;
    }
    // The router thread picks the change up within one tick: it unlinks the
    // old device and links the new one with fresh link-factory links.
    std::ofstream out(target_store_path, std::ios::trunc);
    if (out) {
        out << device_name;
    }
    LOG_I("audio: playback target set to %s", device_name.c_str());
}

/* Control-plane entry: the device the user picked; empty until the first
 * choice. */
std::string AudioEngine::currentPlaybackTarget() {
    auto* state = engine_state;
    if (!state) {
        return {};
    }
    std::lock_guard<std::mutex> lock(state->target_mutex);
    return state->pending_target;
}

/* Control-plane entry: synchronous sink enumeration over the pulse context,
 * emitted as "name\tdescription\tis_default" lines with our own sink
 * excluded. Blocks the caller up to the pump timeout. */
bool AudioEngine::listOutputDevices(std::string& payload) {
    auto* state = engine_state;
    if (!state) {
        return false;
    }
    PulseWrap& w = state->w;
    LOG_I("audio: listOutputDevices enter");

    // Current default, used for the is_default flag in the reply.
    std::string current_default;
    defaultSink(w, current_default);
    LOG_I("audio: listOutputDevices default=%s", current_default.c_str());

    if (!refreshSinkList(w)) return false;
    LOG_I("audio: listOutputDevices got %zu sinks", w.sink_names.size());

    payload.clear();
    for (size_t i = 0; i < w.sink_names.size(); i++) {
        if (w.sink_names[i] == sink_name) {
            continue;  // our own entry sink is not a selectable output
        }
        payload.append(w.sink_names[i]);
        payload.push_back('\t');
        payload.append(w.sink_descs[i]);
        payload.push_back('\t');
        payload.append(w.sink_names[i] == current_default ? "1" : "0");
        payload.push_back('\n');
    }
    return true;
}

/* Joins the router thread, tears the pw graph down and frees the pulse
 * context. Terminal: the engine cannot be started again on this instance
 * (start() allocates a fresh state). */
void AudioEngine::stop() {
    auto* state = engine_state;
    if (!state) {
        return;
    }

    state->running.store(false, std::memory_order_release);
    if (state->router.joinable()) {
        state->router.join();
    }

    if (state->loop) {
        pw_thread_loop_lock(state->loop);
        teardownLocked(state);
        pw_thread_loop_unlock(state->loop);
        pw_thread_loop_stop(state->loop);
        pw_thread_loop_destroy(state->loop);
        state->loop = nullptr;
        LOG_I("audio: pipewire graph torn down");
    }

    if (state->w.ctx) {
        pa_context_disconnect(state->w.ctx);
        pa_context_unref(state->w.ctx);
        state->w.ctx = nullptr;
    }
    if (state->w.ml) {
        pa_mainloop_free(state->w.ml);
        state->w.ml = nullptr;
    }

    delete state;
    engine_state = nullptr;
    LOG_I("audio: engine stopped");
}
