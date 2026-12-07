import QtQuick

// A small area graph: the last samples of a value, newest on the right.
// `ceiling` is the value that reaches the top; 0 scales to the highest sample.
Canvas {
  id: spark

  property var values: []
  property real ceiling: 0
  property real floorValue: 0     // the graph never zooms in further than this
  property color tint: "white"
  property real fillOpacity: 0.32
  property real lineWidth: 1.5
  property int slots: 40          // samples that fit; fewer stay right-aligned
  property bool endDot: false     // mark the newest sample

  onValuesChanged: requestPaint()
  onTintChanged: requestPaint()
  onCeilingChanged: requestPaint()
  onWidthChanged: requestPaint()
  onHeightChanged: requestPaint()

  onPaint: {
    var ctx = getContext("2d")
    ctx.clearRect(0, 0, width, height)
    var v = values || []
    var n = v.length
    if (n < 2 || width <= 0 || height <= 0) return
    var top = ceiling
    if (top <= 0) {
      top = floorValue
      for (var i = 0; i < n; i++) top = Math.max(top, v[i])
      top *= 1.15
    }
    if (top <= 0) top = 1
    var pad = lineWidth
    var step = width / Math.max(1, slots - 1)
    var x0 = width - (n - 1) * step
    function px(i) { return x0 + i * step }
    function py(i) { return pad + (height - pad * 2) * (1 - Math.max(0, Math.min(1, v[i] / top))) }

    ctx.beginPath()
    ctx.moveTo(px(0), py(0))
    for (var j = 1; j < n; j++) {
      var mx = (px(j - 1) + px(j)) / 2
      ctx.bezierCurveTo(mx, py(j - 1), mx, py(j), px(j), py(j))
    }
    ctx.lineWidth = lineWidth
    ctx.lineJoin = "round"
    ctx.strokeStyle = tint
    ctx.stroke()

    if (endDot) {
      ctx.beginPath()
      ctx.arc(Math.min(width - lineWidth * 1.6, px(n - 1)), py(n - 1), lineWidth * 1.6, 0, Math.PI * 2)
      ctx.fillStyle = tint
      ctx.fill()
      ctx.beginPath()
      ctx.moveTo(px(0), py(0))
      for (var k = 1; k < n; k++) {
        var kx = (px(k - 1) + px(k)) / 2
        ctx.bezierCurveTo(kx, py(k - 1), kx, py(k), px(k), py(k))
      }
    }
    ctx.lineTo(px(n - 1), height)
    ctx.lineTo(px(0), height)
    ctx.closePath()
    var g = ctx.createLinearGradient(0, 0, 0, height)
    g.addColorStop(0, Qt.rgba(tint.r, tint.g, tint.b, fillOpacity))
    g.addColorStop(1, Qt.rgba(tint.r, tint.g, tint.b, 0))
    ctx.fillStyle = g
    ctx.fill()
  }
}
