-- Simurvan: the system part of the Hyprland config (Hyprland 0.57+, Lua).
--
-- This file is read-only (root, 0644) and checked by `simurvan doctor`.
-- Do not copy it. Your ~/.config/hypr/hyprland.lua requires it first, then
-- your theme colors, then ~/.config/hypr/user.lua, so anything you set
-- there wins.
--
-- Keys follow /usr/share/doc/simurvan/KEYBINDINGS.md:
--   MOD = go/open, MOD+SHIFT = move/stronger, MOD+CTRL = system.
--   MOD+ALT is yours: Simurvan never binds it.

local MOD = "SUPER"
local shell = "qs -p /usr/share/simurvan/shell"
local panel = shell .. " ipc call shell"
local terminal = "foot"
local launcher = "fuzzel"

local function key(chord) return MOD .. " + " .. chord end
local function run(cmd) return hl.dsp.exec_cmd(cmd) end

------------------------------------------------------------ Monitors
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = "auto" })

------------------------------------------------------------ Environment
hl.env("XCURSOR_THEME", "Adwaita")
hl.env("XCURSOR_SIZE", "24")
hl.env("HYPRCURSOR_SIZE", "24")
hl.env("QT_QPA_PLATFORM", "wayland;xcb")
hl.env("QT_WAYLAND_DISABLE_WINDOWDECORATION", "1")
hl.env("GDK_BACKEND", "wayland,x11")
hl.env("MOZ_ENABLE_WAYLAND", "1")
hl.env("ELECTRON_OZONE_PLATFORM_HINT", "auto")

------------------------------------------------------------ Session
-- The shell (rail, island, panels) is Quickshell; mako shows
-- notifications; hyprsunset is night light; hypridle dims and locks.
hl.on("hyprland.start", function()
    hl.exec_cmd(shell)
    hl.exec_cmd("mako")
    hl.exec_cmd("hyprsunset")
    hl.exec_cmd("hypridle -c /usr/share/simurvan/hypr/hypridle.conf")
    hl.exec_cmd("systemctl --user start hyprpolkitagent")
end)

------------------------------------------------------------ Look and feel
-- Colors, borders and rounding come from the theme file
-- (~/.config/hypr/simurvan-theme.lua, `simurvan theme render hyprland`).
hl.config({
    general = {
        gaps_in = 6,
        gaps_out = 14,
        layout = "dwindle",
        resize_on_border = true,
    },
    decoration = {
        active_opacity = 1.0,
        inactive_opacity = 1.0,
        blur = { enabled = false },
    },
    animations = { enabled = true },
    dwindle = { preserve_split = true },
    input = {
        kb_layout = "us,ir",
        kb_options = "grp:alt_shift_toggle",
        follow_mouse = 1,
        repeat_rate = 35,
        repeat_delay = 250,
        touchpad = {
            natural_scroll = true,
            tap_to_click = true,
        },
    },
    misc = {
        disable_splash_rendering = true,
        mouse_move_enables_dpms = true,
        key_press_enables_dpms = true,
        focus_on_activate = true,
    },
})

-- The keyboard chosen at install (/etc/simurvan/keyboard.lua, written by
-- simurvan-installer with KEYMAP in /etc/vconsole.conf): it replaces the
-- layouts above. Systems installed before it have none.
local ok_kb, err_kb = pcall(require, "/etc/simurvan/keyboard")
if not ok_kb and not tostring(err_kb):find("not found", 1, true) then
    print("simurvan: /etc/simurvan/keyboard.lua: " .. tostring(err_kb))
end

-- One calm curve, 160 ms or less everywhere.
hl.curve("calm", { type = "bezier", points = { { 0.2, 0.0 }, { 0.0, 1.0 } } })
hl.animation({ leaf = "windows", enabled = true, speed = 2, bezier = "calm", style = "popin 92%" })
hl.animation({ leaf = "fade", enabled = true, speed = 2, bezier = "calm" })
hl.animation({ leaf = "layers", enabled = true, speed = 2, bezier = "calm", style = "fade" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 2, bezier = "calm", style = "slidefade 8%" })

-- The shell's own surfaces: the island and rail never pop in.
hl.layer_rule({ name = "simurvan-island", match = { namespace = "^simurvan-island$" }, no_anim = true })
hl.layer_rule({ name = "simurvan-rail", match = { namespace = "^simurvan-rail$" }, no_anim = true })
hl.layer_rule({ name = "simurvan-wallpaper", match = { namespace = "^simurvan-wallpaper$" }, no_anim = true })

------------------------------------------------------------ Core
hl.bind(key("Return"), run(terminal))
hl.bind(key("Space"), run(launcher))
hl.bind(key("slash"), run(terminal .. " -e less /usr/share/doc/simurvan/KEYBINDINGS.md"))
hl.bind(key("Q"), hl.dsp.window.close())

------------------------------------------------------------ Projects
hl.bind(key("P"), run(panel .. " projects"))

------------------------------------------------------------ Windows
local dirs = { H = "left", J = "down", K = "up", L = "right",
               left = "left", down = "down", up = "up", right = "right" }
for k, dir in pairs(dirs) do
    hl.bind(key(k), hl.dsp.focus({ direction = dir }))
    hl.bind(key("SHIFT + " .. k), hl.dsp.window.move({ direction = dir }))
end
hl.bind(key("F"), hl.dsp.window.fullscreen({ action = "toggle" }))
hl.bind(key("T"), hl.dsp.window.float({ action = "toggle" }))
hl.bind(key("Tab"), hl.dsp.focus({ last = true }))
hl.bind(key("mouse:272"), hl.dsp.window.drag(), { mouse = true })
hl.bind(key("mouse:273"), hl.dsp.window.resize(), { mouse = true })

------------------------------------------------------------ Workspaces
for i = 1, 9 do
    hl.bind(key(tostring(i)), hl.dsp.focus({ workspace = i }))
    hl.bind(key("SHIFT + " .. i), hl.dsp.window.move({ workspace = i }))
end

------------------------------------------------------------ Tools
hl.bind(key("comma"), run(panel .. " toggle quick"))
hl.bind(key("M"), run(panel .. " focus"))
hl.bind(key("SHIFT + S"), run('grim -g "$(slurp)" - | wl-copy'))

------------------------------------------------------------ System
hl.bind(key("CTRL + W"), run(panel .. " toggle wifi"))
hl.bind(key("CTRL + B"), run(panel .. " toggle bluetooth"))
hl.bind(key("CTRL + A"), run(panel .. " toggle sound"))
hl.bind(key("CTRL + D"), run(panel .. " toggle display"))
hl.bind(key("CTRL + Escape"), run(panel .. " toggle power"))
hl.bind(key("CTRL + L"), run("loginctl lock-session"))

-- Hardware keys work on the lock screen too.
local hw = { locked = true, repeating = true }
hl.bind("XF86AudioRaiseVolume", run("wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"), hw)
hl.bind("XF86AudioLowerVolume", run("wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"), hw)
hl.bind("XF86AudioMute", run("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"), { locked = true })
hl.bind("XF86AudioMicMute", run("wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"), { locked = true })
-- Brightness goes through simurvan so the keys, the shell and idle dimming
-- all change the same backlight device, never below 5%.
hl.bind("XF86MonBrightnessUp", run("simurvan brightness +5"), hw)
hl.bind("XF86MonBrightnessDown", run("simurvan brightness -5"), hw)
hl.bind("XF86AudioPlay", run("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioPause", run("playerctl play-pause"), { locked = true })
hl.bind("XF86AudioNext", run("playerctl next"), { locked = true })
hl.bind("XF86AudioPrev", run("playerctl previous"), { locked = true })
