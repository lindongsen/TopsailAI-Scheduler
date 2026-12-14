---
maintainer: AI
workspace: .
ProjectFolder: .
ProjectRootFolder: ../..
ProjectCode: SCHEDULER
programming_language: go
---

# The version suite deletes the build it is testing

## Symptom

Running `tests/version/run.sh` twice in a row fails the second time with 15
failures, all of them reporting a missing build stamp:

```text
FAIL the build stamp exists
       run make build first
FAIL the guard accepts the build it just verified
       expected exit 0, got 2
sed: can't read .../bin/topsailai_scheduler.version: No such file or directory
```

The first run reports `123 passed, 0 failed`. The second reports
`79 passed, 15 failed`, and the total drops because the suite stops early.

## Root cause

`check_clean_removes_the_stamp` runs `make clean` in the real project folder:

```sh
(cd "${PROJECT_ROOT}" && make clean) >"${WORK}/out" 2>&1
```

`make clean` removes `$(BIN)`, `$(STAMP)`, `.tmp/coverage.out` and
`$(DEB_OUTPUT_DIR)`. The check then asserts the stamp and binary are gone, which
is correct, but it leaves the tree without a build. Every later check that reads
the stamp or runs the guard then fails.

The suite is not idempotent: it consumes the artifact it verifies. A developer
who runs it twice sees a wall of failures that have nothing to do with their
change, and the natural response is to rebuild and rerun, which hides the fact
that the suite destroyed state it did not create.

## Why it was not caught

The suite passes on a fresh build, which is how it is normally run once. Nothing
in the suite asserts that it leaves the tree as it found it, and the check that
does the damage is the last one that needs a build, so the ordering hides the
consequence until the next run.

## Impact

A false failure on the second run. It costs a rebuild and, worse, it teaches the
reader to distrust the suite's output.

## Suggested direction

Run the clean check against a throwaway copy of the tree rather than the real
project folder, the way `check_rehearsal_plan_in_clean_repository` already builds
a fixture repository under `WORK`. Alternatively, rebuild at the end of the check
so the suite restores what it removed.

Not fixed in this change: the change under review is the packaged CLI folder, and
this defect is independent of it. Recorded so it is not lost.
