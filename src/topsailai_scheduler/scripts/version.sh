#!/bin/sh
# Single implementation of the scheduler version contract.
#
# Every other script and the Makefile call this file instead of repeating the
# arithmetic. A second copy of the formula is a second thing to get wrong, and
# the two copies would disagree silently: the guard would then compare an
# artifact against a value derived by a different rule than the one that built
# it, which is exactly the self-proving check the contract forbids.
#
# The contract is shared with TopsailAI, TopsailAI-Data and
# TopsailAI-Agent-Cluster:
#
#   VERSION holds the bare upstream version, for example 0.1.0, and is the only
#   source of truth.
#
#   A development build is <VERSION>-0.dev<UTC commit time>.<short commit>.
#
#   A release is <VERSION>-<REVISION>, where REVISION is a Debian packaging
#   revision defaulting to 1. It is not a build number, it is not stored in
#   VERSION, it is not part of the tag name, and it is never injected into the
#   binary.
#
# Usage:
#   scripts/version.sh base
#   scripts/version.sh dev
#   scripts/version.sh release [revision]
#   scripts/version.sh commit
#   scripts/version.sh commit-short
#   scripts/version.sh commit-time
#   scripts/version.sh tree-state
#   scripts/version.sh stamp <path> <scheme> <version>
#
# Every subcommand prints one value on stdout and nothing else, so a caller can
# capture it without parsing prose.

set -eu

# PROJECT_ROOT is derived from this file's location, never from the caller's
# working directory. A version derived from the wrong directory would describe
# another checkout's commit.
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$script_dir/.." && pwd)
VERSION_FILE="$PROJECT_ROOT/VERSION"

# fail prints a diagnostic and exits non-zero. A version that cannot be derived
# is a hard error: falling back to a placeholder would let a build succeed while
# claiming an identity nobody can resolve.
fail() {
    printf 'version: %s\n' "$*" >&2
    exit 1
}

# base prints the bare upstream version from VERSION.
#
# Whitespace is stripped because a trailing newline is normal in a text file and
# would otherwise become part of the version string, where it is invisible in a
# log and fatal in a tag name.
base() {
    [ -f "$VERSION_FILE" ] || fail "VERSION is missing at $VERSION_FILE"
    value=$(tr -d '[:space:]' <"$VERSION_FILE")
    [ -n "$value" ] || fail "VERSION is empty"
    # The scheme is 0.x.y and the major stays 0 until 1.0.0 is authorised. A
    # malformed value is rejected here rather than becoming a tag nobody can
    # parse.
    case $value in
        *[!0-9.]* | .* | *. | *..*)
            fail "VERSION holds '$value'; the scheme is 0.x.y"
            ;;
    esac
    # Exactly two dots are required. Counting them is what rejects "0.1": the
    # parameter expansion `${rest#*.}` returns its input unchanged when there is
    # no dot, so a two-component value would otherwise yield a non-empty patch
    # and pass as a three-component version. Measured 2026-12-12: "0.1" was
    # accepted until this count was added.
    dots=$(printf '%s' "$value" | tr -cd '.' | wc -c | tr -d ' ')
    [ "$dots" = "2" ] || fail "VERSION holds '$value'; the scheme is 0.x.y"
    major=${value%%.*}
    rest=${value#*.}
    minor=${rest%%.*}
    patch=${rest#*.}
    [ -n "$major" ] && [ -n "$minor" ] && [ -n "$patch" ] ||
        fail "VERSION holds '$value'; the scheme is 0.x.y"
    [ "$major" = "0" ] ||
        fail "VERSION holds '$value'; the major stays 0 until 1.0.0 is authorised"
    printf '%s' "$value"
}

# git_in_project runs git against this project, so the answer does not depend on
# where the caller happens to stand.
git_in_project() {
    git -C "$PROJECT_ROOT" "$@"
}

# commit prints the full commit the version is derived from.
commit() {
    value=$(git_in_project rev-parse HEAD 2>/dev/null) ||
        fail "cannot resolve HEAD in $PROJECT_ROOT"
    printf '%s' "$value"
}

# commit_short prints the abbreviated commit used in the development version.
commit_short() {
    value=$(git_in_project rev-parse --short HEAD 2>/dev/null) ||
        fail "cannot resolve HEAD in $PROJECT_ROOT"
    printf '%s' "$value"
}

# commit_time prints the commit time in UTC as YYYYMMDDHHMMSS.
#
# The commit time is used rather than the build time so the same commit always
# yields the same development version. A build-time stamp would make two builds
# of one commit disagree, and neither would match the other's log line.
commit_time() {
    value=$(TZ=UTC git_in_project show -s --format=%cd --date=format:%Y%m%d%H%M%S HEAD 2>/dev/null) ||
        fail "cannot read the commit time of HEAD"
    printf '%s' "$value"
}

# tree_state prints clean or dirty.
#
# It asks git whether the work tree is dirty rather than testing for a `.git`
# directory, because this project is a subdirectory of the repository and `.git`
# lives at the repository root. A `.git` test here is always false, which would
# silently label a dirty build clean.
#
# `git status --porcelain` is used rather than `git diff` because the Go
# toolchain records `vcs.modified` from the same question, including untracked
# files. The guard compares the two, so they must be asked identically.
tree_state() {
    if ! git_in_project rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        printf 'unknown'
        return 0
    fi
    if [ -n "$(git_in_project status --porcelain 2>/dev/null)" ]; then
        printf 'dirty'
    else
        printf 'clean'
    fi
}

# dev prints the development version.
#
# The base version is resolved into a variable before it is used, not inlined as
# `$(base)` inside the printf. A command substitution runs in a subshell, so a
# `fail` inside it exits only that subshell: the printf still ran and printed
# `-0.dev<time>.<commit>` with an empty base. Measured 2026-12-13: with VERSION
# unreadable, `make build` exited 0 and the guard reported a match for
# `-0.dev20261212230634.9543677`. That is fail-open, and it became reachable once
# the project folder's VERSION became a symlink that can dangle.
dev() {
    base_version=$(base)
    printf '%s-0.dev%s.%s' "$base_version" "$(commit_time)" "$(commit_short)"
}

# release prints the release version for a revision.
#
# The revision is validated here rather than at the point of use, because a
# release that fails after the artifact was built leaves a half-finished
# release behind.
release() {
    revision=${1:-1}
    case $revision in
        '' | *[!0-9]*) fail "REVISION '$revision' is not a positive integer" ;;
    esac
    [ "$revision" != "0" ] ||
        fail "REVISION must be 1 or greater; 0 is the development revision"
    # Resolved into a variable for the same reason as in dev(): a failure inside
    # a command substitution would not stop the printf.
    base_version=$(base)
    printf '%s-%s' "$base_version" "$revision"
}

# stamp writes the build stamp that declares what an artifact is.
#
# The stamp is the scheduler's analogue of a deb's Version field: the artifact
# that states the identity of the build beside it. It is written by this script
# and read by scripts/verify-version.sh, so the format has one writer and one
# reader instead of a copy in the Makefile.
#
# The commit and tree state are recorded because the guard cross-checks them
# against the metadata the Go toolchain embeds in the binary. Those fields come
# from the toolchain, not from this file, so the comparison proves something.
stamp() {
    path=${1:-}
    scheme=${2:-}
    version=${3:-}
    [ -n "$path" ] || fail "stamp needs a path"
    [ -n "$scheme" ] || fail "stamp needs a scheme"
    [ -n "$version" ] || fail "stamp needs a version"

    case $scheme in
        semver-dev | semver-release) ;;
        *) fail "unknown scheme '$scheme'; expected semver-dev or semver-release" ;;
    esac

    built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    # The base version is resolved before the stamp is written, for the same
    # reason as in dev(): a `fail` inside a command substitution exits only the
    # subshell, so the stamp would be written with an empty base_version instead
    # of the write being refused.
    base_version=$(base)
    mkdir -p "$(dirname -- "$path")"
    # Written whole, never appended: an append onto a previous stamp would leave
    # two `version=` lines and the reader would take whichever came first.
    {
        printf '# Written by scripts/version.sh. Do not edit.\n'
        printf 'version=%s\n' "$version"
        printf 'base_version=%s\n' "$base_version"
        printf 'scheme=%s\n' "$scheme"
        printf 'commit=%s\n' "$(commit)"
        printf 'commit_short=%s\n' "$(commit_short)"
        printf 'commit_time=%s\n' "$(commit_time)"
        printf 'tree_state=%s\n' "$(tree_state)"
        printf 'built_at=%s\n' "$built_at"
    } >"$path"
    printf '%s' "$path"
}

command=${1:-}
[ -n "$command" ] || fail "a subcommand is required; see the header of this file"
shift || true

case $command in
    base) base ;;
    dev) dev ;;
    release) release "$@" ;;
    commit) commit ;;
    commit-short) commit_short ;;
    commit-time) commit_time ;;
    tree-state) tree_state ;;
    stamp) stamp "$@" ;;
    *) fail "unknown subcommand '$command'" ;;
esac
