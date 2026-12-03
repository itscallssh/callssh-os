-- Simurvan: environment for apps (system layer).
--
-- GPU fallbacks are machine-specific and live in the machine layer:
-- /etc/simurvan/env.lua, written by `simurvan machine detect`, for
-- Hyprland itself (the cursor on VMware's vmwgfx). What the apps need
-- (software rendering there) is in /etc/simurvan/client.env: a line here
-- would reach Hyprland too, which then has no renderer (ADR 0036).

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
