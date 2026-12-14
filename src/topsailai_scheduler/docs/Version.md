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

The scheduler is a Go binary deployed as a systemd unit, and it ships that unit
inside a Debian package. The package version follows the shared contract's
`0.x.y-<REVISION>` form, so a release produces both a `v0.x.y` tag and a package
whose `Version` field names the same product version with its revision. It
produces no container image.

The package does not carry a pre-rendered unit. A unit holds machine-specific
paths, so a file rendered on the build host names the build host's folders. The
package ships the renderer and its template, and the postinst renders the unit on
the target host, which is why a package install and a manual install cannot
produce different units. `docs/Deployment.md` records the install layout and the
`/etc` precedence rule.

The version-identity half of the contract applies to the binary itself, because a
running binary that cannot state which commit it came from is the defect this
contract exists to prevent.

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

## Version output

The binary answers `-v` and `--version` with the same shape, and `--json` selects
a machine-readable form. The answer is produced before configuration is read, so
a version query can never become a configuration error, and it is written to
stdout only with exit code `0`.

```text
topsailai_scheduler 0.1.0
  commit:    aec9820dee714d92fed673626c5b2e4738d0a497
  treeState: dirty
  buildDate: 2026-12-13T17:46:11Z
  toolchain: go1.25.14 linux/amd64
  compiler:  gc
```

The first line carries the component and the version, because the two common
machine uses are `head -1` and `awk 'NR==1{print $2}'`. A layout that put the
version last would force every caller into `tail -1` or a grep, which breaks when
the detail lines change. Labels are padded to the longest one so every value
starts in the same column.

`--json` emits one object on one line, with the keys in a fixed order:

```json
{"component":"topsailai_scheduler","version":"0.1.0","commit":"aec9820dee714d92fed673626c5b2e4738d0a497","treeState":"dirty","buildDate":"2026-12-13T17:46:11Z","toolchain":"go1.25.14","compiler":"gc","os":"linux","arch":"amd64"}
```

The order is fixed by declaring a struct rather than a map, because the JSON
layout is the stable contract scripts parse and a map would emit the keys in an
arbitrary order. `os` and `arch` are separate keys, so the text layout's
`linux/amd64` suffix on the toolchain line is the only place the platform is
joined.

### What is injected, and what is not

`make build` injects five fields with `-ldflags -X`. The rest are read from the
running process.

| Field | Source | Absent value |
|---|---|---|
| `version` | `VERSION` at the repository root, via `version.sh base` | `0.0.0-unpackaged` |
| `commit` | full `HEAD` commit | `unknown` |
| `treeState` | `clean` or `dirty` | `unknown` |
| `buildDate` | build time, RFC3339 UTC | `unknown` |
| `toolchain` | `go env GOVERSION` of the compiler that ran | `unknown` |
| `compiler`, `os`, `arch` | the Go runtime | never absent |

`version` is the **base** product version, never the development or release
string. A development package versioned `0.x.y-0.dev<time>.<commit>` contains a
binary that reports `0.x.y`, and a release package versioned `0.x.y-<REVISION>`
contains the same. The packaging revision describes a package, not the product,
and a binary claiming a version that was never released is worse than one that
says it is a development build.

The absent values are deliberate, not empty strings: a local `go build` must not
be mistakable for a shipped release, and a consumer must be able to tell "not
injected" from "injected but blank". Measured 2026-12-13: a plain `go build`
without `-ldflags` reports `0.0.0-unpackaged` and `unknown` for the four build
fields.

The five injected values are locked with `override` for the same reason as
`VERSION_SCHEME`: `make build BINARY_VERSION=9.9.9` must not produce a binary
claiming a version that is not in `VERSION`. The answer must describe the bytes
that were built, not what the caller asked for.

The values carry no quotes of their own. The recipe wraps the whole `-X` list in
double quotes, so a single quote inside a value would become part of it: measured
2026-12-13, `-X main.version='0.1.0'` inside a double-quoted list made the binary
report `'0.1.0'` with the quotes. No injected value contains a space, so the outer
double quotes are enough to keep the list one argument.

### Recognising the request

The raw arguments are scanned rather than a parsed flag set, because Go's `flag`
package stops parsing at the first positional argument: `status -v` would never
reach a flag set declared for the version. Scanning also lets the answer be
produced before configuration is loaded.

| Command line | Answer |
|---|---|
| `--version`, `-v` | the version block |
| `--version --json` | the JSON object |
| `--version --json=false` | the version block |
| `status -v`, `check some/task -v` | the version block |
| `check --tasks-root -v` | the check report; `-v` names a folder |
| `check -- -v` | the check report; everything after `--` is positional |

An option that takes a separate value consumes the next word, so `-v` used as
another option's value is not a version request. The set of such options is
derived from the same flag declarations the subcommands use, so a new option is
covered without a second list that would drift.

### The guard does not read this output

`scripts/verify-version.sh` compares the stamp against `version.sh` and against
the Go toolchain metadata in the binary. It never reads the binary's `--version`
output, so it cannot detect a wrong injected version: measured 2026-12-13,
injecting the development string instead of the base version left `make build`
exiting `0` while the binary reported `0.1.0-0.dev20261214012503.aec9820`. The
version suite catches that case, and the gap in the guard is recorded as an issue
rather than papered over.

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

Measured 2026-12-13: `run.sh` 123 passed, 0 failed; `negative.sh` 10 passed, 0
failed. `make test-deploy` runs `tests/deploy/run.sh`, which renders units into
`.tmp` and asserts the resolved paths; measured the same day, 22 passed, 0 failed.
