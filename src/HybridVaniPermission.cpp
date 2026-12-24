// VaniPermission — desktop (Windows/Linux) implementation.
//
// Neither platform has a user-facing microphone permission prompt at this
// layer: Linux has no permission model for ALSA/PulseAudio clients, and the
// Windows privacy toggle is enforced at device-open time (surfaced as a
// startCapture error by VaniAudio). Both therefore report `granted`.

#include "vani_permission.native.g.h"

#include "dart_api_dl.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <shellapi.h>
#endif

namespace {

void postStatus(int64_t dartPort, MicPermissionStatus status) {
    Dart_CObject obj;
    obj.type = Dart_CObject_kInt64;
    obj.value.as_int64 = (int64_t)status;
    Dart_PostCObject_DL(dartPort, &obj);
}

void postNull(int64_t dartPort) {
    Dart_CObject obj;
    obj.type = Dart_CObject_kNull;
    Dart_PostCObject_DL(dartPort, &obj);
}

class VaniPermissionDesktopImpl final : public HybridVaniPermission {
public:
    void checkPermission(NitroError* /*_nitro_err*/, int64_t dartPort) override {
        postStatus(dartPort, NITRO_VANI_PERMISSION_MICPERMISSIONSTATUS_GRANTED);
    }

    void requestPermission(NitroError* /*_nitro_err*/, int64_t dartPort) override {
        postStatus(dartPort, NITRO_VANI_PERMISSION_MICPERMISSIONSTATUS_GRANTED);
    }

    MicPermissionStatus get_currentPermissionStatus() const override {
        return NITRO_VANI_PERMISSION_MICPERMISSIONSTATUS_GRANTED;
    }
    // permissionStream never emits on desktop — the status cannot change.

    void openSettings(NitroError* /*_nitro_err*/, int64_t dartPort) override {
#if defined(_WIN32)
        ShellExecuteA(nullptr, "open", "ms-settings:privacy-microphone",
                      nullptr, nullptr, SW_SHOWNORMAL);
#endif
        // Linux has no standard microphone privacy pane — documented no-op.
        postNull(dartPort);
    }
};

VaniPermissionDesktopImpl g_permissionImpl;

} // namespace

#if defined(_WIN32) || (defined(__linux__) && !defined(__ANDROID__))
#if defined(_MSC_VER)
static int _vani_permission_autoregister =
    (vani_permission_register_impl(&g_permissionImpl), 0);
#else
__attribute__((constructor)) static void _vani_permission_autoregister() {
    vani_permission_register_impl(&g_permissionImpl);
}
#endif
#endif
