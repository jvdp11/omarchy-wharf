import QtQuick
import qs.Commons

// The yard: every container as a block, standing together per project in the
// project's colour. A running one is filled as far as it works the CPU, a
// stopped one is an outline, one in trouble pulses in the alert colour.
Flow {
  id: yard

  property var ctx: null            // the view: colours and state helpers
  property var groups: []
  property bool animate: true       // false while the panel is closed
  property int wave: 0              // count up to let the blocks rise again
  property string hoveredId: ""
  readonly property int perGroup: 24

  signal picked(var container)
  signal pointed(var container, var group)
  signal menu(var container, var item, real px, real py)   // right click: where to open the menu

  spacing: Style.space(12)

  Repeater {
    model: yard.groups.length
    Row {
      id: stack
      required property int index
      readonly property var g: yard.groups[index] || null
      readonly property color tint: yard.ctx && g ? yard.ctx.projectColor(g.name) : "gray"
      spacing: Style.space(4)

      Repeater {
        model: stack.g ? Math.min(yard.perGroup, stack.g.containers.length) : 0
        Item {
          id: block
          required property int index
          readonly property var c: stack.g ? stack.g.containers[index] || null : null
          readonly property bool up: !!c && yard.ctx.isUp(c)
          readonly property bool bad: !!c && yard.ctx.isBad(c)
          readonly property bool hot: !!c && !!c.live && c.cpu >= 80
          readonly property color tint: bad ? yard.ctx.accentColor : stack.tint
          readonly property real level: !up ? 0 : c.state === "paused" ? 0.2
            : c.live ? Math.max(0.14, Math.min(1, Math.sqrt(c.cpu / 100))) : 0.38
          width: Style.space(18)
          height: Style.space(26)
          z: hover.hovered ? 2 : 0
          scale: hover.hovered ? 1.22 : rise.scaleNow
          Behavior on scale { NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

          // Blocks rise one after the other when the panel opens.
          QtObject {
            id: rise
            property real scaleNow: 1
          }
          SequentialAnimation {
            id: riseAnimation
            PropertyAction { target: rise; property: "scaleNow"; value: 0.94 }
            PauseAnimation { duration: Style.duration(Math.min(240, (stack.index * 3 + block.index) * 12)) }
            NumberAnimation { target: rise; property: "scaleNow"; to: 1; duration: Style.duration(200); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
          }
          Connections {
            target: yard
            function onWaveChanged() {
              if (Style.duration(100) > 0) riseAnimation.restart()
              else rise.scaleNow = 1
            }
          }

          // A halo around the ones that need a look: in trouble, or working hard.
          Rectangle {
            id: halo
            anchors.fill: parent
            anchors.margins: -Style.space(3)
            radius: body.radius + Style.space(3)
            color: block.tint
            visible: (block.bad || block.hot) && yard.animate
            opacity: visible && Style.duration(100) === 0 ? 0.22 : 0
            SequentialAnimation on opacity {
              running: halo.visible && Style.duration(100) > 0
              loops: Animation.Infinite
              onRunningChanged: if (!running) halo.opacity = halo.visible ? 0.22 : 0
              NumberAnimation { to: 0.38; duration: Style.duration(700); easing.type: Easing.InOutSine }
              NumberAnimation { to: 0.05; duration: Style.duration(700); easing.type: Easing.InOutSine }
            }
          }
          Rectangle {
            id: body
            anchors.fill: parent
            radius: Math.min(Style.cornerRadius, Style.space(3))
            color: Qt.alpha(block.tint, block.up ? 0.2 : 0)
            border.width: 1
            border.color: Qt.alpha(block.tint, block.up ? 0.95 : 0.4)
            clip: true
            Behavior on color { ColorAnimation { duration: Style.duration(240) } }
            Behavior on border.color { ColorAnimation { duration: Style.duration(240) } }

            Rectangle {
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.bottom: parent.bottom
              height: parent.height * block.level
              color: block.tint
              Behavior on height { NumberAnimation { duration: Style.duration(700); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
              Behavior on color { ColorAnimation { duration: Style.duration(240) } }
            }
            // The ribs of a shipping container.
            Repeater {
              model: 2
              Rectangle {
                required property int index
                x: Math.round(body.width * (index + 1) / 3) - 0.5
                width: 1
                height: body.height
                color: Qt.alpha(block.tint, block.up ? 0.45 : 0.22)
              }
            }
          }

          HoverHandler {
            id: hover
            cursorShape: Qt.PointingHandCursor
            onHoveredChanged: {
              if (hovered) { yard.hoveredId = block.c ? block.c.id : ""; yard.pointed(block.c, stack.g) }
              else if (block.c && yard.hoveredId === block.c.id) { yard.hoveredId = ""; yard.pointed(null, null) }
            }
          }
          TapHandler { onTapped: if (block.c) yard.picked(block.c) }
          TapHandler {
            acceptedButtons: Qt.RightButton
            onTapped: function(point) { if (block.c) yard.menu(block.c, block, point.position.x, point.position.y) }
          }
        }
      }

      Text {
        visible: !!stack.g && stack.g.containers.length > yard.perGroup
        anchors.verticalCenter: parent.verticalCenter
        text: stack.g ? "+" + (stack.g.containers.length - yard.perGroup) : ""
        color: stack.tint
        font.pixelSize: Style.font.caption
        font.family: Style.font.family
        textFormat: Text.PlainText
      }
    }
  }
}
