#!/bin/sh
# Verify the mechanical conditions of a release, and refuse when any fails.
#
# This is a pre-tag gate: it runs while the release is still reversible. The tag
# must NOT exist yet, because the release is the moment a version becomes real.
# A check that could only pass after the tag existed could never stop a bad
# release.
#
# What this cannot check is the other half: that a human approved this release.
# A REVISION variable would prove only that someone typed it, not who, so
# approval is the act of running `make release` itself and is never presented as
# machine-verified.
#
# Usage:
#   scripts/release-check.sh [revision]
#
# Exit 0 when every condition holds, printing the version that would be
# released. Exit 1 with the first failing condition named.

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$script_dir/.." && pwd)
VERSION_SH="$script_dir/version.sh"

REVISION=${1:-1}

fail() {
    printf 'release-check: %s\n' "$*" >&2
    exit 1
}

# The revision is validated first, before anything is read, so a typo is
# reported without a misleading message about the tree.
release_version=$(sh "$VERSION_SH" release "$REVISION") ||
    fail "REVISION '$REVISION' is not a usable packaging revision"
base_version=$(sh "$VERSION_SH" base)

# A release is built from a commit. An uncommitted change means the tag would
# point at a commit that does not contain the code that was tested.
if [ -n "$(git -C "$PROJECT_ROOT" status --porcelain 2>/dev/null)" ]; then
    printf 'release-check: the working tree is dirty; a release is built from a committed tree\n' >&2
    git -C "$PROJECT_ROOT" status --porcelain >&2
    exit 1
fi

# VERSION must be in HEAD, and the file must equal the committed value. A tag
# names a commit; if the commit's VERSION differs from the file, the tag would
# describe a version that commit does not contain.
#
# The path is `HEAD:VERSION`, which is repository-root relative, and NOT
# `HEAD:./VERSION`, which is relative to the working directory. The project
# folder's VERSION is a symlink to the real file at the repository root, and
# `git show` prints a symlink's target text rather than the content it points
# at. Measured 2026-12-13: `git -C src/topsailai_scheduler show HEAD:./VERSION`
# printed `../../VERSION`, so this gate would have compared the link text
# against `0.1.0` and refused every release with a misleading message about the
# committed version. `HEAD:VERSION` prints `0.1.0`.
committed_version=$(git -C "$PROJECT_ROOT" show HEAD:VERSION 2>/dev/null | tr -d '[:space:]') ||
    fail "HEAD does not contain VERSION; commit it before releasing"

if [ "$committed_version" != "$base_version" ]; then
    fail "HEAD contains VERSION '$committed_version' but the file says '$base_version'"
fi

# The tag is never moved or duplicated. Repackaging the same upstream version
# uses a higher REVISION and keeps the same tag; a new upstream version needs a
# new VERSION.
#
# Idempotent release: if the tag already exists and points at HEAD, the release
# is already done and we skip. If the tag exists but points at a different commit,
# that is an error (the tag names a different version).
if git -C "$PROJECT_ROOT" rev-parse -q --verify "refs/tags/v$base_version" >/dev/null 2>&1; then
    tag_commit=$(git -C "$PROJECT_ROOT" rev-parse -q --verify "refs/tags/v${base_version}^{commit}" 2>/dev/null || true)
    head_commit=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
    if [ "$tag_commit" = "$head_commit" ]; then
        printf 'release-check: tag v%s already points at HEAD [%s]; release is idempotent, skipping\n' "$base_version" "$head_commit"
        exit 0
    else
        fail "tag v$base_version exists but points at [$tag_commit], not HEAD [$head_commit]; a tag is never moved. To repackage the already-released version $base_version, run: make release REVISION=$((REVISION + 1))"
    fi
fi

# The remote is checked as well as the local repository, because a tag pushed by
# another checkout is invisible locally and would collide on push.
remote_tag=$(git -C "$PROJECT_ROOT" ls-remote --tags origin "refs/tags/v$base_version" 2>/dev/null | head -1)
if [ -n "$remote_tag" ]; then
    fail "tag v$base_version already exists on origin; a release is never retagged"
fi

printf 'release-check: conditions hold for %s; tag v%s does not exist yet\n' \
    "$release_version" "$base_version"
