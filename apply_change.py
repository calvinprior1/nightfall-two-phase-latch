#!/usr/bin/env python3
"""Applies the two-phase latch change to a checkout of tB0nE/nightfall. Run from the repository root."""
import sys

BASE = "addons/nightfall-stream/src/video/"


def swap(path, old, new):
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    if text.count(old) != 1:
        sys.exit(f"{path}: expected exactly one match for:\n{old}\n(found {text.count(old)})")
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text.replace(old, new, 1))


# 1. State for the policy.
swap(BASE + "mediacodec_native.h",
     "    bool display_xr_clock_=false;\n",
     "    bool display_xr_clock_=false;\n"
     "    // Two-phase latch: where outputs arrive within the XR refresh, and whether\n"
     "    // outputs landing just before a poll are being held for the following one.\n"
     "    double two_phase_cos_ = 0.0, two_phase_sin_ = 0.0;\n"
     "    bool two_phase_deferred_ = false;\n"
     "    int64_t two_phase_last_direct_pts_us_ = -1;\n")

# 2. Headers.
swap(BASE + "mediacodec_native.cpp",
     '#include "mediacodec_native.h"\n',
     '#include <cmath>\n#include <algorithm>\n#include <cstdio>\n#include <cstdint>\n#include <cstring>\n'
     '#include <fcntl.h>\n#include <unistd.h>\n#include <netinet/in.h>\n#include <sys/socket.h>\n'
     '#include "mediacodec_native.h"\n'
     "namespace {\n"
     "// Arrival-timing reports for a host-side frame clock. A host subscribes by\n"
     "// sending a datagram starting with NFSUB to UDP 47951; while it keeps doing\n"
     "// so, it is sent one short text line about eight times a second saying where\n"
     "// in the XR refresh decoded outputs are arriving. Nothing is sent otherwise.\n"
     "struct PhaseReporter {\n"
     "    int fd=-1; int64_t retry_ns=0, peer_ns=0; sockaddr_in peer{}; uint32_t seq=0;\n"
     "    uint64_t arrivals=0, held=0, ticks=0; int since_report=0;\n"
     "    void open_socket(int64_t now) {\n"
     "        if(fd>=0 || now<retry_ns) return;\n"
     "        retry_ns=now+5000000000LL;\n"
     "        int s=socket(AF_INET,SOCK_DGRAM,0);\n"
     "        if(s<0) return;\n"
     "        int one=1; setsockopt(s,SOL_SOCKET,SO_REUSEADDR,&one,sizeof(one));\n"
     "        sockaddr_in any{}; any.sin_family=AF_INET; any.sin_addr.s_addr=htonl(INADDR_ANY); any.sin_port=htons(47951);\n"
     "        if(bind(s,reinterpret_cast<sockaddr *>(&any),sizeof(any))!=0 || fcntl(s,F_SETFL,O_NONBLOCK)!=0) { close(s); return; }\n"
     "        fd=s;\n"
     "    }\n"
     "    void arrival(int64_t now,int64_t period,int64_t since,double mean,bool deferred,bool hold) {\n"
     "        arrivals++; if(hold) held++;\n"
     "        if(++since_report<9) return;\n"
     "        since_report=0;\n"
     "        open_socket(now);\n"
     "        if(fd<0) return;\n"
     "        char in[64]; sockaddr_in from{}; socklen_t from_len=sizeof(from);\n"
     "        for(int i=0;i<8;i++) {\n"
     "            from_len=sizeof(from);\n"
     "            const ssize_t got=recvfrom(fd,in,sizeof(in),0,reinterpret_cast<sockaddr *>(&from),&from_len);\n"
     "            if(got<0) break;\n"
     "            if(got>=5 && std::memcmp(in,\"NFSUB\",5)==0) { peer=from; peer_ns=now; }\n"
     "        }\n"
     "        if(!peer_ns || now-peer_ns>5000000000LL) return;\n"
     "        char out[200];\n"
     "        const int n=std::snprintf(out,sizeof(out),\"NFPH1 %u %lld %lld %.4f %d %llu %llu %llu %lld\\n\",seq++,\n"
     "            static_cast<long long>(now),static_cast<long long>(period),mean,deferred?1:0,\n"
     "            static_cast<unsigned long long>(arrivals),static_cast<unsigned long long>(held),\n"
     "            static_cast<unsigned long long>(ticks),static_cast<long long>(since));\n"
     "        if(n>0) sendto(fd,out,static_cast<size_t>(n),0,reinterpret_cast<sockaddr *>(&peer),sizeof(peer));\n"
     "    }\n"
     "};\n"
     "PhaseReporter g_phase_reporter;\n"
     "}\n")

# 3. Decide, as each decoded output arrives, whether it goes straight through or is held.
swap(BASE + "mediacodec_native.cpp",
     "            auto discarded=self->display_queue_.push(event);\n"
     "            if(discarded) self->display_discarded_.push_back(*discarded);\n"
     "        } else self->available_output_events_.push_back(event);\n",
     "            // Two-phase latch. An output goes straight to the Surface (as with\n"
     "            // pacing off) unless outputs have been arriving close to the XR\n"
     "            // poll; then one landing in the half refresh before the next poll\n"
     "            // is held and released just after that poll, so it is shown at the\n"
     "            // following one. Outputs a little early or late then fall on the\n"
     "            // same side every time instead of alternating into repeat/skip pairs.\n"
     "            bool hold=false;\n"
     "            const int64_t period=1000000000LL/(self->frame_rate_>0 ? self->frame_rate_ : 60);\n"
     "            const int64_t since=event.ready_ns-self->last_display_tick_ns_;\n"
     "            if(self->display_xr_clock_ && self->last_display_tick_ns_>0 && since>=0 && since<3*period) {\n"
     "                const double phase=std::fmod(static_cast<double>(since)/static_cast<double>(period),1.0);\n"
     "                const double angle=6.283185307179586*phase;\n"
     "                self->two_phase_cos_=0.9*self->two_phase_cos_+0.1*std::cos(angle);\n"
     "                self->two_phase_sin_=0.9*self->two_phase_sin_+0.1*std::sin(angle);\n"
     "                double mean=std::atan2(self->two_phase_sin_,self->two_phase_cos_)/6.283185307179586;\n"
     "                if(mean<0) mean+=1.0;\n"
     "                const double edge=std::min(mean,1.0-mean);\n"
     "                if(!self->two_phase_deferred_ && edge<0.22) self->two_phase_deferred_=true;\n"
     "                else if(self->two_phase_deferred_ && edge>0.28) self->two_phase_deferred_=false;\n"
     "                // Measured from the last real poll, without wrapping: when a poll runs\n"
     "                // late, an output landing after its expected time is still BEFORE it\n"
     "                // and must be held too (replay of headset traces: 18 -> 1 repeats per 5 s).\n"
     "                hold=self->two_phase_deferred_ && since>period/2;\n"
     "                g_phase_reporter.arrival(event.ready_ns,period,since,mean,self->two_phase_deferred_,hold);\n"
     "            }\n"
     "            if(hold) {\n"
     "                auto discarded=self->display_queue_.push(event);\n"
     "                if(discarded) self->display_discarded_.push_back(*discarded);\n"
     "            } else {\n"
     "                self->two_phase_last_direct_pts_us_=event.info.presentationTimeUs;\n"
     "                self->available_output_events_.push_back(event);\n"
     "            }\n"
     "        } else self->available_output_events_.push_back(event);\n")

# 4. Just after each XR poll, release the held output for the next poll.
swap(BASE + "mediacodec_native.cpp",
     "            display_selected_=display_queue_.on_frame(now,true);\n"
     "            if(display_selected_) {display_selected_->surface_time_ns=now;notify=true;}\n",
     "            // Release the newest held output; anything older, or older than an\n"
     "            // output that already went straight through, is surplus.\n"
     "            int64_t stamp=now;\n"
     "            while(auto held=display_queue_.on_frame(stamp++,true)) {\n"
     "                if(display_selected_) display_discarded_.push_back(*display_selected_);\n"
     "                display_selected_=held;\n"
     "            }\n"
     "            if(display_selected_ && display_selected_->info.presentationTimeUs<two_phase_last_direct_pts_us_) {\n"
     "                display_discarded_.push_back(*display_selected_);\n"
     "                display_selected_.reset();\n"
     "            }\n"
     "            if(display_selected_) display_selected_->surface_time_ns=now;\n"
     "            if(display_selected_ || !display_discarded_.empty()) notify=true;\n")

# 4b. Count XR polls for the timing reports.
swap(BASE + "mediacodec_native.cpp",
     "        last_display_tick_ns_=now;\n        if(timing_trace_) timing_trace_->record(FrameTimingTrace::XrPacingTick,now);\n",
     "        last_display_tick_ns_=now;\n        g_phase_reporter.ticks++;\n"
     "        if(timing_trace_) timing_trace_->record(FrameTimingTrace::XrPacingTick,now);\n")

# 5. Start from a clean state whenever pacing is switched on.
swap(BASE + "mediacodec_native.cpp",
     "        display_pacing_enabled_=true;\n        display_xr_clock_=xr_clock;\n",
     "        display_pacing_enabled_=true;\n        display_xr_clock_=xr_clock;\n"
     "        two_phase_cos_=two_phase_sin_=0.0; two_phase_deferred_=false; two_phase_last_direct_pts_us_=-1;\n")

# 6. Balanced Pacing always uses the XR clock in this build.
swap(BASE + "stream_connection.cpp",
     "    auto codec=_get_native_codec();\n    if (uploader_.is_valid()) uploader_->set_xr_pacing_tick({});\n",
     "    auto codec=_get_native_codec();\n"
     "    // Two-phase latch build: Balanced Pacing always runs on the XR clock.\n"
     "    if (enabled) { xr_clock=true; queue_capacity=2; }\n"
     "    if (uploader_.is_valid()) uploader_->set_xr_pacing_tick({});\n")

print("two-phase latch change applied")

# ---------------------------------------------------------------------------
# Direct-to-compositor video (see stream/direct_video_layer.h).
# ---------------------------------------------------------------------------
import os
import shutil

HERE = os.path.dirname(os.path.abspath(__file__))
for name in ("direct_video_layer.h", "direct_video_layer.cpp"):
    shutil.copyfile(os.path.join(HERE, "stream", name), BASE + name)

# 7. The decoder can be pointed at the compositor's surface and back.
swap(BASE + "mediacodec_native.h",
     "    void tick_xr_pacing();\n",
     "    void tick_xr_pacing();\n"
     "    // Renders decoded frames into this window instead of the app's SurfaceTexture;\n"
     "    // null switches back. Returns false if the codec could not be switched.\n"
     "    bool set_direct_output(ANativeWindow *window);\n"
     "    uint64_t direct_frames() const { return direct_frames_.load(); }\n"
     "    int direct_width() const { return width_.load(); }\n"
     "    int direct_height() const { return height_.load(); }\n")
swap(BASE + "mediacodec_native.h",
     "    ANativeWindow *window_ = nullptr;\n",
     "    ANativeWindow *window_ = nullptr;\n"
     "    std::mutex direct_mutex_;\n"
     "    std::atomic<bool> direct_output_{false};\n"
     "    std::atomic<uint64_t> direct_frames_{0};\n")
swap(BASE + "mediacodec_native.cpp",
     "void AndroidMediaCodec::tick_xr_pacing() {\n",
     "bool AndroidMediaCodec::set_direct_output(ANativeWindow *window) {\n"
     "    std::lock_guard<std::mutex> lock(direct_mutex_);\n"
     "    if(!codec_ || !started_.load() || !external_surface_output_ || !window_) return false;\n"
     "    if(!window && !direct_output_.load()) return true;\n"
     "    const media_status_t status=AMediaCodec_setOutputSurface(codec_,window ? window : window_);\n"
     "    if(status!=AMEDIA_OK) {\n"
     "        NF_LOGE(\"AndroidMediaCodec\", \"setOutputSurface failed: %d\", status);\n"
     "        return false;\n"
     "    }\n"
     "    direct_output_.store(window!=nullptr);\n"
     "    return true;\n"
     "}\n\n"
     "void AndroidMediaCodec::tick_xr_pacing() {\n")
# The codec must not be switched while it is being torn down.
swap(BASE + "mediacodec_native.cpp",
     "    if (codec_) {\n        if (was_started) {\n            AMediaCodec_stop(codec_);\n",
     "    std::lock_guard<std::mutex> direct_lock(direct_mutex_);\n"
     "    direct_output_.store(false);\n"
     "    if (codec_) {\n        if (was_started) {\n            AMediaCodec_stop(codec_);\n")
# In direct mode nothing is held back and no surface timestamp is requested.
swap(BASE + "mediacodec_native.cpp",
     "                hold=self->two_phase_deferred_ && since>period/2;\n",
     "                hold=self->two_phase_deferred_ && since>period/2 && !self->direct_output_.load();\n")
swap(BASE + "mediacodec_native.cpp",
     "        media_status_t status = pending_output_.surface_time_ns\n"
     "            ? AMediaCodec_releaseOutputBufferAtTime(codec_,pending_output_.index,pending_output_.surface_time_ns)\n"
     "            : AMediaCodec_releaseOutputBuffer(codec_,pending_output_.index,true);\n",
     "        const bool direct=direct_output_.load();\n"
     "        media_status_t status = (pending_output_.surface_time_ns && !direct)\n"
     "            ? AMediaCodec_releaseOutputBufferAtTime(codec_,pending_output_.index,pending_output_.surface_time_ns)\n"
     "            : AMediaCodec_releaseOutputBuffer(codec_,pending_output_.index,true);\n"
     "        if(direct && status==AMEDIA_OK) direct_frames_.fetch_add(1);\n")

# 8. Run-time switch and status in the timing reports: NFDIRECT0 / NFDIRECT1.
swap(BASE + "mediacodec_native.cpp",
     '#include "mediacodec_native.h"\nnamespace {\n',
     '#include "mediacodec_native.h"\n#include "direct_video_layer.h"\nnamespace {\n')
swap(BASE + "mediacodec_native.cpp",
     '            if(got>=5 && std::memcmp(in,"NFSUB",5)==0) { peer=from; peer_ns=now; }\n',
     '            if(got>=5 && std::memcmp(in,"NFSUB",5)==0) { peer=from; peer_ns=now; }\n'
     '            if(got>=9 && std::memcmp(in,"NFDIRECT",8)==0) godot::DirectVideoLayer::wanted.store(in[8]!=\'0\');\n'
     '            if(got>=7 && std::memcmp(in,"NFFLIP",6)==0 && in[6]>=\'0\' && in[6]<=\'3\') godot::DirectVideoLayer::flip_mode.store(in[6]-\'0\');\n')
swap(BASE + "mediacodec_native.cpp",
     '"NFPH1 %u %lld %lld %.4f %d %llu %llu %llu %lld\\n",seq++,\n',
     '"NFPH1 %u %lld %lld %.4f %d %llu %llu %llu %lld %d %d %d\\n",seq++,\n')
swap(BASE + "mediacodec_native.cpp",
     "            static_cast<unsigned long long>(ticks),static_cast<long long>(since));\n",
     "            static_cast<unsigned long long>(ticks),static_cast<long long>(since),\n"
     "            godot::DirectVideoLayer::engaged_now.load(),godot::DirectVideoLayer::reason.load(),\n"
     "            godot::DirectVideoLayer::detail.load());\n")

# 9. Balanced Pacing on = direct video where possible.
swap(BASE + "stream_connection.cpp",
     "    const bool ready=codec ? codec->configure_display_pacing(enabled,queue_capacity,xr_clock) : !enabled;\n",
     "    const bool ready=codec ? codec->configure_display_pacing(enabled,queue_capacity,xr_clock) : !enabled;\n"
     "    DirectVideoLayer::attach((ready && enabled && xr_clock) ? codec : nullptr);\n")
swap(BASE + "stream_connection.cpp",
     '#include "video/mediacodec_native.h"\n',
     '#include "video/mediacodec_native.h"\n#include "video/direct_video_layer.h"\n')

# 10. Register the layer class.
swap("addons/nightfall-stream/src/register_types.cpp",
     '#ifdef __ANDROID__\n#include "video/pyrowave_decoder.h"\n#endif\n',
     '#ifdef __ANDROID__\n#include "video/pyrowave_decoder.h"\n#include "video/direct_video_layer.h"\n#endif\n')
swap("addons/nightfall-stream/src/register_types.cpp",
     "    GDREGISTER_CLASS(StreamConnection);\n",
     "    GDREGISTER_CLASS(StreamConnection);\n#ifdef __ANDROID__\n"
     "    DirectVideoLayer::install();\n#endif\n")
swap("addons/nightfall-stream/src/register_types.cpp",
     "        pyrowave_warmup_device();\n        return;\n",
     "        pyrowave_warmup_device();\n"
     "        GDREGISTER_CLASS(DirectVideoLayer);\n"
     "        DirectVideoLayer::preinstall();\n"
     "        return;\n")
print("Direct-to-compositor change applied.")

# 11. Direct video: the same two-phase rule, measured against the moment the headset's
# compositor picks the frame (about 0.32 of a refresh after the app's poll on Quest 3,
# found by sweeping arrivals through the refresh and marking judder) instead of the poll.
swap(BASE + "mediacodec_native.cpp",
     "struct PhaseReporter {\n",
     "// Where in the refresh (thousandths, after the app's poll) the compositor picks a direct frame.\n"
     "std::atomic<int> g_pick_permille{320};\n"
     "struct PhaseReporter {\n")
swap(BASE + "mediacodec_native.cpp",
     "                const double edge=std::min(mean,1.0-mean);\n",
     "                const bool direct=self->direct_output_.load();\n"
     "                const double pick=direct ? g_pick_permille.load()/1000.0 : 0.0;\n"
     "                double from_pick=mean-pick;\n"
     "                if(from_pick<0) from_pick+=1.0;\n"
     "                const double edge=std::min(from_pick,1.0-from_pick);\n")
swap(BASE + "mediacodec_native.cpp",
     "                hold=self->two_phase_deferred_ && since>period/2 && !self->direct_output_.load();\n",
     "                // With direct video the same holds for the compositor's pick: an output landing\n"
     "                // in the half refresh before it waits for the next poll, and so for the next pick.\n"
     "                int64_t since_pick=since-static_cast<int64_t>(pick*static_cast<double>(period));\n"
     "                if(since_pick<0) since_pick+=period;\n"
     "                hold=self->two_phase_deferred_ && since_pick>period/2;\n")
swap(BASE + "mediacodec_native.cpp",
     "            if(got>=7 && std::memcmp(in,\"NFFLIP\",6)==0",
     "            if(got>=9 && std::memcmp(in,\"NFPICK\",6)==0 && in[6]>='0' && in[6]<='9' && in[7]>='0' && in[7]<='9' && in[8]>='0' && in[8]<='9')\n"
     "                g_pick_permille.store((in[6]-'0')*100+(in[7]-'0')*10+(in[8]-'0'));\n"
     "            if(got>=7 && std::memcmp(in,\"NFFLIP\",6)==0")
print("Direct two-phase rule applied.")

# ---------------------------------------------------------------------------
# 12. Adaptive pacing. With nothing late, outputs still go straight through
# (no added delay). When a second output arrives before the poll has shown the
# first, which happens right after a stall when late frames come in bunched,
# it is queued instead of overwriting the first. The queue is shown one output
# per poll, so the bunched frames play in order instead of one being skipped.
# A queued output also fills the next poll that would otherwise repeat a frame.
# It drains back to no delay: with two queued, one is skipped every third poll;
# with one queued for half a second, it is shown and the queue closes. At most
# two outputs (two refreshes) are ever queued.
# On by default; NightfallStream.set_adaptive_pacing(false) or NFADAPT0 over the
# timing socket switch it off (then the build behaves exactly like build 13).
# ---------------------------------------------------------------------------
swap(BASE + "mediacodec_native.h",
     "    bool two_phase_deferred_ = false;\n",
     "    bool two_phase_deferred_ = false;\n"
     "    std::deque<OutputEvent> adaptive_fifo_;\n"
     "    int adaptive_direct_since_tick_ = 0;\n"
     "    bool adaptive_held_since_tick_ = false;\n"
     "    int adaptive_ticks_ = 0;\n"
     "    bool adaptive_open_ = false;\n")
swap(BASE + "mediacodec_native.h",
     "class AndroidMediaCodec",
     "extern std::atomic<bool> g_nf_adaptive_pacing;\n"
     "struct AdaptivePacingStats { std::atomic<uint64_t> queued{0}, absorbed{0}, skipped{0}; };\n"
     "extern AdaptivePacingStats g_nf_adaptive_stats;\n"
     "class AndroidMediaCodec")
swap(BASE + "mediacodec_native.cpp",
     "// Where in the refresh (thousandths, after the app's poll) the compositor picks a direct frame.\n",
     "}\n"
     "namespace godot { std::atomic<bool> g_nf_adaptive_pacing{true}; AdaptivePacingStats g_nf_adaptive_stats; }\n"
     "namespace {\n"
     "// Where in the refresh (thousandths, after the app's poll) the compositor picks a direct frame.\n")
swap(BASE + "mediacodec_native.cpp",
     '            if(got>=9 && std::memcmp(in,"NFDIRECT",8)==0)',
     '            if(got>=8 && std::memcmp(in,"NFADAPT",7)==0) godot::g_nf_adaptive_pacing.store(in[7]!=\'0\');\n'
     '            if(got>=9 && std::memcmp(in,"NFDIRECT",8)==0)')
# Arrival: queue instead of overwriting an output the poll has not shown yet.
swap(BASE + "mediacodec_native.cpp",
     "            if(hold) {\n"
     "                auto discarded=self->display_queue_.push(event);\n"
     "                if(discarded) self->display_discarded_.push_back(*discarded);\n"
     "            } else {\n",
     "            const bool adaptive=g_nf_adaptive_pacing.load() && self->display_xr_clock_ && !self->direct_output_.load();\n"
     "            if(!adaptive && self->adaptive_open_) {\n"
     "                // Switched off: hand anything queued back as surplus.\n"
     "                for(auto &queued:self->adaptive_fifo_) self->display_discarded_.push_back(queued);\n"
     "                self->adaptive_fifo_.clear(); self->adaptive_open_=false; self->adaptive_ticks_=0;\n"
     "            }\n"
     "            if(adaptive && (self->adaptive_open_ || self->adaptive_direct_since_tick_>0 || self->adaptive_held_since_tick_)) {\n"
     "                // A second output before the poll: queue it (and everything after it\n"
     "                // while the queue is open) instead of overwriting the first.\n"
     "                self->adaptive_open_=true;\n"
     "                self->adaptive_fifo_.push_back(event);\n"
     "                g_nf_adaptive_stats.queued++;\n"
     "                while(self->adaptive_fifo_.size()>2) {\n"
     "                    self->display_discarded_.push_back(self->adaptive_fifo_.front());\n"
     "                    self->adaptive_fifo_.pop_front();\n"
     "                    g_nf_adaptive_stats.skipped++;\n"
     "                }\n"
     "            } else if(hold) {\n"
     "                self->adaptive_held_since_tick_=true;\n"
     "                auto discarded=self->display_queue_.push(event);\n"
     "                if(discarded) self->display_discarded_.push_back(*discarded);\n"
     "            } else {\n"
     "                self->adaptive_direct_since_tick_++;\n")
# Poll: show the oldest queued output when nothing held is due.
swap(BASE + "mediacodec_native.cpp",
     "            if(display_selected_) display_selected_->surface_time_ns=now;\n"
     "            if(display_selected_ || !display_discarded_.empty()) notify=true;\n",
     "            if(!display_selected_ && adaptive_open_) {\n"
     "                if(adaptive_fifo_.empty()) {\n"
     "                    // The source was late and the queued output covered it: back to no\n"
     "                    // delay without skipping anything.\n"
     "                    g_nf_adaptive_stats.absorbed++;\n"
     "                    adaptive_open_=false; adaptive_ticks_=0;\n"
     "                } else {\n"
     "                    adaptive_ticks_++;\n"
     "                    if(adaptive_fifo_.size()>=2 && adaptive_ticks_%3==0) {\n"
     "                        // Two behind: skip one now and then to come back quickly.\n"
     "                        display_discarded_.push_back(adaptive_fifo_.front());\n"
     "                        adaptive_fifo_.pop_front();\n"
     "                        g_nf_adaptive_stats.skipped++;\n"
     "                    }\n"
     "                    display_selected_=adaptive_fifo_.front();\n"
     "                    adaptive_fifo_.pop_front();\n"
     "                    if(adaptive_ticks_>=36) {\n"
     "                        // Still behind after half a second: close; the next output\n"
     "                        // replaces this one, which takes back the last refresh of delay.\n"
     "                        for(auto &queued:adaptive_fifo_) display_discarded_.push_back(queued);\n"
     "                        adaptive_fifo_.clear();\n"
     "                        g_nf_adaptive_stats.skipped++;\n"
     "                        adaptive_open_=false; adaptive_ticks_=0;\n"
     "                    }\n"
     "                }\n"
     "            }\n"
     "            adaptive_direct_since_tick_=0; adaptive_held_since_tick_=false;\n"
     "            if(display_selected_) display_selected_->surface_time_ns=now;\n"
     "            if(display_selected_ || !display_discarded_.empty()) notify=true;\n")
swap(BASE + "mediacodec_native.cpp",
     "        two_phase_cos_=two_phase_sin_=0.0; two_phase_deferred_=false; two_phase_last_direct_pts_us_=-1;\n",
     "        two_phase_cos_=two_phase_sin_=0.0; two_phase_deferred_=false; two_phase_last_direct_pts_us_=-1;\n"
     "        adaptive_fifo_.clear(); adaptive_direct_since_tick_=0; adaptive_held_since_tick_=false; adaptive_ticks_=0; adaptive_open_=false;\n")
# Anything still queued when pacing switches off is surplus.
swap(BASE + "mediacodec_native.cpp",
     "void AndroidMediaCodec::_disable_display_pacing_locked() {\n",
     "void AndroidMediaCodec::_disable_display_pacing_locked() {\n"
     "    for(auto &queued:adaptive_fifo_) display_discarded_.push_back(queued);\n"
     "    adaptive_fifo_.clear(); adaptive_ticks_=0; adaptive_open_=false;\n")
# Counters in the timing reports (appended fields: queued absorbed skipped on/off).
swap(BASE + "mediacodec_native.cpp",
     '"NFPH1 %u %lld %lld %.4f %d %llu %llu %llu %lld %d %d %d\\n",seq++,\n',
     '"NFPH1 %u %lld %lld %.4f %d %llu %llu %llu %lld %d %d %d %llu %llu %llu %d\\n",seq++,\n')
swap(BASE + "mediacodec_native.cpp",
     "            godot::DirectVideoLayer::detail.load());\n",
     "            godot::DirectVideoLayer::detail.load(),\n"
     "            static_cast<unsigned long long>(godot::g_nf_adaptive_stats.queued.load()),\n"
     "            static_cast<unsigned long long>(godot::g_nf_adaptive_stats.absorbed.load()),\n"
     "            static_cast<unsigned long long>(godot::g_nf_adaptive_stats.skipped.load()),\n"
     "            godot::g_nf_adaptive_pacing.load()?1:0);\n")
# Script access: NightfallStream.set_adaptive_pacing(bool) / get_adaptive_pacing_stats().
swap("addons/nightfall-stream/src/nightfall_stream.cpp",
     '#include "nf_log.h"\n',
     '#include "nf_log.h"\n#ifdef __ANDROID__\n#include "video/mediacodec_native.h"\n#endif\n')
swap("addons/nightfall-stream/src/nightfall_stream.h",
     "    bool is_display_pacing_active();\n",
     "    bool is_display_pacing_active();\n"
     "    void set_adaptive_pacing(bool enabled);\n"
     "    Dictionary get_adaptive_pacing_stats();\n")
swap("addons/nightfall-stream/src/nightfall_stream.cpp",
     "bool NightfallStream::is_display_pacing_active() {\n",
     "void NightfallStream::set_adaptive_pacing(bool enabled) {\n"
     "#ifdef __ANDROID__\n"
     "    g_nf_adaptive_pacing.store(enabled);\n"
     "#endif\n"
     "}\n\n"
     "Dictionary NightfallStream::get_adaptive_pacing_stats() {\n"
     "    Dictionary result;\n"
     "#ifdef __ANDROID__\n"
     "    result[\"enabled\"]=g_nf_adaptive_pacing.load();\n"
     "    result[\"queued\"]=static_cast<int64_t>(g_nf_adaptive_stats.queued.load());\n"
     "    result[\"absorbed\"]=static_cast<int64_t>(g_nf_adaptive_stats.absorbed.load());\n"
     "    result[\"skipped\"]=static_cast<int64_t>(g_nf_adaptive_stats.skipped.load());\n"
     "#endif\n"
     "    return result;\n"
     "}\n\n"
     "bool NightfallStream::is_display_pacing_active() {\n")
swap("addons/nightfall-stream/src/nightfall_stream.cpp",
     "    ClassDB::bind_method(D_METHOD(\"is_display_pacing_active\"), &NightfallStream::is_display_pacing_active);\n",
     "    ClassDB::bind_method(D_METHOD(\"is_display_pacing_active\"), &NightfallStream::is_display_pacing_active);\n"
     "    ClassDB::bind_method(D_METHOD(\"set_adaptive_pacing\", \"enabled\"), &NightfallStream::set_adaptive_pacing);\n"
     "    ClassDB::bind_method(D_METHOD(\"get_adaptive_pacing_stats\"), &NightfallStream::get_adaptive_pacing_stats);\n")
print("Adaptive pacing applied.")
