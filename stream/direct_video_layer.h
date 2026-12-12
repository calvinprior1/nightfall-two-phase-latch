#pragma once
// Direct-to-compositor video.
//
// Normally each decoded frame goes to a SurfaceTexture, is picked up by the app
// on its next XR frame, redrawn into the app's own swapchain and only then
// handed to the headset's compositor. Here the decoder instead renders into a
// Surface that belongs to the compositor (XR_KHR_android_surface_swapchain), and
// a quad or cylinder layer placed exactly where the screen is shows whatever the
// decoder queued last. The app's frame loop is no longer between the decoder and
// the display.
//
// Only a plain 2D picture is supported: no AI depth, HDR tone mapping, picture
// grading, bezel, chroma key or sphere screens. It is used while Balanced Pacing
// is on, and can be switched off at run time (see DirectVideoLayer::wanted).
#ifdef __ANDROID__
#include <godot_cpp/classes/open_xr_extension_wrapper_extension.hpp>
#include <godot_cpp/classes/open_xrapi_extension.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <atomic>
#include <cstdint>
#include <memory>

struct ANativeWindow;

namespace godot {

class AndroidMediaCodec;

class DirectVideoLayer : public OpenXRExtensionWrapperExtension {
    GDCLASS(DirectVideoLayer, OpenXRExtensionWrapperExtension)

public:
    // Once at the CORE initialisation level: creates the layer and asks OpenXR for
    // the optional image-layout extension (used to turn the picture the right way up).
    static void preinstall();
    // Once at the SCENE level, before the XR session runs: registers the layer provider.
    static void install();
    // How the picture is turned the right way up: -1 automatic, 0 nothing,
    // 1 image-layout extension, 2 negative image rectangle, 3 rotate the layer 180 degrees.
    static std::atomic<int> flip_mode;
    Dictionary _get_requested_extensions() override;
    // Main thread. A null codec detaches.
    static void attach(const std::shared_ptr<AndroidMediaCodec> &codec);
    // Run-time switch, settable from any thread.
    static std::atomic<bool> wanted;
    // 1 while the decoder is rendering into the compositor's surface.
    static std::atomic<int> engaged_now;
    // Why it is not engaged (0 = engaged or nothing to report), and a detail value.
    static std::atomic<int> reason;
    static std::atomic<int> detail;

    int32_t _get_composition_layer_count() override;
    uint64_t _get_composition_layer(int32_t p_index) override;
    int32_t _get_composition_layer_order(int32_t p_index) override;

protected:
    static void _bind_methods() {}

private:
    bool resolve_functions(const Ref<OpenXRAPIExtension> &api);
    bool step();
    bool fetch_geometry();
    bool ensure_swapchain(uint64_t session, int width, int height);
    void drop_swapchain(bool destroy);
    void disengage(AndroidMediaCodec *codec, const char *why);

    std::weak_ptr<AndroidMediaCodec> codec_;
    bool engaged_ = false;
    bool provider_registered_ = false;
    uint64_t frame_ = 0;
    uint64_t retry_at_frame_ = 0;
    uint64_t show_after_ = 0;
    uint64_t retire_at_frame_ = 0;

    void *pfn_create_ = nullptr;
    void *pfn_destroy_ = nullptr;
    uint64_t session_ = 0;
    void *swapchain_ = nullptr;
    void *retired_swapchain_ = nullptr;
    ANativeWindow *window_ = nullptr;
    int swapchain_width_ = 0;
    int swapchain_height_ = 0;

    // Geometry of the primary screen, refreshed every XR frame.
    float pose_[7] = { 0, 0, 0, 1, 0, 0, 0 }; // orientation xyzw, position xyz
    float width_m_ = 1.0f;
    float height_m_ = 1.0f;
    float radius_ = 1.0f;
    float central_angle_ = 0.0f;
    bool curved_ = false;
    int sort_order_ = 1;
    uint64_t space_ = 0;

    alignas(8) unsigned char layer_storage_[160] = {};
    alignas(8) unsigned char layout_storage_[32] = {};
};

} // namespace godot
#endif
