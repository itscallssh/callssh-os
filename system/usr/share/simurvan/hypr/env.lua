-- Simurvan: environment for apps (system layer).
--
-- GPU fallbacks are machine-specific and live in the machine layer:
-- /etc/simurvan/env.lua, written by `simurvan machine detect` (for
-- example software rendering for Qt and GTK on VMware's vmwgfx).

hl.env("XCURSOR_THEME", "Adwaita")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
hl.env("GDK_BACKEND", "wayland,x11")
hl.env("MOZ_ENABLE_WAYLAND", "1")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")
-- Apps opened by xdg-open and the portals follow the desktop's choices.
hl.env("XDG_CURRENT_DESKTOP", "Hyprland")
hl.env("EDITOR", "nvim")
hl.env("VISUAL", "nvim")
