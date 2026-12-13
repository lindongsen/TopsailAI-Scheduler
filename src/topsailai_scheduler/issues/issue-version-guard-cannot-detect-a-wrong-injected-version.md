---
maintainer: AI
author: DawsonLin
status: open
severity: medium
created: 2026-12-13
---

# The version guard cannot detect a wrong injected version

## Symptom

`scripts/verify-version.sh` is the gate that `make build` runs, and it is
described as failing closed when the stamp and the binary disagree. It compares
the stamp against two sources: the version re-derived from `VERSION` and the
commit, and the Go toolchain metadata read from the binary with `go version -m`.

Neither source is the binary's own `--version` output. The `-ldflags -X` values
that the binary reports are therefore never checked against anything.

Measured 2026-12-13, with `BINARY_VERSION` changed to inject the development
string instead of the base version:

```text
make build            -> exit 0
verify-version        -> 0.1.0-0.dev20261214012503.aec9820 (dirty) matches topsailai_scheduler
binary --version      -> topsailai_scheduler 0.1.0-0.dev20261214012503.aec9820
```

The build reported success and the guard reported a match while the binary
claimed a version that was never released, which is the exact defect the version
contract exists to prevent.

## Why it matters

The guard is the only automated gate on the build path. A defect it cannot see is
a defect that reaches a deployed binary, and the deployed binary is what an
operator reads when deciding whether the running code is the code they expect.

The version suite (`tests/version/run.sh`, `check_version_output`) does catch this
case, so the defect is covered by a test rather than by the guard. That is a
weaker position: the suite is a separate target that a caller can skip, while the
guard runs inside `make build` and cannot be skipped.

## Reproduction

```bash
cd src/topsailai_scheduler
sed -i 's|^override BINARY_VERSION := .*|override BINARY_VERSION := $(shell sh $(PROJECT_HOME)/$(VERSION_SH) dev 2>/dev/null)|' Makefile
make clean && make build          # exits 0
./bin/topsailai_scheduler --version | head -1
bash tests/version/run.sh         # 119 passed, 4 failed
```

## Expected

`make build` should fail when the binary's reported version is not the base
version in `VERSION`. The guard already reads the binary for commit metadata, so
the same read can supply the version.

## Suggested direction

Have `verify-version.sh` run the binary's `--version --json` and compare the
`version` field against `version.sh base`, and the `commit` field against the
stamp. That closes the gap without adding a second source of truth: the
expectation still comes from `VERSION` and the commit, and the binary becomes the
artifact under test rather than an unchecked claim.

The guard must keep its exit-2 behaviour for "could not run", because a binary
that cannot be executed is not a binary that agrees.
