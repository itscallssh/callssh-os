-- Simurvan: what starts with the desktop (system layer).
-- The shell (rail, island, panels) is Quickshell; mako shows
-- notifications; hyprsunset is night light; hypridle dims and locks.
-- The shell and mako draw, so they start with this machine's client
-- environment (simurvan.client, ADR 0036). shell-watch restarts the shell
-- once in software rendering when its rail and island are not on the
-- screen after 30 s, and says so. hardware-notice says, when drivers wait
-- for a network (ADR 0045), what is missing and how to connect; it ends at
-- once when nothing waits.

hl.on("hyprland.start", function()
    hl.exec_cmd(simurvan.client .. "qs -p /usr/share/simurvan/shell")
    hl.exec_cmd(simurvan.client .. "mako")
    hl.exec_cmd("hyprsunset")
    hl.exec_cmd("hypridle -c /usr/share/simurvan/hypr/hypridle.conf")
    hl.exec_cmd("systemctl --user start hyprpolkitagent")
    hl.exec_cmd("/usr/share/simurvan/bin/shell-watch")
    hl.exec_cmd("/usr/share/simurvan/bin/hardware-notice")
end)
