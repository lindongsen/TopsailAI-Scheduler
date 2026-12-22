---
maintainer: AI
workspace: .
ProjectFolder: .
ProjectRootFolder: .
ProjectCode: SCHEDULER
programming_language: go
---

# Lessons

Root causes and reusable pitfalls discovered while working in this project. A
human-required rule belongs in `MEMORY.md`, not here.

## A failure inside a command substitution does not stop the caller

Measured 2026-12-13. `scripts/version.sh` computed the base version inline:
`printf '%s-0.dev%s.%s' "$(base)" ...`. `base` calls `fail` when `VERSION` is
unreadable, but a command substitution runs in a subshell, so that `fail` exited
only the subshell. The `printf` still ran and printed `-0.dev<time>.<commit>`
with an empty base. `make build` then exited **0** and `verify-version.sh`
reported a match for `-0.dev20261212230634.9543677`.

The defect was latent until the project folder's `VERSION` became a symlink,
because only then could the file be unreadable while the path still existed.

Rule: when a value comes from a function that can fail, assign it to a variable
on its own line before using it. Never inline a fallible call inside `printf`,
inside another substitution, or inside a pipeline stage. Then prove it by making
the input unreadable and asserting a non-zero exit, not by reading the code.

## `git show HEAD:./path` prints a symlink's target text, not its content

Measured 2026-12-13 in a throwaway repository at the same depth:

```text
git -C src/mod show HEAD:./VERSION  ->  ../../VERSION
git -C src/mod show HEAD:VERSION    ->  0.1.0
```

`release-check.sh` compared that output against `0.1.0`, so once `VERSION` became
a symlink the release gate would have refused every release with a misleading
message about the committed version. The fix is to read the path from the
repository root, `HEAD:VERSION`, which follows the link.

Rule: a `git show` path is resolved against the working directory, and a symlink
blob is returned as its target text. Read a version file from the repository
root, and assert the read against a known value rather than trusting the exit
status.

## `$(MAKE) -C` under `-n` forwards the dry run, a shelled-out `make` does not

A recipe line containing `$(MAKE)` is executed even under `make -n`. That is
safe only because make passes `-n` to the sub-make through `MAKEFLAGS`, so the
sub-make prints its recipes without running them. Shelling out to `make` instead
would start a make that never saw `-n` and would really build.

Rule: forward goals with `$(MAKE) -C`, never with a bare `make` in a recipe.
Prove a dry run is inert by comparing a build artifact's mtime before and after,
not by reading the printed recipe.

## A catch-all pattern rule claims make's own attempt to remake the makefile

Measured 2026-12-13. A forwarder with `%: force` failed with "No such file or
directory" for a goal named `Makefile` before any real goal ran, because make
tries to remake the makefile it just read and the catch-all matched that attempt.
An explicit `Makefile: ;` rule tells make the file is up to date.

Rule: a catch-all forwarder needs an explicit empty rule for `Makefile`, and its
`force` prerequisite must exist so a stray file named like a goal cannot make the
rule silently a no-op.

## Deriving a path from `$(dir ...)` loses the separator

Measured 2026-12-13. `$(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))src/x`
produced `/repo` + `src/x` with the separator gone, so every goal failed with
"No such file or directory". `$(abspath $(lastword $(MAKEFILE_LIST))/../src/x)`
is correct and also normalises the path.

Rule: build a sibling path by appending `/../` to the file's own path, not by
stripping the trailing slash from `$(dir ...)`.

## The scheduler binary has no version flag

Measured 2026-12-13: `--version`, `version` and `-v` all exit 2 with
`unknown command`. `docs/Version.md` states the revision is never injected into
the binary, so the only version surface is the stamp file
`bin/topsailai_scheduler.version`. Adding a flag needs `-ldflags` injection and a
contract change; do not assume one exists.

## A unit that launches long-lived processes must set KillMode=process

Measured 2026-12-22: reinstalling the deb ran the prerm's `systemctl stop
topsailai_scheduler`. The unit named no `KillMode`, so systemd's default
`control-group` sent SIGTERM to every process in the service cgroup and killed
the agent session `wa-f3a47c2afb5a` (pid 421887) while it was still working; its
meta stayed at running with no end timestamp. A run is a separate process that
outlives the scheduler (Design D11), so a restart or an upgrade must not destroy
it as collateral damage.

Rule: any unit whose children are meant to outlive it sets `KillMode=process`,
and the deploy suite asserts the rendered unit (not the template) so the
setting cannot be dropped silently. `KillSignal=SIGTERM` plus `TimeoutStopSec`
above the shutdown grace stay as they are; `process` changes only who receives
the signal.
