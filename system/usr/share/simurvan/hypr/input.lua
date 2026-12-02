-- Simurvan: keyboard, mouse and touchpad (system layer).
--
-- The keyboard chosen at install (/etc/simurvan/keyboard.lua, machine
-- layer) replaces the layouts below.

hl.config({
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
})
