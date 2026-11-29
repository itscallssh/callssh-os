//@ pragma UseQApplication
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services

// Simurvan shell: the Project Rail, the Context Island and the panels.
// Installed read-only at /usr/share/simurvan/shell and started by Hyprland:
//   exec-once = qs -p /usr/share/simurvan/shell
// Keyboard entry points are IPC calls bound in Hyprland:
//   qs -p /usr/share/simurvan/shell ipc call shell toggle wifi
ShellRoot {
    Variants {
        model: Quickshell.screens
        Island {}
    }
    Variants {
        model: Quickshell.screens
        Rail {}
    }
    Variants {
        model: Quickshell.screens
        Panel {}
    }

    IpcHandler {
        target: "shell"

        // quick | wifi | bluetooth | sound | display | power
        function toggle(page: string): void { Ui.toggle(page); }
        function open(page: string): void { Ui.open(page); }
        function close(): void { Ui.close(); Ui.switcher = false; }
        function projects(): void { Ui.toggleSwitcher(); }
        function focus(): void { Focus.toggle(); }
    }

    // Keep the theme and status singletons alive from the start.
    Component.onCompleted: {
        Theme.ready;
        Status.online;
    }
}
