import QtQuick
import "Icons.js" as Icons

// Battery drawn to scale: the inner bar is the charge. A bolt sits beside
// it while charging. Same 1.75 stroke as the line icons.
Item {
    id: root
    property real percent: 100
    property bool charging: false
    property color color: "transparent"
    property color boltColor: color
    property real size: 20

    readonly property real u: size / 24

    implicitWidth: 26 * u + (charging ? 14 * u : 0)
    implicitHeight: size

    Rectangle {
        id: body
        x: 1.5 * root.u
        y: 6.5 * root.u
        width: 18 * root.u
        height: 11 * root.u
        radius: 2.5 * root.u
        color: "transparent"
        border.color: root.color
        border.width: 1.75 * root.u
    }
    Rectangle {
        x: 21.4 * root.u
        y: 10.25 * root.u
        width: 1.9 * root.u
        height: 3.5 * root.u
        radius: 0.9 * root.u
        color: root.color
    }
    Rectangle {
        x: body.x + 3 * root.u
        y: body.y + 3 * root.u
        width: Math.max(1.5 * root.u, 12 * root.u * Math.max(0, Math.min(100, root.percent)) / 100)
        height: 5 * root.u
        radius: 1 * root.u
        color: root.color
    }
    Icon {
        visible: root.charging
        x: 24 * root.u
        y: 5 * root.u
        name: "zap"
        size: 14 * root.u
        color: root.boltColor
    }
}
