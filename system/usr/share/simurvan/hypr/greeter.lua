-- Simurvan: the compositor of the login screen (ADR 0014). Read-only,
-- checked by `simurvan doctor`. It shows the greeter and nothing else:
-- no binds, no animations of its own, no splash. When the greeter quits
-- (after a login, or because it failed) Hyprland exits with it; a greeter
-- that failed leaves its exit code in $SIMURVAN_GREETER_STATE/failed, and
-- /usr/lib/simurvan/greeter falls back to the text login.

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
        -- The greeter's Hyprland runs under /usr/lib/simurvan/greeter, which
        -- handles its exit itself (text login on failure) instead of
        -- start-hyprland restarting it; no banner about that on the login.
        disable_watchdog_warning = true,
    },
})

-- The keyboard chosen at install (/etc/simurvan/keyboard.lua, written by
-- simurvan-installer with KEYMAP in /etc/vconsole.conf): it replaces the
-- layouts above. Systems installed before it have none.
local ok_kb, err_kb = pcall(require, "/etc/simurvan/keyboard")
if not ok_kb and not tostring(err_kb):find("not found", 1, true) then
    print("simurvan: /etc/simurvan/keyboard.lua: " .. tostring(err_kb))
end

hl.on("hyprland.start", function()
    hl.exec_cmd("sh -c 'qs -p /usr/share/simurvan/shell/greeter.qml; rc=$?; "
        .. "[ \"$rc\" = 0 ] || echo \"$rc\" > \"$SIMURVAN_GREETER_STATE/failed\"; "
        .. "hyprctl dispatch exit'")
end)
