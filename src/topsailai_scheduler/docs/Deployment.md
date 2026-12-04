---
maintainer: AI
workspace: "."
ProjectFolder: "."
ProjectRootFolder: "../.."
ProjectCode: SCHEDULER
programming_language: go
---

# Deployment

The scheduler runs as the systemd unit `topsailai_scheduler`. The unit is kept in
the repository as a template, `deploy/topsailai_scheduler.service.in`, so the
deployed configuration is reviewable rather than existing only on the host.

The template holds `@PLACEHOLDER@` tokens instead of paths. A path that is
correct on one host is wrong on every other host, and a unit that starts with the
wrong tasks folder or the wrong provider path runs the wrong work while reporting
nothing unusual. `deploy/render-unit.sh` substitutes the tokens from the
environment and refuses to emit a unit when any value is missing or is not an
absolute path.

## Install

Render the unit, review it, then install it:

```bash
SCHEDULER_HOME=/srv/scheduler \
SCHEDULER_TASKS_ROOT=/srv/scheduler/tasks \
SCHEDULER_STATE_DIR=/var/lib/scheduler \
SCHEDULER_WORK_REPO=/srv/work \
SCHEDULER_REFLECTION_DIR=/srv/skills/ai-reflection \
TOPSAILAI_CLI_DIR=/srv/bin \
sh deploy/render-unit.sh > /tmp/topsailai_scheduler.service

sudo cp /tmp/topsailai_scheduler.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now topsailai_scheduler
```

Every variable is required. The script exits non-zero and writes nothing to
stdout when one is unset, so a half-rendered unit can never be installed by
accident.

| Variable | Meaning |
|---|---|
| `SCHEDULER_HOME` | Where this project is checked out and built; the unit's working directory and the base of the provider and binary paths. |
| `SCHEDULER_TASKS_ROOT` | The task tree, which lives outside the code tree. |
| `SCHEDULER_STATE_DIR` | The folder holding the control socket, so the daemon may write it under `ProtectSystem=strict`. |
| `SCHEDULER_WORK_REPO` | The repository the daily task commits into; its `.git` and `.gitignore` are granted write access. |
| `SCHEDULER_REFLECTION_DIR` | The skill folder the daily task maintains. |
| `TOPSAILAI_CLI_DIR` | The folder holding the `topsailai` CLI the provider invokes by name. |

## Update

```bash
make restart
```

`make restart` rebuilds the binary and restarts the unit. The restart is not
optional: a running process keeps the inode of the binary it was started from,
so `make build` alone leaves the service executing the previous build. The
process would only pick up the new binary after it happened to exit.

## Operate

```bash
make service                          # unit state
journalctl -u topsailai_scheduler -f  # logs
systemctl stop topsailai_scheduler    # drain runs, then stop
```

## Why the unit sets what it sets

| Setting | Reason |
|---|---|
| `WorkingDirectory` | The scheduler resolves relative defaults against the current directory, most importantly the control socket. Pinning it makes the socket path stable. |
| `SCHEDULER_CONTROL_SOCKET` | Absolute, so the single-instance guard cannot be defeated by starting the daemon from another directory. |
| `SCHEDULER_TASKS_ROOT` | Tasks live outside the code tree; the default relative `tasks` would point at the wrong folder. |
| `SCHEDULER_DEFAULT_PROVIDER_PATH` | Has no default; `run` exits without it. |
| `PATH` | The provider invokes the `topsailai` CLI by name, and the systemd default `PATH` does not contain it. |
| `SCHEDULER_LOG_OUTPUT=stdout` | Lets journald own capture and rotation instead of running a second rotation scheme. |
| `TimeoutStopSec=90` | Exceeds `SCHEDULER_SHUTDOWN_GRACE` (60s) so systemd does not SIGKILL during a legitimate drain. |
| `ReadWritePaths` | `ProtectSystem=strict` makes the filesystem read-only; the daemon must still write the socket, the task lock files, and the run workspace. |

## Single instance

The scheduler has no daemon-wide lock. What it has is a per-task kernel advisory
lock (`flock` on each task's `.lock` file), which prevents the same task running
twice, and a control-socket guard that refuses to start when another scheduler
already answers on the same socket path.

The socket guard is only effective when both instances resolve the same socket
path. The default is `$HOME/.topsailai/scheduler.sock`, an absolute path that
does not depend on the working directory, so two daemons started from different
directories collide on the same socket and the second one is refused. This is a
code-level guarantee, not a unit-file convention: the unit no longer sets
`SCHEDULER_CONTROL_SOCKET` at all.

Starting a second instance manually against the running service is refused:

```text
control socket stopped: control socket
"/root/.topsailai/scheduler.sock" is already in use by a running scheduler
```

## Known limitation

`make clean` deletes `bin/topsailai_scheduler`, which is the unit's `ExecStart`
target. Running it while the service is enabled leaves the unit unable to start
until the next build. Run `make build` afterwards, or avoid `make clean` on a
host where the service is enabled.
