import QtQuick
import QtQuick.Shapes
import "Icons.js" as Icons

// One line icon. `name` is a key of Icons.js; `color` follows the
// surrounding text unless set. Drawn on a 24-unit grid and scaled, so the
// stroke stays 1.75 units at every size.
Item {
    id: root
    property string name: ""
    property color color: "transparent"
    property real size: 20

    implicitWidth: size
    implicitHeight: size

    Shape {
        width: 24
        height: 24
        scale: root.size / 24
        transformOrigin: Item.TopLeft
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            strokeColor: root.color
            strokeWidth: 1.75
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg { path: Icons.path(root.name) }
        }
    }
}
