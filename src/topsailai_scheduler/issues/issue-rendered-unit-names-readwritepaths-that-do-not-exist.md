---
maintainer: AI
author: DawsonLin
status: open
severity: high
created: 2026-12-13
---

# A rendered unit names ReadWritePaths that do not exist

## Symptom

`deploy/render-unit.sh` derives three `ReadWritePaths` entries from the install
root, and none of them exists on this host. Measured 2026-12-13 on a fresh render
with no environment set:

```text
ReadWritePaths=<resolved runtime home> /root/.topsailai/scheduler /topsailai/scheduler/state /root/.topsailai/scheduler/tasks /topsailai/workspace/.git /topsailai/workspace/.gitignore /topsailai/scheduler/skills/ai-reflection

  EXISTS   <resolved runtime home>
  EXISTS   /root/.topsailai/scheduler
  EXISTS   /topsailai/scheduler/state
  EXISTS   /root/.topsailai/scheduler/tasks
  MISSING  /topsailai/workspace/.git
  MISSING  /topsailai/workspace/.gitignore
  MISSING  /topsailai/scheduler/skills/ai-reflection
```

The live unit's own comment states the consequence: "a path that no longer exists
makes systemd refuse to bind-mount it and the unit fails to start, so they must
not be left behind as a precaution."

## Why it matters

A unit rendered from this script and installed on a host without those three
paths would fail to start. The failure is not a warning: systemd refuses the
unit, so the service does not run at all.

The live unit does not have this defect because its `ReadWritePaths` was edited
by hand during the 2026-12-13 migration. That means the script and the deployed
unit disagree, and the next person who renders and installs gets a unit that
cannot start.

## Scope

This predates the runtime-home change. Measured against the script as it stood
before that change, the same render produced four missing entries rather than
three, because the tasks folder itself was also wrong:

```text
MISSING  /topsailai/scheduler/tasks
MISSING  /topsailai/workspace/.git
MISSING  /topsailai/workspace/.gitignore
MISSING  /topsailai/scheduler/skills/ai-reflection
```

The runtime-home change fixed the tasks entry and left the other three untouched.

## Reproduction

```bash
cd src/topsailai_scheduler
env -u TOPSAILAI_HOME -u TOPSAILAI_RUNTIME_HOME -u SCHEDULER_TASKS_ROOT -u SCHEDULER_HOME \
  sh deploy/render-unit.sh | grep '^ReadWritePaths=' | sed 's/^ReadWritePaths=//' | tr ' ' '\n' |
  while read -r p; do [ -e "$p" ] && echo "EXISTS  $p" || echo "MISSING $p"; done
```

## Expected

A rendered unit must name only paths that exist, or the script must create them,
or the grant must be derived from a root that is known to exist. A unit that
cannot start is not a unit that is merely misconfigured.

## Suggested direction

The three entries come from three separate defaults: the work repository
(`SCHEDULER_WORK_REPO`), the reflection folder (`SCHEDULER_REFLECTION_DIR`), and
the install root. Each is a site value that no derivation can guess, so the
honest fix is to make the renderer refuse when a granted path is absent, rather
than emit a unit that systemd will reject. A refusal at render time names the
variable to set; a unit that fails at start time names nothing.

The deploy suite already renders into `.tmp` and asserts resolved paths, so the
existence check belongs there as an assertion over the rendered output.
