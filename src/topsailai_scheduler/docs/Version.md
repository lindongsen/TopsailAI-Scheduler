---
maintainer: AI
author: DawsonLin
workspace: "."
ProjectFolder: "."
ProjectRootFolder: "../.."
ProjectCode: scheduler
programming_language: go
---

# Version Contract

The scheduler shares the version scheme of TopsailAI, TopsailAI-Data and
TopsailAI-Agent-Cluster. This document records how that scheme is implemented
here, and where the scheduler differs because it ships a different artifact.

## What the scheduler ships

The scheduler is a Go binary deployed as a systemd unit. It produces no `.deb`
and no container image. The Debian-packaging half of the shared contract — a
`0.x.y-<REVISION>` package version — therefore has no artifact to describe and is
not implemented. The version-identity half does apply, because a running binary
that cannot state which commit it came from is the defect this contract exists to
prevent.

Measured 2026-12-12: the live service ran a binary built from commit `3c50eb7`
with `vcs.modified=true` while `HEAD` was `be84bc5`. The running code was not in
`HEAD`, and nothing in the project could report it.

## Source of truth

`VERSION` holds the bare upstream version, currently `0.1.0`. It is the only
source of truth. The real file lives at the **repository root**, and the project
folder carries a relative symlink `../../VERSION` pointing back at it, so one
fact still lives in one file.

The repository is the release unit: one repository, one product, one version, one
tag. `src/topsailai_scheduler/` is code organisation, never a release boundary, so
a version file buried there would make the release boundary follow the code
layout. The root `Makefile` forwards every goal to the project `Makefile`, which
keeps the real build logic.

This intentionally diverges from TopsailAI-Data and TopsailAI-Agent-Cluster, which
still keep `VERSION` inside their project folders. The divergence is deliberate,
not an oversight: those repositories have not been migrated yet, and a symlink is
used here precisely so that a later migration in either direction stays a
one-file change.

`scripts/version.sh` is the single implementation of the arithmetic. The
Makefile, the guard and the release chain all call it. A second copy of the
formula would be a second thing to get wrong, and the two copies would disagree
silently.

| Subcommand | Output |
|---|---|
| `base` | `0.1.0` |
| `dev` | `0.1.0-0.dev<UTC commit time>.<short commit>` |
| `release [revision]` | `0.1.0-<revision>`, revision defaulting to 1 |
| `commit` | full `HEAD` commit |
| `commit-short` | abbreviated `HEAD` commit |
| `commit-time` | commit time in UTC as `YYYYMMDDHHMMSS` |
| `tree-state` | `clean`, `dirty`, or `unknown` |
| `stamp <path> <scheme> <version>` | writes the build stamp, prints its path |

The development version uses the **commit time**, not the build time, so one
commit always yields one development version. A build-time stamp would make two
builds of the same commit disagree, and neither would match the other's log line.

`base` rejects a malformed value instead of passing it through. It requires
exactly two dots, which is what rejects `0.1`: the parameter expansion
`${rest#*.}` returns its input unchanged when no dot exists, so a two-component
value would otherwise yield a non-empty patch and pass as a three-component
version. It also refuses a major other than `0`, because the major stays `0`
until `1.0.0` is authorised.

## The build stamp

`make build` writes `bin/topsailai_scheduler.version` beside the binary, then
runs the guard. The stamp is the scheduler's analogue of a deb's `Version` field:
the artifact that states the identity of the build next to it.

```text
# Written by scripts/version.sh. Do not edit.
version=0.1.0-0.dev20261210201241.be84bc5
base_version=0.1.0
scheme=semver-dev
commit=be84bc57acdc489206060ded05ef9c21c1e49c8d
commit_short=be84bc5
commit_time=20261210201241
tree_state=dirty
built_at=2026-12-12T14:44:07Z
```

The stamp is written whole, never appended. An append onto a previous stamp
would leave two `version=` lines, and the reader would take whichever came first.

The stamp is gitignored, because it describes one build of one working tree and
must never be committed as if it were source.

## The guard

`scripts/verify-version.sh` fails closed when the stamp and the binary disagree.
It compares the stamp against two independent sources:

1. **The version is re-derived** from `VERSION` and the commit by calling
   `scripts/version.sh` again. The stamp is not consulted for the expectation.
   Comparing the stamp against a value the Makefile also computed would prove
   nothing, because both sides would be the same claim.
2. **The commit and tree state are read from the Go toolchain metadata** in the
   binary, via `go version -m`. That metadata is produced by the compiler from
   the repository it read, not by this project's scripts, so a stamp describing a
   different commit than the one compiled in is detected.

Exit codes are distinct on purpose:

| Code | Meaning |
|---|---|
| 0 | every field agrees |
| 1 | the contract is violated; the diagnostic names the field |
| 2 | the check could not run, for example the binary or stamp is absent |

Exit 2 exists because "could not check" must never be reported as "checked and
fine". After `make clean` the guard exits 2, not 0.

A duplicate key in the stamp is a violation, not a silent choice: two `version=`
lines mean the file was appended to instead of rewritten, and either value could
be the stale one.

## Locked development values

`VERSION_SCHEME` and `EXPECTED_VERSION` are locked with `override` to the
development values, so `make build VERSION_SCHEME=semver-release` cannot turn a
development build into a release. The release path is `make release` and nothing
else.

Because of the `override`, the release chain cannot pass its values through those
names. It uses a private channel, `_RELEASE_SCHEME` and `_RELEASE_EXPECTED`, which
the development build ignores.

Verified 2026-12-12: `make build VERSION_SCHEME=semver-release
EXPECTED_VERSION=0.1.0-1` still produced a stamp with `scheme=semver-dev` and the
development version.

## Release

`make release` builds, verifies, tags and pushes one release. The whole chain
lives in `scripts/release.sh`; the recipe contains no `$(MAKE)`.

That detail is not stylistic. A recipe line containing `$(MAKE)` executes even
under `make -n`, so a release target written that way would create and push the
tag a dry run was only meant to preview. TopsailAI-Agent-Cluster hit this for
real. With the chain in a script, `make -n release` prints one line and does
nothing.

| Target | Effect |
|---|---|
| `make release-check` | the mechanical pre-tag conditions, read-only |
| `make release-dry-run` | every read-only check plus the plan; creates no tag, pushes nothing |
| `make release` | the real release |

`release-check` refuses when the revision is not a positive integer, the working
tree is dirty, `VERSION` is absent from `HEAD` or differs from the working copy,
or the tag already exists locally or on the remote.

The tag is annotated, named `v<VERSION>` with no revision, and the release
verifies that the remote tag peels to `HEAD` before reporting success.

## Rehearsal and its limits

`make -n release` and `make release-dry-run` are the rehearsals. They prove the
recipe performs no tag creation and no push, and that the mechanical conditions
are evaluated. They do **not** prove that a real release succeeds: the tag
creation, the push and the remote peel check are exactly the steps a rehearsal
cannot perform. That residual risk is accepted and stated rather than implied to
be covered.

## Tests

`make test-version` runs `tests/version/run.sh`, which executes real commands and
asserts exit codes and output. It does not grep the Makefile for a string: a grep
proves the text exists, not that the behaviour does, and the two diverge exactly
when a recipe is broken.

`make test-version-negative` runs `tests/version/negative.sh`, which mutates the
guard into three wrong shapes — self-proving, always-pass, and no-commit — and
requires the suite to fail against each. A suite that passes against a broken
guard proves nothing about the real one.

Both suites are safe at any time. They never create a tag, never push, never run
`make release`, and never restart a service.

Measured 2026-12-12: `run.sh` 70 passed, 0 failed; `negative.sh` 10 passed, 0
failed.
