import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "UiText.js" as UiText

// Everything inside the Wharf panel. BarWidget.qml puts it in the panel's
// scroll area; tools/look puts it in a plain window for a screenshot.
//
// Pages: main (yard, load, projects) · project · detail (one container, with
// tabs) · ports · disk (clean up, images, volumes) · events · settings.
Item {
  id: root

  // ---- from the host ---------------------------------------------------------------
  property var svc: null
  property bool opened: false
  property color fg: Commons.Color.foreground
  property color accentColor: Commons.Color.urgent     // trouble
  property color liveColor: Commons.Color.accent       // running
  property color warnColor: Commons.Color.warning
  property string fontFamily: Style.font.family
  property real viewHeight: Style.space(700)           // room the host gives; long lists size to it
  property real viewTop: 0                             // the part of this view that is on screen,
  property real viewShown: 0                           // for the right-click menu to stay inside (0 = all of it)

  signal closeRequested()
  signal focusBack()                 // typing is done: keys go to the panel again
  signal scrollTop()
  signal menuRequested(string key)   // the row under the keyboard cursor opens its menu

  readonly property color muted: Qt.darker(fg, 1.4)
  readonly property bool lightTheme: Commons.Color.background.hslLightness > 0.55
  readonly property var counts: svc ? svc.counts : ({ total: 0, running: 0, paused: 0, restarting: 0, unhealthy: 0, starting: 0, stopped: 0 })
  readonly property var groupList: svc ? svc.groups : []
  readonly property var shelf: svc ? svc.shelf : []
  readonly property bool alarm: svc ? svc.alarm : false
  readonly property bool manyRuntimes: {
    var seen = {}
    for (var i = 0; i < groupList.length; i++) seen[groupList[i].rt] = true
    return Object.keys(seen).length > 1
  }

  implicitHeight: column.implicitHeight

  // ---- page state -----------------------------------------------------------------
  property string page: "main"          // main | project | detail | ports | disk | events | settings
  property var trail: []                // pages to go back to
  property string detailId: ""
  property string detailTab: "overview" // overview | logs | env | top
  property string projectKey: ""
  property string mode: "all"           // all | running | top
  property string filterText: ""
  property var expanded: ({})           // group key -> bool, where the user chose
  property string cursorKey: ""         // keyboard cursor: "g:<group key>" or "c:<container id>"
  property string confirm: ""           // the action waiting for a second click
  property string notice: ""
  property var hovered: null            // the yard block under the mouse: {c, g}

  // one container
  property var logLines: []
  property string logFor: ""
  property string logFilter: ""
  property int logCount: 100
  property bool logPaused: false
  property var info: null               // details of detailId: env, networks, health...
  property bool revealEnv: false
  property var procs: []

  // disk
  property string diskTab: "overview"   // overview | images | volumes
  property string diskRt: ""
  property var disk: null
  property var inventory: null
  property var engines: null            // Settings: [{rt, name, version, state, summary, switches, facts, actions, contexts, warnings}]
  property bool enginesBusy: false
  property string settingsTab: "general"   // general | <runtime>
  property bool measuring: false
  property string working: ""           // the clean-up or removal that runs
  property int stamp: 0

  readonly property var detail: svc && detailId ? svc.find(detailId) : null
  readonly property var project: {
    if (!projectKey) return null
    for (var i = 0; i < groupList.length; i++) if (groupList[i].key === projectKey) return groupList[i]
    for (var j = 0; j < shelf.length; j++) if (shelf[j].key === projectKey)
      return { key: shelf[j].key, rt: shelf[j].rt, name: shelf[j].name, workdir: shelf[j].workdir, compose: true,
               standalone: false, containers: [], total: 0, running: 0, bad: 0, cpu: 0, mem: 0, shelved: true }
    return null
  }

  onOpenedChanged: {
    if (opened) yard.wave++
    else reset()
  }
  onDetailChanged: if (page === "detail" && !detail) back()
  onProjectChanged: if (page === "project" && !project) back()

  // ---- navigation -----------------------------------------------------------------

  function clearPage() {
    closeMenu()
    stamp++
    confirm = ""
    notice = ""
    if (svc) svc.actionError = ""
    scrollTop()
    pageIn.restart()
  }

  function go(name) {
    var t = trail.slice()
    t.push({ page: page, detailId: detailId, projectKey: projectKey })
    trail = t
    clearPage()
    page = name
    if (name === "disk") { diskTab = "overview"; measure() }
  }

  // false when there is nowhere to go back to: the host closes the panel.
  function back() {
    if (svc && svc.composeAsk) { svc.answerCompose(false); return true }
    if (menu) { closeMenu(); return true }
    if (filterText !== "" && page === "main") { filterText = ""; return true }
    if (trail.length === 0) return false
    var t = trail.slice(), last = t.pop()
    trail = t
    clearPage()
    detailId = last.detailId
    projectKey = last.projectKey
    page = last.page
    if (page === "detail") { detailTab = "overview"; loadDetail() }
    return true
  }

  function reset() {
    trail = []
    clearPage()
    page = "main"
    detailId = ""
    projectKey = ""
    filterText = ""
    cursorKey = ""
    hovered = null
  }

  function show(id) {
    if (!svc || !svc.find(id)) return
    if (page === "detail" && detailId === id) return
    var t = trail.slice()
    t.push({ page: page, detailId: detailId, projectKey: projectKey })
    trail = t
    clearPage()
    detailId = id
    detailTab = "overview"
    page = "detail"
    loadDetail()
  }

  function showProject(key) {
    if (!key || (page === "project" && projectKey === key)) return
    var t = trail.slice()
    t.push({ page: page, detailId: detailId, projectKey: projectKey })
    trail = t
    clearPage()
    projectKey = key
    page = "project"
  }

  function loadDetail() {
    logLines = []
    logFor = ""
    logFilter = ""
    logPaused = false
    info = null
    revealEnv = false
    procs = []
    loadLogs()
    loadInfo()
  }

  function say(text) { notice = text; noticeTimer.restart() }

  // ---- settings: the engines --------------------------------------------------------
  function loadEngines() {
    if (!svc || enginesBusy) return
    enginesBusy = true
    svc.query("engine", [], function(r) {
      root.enginesBusy = false
      if (r.ok && r.engines) root.engines = r.engines
      else {
        if (!root.engines) root.engines = []
        if (root.svc) root.svc.actionError = r.error || "failed"
      }
    })
  }

  // Docker's switches need root: they open a terminal where sudo asks. The rest answers here.
  function engineAnswer(r) {
    if (r.terminal) { closeRequested(); return }
    if (!r.ok && svc) svc.actionError = r.error || "failed"
    loadEngines()
  }
  function setEngine(rt, sw) {
    if (!svc) return
    svc.actionError = ""
    svc.query("engine-set", [rt, sw.key, sw.on ? "off" : "on"], engineAnswer)
  }
  function engineDo(rt, action) {
    if (!svc) return
    if (action.sure && !sure("engine:" + rt + ":" + action.key)) return
    svc.query("engine-do", [rt, action.key], engineAnswer)
  }
  function useContext(name) {
    if (!svc) return
    svc.actionError = ""
    svc.query("engine-context", ["docker", name], function(r) { root.engineAnswer(r); if (root.svc) root.svc.refresh() })
  }

  function openTerm(rt, kind, id) {
    if (!svc) return
    svc.actionError = ""
    svc.query("term", [rt, kind, id], function(r) {
      if (r.ok) root.closeRequested()
      else if (root.svc) root.svc.actionError = r.error || "failed"
    })
  }

  function openComposeTerm(verb, rt, name) {
    if (!svc) return
    svc.compose(verb, rt, name, function(r) { if (r.ok) root.closeRequested() })
  }

  function openFolder(path) {
    if (!svc) return
    svc.openPath(path, function(r) { if (r.ok) root.closeRequested() })
  }

  function shortPath(path) {
    var s = String(path || "")
    var h = root.svc ? root.svc.home : ""
    if (h && (s === h || s.indexOf(h + "/") === 0)) return "~" + s.slice(h.length)
    return s
  }

  // First click arms, the second one within a few seconds runs it.
  function sure(key) {
    if (confirm === key) { confirm = ""; return true }
    confirm = key
    confirmTimer.restart()
    return false
  }

  // ---- what is shown ----------------------------------------------------------------

  function isUp(c) { return c.state === "running" || c.state === "restarting" || c.state === "paused" }
  function isBad(c) { return c.health === "unhealthy" || c.state === "restarting" || c.state === "dead" }
  function isHot(c) { return !!c.live && c.cpu >= 80 }

  function matches(c, g, q) {
    if (!q) return true
    if (String(c.name).toLowerCase().indexOf(q) >= 0 || String(c.image).toLowerCase().indexOf(q) >= 0) return true
    if (g && String(g.name).toLowerCase().indexOf(q) >= 0) return true
    for (var i = 0; i < c.ports.length; i++) if (String(c.ports[i].host).indexOf(q.replace(/^:/, "")) === 0) return true
    return false
  }

  // [{g, list}]: the groups with the containers that pass the filter.
  readonly property var shown: {
    var q = filterText.trim().toLowerCase(), out = []
    for (var i = 0; i < groupList.length; i++) {
      var g = groupList[i]
      var list = g.containers.filter(function(c) { return root.matches(c, g, q) && (root.mode !== "running" || root.isUp(c)) })
      if (list.length > 0) out.push({ g: g, list: list })
    }
    return out
  }

  // Running containers, the busiest first.
  readonly property var topList: {
    var q = filterText.trim().toLowerCase(), out = []
    groupList.forEach(function(g) { g.containers.forEach(function(c) { if (root.isUp(c) && root.matches(c, g, q)) out.push(c) }) })
    out.sort(function(a, b) { return (b.cpu || 0) - (a.cpu || 0) || (b.mem || 0) - (a.mem || 0) })
    return out
  }

  // Every published port: [{host, container, proto, local, c, clash}].
  readonly property var portList: {
    var out = [], seen = {}
    groupList.forEach(function(g) { g.containers.forEach(function(c) { c.ports.forEach(function(p) {
      var pk = p.host + ":" + p.proto
      out.push({ host: p.host, container: p.container, proto: p.proto, local: p.local, c: c, clash: false })
      if (root.isUp(c)) seen[pk] = (seen[pk] || 0) + 1
    }) }) })
    out.forEach(function(p) { p.clash = root.isUp(p.c) && (seen[p.host + ":" + p.proto] > 1) })
    out.sort(function(a, b) { return (root.isUp(b.c) ? 1 : 0) - (root.isUp(a.c) ? 1 : 0) || a.host - b.host })
    return out
  }

  // Memory per project, for the share bar: [{name, tint, mem}].
  readonly property var memShares: {
    var out = []
    groupList.forEach(function(g) {
      if (g.mem > 0) out.push({ name: g.standalone ? "standalone" : g.name, tint: root.projectColor(g.name), mem: g.mem })
    })
    out.sort(function(a, b) { return b.mem - a.mem })
    return out
  }

  function isOpen(g) {
    if (filterText.trim() !== "") return true
    var v = expanded[g.key]
    return v === undefined ? (g.running > 0 || groupList.length === 1) : v
  }

  function toggleGroup(g) {
    var e = Object.assign({}, expanded)
    e[g.key] = !isOpen(g)
    expanded = e
  }

  function ids(g, pick) { return g.containers.filter(pick).map(function(c) { return c.id }) }

  // ---- colours ----------------------------------------------------------------------

  // Each project its own hue, a step away from the theme's accent, the same for every session.
  function projectColor(name) {
    if (!name) return Qt.alpha(fg, 0.8)
    var h = 7
    for (var i = 0; i < name.length; i++) h = (h * 31 + name.charCodeAt(i)) >>> 0
    var hue = (Math.max(0, liveColor.hslHue) + (h % 11) / 11) % 1
    var sat = Math.min(0.85, Math.max(0.5, liveColor.hslSaturation))
    var light = lightTheme ? 0.42 : Math.min(0.72, Math.max(0.58, liveColor.hslLightness))
    return Qt.hsla(hue, sat, light, 1)
  }

  function stateColor(c) {
    if (!c) return muted
    if (isBad(c)) return accentColor
    if (c.state === "paused" || c.health === "starting") return warnColor
    if (c.state === "running") return projectColor(c.project)
    return muted
  }

  // ---- texts ------------------------------------------------------------------------

  // "worker" inside project "infra" instead of "infra-worker-1".
  function shortName(c, g) {
    if (!c.project) return c.name
    var twins = 0
    if (c.service && g) for (var i = 0; i < g.containers.length; i++) if (g.containers[i].service === c.service) twins++
    if (c.service && twins <= 1) return c.service
    var n = String(c.name)
    return n.indexOf(c.project) === 0 && n.length > c.project.length + 1 ? n.slice(c.project.length + 1) : n
  }

  function shortImage(image) {
    var s = String(image)
    if (/^sha256:/.test(s)) return s.slice(7, 19)
    return s.replace(/^(docker\.io\/library\/|docker\.io\/)/, "")
  }

  function portText(c) {
    return c.ports.slice(0, 3).map(function(p) { return ":" + p.host }).join(" ") + (c.ports.length > 3 ? " …" : "")
  }

  function stateText(c) {
    if (c.state === "running") return c.health === "unhealthy" ? "unhealthy" : c.health === "starting" ? "starting" : "running"
    if (c.state === "restarting") return "restarting"
    if (c.state === "paused") return "paused"
    if (c.state === "created") return "never started"
    return c.oom ? "out of memory" : c.exitCode === 0 ? "stopped" : "exit " + c.exitCode
  }

  // The line under a name, as columns that line up from row to row.
  function captionParts(c) {
    var p = { first: "", second: "", badge: "", image: shortImage(c.image) }
    if (c.state === "running") {
      p.first = "up " + svc.span(c.started)
      if (c.ports.length) p.second = ":" + c.ports[0].host + (c.ports.length > 1 ? "+" + (c.ports.length - 1) : "")
      if (c.health === "unhealthy" || c.health === "starting") p.badge = c.health
    } else if (c.state === "restarting") {
      p.first = "restarting"
      p.second = c.restarts > 0 ? c.restarts + " times" : ""
    } else {
      p.first = c.state === "created" ? "new" : c.state === "paused" ? "paused" : c.oom ? "oom killed" : c.exitCode === 0 ? "stopped" : "exit " + c.exitCode
      if ((c.state === "exited" || c.state === "dead") && c.finished) p.second = svc.ago(c.finished).replace(/ ago$/, "")
    }
    return p
  }

  readonly property var eventGlyphs: ({ started: "󰐊", stopped: "󰓛", crashed: "󰅚", unhealthy: "󰀦", oom: "󰍛", removed: "󰆴", recovered: "󰄬" })
  function eventLine(e) {
    var what = { started: "started", stopped: "stopped", crashed: "crashed with exit " + e.exit,
                 unhealthy: "health check failed", oom: "ran out of memory", removed: "removed",
                 recovered: "healthy again" }[e.kind] || e.kind
    return what + " · " + svc.ago(e.t)
  }

  // A log line as {text, level}: JSON lines are flattened to "event key=value", the level is guessed.
  function logEntry(line) {
    var raw = String(line), textOut = raw, level = ""
    if (textOut.charAt(0) === "{") {
      try {
        var o = JSON.parse(textOut)
        if (o && typeof o === "object" && !Array.isArray(o)) {
          level = String(o.level || o.severity || o.lvl || "").toLowerCase()
          var rawHead = o.event !== undefined ? o.event : (o.message !== undefined ? o.message : o.msg)
          var head = rawHead == null ? "" : (typeof rawHead === "object" ? JSON.stringify(rawHead) : String(rawHead))
          var rest = []
          Object.keys(o).forEach(function(k) {
            if (["level", "severity", "lvl", "event", "message", "msg", "timestamp", "time", "ts"].indexOf(k) >= 0) return
            var v = o[k]
            rest.push(k + "=" + (typeof v === "object" ? JSON.stringify(v) : v))
          })
          var flat = (head ? head + (rest.length ? "  " : "") : "") + rest.join(" ")
          if (flat) textOut = flat
        }
      } catch (e) {}
    }
    if (!level) {
      if (/\b(error|err|fatal|panic|critical|exception|traceback)\b/i.test(textOut)) level = "error"
      else if (/\bwarn(ing)?\b/i.test(textOut)) level = "warning"
      else if (/\b(debug|trace)\b/i.test(textOut)) level = "debug"
    }
    if (/^(err|fatal|crit|panic)/.test(level)) level = "error"
    else if (/^warn/.test(level)) level = "warning"
    else if (/^(debug|trace)/.test(level)) level = "debug"
    else if (level !== "error" && level !== "warning" && level !== "debug") level = ""
    return { text: textOut, level: level }
  }

  readonly property var logShown: {
    var q = logFilter.trim().toLowerCase()
    var out = []
    for (var i = 0; i < logLines.length; i++) {
      if (q && String(logLines[i]).toLowerCase().indexOf(q) < 0) continue
      out.push(logEntry(logLines[i]))
    }
    return out
  }

  // ---- loading ----------------------------------------------------------------------

  function loadLogs() {
    if (!svc || !detail) return
    var id = detail.id
    svc.query("logs", [detail.rt, id, logCount], function(r) {
      if (root.detailId !== id) return
      if (r.ok && Array.isArray(r.lines)) { root.logLines = r.lines; root.logFor = id }
    })
  }

  function loadInfo() {
    if (!svc || !detail) return
    var id = detail.id
    svc.query("details", [detail.rt, id], function(r) { if (root.detailId === id && r.ok) root.info = r })
  }

  function loadProcs() {
    if (!svc || !detail || detail.state !== "running") { procs = []; return }
    var id = detail.id
    svc.query("top", [detail.rt, id], function(r) { if (root.detailId === id) root.procs = r.ok ? r.rows : [] })
  }

  function okRuntimes() { return svc ? svc.runtimes.filter(function(r) { return r.ok }) : [] }

  function measure() {
    if (!svc) return
    var list = okRuntimes()
    if (!diskRt || !list.some(function(r) { return r.key === diskRt })) diskRt = list.length ? list[0].key : ""
    var needInv = diskTab !== "overview" && diskRt !== ""
    var pending = 1 + (needInv ? 1 : 0)
    measuring = true
    var s = ++stamp
    function doneOne() {
      if (root.stamp !== s) return
      pending--
      if (pending <= 0) root.measuring = false
    }
    svc.query("df", [], function(r) {
      if (root.stamp !== s) return
      root.disk = r.ok ? r.disk : null
      if (!r.ok && root.svc) root.svc.actionError = r.error || "failed"
      doneOne()
    })
    if (needInv) svc.query("inventory", [diskRt], function(r) {
      if (root.stamp !== s) return
      root.inventory = r.ok ? r : null
      if (!r.ok && root.svc) root.svc.actionError = r.error || "failed"
      doneOne()
    })
  }

  function pickDiskTab(tab) {
    diskTab = tab
    confirm = ""
    if (tab !== "overview" && (!inventory || inventory.rt !== diskRt)) { inventory = null; measure() }
  }

  function prune(rt, kind) {
    if (!svc || working !== "") return
    if (!sure("prune:" + rt + ":" + kind)) return
    working = "prune:" + rt + ":" + kind
    svc.query("prune", [rt, kind], function(r) {
      root.working = ""
      if (!r.ok) { if (root.svc) root.svc.actionError = r.error || "failed"; return }
      root.say(r.reclaimed ? "Freed " + r.reclaimed : "Done")
      if (root.svc) root.svc.refresh()
      if (root.page === "disk") root.measure()
    })
  }

  function removeThing(action, id, label) {
    if (!svc || !diskRt || working !== "") return
    var rt = diskRt
    var key = action + ":" + rt + ":" + id
    if (!sure(key)) return
    working = key
    svc.query(action, [rt, id], function(r) {
      root.working = ""
      if (!r.ok) { if (root.svc) root.svc.actionError = r.error || "failed"; return }
      root.say("Removed " + label)
      if (root.page === "disk") root.measure()
    })
  }

  readonly property var diskKinds: [
    { k: "containers", title: "Stopped containers", glyph: "󰆧", what: "Removes every stopped container. Their volumes stay.", clean: true },
    { k: "images", title: "Unused images", glyph: "󰋩", what: "Removes every image no container uses. They are pulled or built again when needed.", clean: true },
    { k: "cache", title: "Build cache", glyph: "󰣪", what: "Removes cached build layers. The next build takes longer.", clean: true },
    { k: "volumes", title: "Volumes", glyph: "󰋊", what: "Volumes hold data: remove single ones under Volumes.", clean: false }
  ]

  // ---- keyboard ---------------------------------------------------------------------

  readonly property var navKeys: {
    var out = []
    if (page !== "main") return out
    if (mode === "top") { topList.forEach(function(c) { out.push("c:" + c.id) }); return out }
    shown.forEach(function(s) {
      out.push("g:" + s.g.key)
      if (root.isOpen(s.g)) s.list.forEach(function(c) { out.push("c:" + c.id) })
    })
    return out
  }

  function move(dx, dy) {
    if (menu) {
      var rows = []
      for (var m = 0; m < menuItems.length; m++) if (!menuItems[m].line) rows.push(m)
      if (dy !== 0 && rows.length > 0) {
        var at = rows.indexOf(menuIndex)
        menuIndex = rows[(at < 0 ? (dy > 0 ? 0 : rows.length - 1) : at + dy + rows.length) % rows.length]
      }
      return
    }
    if (page !== "main" || navKeys.length === 0) return
    var i = navKeys.indexOf(cursorKey)
    if (dy !== 0) { cursorKey = navKeys[Math.max(0, Math.min(navKeys.length - 1, i < 0 ? (dy > 0 ? 0 : navKeys.length - 1) : i + dy))]; return }
    if (cursorKey.indexOf("g:") === 0) {
      var key = cursorKey.slice(2)
      for (var j = 0; j < groupList.length; j++) if (groupList[j].key === key && isOpen(groupList[j]) !== (dx > 0)) toggleGroup(groupList[j])
    }
  }

  function activate() {
    if (menu) { if (menuIndex >= 0 && menuItems[menuIndex]) runMenu(menuItems[menuIndex].key); return }
    if (page !== "main") return
    if (cursorKey.indexOf("c:") === 0) show(cursorKey.slice(2))
    else if (cursorKey.indexOf("g:") === 0) showProject(cursorKey.slice(2))
    else if (filterText.trim() !== "" && navKeys.length > 0) {
      var first = navKeys.filter(function(k) { return k.indexOf("c:") === 0 })[0]
      if (first) show(first.slice(2))
    }
  }

  // A printable key outside a text field: "/" starts filtering.
  function typed(text) {
    if (menu) return
    if (page === "main" && text === "m" && cursorKey !== "") { menuRequested(cursorKey); return }
    if (page === "main" && text === "/") filterField.forceActiveFocus()
    else if (page === "detail" && text === "/" && detailTab === "logs") logFilterField.forceActiveFocus()
  }

  // ---- right-click menu -----------------------------------------------------------
  // One menu for a container and one for a project, on every place they show up.
  // It keeps only ids, so its rows follow the container as its state changes.

  property var menu: null               // { kind: "container" | "project", id, x, y }
  property int menuIndex: -1            // the row under the keyboard cursor
  property string menuArmed: ""         // the row waiting for a second click

  readonly property var menuContainer: menu && menu.kind === "container" && svc ? svc.find(menu.id) : null
  readonly property var menuGroup: {
    if (!menu) return null
    for (var i = 0; i < groupList.length; i++) {
      var g = groupList[i]
      if (menu.kind === "project" && g.key === menu.id) return g
      if (menu.kind === "container") for (var j = 0; j < g.containers.length; j++) if (g.containers[j].id === menu.id) return g
    }
    return null
  }
  onMenuContainerChanged: if (menu && menu.kind === "container" && !menuContainer) closeMenu()
  onMenuGroupChanged: if (menu && menu.kind === "project" && !menuGroup) closeMenu()

  readonly property var menuItems: {
    var out = []
    function add(key, text, sure) { out.push({ key: key, text: text, sure: !!sure }) }
    function line() { if (out.length > 0 && !out[out.length - 1].line) out.push({ line: true }) }
    var c = menuContainer, g = menuGroup
    if (c) {
      var up = isUp(c), running = c.state === "running"
      if (!(page === "detail" && detailId === c.id)) add("open", "Open")
      if (up && c.ports.length > 0) add("port", "Open localhost:" + c.ports[0].host)
      if (running) { add("logs", "Follow logs"); add("shell", "Open a shell") }
      line()
      if (up) add("restart", "Restart")
      add(up ? "stop" : "start", up ? "Stop" : "Start")
      if (running) add("pause", "Pause")
      if (c.state === "paused") add("unpause", "Resume")
      if (up) add("kill", "Kill", true)
      line()
      add("copyName", "Copy name")
      add("copyId", "Copy ID")
      add("copyImage", "Copy image")
      if (g && !g.standalone && !(page === "project" && projectKey === g.key)) add("project", "Go to " + String(g.name).slice(0, 40))
      if (!up) { line(); add("remove", "Remove", true) }
    } else if (g && menu.kind === "project") {
      var stopped = g.containers.some(function(x) { return !isUp(x) })
      if (!(page === "project" && projectKey === g.key)) add("openProject", "Open")
      if (g.compose) add("up", "Up")
      else if (stopped) add("startAll", "Start all")
      if (g.running > 0) { add("restartAll", "Restart"); add("stopAll", "Stop") }
      if (g.compose) add("down", "Down", true)
      line()
      if (g.compose) { add("composeLogs", "Follow logs"); add("pull", "Pull images"); add("build", "Rebuild") }
      if (g.workdir) add("folder", "Open folder")
      if (!g.standalone) add("copyProject", "Copy name")
      var gone = g.containers.filter(function(x) { return !root.isUp(x) }).length
      if (gone > 0) {
        line()
        add("removeStopped", gone === g.containers.length ? (gone === 1 ? "Remove" : "Remove all " + gone) : "Remove " + gone + " stopped", true)
      }
    }
    while (out.length > 0 && out[out.length - 1].line) out.pop()
    return out
  }

  // `item` and the point in it where the menu should open.
  function openMenu(kind, id, item, px, py) {
    if (!id || !item) return
    var p = item.mapToItem(root, px, py)
    menuIndex = -1
    menuArmed = ""
    menu = { kind: kind, id: id, x: p.x, y: p.y }
  }

  function closeMenu() {
    if (!menu) return
    menu = null
    menuIndex = -1
    menuArmed = ""
  }

  function runMenu(key) {
    var c = menuContainer, g = menuGroup, item = null
    for (var i = 0; i < menuItems.length; i++) if (menuItems[i].key === key) item = menuItems[i]
    if (!item || !svc || (!c && !g)) { closeMenu(); return }
    if (item.sure && menuArmed !== key) { menuArmed = key; menuIndex = menuItems.indexOf(item); return }
    closeMenu()
    if (c) {
      var name = c.name
      if (key === "open") show(c.id)
      else if (key === "port") { if (c.ports && c.ports.length > 0) { svc.openPort(c.ports[0].host); closeRequested() } }
      else if (key === "logs" || key === "shell") openTerm(c.rt, key, c.id)
      else if (key === "remove") svc.act("remove", c.rt, [c.id], function(r) { if (r.ok) root.say("Removed " + name) })
      else if (["start", "stop", "restart", "pause", "unpause", "kill"].indexOf(key) >= 0) svc.act(key, c.rt, [c.id])
      else if (key === "copyName") { svc.copy(c.name); say("Copied name") }
      else if (key === "copyId") { svc.copy(c.id); say("Copied ID") }
      else if (key === "copyImage") { svc.copy(c.image); say("Copied image") }
      else if (key === "project" && g) showProject(g.key)
      return
    }
    if (key === "openProject") showProject(g.key)
    else if (key === "up" || key === "down") svc.compose(key, g.rt, g.name)
    else if (key === "startAll") svc.act("start", g.rt, ids(g, function(x) { return !root.isUp(x) }))
    else if (key === "restartAll") svc.act("restart", g.rt, ids(g, isUp))
    else if (key === "stopAll") svc.act("stop", g.rt, ids(g, isUp))
    else if (key === "composeLogs" || key === "pull" || key === "build") {
      openComposeTerm(key === "composeLogs" ? "logs" : key, g.rt, g.name)
    }
    else if (key === "folder") openFolder(g.workdir)
    else if (key === "copyProject") { svc.copy(g.name); say("Copied name") }
    else if (key === "removeStopped") {
      var label = g.name, dead = ids(g, function(x) { return !root.isUp(x) })
      svc.act("remove", g.rt, dead, function(r) { if (r.ok) root.say("Removed " + dead.length + " from " + label) })
    }
  }

  TextMetrics { id: captionMetrics; text: "0"; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
  Timer { id: noticeTimer; interval: 5000; onTriggered: root.notice = "" }
  Timer {
    interval: 4000
    repeat: true
    triggeredOnStart: true
    running: root.opened && root.page === "settings"
    onTriggered: root.loadEngines()
  }
  Timer { id: confirmTimer; interval: 4000; onTriggered: root.confirm = "" }
  Timer {
    interval: 2500
    repeat: true
    running: root.opened && root.page === "detail" && !!root.detail
    onTriggered: {
      if (root.detailTab === "top") root.loadProcs()
      else if (!root.logPaused && (root.detailTab === "logs" || root.detailTab === "overview")) root.loadLogs()
    }
  }

  // The page comes in with a short fade and a small rise.
  ParallelAnimation {
    id: pageIn
    NumberAnimation { target: column; property: "opacity"; from: 0; to: 1; duration: Style.duration(160); easing.type: Easing.OutCubic }
    NumberAnimation { target: columnShift; property: "y"; from: Style.space(8); to: 0; duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
  }

  // ---- small building blocks ----------------------------------------------------

  component Caption: Text {
    color: root.muted
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    textFormat: Text.PlainText
    elide: Text.ElideRight
  }

  component BodyText: Text {
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    textFormat: Text.PlainText
    elide: Text.ElideRight
  }

  component Glyph: Text {
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.icon
    textFormat: Text.PlainText
  }

  component Note: Text {
    color: root.muted
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    textFormat: Text.PlainText
    wrapMode: Text.WordWrap
  }

  component Head: PanelSectionHeader {
    foreground: root.fg
    fontFamily: root.fontFamily
  }

  component IconButton: PanelActionButton {
    fontSize: Style.font.body
    foreground: root.fg
    fontFamily: root.fontFamily
  }

  component Btn: Button {
    fontSize: Style.font.bodySmall
    foreground: root.fg
    fontFamily: root.fontFamily
    bordered: true
    opacity: enabled ? 1 : 0.4
  }

  // A row of choices where one is picked: tabs and view modes.
  component Chips: Row {
    id: chips
    property var options: []          // [{k, t}]
    property string value: ""
    signal picked(string key)
    spacing: Style.space(4)
    Repeater {
      model: chips.options
      Button {
        required property var modelData
        text: UiText.sharedText(modelData.t)
        selected: chips.value === modelData.k
        fontSize: Style.font.bodySmall
        foreground: root.fg
        fontFamily: root.fontFamily
        bordered: true
        onClicked: chips.picked(modelData.k)
      }
    }
  }

  // A thin bar: how full, or how much can go.
  component Meter: Rectangle {
    property real value: 0
    property color tint: root.fg
    height: Math.max(Style.space(3), Math.round(Style.spacing.controlHeight * 0.1))
    radius: height / 2
    color: Qt.alpha(root.fg, 0.15)
    Rectangle {
      width: Math.max(parent.height, parent.width * Math.max(0, Math.min(1, parent.value)))
      height: parent.height
      radius: height / 2
      color: parent.tint
      Behavior on width { NumberAnimation { duration: Style.duration(300); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
    }
  }

  // The state of one container: a dot, with a ring that breathes while it is
  // coming up, restarting or being worked on.
  component StateDot: Item {
    id: dot
    property var c: null
    property bool busy: false
    readonly property color tint: root.stateColor(c)
    readonly property bool up: !!c && root.isUp(c)
    readonly property bool moving: busy || (!!c && (c.state === "restarting" || c.health === "starting"))
    implicitWidth: Style.space(16)
    implicitHeight: Style.space(16)

    Rectangle {
      id: ring
      anchors.centerIn: parent
      width: core.width
      height: width
      radius: width / 2
      color: "transparent"
      border.color: dot.tint
      border.width: 1
      visible: dot.moving && root.opened && Style.duration(100) > 0
      ParallelAnimation {
        running: ring.visible
        loops: Animation.Infinite
        NumberAnimation { target: ring; property: "scale"; from: 1; to: 2.2; duration: Style.duration(1100); easing.type: Easing.OutCubic }
        NumberAnimation { target: ring; property: "opacity"; from: 0.8; to: 0; duration: Style.duration(1100); easing.type: Easing.OutCubic }
      }
    }
    Rectangle {
      id: core
      anchors.centerIn: parent
      width: Style.space(8)
      height: width
      radius: width / 2
      color: dot.up ? dot.tint : "transparent"
      border.color: dot.tint
      border.width: dot.up ? 0 : Math.max(1, Style.space(1.5))
      Behavior on color { ColorAnimation { duration: Style.duration(200) } }
    }
  }

  // CPU or memory: the number counting towards its value, and the last two minutes behind it.
  component StatTile: Rectangle {
    id: tile
    property string label: ""
    property real value: 0
    property bool live: true
    property bool bytes: false
    property string sub: ""
    property var values: []
    property real floorValue: 0
    property color tint: root.liveColor
    property real shownValue: value
    Behavior on shownValue { NumberAnimation { duration: Style.duration(500); easing.type: Easing.OutCubic } }
    implicitHeight: Style.space(72)
    radius: Style.cornerRadius
    color: Qt.alpha(tile.tint, 0.07)
    border.width: 1
    border.color: Qt.alpha(tile.tint, 0.22)
    clip: true

    Spark {
      anchors.fill: parent
      anchors.topMargin: Style.space(26)
      values: tile.values
      floorValue: tile.floorValue
      tint: tile.tint
      endDot: true
    }
    Caption {
      anchors.left: parent.left
      anchors.top: parent.top
      anchors.margins: Style.space(8)
      text: tile.label + (tile.sub ? "  " + tile.sub : "")
      font.bold: true
      font.letterSpacing: 1.2
    }
    Text {
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: Style.space(5)
      anchors.rightMargin: Style.space(8)
      text: !tile.live ? "…" : tile.bytes ? root.svc.size(tile.shownValue) : root.svc.percent(tile.shownValue)
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.subtitle
      font.bold: true
      textFormat: Text.PlainText
    }
  }

  // Back arrow and title of a page behind the main one.
  component PageHeader: Item {
    id: pageHeader
    property string title: ""
    property string subtitle: ""
    property color subtitleColor: root.muted
    property color mark: "transparent"       // the project's colour, when there is one
    default property alias extra: extras.data
    width: parent ? parent.width : 0
    implicitHeight: Math.max(backButton.height, titles.implicitHeight)
    PanelActionButton {
      id: backButton
      anchors.left: parent.left
      anchors.verticalCenter: parent.verticalCenter
      iconText: "󰅁"
      tooltipText: "Back"
      foreground: root.fg
      fontFamily: root.fontFamily
      onClicked: if (!root.back()) root.closeRequested()
    }
    Rectangle {
      id: markBar
      visible: pageHeader.mark.a > 0
      anchors.left: backButton.right
      anchors.leftMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      width: visible ? Style.space(4) : 0
      height: titles.implicitHeight - Style.space(4)
      radius: width / 2
      color: pageHeader.mark
    }
    Column {
      id: titles
      anchors.left: markBar.right
      anchors.leftMargin: Style.space(8)
      anchors.right: extras.left
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)
      Text {
        width: parent.width
        text: pageHeader.title
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
        textFormat: Text.PlainText
        elide: Text.ElideMiddle
      }
      Text {
        visible: text !== ""
        width: parent.width
        text: pageHeader.subtitle.toUpperCase()
        color: pageHeader.subtitleColor
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 1.2
        textFormat: Text.PlainText
        elide: Text.ElideRight
      }
    }
    Row {
      id: extras
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)
    }
  }

  // ---- Settings page ----
  component SettingsHeading: Text {
    width: parent ? parent.width : 0
    color: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    font.bold: true
    textFormat: Text.PlainText
  }

  // A setting: what it is and what it does on the left, its control on the right.
  component SettingRow: Item {
    id: setting
    property string label: ""
    property string hint: ""
    default property alias content: holder.data
    width: parent ? parent.width : 0
    implicitHeight: Math.max(words.implicitHeight, holder.height) + Style.space(4)
    Column {
      id: words
      anchors.left: parent.left
      anchors.right: holder.left
      anchors.rightMargin: Style.space(14)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(2)
      BodyText { width: parent.width; text: setting.label; wrapMode: Text.WordWrap; elide: Text.ElideNone }
      Note { visible: text !== ""; width: parent.width; text: setting.hint }
    }
    Item {
      id: holder
      anchors.right: parent.right
      anchors.rightMargin: Style.space(2)
      anchors.verticalCenter: parent.verticalCenter
      width: childrenRect.width
      height: childrenRect.height
    }
  }

  component Switch: ToggleSwitch {
    foreground: root.fg
  }

  // An engine at a glance; a click opens its tab.
  component EngineTile: Rectangle {
    id: tile
    property var e: ({})
    readonly property bool good: !!e.ok && ["active", "running", "rootless", "rootful", "remote"].indexOf(e.state) >= 0
    readonly property color ink: good ? root.liveColor : root.accentColor
    readonly property bool picked: root.settingsTab === e.rt
    implicitHeight: tileBody.implicitHeight + Style.space(18)
    radius: Style.cornerRadius
    color: Qt.alpha(tile.ink, tileMouse.containsMouse || tile.picked ? 0.12 : 0.06)
    border.width: 1
    border.color: Qt.alpha(tile.picked ? tile.ink : root.fg, tile.picked ? 0.5 : 0.14)
    clip: true
    Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 1; height: Style.space(2); color: tile.ink }
    Column {
      id: tileBody
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: Style.space(9)
      anchors.topMargin: Style.space(10)
      spacing: Style.space(2)
      BodyText { width: parent.width; text: (tile.e.name || "") + (tile.e.ok ? "  " + tile.e.version : ""); font.bold: true }
      Caption {
        width: parent.width
        color: root.fg
        font.bold: true
        text: (tile.good ? "󰄬 " : "󰀦 ") + (!tile.e.ok ? "No answer" : tile.e.state === "active" ? "Running"
          : (tile.e.state || "").charAt(0).toUpperCase() + (tile.e.state || "").slice(1))
      }
      Caption { width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; height: implicitHeight / Math.max(1, lineCount) * 2; text: tile.e.ok ? tile.e.summary : tile.e.error || "" }
    }
    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.settingsTab = tile.e.rt
    }
  }

  // "Image   nginx:alpine": click copies the value.
  component Fact: Item {
    id: fact
    property string label: ""
    property string value: ""
    property string copyValue: value
    width: parent ? parent.width : 0
    visible: value !== ""
    implicitHeight: factValue.implicitHeight + Style.space(2)
    Caption { id: factLabel; anchors.left: parent.left; width: Style.space(84); text: fact.label }
    Caption {
      id: factValue
      anchors.left: factLabel.right
      anchors.right: parent.right
      color: factMouse.containsMouse ? root.liveColor : root.fg
      text: fact.value
      wrapMode: Text.WrapAnywhere
      elide: Text.ElideNone
      maximumLineCount: 3
    }
    MouseArea {
      id: factMouse
      anchors.fill: factValue
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: { root.svc.copy(fact.copyValue); root.say("Copied " + fact.label.toLowerCase()) }
    }
  }

  // One container in a list.
  component ContainerRow: CursorSurface {
    id: row
    property var c: null
    property var g: null
    property bool flat: false       // outside its project: say which one
    readonly property bool busy: !!c && !!root.svc && !!root.svc.busyIds[c.id]
    readonly property bool up: !!c && root.isUp(c)
    readonly property bool live: !!c && !!c.live
    readonly property var parts: c ? root.captionParts(c) : ({ first: "", second: "", badge: "", image: "" })
    width: parent ? parent.width : 0
    foreground: root.fg
    hasCursor: hover.hovered
    current: !!c && root.cursorKey === "c:" + c.id
    implicitHeight: rowText.implicitHeight + Style.space(10)

    HoverHandler { id: hover }
    MouseArea {
      anchors.fill: parent
      cursorShape: Qt.PointingHandCursor
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onClicked: function(mouse) {
        if (!row.c) return
        if (mouse.button === Qt.RightButton) root.openMenu("container", row.c.id, row, mouse.x, mouse.y)
        else root.show(row.c.id)
      }
    }
    Connections {
      target: root
      enabled: row.current
      function onMenuRequested(key) { if (row.c && key === "c:" + row.c.id) root.openMenu("container", row.c.id, row, rowText.x, row.height) }
    }

    StateDot {
      id: rowDot
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      c: row.c
      busy: row.busy
    }
    Column {
      id: rowText
      anchors.left: rowDot.right
      anchors.leftMargin: Style.space(8)
      anchors.right: side.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)
      Row {
        width: parent.width
        spacing: Style.space(6)
        BodyText {
          id: rowName
          width: Math.min(implicitWidth, parent.width - (rowHot.visible ? rowHot.width + parent.spacing : 0)
            - (rowBadge.visible ? rowBadge.width + parent.spacing : 0))
          text: row.c ? (row.flat ? row.c.name : root.shortName(row.c, row.g)) : ""
          opacity: row.up ? 1 : 0.7
          elide: Text.ElideMiddle
        }
        Caption {
          id: rowBadge
          visible: row.parts.badge !== ""
          anchors.baseline: rowName.baseline
          text: row.parts.badge.toUpperCase()
          color: row.parts.badge === "unhealthy" ? root.accentColor : root.warnColor
          font.bold: true
          font.letterSpacing: 1.2
        }
        Glyph {
          id: rowHot
          visible: !!row.c && root.isHot(row.c)
          anchors.verticalCenter: parent.verticalCenter
          text: "󰈸"
          color: root.warnColor
          font.pixelSize: Style.font.body
        }
      }
      Row {
        id: facts
        readonly property real ch: captionMetrics.advanceWidth      // one character: the font is monospace
        width: parent.width
        spacing: ch * 2
        Caption { width: facts.ch * 10; text: row.parts.first; color: row.c && !row.up && root.isBad(row.c) ? root.accentColor : root.muted }
        Caption { width: facts.ch * 8; text: row.parts.second }
        Caption { width: Math.max(0, parent.width - facts.ch * 18 - facts.spacing * 2); text: row.parts.image; elide: Text.ElideMiddle }
      }
    }

    Item {
      id: side
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      width: Style.space(124)
      height: parent.height

      // Load, while nobody points at the row.
      Row {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        visible: opacity > 0
        opacity: row.live && !hover.hovered ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
        Spark {
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(52)
          height: Style.space(20)
          values: row.live ? row.c.cpuHist : []
          floorValue: 5
          tint: root.stateColor(row.c)
          lineWidth: 1.2
        }
        Column {
          anchors.verticalCenter: parent.verticalCenter
          width: Style.space(56)
          Caption { anchors.right: parent.right; color: root.fg; text: row.live ? root.svc.percent(row.c.cpu) : "" }
          Caption { anchors.right: parent.right; text: row.live ? root.svc.size(row.c.mem) : "" }
        }
      }

      // What you can do with it, under the mouse.
      Row {
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)
        visible: opacity > 0
        opacity: hover.hovered ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
        IconButton {
          visible: row.up && !!row.c && row.c.ports.length > 0
          iconText: "󰖟"
          tooltipText: row.c && row.c.ports.length ? "Open localhost:" + row.c.ports[0].host : ""
          onClicked: if (row.c && row.c.ports.length) { root.svc.openPort(row.c.ports[0].host); root.closeRequested() }
        }
        IconButton {
          visible: !!row.c && row.c.state === "running"
          iconText: "󰏌"
          tooltipText: "Follow the logs in a terminal"
          onClicked: if (row.c) root.openTerm(row.c.rt, "logs", row.c.id)
        }
        IconButton {
          visible: row.up
          iconText: "󰑐"
          tooltipText: "Restart"
          enabled: !row.busy
          onClicked: if (row.c && root.svc) root.svc.act("restart", row.c.rt, [row.c.id])
        }
        IconButton {
          iconText: row.up ? "󰓛" : "󰐊"
          tooltipText: row.up ? "Stop" : "Start"
          enabled: !row.busy
          onClicked: if (row.c && root.svc) root.svc.act(row.up ? "stop" : "start", row.c.rt, [row.c.id])
        }
      }
    }
  }

  // A text field for filtering, with a looking glass and Esc to leave.
  component Search: TextField {
    id: search
    signal finished()
    foreground: root.fg
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    Keys.onEscapePressed: function(event) { text = ""; search.finished(); event.accepted = true }
    Keys.onReturnPressed: function(event) { search.finished(); event.accepted = true }
  }

  // ---- the pages --------------------------------------------------------------------

  Item {
    id: columnShift
    width: parent.width
    height: column.implicitHeight

    Column {
      id: column
      width: parent.width
      spacing: Style.space(14)

      // ==================== MAIN ====================

      // ---------- Hero: mark · status · ports · disk · settings ----------
      Item {
        visible: root.page === "main"
        width: parent.width
        implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroButtons.implicitHeight)

        WharfIcon {
          id: heroIcon
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
          size: Style.font.display * 1.25
          color: root.fg
          alertColor: root.accentColor
          opacity: root.svc && root.svc.ok ? 1 : 0.5
          lit: root.counts.running
          bad: root.svc ? root.svc.bad : 0
          busy: root.opened && root.svc ? root.svc.busyCount > 0 : false
        }

        Column {
          id: heroLabels
          anchors.left: heroIcon.right
          anchors.leftMargin: Style.space(14)
          anchors.right: heroButtons.left
          anchors.rightMargin: Style.space(10)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)

          Text {
            text: "Wharf"
            color: root.fg
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
            textFormat: Text.PlainText
          }
          Text {
            width: parent.width
            text: root.svc ? root.svc.summary().toUpperCase() : ""
            color: root.alarm ? root.accentColor : root.muted
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 1.2
            textFormat: Text.PlainText
            elide: Text.ElideRight
          }
        }

        Row {
          id: heroButtons
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)
          PanelActionButton {
            visible: root.portList.length > 0
            iconText: "󰈀"
            tooltipText: "Ports: what listens where"
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.go("ports")
          }
          PanelActionButton {
            iconText: "󰋊"
            tooltipText: "Disk: clean up, images and volumes"
            foreground: root.fg
            fontFamily: root.fontFamily
            enabled: !!root.svc && root.svc.ok
            onClicked: root.go("disk")
          }
          PanelActionButton {
            iconText: "󰒓"
            tooltipText: "Settings"
            foreground: root.fg
            fontFamily: root.fontFamily
            onClicked: root.go("settings")
          }
        }
      }

      // ---------- The yard: every container as a block ----------
      Column {
        visible: root.page === "main" && root.counts.total > 0
        width: parent.width
        spacing: Style.space(6)

        Yard {
          id: yard
          width: parent.width
          ctx: root
          groups: root.groupList
          animate: root.opened
          onPicked: function(c) { root.show(c.id) }
          onMenu: function(c, item, px, py) { root.openMenu("container", c.id, item, px, py) }
          onPointed: function(c, g) { root.hovered = c ? { c: c, g: g } : null }
        }
        // The quay they stand on.
        Rectangle { width: parent.width; height: 1; color: Qt.alpha(root.fg, 0.18) }
        Caption {
          width: parent.width
          readonly property var h: root.hovered
          color: h ? root.fg : root.muted
          text: h ? [(h.g && !h.g.standalone ? h.g.name + " · " : "") + root.shortName(h.c, h.g), root.stateText(h.c),
                     h.c.live ? root.svc.percent(h.c.cpu) + " · " + root.svc.size(h.c.mem) : ""].filter(function(s) { return !!s }).join("  ·  ")
            : root.counts.total + (root.counts.total === 1 ? " container" : " containers") + " in "
              + root.groupList.length + (root.groupList.length === 1 ? " stack" : " stacks") + " · point at one"
        }
      }

      // ---------- Load of everything that runs ----------
      Column {
        visible: root.page === "main" && root.counts.running > 0
        width: parent.width
        spacing: Style.space(8)

        Row {
          id: tiles
          width: parent.width
          spacing: Style.space(8)
          readonly property real cellWidth: (width - spacing) / 2
          readonly property bool live: !!root.svc && root.svc.cpuHist.length > 0
          StatTile {
            width: tiles.cellWidth
            label: "CPU"
            live: tiles.live
            value: root.svc ? root.svc.cpu : 0
            values: root.svc ? root.svc.cpuHist : []
            floorValue: 10
            tint: root.liveColor
          }
          StatTile {
            width: tiles.cellWidth
            label: "MEMORY"
            live: tiles.live
            bytes: true
            value: root.svc ? root.svc.mem : 0
            values: root.svc ? root.svc.memHist : []
            floorValue: 64e6
            tint: root.liveColor
          }
        }

        // Who holds the memory: one segment per project.
        Row {
          id: shareBar
          visible: root.memShares.length > 1
          width: parent.width
          height: Style.space(6)
          spacing: Style.space(2)
          readonly property real total: root.memShares.reduce(function(a, s) { return a + s.mem }, 0)
          Repeater {
            model: root.memShares.length
            Rectangle {
              required property int index
              readonly property var s: root.memShares[index] || null
              height: parent.height
              radius: height / 2
              width: s && shareBar.total > 0 ? Math.max(height, (shareBar.width - shareBar.spacing * (root.memShares.length - 1)) * s.mem / shareBar.total) : 0
              color: s ? s.tint : "transparent"
              Behavior on width { NumberAnimation { duration: Style.duration(500); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
            }
          }
        }
        Flow {
          visible: shareBar.visible
          width: parent.width
          spacing: Style.space(12)
          Repeater {
            model: Math.min(5, root.memShares.length)
            Row {
              required property int index
              readonly property var s: root.memShares[index] || null
              spacing: Style.space(5)
              Rectangle { anchors.verticalCenter: parent.verticalCenter; width: Style.space(7); height: width; radius: width / 2; color: parent.s ? parent.s.tint : "transparent" }
              Caption { text: parent.s ? parent.s.name + " " + root.svc.size(parent.s.mem) : "" }
            }
          }
        }
      }

      // ---------- Runtimes that don't answer ----------
      Column {
        visible: root.page === "main" && !!root.svc && root.svc.seen
          && (root.svc.runtimes.length === 0 || root.svc.runtimes.some(function(r) { return !r.ok }) || root.counts.total === 0)
        width: parent.width
        spacing: Style.space(4)
        Note {
          visible: !!root.svc && root.svc.runtimes.length === 0
          width: parent.width
          text: "No Docker, Podman or nerdctl on this machine. Install one (omarchy install docker) and it shows up here."
        }
        Repeater {
          model: root.svc ? root.svc.runtimes.filter(function(r) { return !r.ok }) : []
          Note {
            required property var modelData
            width: parent.width
            text: modelData.error
          }
        }
        Note {
          visible: !!root.svc && root.svc.ok && root.counts.total === 0
          width: parent.width
          text: "No containers yet. Start one and it shows up here by itself."
        }
      }

      // ---------- In progress: a build, a pull or a compose run, also from a terminal ----------
      Column {
        visible: root.page === "main" && !!root.svc && root.svc.jobs.length > 0 && root.filterText === ""
        width: parent.width
        spacing: Style.space(2)

        Head { width: parent.width; text: "IN PROGRESS" }
        Repeater {
          model: root.page === "main" && root.svc ? root.svc.jobs : []
          CursorSurface {
            id: jobRow
            required property var modelData
            readonly property var j: modelData
            readonly property bool known: j.project && !!root.svc.groups.some(function(g) { return g.key === jobRow.j.key })
            width: parent.width
            foreground: root.fg
            hasCursor: jobHover.hovered && known
            implicitHeight: jobText.implicitHeight + Style.space(10)
            HoverHandler { id: jobHover }
            MouseArea {
              anchors.fill: parent
              enabled: jobRow.known
              cursorShape: Qt.PointingHandCursor
              onClicked: root.showProject(jobRow.j.key)
            }
            Glyph {
              id: jobGlyph
              anchors.left: parent.left
              anchors.leftMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              text: "󰑓"
              color: root.warnColor
              font.pixelSize: Style.font.body
              RotationAnimation on rotation {
                running: root.opened && jobRow.visible && Style.duration(100) > 0
                from: 0; to: 360; duration: Style.duration(1400); loops: Animation.Infinite
                onRunningChanged: if (!running) jobGlyph.rotation = 0
              }
            }
            Column {
              id: jobText
              anchors.left: jobGlyph.right
              anchors.leftMargin: Style.space(10)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)
              Row {
                width: parent.width
                spacing: Style.space(8)
                BodyText { id: jobName; text: jobRow.j.name; font.bold: true; width: Math.min(implicitWidth, parent.width * 0.5); elide: Text.ElideMiddle }
                Caption {
                  anchors.baseline: jobName.baseline
                  width: parent.width - jobName.width - parent.spacing
                  text: jobRow.j.phase + (jobRow.j.total > 0 ? " · step " + jobRow.j.done + " of " + jobRow.j.total : "")
                    + " · " + root.svc.span(jobRow.j.since)
                }
              }
              Meter {
                visible: jobRow.j.total > 0
                width: parent.width
                value: jobRow.j.total > 0 ? jobRow.j.done / jobRow.j.total : 0
                tint: root.warnColor
              }
            }
          }
        }
      }

      // ---------- Find and choose what to see ----------
      Item {
        visible: root.page === "main" && root.counts.total > 0
        width: parent.width
        implicitHeight: Math.max(filterField.implicitHeight, modeChips.implicitHeight)
        Search {
          id: filterField
          anchors.left: parent.left
          anchors.right: modeChips.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          placeholderText: "󰍉  Filter by name, image or :port"
          text: root.filterText
          onTextChanged: if (text !== root.filterText) { root.filterText = text; root.cursorKey = "" }
          onFinished: root.focusBack()
        }
        Chips {
          id: modeChips
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          options: [{ k: "all", t: "All" }, { k: "running", t: "Running" }, { k: "top", t: "Top" }]
          value: root.mode
          onPicked: function(k) { root.mode = k; root.cursorKey = "" }
        }
      }

      // ---------- Top: the busiest first ----------
      Column {
        visible: root.page === "main" && root.mode === "top"
        width: parent.width
        spacing: Style.space(2)
        Note {
          visible: root.topList.length === 0
          width: parent.width
          text: root.filterText ? "Nothing running matches." : "Nothing runs right now."
        }
        Repeater {
          model: root.page === "main" && root.mode === "top" ? root.topList.length : 0
          ContainerRow {
            required property int index
            c: root.topList[index] || null
            flat: true
          }
        }
      }

      // ---------- Projects and their containers ----------
      Column {
        visible: root.page === "main" && root.mode !== "top" && root.groupList.length > 0
        width: parent.width
        spacing: Style.space(4)

        Note {
          visible: root.shown.length === 0
          width: parent.width
          text: root.filterText ? "Nothing matches “" + root.filterText + "”." : "Nothing runs right now."
        }

        Repeater {
          // By count, so rows survive a new snapshot (hover and graphs don't blink).
          model: root.page === "main" && root.mode !== "top" ? root.shown.length : 0
          Column {
            id: groupBox
            required property int index
            readonly property var entry: root.shown[index] || null
            readonly property var g: entry ? entry.g : null
            readonly property var list: entry ? entry.list : []
            readonly property bool open: !!g && root.isOpen(g)
            readonly property color tint: g ? root.projectColor(g.name) : root.muted
            readonly property string doing: g && root.svc ? (root.svc.busyProjects[g.key] || "") : ""
            width: parent.width
            spacing: Style.space(2)

            CursorSurface {
              id: groupHead
              width: parent.width
              foreground: root.fg
              hasCursor: headHover.hovered
              current: !!groupBox.g && root.cursorKey === "g:" + groupBox.g.key
              implicitHeight: Math.max(headName.implicitHeight, Style.space(22)) + Style.space(10)

              HoverHandler { id: headHover }
              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.RightButton
                onClicked: function(mouse) {
                  if (!groupBox.g) return
                  if (mouse.button === Qt.RightButton) root.openMenu("project", groupBox.g.key, groupHead, mouse.x, mouse.y)
                  else root.toggleGroup(groupBox.g)
                }
              }
              Connections {
                target: root
                enabled: groupHead.current
                function onMenuRequested(key) { if (groupBox.g && key === "g:" + groupBox.g.key) root.openMenu("project", groupBox.g.key, groupHead, headName.x, groupHead.height) }
              }
              // The project's colour, as in the yard.
              Rectangle {
                id: headMark
                anchors.left: parent.left
                anchors.leftMargin: Style.space(2)
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(3)
                height: parent.height - Style.space(12)
                radius: width / 2
                color: groupBox.tint
                opacity: groupBox.g && groupBox.g.running > 0 ? 1 : 0.45
              }
              Glyph {
                id: chevron
                anchors.left: headMark.right
                anchors.leftMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                text: "󰅂"
                color: root.muted
                font.pixelSize: Style.font.body
                rotation: groupBox.open ? 90 : 0
                Behavior on rotation { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
              }
              Text {
                id: headName
                anchors.left: chevron.right
                anchors.leftMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, parent.width * 0.4)
                text: groupBox.g ? (groupBox.g.standalone ? "Standalone" : groupBox.g.name) : ""
                color: root.fg
                opacity: groupBox.g && groupBox.g.running > 0 ? 1 : 0.7
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
                textFormat: Text.PlainText
                elide: Text.ElideRight
              }
              // One pip per container: the state of the project at a glance.
              Row {
                anchors.left: headName.right
                anchors.leftMargin: Style.space(10)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(3)
                Repeater {
                  model: groupBox.g ? Math.min(14, groupBox.g.containers.length) : 0
                  Rectangle {
                    required property int index
                    readonly property var c: groupBox.g ? groupBox.g.containers[index] : null
                    width: Style.space(5)
                    height: Style.space(10)
                    radius: Math.min(Style.cornerRadius, width / 2)
                    color: c && root.isUp(c) ? root.stateColor(c) : groupBox.tint
                    opacity: c && root.isUp(c) ? 1 : 0.3
                    Behavior on color { ColorAnimation { duration: Style.duration(200) } }
                    Behavior on opacity { NumberAnimation { duration: Style.duration(200) } }
                  }
                }
              }

              Caption {
                anchors.right: parent.right
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                visible: opacity > 0
                opacity: headHover.hovered ? 0 : 1
                Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
                text: groupBox.doing === "up" ? "bringing up…" : groupBox.doing === "down" ? "taking down…"
                  : groupBox.g ? [root.manyRuntimes ? groupBox.g.rt : "",
                                  groupBox.g.cpu > 0 ? root.svc.percent(groupBox.g.cpu) : "",
                                  groupBox.g.mem > 0 ? root.svc.size(groupBox.g.mem) : "",
                                  groupBox.g.running + "/" + groupBox.g.total].filter(function(s) { return !!s }).join(" · ") : ""
                color: groupBox.g && groupBox.g.bad > 0 ? root.accentColor : root.muted
              }
              Row {
                anchors.right: parent.right
                anchors.rightMargin: Style.space(6)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(2)
                visible: opacity > 0
                opacity: headHover.hovered ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: Style.duration(120) } }
                IconButton {
                  visible: !!groupBox.g && groupBox.g.running > 0
                  iconText: "󰑐"
                  tooltipText: "Restart what runs"
                  onClicked: root.svc.act("restart", groupBox.g.rt, root.ids(groupBox.g, root.isUp))
                }
                IconButton {
                  visible: !!groupBox.g && groupBox.g.running > 0
                  iconText: "󰓛"
                  tooltipText: "Stop all"
                  onClicked: root.svc.act("stop", groupBox.g.rt, root.ids(groupBox.g, root.isUp))
                }
                IconButton {
                  visible: !!groupBox.g && groupBox.g.running < groupBox.g.total
                  iconText: "󰐊"
                  tooltipText: groupBox.g && groupBox.g.compose ? "Bring up (compose up)" : groupBox.g && groupBox.g.running > 0 ? "Start the rest" : "Start all"
                  enabled: groupBox.doing === ""
                  onClicked: groupBox.g.compose ? root.svc.compose("up", groupBox.g.rt, groupBox.g.name)
                    : root.svc.act("start", groupBox.g.rt, root.ids(groupBox.g, function(c) { return !root.isUp(c) }))
                }
                IconButton {
                  visible: !!groupBox.g && !groupBox.g.standalone
                  iconText: "󰁔"
                  tooltipText: "Project: compose actions, load, services"
                  onClicked: root.showProject(groupBox.g.key)
                }
              }
            }

            // The containers, folding open and shut.
            Item {
              width: parent.width
              implicitHeight: groupBox.open ? members.implicitHeight : 0
              height: implicitHeight
              clip: true
              opacity: groupBox.open ? 1 : 0
              visible: implicitHeight > 0
              Behavior on implicitHeight { NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
              Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }

              Column {
                id: members
                x: Style.space(14)
                width: parent.width - x
                Repeater {
                  model: groupBox.list.length
                  ContainerRow {
                    required property int index
                    c: groupBox.list[index] || null
                    g: groupBox.g
                  }
                }
              }
            }
          }
        }
      }

      // ---------- Shelf: projects taken down, ready to come back ----------
      Column {
        visible: root.page === "main" && root.mode === "all" && root.shelf.length > 0 && root.filterText === ""
        width: parent.width
        spacing: Style.space(2)

        Head { width: parent.width; text: "ON THE SHELF" }
        Repeater {
          model: root.page === "main" ? root.shelf : []
          CursorSurface {
            id: shelfRow
            required property var modelData
            readonly property string doing: root.svc ? (root.svc.busyProjects[modelData.key] || "") : ""
            width: parent.width
            foreground: root.fg
            hasCursor: shelfHover.hovered
            implicitHeight: shelfText.implicitHeight + Style.space(10)
            HoverHandler { id: shelfHover }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.showProject(shelfRow.modelData.key) }
            Rectangle {
              id: shelfMark
              anchors.left: parent.left
              anchors.leftMargin: Style.space(2)
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(3)
              height: parent.height - Style.space(12)
              radius: width / 2
              color: root.projectColor(shelfRow.modelData.name)
              opacity: 0.45
            }
            Column {
              id: shelfText
              anchors.left: shelfMark.right
              anchors.leftMargin: Style.space(10)
              anchors.right: shelfUp.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              BodyText { width: parent.width; text: shelfRow.modelData.name; opacity: 0.8; font.bold: true }
              Caption { width: parent.width; elide: Text.ElideMiddle; text: shelfRow.doing === "up" ? "bringing up…" : root.shortPath(shelfRow.modelData.workdir) }
            }
            Btn {
              id: shelfUp
              anchors.right: parent.right
              anchors.rightMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              iconText: "󰐊"
              text: "Up"
              enabled: shelfRow.doing === ""
              iconSpinning: shelfRow.doing !== ""
              onClicked: root.svc.compose("up", shelfRow.modelData.rt, shelfRow.modelData.name)
            }
          }
        }
      }

      // ---------- Recent: what started, stopped and crashed ----------
      Column {
        visible: root.page === "main" && !!root.svc && root.svc.events.length > 0 && root.filterText === ""
        width: parent.width
        spacing: Style.space(4)

        Item {
          width: parent.width
          implicitHeight: recentHead.implicitHeight
          Head { id: recentHead; anchors.left: parent.left; anchors.right: recentAll.left; text: "RECENT" }
          Text {
            id: recentAll
            visible: !!root.svc && root.svc.events.length > 3
            anchors.right: parent.right
            anchors.verticalCenter: recentHead.verticalCenter
            text: "ALL ›"
            color: allMouse.containsMouse ? root.fg : root.muted
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 1.2
            textFormat: Text.PlainText
            MouseArea { id: allMouse; anchors.fill: parent; anchors.margins: -Style.space(4); hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.go("events") }
          }
        }
        Repeater {
          model: root.page === "main" && root.svc ? root.svc.events.slice(0, 3) : []
          EventRow { required property var modelData; e: modelData }
        }
      }

      // ---------- Footer: the runtimes, stop everything, the terminal UI ----------
      Item {
        visible: root.page === "main" && !!root.svc && root.svc.ok
        width: parent.width
        implicitHeight: Math.max(runtimeText.implicitHeight, footButtons.implicitHeight)
        Caption {
          id: runtimeText
          anchors.left: parent.left
          anchors.right: footButtons.left
          anchors.rightMargin: Style.space(6)
          anchors.verticalCenter: parent.verticalCenter
          text: root.svc ? root.svc.runtimes.filter(function(r) { return r.ok })
            .map(function(r) { return r.name + " " + r.version }).join(" · ") : ""
        }
        Row {
          id: footButtons
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(4)
          Btn {
            visible: root.counts.running + root.counts.paused + root.counts.restarting > 0
            iconText: "󰓛"
            text: root.confirm === "stopall" ? "Stop all " + (root.counts.running + root.counts.paused + root.counts.restarting) + "?" : "Stop everything"
            active: root.confirm === "stopall"
            onClicked: if (root.sure("stopall")) root.svc.stopAll()
          }
          IconButton {
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰆍"
            tooltipText: "Open lazydocker"
            onClicked: if (root.svc) {
              root.svc.actionError = ""
              root.svc.query("tui", [], function(r) {
                if (r.ok) root.closeRequested()
                else if (root.svc) root.svc.actionError = r.error || "failed"
              })
            }
          }
        }
      }

      // ==================== ONE PROJECT ====================
      Column {
        id: projectPage
        readonly property var g: root.project
        readonly property color tint: g ? root.projectColor(g.name) : root.muted
        readonly property string doing: g && root.svc ? (root.svc.busyProjects[g.key] || "") : ""
        readonly property bool live: !!g && g.containers.some(function(c) { return !!c.live })
        readonly property var ports: {
          var out = []
          if (g) g.containers.forEach(function(c) { if (root.isUp(c)) c.ports.forEach(function(p) { out.push({ host: p.host, name: root.shortName(c, projectPage.g) }) }) })
          return out
        }
        visible: root.page === "project" && !!g
        width: parent.width
        spacing: Style.space(12)

        PageHeader {
          title: projectPage.g ? projectPage.g.name : ""
          mark: projectPage.tint
          subtitle: !projectPage.g ? "" : projectPage.doing === "up" ? "Bringing up" : projectPage.doing === "down" ? "Taking down"
            : projectPage.g.shelved ? "On the shelf · no containers"
            : projectPage.g.running + " of " + projectPage.g.total + " running" + (root.manyRuntimes ? " · " + projectPage.g.rt : "")
          subtitleColor: projectPage.g && projectPage.g.bad > 0 ? root.accentColor : root.muted
        }

        Row {
          id: projectTiles
          visible: !!projectPage.g && projectPage.g.running > 0
          width: parent.width
          spacing: Style.space(8)
          readonly property real cellWidth: (width - spacing) / 2
          StatTile {
            width: projectTiles.cellWidth
            implicitHeight: Style.space(52)
            label: "CPU"
            live: projectPage.live
            value: projectPage.g ? projectPage.g.cpu : 0
            tint: projectPage.tint
          }
          StatTile {
            width: projectTiles.cellWidth
            implicitHeight: Style.space(52)
            label: "MEMORY"
            live: projectPage.live
            bytes: true
            value: projectPage.g ? projectPage.g.mem : 0
            tint: projectPage.tint
          }
        }

        // ---------- Compose actions ----------
        Grid {
          id: projectActions
          width: parent.width
          columns: 4
          spacing: Style.space(6)
          readonly property real cellWidth: (width - spacing * 3) / 4
          readonly property var g: projectPage.g
          readonly property bool idle: projectPage.doing === ""
          Btn {
            width: projectActions.cellWidth
            iconText: "󰐊"
            text: "Up"
            tooltipText: "compose up -d: create what is missing, recreate what changed, start everything"
            enabled: projectActions.idle && !!projectActions.g && projectActions.g.compose
            active: !!projectActions.g && projectActions.g.running === 0
            iconSpinning: projectPage.doing === "up"
            onClicked: root.svc.compose("up", projectActions.g.rt, projectActions.g.name)
          }
          Btn {
            width: projectActions.cellWidth
            iconText: "󰓛"
            text: "Stop"
            tooltipText: "Stops the containers and keeps them"
            enabled: projectActions.idle && !!projectActions.g && projectActions.g.running > 0
            onClicked: root.svc.act("stop", projectActions.g.rt, root.ids(projectActions.g, root.isUp))
          }
          Btn {
            width: projectActions.cellWidth
            iconText: "󰑐"
            text: "Restart"
            enabled: projectActions.idle && !!projectActions.g && projectActions.g.running > 0
            onClicked: root.svc.act("restart", projectActions.g.rt, root.ids(projectActions.g, root.isUp))
          }
          Btn {
            readonly property string key: projectActions.g ? "down:" + projectActions.g.key : ""
            width: projectActions.cellWidth
            iconText: "󰆴"
            text: root.confirm === key && key !== "" ? "Sure?" : "Down"
            tooltipText: "compose down: removes the containers and networks. Volumes stay, and the project waits on the shelf."
            enabled: projectActions.idle && !!projectActions.g && projectActions.g.total > 0
            active: root.confirm === key && key !== ""
            iconSpinning: projectPage.doing === "down"
            onClicked: if (root.sure(key)) root.svc.compose("down", projectActions.g.rt, projectActions.g.name)
          }
          Btn {
            width: projectActions.cellWidth
            iconText: "󰇚"
            text: "Pull"
            tooltipText: "Fetch newer images, in a terminal"
            enabled: !!projectActions.g && projectActions.g.compose
            onClicked: if (projectActions.g) root.openComposeTerm("pull", projectActions.g.rt, projectActions.g.name)
          }
          Btn {
            width: projectActions.cellWidth
            iconText: "󰣪"
            text: "Rebuild"
            tooltipText: "compose up -d --build, in a terminal"
            enabled: !!projectActions.g && projectActions.g.compose
            onClicked: if (projectActions.g) root.openComposeTerm("build", projectActions.g.rt, projectActions.g.name)
          }
          Btn {
            width: projectActions.cellWidth
            iconText: "󰏌"
            text: "Logs"
            tooltipText: "All services together, in a terminal"
            enabled: !!projectActions.g && projectActions.g.total > 0
            onClicked: if (projectActions.g) root.openComposeTerm("logs", projectActions.g.rt, projectActions.g.name)
          }
          Btn {
            width: projectActions.cellWidth
            iconText: "󰝰"
            text: "Folder"
            enabled: !!projectActions.g && projectActions.g.workdir !== ""
            onClicked: if (projectActions.g) root.openFolder(projectActions.g.workdir)
          }
        }

        Note {
          visible: !!projectPage.g && !projectPage.g.compose
          width: parent.width
          text: "The compose file of this project is not known or gone, so Up, Pull and Rebuild are off. Start and stop still work."
        }

        // ---------- Its ports ----------
        Flow {
          visible: projectPage.ports.length > 0
          width: parent.width
          spacing: Style.space(6)
          Repeater {
            model: projectPage.ports
            Btn {
              required property var modelData
              iconText: "󰖟"
              text: UiText.sharedText(modelData.name) + " :" + modelData.host
              onClicked: { if (root.svc) root.svc.openPort(modelData.host); root.closeRequested() }
            }
          }
        }

        // ---------- Its containers ----------
        Column {
          visible: !!projectPage.g && projectPage.g.total > 0
          width: parent.width
          spacing: Style.space(2)
          Head { width: parent.width; text: "SERVICES" }
          Repeater {
            model: root.page === "project" && projectPage.g ? projectPage.g.containers.length : 0
            ContainerRow {
              required property int index
              c: projectPage.g ? projectPage.g.containers[index] || null : null
              g: projectPage.g
            }
          }
        }

        Item {
          visible: !!projectPage.g && !!projectPage.g.shelved
          width: parent.width
          implicitHeight: forgetButton.implicitHeight
          Caption {
            anchors.left: parent.left
            anchors.right: forgetButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            elide: Text.ElideMiddle
            text: projectPage.g ? root.shortPath(projectPage.g.workdir) : ""
          }
          Btn {
            id: forgetButton
            anchors.right: parent.right
            text: "Forget"
            tooltipText: "Takes it off the shelf. Nothing on disk changes."
            onClicked: {
              var g = projectPage.g
              if (!g || !root.svc) return
              root.svc.query("forget", [g.rt, g.name], function(r) {
                if (!r.ok && root.svc) root.svc.actionError = r.error || "failed"
                if (root.svc) root.svc.refresh()
              })
            }
          }
        }
      }

      // ==================== ONE CONTAINER ====================
      Column {
        id: detailPage
        readonly property var c: root.detail
        readonly property bool up: !!c && root.isUp(c)
        readonly property bool live: !!c && !!c.live
        readonly property bool busy: !!c && !!root.svc && !!root.svc.busyIds[c.id]
        readonly property color tint: root.stateColor(c)
        visible: root.page === "detail" && !!c
        width: parent.width
        spacing: Style.space(12)

        PageHeader {
          title: detailPage.c ? detailPage.c.name : ""
          mark: detailPage.c && detailPage.c.project ? root.projectColor(detailPage.c.project) : "transparent"
          subtitle: detailPage.c ? [root.stateText(detailPage.c),
                                    detailPage.c.state === "running" ? "up " + root.svc.span(detailPage.c.started)
                                      : detailPage.c.finished ? root.svc.ago(detailPage.c.finished) : ""].filter(function(s) { return !!s }).join(" · ") : ""
          subtitleColor: detailPage.tint
          IconButton {
            visible: detailPage.up && !!detailPage.c && detailPage.c.ports.length > 0
            iconText: "󰖟"
            tooltipText: detailPage.c && detailPage.c.ports.length ? "Open localhost:" + detailPage.c.ports[0].host : ""
            onClicked: if (detailPage.c && detailPage.c.ports.length && root.svc) { root.svc.openPort(detailPage.c.ports[0].host); root.closeRequested() }
          }
          IconButton {
            visible: !!detailPage.c && detailPage.c.project !== ""
            iconText: "󰙅"
            tooltipText: detailPage.c ? UiText.sharedText("Project " + detailPage.c.project) : ""
            onClicked: if (detailPage.c) root.showProject(detailPage.c.rt + ":" + detailPage.c.project)
          }
        }

        // ---------- Actions ----------
        Row {
          id: detailActions
          width: parent.width
          spacing: Style.space(6)
          readonly property real cellWidth: (width - spacing * 4) / 5
          Btn {
            width: detailActions.cellWidth
            iconText: detailPage.up ? "󰓛" : "󰐊"
            text: detailPage.up ? "Stop" : "Start"
            enabled: !detailPage.busy
            active: !detailPage.up
            onClicked: root.svc.act(detailPage.up ? "stop" : "start", detailPage.c.rt, [detailPage.c.id])
          }
          Btn {
            width: detailActions.cellWidth
            iconText: "󰑐"
            text: "Restart"
            enabled: detailPage.up && !detailPage.busy
            iconSpinning: detailPage.busy
            onClicked: root.svc.act("restart", detailPage.c.rt, [detailPage.c.id])
          }
          Btn {
            readonly property bool paused: !!detailPage.c && detailPage.c.state === "paused"
            width: detailActions.cellWidth
            iconText: paused ? "󰐊" : "󰏤"
            text: paused ? "Resume" : "Pause"
            tooltipText: "Freezes its processes; memory stays in use"
            enabled: detailPage.up && !detailPage.busy
            onClicked: root.svc.act(paused ? "unpause" : "pause", detailPage.c.rt, [detailPage.c.id])
          }
          Btn {
            width: detailActions.cellWidth
            iconText: "󰆍"
            text: "Shell"
            tooltipText: "A shell inside the container, in a terminal"
            enabled: !!detailPage.c && detailPage.c.state === "running"
            onClicked: if (detailPage.c) root.openTerm(detailPage.c.rt, "shell", detailPage.c.id)
          }
          Btn {
            readonly property string key: detailPage.c ? "remove:" + detailPage.c.id : ""
            width: detailActions.cellWidth
            iconText: "󰆴"
            text: root.confirm === key && key !== "" ? "Sure?" : "Remove"
            tooltipText: detailPage.up ? "Stop it first" : "Removes the container. Its volumes and image stay."
            enabled: !detailPage.up && !detailPage.busy
            active: root.confirm === key && key !== ""
            onClicked: {
              if (!root.sure(key)) return
              var name = detailPage.c.name
              root.svc.act("remove", detailPage.c.rt, [detailPage.c.id], function(r) { if (r.ok) root.say("Removed " + name) })
            }
          }
        }

        Chips {
          options: [{ k: "overview", t: "Overview" }, { k: "logs", t: "Logs" },
                    { k: "env", t: "Environment" }, { k: "top", t: "Processes" }]
          value: root.detailTab
          onPicked: function(k) {
            root.detailTab = k
            root.confirm = ""
            if (k === "top") root.loadProcs()
            if (k === "logs") root.loadLogs()
          }
        }

        // ---------- Overview ----------
        Column {
          visible: root.detailTab === "overview"
          width: parent.width
          spacing: Style.space(12)

          Row {
            id: detailTiles
            visible: detailPage.up
            width: parent.width
            spacing: Style.space(8)
            readonly property real cellWidth: (width - spacing) / 2
            StatTile {
              width: detailTiles.cellWidth
              implicitHeight: Style.space(88)
              label: "CPU"
              live: detailPage.live
              value: detailPage.live ? detailPage.c.cpu : 0
              values: detailPage.live ? detailPage.c.cpuHist : []
              floorValue: 5
              tint: detailPage.tint
            }
            StatTile {
              width: detailTiles.cellWidth
              implicitHeight: Style.space(88)
              label: "MEMORY"
              live: detailPage.live
              bytes: true
              value: detailPage.live ? detailPage.c.mem : 0
              values: detailPage.live ? detailPage.c.memHist : []
              floorValue: 16e6
              tint: detailPage.tint
            }
          }

          // Memory against its limit, when the container has one.
          Column {
            visible: detailPage.live && detailPage.c.limit > 0
            width: parent.width
            spacing: Style.space(3)
            Meter {
              width: parent.width
              readonly property real share: detailPage.live && detailPage.c.limit > 0 ? detailPage.c.mem / detailPage.c.limit : 0
              value: share
              tint: share > 0.9 ? root.accentColor : share > 0.75 ? root.warnColor : detailPage.tint
            }
            Caption {
              width: parent.width
              text: detailPage.live && detailPage.c.limit > 0 ? root.svc.size(detailPage.c.mem) + " of its " + root.svc.size(detailPage.c.limit) + " limit" : ""
            }
          }

          // Network and disk since it started, and how many processes.
          Row {
            id: ioRow
            visible: detailPage.live
            width: parent.width
            spacing: Style.space(8)
            readonly property real cellWidth: (width - spacing * 2) / 3
            Repeater {
              model: detailPage.live ? [
                { t: "NETWORK", a: "↓ " + root.svc.size(detailPage.c.rx), b: "↑ " + root.svc.size(detailPage.c.tx) },
                { t: "DISK", a: "read " + root.svc.size(detailPage.c.diskR), b: "write " + root.svc.size(detailPage.c.diskW) },
                { t: "PROCESSES", a: String(detailPage.c.pids), b: detailPage.c.restarts > 0 ? detailPage.c.restarts + " restarts" : "no restarts" }] : []
              Rectangle {
                required property var modelData
                width: ioRow.cellWidth
                implicitHeight: ioText.implicitHeight + Style.space(12)
                radius: Style.cornerRadius
                color: Qt.alpha(root.fg, 0.05)
                Column {
                  id: ioText
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.margins: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(1)
                  Caption { text: modelData.t; font.bold: true; font.letterSpacing: 1.2 }
                  Caption { width: parent.width; color: root.fg; text: modelData.a }
                  Caption { width: parent.width; text: modelData.b }
                }
              }
            }
          }

          // ---------- Ports: click to open ----------
          Flow {
            visible: !!detailPage.c && detailPage.c.ports.length > 0
            width: parent.width
            spacing: Style.space(6)
            Repeater {
              model: detailPage.c ? detailPage.c.ports : []
              Btn {
                required property var modelData
                iconText: modelData.local ? "󰌾" : "󰖟"
                text: modelData.host + " → " + modelData.container + (modelData.proto === "tcp" ? "" : "/" + modelData.proto)
                tooltipText: (modelData.local ? "Only this machine" : "Reachable from the network") + " · opens localhost:" + modelData.host
                enabled: detailPage.up
                onClicked: { root.svc.openPort(modelData.host); root.closeRequested() }
              }
            }
          }

          // ---------- Health check ----------
          Rectangle {
            readonly property var h: root.info ? root.info.health : null
            visible: !!h
            width: parent.width
            implicitHeight: healthText.implicitHeight + Style.space(16)
            radius: Style.cornerRadius
            color: Qt.alpha(h && h.status === "unhealthy" ? root.accentColor : root.fg, 0.07)
            Column {
              id: healthText
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.margins: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              Caption {
                width: parent.width
                font.bold: true
                font.letterSpacing: 1.2
                color: parent.parent.h && parent.parent.h.status === "unhealthy" ? root.accentColor : root.muted
                text: parent.parent.h ? "HEALTH CHECK · " + String(parent.parent.h.status).toUpperCase()
                  + (parent.parent.h.failing > 0 ? " · FAILED " + parent.parent.h.failing + " TIMES IN A ROW" : "") : ""
              }
              Caption { width: parent.width; visible: text !== ""; color: root.fg; text: parent.parent.h ? parent.parent.h.test : "" }
              Caption { width: parent.width; visible: text !== ""; wrapMode: Text.WrapAnywhere; maximumLineCount: 4; text: parent.parent.h ? parent.parent.h.output : "" }
            }
          }

          // ---------- Facts: click one to copy it ----------
          Column {
            width: parent.width
            spacing: Style.space(2)
            Fact { label: "Image"; value: detailPage.c ? root.shortImage(detailPage.c.image) : ""; copyValue: detailPage.c ? detailPage.c.image : "" }
            Fact { label: "Command"; value: detailPage.c ? detailPage.c.command : "" }
            Fact { label: "ID"; value: detailPage.c ? detailPage.c.id.slice(0, 12) : ""; copyValue: detailPage.c ? detailPage.c.id : "" }
            Fact { label: "Address"; value: detailPage.c && detailPage.c.ip ? detailPage.c.ip + (detailPage.c.networks.length ? " on " + detailPage.c.networks.join(", ") : "") : ""; copyValue: detailPage.c ? detailPage.c.ip : "" }
            Fact { label: "Reachable as"; value: root.info && root.info.networks.length && root.info.networks[0].aliases.length ? root.info.networks[0].aliases.join(", ") : "" }
            Fact { label: "Runs as"; value: root.info ? [root.info.user, root.info.workdir].filter(function(s) { return !!s }).join(" in ") : "" }
            Fact { label: "Restart"; value: detailPage.c && detailPage.c.restartPolicy && detailPage.c.restartPolicy !== "no" ? detailPage.c.restartPolicy : "" }
            Fact { label: "Created"; value: detailPage.c && detailPage.c.created ? root.svc.ago(detailPage.c.created) : "" }
            Fact { label: "Runtime"; value: detailPage.c && root.manyRuntimes ? detailPage.c.rt : "" }
            Fact { label: "Error"; value: detailPage.c ? detailPage.c.error : "" }
          }

          // ---------- Mounts: click a folder to open it ----------
          Column {
            visible: !!detailPage.c && detailPage.c.mounts.length > 0
            width: parent.width
            spacing: Style.space(2)
            Head { width: parent.width; text: "MOUNTS" }
            Repeater {
              model: detailPage.c ? detailPage.c.mounts.slice(0, 8) : []
              CursorSurface {
                id: mountRow
                required property var modelData
                readonly property bool folder: modelData.type === "bind" && modelData.isDir !== false
                width: parent.width
                foreground: root.fg
                hasCursor: folder && mountMouse.containsMouse
                implicitHeight: mountText.implicitHeight + Style.space(8)
                MouseArea { id: mountMouse; anchors.fill: parent; hoverEnabled: true; enabled: mountRow.folder; cursorShape: Qt.PointingHandCursor
                  onClicked: root.openFolder(mountRow.modelData.source) }
                Glyph { id: mountGlyph; anchors.left: parent.left; anchors.leftMargin: Style.space(8); anchors.verticalCenter: parent.verticalCenter
                  text: mountRow.folder ? "󰉋" : "󰋊"; color: root.muted; font.pixelSize: Style.font.body }
                Row {
                  id: mountText
                  anchors.left: mountGlyph.right
                  anchors.leftMargin: Style.space(10)
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(8)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(8)
                  Caption { id: mountSource; color: root.fg; width: Math.min(implicitWidth, parent.width * 0.62); elide: Text.ElideMiddle
                    text: root.shortPath(mountRow.modelData.source) }
                  Caption { width: parent.width - mountSource.width - parent.spacing; elide: Text.ElideMiddle; text: "→ " + mountRow.modelData.dest }
                }
              }
            }
          }

          // ---------- The last few log lines ----------
          Column {
            visible: root.logFor === root.detailId && root.logLines.length > 0
            width: parent.width
            spacing: Style.space(4)
            Item {
              width: parent.width
              implicitHeight: peekHead.implicitHeight
              Head { id: peekHead; anchors.left: parent.left; anchors.right: peekAll.left; text: "LAST LINES" }
              Text {
                id: peekAll
                anchors.right: parent.right
                anchors.verticalCenter: peekHead.verticalCenter
                text: "LOGS ›"
                color: peekMouse.containsMouse ? root.fg : root.muted
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1.2
                textFormat: Text.PlainText
                MouseArea { id: peekMouse; anchors.fill: parent; anchors.margins: -Style.space(4); hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.detailTab = "logs" }
              }
            }
            Repeater {
              model: root.detailTab === "overview" && root.page === "detail" ? root.logShown.slice(-4) : []
              LogLine { required property var modelData; entry: modelData; maximumLineCount: 1; wrapMode: Text.NoWrap; elide: Text.ElideRight }
            }
          }
        }

        // ---------- Logs ----------
        Column {
          visible: root.detailTab === "logs"
          width: parent.width
          spacing: Style.space(8)

          Item {
            width: parent.width
            implicitHeight: Math.max(logFilterField.implicitHeight, logTools.implicitHeight)
            Search {
              id: logFilterField
              anchors.left: parent.left
              anchors.right: logTools.left
              anchors.rightMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              placeholderText: "󰍉  Only lines with…"
              text: root.logFilter
              onTextChanged: if (text !== root.logFilter) root.logFilter = text
              onFinished: root.focusBack()
            }
            Row {
              id: logTools
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              IconButton {
                iconText: root.logCount > 100 ? "󰘕" : "󰘖"
                tooltipText: root.logCount > 100 ? "Show the last 100 lines" : "Show the last 500 lines"
                onClicked: { root.logCount = root.logCount > 100 ? 100 : 500; root.loadLogs() }
              }
              IconButton {
                iconText: root.logPaused ? "󰐊" : "󰏤"
                tooltipText: root.logPaused ? "Follow again" : "Hold still"
                onClicked: root.logPaused = !root.logPaused
              }
              IconButton {
                iconText: "󰆏"
                tooltipText: "Copy what is shown"
                onClicked: { root.svc.copyLong(root.logShown.map(function(l) { return l.text }).join("\n")); root.say("Copied " + root.logShown.length + " lines") }
              }
              IconButton {
                iconText: "󰏌"
                tooltipText: "Follow in a terminal"
                onClicked: if (detailPage.c) root.openTerm(detailPage.c.rt, "logs", detailPage.c.id)
              }
            }
          }

          Rectangle {
            width: parent.width
            implicitHeight: Math.max(Style.space(220), Math.min(Style.space(420), root.viewHeight - Style.space(250)))
            radius: Style.cornerRadius
            color: Qt.alpha(root.fg, 0.05)
            clip: true

            ListView {
              id: logList
              anchors.fill: parent
              anchors.margins: Style.space(8)
              clip: true
              spacing: Style.space(2)
              boundsBehavior: Flickable.StopAtBounds
              model: root.detailTab === "logs" && root.page === "detail" ? root.logShown : []
              // Stay at the newest line unless the reader scrolled up.
              property bool pinned: true
              onMovementEnded: pinned = atYEnd
              onCountChanged: if (pinned) Qt.callLater(positionViewAtEnd)
              onVisibleChanged: if (visible) Qt.callLater(positionViewAtEnd)
              ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
              delegate: LogLine {
                required property var modelData
                width: logList.width - Style.space(6)
                entry: modelData
              }
            }
            Caption {
              anchors.centerIn: parent
              visible: logList.count === 0
              text: root.logFor !== root.detailId ? "…" : root.logFilter ? "No line has “" + root.logFilter + "”." : "Nothing logged yet."
            }
          }
          Caption {
            width: parent.width
            text: root.logShown.length + (root.logFilter ? " of " + root.logLines.length : "") + " lines"
              + (root.logPaused ? " · holding still" : " · following") + " · errors and warnings are coloured"
          }
        }

        // ---------- Environment ----------
        Column {
          visible: root.detailTab === "env"
          width: parent.width
          spacing: Style.space(2)

          Item {
            width: parent.width
            implicitHeight: revealButton.height
            Note {
              anchors.left: parent.left
              anchors.right: revealButton.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: !root.info ? "…" : root.info.env.length === 0 ? "No environment variables." : "Click a variable to copy its value."
            }
            IconButton {
              id: revealButton
              anchors.right: parent.right
              iconText: root.revealEnv ? "󰈈" : "󰈉"
              tooltipText: root.revealEnv ? "Hide secrets" : "Show secrets"
              onClicked: root.revealEnv = !root.revealEnv
            }
          }
          Repeater {
            model: root.detailTab === "env" && root.info ? root.info.env : []
            CursorSurface {
              id: envRow
              required property var modelData
              width: parent.width
              foreground: root.fg
              hasCursor: envMouse.containsMouse
              implicitHeight: envText.implicitHeight + Style.space(8)
              MouseArea { id: envMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                onClicked: { root.svc.copy(envRow.modelData.v); root.say("Copied " + envRow.modelData.k) } }
              Row {
                id: envText
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(10)
                Caption { id: envKey; color: root.fg; width: Math.min(implicitWidth, parent.width * 0.5); elide: Text.ElideMiddle; text: envRow.modelData.k }
                Caption {
                  width: parent.width - envKey.width - parent.spacing
                  horizontalAlignment: Text.AlignRight
                  elide: Text.ElideMiddle
                  text: envRow.modelData.secret && !root.revealEnv ? "••••••••" : envRow.modelData.v
                }
              }
            }
          }
        }

        // ---------- Processes ----------
        Column {
          visible: root.detailTab === "top"
          width: parent.width
          spacing: Style.space(2)
          Note {
            visible: root.procs.length === 0
            width: parent.width
            text: detailPage.c && detailPage.c.state === "running" ? "…" : "Not running, so no processes."
          }
          Repeater {
            model: root.detailTab === "top" ? root.procs : []
            Item {
              required property var modelData
              width: parent.width
              implicitHeight: procCmd.implicitHeight + Style.space(8)
              Caption { id: procPid; anchors.left: parent.left; anchors.leftMargin: Style.space(8); anchors.verticalCenter: parent.verticalCenter; width: Style.space(52); text: modelData.pid }
              Caption { id: procCmd; anchors.left: procPid.right; anchors.right: procCpu.left; anchors.rightMargin: Style.space(8); anchors.verticalCenter: parent.verticalCenter
                color: root.fg; elide: Text.ElideRight; text: modelData.cmd }
              Caption { id: procCpu; anchors.right: parent.right; anchors.rightMargin: Style.space(8); anchors.verticalCenter: parent.verticalCenter
                horizontalAlignment: Text.AlignRight; width: Style.space(170)
                text: [modelData.user, modelData.cpu !== "" ? modelData.cpu + "%" : "", modelData.time].filter(function(s) { return !!s }).join(" · ") }
            }
          }
        }
      }

      // ==================== PORTS ====================
      Column {
        visible: root.page === "ports"
        width: parent.width
        spacing: Style.space(4)

        PageHeader {
          title: "Ports"
          subtitle: root.portList.filter(function(p) { return root.isUp(p.c) }).length + " open on this machine"
        }
        Note {
          visible: root.portList.some(function(p) { return p.clash })
          width: parent.width
          color: root.accentColor
          text: "Two running containers publish the same port. One of them is not reachable."
        }
        Repeater {
          model: root.page === "ports" ? root.portList : []
          CursorSurface {
            id: portRow
            required property var modelData
            readonly property bool up: root.isUp(modelData.c)
            width: parent.width
            foreground: root.fg
            hasCursor: portHover.hovered
            implicitHeight: portText.implicitHeight + Style.space(10)
            HoverHandler { id: portHover }
            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; enabled: portRow.up
              onClicked: { root.svc.openPort(portRow.modelData.host); root.closeRequested() } }
            Text {
              id: portNumber
              anchors.left: parent.left
              anchors.leftMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(64)
              text: ":" + portRow.modelData.host
              color: portRow.modelData.clash ? root.accentColor : portRow.up ? root.stateColor(portRow.modelData.c) : root.muted
              font.family: root.fontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
              textFormat: Text.PlainText
            }
            Column {
              id: portText
              anchors.left: portNumber.right
              anchors.leftMargin: Style.space(8)
              anchors.right: portSide.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              BodyText { width: parent.width; elide: Text.ElideMiddle; opacity: portRow.up ? 1 : 0.6; text: portRow.modelData.c.name }
              Caption {
                width: parent.width
                text: ["to " + portRow.modelData.container + "/" + portRow.modelData.proto,
                       portRow.modelData.local ? "this machine only" : "open to the network",
                       portRow.up ? "" : "not running"].filter(function(s) { return !!s }).join(" · ")
              }
            }
            Row {
              id: portSide
              anchors.right: parent.right
              anchors.rightMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(2)
              IconButton { iconText: "󰆏"; tooltipText: "Copy localhost:" + portRow.modelData.host
                onClicked: { root.svc.copy("localhost:" + portRow.modelData.host); root.say("Copied localhost:" + portRow.modelData.host) } }
              IconButton { iconText: "󰁔"; tooltipText: "Show the container"; onClicked: root.show(portRow.modelData.c.id) }
            }
          }
        }
      }

      // ==================== DISK ====================
      Column {
        visible: root.page === "disk"
        width: parent.width
        spacing: Style.space(10)

        PageHeader {
          title: "Disk"
          subtitle: root.measuring ? "Measuring" : "What the runtimes hold"
          IconButton { iconText: "󰑐"; tooltipText: "Measure again"; enabled: !root.measuring; onClicked: root.measure() }
        }

        Item {
          width: parent.width
          implicitHeight: diskChips.implicitHeight
          Chips {
            id: diskChips
            anchors.left: parent.left
            options: [{ k: "overview", t: "Clean up" }, { k: "images", t: "Images" }, { k: "volumes", t: "Volumes" }]
            value: root.diskTab
            onPicked: function(k) { root.pickDiskTab(k) }
          }
          Chips {
            anchors.right: parent.right
            visible: root.diskTab !== "overview" && root.okRuntimes().length > 1
            options: root.okRuntimes().map(function(r) { return { k: r.key, t: r.name } })
            value: root.diskRt
            onPicked: function(k) { root.diskRt = k; root.confirm = ""; root.inventory = null; root.measure() }
          }
        }

        Note {
          visible: root.measuring && (root.diskTab === "overview" ? !root.disk : !root.inventory)
          width: parent.width
          text: "Adding up images, containers, volumes and build cache. This can take a few seconds."
        }

        // ---------- Clean up ----------
        Repeater {
          model: root.page === "disk" && root.diskTab === "overview" && root.disk ? Object.keys(root.disk) : []
          Column {
            id: diskBox
            required property string modelData
            readonly property var entry: root.disk ? root.disk[modelData] : null
            width: parent.width
            spacing: Style.space(10)

            Head {
              width: parent.width
              visible: Object.keys(root.disk || {}).length > 1
              text: diskBox.entry ? UiText.sharedText(String(diskBox.entry.name).toUpperCase()) : ""
            }

            Repeater {
              model: root.diskKinds.filter(function(k) { return diskBox.entry && diskBox.entry.usage[k.k] && diskBox.entry.usage[k.k].size > 0 })
              Item {
                id: diskRow
                required property var modelData
                readonly property var u: diskBox.entry.usage[modelData.k]
                readonly property string key: "prune:" + diskBox.modelData + ":" + modelData.k
                readonly property bool armed: root.confirm === key
                readonly property bool busy: root.working === key
                width: parent.width
                implicitHeight: diskText.implicitHeight

                Glyph { id: diskGlyph; anchors.left: parent.left; anchors.leftMargin: Style.space(8); anchors.top: parent.top; text: diskRow.modelData.glyph }
                Column {
                  id: diskText
                  anchors.left: diskGlyph.right
                  anchors.leftMargin: Style.space(10)
                  anchors.right: diskButton.left
                  anchors.rightMargin: Style.space(10)
                  spacing: Style.space(3)
                  BodyText { width: parent.width; text: diskRow.modelData.title + " · " + root.svc.size(diskRow.u.size) }
                  Meter {
                    width: parent.width
                    value: diskRow.u.size > 0 ? diskRow.u.reclaim / diskRow.u.size : 0
                    tint: diskRow.modelData.clean ? root.liveColor : root.muted
                  }
                  Note {
                    width: parent.width
                    text: diskRow.armed ? diskRow.modelData.what
                      : diskRow.modelData.clean ? root.svc.size(diskRow.u.reclaim) + " can go · " + diskRow.u.active + " of " + diskRow.u.count + " in use"
                      : diskRow.u.active + " of " + diskRow.u.count + " in use · " + diskRow.modelData.what
                    color: diskRow.armed ? root.fg : root.muted
                  }
                }
                Btn {
                  id: diskButton
                  anchors.right: parent.right
                  anchors.top: parent.top
                  visible: diskRow.modelData.clean
                  width: visible ? Style.space(84) : 0
                  text: diskRow.busy ? "Cleaning" : diskRow.armed ? "Sure?" : "Clean"
                  enabled: root.working === "" && diskRow.u.reclaim > 0
                  opacity: enabled || diskRow.busy ? 1 : 0.4
                  active: diskRow.armed
                  onClicked: root.prune(diskBox.modelData, diskRow.modelData.k)
                }
              }
            }
          }
        }

        // ---------- Images, the largest first ----------
        Column {
          visible: root.diskTab === "images" && !!root.inventory
          width: parent.width
          spacing: Style.space(2)
          Note {
            width: parent.width
            text: root.inventory ? root.inventory.imageCount + " images, " + root.inventory.unusedImages + " not used by any container."
              + (root.inventory.imageCount > root.inventory.images.length ? " The largest " + root.inventory.images.length + ":" : "") : ""
          }
          Repeater {
            model: root.page === "disk" && root.diskTab === "images" && root.inventory ? root.inventory.images : []
            ThingRow {
              required property var modelData
              glyph: "󰋩"
              inUse: modelData.used > 0
              title: modelData.name === "<none>" ? "untagged " + String(modelData.id).replace("sha256:", "").slice(0, 12) : modelData.name
              bytes: modelData.size
              note: [modelData.used > 0 ? "used by " + modelData.used + (modelData.used === 1 ? " container" : " containers") : "unused",
                     modelData.unique >= 0 && modelData.unique < modelData.size * 0.98 ? root.svc.size(modelData.unique) + " of it its own" : "",
                     modelData.age ? modelData.age + " old" : ""].filter(function(s) { return !!s }).join(" · ")
              action: "rmi"
              target: modelData.id
              hint: "Removes the image. It is pulled or built again when needed."
            }
          }
        }

        // ---------- Volumes ----------
        Column {
          visible: root.diskTab === "volumes" && !!root.inventory
          width: parent.width
          spacing: Style.space(2)
          Note {
            width: parent.width
            text: root.inventory ? root.inventory.volumeCount + " volumes, " + root.inventory.orphanVolumes + " not attached to any container"
              + (root.inventory.orphanBytes > 0 ? " (" + root.svc.size(root.inventory.orphanBytes) + ")" : "") + ". Removing a volume deletes its data."
              + (root.inventory.volumeCount > root.inventory.volumes.length ? " The largest " + root.inventory.volumes.length + ":" : "") : ""
          }
          Repeater {
            model: root.page === "disk" && root.diskTab === "volumes" && root.inventory ? root.inventory.volumes : []
            ThingRow {
              required property var modelData
              glyph: "󰋊"
              inUse: modelData.links > 0
              tint: modelData.project ? root.projectColor(modelData.project) : root.fg
              title: modelData.anonymous ? "anonymous " + String(modelData.name).slice(0, 12) : modelData.name
              bytes: modelData.size
              note: [modelData.links > 0 ? "in use" : "not attached", modelData.project ? "project " + modelData.project : ""].filter(function(s) { return !!s }).join(" · ")
              action: "rmvol"
              target: modelData.name
              hint: "Deletes this volume and the data in it. This cannot be undone."
            }
          }
        }
      }

      // ==================== EVENTS ====================
      Column {
        visible: root.page === "events"
        width: parent.width
        spacing: Style.space(4)
        PageHeader { title: "Recent"; subtitle: "Since the shell started" }
        Repeater {
          model: root.page === "events" && root.svc ? root.svc.events : []
          EventRow { required property var modelData; e: modelData }
        }
      }

      // ==================== SETTINGS ====================
      Column {
        id: settingsPage
        visible: root.page === "settings"
        width: parent.width
        spacing: Style.space(10)
        readonly property var list: root.engines || []
        readonly property var engine: {
          for (var i = 0; i < list.length; i++) if (list[i].rt === root.settingsTab) return list[i]
          return null
        }
        readonly property bool general: !engine

        PageHeader { title: "Settings" }

        // The engines at a glance.
        Row {
          id: engineTiles
          visible: settingsPage.list.length > 0
          width: parent.width
          spacing: Style.space(8)
          Repeater {
            model: root.page === "settings" ? settingsPage.list : []
            EngineTile {
              required property var modelData
              e: modelData
              width: (engineTiles.width - engineTiles.spacing * (settingsPage.list.length - 1)) / Math.max(1, settingsPage.list.length)
            }
          }
        }

        Chips {
          options: [{ k: "general", t: "General" }].concat(settingsPage.list.map(function(e) { return { k: e.rt, t: e.name } }))
          value: settingsPage.general ? "general" : root.settingsTab
          onPicked: function(k) { root.settingsTab = k }
        }
        PanelSeparator { foreground: root.fg }

        // ---------- General ----------
        Column {
          visible: settingsPage.general
          width: parent.width
          spacing: Style.space(10)

          SettingsHeading { text: "Bar" }
          SettingRow {
            label: "Count"
            hint: "The number of running containers next to the icon"
            Switch { checked: root.svc ? root.svc.barCount : true; onToggled: if (root.svc) root.svc.setSetting("barCount", !root.svc.barCount) }
          }
          SettingRow {
            label: "Load graph"
            hint: "A small CPU graph next to the icon. Measures every few seconds while containers run, also with the panel closed."
            Switch { checked: root.svc ? root.svc.barLoad : false; onToggled: if (root.svc) root.svc.setSetting("barLoad", !root.svc.barLoad) }
          }

          PanelSeparator { foreground: root.fg }
          SettingsHeading { text: "Alerts" }
          SettingRow {
            label: "Notifications"
            hint: "When a container crashes, fails its health check, recovers or runs out of memory"
            Switch { checked: root.svc ? root.svc.notify : true; onToggled: if (root.svc) root.svc.setSetting("notify", !root.svc.notify) }
          }

          PanelSeparator { foreground: root.fg }
          SettingsHeading { text: "Keys" }
          Note {
            width: parent.width
            text: "↑ ↓ move · ← → fold a project · Enter opens · M or right click for actions · / filters · Esc goes back"
          }
          Note { visible: !root.engines; width: parent.width; text: "Asking the engines…" }
        }

        // ---------- One engine ----------
        Column {
          id: enginePane
          readonly property var e: settingsPage.engine || ({})
          readonly property bool needsRoot: (e.switches || []).some(function(x) { return x.root })
          visible: !settingsPage.general
          width: parent.width
          spacing: Style.space(10)

          Note { visible: !enginePane.e.ok && !!enginePane.e.error; width: parent.width; color: root.accentColor; text: enginePane.e.error || "" }
          Repeater {
            model: enginePane.e.warnings || []
            Note { required property string modelData; width: parent.width; color: root.warnColor; text: modelData }
          }

          SettingsHeading { visible: (enginePane.e.switches || []).length > 0; text: "Engine" }
          Repeater {
            model: enginePane.e.switches || []
            SettingRow {
              required property var modelData
              label: modelData.label
              hint: modelData.description
              Switch { checked: modelData.on; onToggled: root.setEngine(enginePane.e.rt, modelData) }
            }
          }
          SettingRow {
            visible: (enginePane.e.contexts || []).length > 1
            label: "Talks to"
            hint: "The Docker context: which engine the commands go to"
            Chips {
              options: (enginePane.e.contexts || []).map(function(c) { return { k: c.name, t: c.name } })
              value: { var cs = enginePane.e.contexts || []; for (var i = 0; i < cs.length; i++) if (cs[i].current) return cs[i].name; return "" }
              onPicked: function(k) { if (k !== value) root.useContext(k) }
            }
          }
          SettingRow {
            visible: (enginePane.e.actions || []).length > 0
            label: "Maintenance"
            hint: "Restarting asks first, and tells you what stops"
            Row {
              spacing: Style.space(6)
              Repeater {
                model: enginePane.e.actions || []
                Btn {
                  required property var modelData
                  readonly property string key: "engine:" + enginePane.e.rt + ":" + modelData.key
                  text: root.confirm === key ? "Sure?" : modelData.label.replace(" engine", "")
                  active: root.confirm === key
                  onClicked: root.engineDo(enginePane.e.rt, modelData)
                }
              }
            }
          }
          Note {
            visible: enginePane.needsRoot
            width: parent.width
            text: "󰌾  These change the system, so they open a terminal where sudo asks for your password."
          }

          PanelSeparator { visible: (enginePane.e.facts || []).length > 0; foreground: root.fg }
          SettingsHeading { visible: (enginePane.e.facts || []).length > 0; text: "Details" }
          Column {
            width: parent.width
            spacing: Style.space(3)
            Repeater {
              model: enginePane.e.facts || []
              Fact { required property var modelData; label: modelData.k; value: modelData.v }
            }
          }
        }
      }

      // ---------- Messages from the last action ----------
      Caption {
        visible: !!root.svc && (root.svc.actionError !== "" || root.notice !== "")
        width: parent.width
        wrapMode: Text.WordWrap
        elide: Text.ElideNone
        color: root.svc && root.svc.actionError !== "" ? root.accentColor : root.fg
        text: root.svc && root.svc.actionError !== "" ? root.svc.actionError : root.notice
      }
    }
  }

  // One line of a log, in the colour of its level.
  component LogLine: Text {
    property var entry: ({ text: "", level: "" })
    text: entry.text
    color: entry.level === "error" ? root.accentColor : entry.level === "warning" ? root.warnColor : root.fg
    opacity: entry.level === "debug" ? 0.5 : entry.level === "" ? 0.85 : 1
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    textFormat: Text.PlainText
    wrapMode: Text.WrapAnywhere
    maximumLineCount: 6
    elide: Text.ElideRight
  }

  // Something that started, stopped or crashed.
  component EventRow: CursorSurface {
    id: eventRow
    property var e: ({})
    readonly property bool trouble: e.kind === "crashed" || e.kind === "unhealthy" || e.kind === "oom"
    readonly property bool clickable: !!root.svc && !!e.id && !!root.svc.find(e.id)
    width: parent ? parent.width : 0
    foreground: root.fg
    hasCursor: clickable && eventMouse.containsMouse
    implicitHeight: evText.implicitHeight + Style.space(8)
    MouseArea {
      id: eventMouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: eventRow.clickable
      cursorShape: Qt.PointingHandCursor
      onClicked: root.show(eventRow.e.id)
    }
    Glyph {
      id: evGlyph
      anchors.left: parent.left
      anchors.leftMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      text: root.eventGlyphs[eventRow.e.kind] || "󰆧"
      color: eventRow.trouble ? root.accentColor : eventRow.e.kind === "recovered" || eventRow.e.kind === "started" ? root.liveColor : root.muted
      font.pixelSize: Style.font.body
    }
    Row {
      id: evText
      anchors.left: evGlyph.right
      anchors.leftMargin: Style.space(10)
      anchors.right: parent.right
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)
      Caption { id: evName; color: root.fg; text: eventRow.e.name || ""; width: Math.min(implicitWidth, parent.width * 0.5); elide: Text.ElideMiddle }
      Caption { width: parent.width - evName.width - parent.spacing; text: eventRow.e.kind ? root.eventLine(eventRow.e) : "" }
    }
  }

  // An image or a volume: name, size, and Remove when nothing uses it.
  component ThingRow: Item {
    id: thing
    property string glyph: ""
    property string title: ""
    property string note: ""
    property string hint: ""
    property real bytes: -1
    property bool inUse: false
    property color tint: root.fg
    property string action: ""
    property string target: ""
    readonly property string key: action + ":" + root.diskRt + ":" + target
    readonly property bool armed: root.confirm === key
    width: parent ? parent.width : 0
    implicitHeight: thingText.implicitHeight + Style.space(10)

    Glyph { id: thingGlyph; anchors.left: parent.left; anchors.leftMargin: Style.space(8); anchors.verticalCenter: parent.verticalCenter
      text: thing.glyph; color: thing.tint; opacity: thing.inUse ? 1 : 0.5 }
    Column {
      id: thingText
      anchors.left: thingGlyph.right
      anchors.leftMargin: Style.space(10)
      anchors.right: thingSide.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(1)
      BodyText { width: parent.width; elide: Text.ElideMiddle; text: thing.title }
      Caption { width: parent.width; text: thing.armed ? thing.hint : thing.note; color: thing.armed ? root.accentColor : root.muted
        wrapMode: thing.armed ? Text.WordWrap : Text.NoWrap }
    }
    Row {
      id: thingSide
      anchors.right: parent.right
      anchors.rightMargin: Style.space(6)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)
      Caption { anchors.verticalCenter: parent.verticalCenter; color: root.fg; text: thing.bytes >= 0 ? root.svc.size(thing.bytes) : "" }
      Btn {
        visible: !thing.inUse
        text: root.working === thing.key ? "Removing" : thing.armed ? "Sure?" : "Remove"
        active: thing.armed
        enabled: root.working === ""
        onClicked: root.removeThing(thing.action, thing.target, thing.title)
      }
    }
  }

  // ---- the right-click menu itself ---------------------------------------------------
  // A click anywhere else puts it away, and so does scrolling.
  MouseArea {
    anchors.fill: parent
    z: 50
    visible: !!root.menu
    acceptedButtons: Qt.AllButtons
    onPressed: root.closeMenu()
    onWheel: function(wheel) { root.closeMenu(); wheel.accepted = false }
  }
  BorderSurface {
    id: menuBox
    readonly property real roomTop: root.viewShown > 0 ? root.viewTop : 0
    readonly property real roomBottom: root.viewShown > 0 ? root.viewTop + root.viewShown : root.height
    z: 51
    visible: !!root.menu && root.menuItems.length > 0
    width: Math.min(root.width - Style.space(8), Math.max(Style.space(170), menuRows.widest) + padding * 2)
    height: menuRows.implicitHeight + padding * 2
    x: root.menu ? Math.max(Style.space(4), Math.min(root.width - width - Style.space(4), root.menu.x)) : 0
    y: root.menu ? Math.max(roomTop + Style.space(4), Math.min(roomBottom - height - Style.space(4), root.menu.y)) : 0
    radius: Style.cornerRadius
    clip: true
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.sm

    // Clicks between the rows stay in the menu.
    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }

    Column {
      id: menuRows
      property real widest: 0
      x: menuBox.contentLeftInset
      y: menuBox.contentTopInset
      width: menuBox.width - menuBox.contentLeftInset - menuBox.contentRightInset

      Repeater {
        id: menuRepeater
        model: root.menuItems
        onItemAdded: function(index, item) { menuRows.measure() }
        onItemRemoved: function(index, item) { menuRows.measure() }
        delegate: Item {
          id: menuEntry
          required property var modelData
          required property int index
          readonly property bool line: !!modelData.line
          readonly property bool armed: !line && root.menuArmed === modelData.key
          readonly property real wanted: line ? 0 : menuRow.contentWidth
          width: menuRows.width
          height: line ? Style.space(9) : menuRow.height
          onWantedChanged: menuRows.measure()

          Rectangle {
            visible: menuEntry.line
            anchors.verticalCenter: parent.verticalCenter
            x: Style.space(4)
            width: parent.width - Style.space(8)
            height: 1
            color: Qt.alpha(Commons.Color.popups.text, 0.14)
          }
          PopupMenuRow {
            id: menuRow
            visible: !menuEntry.line
            width: parent.width
            text: menuEntry.line ? "" : UiText.sharedText(menuEntry.armed ? "Sure? " + menuEntry.modelData.text : menuEntry.modelData.text)
            highlighted: menuEntry.armed || root.menuIndex === menuEntry.index
            onTriggered: root.runMenu(menuEntry.modelData.key)
            onHoveredChanged: if (hovered) root.menuIndex = -1
          }
          // Trouble colour on the row that asks once more.
          Rectangle {
            visible: menuEntry.armed
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(3)
            height: parent.height - Style.space(10)
            radius: width / 2
            color: root.accentColor
          }
        }
      }

      function measure() {
        var w = 0
        for (var i = 0; i < menuRepeater.count; i++) {
          var it = menuRepeater.itemAt(i)
          if (it) w = Math.max(w, it.wanted)
        }
        widest = w
      }
    }
  }

  // ---- "use these compose files?" ---------------------------------------------------
  // A container's labels name its compose file, but a label proves nothing. Before the
  // first up, pull or rebuild of a project, the exact files are shown and you say yes.
  MouseArea {
    anchors.fill: parent
    z: 60
    visible: askBox.visible
    acceptedButtons: Qt.AllButtons
    hoverEnabled: true
    onWheel: function(wheel) { wheel.accepted = true }
    Rectangle { anchors.fill: parent; color: Qt.alpha(Commons.Color.popups.background, 0.6) }
  }
  BorderSurface {
    id: askBox
    readonly property var a: root.svc ? root.svc.composeAsk : null
    readonly property real shown: root.viewShown > 0 ? root.viewShown : root.height
    readonly property real shownTop: root.viewShown > 0 ? root.viewTop : 0
    z: 61
    visible: !!a
    width: Math.min(root.width - Style.space(24), Style.space(400))
    height: askColumn.implicitHeight + padding * 2
    x: (root.width - width) / 2
    y: shownTop + Math.max(Style.space(8), (shown - height) / 2)
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border, Style.normalBorderWidth)
    padding: Style.spacing.md

    MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons }
    Column {
      id: askColumn
      x: askBox.contentLeftInset
      y: askBox.contentTopInset
      width: askBox.width - askBox.contentLeftInset - askBox.contentRightInset
      spacing: Style.space(8)
      BodyText {
        width: parent.width
        font.bold: true
        wrapMode: Text.WordWrap
        elide: Text.ElideNone
        text: askBox.a ? "Use these compose files for " + askBox.a.name + "?" : ""
      }
      Note {
        width: parent.width
        text: askBox.a ? ({ up: "Up", pull: "Pull", build: "Rebuild" }[askBox.a.verb] || "This")
          + " runs what these files say. Wharf found them through the containers' labels and has not used them before." : ""
      }
      Column {
        width: parent.width
        spacing: Style.space(3)
        Repeater {
          model: askBox.a ? askBox.a.files : []
          Caption {
            required property string modelData
            width: parent.width
            color: root.fg
            text: modelData
            wrapMode: Text.WrapAnywhere
            elide: Text.ElideNone
          }
        }
        Caption {
          visible: !!askBox.a && askBox.a.workdir !== ""
          width: parent.width
          text: askBox.a ? "in " + askBox.a.workdir : ""
          wrapMode: Text.WrapAnywhere
          elide: Text.ElideNone
        }
      }
      Row {
        anchors.right: parent.right
        spacing: Style.space(6)
        Btn { text: "Cancel"; onClicked: root.svc.answerCompose(false) }
        Btn { text: "Use these files"; active: true; onClicked: root.svc.answerCompose(true) }
      }
    }
  }
}
