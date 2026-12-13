# Makefile for the TopsailAI-Scheduler repository.
#
# This file is a forwarder, not a second build system. The repository is the
# release unit — one repository, one product, one version, one tag — so the
# entry point belongs at the repository root. The build logic itself stays in
# src/topsailai_scheduler/Makefile, because that is where the Go module, the
# scripts and the tests live, and duplicating it here would create two copies
# that disagree silently.
#
# Every goal is forwarded unchanged, so `make build` at the root means exactly
# `make build` in the project folder. Command-line variable assignments are
# forwarded automatically, because make passes them to a sub-make through
# MAKEFLAGS.
#
# `make -n` stays a dry run. A recipe line containing `$(MAKE)` is executed even
# under `-n`, which is why this file forwards through `$(MAKE)` rather than
# shelling out to `make`: the sub-make inherits `-n` through MAKEFLAGS and
# therefore prints its recipes without running them. Shelling out would start a
# make that never saw `-n` and would really build.

# PROJECT_DIR is the project folder, derived from this file's own location so
# the forwarder works from any working directory and carries no absolute path.
# A hardcoded path would be a site value in a published repository.
#
# The path is built as `<this file>/../src/topsailai_scheduler` rather than by
# appending to `$(dir ...)`, because `$(dir ...)` already ends with a slash and
# stripping it with `patsubst` produced `/repo` + `src/...` with the separator
# gone. Measured 2026-12-13: that spelling made every goal fail with
# "No such file or directory".
PROJECT_DIR := $(abspath $(lastword $(MAKEFILE_LIST))/../src/topsailai_scheduler)

# The default goal is the project's default goal, reached by forwarding nothing.
.DEFAULT_GOAL := all

.PHONY: all

# all forwards the project's default goal.
all:
	@$(MAKE) -C $(PROJECT_DIR)

# Makefile has an explicit empty rule so the catch-all below cannot claim it.
#
# make tries to remake the makefile it just read, and the catch-all pattern rule
# matched that attempt: the run failed with "No such file or directory" for a
# goal named `Makefile` before any real goal ran. Measured 2026-12-13. An
# explicit rule with no recipe tells make the file is up to date.
Makefile: ;

# % forwards any other goal verbatim.
#
# The `force` prerequisite keeps the rule out of date even when a file with the
# goal's name exists, so `make build` cannot be skipped because a stray `build`
# file is present. Without it a catch-all rule is silently a no-op in exactly
# that case.
#
# WARNING: this line contains `$(MAKE)`, so `make -n <goal>` at the repository
# root really runs the goal. That is harmless for a read-only goal and dangerous
# for one that changes the host: `make -n install` here would install the unit.
# Rehearse an install from the project folder instead, where the recipe has no
# `$(MAKE)`, or run `make install-dry-run`, which is the script's own rehearsal.
%: force
	@$(MAKE) -C $(PROJECT_DIR) $@

# force is never up to date, and has no recipe of its own.
force: ;
