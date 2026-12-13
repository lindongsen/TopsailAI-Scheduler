# Makefile for the scheduler project.
#
# Every target is a thin wrapper around the Go toolchain so the same commands
# work locally and in CI. The built binary goes to bin/ so it has one predictable
# location; test artifacts go to .tmp/ so the source tree stays clean.
#
# Version contract, shared with TopsailAI, TopsailAI-Data and
# TopsailAI-Agent-Cluster:
#
#   VERSION holds the bare upstream version (0.1.0) and is the only source of
#   truth. A development build is <VERSION>-0.dev<UTC commit time>.<short
#   commit>. A release is <VERSION>-<REVISION>, where REVISION is a Debian
#   packaging revision defaulting to 1. The revision is never injected into the
#   binary, because a binary claiming a version that was never released is worse
#   than one that says it is a development build.
#
#   A plain build is always a development build. Releasing is a separate,
#   explicit command, because one entry point is the only way two people cannot
#   release one version with different revisions.
#
# The scheduler ships no deb and no image: it deploys as a systemd unit. The
# unit's ExecStart is the installed binary in the product's executable directory,
# not the build output in bin/, because a binary inside a git checkout is deleted
# by `make clean` and then the unit cannot start. `make install` copies the build
# output there. The artifact that states what a build is remains the build stamp
# beside the binary, bin/topsailai_scheduler.version, which is the analogue of a
# deb's Version field.

# GO is overridable so a specific toolchain can be selected without editing.
GO ?= go
# GOTOOLCHAIN is pinned to local so a go.mod directive never downloads a
# different toolchain mid-build.
export GOTOOLCHAIN := local

# PROJECT_HOME is the directory holding this Makefile, so every path below is
# absolute and does not depend on where make was invoked.
PROJECT_HOME := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
# BIN is the built scheduler binary. It lives in bin/ so the systemd unit and
# every script can name one stable path instead of a build-internal folder.
BIN := bin/topsailai_scheduler
# STAMP declares the identity of the build beside the binary. It is gitignored
# with bin/, because it describes one build rather than the source.
STAMP := bin/topsailai_scheduler.version
# COVERPROFILE is the coverage output, kept out of the source tree.
COVERPROFILE := .tmp/coverage.out

# The version arithmetic lives in one script. A second copy here would be a
# second thing to get wrong, and the two copies would disagree silently.
VERSION_SH := scripts/version.sh
VERIFY_VERSION_SH := scripts/verify-version.sh
RELEASE_CHECK_SH := scripts/release-check.sh
RELEASE_SH := scripts/release.sh

# The release revision. It defaults to 1: 0.x.y-1 is the first packaging of
# upstream 0.x.y, and -2 means the same upstream version was repackaged because
# the packaging itself was wrong. It resets to 1 whenever the upstream version
# changes. It is not a build number, not a release counter, and it is not stored
# in VERSION or encoded in the tag name. State it only when it differs from 1.
REVISION ?= 1

# The version scheme a development build must use. Locked with `override` on
# purpose: `make build VERSION_SCHEME=semver-release` must not turn a development
# build into a release. The release path is `make release` and nothing else, so
# the public targets carry no parameter that decides a release.
override VERSION_SCHEME := semver-dev
# The version a development build must produce, derived from VERSION and the
# commit time. Locked for the same reason: a caller-supplied expectation would
# make the guard compare the artifact against the caller's own claim, which
# proves nothing about what was built.
override EXPECTED_VERSION := $(shell sh $(PROJECT_HOME)/$(VERSION_SH) dev 2>/dev/null)

# The version a release produces: 0.x.y-<revision>. A release changes the
# version string, not only the tag, because a stamp that declares itself a
# development build is worse than no tag at all.
RELEASE_VERSION = $(shell sh $(PROJECT_HOME)/$(VERSION_SH) release $(REVISION) 2>/dev/null)

# The build metadata the binary reports from `-v` / `--version`.
#
# These are locked with `override` for the same reason as VERSION_SCHEME and
# EXPECTED_VERSION: the answer must describe the bytes that were built, not what
# the caller asked for. `make build BINARY_VERSION=9.9.9` must not produce a
# binary claiming a version that is not in VERSION.
#
# BINARY_VERSION is the BASE product version, never the development or release
# string. The contract is explicit: `version` is the base product version, never
# the packaging revision, and a development package versioned
# 0.x.y-0.dev<time>.<commit> contains a binary that reports 0.x.y. Injecting
# `dev` or `release` here would make the binary claim a version that was never
# released, which is the defect the contract exists to prevent.
override BINARY_VERSION := $(shell sh $(PROJECT_HOME)/$(VERSION_SH) base 2>/dev/null)
override BINARY_COMMIT := $(shell sh $(PROJECT_HOME)/$(VERSION_SH) commit 2>/dev/null)
override BINARY_TREE_STATE := $(shell sh $(PROJECT_HOME)/$(VERSION_SH) tree-state 2>/dev/null)
# The build time is the one value that is not derived from the commit: it
# describes this build, and two builds of one commit legitimately differ. It is
# UTC with the Z offset so it compares across machines and time zones.
override BINARY_BUILD_DATE := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
# The toolchain is read from the compiler that is about to run, not from a
# constant, so a build with a different toolchain reports the difference instead
# of hiding it. Measured 2026-12-12: one commit produced a package whose binary
# reported go1.25.14 and an image whose binary reported go1.25.12.
override BINARY_TOOLCHAIN := $(shell $(GO) env GOVERSION 2>/dev/null)

# LDFLAGS_X is the -X list. It is built as one variable so the recipe stays one
# line and a reader can see every injected field in one place.
#
# The values carry no quotes of their own. The recipe wraps the whole list in
# double quotes, so a single quote here would become part of the value: measured
# 2026-12-13, `-X main.version='0.1.0'` inside a double-quoted list made the
# binary report `'0.1.0'` with the quotes. None of these values contains a space,
# so the outer double quotes are enough to keep the list one argument.
LDFLAGS_X = -X main.version=$(BINARY_VERSION) \
	-X main.commit=$(BINARY_COMMIT) \
	-X main.treeState=$(BINARY_TREE_STATE) \
	-X main.buildDate=$(BINARY_BUILD_DATE) \
	-X main.toolchain=$(BINARY_TOOLCHAIN)

# The release target's own channel into the build recipe. These are private:
# they are not a public interface, they are not documented as one, and a
# development build ignores them. The release script sets them on the make
# command line, which is the only place they are ever assigned. They exist
# because VERSION_SCHEME and EXPECTED_VERSION are locked with `override`, so a
# plain command-line assignment to those names is deliberately ignored.
_RELEASE_SCHEME =
_RELEASE_EXPECTED =
# The values the recipes actually use. A development build falls back to the
# locked development values above; the release path supplies its own.
_EFFECTIVE_SCHEME = $(if $(_RELEASE_SCHEME),$(_RELEASE_SCHEME),$(VERSION_SCHEME))
_EFFECTIVE_EXPECTED = $(if $(_RELEASE_EXPECTED),$(_RELEASE_EXPECTED),$(EXPECTED_VERSION))

.PHONY: all build test cover vet fmt check clean run restart service \
	install uninstall install-dry-run \
	version verify-version release-check release release-dry-run \
	test-version test-version-negative test-deploy

all: check

# build compiles the scheduler binary and writes the stamp that declares what it
# is, then verifies the two agree.
#
# The verification is part of the build rather than a separate step because a
# binary without a matching stamp is an artifact nobody can identify, and the
# moment to notice that is while the build is still in hand.
#
# The -ldflags injection is what makes `-v` / `--version` answer with the build
# identity instead of the contract's absent values. It is part of the same
# recipe as the stamp because the two describe one build: a binary injected from
# one tree and a stamp written from another would disagree, and the guard would
# be the only thing that noticed.
build:
	@mkdir -p bin
	cd src && $(GO) build -ldflags "$(LDFLAGS_X)" -o ../$(BIN) ./main
	@sh $(VERSION_SH) stamp $(STAMP) $(_EFFECTIVE_SCHEME) "$(_EFFECTIVE_EXPECTED)" >/dev/null
	@sh $(VERIFY_VERSION_SH)

# test runs every test with the race detector.
test:
	@mkdir -p .tmp
	cd src && $(GO) test ./... -race -count=1

# cover runs the tests and reports per-package coverage.
cover:
	@mkdir -p .tmp
	cd src && $(GO) test ./... -race -count=1 -coverprofile=../$(COVERPROFILE)
	cd src && $(GO) tool cover -func=../$(COVERPROFILE) | tail -1

# vet runs the static analyser.
vet:
	cd src && $(GO) vet ./...

# fmt reports files that are not gofmt-clean.
fmt:
	@cd src && out=$$(gofmt -l .); \
	if [ -n "$$out" ]; then echo "not gofmt-clean:"; echo "$$out"; exit 1; fi

# check is the full local gate.
check: fmt vet test

# test-version runs the version-contract suite.
#
# It is a separate target rather than part of `check` because it builds the
# binary and inspects its toolchain metadata, which a read-only sandbox cannot
# do. `check` stays the pure Go gate so an existing caller keeps its meaning.
test-version:
	@bash tests/version/run.sh

# test-version-negative proves the suite fails when the guard is wrong-shaped.
#
# A suite that passes against a broken guard protects nothing, so this is the
# check that gives the suite its value. It runs the whole suite several times and
# takes a few minutes.
test-version-negative:
	@bash tests/version/negative.sh

# test-deploy runs the deploy path-resolution suite.
#
# It is read-only: it renders units into .tmp and never installs one, creates a
# host directory, or restarts a service. It is separate from `check` because it
# exercises shell scripts rather than Go code, and separate from `test-version`
# because a version defect and a path defect are different failures.
test-deploy:
	@bash tests/deploy/run.sh

# run starts the daemon from the project root.
run: build
	./$(BIN) run

# install copies the build output into the product's executable directory, copies
# the provider beside the scheduler's own files, renders the unit and installs it.
#
# It is a separate target from build because installing is a host change and
# building is not: a CI job runs `make build`, an operator runs `make install`.
#
# The recipe contains no `$(MAKE)`, so `make -n install` is a real dry run. Use
# `make install-dry-run` for the script's own rehearsal, which prints every action
# including the ones the recipe cannot show.
install: build
	@sh deploy/install.sh

# install-dry-run rehearses the install without changing anything. It proves the
# render succeeds, the ReadWritePaths targets exist and the commands are what you
# expect; it proves nothing about whether the service starts.
install-dry-run:
	@sh deploy/install.sh --dry-run

# uninstall stops and disables the unit and removes the installed binary. The
# scheduler's own folder is kept, because it holds the task tree and the state.
uninstall:
	@sh deploy/uninstall.sh

# restart rebuilds, reinstalls and restarts the systemd service.
#
# A rebuild alone does not change the running process: the old binary keeps its
# inode until the process exits, so the service would keep executing the previous
# build. Reinstalling is also required, because the unit's ExecStart is the
# installed copy rather than the build output: without the copy the restart would
# start the previous installed binary. Restarting is what makes it take effect.
restart: install
	systemctl restart topsailai_scheduler

# service reports the systemd unit state.
service:
	systemctl status topsailai_scheduler --no-pager

# version prints the development version this tree would build.
version:
	@sh $(VERSION_SH) dev

# verify-version checks that the stamp beside the binary describes the binary.
#
# It is a separate target as well as a build step, so a stale artifact can be
# checked without rebuilding it, and so a test can run the guard directly.
verify-version:
	@sh $(VERIFY_VERSION_SH)

# release-check verifies the mechanical release conditions and refuses when any
# fails. It is read-only and safe to run at any time.
release-check:
	@sh $(RELEASE_CHECK_SH) $(REVISION)

# release builds, verifies, tags and pushes one authorised release.
#
# The whole chain lives in scripts/release.sh, and this recipe contains no
# `$(MAKE)`. That is deliberate and load-bearing: make executes a recipe line
# containing `$(MAKE)` even under `-n`, so a release target written that way
# would create and push the tag during a dry run. TopsailAI-Agent-Cluster hit
# that accident for real. With the chain in a script, `make -n release` prints
# one line and executes nothing.
#
# Rehearse with `make release-dry-run`, which performs every read-only check and
# prints the commands without running them.
release:
	@sh $(RELEASE_SH) $(REVISION)

# release-dry-run is the rehearsal for release. It proves the conditions hold
# and the version is right; it proves nothing about whether the build succeeds
# or the push is accepted.
release-dry-run:
	@sh $(RELEASE_SH) --dry-run $(REVISION)

# clean removes build and test artifacts.
#
# The stamp is removed with the binary: a stamp left behind would describe a
# binary that no longer exists, and the next guard run would compare a fresh
# binary against a stale claim.
clean:
	rm -rf $(BIN) $(STAMP) .tmp/coverage.out
