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
# The scheduler deploys as a systemd unit, and it ships that unit inside a Debian
# package. The unit's ExecStart is the installed binary in the product's
# executable directory, not the build output in bin/, because a binary inside a
# git checkout is deleted by `make clean` and then the unit cannot start.
# `make install` copies the build output there for a development host; `make deb`
# produces the package an operator installs with `dpkg -i`. The artifact that
# states what a build is remains the build stamp beside the binary,
# bin/topsailai_scheduler.version, which is the analogue of a deb's Version field.
#
# The package does NOT ship a pre-rendered unit. A unit carries machine-specific
# paths, so a file rendered on the build host names the build host's folders. The
# package ships the renderer and its template, and the postinst renders the unit
# on the target host, which is why a package install and a manual install cannot
# produce different units.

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

# Debian packaging inputs.
#
# DEV_TOOLS is the packaging toolchain. It is a path rather than a bare command
# name because the tool is not on a default PATH on every host, and a build that
# silently used a different copy would produce a package nobody can reproduce.
DEV_TOOLS ?= /usr/local/sbin/dev-tools
# DEB_OUTPUT_DIR is scratch space: `make clean` deletes it and the next build
# overwrites what it held. The archive is the record; see ARCHIVE_DIR.
DEB_OUTPUT_DIR ?= build/output
# ARCHIVE_DIR has no default on purpose. An archive is a record of a deployed
# artifact, and a default would put it somewhere the operator did not choose and
# would not look. A caller that wants an archive names the folder.
ARCHIVE_DIR ?=
# RELEASE_ARCHIVE_ROOT is the root the archive layout is built under, so every
# project's artifacts sit in one tree: {root}/{project}/{version}/{commit}/.
RELEASE_ARCHIVE_ROOT ?= /opt/artifacts
# ARCHIVE_PROJECT is the directory name inside RELEASE_ARCHIVE_ROOT. It is the
# package name, not the repository name, so the archive is found by the name an
# operator reads from `dpkg -l`.
ARCHIVE_PROJECT ?= topsailai-scheduler

# TOPSAILAI_CLI_DIR is the folder holding the topsailai CLI the provider invokes
# by name, baked into the package so an install on this host does not have to
# repeat it on the command line.
#
# The default is the folder resolved from the BUILD host, so a plain `make deb`
# produces a package that installs on this host with no variable at all. That is
# the common case: the host that builds the package is the host that runs it.
#
# A command-line value wins, including an empty one:
#
#   make deb TOPSAILAI_CLI_DIR=/some/folder/bin   # bake that folder
#   make deb TOPSAILAI_CLI_DIR=                   # portable package
#
# The empty command-line form is the portable package: it carries no folder, so
# every install resolves from the host it lands on. `$(origin ...)` is what tells
# the two cases apart, because `?=` cannot: a command-line assignment defines the
# variable even when its value is empty, while an absent one leaves the Makefile's
# own definition in place.
#
# The value is a SITE value: it names one host's folder. It is therefore never
# committed. The repository ships build/template/cli-dir.conf with an empty value,
# and this variable only fills it in for the package being built.
#
# Baking a site value is safe on another host because the postinst probes it: a
# folder that holds no topsailai falls back to host resolution and warns, so a
# package built here still installs correctly on a host whose CLI lives elsewhere.
TOPSAILAI_CLI_DIR ?=
# CLI_DIR_FROM_COMMAND_LINE is 1 when the caller named the value, including an
# empty one. It decides whether the recipe bakes the given value or resolves the
# folder from the build host.
CLI_DIR_FROM_COMMAND_LINE := $(if $(filter command line,$(origin TOPSAILAI_CLI_DIR)),1,0)
# CLI_DIR_CONF is the rendered configuration file the package carries. It is
# generated rather than tracked, because its content is either empty (portable)
# or a site value (this host). It lives beside build.yaml so the packager's
# non-src mapping can name one fixed path, and it is gitignored so a site value
# cannot be committed by accident.
CLI_DIR_CONF ?= build/cli-dir.conf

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
	deb deb-inspect archive deb-archive \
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

# deb builds the Debian package from the current tree.
#
# It depends on `build` because the package carries the compiled binary, and a
# package built from a stale binary is the defect the version guard exists to
# catch. The guard runs inside `build`, so a package can never be produced from
# a binary whose stamp disagrees with it.
#
# The version scheme is the effective one, not the locked development value.
# A development package is 0.x.y-0.dev<time>.<commit> and a release package is
# 0.x.y-<REVISION>; the release chain supplies the second form through
# _RELEASE_SCHEME, and a plain `make deb` produces the first. Passing
# VERSION_SCHEME here instead would ignore the release channel, because that
# name is locked with `override`, and the release would then ship a package
# whose version disagrees with the stamp the binary was built against.
# REVISION is exported because the packager reads it from the environment
# rather than from an argument.
#
# The CLI folder is written into the package before the packager runs, because
# the packager copies files rather than rendering them: its non-src mapping names
# one fixed source path, and a missing source is a hard error. The file is
# generated from the template on every build, so a package built without the
# parameter carries the empty value and stays portable, while a package built
# with it carries the answer and installs without repeating it.
#
# The value is validated here rather than in the postinst, because a relative
# path in a unit resolves against systemd's own working directory and silently
# points somewhere unrelated. Failing at build time names the mistake while the
# operator is still looking at the command they typed.
#
# The recipe contains no `$(MAKE)`, so `make -n deb` is a real dry run.
deb: build
	@set -e; \
	if [ "$(CLI_DIR_FROM_COMMAND_LINE)" = "1" ]; then \
		cli_dir="$(TOPSAILAI_CLI_DIR)"; \
	else \
		cli_dir=$$(sh $(PROJECT_HOME)/deploy/render-unit.sh --print-cli-dir); \
	fi; \
	if [ -n "$$cli_dir" ]; then \
		case "$$cli_dir" in \
			/*) ;; \
			*) echo "deb: TOPSAILAI_CLI_DIR must be an absolute path, got: $$cli_dir" >&2; \
			   exit 1 ;; \
		esac; \
	fi; \
	sed -e "s|^TOPSAILAI_CLI_DIR=.*|TOPSAILAI_CLI_DIR=$$cli_dir|" \
		$(PROJECT_HOME)/build/template/cli-dir.conf > $(PROJECT_HOME)/$(CLI_DIR_CONF); \
	echo "deb: packaged TOPSAILAI_CLI_DIR=$${cli_dir:-<resolve from the host>}"
	@mkdir -p $(DEB_OUTPUT_DIR)
	REVISION=$(REVISION) $(DEV_TOOLS) deb-build-cython-py3 \
		-p $(PROJECT_HOME) \
		-o $(abspath $(DEB_OUTPUT_DIR)) \
		-s $(_EFFECTIVE_SCHEME)

# deb-inspect prints the control fields of the package this tree would produce,
# so an operator can confirm the version and the dependency list without
# installing it. It is read-only and refuses when no package exists.
deb-inspect:
	@set -e; \
	deb=$$(ls $(DEB_OUTPUT_DIR)/*.deb 2>/dev/null | head -1); \
	if [ -z "$$deb" ]; then \
		echo "deb-inspect: no package in $(DEB_OUTPUT_DIR); run 'make deb' first" >&2; \
		exit 1; \
	fi; \
	echo "package: $$deb"; \
	dpkg-deb -f "$$deb" Package Version Architecture Depends; \
	echo "contents:"; \
	dpkg-deb -c "$$deb" | awk '{print $$6}' | sed '/^$$/d'

# archive copies a verified package set out of the build directory into a path
# no clean target reaches, and writes a manifest that answers which binary this
# is and where the repository stood when the archive was made.
#
# ARCHIVE_DIR has no default, so a caller must name the destination. The script
# refuses a missing or relative path rather than guessing one.
archive:
	@set -e; \
	if [ -z "$(ARCHIVE_DIR)" ]; then \
		echo "archive: ARCHIVE_DIR is empty; pass ARCHIVE_DIR=<absolute path>" >&2; \
		exit 1; \
	fi; \
	sh build/archive-artifacts.sh \
		--deb-dir $(abspath $(DEB_OUTPUT_DIR)) \
		--archive-root $(ARCHIVE_DIR) \
		--project $(ARCHIVE_PROJECT)

# deb-archive is the common case: archive under the shared release root, in the
# layout every project uses, {root}/{project}/{version}/{commit}/.
deb-archive:
	@$(MAKE) archive ARCHIVE_DIR=$(RELEASE_ARCHIVE_ROOT)

# clean removes build and test artifacts.
#
# The stamp is removed with the binary: a stamp left behind would describe a
# binary that no longer exists, and the next guard run would compare a fresh
# binary against a stale claim.
#
# The package output is removed too. It is scratch space, and a package left
# beside a fresh binary is the artifact a later `dpkg -i` picks up by accident.
# The archive is what survives a clean; see the archive target.
clean:
	rm -rf $(BIN) $(STAMP) .tmp/coverage.out $(DEB_OUTPUT_DIR)
