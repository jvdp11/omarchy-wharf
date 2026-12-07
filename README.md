# Wharf

Containers in the Omarchy bar. Works with Docker, Podman and containerd
(nerdctl), side by side if you have more than one.

## What it shows

**In the bar:** six stacked containers. One lights up per running container,
the ones in trouble take the alert colour, and the number running sits next to
it. A small CPU graph can join them (Settings). Left click opens the panel,
right click opens lazydocker.

**In the panel:**

- **The yard:** every container as a block, standing with its project in the
  project's own colour. A running block fills as far as it works the CPU, a
  stopped one is an outline, one in trouble pulses. Point at a block to see
  what it is, click to open it.
- **Load:** CPU and memory of everything that runs, with the last two minutes
  as a graph, and a bar that shows which project holds the memory.
- **Filter and views:** type a name, an image or `:port`; show everything, only
  what runs, or the busiest first.
- **Projects:** each compose project with a pip per container, folded shut when
  nothing in it runs. Hover for restart, stop and up.
- **The shelf:** projects you took down are remembered and come back with Up.
- **Recent:** what started, stopped, crashed and recovered.
- **Stop everything**, for the end of the day (asks once more).

**One project:** its load, its ports, its services, and the compose actions:
Up, Stop, Restart, Down, Pull, Rebuild, Logs of all services, and its folder.
Pull, Rebuild and Logs open a terminal, so you see what they do.

**One container**, in four tabs:

- *Overview:* CPU and memory graphs, memory against its limit, network and disk
  totals, ports to click, the health check with its last output, image,
  command, address, mounts (a bind mount opens its folder), the last log lines.
  Click a fact to copy it.
- *Logs:* the tail, followed while you look. Errors and warnings are coloured,
  JSON lines are flattened to `event key=value`, and you can filter, hold
  still, switch between 100 and 500 lines, copy, or follow in a terminal.
- *Environment:* the variables; the ones that look like secrets are masked
  until you ask. Click one to copy its value.
- *Processes:* what runs inside.

Plus Start, Stop, Restart, Pause, a shell in a terminal, and Remove.

**Ports:** every published port on this machine, which container has it,
whether it is open to the network, and a warning when two running containers
claim the same one.

**Disk:** space per runtime with a Clean button for stopped containers, unused
images and build cache (each asks once more); the largest images with Remove
for unused ones; and the volumes with their size and project. A volume nothing
uses can be removed one at a time, after a warning that its data goes with it.

**Notifications** when a container crashes, fails its health check, recovers
or is stopped by the kernel for using too much memory. A restart loop is
reported once per ten minutes.

**Settings:** Wharf's own switches, and a card per engine found on this
machine with what it is set to (storage, logging, cgroups, compose, DNS,
registries you are signed in to) and the few things worth changing:

- *Docker:* start with the computer or on first use, keep containers running
  while the engine restarts (live restore), limit each container's log to
  5 × 10 MB, restart the engine, edit `daemon.json`, and switch context when
  you have more than one. These need root, so they open a terminal where sudo
  asks for your password and you can read what happens. `daemon.json` is only
  replaced after `dockerd --validate` accepts it, the old one is kept as
  `daemon.json.wharf-bak`, and nothing restarts without asking.
- *Podman (rootless):* the Docker-compatible socket and the daily auto-update
  timer. These are your own user units, so no password.

**Right click** a container (in the list, on a project page or in the yard) for
its actions: open, open its port, follow logs, a shell, restart, stop or start,
pause, kill, copy name, ID or image, and remove once it is stopped. Right click
a project for up, restart, stop, down, logs, pull, rebuild, its folder, and
removing its stopped containers (volumes stay). Kill, Down and Remove ask once
more in the menu.

**Keys:** arrows move, left and right fold a project, Enter opens, `M` opens the
menu of the selected row, `/` filters, Esc goes back.

## Requirements

- Omarchy 4 with the Omarchy shell
- Python 3 (standard library only)
- At least one of `docker`, `podman`, `nerdctl`, usable by your user without
  sudo. For Docker on Omarchy that means sudoless Docker is set up.
- Optional: `lazydocker` for the right click

## Install

Not published yet. From a local checkout:

```bash
ln -s "$PWD" ~/.config/omarchy/plugins/jvdp.wharf
omarchy bar put jvdp.wharf --section right
```

## What it costs

Nothing while idle: `bin/wharf --watch` sleeps on each runtime's event stream
and lists containers only after an event, with a fallback listing every 30
seconds. CPU and memory are sampled only while a panel is open, unless you
turn on the load graph in the bar.

## What it changes

Only what you click. Nothing is ever forced: a running container, an image in
use or a volume in use is refused by the runtime. Compose files are taken from
the containers' own labels, never from the panel.

- `~/.config/omarchy/omarchy-wharf.json`: settings
- `~/.local/state/omarchy-wharf/projects.json`: where the compose projects it
  has seen live, for the shelf
- `/etc/docker/daemon.json` and the `docker` / `podman` systemd units: only
  from the switches in Settings

## Try it without containers

```bash
bin/wharf --demo                     # one made-up snapshot
WHARF_DEMO=1 omarchy restart shell   # the panel with made-up containers
tools/look show=0 detailTab=logs     # a picture of one page, without touching the bar
```

## Tests

```bash
python3 -m unittest discover -s tests
```

## Remove

```bash
omarchy plugin remove jvdp.wharf
rm ~/.config/omarchy/omarchy-wharf.json
rm -r ~/.local/state/omarchy-wharf
```

## License

MIT
