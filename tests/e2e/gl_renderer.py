#!/usr/bin/env python3
"""Which GL renderer Mesa gives on a DRM device: gl_renderer.py [/dev/dri/cardN]

Opens the device as Hyprland does (GBM on the card, EGL on GBM, an OpenGL
ES context) and prints "<GL_RENDERER> (<GL_VERSION>)", such as "llvmpipe
(LLVM 20.1.8, 256 bits) (OpenGL ES 3.2 Mesa 25.2.7)". With no device, or
when GBM cannot open it, Mesa's surfaceless platform is asked instead and
the line ends with "[surfaceless]". Exit 0 with a renderer, 1 without.
libgbm, libEGL and libGLESv2 through ctypes (no Python bindings needed).
"""

import ctypes
import os
import sys

EGL_PLATFORM_GBM_KHR = 0x31D7
EGL_PLATFORM_SURFACELESS_MESA = 0x31DD
EGL_OPENGL_ES_API = 0x30A0
EGL_CONTEXT_CLIENT_VERSION = 0x3098
EGL_NONE = 0x3038
GL_RENDERER, GL_VERSION = 0x1F01, 0x1F02


def renderer(egl, gles, platform, native):
    p = ctypes.c_void_p
    egl.eglGetPlatformDisplay.restype = p
    egl.eglGetPlatformDisplay.argtypes = [ctypes.c_uint, p, p]
    egl.eglInitialize.argtypes = [p, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int)]
    egl.eglBindAPI.argtypes = [ctypes.c_uint]
    egl.eglCreateContext.restype = p
    egl.eglCreateContext.argtypes = [p, p, p, ctypes.POINTER(ctypes.c_int)]
    egl.eglMakeCurrent.argtypes = [p, p, p, p]
    egl.eglTerminate.argtypes = [p]
    gles.glGetString.restype = ctypes.c_char_p
    gles.glGetString.argtypes = [ctypes.c_uint]
    dpy = egl.eglGetPlatformDisplay(platform, native, None)
    major, minor = ctypes.c_int(), ctypes.c_int()
    if not dpy or not egl.eglInitialize(dpy, ctypes.byref(major), ctypes.byref(minor)):
        return None
    try:
        if not egl.eglBindAPI(EGL_OPENGL_ES_API):
            return None
        attrs = (ctypes.c_int * 3)(EGL_CONTEXT_CLIENT_VERSION, 2, EGL_NONE)
        # No config (EGL_KHR_no_config_context) and no surface
        # (EGL_KHR_surfaceless_context): Mesa offers both on every driver.
        ctx = egl.eglCreateContext(dpy, None, None, attrs)
        if not ctx or not egl.eglMakeCurrent(dpy, None, None, ctx):
            return None
        r, v = gles.glGetString(GL_RENDERER), gles.glGetString(GL_VERSION)
        return f"{r.decode()} ({v.decode()})" if r else None
    finally:
        egl.eglTerminate(dpy)


def main():
    if len(sys.argv) > 2:
        print(__doc__, file=sys.stderr)
        return 2
    try:
        egl = ctypes.CDLL("libEGL.so.1")
        gles = ctypes.CDLL("libGLESv2.so.2")
    except OSError as e:
        print(f"no EGL: {e}")
        return 1
    if len(sys.argv) == 2:
        try:
            gbm = ctypes.CDLL("libgbm.so.1")
            gbm.gbm_create_device.restype = ctypes.c_void_p
            gbm.gbm_create_device.argtypes = [ctypes.c_int]
            fd = os.open(sys.argv[1], os.O_RDWR | os.O_CLOEXEC)
            dev = gbm.gbm_create_device(fd)
            r = renderer(egl, gles, EGL_PLATFORM_GBM_KHR, dev) if dev else None
            if r:
                print(r)
                return 0
        except OSError:
            pass
    r = renderer(egl, gles, EGL_PLATFORM_SURFACELESS_MESA, None)
    print(f"{r} [surfaceless]" if r else "no renderer")
    return 0 if r else 1


if __name__ == "__main__":
    sys.exit(main())
