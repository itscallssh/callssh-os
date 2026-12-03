#!/usr/bin/env python3
"""Ask the desktop portal for a file chooser: portal_chooser.py SECONDS

Calls org.freedesktop.portal.FileChooser.OpenFile on the session bus, as
an app does, prints "request <object path>" and then waits up to SECONDS
for that request's Response, printing "response <code>" (0 a file was
chosen, 1 cancelled, 2 ended another way). The caller stays on the bus
the whole time: the portal closes a request whose caller has left, so
`gdbus call` (which leaves at once) cannot hold a chooser open.

Exit 0 once a Response came, 1 when none came in time, 2 when the call
failed. GLib's GIO through ctypes: an installed system has GLib (GTK's)
and no Python bindings for it. Never run this on a real machine's
session: it opens a dialog.
"""

import ctypes
import sys
import time

TOKEN = "simurvan_e2e"


def main():
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    seconds = float(sys.argv[1])
    try:
        gio = ctypes.CDLL("libgio-2.0.so.0")
        glib = ctypes.CDLL("libglib-2.0.so.0")
    except OSError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    p, s = ctypes.c_void_p, ctypes.c_char_p
    gio.g_bus_get_sync.restype = p
    gio.g_bus_get_sync.argtypes = [ctypes.c_int, p, ctypes.POINTER(p)]
    glib.g_variant_new_parsed.restype = p
    glib.g_variant_new_parsed.argtypes = [s]
    glib.g_variant_print.restype = p
    glib.g_variant_print.argtypes = [p, ctypes.c_int]
    glib.g_free.argtypes = [p]
    gio.g_dbus_connection_call_sync.restype = p
    gio.g_dbus_connection_call_sync.argtypes = [p, s, s, s, s, p, p, ctypes.c_int, ctypes.c_int, p, ctypes.POINTER(p)]
    glib.g_variant_get_child_value.restype = p
    glib.g_variant_get_child_value.argtypes = [p, ctypes.c_size_t]
    glib.g_variant_get_string.restype = s
    glib.g_variant_get_string.argtypes = [p, p]
    glib.g_variant_get_uint32.restype = ctypes.c_uint32
    glib.g_variant_get_uint32.argtypes = [p]
    glib.g_main_context_iteration.restype = ctypes.c_int
    glib.g_main_context_iteration.argtypes = [p, ctypes.c_int]
    message = lambda err: ctypes.cast(ctypes.cast(err, ctypes.POINTER(p))[1], s).value.decode(errors="replace")  # noqa: E731
    # GError is { GQuark domain; gint code; gchar *message }: the message
    # is the second pointer-sized slot on every 64-bit target.

    err = p()
    conn = gio.g_bus_get_sync(2, None, ctypes.byref(err))  # G_BUS_TYPE_SESSION
    if not conn:
        print(f"error: no session bus: {message(err)}", file=sys.stderr)
        return 2

    answers = []
    CALLBACK = ctypes.CFUNCTYPE(None, p, s, s, s, s, p, p)

    def on_response(_conn, _sender, path, _iface, _signal, params, _data):
        code = glib.g_variant_get_child_value(params, 0)
        answers.append((path.decode(), glib.g_variant_get_uint32(code)))

    callback = CALLBACK(on_response)
    gio.g_dbus_connection_signal_subscribe.restype = ctypes.c_uint
    gio.g_dbus_connection_signal_subscribe.argtypes = [p, s, s, s, s, s, ctypes.c_int, CALLBACK, p, p]
    # Subscribed before the call, so an answer can never come first.
    gio.g_dbus_connection_signal_subscribe(
        conn, None, b"org.freedesktop.portal.Request", b"Response", None, None, 0, callback, None, None
    )

    args = glib.g_variant_new_parsed(f"('', 'Simurvan E2E', {{'handle_token': <'{TOKEN}'>}})".encode())
    err = p()
    reply = gio.g_dbus_connection_call_sync(
        conn,
        b"org.freedesktop.portal.Desktop",
        b"/org/freedesktop/portal/desktop",
        b"org.freedesktop.portal.FileChooser",
        b"OpenFile",
        args,
        None,
        0,
        25000,
        None,
        ctypes.byref(err),
    )
    if not reply:
        print(f"error: OpenFile: {message(err)}", file=sys.stderr)
        return 2
    request = glib.g_variant_get_string(glib.g_variant_get_child_value(reply, 0), None).decode()
    print(f"request {request}", flush=True)

    end = time.monotonic() + seconds
    while time.monotonic() < end:
        while glib.g_main_context_iteration(None, 0):
            pass
        for path, code in answers:
            if path == request:
                print(f"response {code}", flush=True)
                return 0
        time.sleep(0.05)
    print("no response", flush=True)
    return 1


if __name__ == "__main__":
    sys.exit(main())
