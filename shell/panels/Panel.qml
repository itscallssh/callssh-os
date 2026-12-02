import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import qs.services
import qs.components

// The panel above the island: quick settings and one page per section.
// It takes the keyboard while open. Up/Down (or J/K, Tab) move, Space
// toggles, Enter opens or connects, Esc goes back, then closes.
PanelWindow {
    id: win
    required property var modelData
    screen: modelData

    readonly property bool onThisScreen: {
        const m = Hyprland.focusedMonitor;
        return !m || !modelData || m.name === modelData.name;
    }
    readonly property bool open: Ui.page !== "" && onThisScreen

    visible: open
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors { top: true; bottom: true; left: true; right: true }
    WlrLayershell.namespace: "simurvan-panel"
    WlrLayershell.layer: WlrLayer.Overlay
    // Constant on purpose: the window is unmapped while closed, so it only
    // holds the keyboard while open. Switching the mode on a surface that
    // is being mapped is not reliably honored by compositors.
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    // Click outside the card closes.
    MouseArea {
        anchors.fill: parent
        onClicked: Ui.close()
    }

    Card {
        id: card
        // The panels section (ADR 0028 layers).
        width: Layers.panels.width || 420
        height: Math.min(page.item ? page.item.implicitHeight + 32 : 200, win.height - 140)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.horizontalCenterOffset: 40
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 14 + 56 + 16
        clip: true

        // Swallow clicks so they do not close the panel.
        MouseArea { anchors.fill: parent }

        FocusScope {
            id: scope
            anchors.fill: parent
            anchors.margins: 16
            focus: true

            function move(forward) {
                const cur = scope.Window.activeFocusItem;
                const next = cur ? cur.nextItemInFocusChain(forward) : null;
                if (next && scope.isAncestorOf(next)) next.forceActiveFocus();
            }
            function isAncestorOf(item) {
                for (let p = item; p; p = p.parent) if (p === scope) return true;
                return false;
            }

            Keys.onPressed: event => {
                const k = event.key;
                if (k === Qt.Key_Escape) Ui.back();
                else if (k === Qt.Key_Down || k === Qt.Key_J) move(true);
                else if (k === Qt.Key_Up || k === Qt.Key_K) move(false);
                else return;
                event.accepted = true;
            }

            Loader {
                id: page
                anchors.left: parent.left
                anchors.right: parent.right
                focus: true
                source: win.open ? Qt.resolvedUrl("pages/" + Ui.page.charAt(0).toUpperCase() + Ui.page.slice(1) + "Page.qml") : ""
                onLoaded: Qt.callLater(() => {
                    if (item && item.first) item.first.forceActiveFocus();
                })
            }
        }

        opacity: win.open ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Theme.motion } }
    }
}
