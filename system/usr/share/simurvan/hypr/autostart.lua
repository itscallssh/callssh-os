-- Simurvan: what starts with the desktop (system layer).
-- The shell (rail, island, panels) is Quickshell; mako shows
-- notifications; hyprsunset is night light; hypridle dims and locks.

hl.on("hyprland.start", function()
    hl.exec_cmd("qs -p /usr/share/simurvan/shell")
    hl.exec_cmd("mako")
    hl.exec_cmd("hyprsunset")
    hl.exec_cmd("hypridle -c /usr/share/simurvan/hypr/hypridle.conf")
    hl.exec_cmd("systemctl --user start hyprpolkitagent")
end)
