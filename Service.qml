import QtQuick
import Quickshell
import Quickshell.Io
import "UiText.js" as UiText

// Owns the container state for jvdp.wharf, once for all bars/monitors.
// bin/wharf --watch prints a JSON snapshot whenever a runtime reports a change
// (it sleeps on the event streams, so an idle machine costs nothing). CPU and
// memory are sampled only while a panel is open: watchStats(true/false).
//
//   settings ~/.config/omarchy/omarchy-wharf.json  {barCount, barLoad, notify}
Item {
  id: root

  property var shell: null
  property var manifest: null
  property var barWidgetRegistry: null
  property var pluginRegistry: null

  readonly property string home: String(Quickshell.env("HOME") || "")
  readonly property string binDir: String(Qt.resolvedUrl("bin")).replace(/^file:\/\//, "")
  readonly property string helper: binDir + "/wharf"
  readonly property string settingsPath: home + "/.config/omarchy/omarchy-wharf.json"
  readonly property bool demo: String(Quickshell.env("WHARF_DEMO") || "") === "1"

  // ---- Settings ---------------------------------------------------------------
  property bool barCount: true         // number of running containers next to the icon
  property bool barLoad: false         // a small load graph in the bar; samples CPU every few seconds, always
  property bool notify: true           // notification on crashes, failed health checks and out-of-memory kills

  // ---- Latest snapshot --------------------------------------------------------
  property bool seen: false            // a snapshot arrived
  property bool ok: false              // at least one runtime answers
  property var runtimes: []            // [{key, name, ok, version, error}]
  property var groups: []              // [{key, rt, name, standalone, workdir, total, running, bad, cpu, mem, containers}]
  property var counts: ({ total: 0, running: 0, paused: 0, restarting: 0, unhealthy: 0, starting: 0, stopped: 0 })
  property var events: []              // newest first: {rt, id, name, kind, exit, t}
  property var shelf: []               // compose projects seen before, without containers now: {key, rt, name, workdir, files}
  property var jobs: []                // work in progress, here or in a terminal: {key, rt, name, project, phase, done, total, since}
  property var composeAsk: null        // waiting for a yes: {rt, name, verb, files, workdir}
  property var busyProjects: ({})      // group key -> the compose verb that runs
  property real cpu: 0                 // percent of one core, all containers
  property real mem: 0
  property var cpuHist: []
  property var memHist: []
  property int cores: 1
  property real lastSample: 0

  property int statsWatchers: 0        // open panels
  property var busyIds: ({})           // id -> true while an action on it runs
  property int busyCount: 0
  property string actionError: ""
  property real newestEvent: 0         // fallback for events without seq (demo)
  property int newestEventSeq: 0       // notify only about events after this monotonic seq
  property var notified: ({})          // id+kind -> epoch of the last notification

  readonly property int bad: counts.unhealthy + counts.restarting
  readonly property bool alarm: bad > 0
  readonly property int runtimeCount: runtimes.filter(function(r) { return r.ok }).length

  // ---- Formatting (shared by the widgets) --------------------------------------

  function size(bytes) {
    var v = Math.max(0, Number(bytes) || 0)
    if (v >= 1e12) return (v / 1e12).toFixed(1) + " TB"
    if (v >= 1e9) return (v / 1e9).toFixed(v >= 1e10 ? 0 : 1) + " GB"
    if (v >= 1e6) return (v / 1e6).toFixed(v >= 1e7 ? 0 : 1) + " MB"
    if (v >= 1e3) return Math.round(v / 1e3) + " KB"
    return Math.round(v) + " B"
  }

  function percent(v) {
    var n = Math.max(0, Number(v) || 0)
    return (n >= 10 ? Math.round(n) : n.toFixed(1)) + "%"
  }

  function ago(epoch) {
    if (!epoch) return ""
    var s = Math.max(0, Date.now() / 1000 - epoch)
    if (s < 90) return "just now"
    if (s < 5400) return Math.round(s / 60) + " min ago"
    if (s < 129600) return Math.round(s / 3600) + " h ago"
    if (s < 86400 * 21) return Math.round(s / 86400) + " days ago"
    return Math.round(s / 604800) + " weeks ago"
  }

  // "2 h", "3 days": how long something has been up.
  function span(epoch) {
    if (!epoch) return ""
    var s = Math.max(0, Date.now() / 1000 - epoch)
    if (s < 90) return Math.round(s) + " s"
    if (s < 5400) return Math.round(s / 60) + " min"
    if (s < 129600) return Math.round(s / 3600) + " h"
    return Math.round(s / 86400) + " days"
  }

  function summary() {
    if (!seen) return "Looking"
    if (runtimes.length === 0) return "No container runtime found"
    if (!ok) return runtimes[0].error || "Not running"
    var c = counts, parts = []
    if (c.running > 0) parts.push(c.running + " running")
    if (c.unhealthy > 0) parts.push(c.unhealthy + " unhealthy")
    if (c.restarting > 0) parts.push(c.restarting + " restarting")
    if (c.paused > 0) parts.push(c.paused + " paused")
    if (parts.length === 0) return c.total > 0 ? "All quiet · " + c.stopped + " stopped" : "No containers"
    return parts.join(" · ")
  }

  function find(id) {
    for (var i = 0; i < groups.length; i++) {
      var list = groups[i].containers
      for (var j = 0; j < list.length; j++) if (list[j].id === id) return list[j]
    }
    return null
  }

  // ---- Actions ------------------------------------------------------------------

  function validIds(ids) {
    return ids.length > 0 && ids.every(function(i) { return /^[0-9a-f]{12,64}$/.test(String(i)) })
  }

  // start | stop | restart | pause | unpause | kill | remove on one or more containers.
  function act(name, rt, ids, done) {
    if (!validIds(ids)) return
    var map = Object.assign({}, busyIds)
    ids.forEach(function(i) { map[i] = (map[i] || 0) + 1 })
    busyIds = map
    busyCount++
    actionError = ""
    ask(name, [rt].concat(ids), function(r) {
      var m = Object.assign({}, root.busyIds)
      ids.forEach(function(i) {
        if (m[i] > 1) m[i] = m[i] - 1
        else delete m[i]
      })
      root.busyIds = m
      root.busyCount = Math.max(0, root.busyCount - 1)
      if (!r.ok) root.actionError = r.error || "failed"
      root.refresh()
      if (done) done(r)
    })
  }

  // up | down in the background; pull | build | logs open a terminal.
  function compose(verb, rt, name, done) {
    var key = rt + ":" + name
    if (busyProjects[key]) return
    var background = verb === "up" || verb === "down"
    if (background) {
      var map = Object.assign({}, busyProjects)
      map[key] = verb
      busyProjects = map
      busyCount++
    }
    actionError = ""
    ask("compose", [rt, verb, name], function(r) {
      if (background) {
        var m = Object.assign({}, root.busyProjects)
        delete m[key]
        root.busyProjects = m
        root.busyCount = Math.max(0, root.busyCount - 1)
      }
      // Compose files it has not used before: nothing ran, the panel asks first.
      if (r.confirm && Array.isArray(r.confirm.files)) {
        root.composeAsk = { rt: rt, name: name, verb: verb, files: r.confirm.files.map(String),
                            workdir: String(r.confirm.workdir || ""), done: done || null }
        return
      }
      if (!r.ok) root.actionError = r.error || "failed"
      root.refresh()
      if (done) done(r)
    })
  }

  // The answer to "use these compose files?". Yes hands back exactly the paths that were shown.
  function answerCompose(yes) {
    var a = composeAsk
    composeAsk = null
    if (!a || !yes) return
    ask("compose-trust", [a.rt, a.name, a.workdir || "-"].concat(a.files), function(r) {
      if (!r.ok) { root.actionError = r.error || "failed"; return }
      root.compose(a.verb, a.rt, a.name, a.done)
    })
  }

  // Everything that runs, on every runtime.
  function stopAll() {
    var byRt = {}
    groups.forEach(function(g) { g.containers.forEach(function(c) {
      if (c.state === "running" || c.state === "restarting" || c.state === "paused") (byRt[c.rt] = byRt[c.rt] || []).push(c.id)
    }) })
    Object.keys(byRt).forEach(function(rt) { root.act("stop", rt, byRt[rt]) })
  }

  // Ask the helper something and hand the parsed answer to done(answer).
  function query(name, args, done) { ask(name, args, done) }

  function ask(name, args, done) {
    var p = queryComponent.createObject(root, {
      command: [helper].concat(demo ? ["--demo"] : []).concat(["action", name])
        .concat((args || []).map(function(a) { return String(a) })),
      done: done
    })
    if (p) p.running = true
    else if (done) done({ ok: false, error: "no answer" })
  }

  function refresh() { if (collector.running) collector.write("refresh\n") }

  // A panel opened or closed: sample CPU and memory only while one is open.
  function watchStats(on) {
    statsWatchers = Math.max(0, statsWatchers + (on ? 1 : -1))
    sendStats()
  }

  function sendStats() {
    if (collector.running) collector.write(statsWatchers > 0 ? "stats on\n" : barLoad ? "stats slow\n" : "stats off\n")
  }

  function openTarget(target) {
    var p = openComponent.createObject(root, { command: ["xdg-open", target] })
    if (p) p.running = true
  }

  function openPath(path, done) {
    if (typeof path !== "string" || path.charAt(0) !== "/" || path.indexOf("\x00") >= 0) {
      if (done) done({ ok: false, error: "bad directory path" })
      return
    }
    actionError = ""
    ask("open-dir", [path], function(r) {
      if (!r.ok) root.actionError = r.error || "failed"
      if (done) done(r)
    })
  }

  function openPort(port) {
    var n = Number(port)
    if (n > 0 && n < 65536 && Math.floor(n) === n) openTarget("http://localhost:" + n)
  }

  // Pass clipboard contents via stdin so secrets never appear in /proc/<pid>/cmdline.
  function copy(value) {
    var p = pipeComponent.createObject(root, { command: ["wl-copy"], payload: String(value).slice(0, 400) })
    if (p) p.running = true
  }

  // A lot of text (log lines) for the clipboard, through stdin.
  function copyLong(value) {
    var p = pipeComponent.createObject(root, { command: ["wl-copy"], payload: String(value).slice(0, 400000) })
    if (p) p.running = true
  }

  function setSetting(name, value) {
    if (name !== "barCount" && name !== "notify" && name !== "barLoad") return
    root[name] = !!value
    if (root.home) settingsFile.setText(JSON.stringify({ barCount: barCount, barLoad: barLoad, notify: notify }, null, 2) + "\n")
    sendStats()
  }

  // ---- Snapshots ----------------------------------------------------------------

  function handleLine(line) {
    var d
    try { d = JSON.parse(line) } catch (e) { return }
    if (!d || typeof d !== "object" || typeof d.ok !== "boolean") return
    ok = d.ok
    runtimes = d.runtimes || []
    groups = d.groups || []
    counts = d.counts || counts
    events = d.events || []
    shelf = d.shelf || []
    jobs = d.jobs || []
    cpu = d.cpu || 0
    mem = d.mem || 0
    cpuHist = d.cpuHist || []
    memHist = d.memHist || []
    cores = d.cores || 1
    lastSample = d.t || Date.now() / 1000
    checkNews()
    seen = true
  }

  // Notify about crashes, failed health checks and out-of-memory kills that just happened.
  function checkNews() {
    var newest = newestEvent, newestSeq = newestEventSeq
    var now = Date.now() / 1000
    var freshNotified = {}
    for (var k in notified) if (now - notified[k] < 600) freshNotified[k] = notified[k]
    notified = freshNotified
    if (seen && notify && !demo) {
      for (var i = events.length - 1; i >= 0; i--) {
        var e = events[i]
        var hasSeq = typeof e.seq === "number" && e.seq > 0
        if (hasSeq ? e.seq <= newestEventSeq : e.t <= newestEvent) continue
        var key = e.id + ":" + e.kind
        if (notified[key] && now - notified[key] < 600) continue      // a restart loop says it once
        if (e.kind === "crashed") sendNotification(e.name + " crashed", "Exit code " + e.exit)
        else if (e.kind === "unhealthy") sendNotification(e.name + " is unhealthy", "Its health check fails")
        else if (e.kind === "oom") sendNotification(e.name + " ran out of memory", "The kernel stopped it")
        else if (e.kind === "recovered") sendNotification(e.name + " is healthy again", "Its health check passes")
        else continue
        notified[key] = now
      }
    }
    for (var j = 0; j < events.length; j++) {
      newest = Math.max(newest, events[j].t || 0)
      if (typeof events[j].seq === "number") newestSeq = Math.max(newestSeq, events[j].seq)
    }
    newestEvent = newest
    newestEventSeq = newestSeq
  }

  function sendNotification(headline, body) {
    var p = openComponent.createObject(root, {
      command: ["omarchy-notification-send", "--app-name", "Wharf", "-g", "󰡨",
                "--body-text", UiText.sharedText(body, false).slice(0, 400),
                UiText.notificationHeadline(headline, 200)]
    })
    if (p) p.running = true
  }

  // ---- Processes and files --------------------------------------------------------

  Process {
    id: collector
    running: true
    stdinEnabled: true
    command: root.demo ? [root.helper, "--demo", "--watch"] : [root.helper, "--watch"]
    onRunningChanged: if (running) { root.newestEventSeq = 0; root.sendStats() }
    stdout: SplitParser { onRead: function(line) { root.handleLine(line) } }
    onExited: restartTimer.restart()
  }

  Timer { id: restartTimer; interval: 5000; onTriggered: collector.running = true }

  Component {
    id: queryComponent
    Process {
      id: q
      property var done: null
      property bool started: false
      function finish(r) {
        gone.stop()
        var d = done
        done = null
        if (d) d(r)
        q.destroy()
      }
      // A helper that never started or died without output still has to answer.
      // (A property: Process takes no child objects.)
      property Timer gone: Timer { interval: 500; onTriggered: q.finish({ ok: false, error: "no answer" }) }
      onRunningChanged: {
        if (running) started = true
        else if (started && done) gone.start()
      }
      onExited: gone.start()
      stdout: StdioCollector {
        onStreamFinished: {
          var r
          try { r = JSON.parse(text) } catch (e) {}
          if (!r || typeof r.ok !== "boolean") r = { ok: false, error: "no answer" }
          q.finish(r)
        }
      }
    }
  }
  Component {
    id: openComponent
    Process {
      property bool started: false
      onRunningChanged: { if (running) started = true; else if (started) destroy() }
      onExited: destroy()
    }
  }
  Component {
    id: pipeComponent
    Process {
      property string payload: ""
      property bool started: false
      stdinEnabled: true
      onRunningChanged: {
        if (running) { started = true; write(payload); stdinEnabled = false }
        else if (started) destroy()
      }
      onExited: destroy()
    }
  }

  FileView {
    id: settingsFile
    path: root.home ? root.settingsPath : ""
    printErrors: false
    atomicWrites: true
    onLoaded: {
      var s = {}
      try { s = JSON.parse(text()) } catch (e) { s = {} }
      if (typeof s.barCount === "boolean") root.barCount = s.barCount
      if (typeof s.notify === "boolean") root.notify = s.notify
      if (typeof s.barLoad === "boolean") root.barLoad = s.barLoad
      root.sendStats()
    }
  }
}
