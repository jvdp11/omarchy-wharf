import QtQuick
import qs.Commons

// The Wharf mark: six containers stacked on the quay, three wide and two high.
// One lights up per running container, from the bottom left; the ones in
// trouble take the alert colour. Past six, the number next to it carries on.
Item {
  id: icon

  property real size: 16
  property color color: "white"
  property color alertColor: "red"
  property int lit: 0            // running containers
  property int bad: 0            // of those, unhealthy or restarting
  property bool busy: false      // an action runs: the lit ones breathe

  readonly property real gap: Math.max(1, Math.round(size * 0.09))
  readonly property real cellW: (size - gap * 2) / 3
  readonly property real cellH: Math.max(2, Math.round(size * 0.3))
  readonly property int shown: Math.min(6, Math.max(0, lit))
  readonly property int shownBad: Math.min(shown, Math.max(0, bad))

  implicitWidth: size
  implicitHeight: cellH * 2 + gap

  Repeater {
    model: 6
    Item {
      id: cell
      required property int index
      // index 0..2 is the bottom row, 3..5 the top one.
      readonly property bool on: index < icon.shown
      readonly property bool alert: on && index >= icon.shown - icon.shownBad
      x: (index % 3) * (icon.cellW + icon.gap)
      y: index < 3 ? icon.cellH + icon.gap : 0
      width: icon.cellW
      height: icon.cellH
      opacity: on ? 1 : 0.28
      scale: on ? 1 : 0.86
      Behavior on opacity { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
      Behavior on scale { NumberAnimation { duration: Style.duration(220); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }

      Rectangle {
        id: block
        anchors.fill: parent
        radius: Math.min(Style.cornerRadius, height * 0.3)
        color: cell.alert ? icon.alertColor : icon.color
        Behavior on color { ColorAnimation { duration: Style.duration(220) } }

        SequentialAnimation on opacity {
          running: icon.busy && cell.on && Style.duration(100) > 0
          loops: Animation.Infinite
          alwaysRunToEnd: true
          onRunningChanged: if (!running) block.opacity = 1
          PauseAnimation { duration: Style.duration(cell.index * 90) }
          NumberAnimation { to: 0.45; duration: Style.duration(380); easing.type: Easing.InOutSine }
          NumberAnimation { to: 1; duration: Style.duration(380); easing.type: Easing.InOutSine }
          PauseAnimation { duration: Style.duration((5 - cell.index) * 90) }
        }
      }
    }
  }
}
