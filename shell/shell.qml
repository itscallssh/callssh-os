//@ pragma UseQApplication
//@ pragma Env QT_QUICK_FLICKABLE_WHEEL_DECELERATION=10000

import QtQuick
import Quickshell
import Quickshell.Io
import qs.services
import qs.bar
import qs.panels

// Simurvan shell: the Project Rail, the Context Island and the panels.
// Installed read-only at /usr/share/simurvan/shell, one directory per
// part: bar/ (island, rail), panels/ (the panels and their pages),
// greeter/ (the login screen), services/, components/, settings/ (the
// system layer of bar.json and panels.json; services/Layers.qml reads them
// with /etc/simurvan and ~/.config/simurvan on top, ADR 0028).
// Started by Hyprland (/usr/share/simurvan/hypr/autostart.lua):
//   qs -p /usr/share/simurvan/shell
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
        Layers.bar;
    }
}
