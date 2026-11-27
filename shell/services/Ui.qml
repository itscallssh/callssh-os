pragma Singleton

import QtQuick
import Quickshell

// Which panel is open. One panel at a time; the rail's switcher is separate
// so MOD+P works while a panel is closed.
Singleton {
    id: root

    // "" (closed) | "quick" | "wifi" | "bluetooth" | "sound" | "display" | "power"
    property string page: ""
    // The page a sub-page returns to with Esc, or "" to close.
    property string parentPage: ""
    property bool switcher: false
    // A network to connect to when the Wi-Fi page opens (password prompt).
    property string wifiTarget: ""

    readonly property var pages: ["quick", "wifi", "bluetooth", "sound", "display", "power"]

    function open(name, from) {
        if (pages.indexOf(name) < 0) return;
        root.switcher = false;
        root.parentPage = from || "";
        root.page = name;
    }
    function toggle(name) {
        if (root.page === name) close();
        else open(name);
    }
    function back() {
        if (root.parentPage !== "") {
            root.page = root.parentPage;
            root.parentPage = "";
        } else {
            close();
        }
    }
    function close() {
        root.page = "";
        root.parentPage = "";
    }
    function toggleSwitcher() {
        root.page = "";
        root.switcher = !root.switcher;
    }
}
