import QtQuick
import qs.services

// A raised surface: panels, the island, the rail. The shadow is drawn with
// plain rectangles, so it looks the same on every renderer (software
// included) and costs nothing.
Item {
    id: root
    property real radius: Theme.radiusWindow
    property color fill: Theme.surface
    property bool shadow: true
    default property alias content: inner.data

    Repeater {
        model: root.shadow ? 4 : 0
        Rectangle {
            required property int index
            readonly property real spread: 2 + index * 3
            x: -spread
            y: -spread + 6
            width: root.width + spread * 2
            height: root.height + spread * 2
            radius: root.radius + spread
            color: Qt.rgba(Theme.shadow.r, Theme.shadow.g, Theme.shadow.b, Theme.shadow.a * (0.5 - index * 0.1))
        }
    }
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: root.fill
        border.color: Theme.border
        border.width: Theme.borderWidth
    }
    Item {
        id: inner
        anchors.fill: parent
    }
}
