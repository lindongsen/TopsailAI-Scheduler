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
environment and refuses to emit a unit when a value is not an absolute path.

## Install layout

The scheduler follows the product's install layout: one executable directory and
one folder per component, both under the product's install root.

| What | Where | Why there |
|---|---|---|
| Binary | `{TOPSAILAI_HOME}/bin/topsailai_scheduler` | The product keeps every executable in one directory, and it sits outside every git checkout, so `make clean` cannot delete the unit's `ExecStart` target. |
| Provider | `{SCHEDULER_HOME}/providers/scheduler-provider-topsailai/bin/` | The unit names it by absolute path and `run` exits without it. It belongs to the scheduler, so it lives in the scheduler's folder. |
| Unit | `/etc/systemd/system/topsailai_scheduler.service` | systemd's own directory. |
| Tasks | `{TOPSAILAI_RUNTIME_HOME}/scheduler/tasks` | Operator content, outside the code tree, under the runtime home rather than the install root. |
| State | `{SCHEDULER_HOME}/state` | Holds the control socket, so it must be writable under `ProtectSystem=strict`. |
| Skills | none | The scheduler ships no skill. Nothing is installed under the skills directory. |

`TOPSAILAI_HOME` defaults to `/topsailai`, so the defaults are
`/topsailai/bin/topsailai_scheduler` and `/topsailai/scheduler`.

### Why the unit does not export `TOPSAILAI_HOME`

`TOPSAILAI_HOME` is the product's install root, and it is also the **runtime**
home the product resolves for session artifacts, with the order: an explicit
`TOPSAILAI_HOME`, then `$HOME/.topsailai`, then `/topsailai`. On a host where it
is unset and `HOME` is `/root`, it resolves to `/root/.topsailai`.

The scheduler provider looks for per-session artifacts under
`{TOPSAILAI_HOME}/workspace/task`, and it uses them to resolve the agent pid and
to report whether a run is still alive. Measured 2026-12-13 on this host: that
folder held 3887 files while `/topsailai/workspace/task` held 0. Exporting
`TOPSAILAI_HOME=/topsailai` into the unit would therefore move the provider's
artifact lookup to an empty folder and break run supervision, while changing
nothing about where the scheduler's own files live.

So the name is used at install time and the unit leaves the runtime resolution
alone. Do not add `Environment=TOPSAILAI_HOME` to the unit to "make it
consistent": that is the change that breaks run supervision.

## Install

```bash
make build          # produce bin/topsailai_scheduler
make install        # copy it, copy the provider, render and install the unit
```

`make install` runs `deploy/install.sh`, which:

1. refuses to run when the build output or the provider is missing;
2. renders the unit into a temporary file, so a bad value fails before any
   directory is created;
3. creates the directories the script itself owns: the executable directory, the
   scheduler folder, and the state and tasks folders under it;
4. checks that every remaining `ReadWritePaths` target exists, because systemd
   refuses to bind-mount a missing path and the failure otherwise appears only at
   start. The paths created in step 3 are skipped, since they exist by
   construction; what this step catches is the work repository's `.git` and
   `.gitignore` and the reflection folder, which the script does not own;
5. copies the binary and the provider;
6. installs the unit, runs `daemon-reload`, enables and restarts it.

Options:

```bash
sh deploy/install.sh --dry-run          # print every action, change nothing
sh deploy/install.sh --prefix /opt/x    # install under a different root
sh deploy/install.sh --no-start         # install and enable, do not start
```

Every unit value can be overridden through the environment, so a host whose work
repository or reflection folder lives elsewhere needs no source edit:

| Variable | Default | Meaning |
|---|---|---|
| `TOPSAILAI_HOME` | `/topsailai` | Install root. The executable directory and the scheduler folder derive from it. |
| `TOPSAILAI_RUNTIME_HOME` | resolved, see below | Runtime home. The tasks folder derives from it. |
| `TOPSAILAI_BIN_DIR` | `$TOPSAILAI_HOME/bin` | Executable directory; also the unit's `PATH` entry. |
| `SCHEDULER_HOME` | `$TOPSAILAI_HOME/scheduler` | The scheduler's own folder. |
| `SCHEDULER_TASKS_ROOT` | `$TOPSAILAI_RUNTIME_HOME/scheduler/tasks`, or `$SCHEDULER_HOME/tasks` when `SCHEDULER_HOME` is set | The task tree. |
| `SCHEDULER_STATE_DIR` | `$SCHEDULER_HOME/state` | Holds the control socket. |
| `SCHEDULER_WORK_REPO` | `$TOPSAILAI_HOME/workspace` | The repository the daily task commits into; its `.git` and `.gitignore` are granted write access. |
| `SCHEDULER_REFLECTION_DIR` | `$SCHEDULER_HOME/skills/ai-reflection` | The skill folder the daily task maintains. |
| `TOPSAILAI_CLI_DIR` | resolved, see below | The folder holding the `topsailai` CLI the provider invokes by name. |

An explicit value always wins, so a caller that passes all six variables keeps
working unchanged.

### The tasks folder follows the runtime home, not the install root

The install root and the runtime home are two different facts. The install root
is where the executable is installed; the runtime home is where the product keeps
operator content, and it is the value the product itself resolves at run time: an
explicit `TOPSAILAI_HOME`, then `$HOME/.topsailai`, then `/topsailai`.

The deploy scripts resolve the runtime home in that order, with
`TOPSAILAI_RUNTIME_HOME` as an additional first tier so an operator can name the
runtime home without also moving the install root.

The tasks folder derives from the runtime home. Deriving it from the install root
named `/topsailai/scheduler/tasks`, which does not exist, while the daemon and the
deployed unit both used `/root/.topsailai/scheduler/tasks`. Measured 2026-12-13.

The install root keeps its own default on purpose. `/root/.topsailai/bin` holds no
scheduler binary, so a unit whose `ExecStart` followed the runtime home would fail
to start. Only the operator-content defaults follow the runtime home; `ExecStart`
and the provider path stay under the install root.

An explicit `SCHEDULER_HOME` still decides the tasks folder, so a caller that
names the scheduler folder keeps that layout instead of silently getting a folder
under a different root.

### The CLI folder is resolved from the host, not assumed

The provider runs `topsailai workspace agent ...` by name, so the unit's `PATH`
must contain a folder that really holds that executable. The default used to be
`$TOPSAILAI_BIN_DIR`, on the reasoning that the product keeps every executable in
one directory. That reasoning only holds on a host where the CLI is installed into
the install root. Measured 2026-12-14: `/topsailai/bin` held `topsailai-data` and
`topsailai_scheduler` and no `topsailai` at all, so a unit rendered from the
default started and then failed every task with `topsailai: not found`. The
deployed unit on this host only worked because it had been edited by hand to name
a different folder, which means the next install from the documented defaults
would have broken it.

The default is now resolved in this order:

1. `$TOPSAILAI_BIN_DIR/topsailai`, when it is executable. This is the documented
   install layout, so it wins when the CLI really is installed there.
2. the directory of the `topsailai` found on `PATH`, which is where a host that
   runs the CLI from a source checkout keeps it.
3. otherwise a hard error naming `TOPSAILAI_CLI_DIR`, because a `PATH` entry that
   does not contain the CLI installs a unit that fails at run time, and a failure
   at install time is the only one an operator can act on.

An explicit `TOPSAILAI_CLI_DIR` is not probed: it is the operator's assertion
about the host, and only its shape is checked, like every other value. The default
is the script's own guess, so the script must prove it.

On this host the two defaults that do not exist are the work repository and the
reflection folder, so a real install passes them explicitly:

```bash
SCHEDULER_WORK_REPO=/work \
SCHEDULER_REFLECTION_DIR=/work/skills/software-development/ai-self-improvement-for-coding/ai-reflection \
    make install
```

`/topsailai/workspace` exists but carries no `.git`, and
`/topsailai/scheduler/skills/ai-reflection` does not exist at all, so the default
install is refused at step 4 with the missing path named. That refusal is the
check working, not a defect.

## Uninstall

```bash
make uninstall                       # stop, disable, remove the unit and the binary
sh deploy/uninstall.sh --dry-run     # print every action, change nothing
sh deploy/uninstall.sh --purge       # also remove the scheduler folder
```

The scheduler folder is kept by default because it holds the task tree and the
state. `--purge` removes it and prints what it will delete first.

## Update

```bash
make restart
```

`make restart` builds, reinstalls and restarts. Both steps are required: a running
process keeps the inode of the binary it was started from, so a build alone leaves
the service executing the previous build, and the unit's `ExecStart` is the
installed copy rather than the build output, so a restart without the copy would
start the previous installed binary.

## Operate

```bash
make service                          # unit state
journalctl -u topsailai_scheduler -f  # logs
systemctl stop topsailai_scheduler    # drain runs, then stop
```

## Why the unit sets what it sets

| Setting | Reason |
|---|---|
| `WorkingDirectory` | The scheduler resolves relative defaults against the current directory. Pinning it makes those paths stable. |
| `SCHEDULER_CONTROL_SOCKET` | Not set. Its default is absolute, so the single-instance guard cannot be defeated by starting the daemon from another directory. |
| `SCHEDULER_TASKS_ROOT` | Tasks live outside the code tree; the default relative `tasks` would point at the wrong folder. |
| `SCHEDULER_DEFAULT_PROVIDER_PATH` | Has no default; `run` exits without it. |
| `PATH` | The provider invokes the `topsailai` CLI by name, and the systemd default `PATH` does not contain it. The first entry is resolved from the host and refused when no CLI is found, so the unit never names a folder without the executable. |
| `SCHEDULER_LOG_OUTPUT=stdout` | Lets journald own capture and rotation instead of running a second rotation scheme. |
| `TimeoutStopSec=90` | Exceeds `SCHEDULER_SHUTDOWN_GRACE` (60s) so systemd does not SIGKILL during a legitimate drain. |
| `ReadWritePaths` | `ProtectSystem=strict` makes the filesystem read-only; the daemon must still write the socket, the task lock files, and the run workspace. |
| `[Install] WantedBy` | Without it the unit can be started but never enabled. |

## Single instance

The scheduler has no daemon-wide lock. What it has is a per-task kernel advisory
lock (`flock` on each task's `.lock` file), which prevents the same task running
twice, and a control-socket guard that refuses to start when another scheduler
already answers on the same socket path.

The socket guard is only effective when both instances resolve the same socket
path. The default is `$HOME/.topsailai/scheduler.sock`, an absolute path that does
not depend on the working directory, so two daemons started from different
directories collide on the same socket and the second one is refused. This is a
code-level guarantee, not a unit-file convention: the unit does not set
`SCHEDULER_CONTROL_SOCKET` at all.

Starting a second instance manually against the running service is refused:

```text
control socket stopped: control socket
"/root/.topsailai/scheduler.sock" is already in use by a running scheduler
```

## Rehearsing an install

`make install-dry-run` prints every action without changing anything. It proves
the render succeeds, the `ReadWritePaths` targets exist and the commands are what
you expect. It proves nothing about whether the service starts, whether the
provider answers, or whether a scheduled task runs.

`make -n install` at the **repository root** is not a rehearsal: the root
`Makefile` forwards through `$(MAKE)`, and make executes a recipe line containing
`$(MAKE)` even under `-n`, so it would really install. Rehearse from the project
folder, where the recipe has no `$(MAKE)`, or use `make install-dry-run`.

## Known limitation

`make clean` deletes `bin/topsailai_scheduler`, which is the build output rather
than the unit's `ExecStart` target. The installed copy in the executable directory
is untouched, so a clean no longer leaves the unit unable to start. The next
`make install` copies the freshly built binary over the installed one.
