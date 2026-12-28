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
| Command provider | `{SCHEDULER_HOME}/providers/scheduler-provider-command/bin/` | A task with `launcher: command` names it by absolute path, so it is installed beside the default provider rather than left in a checkout. |
| Unit | `/lib/systemd/system/topsailai_scheduler.service` | Where a package-owned unit belongs. A unit in `/etc/systemd/system` takes precedence over this one; see [The /etc unit takes precedence](#the-etc-unit-takes-precedence). |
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
   construction; what this step catches is the work repository, the reflection
   folder, and the `.git` of the repository that owns the reflection folder,
   which the script does not own;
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
| `SCHEDULER_WORK_REPO` | `$TOPSAILAI_HOME/workspace` | The repository the daily task commits into; it is granted write access whole, because the task runs `git add` and `git commit` there and edits its `.gitignore`. |
| `SCHEDULER_REFLECTION_DIR` | discovered under `$TOPSAILAI_RUNTIME_HOME/skills`, falling back to `$SCHEDULER_HOME/skills/ai-reflection` | The skill folder the daily task maintains. The folder is granted in its resolved form, and the `.git` of the repository that owns it is granted as a separate entry so the task can commit the promoted rule list. |
| `TOPSAILAI_CLI_DIR` | resolved, see below | The folder holding the `topsailai` CLI the provider invokes by name. |

An explicit value always wins, so a caller that passes all six variables keeps
working unchanged.

## Install from a Debian package

`make deb` produces a package an operator installs with `dpkg -i`. It is the
deployment path for a host that should not carry a git checkout, and it installs
the same binary, provider and unit that `make install` does.

```bash
make build          # the package carries the compiled binary
make deb            # writes build/output/topsailai-scheduler-<version>.deb
make deb-inspect    # print the control fields and the file list, install nothing
```

The package does **not** carry a pre-rendered unit. A unit holds machine-specific
paths, so a file rendered on the build host names the build host's folders. The
package ships `deploy/render-unit.sh` and its template, and the postinst runs the
same renderer an operator runs by hand. A package install and a manual install
therefore cannot produce different units.

The postinst creates the directories the unit names in `ReadWritePaths`, renders
the unit, installs it to `/lib/systemd/system`, and enables the service without
starting it. Starting is a deployment decision: an operator installing on a
standby host must be able to install without taking over the role.

The renderer resolves the folder holding the `topsailai` CLI from the host and
refuses when it cannot find one, so a host whose CLI is not on dpkg's `PATH` needs
the value passed explicitly:

```bash
TOPSAILAI_CLI_DIR=/path/holding/topsailai dpkg -i topsailai-scheduler-<version>.deb
```

### Bake the CLI folder into the package

A plain `make deb` bakes the folder resolved from the build host, so a package
built on the host that runs it installs with no variable at all. That is the
default. A host that needs a different answer names it at build time:

```bash
make deb TOPSAILAI_CLI_DIR=/path/holding/topsailai
```

The value is written into `deploy/cli-dir.conf` inside the package, and the
postinst reads it and passes it to the renderer. The install then reports which
folder it used:

```text
topsailai-scheduler: using the packaged CLI folder: /path/holding/topsailai
```

Four rules govern the value:

- **A plain build bakes the build host's folder; an empty value is the portable
  package.** `make deb` resolves the folder from the host it runs on, because the
  host that builds the package is usually the host that runs it. `make deb
  TOPSAILAI_CLI_DIR=` bakes an empty value instead, which means "resolve from the
  host"; that is the portable package, and it is what a release ships, because a
  release is installed on hosts the build has never seen. An empty value is not an
  error.
- **A baked value is probed before it is trusted.** The value is the builder's
  assertion about one host, not the operator's assertion about this one, so the
  postinst checks that `<value>/topsailai` is executable. A stale value falls back
  to host resolution and prints a warning naming the rebuild command:

  ```text
  topsailai-scheduler: the packaged CLI folder /old/host/bin holds no topsailai
  topsailai-scheduler: resolving the folder from this host instead
  ```

  Without that probe a package built on a host whose CLI sits in a source
  checkout would install on a host whose CLI is a package, emit a `PATH` entry
  naming a folder that does not exist, and produce a unit that starts and then
  fails every task with `topsailai: not found`. That is the defect the renderer
  refuses, and a baked value must not reopen it.
- **An explicit environment value still wins, and is not probed.** A package
  built for one host can be installed on another by passing `TOPSAILAI_CLI_DIR`
  on the command line, without rebuilding it. That value is the operator speaking
  about the host in front of them, so the renderer checks only its shape.
- **The value is a site value and is never committed.** `build/template/cli-dir.conf`
  is tracked with an empty value; `build/cli-dir.conf` is generated by `make deb`
  and is gitignored, because a folder that is correct on one host is wrong
  everywhere else.

The file is installed beside the renderer rather than under `/etc`, because the
packager has no conffile support: a file under `/etc` would be silently
overwritten on upgrade while `dpkg` reported success. A file in the package's own
folder is replaced on upgrade by design, which is the honest behaviour for a
build-time answer.

The postinst reads the file rather than sourcing it. Sourcing would execute
whatever the file contains as shell; only the one assignment is parsed, and a
malformed line is ignored rather than trusted.

### The /etc unit takes precedence

systemd reads `/etc/systemd/system` before `/lib/systemd/system`, so a unit in
`/etc` wins over the one this package installs. Installing while one is present
would produce a package whose unit is never used while `dpkg` exits 0, which is a
success report for a change that did not happen.

The postinst therefore refuses, before it creates a directory or writes a file,
and names both ways forward:

```bash
# keep the packaged unit
cp /etc/systemd/system/topsailai_scheduler.service /etc/systemd/system/topsailai_scheduler.service.bak
rm /etc/systemd/system/topsailai_scheduler.service
dpkg --configure -a

# keep the existing unit
SCHEDULER_ALLOW_ETC_UNIT=1 dpkg --configure -a
```

The file is never deleted by the package. It may be an operator's hand-tuned
deployment, and a package must not destroy a configuration it did not create. The
opt-in exists because keeping it is a legitimate choice; it is explicit rather
than default so the inert-package outcome is never reached by accident.

`prerm` removes only the unit this package installed and leaves the `/etc` one in
place, for the same reason.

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

The reflection folder is discovered under the runtime home, so a host whose skill
tree lives there needs no explicit value. The work repository is still a site
value the renderer cannot guess, so a real install passes it explicitly:

```bash
SCHEDULER_WORK_REPO=/work make install
```

`/topsailai/workspace` exists but carries no `.git`, so the default install is
refused at step 4 with the missing path named. That refusal is the check working,
not a defect. A host with no skill tree at all falls back to
`$SCHEDULER_HOME/skills/ai-reflection`, which does not exist; that path sits under
the scheduler home, which install.sh skips, and the template's `-` prefix makes
systemd ignore the missing entry, so the install succeeds and the scheduler starts.
An explicit `SCHEDULER_REFLECTION_DIR` that does not exist is refused at step 4.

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
| `KillSignal=SIGTERM` | The signal the scheduler handles to drain runs; a SIGKILL would abandon them. |
| `KillMode=process` | systemd's default `control-group` sends the stop signal to every process in the unit's cgroup, so a restart or a package upgrade's `prerm` `systemctl stop` killed runs the scheduler had launched (an agent session still working) before the scheduler could drain them, and a later start could not adopt them. A run is a separate process that outlives the scheduler (Design D11). With `process` only the main process receives the signal and the scheduler drains its own runs. |
| `ReadWritePaths` | `ProtectSystem=strict` makes the filesystem read-only; the daemon must still write the socket, the task lock files, the run workspace, and the work repository the daily task commits into. The reflection folder and the `.git` of the repository that owns it are granted as two separate entries, each with a `-` prefix so a host without a skill tree still starts. |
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
