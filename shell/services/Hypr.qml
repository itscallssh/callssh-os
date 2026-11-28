pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Hyprland

// Hyprland dispatches. Simurvan targets Hyprland 0.57+, whose config is Lua
// only, so every dispatch is a Lua dispatcher expression (hl.dsp...).
// Do not branch on Hyprland.usingLua: Quickshell reports it as false until
// its Hyprland module has initialized, and a legacy-syntax dispatch sent in
// that window fails on a Lua-only Hyprland.
Singleton {
    // A Lua string literal: quotes and backslashes escaped, no newlines.
    function lua(s) {
        return "\"" + String(s).replace(/\\/g, "\\\\").replace(/"/g, "\\\"").replace(/[\r\n]/g, " ") + "\"";
    }
    // Quote for the `sh -c` that exec_cmd runs.
    function sh(s) {
        return "'" + String(s).replace(/'/g, "'\\''") + "'";
    }

    function focusWorkspace(ws) {
        const sel = typeof ws === "number" ? String(ws) : lua(ws);
        Hyprland.dispatch("hl.dsp.focus({ workspace = " + sel + " })");
    }

    // Run `cmd` (already shell-quoted) with its window on workspace `ws`.
    function execOn(ws, cmd) {
        Hyprland.dispatch("hl.dsp.exec_cmd(" + lua(cmd) + ", { workspace = " + lua(ws + " silent") + " })");
    }
}
