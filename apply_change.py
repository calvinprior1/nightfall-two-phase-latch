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
