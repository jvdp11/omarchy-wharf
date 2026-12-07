import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "UiText.js" as UiText

// Bar button + panel for jvdp.wharf. All state lives in Service.qml (one per
// shell), so every bar/monitor shows the same thing; the panel's content is
// WharfView.qml.
//
// Bar: six stacked containers, one lit per running container (alert colour for
// the ones in trouble), the number running, and a small load graph if wanted.
//   left = panel · right = lazydocker
Panel {
  id: root
  moduleName: "jvdp.wharf"
  ipcTarget: "jvdp.wharf.panel"

  readonly property var svc: bar && bar.shell && bar.shell.serviceFor ? bar.shell.serviceFor("jvdp.wharf") : null
  readonly property var counts: svc ? svc.counts : ({ running: 0 })
  readonly property bool alarm: svc ? svc.alarm : false
  readonly property color accentColor: bar && bar.urgent ? bar.urgent : Commons.Color.urgent

  onOpenedChanged: if (svc) svc.watchStats(opened)
  Component.onDestruction: if (opened && svc) svc.watchStats(false)

  function tooltip() {
    if (!svc) return "Wharf"
    var s = "Wharf · " + svc.summary()
    var bad = []
    svc.groups.forEach(function(g) { g.containers.forEach(function(c) {
      if (c.health === "unhealthy" || c.state === "restarting") bad.push(c.name)
    }) })
    if (bad.length) s += "\n" + bad.slice(0, 4).join("\n")
    return s
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    hasVisualContent: true
    active: root.alarm
    tooltipText: root.opened ? "" : UiText.sharedText(root.tooltip(), true)
    fixedWidth: vertical ? -1 : content.implicitWidth + Style.spaceReal(horizontalMargin) * 2
    horizontalMargin: 7

    onPressed: function(b) {
      if (!root.svc) return
      if (b === Qt.RightButton) {
        root.svc.query("tui", [], function(r) {
          if (!r.ok) root.svc.sendNotification("Could not open lazydocker", r.error || "failed")
        })
      } else {
        root.toggle()
      }
    }

    Row {
      id: content
      anchors.centerIn: parent
      spacing: Style.space(5)

      WharfIcon {
        anchors.verticalCenter: parent.verticalCenter
        size: Style.font.icon
        color: root.barForeground
        alertColor: root.accentColor
        opacity: root.svc && root.svc.ok ? 1 : 0.5
        lit: root.counts.running
        bad: root.svc ? root.svc.bad : 0
        busy: root.svc ? root.svc.busyCount > 0 : false
      }

      Text {
        visible: !!root.svc && root.svc.barCount && root.counts.running > 0 && !button.vertical
        anchors.verticalCenter: parent.verticalCenter
        text: String(root.counts.running)
        color: root.alarm ? root.accentColor : root.barForeground
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        textFormat: Text.PlainText
      }

      Spark {
        visible: !!root.svc && root.svc.barLoad && root.svc.cpuHist.length > 1 && !button.vertical
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(30)
        height: Math.round(button.fontSize * 1.1)
        values: visible ? root.svc.cpuHist : []
        slots: 16
        floorValue: 20
        lineWidth: 1.2
        tint: root.alarm ? root.accentColor : root.barForeground
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(460))
    contentHeight: panel.fittedContentHeight(view.implicitHeight, Style.space(820))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: if (!view.back()) root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onMoveRequested: function(dx, dy) { view.move(dx, dy) }
      onActivateRequested: function(modifiers) { view.activate() }
      onTextKey: function(text, modifiers) { view.typed(text) }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: view.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height

        WharfView {
          id: view
          width: panelFlick.width
          svc: root.svc
          opened: root.opened
          fg: root.bar ? root.bar.foreground : Commons.Color.foreground
          accentColor: root.accentColor
          fontFamily: root.bar ? root.bar.fontFamily : Style.font.family
          viewHeight: Style.space(820)
          viewTop: panelFlick.contentY
          viewShown: panelFlick.height
          onCloseRequested: root.close()
          onFocusBack: keyCatcher.forceActiveFocus()
          onScrollTop: panelFlick.contentY = 0
        }
      }

      // Where you are in a long panel: a thin line in the margin, only while it moves.
      Rectangle {
        id: scrollMark
        readonly property real room: panelFlick.height
        readonly property real share: panelFlick.contentHeight > 0 ? Math.min(1, room / panelFlick.contentHeight) : 1
        visible: share < 1
        anchors.left: panelFlick.right
        anchors.leftMargin: Style.space(6)
        width: Style.space(3)
        radius: width / 2
        height: Math.max(Style.space(24), room * share)
        y: panelFlick.y + (room - height) * (panelFlick.contentHeight > room ? panelFlick.contentY / (panelFlick.contentHeight - room) : 0)
        color: root.bar ? root.bar.foreground : Commons.Color.foreground
        opacity: panelFlick.moving || scrollFade.running ? 0.35 : 0
        Behavior on opacity { NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic } }
        Timer { id: scrollFade; interval: 900 }
        Connections { target: panelFlick; function onContentYChanged() { scrollFade.restart() } }
      }
    }
  }
}
