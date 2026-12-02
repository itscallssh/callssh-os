//@ pragma UseQApplication

import Quickshell
import qs.greeter

// Simurvan's login screen (ADR 0014): the entry point greetd's Hyprland
// starts (/usr/share/simurvan/greeter/hyprland.lua):
//   qs -p /usr/share/simurvan/shell/greeter.qml
// The screen itself is greeter/Greeter.qml.
ShellRoot {
    Greeter {}
}
