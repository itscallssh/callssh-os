-- Simurvan: monitors (system layer). Every screen at its preferred mode,
-- placed side by side automatically.
--
-- Scale comes from the screen's real size (DPI), so text has about the
-- same size on every screen. The machine layer (/etc/simurvan/monitors.lua,
-- written by `simurvan machine detect` at install and at every boot) sets
-- it for each screen connected then; a screen plugged in later is scaled
-- when it appears by `simurvan monitors apply`. Hyprland's own guess is
-- the fallback for a screen that reports no size.
--
-- Your own monitor lines go in ~/.config/simurvan/monitors.lua; set
-- simurvan.monitors.auto = false there, or a screen plugged in later is
-- scaled again.

hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

simurvan.monitors.auto = true

local function apply()
    if simurvan.monitors.auto then
        hl.exec_cmd("simurvan monitors apply")
    end
end
hl.on("hyprland.start", apply)
hl.on("monitor.added", apply)
-- A rule set by `monitors apply` lasts until the config is read again.
hl.on("config.reloaded", apply)
