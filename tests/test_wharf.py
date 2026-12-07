"""Tests for bin/wharf: parsing what the runtimes print, grouping, and what actions refuse.

    python3 -m unittest discover -s tests
"""

import importlib.machinery
import importlib.util
import json
import unittest
from pathlib import Path

_path = str(Path(__file__).resolve().parent.parent / "bin" / "wharf")
_loader = importlib.machinery.SourceFileLoader("wharf", _path)
_spec = importlib.util.spec_from_loader("wharf", _loader)
wharf = importlib.util.module_from_spec(_spec)
_loader.exec_module(wharf)

ID = "9b6eb347de05bb33d4b911e3400c0038584f6bb08843e5f200b471e7bf9e694e"
ID2 = "cd3ae57a8527b546fd17be72ca92b85913266c5e92bcf954db4fad20fbab6968"


def inspected(**over):
    d = {
        "Id": ID, "Name": "/shop-web-1", "Created": "2026-11-07T16:56:49.410894077Z",
        "State": {"Status": "running", "Running": True, "ExitCode": 0, "OOMKilled": False, "Error": "",
                  "StartedAt": "2026-11-07T16:56:56.524481083Z", "FinishedAt": "0001-01-01T00:00:00Z",
                  "Health": {"Status": "healthy"}},
        "RestartCount": 2,
        "Config": {"Image": "nginx:alpine", "Labels": {
            "com.docker.compose.project": "shop", "com.docker.compose.service": "web",
            "com.docker.compose.project.working_dir": "/home/me/shop"}},
        "HostConfig": {"RestartPolicy": {"Name": "unless-stopped"}, "PortBindings": {}},
        "NetworkSettings": {"Ports": {
            "80/tcp": [{"HostIp": "0.0.0.0", "HostPort": "8080"}, {"HostIp": "::", "HostPort": "8080"}],
            "443/tcp": None}},
        "Mounts": [{"Type": "volume", "Name": "shop_data", "Source": "/var/lib/docker/volumes/shop_data/_data",
                    "Destination": "/data"}],
    }
    d.update(over)
    return d


class Parsing(unittest.TestCase):
    def test_sizes(self):
        self.assertEqual(wharf.parse_size("1.5kB"), 1500)
        self.assertEqual(wharf.parse_size("2MiB"), 2 * 1024 ** 2)
        self.assertAlmostEqual(wharf.parse_size("85.75GB (65%)"), 85.75e9)
        self.assertEqual(wharf.parse_size("--"), 0)
        self.assertEqual(wharf.parse_size(None), 0)

    def test_times(self):
        self.assertEqual(wharf.parse_time("0001-01-01T00:00:00Z"), 0)
        self.assertEqual(wharf.parse_time("nonsense"), 0)
        z = wharf.parse_time("2026-11-07T16:56:49.410894077Z")
        offset = wharf.parse_time("2026-11-07T17:56:49.410894077+01:00")
        self.assertGreater(z, 1.7e9)
        self.assertAlmostEqual(z, offset, places=3)

    def test_docker_stats_lines(self):
        out = ('\x1b[2J\x1b[H{"CPUPerc":"101.33%","ID":"' + ID + '","MemUsage":"692KiB / 62.7GiB",'
               '"NetIO":"1.2kB / 0B","PIDs":"3"}\nnot json\n')
        s = wharf.parse_stats(out)[ID]
        self.assertEqual(s["cpu"], 101.33)
        self.assertEqual(s["mem"], 692 * 1024)
        self.assertEqual(s["rx"], 1200)
        self.assertEqual(s["pids"], 3)

    def test_podman_stats_array(self):
        out = json.dumps([{"id": ID2, "cpu_percent": "0.12%", "mem_usage": "299kB / 98.7GB",
                           "net_io": "-- / --", "pids": "1"}])
        s = wharf.parse_stats(out)[ID2]
        self.assertEqual((s["cpu"], s["mem"], s["rx"]), (0.12, 299000, 0))

    def test_stats_ignores_bad_ids(self):
        self.assertEqual(wharf.parse_stats('{"ID":"../../etc","CPUPerc":"1%"}'), {})


class Normalise(unittest.TestCase):
    def test_docker_container(self):
        c = wharf.normalise("docker", inspected())
        self.assertEqual((c["name"], c["state"], c["health"]), ("shop-web-1", "running", "healthy"))
        self.assertEqual((c["project"], c["service"], c["workdir"]), ("shop", "web", "/home/me/shop"))
        self.assertEqual(c["ports"], [{"host": 8080, "container": 80, "proto": "tcp", "local": False}])
        self.assertEqual(c["mounts"][0]["source"], "shop_data")
        self.assertEqual(c["restarts"], 2)
        self.assertGreater(c["started"], 0)
        self.assertEqual(c["finished"], 0)

    def test_podman_states_and_local_ports(self):
        d = inspected(State={"Status": "stopped", "ExitCode": 137},
                      NetworkSettings={"Ports": {"80/tcp": [{"HostIp": "127.0.0.1", "HostPort": "18998"}]}})
        c = wharf.normalise("podman", d)
        self.assertEqual((c["state"], c["exitCode"], c["health"]), ("exited", 137, ""))
        self.assertTrue(c["ports"][0]["local"])

    def test_stopped_container_uses_port_bindings(self):
        d = inspected(NetworkSettings={"Ports": {}},
                      HostConfig={"PortBindings": {"5432/tcp": [{"HostIp": "", "HostPort": "5432"}]}})
        self.assertEqual(wharf.normalise("docker", d)["ports"][0]["host"], 5432)

    def test_hostile_values(self):
        d = inspected(Id="not-an-id")
        self.assertIsNone(wharf.normalise("docker", d))
        d = inspected(Name="/\x1b[31mred\x1b[0m<b>", Config={"Image": "x" * 999, "Labels": "nope"},
                      NetworkSettings={"Ports": {"80/tcp": [{"HostPort": "99999"}, {"HostPort": "x"}], "bad": 1}})
        c = wharf.normalise("docker", d)
        self.assertEqual(c["name"], "red<b>")          # escape codes go; markup stays text (QML shows it plain)
        self.assertEqual(len(c["image"]), 160)
        self.assertEqual((c["project"], c["ports"]), ("", []))


class Events(unittest.TestCase):
    def docker(self, action, **attrs):
        attrs.setdefault("name", "shop-web-1")
        return json.dumps({"Type": "container", "Action": action, "time": 1796572203,
                           "Actor": {"ID": ID, "Attributes": attrs}})

    def test_docker_events(self):
        e = wharf.parse_event("docker", self.docker("die", exitCode="1"))
        self.assertEqual((e["action"], e["exit"], e["name"]), ("die", 1, "shop-web-1"))
        self.assertEqual(wharf.parse_event("docker", self.docker("health_status: unhealthy"))["action"], "unhealthy")
        self.assertIsNone(wharf.parse_event("docker", self.docker("exec_start: sh")))
        self.assertIsNone(wharf.parse_event("docker", "garbage"))

    def test_podman_events(self):
        line = json.dumps({"ContainerExitCode": 137, "ID": ID2, "Name": "box", "Status": "died",
                           "time": 1796572215, "Type": "container", "Attributes": None})
        e = wharf.parse_event("podman", line)
        self.assertEqual((e["action"], e["exit"], e["name"]), ("die", 137, "box"))

    def feed(self, *events):
        st = wharf.State([])
        for action, code, t in events:
            st.feed({"rt": "docker", "id": ID, "name": "x", "action": action, "exit": code, "t": t})
        return [e["kind"] for e in st.events]

    def test_crash_or_stop(self):
        self.assertEqual(self.feed(("die", 1, 100)), ["crashed"])
        self.assertEqual(self.feed(("kill", 0, 100), ("die", 1, 101)), ["stopped"])     # asked for
        self.assertEqual(self.feed(("die", 137, 100)), ["stopped"])                     # podman stop
        self.assertEqual(self.feed(("kill", 0, 10), ("die", 2, 100)), ["crashed"])      # an old kill is no excuse
        self.assertEqual(self.feed(("oom", 0, 100), ("die", 137, 100)), ["stopped", "oom"])


class Snapshot(unittest.TestCase):
    def row(self, name, project, state, **more):
        c = wharf.normalise("docker", inspected(Name="/" + name))
        c.update({"project": project, "state": state, "health": ""})
        c.update(more)
        return c

    def test_groups_and_counts(self):
        rows = [self.row("old-db-1", "old", "exited"), self.row("solo", "", "running"),
                self.row("shop-api-1", "shop", "running", health="unhealthy", cpu=20, mem=5),
                self.row("shop-db-1", "shop", "exited")]
        s = wharf.build_snapshot([{"key": "docker", "ok": True}], rows, [], [], [])
        self.assertEqual([g["name"] for g in s["groups"]], ["shop", "", "old"])    # running first, standalone after
        shop = s["groups"][0]
        self.assertEqual((shop["running"], shop["total"], shop["bad"], shop["cpu"]), (1, 2, 1, 20))
        self.assertEqual(shop["containers"][0]["name"], "shop-api-1")              # what runs comes first
        self.assertEqual(s["counts"]["running"], 2)
        self.assertEqual(s["counts"]["unhealthy"], 1)
        self.assertEqual(s["counts"]["stopped"], 2)
        self.assertTrue(s["ok"])

    def test_demo_is_valid(self):
        rows = wharf.demo_rows(0, {})
        s = wharf.build_snapshot([], rows, [], [], [])
        self.assertEqual(s["counts"]["total"], len(rows))
        json.dumps(s)


class Projects(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.old = (wharf.STATE_DIR, wharf.SHELF_FILE)
        wharf.STATE_DIR = Path(self.dir.name)
        wharf.SHELF_FILE = Path(self.dir.name) / "projects.json"
        self.addCleanup(lambda: setattr(wharf, "STATE_DIR", self.old[0]))
        self.addCleanup(lambda: setattr(wharf, "SHELF_FILE", self.old[1]))
        self.compose = Path(self.dir.name) / "compose.yaml"
        self.compose.write_text("services: {}\n")

    def container(self):
        d = inspected()
        d["Config"]["Labels"]["com.docker.compose.project.config_files"] = str(self.compose) + ",relative.yaml"
        return wharf.normalise("docker", d)

    def test_files_come_from_labels(self):
        c = self.container()
        self.assertEqual(c["files"], [str(self.compose)])          # the relative path is dropped
        found = wharf.projects_of([c])
        self.assertEqual(found["docker:shop"]["files"], [str(self.compose)])

    def test_compose_command(self):
        rt = wharf.Runtime("docker", "Docker", "/usr/bin/docker")
        project = {"name": "shop", "workdir": self.dir.name, "files": [str(self.compose), "/gone.yaml"]}
        files, workdir = wharf.compose_files(project)
        self.assertEqual((files, workdir), ([str(self.compose)], self.dir.name))       # only what exists
        self.assertEqual(wharf.compose_base(rt, "shop", files, workdir),
                         ["/usr/bin/docker", "compose", "-p", "shop", "--project-directory", self.dir.name,
                          "-f", str(self.compose)])
        self.assertEqual(wharf.compose_base(rt, "shop"), ["/usr/bin/docker", "compose", "-p", "shop"])

    def test_compose_files_need_a_yes(self):
        from unittest import mock
        rt = wharf.Runtime("docker", "Docker", "/usr/bin/docker")
        project = {"rt": "docker", "name": "shop", "workdir": self.dir.name, "files": [str(self.compose)]}
        ran = []
        with mock.patch.object(wharf, "find_project", return_value=project), \
                mock.patch.object(wharf, "run", side_effect=lambda cmd, timeout=0: ran.append(cmd) or (0, "", "")), \
                mock.patch.object(wharf, "launch_terminal", side_effect=lambda title, cmd: ran.append(cmd) or True):
            for verb in ("up", "pull", "build"):
                r = wharf.action([rt], ["compose", "docker", verb, "shop"])
                self.assertFalse(r["ok"])
                self.assertEqual(r["confirm"]["files"], [str(self.compose)])
            self.assertEqual(ran, [])                                     # a label alone runs nothing
            # Saying yes to other paths than the ones there now does not count.
            self.assertFalse(wharf.action([rt], ["compose-trust", "docker", "shop", self.dir.name, "/etc/passwd"])["ok"])
            self.assertFalse(wharf.action([rt], ["compose-trust", "docker", "shop", "-", str(self.compose)])["ok"])
            self.assertFalse(wharf.action([rt], ["compose", "docker", "up", "shop"])["ok"])
            self.assertTrue(wharf.action([rt], ["compose-trust", "docker", "shop", self.dir.name, str(self.compose)])["ok"])
            self.assertTrue(wharf.action([rt], ["compose", "docker", "up", "shop"])["ok"])
            self.assertEqual(ran, [["/usr/bin/docker", "compose", "-p", "shop", "--project-directory", self.dir.name,
                                    "-f", str(self.compose), "up", "-d"]])
            # The label now points somewhere else: the yes does not carry over.
            other = Path(self.dir.name) / "other.yaml"
            other.write_text("services: {}\n")
            project["files"] = [str(other)]
            r = wharf.action([rt], ["compose", "docker", "up", "shop"])
            self.assertEqual(r["confirm"]["files"], [str(other)])
            # A symlink swapped in for the confirmed file is a different file.
            project["files"] = [str(self.compose)]
            self.compose.unlink()
            self.compose.symlink_to(other)
            self.assertIn("confirm", wharf.action([rt], ["compose", "docker", "up", "shop"]))
            self.assertEqual(len(ran), 1)

    def test_down_and_logs_go_by_name(self):
        from unittest import mock
        rt = wharf.Runtime("docker", "Docker", "/usr/bin/docker")
        project = {"rt": "docker", "name": "shop", "workdir": self.dir.name, "files": [str(self.compose)]}
        ran = []
        with mock.patch.object(wharf, "find_project", return_value=project), \
                mock.patch.object(wharf, "run", side_effect=lambda cmd, timeout=0: ran.append(cmd) or (0, "", "")):
            self.assertTrue(wharf.action([rt], ["compose", "docker", "down", "shop"])["ok"])
        self.assertEqual(ran, [["/usr/bin/docker", "compose", "-p", "shop", "down"]])     # no file from a label

    def test_shelf_round_trip_and_bad_entries(self):
        wharf.save_shelf({"docker:shop": {"rt": "docker", "name": "shop", "workdir": "/w", "files": ["/w/c.yaml"], "seen": 5}})
        self.assertEqual(wharf.load_shelf()["docker:shop"]["files"], ["/w/c.yaml"])
        wharf.SHELF_FILE.write_text(json.dumps({
            "x": {"rt": "rkt", "name": "a", "files": []},                      # unknown runtime
            "y": {"rt": "docker", "name": "-rf", "files": ["/c.yaml"]},        # a name that reads as an option
            "z": {"rt": "docker", "name": "ok", "workdir": "rel", "files": ["rel.yaml", "/abs.yaml"]}}))
        shelf = wharf.load_shelf()
        self.assertEqual(list(shelf), ["docker:ok"])
        self.assertEqual((shelf["docker:ok"]["workdir"], shelf["docker:ok"]["files"]), ("", ["/abs.yaml"]))
        wharf.SHELF_FILE.write_text("not json")
        self.assertEqual(wharf.load_shelf(), {})

    def test_shelved_project_in_snapshot(self):
        s = wharf.build_snapshot([], [], [], [], [], [{"key": "docker:shop", "name": "shop"}])
        self.assertEqual(s["shelf"][0]["name"], "shop")


class Recovery(unittest.TestCase):
    def test_recovered_only_after_unhealthy(self):
        st = wharf.State([])
        ev = {"rt": "docker", "id": ID, "name": "x", "exit": 0}
        st.feed(dict(ev, action="healthy", t=1))
        self.assertEqual(len(st.events), 0)
        st.feed(dict(ev, action="unhealthy", t=2))
        st.feed(dict(ev, action="healthy", t=3))
        self.assertEqual([e["kind"] for e in st.events], ["recovered", "unhealthy"])


class Demo(unittest.TestCase):
    def test_every_page_has_an_answer(self):
        for name in ("logs", "details", "top", "df", "inventory", "stop", "engine"):
            self.assertTrue(wharf.demo_action([name, "docker", ID])["ok"], name)


class Actions(unittest.TestCase):
    def setUp(self):
        self.rts = [wharf.Runtime("docker", "Docker", "/bin/false")]

    def refused(self, *args):
        with self.assertRaises(wharf.Refused):
            wharf.action(self.rts, list(args))

    def test_refusals(self):
        self.refused()
        self.refused("explode", "docker", ID)
        self.refused("stop", "rkt", ID)                      # unknown runtime
        self.refused("stop", "docker", "--all")              # an option instead of an id
        self.refused("stop", "docker", ID, "; rm -rf /")
        self.refused("remove", "docker")
        self.refused("logs", "docker", ID, "many")
        self.refused("prune", "docker", "volumes")           # volumes are never pruned
        self.refused("prune", "docker", "images", "extra")
        self.refused("term", "docker", "exec", ID)
        self.refused("details", "docker", "--format={{.}}")
        self.refused("top", "docker", ID, "extra")
        self.refused("compose", "docker", "exec", "shop")       # only up, down, pull, build, logs
        self.refused("engine", "docker")
        self.refused("engine-set", "docker", "boot", "maybe")
        self.refused("engine-set", "docker", "socket", "on")     # Podman's switch, not Docker's
        self.refused("engine-set", "docker", "--now", "on")
        self.refused("engine-do", "docker", "stop")
        self.refused("engine-do", "podman", "restart")
        self.refused("engine-context", "docker", "--help")
        self.refused("compose", "docker", "up", "-f/etc/passwd")
        self.refused("compose", "docker", "up", "shop", "-f", "/tmp/evil.yaml")
        self.refused("forget", "docker", "../x")
        self.refused("rmi", "docker", "--all")
        self.refused("rmi", "docker", "ubuntu:latest")           # ids only
        self.refused("rmvol", "docker", "-f")
        self.refused("rmvol", "docker", "a/b")
        self.refused("inventory")

    def test_failed_command_reports(self):
        r = wharf.action(self.rts, ["stop", "docker", ID])
        self.assertFalse(r["ok"])
        self.assertTrue(r["error"])

    def test_error_texts(self):
        self.assertIn("not running", wharf.short_error("Cannot connect to the Docker daemon", "Docker"))
        self.assertIn("No access", wharf.short_error("permission denied while trying to connect", "Docker"))





class Jobs(unittest.TestCase):
    def proc(self, *argv, cwd="/home/me/Work/shop", started=1000.0):
        return {"pid": 1, "argv": list(argv), "cwd": cwd, "started": started}

    def row(self, state="running", health="", project="shop"):
        return {"rt": "docker", "project": project, "workdir": "/home/me/Work/shop", "state": state, "health": health}

    def jobs(self, procs, rows=(), builds=None, now=1100.0):
        return wharf.find_jobs(procs, list(rows), {}, lambda key: builds, now)

    def test_what_a_process_is_doing(self):
        job = wharf.parse_job(self.proc("docker", "compose", "--env-file", ".env.x", "up", "--build"))
        self.assertEqual((job["kind"], job["verb"], job["build"]), ("compose", "up", True))
        job = wharf.parse_job(self.proc("/usr/lib/docker/cli-plugins/docker-compose", "compose", "-p", "web", "-f", "infra/c.yml", "pull"))
        self.assertEqual((job["verb"], job["name"], job["folder"]), ("pull", "web", "/home/me/Work/shop/infra"))
        self.assertEqual(wharf.parse_job(self.proc("docker", "buildx", "build", "-t", "api:dev", "."))["name"], "api:dev")
        self.assertEqual(wharf.parse_job(self.proc("podman", "pull", "alpine:3"))["name"], "alpine:3")
        for quiet in (("docker", "events", "--filter", "type=container"), ("docker", "stats", "--no-stream"),
                      ("docker", "compose", "logs", "-f"), ("docker", "compose", "-p", "; rm", "ps"), ("docker",)):
            self.assertIsNone(wharf.parse_job(self.proc(*quiet)), quiet)
        self.assertEqual(wharf.parse_job(self.proc("docker", "compose", "-p", "$(x)", "up"))["name"], "")

    def test_build_shows_its_steps(self):
        up = self.proc("docker", "compose", "up", "--build")
        got = self.jobs([up, up], builds={"count": 2, "done": 7, "total": 20})
        self.assertEqual(len(got), 1)                                   # the CLI and its plugin are one job
        self.assertEqual((got[0]["key"], got[0]["phase"], got[0]["done"], got[0]["total"]), ("docker:shop", "building", 7, 20))

    def test_attached_up_is_not_work(self):
        up = self.proc("docker", "compose", "up")
        none = {"count": 0, "done": 0, "total": 0}
        self.assertEqual(self.jobs([up], [self.row()], none), [])                       # everything runs: just attached
        self.assertEqual(self.jobs([up], [self.row("created")], none)[0]["phase"], "starting")
        self.assertEqual(self.jobs([up], [self.row(health="starting")], none)[0]["phase"], "starting")
        self.assertEqual(self.jobs([up], [], none)[0]["phase"], "starting")              # nothing exists yet
        self.assertEqual(self.jobs([up], [self.row()], none, now=1005.0)[0]["phase"], "starting")   # only just began
        self.assertEqual(self.jobs([up], [self.row()], None), [])                        # no build answer: same rule

    def test_names_come_from_known_projects(self):
        pull = self.proc("docker", "compose", "pull", cwd="/home/me/Work/shop")
        rows = [dict(self.row(), project="webshop")]
        self.assertEqual(self.jobs([pull], rows)[0]["name"], "webshop")
        self.assertEqual(self.jobs([self.proc("docker", "compose", "pull", cwd="/srv/My App!")])[0]["name"], "myapp")


def _load(name):
    path = str(Path(__file__).resolve().parent.parent / "bin" / name)
    loader = importlib.machinery.SourceFileLoader(name.replace("-", "_"), path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return module


engine = _load("wharf-engine")


def fake_root(cmd):
    """What `sudo install -T ... -b -S .wharf-bak <new> <config>` does, without root."""
    import shutil as _sh
    import os as _os
    assert cmd[0].endswith("/install") and cmd[1:3] == ["-T", "-m"] and cmd[4] == "-o" and cmd[6] == "-g" \
        and cmd[8:11] == ["-b", "-S", ".wharf-bak"], cmd
    src, dst = Path(cmd[-2]), Path(cmd[-1])
    if dst.exists():
        _os.replace(dst, str(dst) + ".wharf-bak")           # -b moves the old file aside as it is
    _sh.copyfile(src, dst)
    _os.chmod(dst, int(cmd[3], 8))
    return 0


class Engine(unittest.TestCase):
    def test_log_limit_switch(self):
        self.assertFalse(wharf.log_limit("json-file", {})["on"])
        on = wharf.log_limit("json-file", {"log-opts": {"max-size": "10m", "max-file": "5"}})
        self.assertTrue(on["on"])
        self.assertIn("5 × 10m", on["text"])
        self.assertTrue(wharf.log_limit("local", {})["fixed"])       # rotates by itself: nothing to switch
        self.assertIsNone(wharf.log_limit("journald", {}))
        self.assertFalse(wharf.log_limit("json-file", {"log-opts": "nonsense"})["on"])

    def test_daemon_json_reading(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "daemon.json"
            self.assertEqual(wharf.read_daemon_json(f), ({}, True))          # no file: defaults
            f.write_text("{ not json")
            self.assertEqual(wharf.read_daemon_json(f), ({}, False))
            f.write_text("[1]")
            self.assertEqual(wharf.read_daemon_json(f), ({}, False))
            f.write_text('{"bip": "10.0.0.1/24"}')
            self.assertEqual(wharf.read_daemon_json(f), ({"bip": "10.0.0.1/24"}, True))

    def test_helper_runs_as_the_user(self):
        cmd = wharf.engine_helper("live-restore", "on")
        self.assertEqual(cmd, ["/usr/bin/python3", "-I", str(wharf.ENGINE_HELPER), "live-restore", "on"])
        self.assertNotIn("sudo", cmd)                       # no plugin code as root
        self.assertTrue(wharf.ENGINE_HELPER.exists())

    def test_only_system_tools_go_to_sudo(self):
        import contextlib, io
        from unittest import mock
        ran = []
        with mock.patch.object(engine, "call", side_effect=lambda cmd: ran.append(cmd) or 0), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(engine.as_root(["/usr/bin/systemctl", "restart", "docker.service"]), 0)
            for bad in ([str(wharf.ENGINE_HELPER), "restart"], ["systemctl", "restart"], ["./x"],
                        ["/home/me/bin/systemctl"], ["/tmp/install"], []):
                with self.assertRaises(engine.Stop):
                    engine.as_root(bad)
        self.assertEqual(len(ran), 1)
        self.assertEqual(ran[0][0], "/usr/bin/sudo")
        self.assertEqual(ran[0][1:], ["/usr/bin/systemctl", "restart", "docker.service"])

    def test_switches_keep_the_rest(self):
        old = {"dns": ["1.1.1.1"], "log-opts": {"labels": "x"}}
        new = engine.changed(old, "log-limit", True)
        self.assertEqual(new["log-opts"], {"labels": "x", "max-size": "10m", "max-file": "5"})
        self.assertEqual(new["dns"], ["1.1.1.1"])
        self.assertEqual(old["log-opts"], {"labels": "x"})                    # the original is untouched
        self.assertEqual(engine.changed(new, "log-limit", False), old)
        self.assertEqual(engine.changed({"log-opts": {"max-size": "1m"}}, "log-limit", False), {})
        self.assertEqual(engine.changed({}, "live-restore", True), {"live-restore": True})
        self.assertEqual(engine.changed({"live-restore": True, "bip": "x"}, "live-restore", False), {"bip": "x"})
        with self.assertRaises(engine.Stop):
            engine.changed({}, "userns-remap", True)

    def test_install_checks_first_and_keeps_a_backup(self):
        import contextlib, io, tempfile
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()):
            config, backup = Path(d) / "daemon.json", Path(d) / "daemon.json.wharf-bak"
            config.write_text('{"old": true}\n')
            ran = []
            root = lambda cmd: ran.append(cmd) or fake_root(cmd)
            with self.assertRaises(engine.Stop):
                engine.install("{ nope", config, backup, check=lambda p: "", root=root)
            with self.assertRaises(engine.Stop):
                engine.install("[]", config, backup, check=lambda p: "", root=root)
            with self.assertRaises(engine.Stop):                              # dockerd says no
                engine.install('{"new": 1}', config, backup, check=lambda p: "unknown key new", root=root)
            with self.assertRaises(engine.Stop):                              # the backup stays next to it
                engine.install('{"new": 1}', config, Path(d) / "elsewhere", check=lambda p: "", root=root)
            self.assertEqual(ran, [])                                         # nothing reached sudo
            self.assertEqual(config.read_text(), '{"old": true}\n')
            self.assertEqual(sorted(x.name for x in Path(d).iterdir()), ["daemon.json"])
            engine.install('{"new": 1}', config, backup, check=lambda p: "", root=root)
            self.assertEqual(len(ran), 1)
            self.assertEqual(json.loads(config.read_text()), {"new": 1})
            self.assertEqual(json.loads(backup.read_text()), {"old": True})
            with self.assertRaises(engine.Stop):                              # sudo refused or failed
                engine.install('{"newer": 1}', config, backup, check=lambda p: "", root=lambda cmd: 1)
            self.assertEqual(json.loads(config.read_text()), {"new": 1})

    def test_helper_refuses_root_and_odd_arguments(self):
        import contextlib, io
        from unittest import mock
        with contextlib.redirect_stdout(io.StringIO()):
            with mock.patch.object(engine.os, "geteuid", return_value=0):
                self.assertEqual(engine.main(["restart"]), 2)
            self.assertEqual(engine.main(["--help"]), 0)
            self.assertEqual(engine.main(["explode"]), 2)
            self.assertEqual(engine.main(["boot", "maybe"]), 2)

    def test_validate_fails_closed_when_dockerd_missing(self):
        import tempfile
        from unittest import mock
        with tempfile.TemporaryDirectory() as d:
            cfg = Path(d) / "daemon.json"
            cfg.write_text("{}\n")
            with mock.patch.object(engine.shutil, "which", return_value=None):
                err = engine.validate(cfg)
            self.assertIn("dockerd not found", err)

    def test_install_refuses_symlinks(self):
        import contextlib, io, tempfile
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()):
            root = Path(d)
            target = root / "secret.json"
            target.write_text('{"keep": true}\n')
            config_link = root / "daemon-link.json"
            config_link.symlink_to(target)
            with self.assertRaises(engine.Stop):
                engine.install('{"a": 1}', config_link, root / "daemon-link.json.wharf-bak", check=lambda p: "", root=fake_root)
            self.assertEqual(target.read_text(), '{"keep": true}\n')

            config = root / "daemon.json"
            backup_link = root / "daemon.json.wharf-bak"
            backup_link.symlink_to(target)
            config.write_text('{"old": true}\n')
            with self.assertRaises(engine.Stop):
                engine.install('{"a": 1}', config, backup_link, check=lambda p: "", root=fake_root)
            self.assertEqual(target.read_text(), '{"keep": true}\n')

    def test_install_never_widens_access(self):
        import contextlib, io, os, stat, tempfile
        with tempfile.TemporaryDirectory() as d, contextlib.redirect_stdout(io.StringIO()):
            config, backup = Path(d) / "daemon.json", Path(d) / "daemon.json.wharf-bak"
            ran = []
            root = lambda cmd: ran.append(cmd) or fake_root(cmd)
            for mode, want in ((0o600, "0600"), (0o640, "0640"), (0o644, "0644"), (0o666, "0644"), (0o400, "0400")):
                for old in (config, backup):
                    if old.exists():
                        old.unlink()
                config.write_text('{"old": true}\n')
                os.chmod(config, mode)
                engine.install('{"new": 1}', config, backup, check=lambda p: "", root=root)
                cmd = ran[-1]
                self.assertEqual(cmd[3], want)                                   # never wider than it was
                self.assertEqual((cmd[5], cmd[7]), (str(os.getuid()), str(os.getgid())))   # owner and group kept
                self.assertEqual(stat.S_IMODE(config.stat().st_mode), int(want, 8))
                self.assertEqual(stat.S_IMODE(backup.stat().st_mode), mode)       # the backup is the old file itself
                src = Path(cmd[-2])
                self.assertFalse(src.exists())                                    # the working copy is gone
            config.unlink()
            self.assertEqual(engine.access_of(config), ("0644", "root", "root"))  # nothing to preserve yet
            os.mkfifo(config)
            with self.assertRaises(engine.Stop):
                engine.access_of(config)

    def test_private_settings_are_read_through_sudo(self):
        import contextlib, io, types
        from unittest import mock
        ran = []
        def run(cmd, **kw):
            ran.append(cmd)
            return types.SimpleNamespace(returncode=0, stdout=b'{"bip": "x"}')
        with mock.patch.object(engine.Path, "read_text", side_effect=PermissionError()), \
                mock.patch.object(engine.subprocess, "run", side_effect=run), contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(engine.load(Path("/etc/docker/daemon.json")), {"bip": "x"})
        self.assertEqual(ran, [["/usr/bin/sudo", "/usr/bin/cat", "--", "/etc/docker/daemon.json"]])

    def test_pick_editor(self):
        from unittest import mock
        with mock.patch.object(engine.shutil, "which", side_effect=lambda name, path=None: "/usr/bin/" + name if name in ("code", "nano") else None):
            self.assertEqual(engine.pick_editor("missing"), ["/usr/bin/nano"])
            self.assertEqual(engine.pick_editor("code --wait"), ["/usr/bin/code", "--wait"])


class SecurityAndRegressions(unittest.TestCase):
    def test_finite_numbers_and_bidi_stripping(self):
        self.assertEqual(wharf.parse_size("9" * 400 + "TB"), 0.0)
        self.assertEqual(wharf.finite_float(float("inf")), 0.0)
        self.assertEqual(wharf.finite_float(float("nan")), 0.0)
        self.assertEqual(wharf.finite_float(True), 0.0)
        self.assertEqual(wharf.text("hi\u202eevil\x85\x9fok"), "hievilok")

    def test_paths_reject_newlines_and_mounts_detect_files(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "evil.desktop"
            f.write_text("[Desktop Entry]\n")
            sub = Path(d) / "sub"
            sub.mkdir()
            raw = inspected(
                Config={"Image": "nginx", "Labels": {
                    "com.docker.compose.project": "shop",
                    "com.docker.compose.project.working_dir": "/good\n/bad",
                    "com.docker.compose.project.config_files": f"{d}/ok.yml,/bad\nfile.yml",
                }},
                Mounts=[
                    {"Type": "bind", "Source": str(f), "Destination": "/f"},
                    {"Type": "bind", "Source": str(sub), "Destination": "/sub"},
                ],
            )
            c = wharf.normalise("docker", raw)
            self.assertEqual(c["workdir"], "")
            self.assertEqual(c["files"], [f"{d}/ok.yml"])
            self.assertFalse(c["mounts"][0]["isDir"])
            self.assertTrue(c["mounts"][1]["isDir"])

    def test_open_dir_refuses_files_and_bad_paths(self):
        import tempfile
        from unittest import mock
        rts = [wharf.Runtime("docker", "Docker", "/bin/false")]
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "payload.desktop"
            f.write_text("[Desktop Entry]\n")
            with self.assertRaises(wharf.Refused):
                wharf.action(rts, ["open-dir", "relative/path"])
            with self.assertRaises(wharf.Refused):
                wharf.action(rts, ["open-dir", "/tmp/a\nb"])
            r = wharf.action(rts, ["open-dir", str(f)])
            self.assertFalse(r["ok"])
            r2 = wharf.action(rts, ["open-dir", str(Path(d) / "missing")])
            self.assertFalse(r2["ok"])
            with mock.patch.object(wharf.shutil, "which", return_value="/usr/bin/xdg-open"), \
                 mock.patch.object(wharf.subprocess, "Popen") as popen:
                r3 = wharf.action(rts, ["open-dir", d])
                self.assertTrue(r3["ok"])
                popen.assert_called_once()

    def test_shelf_survives_malformed_seen_and_newlines(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            old = (wharf.STATE_DIR, wharf.SHELF_FILE)
            wharf.STATE_DIR, wharf.SHELF_FILE = Path(d), Path(d) / "projects.json"
            try:
                wharf.SHELF_FILE.write_text(json.dumps({
                    "docker:ok": {"rt": "docker", "name": "ok", "workdir": "/ok\nbad",
                                  "files": ["/ok.yml", "/bad\n.yml"], "seen": "not-a-float"}
                }))
                shelf = wharf.load_shelf()
                self.assertEqual(shelf["docker:ok"]["workdir"], "")
                self.assertEqual(shelf["docker:ok"]["files"], ["/ok.yml"])
                self.assertEqual(shelf["docker:ok"]["seen"], 0.0)
            finally:
                wharf.STATE_DIR, wharf.SHELF_FILE = old

    def test_same_second_events_have_monotonic_seq_and_unhealthy_prunes(self):
        st = wharf.State([])
        st.feed({"rt": "docker", "id": ID, "name": "a", "action": "unhealthy", "exit": 0, "t": 1000.0})
        st.feed({"rt": "docker", "id": ID2, "name": "b", "action": "die", "exit": 1, "t": 1000.0})
        self.assertEqual(len(st.events), 2)
        self.assertGreater(st.events[0]["seq"], st.events[1]["seq"])
        self.assertIn(ID, st.unhealthy)
        st.feed({"rt": "docker", "id": ID, "name": "a", "action": "destroy", "exit": 0, "t": 1001.0})
        self.assertNotIn(ID, st.unhealthy)

    def test_snapshot_hides_jobs_when_stats_slow_and_clears_hist_when_off(self):
        st = wharf.State([])
        st.stats_on = True
        st.stats_slow = True
        st.jobs = [{"key": "docker:shop", "name": "shop"}]
        self.assertEqual(st.snapshot()["jobs"], [])
        st.cpu_hist[ID] = wharf.deque([10.0], maxlen=wharf.HISTORY)
        st.stats_on = False
        st.snapshot()
        self.assertEqual(st.cpu_hist, {})

    def test_podman_used_volumes_exact_match(self):
        from unittest import mock
        rt = wharf.Runtime("podman", "Podman", "/usr/bin/podman")
        fake = json.dumps([{"Mounts": ["shop_data", "/home/me/data-backup"]}])
        with mock.patch.object(wharf, "run", return_value=(0, fake, "")):
            used, ok = wharf.podman_used_volumes(rt)
            self.assertTrue(ok)
            self.assertIn("shop_data", used)
            self.assertNotIn("data", used)
        with mock.patch.object(wharf, "run", return_value=(1, "", "err")):
            used, ok = wharf.podman_used_volumes(rt)
            self.assertFalse(ok)

    def test_tui_requires_lazydocker_binary(self):
        from unittest import mock
        rts = [wharf.Runtime("docker", "Docker", "/bin/false")]
        with mock.patch.object(wharf.shutil, "which", side_effect=lambda n: "/usr/share/omarchy/bin/omarchy-launch-docker-tui" if n == "omarchy-launch-docker-tui" else None):
            r = wharf.action(rts, ["tui"])
            self.assertFalse(r["ok"])
            self.assertIn("not installed", r["error"])

    def test_main_does_not_swallow_action_help_flag(self):
        import contextlib, io
        from unittest import mock
        buf = io.StringIO()
        with mock.patch.object(wharf, "find_runtimes", return_value=[wharf.Runtime("docker", "Docker", "/bin/false")]), \
             contextlib.redirect_stdout(buf):
            rc = wharf.main(["action", "engine-context", "docker", "--help"])
        self.assertEqual(rc, 2)
        self.assertFalse(json.loads(buf.getvalue())["ok"])

    def test_logs_refuses_extra_args_and_bounded_reader_caps_memory(self):
        import sys
        rts = [wharf.Runtime("docker", "Docker", "/bin/false")]
        with self.assertRaises(wharf.Refused):
            wharf.action(rts, ["logs", "docker", ID, "10", "extra"])
        rc, out = wharf.read_logs_bounded([sys.executable, "-c", "import sys; sys.stdout.write('x' * 300000)"],
                                          timeout=5, keep=4096, max_read=16384)
        self.assertEqual(rc, 0)
        self.assertLessEqual(len(out), 4096)

    def test_malformed_runtime_json_does_not_crash(self):
        from unittest import mock
        rt = wharf.Runtime("docker", "Docker", "/bin/false")
        with mock.patch.object(wharf, "run", side_effect=[(0, ID + "\n", ""), (0, '{"not":"a-list"}', "")]):
            self.assertIsNone(rt.list())
        with mock.patch.object(wharf, "run", return_value=(0, '{"not":"a-list"}', "")):
            self.assertFalse(wharf.details(rt, ID)["ok"])
        pm = wharf.Runtime("podman", "Podman", "/bin/false")
        with mock.patch.object(wharf, "run", return_value=(0, "[]", "")):
            self.assertFalse(wharf.podman_engine(pm)["ok"])

    def test_demo_ghost_exit_code(self):
        rows = wharf.demo_rows(0, {})
        ghost = next(r for r in rows if r["service"] == "ghost")
        self.assertEqual(ghost["exitCode"], 137)

    def test_uitext_js_neutralizes_markup_bidi_and_leading_dash(self):
        import shutil, subprocess
        node = shutil.which("node")
        if not node:
            self.skipTest("node not installed")
        js_path = Path(__file__).resolve().parent.parent / "UiText.js"
        script = (
            f"const fs = require('fs');\n"
            f"const code = fs.readFileSync({json.dumps(str(js_path))}, 'utf8') + '\\nmodule.exports = {{ sharedText, notificationHeadline }};';\n"
            f"const m = {{ exports: {{}} }};\n"
            f"new Function('module', 'exports', code)(m, m.exports);\n"
            f"const {{ sharedText, notificationHeadline }} = m.exports;\n"
            f"console.log(JSON.stringify({{\n"
            f"  markup: sharedText('<img src=\"https://x\">&amp;\\u202eok'),\n"
            f"  multiline: sharedText('a\\nb<c>', true),\n"
            f"  opt: notificationHeadline('--image=/etc/passwd crashed', 200),\n"
            f"  empty: notificationHeadline('   ', 200),\n"
            f"}}));\n"
        )
        p = subprocess.run([node, "-e", script], capture_output=True, text=True, check=True)
        res = json.loads(p.stdout)
        self.assertNotIn("<", res["markup"])
        self.assertNotIn(">", res["markup"])
        self.assertNotIn("&", res["markup"])
        self.assertNotIn("\u202e", res["markup"])
        self.assertIn("\n", res["multiline"])
        self.assertNotIn("<", res["multiline"])
        self.assertFalse(res["opt"].startswith("-"))
        self.assertIn("Wharf", res["opt"])
        self.assertEqual(res["empty"], "Wharf")

    def test_qml_ui_safety_and_motion_rules(self):
        import re
        root = Path(__file__).resolve().parent.parent
        svc = (root / "Service.qml").read_text(encoding="utf-8")
        # Never pass secrets/clipboard values on wl-copy argv.
        self.assertNotIn('"wl-copy", "--"', svc)
        self.assertIn("UiText.notificationHeadline(", svc)
        # No bare numeric durations in animations; no bounce easing.
        for name in ("BarWidget.qml", "WharfIcon.qml", "Yard.qml", "WharfView.qml"):
            src = (root / name).read_text(encoding="utf-8")
            self.assertIsNone(re.search(r"\bduration\s*:\s*\d+", src), f"bare duration in {name}")
            self.assertNotIn("Easing.OutBack", src, f"bounce easing in {name}")
        # Every Text { element in plugin QML explicitly sets Text.PlainText.
        for name in ("BarWidget.qml", "WharfIcon.qml", "Yard.qml", "WharfView.qml"):
            src = (root / name).read_text(encoding="utf-8")
            for m in re.finditer(r"(?:^|\s)Text\s*\{", src):
                depth, end = 1, m.end()
                while end < len(src) and depth > 0:
                    if src[end] == "{":
                        depth += 1
                    elif src[end] == "}":
                        depth -= 1
                    end += 1
                self.assertIn("textFormat: Text.PlainText", src[m.start():end], f"Text without PlainText in {name}")


if __name__ == "__main__":
    unittest.main()
