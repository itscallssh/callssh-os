// Unit test of packaging/hyprland/simurvan-drm-handles.hpp (ADR 0038):
// the handle release Simurvan's Hyprland does after a dmabuf import test.
// libdrm's four calls are stood in for here, so each case says exactly
// which ioctls ran, with what, and in which order. Built and run by
// tests/hyprland_patch_test.sh.

#include "simurvan-drm-handles.hpp"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {
    // What the fake device does and what it was asked.
    struct SFakeDevice {
        const char*              driver      = "vmwgfx";
        bool                     versionFails = false;
        int                      gemErrno    = 0; // 0: GEM_CLOSE succeeds
        int                      vmwErrno    = 0; // 0: UNREF_SURFACE succeeds
        std::vector<std::string> calls;
        int                      versionsLeft = 0; // drmVersion allocated, not freed
    };
    SFakeDevice dev;

    int failures = 0;
    void        expect(bool ok, const char* what) {
        if (ok)
            return;
        ++failures;
        std::fprintf(stderr, "FAIL %s\n", what);
    }
}

extern "C" {
drmVersionPtr drmGetVersion(int fd) {
    dev.calls.push_back("version fd=" + std::to_string(fd));
    if (dev.versionFails)
        return nullptr;
    auto* v     = static_cast<drmVersionPtr>(std::calloc(1, sizeof(drmVersion)));
    // Like the kernel's answer: name_len counts the bytes, and the buffer
    // need not end at them.
    const size_t n = std::strlen(dev.driver);
    auto*        name = static_cast<char*>(std::calloc(n + 8, 1));
    std::memcpy(name, dev.driver, n);
    std::memcpy(name + n, "XXXXXXX", 7);
    v->name     = name;
    v->name_len = static_cast<int>(n);
    ++dev.versionsLeft;
    return v;
}

void drmFreeVersion(drmVersionPtr v) {
    if (!v)
        return;
    std::free(v->name);
    std::free(v);
    --dev.versionsLeft;
}

int drmCloseBufferHandle(int fd, uint32_t handle) {
    dev.calls.push_back("gem_close fd=" + std::to_string(fd) + " handle=" + std::to_string(handle));
    if (dev.gemErrno == 0)
        return 0;
    errno = dev.gemErrno;
    return -1;
}

int drmCommandWrite(int fd, unsigned long index, void* data, unsigned long size) {
    std::string call = "command fd=" + std::to_string(fd) + " index=" + std::to_string(index) + " size=" + std::to_string(size);
    if (size == sizeof(drm_vmw_surface_arg)) {
        auto* arg = static_cast<drm_vmw_surface_arg*>(data);
        call += " sid=" + std::to_string(arg->sid) + " type=" + std::to_string(static_cast<int>(arg->handle_type));
    }
    dev.calls.push_back(call);
    return dev.vmwErrno == 0 ? 0 : -dev.vmwErrno;
}
}

namespace {
    using SimurvanDrm::eRelease;

    void reset(const char* driver, int gemErrno, int vmwErrno) {
        dev          = SFakeDevice{};
        dev.driver   = driver;
        dev.gemErrno = gemErrno;
        dev.vmwErrno = vmwErrno;
    }

    std::string calls() {
        std::string s;
        for (const auto& c : dev.calls)
            s += c + ";";
        return s;
    }

    const std::string UNREF = "command fd=7 index=" + std::to_string(DRM_VMW_UNREF_SURFACE) + " size=" + std::to_string(sizeof(drm_vmw_surface_arg));
}

int main() {
    // The ioctl and argument are vmwgfx's ABI: index 10, an s32 sid and the
    // handle type, 8 bytes.
    expect(DRM_VMW_UNREF_SURFACE == 10, "DRM_VMW_UNREF_SURFACE is vmwgfx's ioctl 10");
    expect(sizeof(drm_vmw_surface_arg) == 8, "drm_vmw_surface_arg is 8 bytes");

    // Which driver.
    reset("vmwgfx", 0, 0);
    expect(SimurvanDrm::driverIsVmwgfx(7), "vmwgfx is vmwgfx");
    expect(dev.versionsLeft == 0, "the version is freed (vmwgfx)");
    for (const char* other : {"virtio_gpu", "i915", "amdgpu", "vmwgf", "vmwgfx2", "bochs-drm", ""}) {
        reset(other, 0, 0);
        expect(!SimurvanDrm::driverIsVmwgfx(7), (std::string("not vmwgfx: '") + other + "'").c_str());
        expect(dev.versionsLeft == 0, "the version is freed (other driver)");
    }
    reset("vmwgfx", 0, 0);
    dev.versionFails = true;
    expect(!SimurvanDrm::driverIsVmwgfx(7), "no version: not vmwgfx");

    // Every driver: a GEM handle closes with GEM_CLOSE and nothing else.
    for (bool vmw : {false, true}) {
        reset("x", 0, 0);
        auto r = SimurvanDrm::releaseImportedHandle(7, 3, vmw);
        expect(r.how == eRelease::GEM_CLOSED, "GEM_CLOSE works: closed");
        expect(calls() == "gem_close fd=7 handle=3;", "GEM_CLOSE works: one call only");
        expect(!r.vmwTried && r.gemErrno == 0, "GEM_CLOSE works: nothing else tried");
    }

    // vmwgfx, a TTM surface handle: GEM_CLOSE says EINVAL, the surface
    // reference is dropped, with the handle as sid.
    reset("vmwgfx", EINVAL, 0);
    auto r = SimurvanDrm::releaseImportedHandle(7, 4097, true);
    expect(r.how == eRelease::VMW_SURFACE_UNREF, "vmwgfx surface: released by UNREF_SURFACE");
    expect(calls() == "gem_close fd=7 handle=4097;" + UNREF + " sid=4097 type=0;", "vmwgfx surface: GEM_CLOSE, then UNREF_SURFACE(sid=handle)");
    expect(r.vmwTried && r.gemErrno == EINVAL && r.vmwErrno == 0, "vmwgfx surface: errnos");

    // vmwgfx, both refuse: a failure naming both errnos.
    reset("vmwgfx", EINVAL, EINVAL);
    r = SimurvanDrm::releaseImportedHandle(7, 4097, true);
    expect(r.how == eRelease::FAILED, "vmwgfx, both refuse: failed");
    expect(r.vmwTried && r.gemErrno == EINVAL && r.vmwErrno == EINVAL, "vmwgfx, both refuse: both errnos");

    // vmwgfx, GEM_CLOSE fails for another reason: no second try.
    reset("vmwgfx", EBADF, 0);
    r = SimurvanDrm::releaseImportedHandle(7, 4097, true);
    expect(r.how == eRelease::FAILED, "vmwgfx, EBADF: failed");
    expect(calls() == "gem_close fd=7 handle=4097;", "vmwgfx, EBADF: no UNREF_SURFACE");
    expect(!r.vmwTried && r.gemErrno == EBADF, "vmwgfx, EBADF: errno kept");

    // vmwgfx, a handle that cannot be an s32 surface id: no second try.
    reset("vmwgfx", EINVAL, 0);
    r = SimurvanDrm::releaseImportedHandle(7, 0x80000000u, true);
    expect(r.how == eRelease::FAILED && !r.vmwTried, "vmwgfx, handle above INT32_MAX: failed, not tried");

    // Any other driver: Hyprland's behaviour exactly, one GEM_CLOSE and its
    // failure.
    reset("i915", EINVAL, 0);
    r = SimurvanDrm::releaseImportedHandle(7, 4097, false);
    expect(r.how == eRelease::FAILED, "other driver, EINVAL: failed");
    expect(calls() == "gem_close fd=7 handle=4097;", "other driver, EINVAL: no vmwgfx ioctl");
    expect(!r.vmwTried && r.gemErrno == EINVAL, "other driver: errno kept");

    if (failures) {
        std::fprintf(stderr, "%d failed\n", failures);
        return 1;
    }
    std::printf("drm_handles_test: all passed\n");
    return 0;
}
