import QtQuick
import qs.services

// A small all-caps heading with an optional note on the right.
Item {
    property string text: ""
    property string note: ""
    implicitHeight: 28
    Label {
        anchors.left: parent.left
        anchors.leftMargin: 2
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 4
        text: parent.text.toUpperCase()
        font.pixelSize: 12
        font.letterSpacing: 0.7
        strong: true
        color: Theme.muted
    }
    Label {
        anchors.right: parent.right
        anchors.rightMargin: 2
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 4
        text: parent.note
        small: true
        color: Theme.muted
    }
}
