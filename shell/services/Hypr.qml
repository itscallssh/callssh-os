pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Hyprland

// Hyprland dispatches. Since 0.55 a Lua config makes `hyprctl dispatch`
// take Lua (hl.dsp...); 0.57 has only Lua. The legacy form is kept for
// older Hyprland only.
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
        if (Hyprland.usingLua)
            Hyprland.dispatch("hl.dsp.focus({ workspace = " + sel + " })");
        else
            Hyprland.dispatch("workspace " + ws);
    }

    // Run `cmd` (already shell-quoted) with its window on workspace `ws`.
    function execOn(ws, cmd) {
        if (Hyprland.usingLua)
            Hyprland.dispatch("hl.dsp.exec_cmd(" + lua(cmd) + ", { workspace = " + lua(ws + " silent") + " })");
        else
            Hyprland.dispatch("exec [workspace " + ws + " silent] " + cmd);
    }
}
