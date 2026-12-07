# ![Wharf for Omarchy](assets/readme-banner.svg)

**Every container, one glance away.** Wharf puts Docker, Podman and containerd
(nerdctl) in the [Omarchy](https://omarchy.org) bar: what runs, what is in
trouble, what it costs, and the handful of things you do to containers all day,
without opening a terminal first.

[Install](#install) · [Features](#features) · [Right click and keys](#right-click-and-keys) · [Settings](#settings) · [What it changes](#what-it-changes)

<img src="preview.png" width="460" alt="The Wharf panel: a yard of container blocks, CPU and memory graphs, compose projects with their containers, the shelf and recent events">

*The panel with made-up containers (`WHARF_DEMO=1`).*

- **Costs nothing while idle.** It sleeps on each runtime's event stream and
  measures CPU and memory only while the panel is open.
- **Runs as your user.** Everything goes through the `docker`, `podman` or
  `nerdctl` you already use. Root is only asked for the Docker engine switches
  in Settings, in a terminal where you see what happens.
- **Never forces.** A running container, an image in use or a volume in use is
  refused by the runtime, and anything destructive asks once more.

Built for the Omarchy 4 shell. The interface is in English.

## Features

| Area | What you get |
|---|---|
| **Bar** | Six stacked containers: one lights up per running container, the ones in trouble take the alert colour, and the number running sits next to it. A small CPU graph can join them. Left click opens the panel, right click opens lazydocker. |
| **The yard** | Every container as a block, standing with its project in the project's own colour. A running block fills as far as it works the CPU, a stopped one is an outline, one in trouble pulses. Point at a block to see what it is, click to open it. |
| **Load** | CPU and memory of everything that runs, with the last two minutes as a graph, and a bar that shows which project holds the memory. |
| **Projects** | Each compose project with a pip per container, folded shut when nothing in it runs. Filter by name, image or `:port`; show everything, only what runs, or the busiest first. |
| **One project** | Its load, ports and services, and the compose actions: Up, Stop, Restart, Down, Pull, Rebuild, Logs of all services, and its folder. Pull, Rebuild and Logs open a terminal, so you see what they do. |
| **One container** | Four tabs. *Overview:* CPU and memory graphs, memory against its limit, network and disk totals, ports to click, the health check with its last output, image, command, address, mounts and the last log lines. *Logs:* followed while you look, errors and warnings coloured, JSON flattened to `event key=value`, with a filter. *Environment:* variables, with secrets masked until you ask. *Processes:* what runs inside. |
| **In progress** | A build, a pull or a `compose up` that is still busy, also when you started it in a terminal: what it is doing, how long, and for Docker builds the step it is on. Looked for only while the panel is open. |
| **The shelf** | Compose projects you took down are remembered and come back with Up. |
| **Ports** | Every published port on this machine, which container has it, whether it is open to the network, and a warning when two running containers claim the same one. |
| **Disk** | Space per runtime with a Clean button for stopped containers, unused images and build cache; the largest images with Remove for unused ones; volumes with their size and project. |
| **Recent and notifications** | What started, stopped, crashed and recovered. A notification when a container crashes, fails its health check, recovers or is killed for using too much memory; a restart loop is reported once per ten minutes. |
| **Stop everything** | For the end of the day. Asks once more. |

<p>
  <img src="assets/container.png" width="270" alt="One container: actions, CPU and memory graphs, health check, facts and mounts">
  <img src="assets/logs.png" width="270" alt="The Logs tab with coloured errors and flattened JSON lines">
  <img src="assets/project.png" width="270" alt="One compose project with its services and compose actions">
</p>

## Right click and keys

Right click a container, in the list, on a project page or in the yard, for
its actions: open, open its port, follow logs, a shell, restart, stop or start,
pause, kill, copy name, ID or image, and remove once it is stopped.

Right click a project for up, restart, stop, down, logs, pull, rebuild, its
folder, and removing its stopped containers (volumes stay).

Kill, Down and Remove ask once more inside the menu.

<img src="assets/menu.png" width="400" alt="The right-click menu of a container">

| Key | Does |
|---|---|
| `↑` `↓` | Move |
| `←` `→` | Fold or unfold a project |
| `Enter` | Open |
| `M` | The menu of the selected row |
| `/` | Filter |
| `Esc` | Back |

## Settings

Behind the gear: a tile per engine found on this machine, and a tab for each.

<img src="assets/settings.png" width="400" alt="Settings: engine tiles, tabs, and Docker's switches and details">

| Tab | What you can set |
|---|---|
| **General** | The count and the load graph in the bar, and notifications. |
| **Docker** | Start with the computer or on first use · keep containers running while the engine restarts (live restore) · limit each container's log to 5 × 10 MB · restart the engine · edit `daemon.json` · switch context when you have more than one. |
| **Podman** (rootless) | The Docker-compatible socket and the daily auto-update timer. |

Each engine tab also lists what the engine is set to: storage, logging, cgroups,
Compose and Buildx, DNS, and the registries you are signed in to. Click a value
to copy it.

Docker's switches change the system, so they open a terminal where `sudo` asks
for your password and you can read what happens:

- `daemon.json` is only replaced after `dockerd --validate` accepts the new one.
- The old one is kept next to it as `daemon.json.wharf-bak`.
- Nothing restarts without asking first, and you are told how many running
  containers would stop.

Podman's switches are your own user units, so they need no password.

## Requirements

- Omarchy 4 with the Omarchy shell
- Python 3 (standard library only)
- At least one of `docker`, `podman`, `nerdctl`, usable by your user without
  sudo. For Docker on Omarchy that means sudoless Docker is set up.
- Optional: `lazydocker` for the bar's right click

## Install

Not published yet. From a local checkout:

```bash
git clone git@github.com:jvdp11/omarchy-wharf.git
ln -s "$PWD/omarchy-wharf" ~/.config/omarchy/plugins/jvdp.wharf
omarchy bar put jvdp.wharf --section right
```

## What it costs

Nothing while idle: `bin/wharf --watch` sleeps on each runtime's event stream
and lists containers only after an event, with a fallback listing every 30
seconds. CPU and memory are sampled only while a panel is open, unless you
turn on the load graph in the bar.

## What it changes

Only what you click. Compose files are taken from the containers' own labels,
never from the panel.

| Where | What |
|---|---|
| `~/.config/omarchy/omarchy-wharf.json` | Settings |
| `~/.local/state/omarchy-wharf/projects.json` | Where the compose projects it has seen live, for the shelf |
| `/etc/docker/daemon.json`, the `docker` and `podman` systemd units | Only from the switches in Settings |

## Try it without containers

```bash
bin/wharf --demo                     # one made-up snapshot
WHARF_DEMO=1 omarchy restart shell   # the panel with made-up containers
tools/look show=0 detailTab=logs     # a picture of one page, without touching the bar
```

## Develop

```bash
python3 -m unittest discover -s tests
omarchy plugin validate .
```

`tools/look` draws any page of the panel offscreen with made-up containers; the
screenshots in this README come from it.

## Remove

```bash
omarchy plugin remove jvdp.wharf
rm ~/.config/omarchy/omarchy-wharf.json
rm -r ~/.local/state/omarchy-wharf
```

## License

MIT
