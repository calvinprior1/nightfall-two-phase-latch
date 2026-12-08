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
     '#include <cmath>\n#include <algorithm>\n#include "mediacodec_native.h"\n')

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
