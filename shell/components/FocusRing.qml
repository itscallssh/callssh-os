import QtQuick
import qs.services

// Drawn over a control while it has keyboard focus. Keyboard users always
// see where they are; mouse users never see it.
Rectangle {
    property Item target: parent
    anchors.fill: parent
    anchors.margins: -4
    radius: (target && target.radius !== undefined ? target.radius : Theme.radiusControl) + 4
    color: "transparent"
    border.color: Theme.accent
    border.width: 2
    visible: target && target.activeFocus
}
