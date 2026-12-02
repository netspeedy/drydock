<p align="center">
  <img src="assets/drydock-readme-hero.svg" width="960" alt="drydock - Docker stays lean, even through sleep. Prunes unused images, build cache and volumes every 6h, and sooner when the disk runs low.">
</p>

<p align="center">
  <a href="https://github.com/netspeedy/drydock/actions/workflows/build-and-validate.yml"><img src="https://img.shields.io/github/actions/workflow/status/netspeedy/drydock/build-and-validate.yml?branch=main&style=flat-square&label=validate" alt="Validate"></a>
  <a href="https://github.com/netspeedy/drydock/releases"><img src="https://img.shields.io/github/v/release/netspeedy/drydock?sort=semver&style=flat-square" alt="Release"></a>
  <a href="https://github.com/netspeedy/homebrew-tap"><img src="https://img.shields.io/badge/Homebrew-tap-FBB040?style=flat-square&logo=homebrew&logoColor=black" alt="Homebrew tap"></a>
  <a href="https://www.apple.com/macos/"><img src="https://img.shields.io/badge/macOS-launchd-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-2EA043?style=flat-square" alt="License"></a>
</p>

---

drydock keeps Docker from filling the disk on Macs that build images all day. Every
few hours it prunes whatever Docker no longer uses: stopped containers, unused
networks and volumes, images no container needs, and the build cache. It prunes
sooner when the Mac runs short of space or Docker Desktop's disk image fills up.

It's one bash script plus a launchd job that `brew services` installs. The job
checks once an hour, and launchd runs a missed check as soon as the Mac wakes, so
a laptop that spends most of its life asleep still gets pruned. When nothing is
due, the check exits without touching Docker.

**Quick links:** [Install](#install) · [Try it](#try-it) · [When it prunes](#when-it-prunes) · [What it removes](#what-it-removes) · [Configuration](#configuration) · [Releases](https://github.com/netspeedy/drydock/releases)

## Install

```bash
brew install netspeedy/tap/drydock
brew services start drydock
```

> On recent Homebrew, new third-party taps require explicit trust. If installation is refused, run `brew trust netspeedy/tap` once, then install again.

`brew services start` loads the job for your user, and it runs straight away, so
the first prune happens then if Docker is running. After `brew upgrade drydock`,
run `brew services restart drydock` so launchd picks up any change to the job
itself; the restart only runs a check, which prunes if one is due.

## Try it

`drydock status` shows whether the job is loaded, when it last pruned, when it
will next, and the end of the log:

```bash
drydock status
```

```text
version:     0.1.0
service:     loaded as sh.brew.drydock, 7 runs, last exit 0
last prune:  2026-12-02 20:37
next prune:  about 2026-12-03 02:37 (every 6h; sooner under 20 GB free or past 80% Docker.raw)
free space:  708 GB
Docker.raw:  10% full
config:      ~/.config/drydock/config
log:         /opt/homebrew/var/log/drydock.log (334 bytes, log_level normal)
last entry:  2026-12-02T20:37:15+0000 INFO  launchd prune  reason=interval duration=0s system=6.42GB system_removed="2 containers, 1 network, 3 cache objects" volumes=412MB volumes_removed="1 volume" builders=none free_gb=708->708 docker_raw=10%->10% next_prune=2026-12-03T02:37:15+0000
```

`drydock --force` prunes there and then, whatever the schedule.

## When it prunes

launchd starts `drydock` on the hour, at login, and on wake if the Mac slept
through the hour. Each time, it prunes if any of these is true:

- six hours have passed since the last prune, or it has never pruned;
- the Mac's data volume has less than 20 GB free;
- Docker Desktop's disk image, `Docker.raw`, is more than 80% full.

The two disk checks prune at most once every two hours, so a Mac that's full of
something other than Docker isn't pruned every hour. If a prune doesn't clear the
condition, the log says so. The disk image check only applies to Docker Desktop;
on Colima, OrbStack or anything else it's ignored, even if an old Docker.raw is
still on disk.

The schedule counts from the last prune, not from the clock, which is what makes
sleep harmless. A Mac that was asleep or switched off for a day prunes at the first
check after it's back. If Docker isn't running when a prune is due, drydock leaves
it due and tries again next hour. A prune that fails part way still counts as the
last prune, and the log has the error, so a persistent fault doesn't turn into an
hourly prune.

## What it removes

A prune runs these, in order:

```bash
docker system prune --all --force
docker volume prune --all --force
docker buildx prune --all --force --builder <name>
```

That removes every stopped container, every network and volume no container is
using (named volumes too), every image no container is using, and all build cache.
Anything still attached to a container, running or not, stays until the container
goes, but stopped containers are the first thing removed. Treat a stopped container
or an unused volume on these machines as disposable; keep anything you need in a
running container or outside Docker.

The `buildx` line runs for each extra builder that uses the `docker-container`
driver, runs on this Mac, and is already running. Remote, Kubernetes and cloud
builders are left alone because their caches can be shared, and a stopped builder
isn't started just to prune it. The default builder's cache goes with `system
prune`. Picking out builders needs `jq`, which macOS includes from Sequoia on; a
Homebrew `jq` works too.

## Configuration

Settings go in `~/.config/drydock/config`, one `key=value` per line, and lines
starting with `#` are comments. The first run creates the file with every setting
commented out at its default, so uncomment a line to change it. drydock never
rewrites the file once it exists.

```text
interval_hours=6
min_free_gb=20
max_docker_disk_percent=80
docker_disk=~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw
log_level=normal
```

The values above are the defaults. Set `min_free_gb` or `max_docker_disk_percent`
to 0 to turn that check off. `log_level` is `quiet` (prunes and warnings only),
`normal` (also a line for every hourly check) or `debug` (also each step of a
prune: the Docker endpoint, every command and each builder it skips). `docker_disk` only needs changing if you've moved
Docker Desktop's disk image. A value that doesn't parse is reported in the log and
the default is used, so a typo never stops pruning.

drydock finds the Docker socket itself, because launchd doesn't pass on your
shell's `DOCKER_HOST`. It uses the Docker CLI's current context, and falls back to
Docker Desktop's `~/.docker/run/docker.sock` when there's no context and no
`/var/run/docker.sock`. It only prunes an engine on this Mac: if the current
context points somewhere else, such as an `ssh://` host, it logs that and prunes
nothing.

## Logs and state

Everything goes to `$(brew --prefix)/var/log/drydock.log`, one line per event:
an ISO 8601 timestamp, the level (`DEBUG`, `INFO`, `WARN` or `ERROR`), what started
the run (`launchd` for the scheduled job, `manual` when you run `drydock`
yourself), the event, then `key=value` fields, quoted when a value has spaces:

```text
2026-12-03T00:00:01+0000 INFO  launchd prune  reason=interval duration=4s system=1.2GB system_removed="3 containers, 1 network, 40 cache objects" volumes=0B builders=none free_gb=702->704 docker_raw=31%->12% next_prune=2026-12-03T06:00:01+0000
2026-12-03T01:00:00+0000 INFO  launchd check  result=nothing-due next_prune=2026-12-03T06:00:01+0000 free_gb=704 docker_raw=12%
2026-12-03T02:00:00+0000 INFO  launchd skip   reason=low-disk msg="Docker isn't running; will retry next hour"
2026-12-03T09:14:52+0000 ERROR manual  prune  step="system prune" msg="exit status 1"
    Error response from daemon: a prune operation is already running
```

At the default `log_level`, every hourly check writes a line, so a log that stops
growing means the job isn't running. A failed command's last lines of output are
indented under its `ERROR` line. Running `drydock` yourself prints the lines and
adds them to the log too, so the log holds every prune. Once the log passes 1 MiB
it's moved to `drydock.log.1`, replacing the previous one, so the two never take
more than about 2 MiB. A failed prune exits non-zero, so `brew services list`
shows an error until the next hourly check.

The time of the last prune is kept in `~/Library/Application Support/drydock/`.
Delete that folder to make the next check prune.

## Stop or remove

```bash
brew services stop drydock
brew uninstall drydock
```

## Development

```bash
make lint
make test
make formula-check
```

`make lint` runs shellcheck and yamllint. `make test` runs `tests/run.sh`, which
drives the script against stub `docker` and `df` commands in a throwaway home
directory; it needs macOS. `make formula-check` builds a release tarball from your
checkout, installs it from a temporary local tap with the same formula the release
workflow publishes, and checks the launchd job `brew services` would load. It
uninstalls everything afterwards. The script must keep working on the bash 3.2 that
macOS ships.

Releases are automatic. Merging a release-bearing commit (`feat:`, `fix:` and the
like) tags a release candidate; a person promotes it with the Promote Release
Candidate workflow, and the stable tag publishes the formula to
[netspeedy/homebrew-tap](https://github.com/netspeedy/homebrew-tap).

The banner at the top of this page and the social card are generated. Edit the
copy, layout or timing in `scripts/readme/build_readme_hero.py` and run `make
readme-hero`. That rebuilds `assets/drydock-readme-hero.svg` and
`assets/drydock-social-card.png`, which is the image for GitHub's social preview
and is uploaded by hand in the repository settings. It runs the script with `uv`,
which installs the pinned fontTools it subsets the fonts with, and renders the card
with headless Chrome or Chromium. The fonts come from assets.netspeedy.io, so the
first run needs network access. If you change the headline's words, measure them
again with `uv run scripts/readme/measure_headline.py`.

## License

Copyright © 2026 [Simon Oakes](https://github.com/soakes). Released under the
[MIT License](LICENSE).
