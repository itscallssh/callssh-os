import QtQuick
import qs.services

// An on/off switch. Space or Enter flips it.
Rectangle {
    id: root
    property bool on: false
    signal toggled

    implicitWidth: 40
    implicitHeight: 24
    radius: 12
    color: on ? Theme.accent : Theme.raised
    border.color: on ? Theme.accent : Theme.border
    border.width: 1
    activeFocusOnTab: true

    Keys.onPressed: event => {
        if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            root.toggled(); event.accepted = true;
        }
    }
    Rectangle {
        width: 18
        height: 18
        radius: 9
        y: 3
        x: root.on ? root.width - width - 3 : 3
        color: root.on ? Theme.accentInk : Theme.surface
        border.color: root.on ? Theme.accentInk : Theme.border
        border.width: 1
        Behavior on x { NumberAnimation { duration: Theme.motion; easing.type: Easing.OutCubic } }
    }
    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { root.forceActiveFocus(); root.toggled(); } }
    FocusRing {}
}
