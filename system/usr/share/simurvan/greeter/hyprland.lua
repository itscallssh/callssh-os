-- Simurvan: the compositor of the login screen (ADR 0014). Read-only,
-- checked by `simurvan doctor`. It shows the greeter and nothing else:
-- no binds, no animations of its own, no splash. When the greeter quits
-- (after a login, or because it failed) Hyprland exits with it; a greeter
-- that failed leaves its exit code in $SIMURVAN_GREETER_STATE/failed, and
-- /usr/share/simurvan/bin/greeter falls back to the text login.
--
-- Of the three layers (ADR 0028) the login screen reads the machine's:
-- /etc/simurvan/env.lua (GPU fallbacks such as software rendering on
-- VMware) and the keyboard chosen at install. It has no user layer: no
-- one is logged in yet.

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

hl.env("XCURSOR_THEME", "Adwaita")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("QT_QPA_PLATFORM", "wayland")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")

hl.config({
    general = { gaps_in = 0, gaps_out = 0, border_size = 0 },
    decoration = { blur = { enabled = false } },
    animations = { enabled = false },
    input = {
        kb_layout = "us,ir",
        kb_options = "grp:alt_shift_toggle",
        repeat_rate = 35,
        repeat_delay = 250,
    },
    misc = {
        disable_hyprland_logo = true,
        disable_splash_rendering = true,
        force_default_wallpaper = 0,
        -- The greeter's Hyprland runs under /usr/share/simurvan/bin/greeter, which
        -- handles its exit itself (text login on failure) instead of
        -- start-hyprland restarting it; no banner about that on the login.
        disable_watchdog_warning = true,
    },
})

local layers = require("/usr/share/simurvan/hypr/layers")
layers.load("monitors", { "machine" })
layers.load("env", { "machine" })
layers.load("input", { "machine" })

-- `hyprctl dispatch` takes a Lua dispatcher since Hyprland 0.55: the
-- plain word `exit` is an error there, and Hyprland would stay up after
-- the greeter ended (a black screen, no text login).
hl.on("hyprland.start", function()
    hl.exec_cmd("sh -c 'qs -p /usr/share/simurvan/shell/greeter.qml; rc=$?; "
        .. "[ \"$rc\" = 0 ] || echo \"$rc\" > \"$SIMURVAN_GREETER_STATE/failed\"; "
        .. "hyprctl dispatch \"hl.dsp.exit()\"'")
end)
