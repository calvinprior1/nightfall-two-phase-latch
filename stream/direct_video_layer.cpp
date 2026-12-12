#ifdef __ANDROID__
#include "direct_video_layer.h"
#include "mediacodec_native.h"
#include "nf_log.h"

#include <godot_cpp/classes/class_db_singleton.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/main_loop.hpp>
#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/classes/open_xrapi_extension.hpp>
#include <godot_cpp/classes/scene_tree.hpp>
#include <godot_cpp/classes/xr_server.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/quaternion.hpp>
#include <godot_cpp/variant/transform3d.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <jni.h>
#include <cstring>

extern JavaVM *nightfall_get_jvm();

namespace {
// The few OpenXR definitions needed, laid out exactly as in openxr.h (this
// library is not built against the OpenXR headers).
constexpr int32_t XR_TYPE_SWAPCHAIN_CREATE_INFO_ = 9;
constexpr int32_t XR_TYPE_COMPOSITION_LAYER_QUAD_ = 36;
constexpr int32_t XR_TYPE_COMPOSITION_LAYER_CYLINDER_KHR_ = 1000017000;
constexpr uint64_t XR_SWAPCHAIN_USAGE_COLOR_ATTACHMENT_BIT_ = 0x00000001;
constexpr uint64_t XR_SWAPCHAIN_USAGE_SAMPLED_BIT_ = 0x00000020;
constexpr uint64_t XR_SWAPCHAIN_USAGE_MUTABLE_FORMAT_BIT_ = 0x00000040;
constexpr int32_t XR_EYE_VISIBILITY_BOTH_ = 0;
constexpr int32_t XR_TYPE_COMPOSITION_LAYER_IMAGE_LAYOUT_FB_ = 1000040000;
constexpr uint64_t XR_COMPOSITION_LAYER_IMAGE_LAYOUT_VERTICAL_FLIP_BIT_FB_ = 0x00000001;

struct XrCompositionLayerImageLayoutFB_ {
    int32_t type;
    const void *next;
    uint64_t flags;
};
static_assert(sizeof(XrCompositionLayerImageLayoutFB_) == 24, "XrCompositionLayerImageLayoutFB layout");

// Written by the engine when OpenXR is initialised.
bool g_image_layout_enabled = false;

struct XrSwapchainCreateInfo_ {
    int32_t type;
    const void *next;
    uint64_t createFlags;
    uint64_t usageFlags;
    int64_t format;
    uint32_t sampleCount;
    uint32_t width;
    uint32_t height;
    uint32_t faceCount;
    uint32_t arraySize;
    uint32_t mipCount;
};
struct XrSwapchainSubImage_ {
    void *swapchain;
    int32_t x, y, width, height;
    uint32_t imageArrayIndex;
};
struct XrPosef_ {
    float qx, qy, qz, qw;
    float px, py, pz;
};
struct XrCompositionLayerQuad_ {
    int32_t type;
    const void *next;
    uint64_t layerFlags;
    void *space;
    int32_t eyeVisibility;
    XrSwapchainSubImage_ subImage;
    XrPosef_ pose;
    float sizeWidth, sizeHeight;
};
struct XrCompositionLayerCylinderKHR_ {
    int32_t type;
    const void *next;
    uint64_t layerFlags;
    void *space;
    int32_t eyeVisibility;
    XrSwapchainSubImage_ subImage;
    XrPosef_ pose;
    float radius;
    float centralAngle;
    float aspectRatio;
};
static_assert(sizeof(XrSwapchainCreateInfo_) == 64, "XrSwapchainCreateInfo layout");
static_assert(sizeof(XrSwapchainSubImage_) == 32, "XrSwapchainSubImage layout");
static_assert(sizeof(XrCompositionLayerQuad_) == 112, "XrCompositionLayerQuad layout");
static_assert(sizeof(XrCompositionLayerCylinderKHR_) == 112, "XrCompositionLayerCylinderKHR layout");

using PfnCreateSurfaceSwapchain = int32_t (*)(void *session, const XrSwapchainCreateInfo_ *info, void **swapchain, jobject *surface);
using PfnDestroySwapchain = int32_t (*)(void *swapchain);

godot::DirectVideoLayer *g_layer = nullptr;
} // namespace

namespace godot {

std::atomic<bool> DirectVideoLayer::wanted{ false }; // off unless switched on with NFDIRECT1: it juddered in play
std::atomic<int> DirectVideoLayer::engaged_now{ 0 };
std::atomic<int> DirectVideoLayer::reason{ 1 };
std::atomic<int> DirectVideoLayer::detail{ 0 };
std::atomic<int> DirectVideoLayer::flip_mode{ -1 };

Dictionary DirectVideoLayer::_get_requested_extensions() {
    Dictionary wanted_extensions;
    wanted_extensions["XR_FB_composition_layer_image_layout"] = reinterpret_cast<uint64_t>(&g_image_layout_enabled);
    return wanted_extensions;
}

void DirectVideoLayer::preinstall() {
    if (g_layer != nullptr) {
        return;
    }
    ClassDBSingleton *classes = ClassDBSingleton::get_singleton();
    if (classes == nullptr || !classes->class_exists("DirectVideoLayer") || !classes->class_exists("OpenXRAPIExtension")) {
        reason.store(2);
        return;
    }
    g_layer = memnew(DirectVideoLayer);
    g_layer->register_extension_wrapper();
}

void DirectVideoLayer::install() {
    // Godot only accepts composition layer providers before the XR session starts,
    // so this runs once while the library is being initialised.
    if (g_layer == nullptr || g_layer->provider_registered_) {
        if (g_layer == nullptr) {
            NF_LOGE("DirectVideo", "Not available with this engine build; using the normal video path");
        }
        return;
    }
    Ref<OpenXRAPIExtension> api = g_layer->get_openxr_api();
    if (api.is_null()) {
        reason.store(3);
        NF_LOGE("DirectVideo", "OpenXR is not available; using the normal video path");
        return;
    }
    api->register_composition_layer_provider(g_layer);
    g_layer->provider_registered_ = true;
    reason.store(22); // installed, no stream has asked for it yet
    NF_LOG("DirectVideo", "Installed as a composition layer provider (image layout extension: %d)", g_image_layout_enabled ? 1 : 0);
}

void DirectVideoLayer::attach(const std::shared_ptr<AndroidMediaCodec> &codec) {
    if (g_layer == nullptr || !g_layer->provider_registered_) {
        return;
    }
    if (g_layer->engaged_) {
        auto previous = g_layer->codec_.lock();
        g_layer->disengage(previous.get(), "stream settings changed");
    }
    g_layer->codec_ = codec;
    g_layer->retry_at_frame_ = 0;
    reason.store(codec ? 20 : 21);
}

bool DirectVideoLayer::resolve_functions(const Ref<OpenXRAPIExtension> &api) {
    if (pfn_create_ != nullptr && pfn_destroy_ != nullptr) {
        return true;
    }
    pfn_create_ = reinterpret_cast<void *>(api->get_instance_proc_addr("xrCreateSwapchainAndroidSurfaceKHR"));
    pfn_destroy_ = reinterpret_cast<void *>(api->get_instance_proc_addr("xrDestroySwapchain"));
    if (pfn_create_ == nullptr || pfn_destroy_ == nullptr) {
        pfn_create_ = nullptr;
        pfn_destroy_ = nullptr;
        return false;
    }
    return true;
}

void DirectVideoLayer::disengage(AndroidMediaCodec *codec, const char *why) {
    if (!engaged_) {
        return;
    }
    if (codec != nullptr) {
        codec->set_direct_output(nullptr);
    }
    engaged_ = false;
    engaged_now.store(0);
    NF_LOG("DirectVideo", "Back to the normal video path: %s", why);
}

void DirectVideoLayer::drop_swapchain(bool destroy) {
    if (window_ != nullptr) {
        ANativeWindow_release(window_);
        window_ = nullptr;
    }
    if (swapchain_ != nullptr && destroy) {
        // It may have been submitted last frame: destroy it a few frames from now.
        if (retired_swapchain_ != nullptr && pfn_destroy_ != nullptr) {
            reinterpret_cast<PfnDestroySwapchain>(pfn_destroy_)(retired_swapchain_);
        }
        retired_swapchain_ = swapchain_;
        retire_at_frame_ = frame_ + 6;
    }
    swapchain_ = nullptr;
    swapchain_width_ = 0;
    swapchain_height_ = 0;
}

bool DirectVideoLayer::ensure_swapchain(uint64_t session, int width, int height) {
    if (swapchain_ != nullptr && window_ != nullptr && session == session_ && width == swapchain_width_ && height == swapchain_height_) {
        return true;
    }
    if (swapchain_ != nullptr) {
        // A new XR session invalidates the old handle; a new size needs a new swapchain.
        drop_swapchain(session == session_);
        if (session != session_) {
            retired_swapchain_ = nullptr;
        }
    }
    if (retired_swapchain_ != nullptr) {
        return false; // wait until the old one has been destroyed (see step())
    }
    XrSwapchainCreateInfo_ info{};
    info.type = XR_TYPE_SWAPCHAIN_CREATE_INFO_;
    info.usageFlags = XR_SWAPCHAIN_USAGE_SAMPLED_BIT_ | XR_SWAPCHAIN_USAGE_COLOR_ATTACHMENT_BIT_ | XR_SWAPCHAIN_USAGE_MUTABLE_FORMAT_BIT_;
    info.width = static_cast<uint32_t>(width);
    info.height = static_cast<uint32_t>(height);
    void *swapchain = nullptr;
    jobject surface = nullptr;
    const int32_t result = reinterpret_cast<PfnCreateSurfaceSwapchain>(pfn_create_)(reinterpret_cast<void *>(session), &info, &swapchain, &surface);
    if (result < 0 || swapchain == nullptr || surface == nullptr) {
        NF_LOGE("DirectVideo", "xrCreateSwapchainAndroidSurfaceKHR failed: %d", result);
        reason.store(14);
        detail.store(result);
        return false;
    }
    JavaVM *vm = nightfall_get_jvm();
    JNIEnv *env = nullptr;
    if (vm == nullptr || (vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK && vm->AttachCurrentThread(&env, nullptr) != JNI_OK) || env == nullptr) {
        NF_LOGE("DirectVideo", "No Java environment on this thread");
        reason.store(15);
        reinterpret_cast<PfnDestroySwapchain>(pfn_destroy_)(swapchain);
        return false;
    }
    ANativeWindow *window = ANativeWindow_fromSurface(env, surface);
    if (window == nullptr) {
        NF_LOGE("DirectVideo", "The compositor's surface could not be opened");
        reason.store(16);
        reinterpret_cast<PfnDestroySwapchain>(pfn_destroy_)(swapchain);
        return false;
    }
    session_ = session;
    swapchain_ = swapchain;
    window_ = window;
    swapchain_width_ = width;
    swapchain_height_ = height;
    NF_LOG("DirectVideo", "Created a %dx%d compositor surface", width, height);
    return true;
}

bool DirectVideoLayer::fetch_geometry() {
    SceneTree *tree = Object::cast_to<SceneTree>(Engine::get_singleton()->get_main_loop());
    Node *main = tree != nullptr ? tree->get_current_scene() : nullptr;
    if (main == nullptr) {
        reason.store(8);
        return false;
    }
    const Variant manager_value = main->get("native_xr_renderer");
    const Variant screen = main->get("primary_screen");
    // A freed object is still an OBJECT variant; its text form is the safe way to tell.
    if (manager_value.get_type() != Variant::OBJECT || screen.get_type() != Variant::OBJECT ||
            manager_value.stringify().begins_with("<Freed") || screen.stringify().begins_with("<Freed")) {
        reason.store(9);
        detail.store(int(manager_value.get_type()) * 100 + int(screen.get_type()));
        return false;
    }
    Object *manager = manager_value;
    Object *screen_object = screen;
    if (manager == nullptr || screen_object == nullptr || !bool(manager->get("active")) || !manager->has_method("_layer_geometry")) {
        reason.store(10);
        detail.store((manager == nullptr ? 1 : 0) + (screen_object == nullptr ? 2 : 0));
        return false;
    }
    const Variant result = manager->call("_layer_geometry", screen);
    if (result.get_type() != Variant::DICTIONARY) {
        reason.store(11);
        detail.store(int(result.get_type()));
        return false;
    }
    const Dictionary geometry = result;
    const int curvature = int(geometry.get("curvature", 0));
    if (curvature >= 3) {
        reason.store(12);
        return false; // sphere screens are not supported here
    }
    Transform3D transform = geometry.get("transform", Transform3D());
    XRServer *xr_server = XRServer::get_singleton();
    if (xr_server != nullptr) {
        transform = xr_server->get_reference_frame().inverse() * transform;
    }
    Quaternion rotation(transform.basis.orthonormalized());
    if (rotation.length_squared() < 0.000001f) {
        rotation = Quaternion();
    }
    pose_[0] = float(rotation.x);
    pose_[1] = float(rotation.y);
    pose_[2] = float(rotation.z);
    pose_[3] = float(rotation.w);
    pose_[4] = float(transform.origin.x);
    pose_[5] = float(transform.origin.y);
    pose_[6] = float(transform.origin.z);
    width_m_ = float(double(geometry.get("width", 1.0)));
    height_m_ = float(double(geometry.get("height", 1.0)));
    radius_ = float(double(geometry.get("radius", 1.0)));
    central_angle_ = float(double(geometry.get("central_angle", 0.0)));
    curved_ = curvature > 0;
    sort_order_ = int(geometry.get("sort_order", 1));
    if (!(width_m_ > 0.0f && height_m_ > 0.0f)) {
        reason.store(13);
        return false;
    }
    return true;
}

bool DirectVideoLayer::step() {
    ++frame_;
    if (codec_.expired() && !engaged_ && retired_swapchain_ == nullptr) {
        return false; // nothing streaming: stay out of the way
    }
    if (retired_swapchain_ != nullptr && pfn_destroy_ != nullptr && frame_ >= retire_at_frame_) {
        reinterpret_cast<PfnDestroySwapchain>(pfn_destroy_)(retired_swapchain_);
        retired_swapchain_ = nullptr;
    }
    std::shared_ptr<AndroidMediaCodec> codec = codec_.lock();
    if (!codec) {
        disengage(nullptr, "the stream ended");
        reason.store(5);
        return false;
    }
    if (!wanted.load()) {
        disengage(codec.get(), "switched off");
        reason.store(6);
        return false;
    }
    Ref<OpenXRAPIExtension> api = get_openxr_api();
    if (api.is_null()) {
        disengage(codec.get(), "OpenXR is not running");
        reason.store(3);
        return false;
    }
    if (!resolve_functions(api)) {
        disengage(codec.get(), "no surface swapchains on this runtime");
        reason.store(4);
        return false;
    }
    const uint64_t session = api->get_session();
    space_ = api->get_play_space();
    if (session == 0 || space_ == 0) {
        disengage(codec.get(), "no XR session");
        reason.store(7);
        return false;
    }
    if (engaged_ && session != session_) {
        disengage(codec.get(), "the XR session was recreated");
    }
    if (!fetch_geometry()) {
        disengage(codec.get(), "the screen is not a plain flat or curved 2D screen");
        return false;
    }
    const int width = codec->direct_width();
    const int height = codec->direct_height();
    if (width <= 0 || height <= 0) {
        disengage(codec.get(), "unknown video size");
        reason.store(17);
        detail.store(width * 10000 + height);
        return false;
    }
    if (engaged_ && (width != swapchain_width_ || height != swapchain_height_)) {
        disengage(codec.get(), "the video size changed");
    }
    if (!engaged_) {
        if (frame_ < retry_at_frame_) {
            return false;
        }
        if (!ensure_swapchain(session, width, height)) {
            retry_at_frame_ = frame_ + 30;
            return false;
        }
        if (!codec->set_direct_output(window_)) {
            retry_at_frame_ = frame_ + 300;
            reason.store(18);
            return false;
        }
        engaged_ = true;
        engaged_now.store(1);
        show_after_ = codec->direct_frames() + 2;
        NF_LOG("DirectVideo", "Decoder now renders straight to the compositor (%dx%d)", width, height);
    }
    const bool showing = codec->direct_frames() >= show_after_;
    reason.store(showing ? 0 : 19);
    return showing;
}

int32_t DirectVideoLayer::_get_composition_layer_count() {
    return step() ? 1 : 0;
}

uint64_t DirectVideoLayer::_get_composition_layer(int32_t p_index) {
    if (p_index != 0 || !engaged_ || swapchain_ == nullptr) {
        return 0;
    }
    // A decoder surface arrives upside down on this runtime; turn it the right way up.
    int flip = flip_mode.load();
    if (flip < 0) {
        flip = g_image_layout_enabled ? 1 : 2;
    }
    detail.store((g_image_layout_enabled ? 10 : 0) + flip);
    XrSwapchainSubImage_ image{};
    image.swapchain = swapchain_;
    image.width = swapchain_width_;
    image.height = swapchain_height_;
    if (flip == 2) {
        image.y = swapchain_height_;
        image.height = -swapchain_height_;
    }
    XrPosef_ pose{ pose_[0], pose_[1], pose_[2], pose_[3], pose_[4], pose_[5], pose_[6] };
    if (flip == 3) {
        // Rotate half a turn about the layer's own forward axis.
        pose.qx = pose_[1];
        pose.qy = -pose_[0];
        pose.qz = pose_[3];
        pose.qw = -pose_[2];
    }
    const void *chain = nullptr;
    if (flip == 1) {
        XrCompositionLayerImageLayoutFB_ *layout = reinterpret_cast<XrCompositionLayerImageLayoutFB_ *>(layout_storage_);
        layout->type = XR_TYPE_COMPOSITION_LAYER_IMAGE_LAYOUT_FB_;
        layout->next = nullptr;
        layout->flags = XR_COMPOSITION_LAYER_IMAGE_LAYOUT_VERTICAL_FLIP_BIT_FB_;
        chain = layout;
    }
    std::memset(layer_storage_, 0, sizeof(layer_storage_));
    if (curved_) {
        XrCompositionLayerCylinderKHR_ *layer = reinterpret_cast<XrCompositionLayerCylinderKHR_ *>(layer_storage_);
        layer->type = XR_TYPE_COMPOSITION_LAYER_CYLINDER_KHR_;
        layer->next = chain;
        layer->space = reinterpret_cast<void *>(space_);
        layer->eyeVisibility = XR_EYE_VISIBILITY_BOTH_;
        layer->subImage = image;
        layer->pose = pose;
        layer->radius = radius_;
        layer->centralAngle = central_angle_;
        layer->aspectRatio = width_m_ / height_m_;
    } else {
        XrCompositionLayerQuad_ *layer = reinterpret_cast<XrCompositionLayerQuad_ *>(layer_storage_);
        layer->type = XR_TYPE_COMPOSITION_LAYER_QUAD_;
        layer->next = chain;
        layer->space = reinterpret_cast<void *>(space_);
        layer->eyeVisibility = XR_EYE_VISIBILITY_BOTH_;
        layer->subImage = image;
        layer->pose = pose;
        layer->sizeWidth = width_m_;
        layer->sizeHeight = height_m_;
    }
    return reinterpret_cast<uint64_t>(layer_storage_);
}

int32_t DirectVideoLayer::_get_composition_layer_order(int32_t p_index) {
    (void)p_index;
    return sort_order_ + 2; // just above the normal video layers, which it covers
}

} // namespace godot
#endif
