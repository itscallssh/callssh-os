import QtQuick
import "Icons.js" as Icons

// An Icons.js line icon drawn on a canvas instead of a Shape. The login
// screen uses it: there the first frames are what everyone sees, and in a
// virtual machine (software OpenGL) Shape-drawn icons sometimes appeared
// late or not at all; a canvas is painted before the item is shown.
Canvas {
    id: root
    property string name: ""
    property color color: "transparent"
    property real size: 20

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size
    onNameChanged: requestPaint()
    onColorChanged: requestPaint()
    onSizeChanged: requestPaint()

    onPaint: {
        const ctx = getContext("2d");
        ctx.reset();
        const k = width / 24;
        ctx.scale(k, k);
        ctx.lineWidth = 1.75;
        ctx.lineCap = "round";
        ctx.lineJoin = "round";
        ctx.strokeStyle = root.color;
        ctx.path = Icons.path(root.name);
        ctx.stroke();
    }
}
