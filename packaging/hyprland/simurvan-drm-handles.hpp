// SPDX-License-Identifier: BSD-3-Clause
//
// Part of Simurvan's build of Hyprland (packaging/hyprland, ADR 0038),
// under Hyprland's own licence so it can go upstream as it is. Copied into
// src/protocols/ by the PKGBUILD; LinuxDMABUF.cpp uses it
// (vmwgfx-dmabuf-handles.patch).
//
// Why: before Hyprland accepts a client's dmabuf, linux-dmabuf imports each
// plane's fd on the main DRM device (drmPrimeFDToHandle) and lets go of the
// handle at once; only the import is the test. Hyprland lets go with
// GEM_CLOSE. VMware's vmwgfx answers the import of a buffer it exported for
// a surface with a TTM object handle, not a GEM handle (Linux,
// drivers/gpu/drm/vmwgfx/vmwgfx_prime.c: vmw_prime_fd_to_handle tries
// ttm_prime_fd_to_handle first and GEM only when that fails). GEM_CLOSE
// does not know the TTM handle and fails with EINVAL, Hyprland counts the
// buffer as bad, and every client that draws with the GPU is refused
// (Hyprland issue 16175, aquamarine issue 360).
//
// What this does instead: GEM_CLOSE as before, and only when that fails
// with EINVAL on vmwgfx, DRM_VMW_UNREF_SURFACE, which drops the one
// reference the import took (vmw_surface_destroy_ioctl ->
// ttm_ref_object_base_unref). vmwgfx numbers its TTM handles above its last
// possible GEM handle (ttm_object.c: idr_init_base(..., VMWGFX_NUM_MOB + 1)),
// so a GEM_CLOSE that failed cannot have closed some other buffer, and the
// second call cannot drop a GEM buffer either. Every other driver keeps
// Hyprland's behaviour exactly: one GEM_CLOSE, and a failure is a failure.

#pragma once

#include <cerrno>
#include <cstdint>
#include <string_view>

#include <xf86drm.h>
#include <vmwgfx_drm.h>

namespace SimurvanDrm {

    enum class eRelease : uint8_t {
        GEM_CLOSED,        // the usual way, every driver
        VMW_SURFACE_UNREF, // vmwgfx: the handle was a TTM surface handle
        FAILED,            // neither let go of it: the buffer is refused
    };

    struct SRelease {
        eRelease how       = eRelease::FAILED;
        int      gemErrno  = 0; // errno of GEM_CLOSE, when it failed
        int      vmwErrno  = 0; // errno of DRM_VMW_UNREF_SURFACE, when tried and failed
        bool     vmwTried  = false;
    };

    // Is the driver behind fd VMware's vmwgfx? Asked once per device.
    inline bool driverIsVmwgfx(int fd) {
        drmVersionPtr version = drmGetVersion(fd);
        if (!version)
            return false;

        bool vmwgfx = false;
        if (version->name && version->name_len > 0)
            vmwgfx = std::string_view{version->name, static_cast<size_t>(version->name_len)} == "vmwgfx";

        drmFreeVersion(version);
        return vmwgfx;
    }

    // Let go of a handle drmPrimeFDToHandle gave on fd.
    inline SRelease releaseImportedHandle(int fd, uint32_t handle, bool vmwgfx) {
        SRelease result;

        if (drmCloseBufferHandle(fd, handle) == 0) {
            result.how = eRelease::GEM_CLOSED;
            return result;
        }
        result.gemErrno = errno;

        // Only vmwgfx has a second kind of handle, and GEM_CLOSE says EINVAL
        // for a handle it does not know; anything else is a real failure.
        // The surface id is a signed 32-bit number in vmwgfx's ABI.
        if (!vmwgfx || result.gemErrno != EINVAL || handle > static_cast<uint32_t>(INT32_MAX))
            return result;

        drm_vmw_surface_arg arg{};
        arg.sid         = static_cast<int32_t>(handle);
        arg.handle_type = DRM_VMW_HANDLE_LEGACY;

        result.vmwTried = true;
        const int ret   = drmCommandWrite(fd, DRM_VMW_UNREF_SURFACE, &arg, sizeof(arg));
        if (ret == 0) {
            result.how = eRelease::VMW_SURFACE_UNREF;
            return result;
        }

        result.vmwErrno = -ret;
        return result;
    }

} // namespace SimurvanDrm
