-- Simurvan: window rules (system layer).

-- Apps cannot maximize themselves over the tiling layout.
hl.window_rule({
    name = "simurvan-no-maximize",
    match = { class = ".*" },
    suppress_event = "maximize",
})

-- XWayland's invisible helper windows never take the focus (drag and drop).
hl.window_rule({
    name = "simurvan-xwayland-drags",
    match = { class = "^$", title = "^$", xwayland = true, float = true, fullscreen = false, pin = false },
    no_focus = true,
})

-- File choosers float above the work.
hl.window_rule({
    name = "simurvan-dialogs",
    match = { class = "^xdg-desktop-portal-gtk$" },
    float = true,
})
