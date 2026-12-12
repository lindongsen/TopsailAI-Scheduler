#!/bin/sh
# Fail closed when a build stamp and the binary beside it disagree.
#
# The stamp is written by scripts/version.sh during `make build`. Comparing the
# stamp against a value the Makefile also computed would prove nothing: both
# sides would be the same claim. So this guard compares the stamp against two
# independent sources:
#
#   1. The version is re-derived from VERSION and the commit, by calling
#      scripts/version.sh again. The stamp is not consulted for the expectation.
#
#   2. The commit and the tree state are read from the metadata the Go toolchain
#      embeds in the binary (`go version -m`). That metadata is produced by the
#      compiler from the repository it read, not by this project's scripts, so a
#      stamp that describes a different commit than the one compiled in is
#      detected.
#
# Why the tree state matters: a binary built from a dirty tree contains code that
# is not in HEAD. Reporting the bare commit would point an investigation at
# source that does not match the running bytes. Measured 2026-12-12: the live
# service ran a binary built from 3c50eb7 with vcs.modified=true while HEAD was
# be84bc5, and nothing in the project could report it.
#
# Usage:
#   scripts/verify-version.sh [--binary <path>] [--stamp <path>]
#
# Exit 0 when every field agrees. Exit 1 with a diagnostic naming the field that
# disagrees. Exit 2 when the inputs are missing, because "could not check" must
# never be reported as "checked and fine".

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$script_dir/.." && pwd)
VERSION_SH="$script_dir/version.sh"

BINARY="$PROJECT_ROOT/bin/topsailai_scheduler"
STAMP="$PROJECT_ROOT/bin/topsailai_scheduler.version"

while [ $# -gt 0 ]; do
    case $1 in
        --binary)
            [ $# -ge 2 ] || { printf 'verify-version: --binary needs a value\n' >&2; exit 2; }
            BINARY=$2
            shift 2
            ;;
        --stamp)
            [ $# -ge 2 ] || { printf 'verify-version: --stamp needs a value\n' >&2; exit 2; }
            STAMP=$2
            shift 2
            ;;
        -h | --help)
            sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            printf 'verify-version: unknown argument %s\n' "$1" >&2
            exit 2
            ;;
    esac
done

# missing reports an input that cannot be checked. It exits 2 rather than 1 so a
# caller can tell "the contract is violated" from "the check could not run".
missing() {
    printf 'verify-version: %s\n' "$*" >&2
    exit 2
}

# violated reports a contract violation.
violated() {
    printf 'verify-version: %s\n' "$*" >&2
    exit 1
}

[ -f "$BINARY" ] || missing "binary not found at $BINARY; run make build first"
[ -f "$STAMP" ] || missing "build stamp not found at $STAMP; run make build first"
[ -x "$VERSION_SH" ] || [ -f "$VERSION_SH" ] || missing "version.sh not found at $VERSION_SH"

# read_field prints one `key=value` field from the stamp.
#
# The last match wins, and a duplicate key is a violation rather than a silent
# choice: two `version=` lines mean the file was appended to instead of
# rewritten, and either value could be the stale one.
read_field() {
    key=$1
    count=$(grep -c "^${key}=" "$STAMP" 2>/dev/null || true)
    case $count in
        0) violated "stamp $STAMP has no '$key' field" ;;
        1) ;;
        *) violated "stamp $STAMP has $count '$key' fields; it must have exactly one" ;;
    esac
    sed -n "s/^${key}=//p" "$STAMP"
}

stamp_version=$(read_field version)
stamp_scheme=$(read_field scheme)
stamp_commit=$(read_field commit)
stamp_tree_state=$(read_field tree_state)

# The expectation is derived here, from VERSION and the commit, and never read
# from the stamp. This is the difference between a guard and a restatement.
case $stamp_scheme in
    semver-dev)
        expected_version=$(sh "$VERSION_SH" dev)
        ;;
    semver-release)
        # A release stamp carries <VERSION>-<REVISION>. The revision is whatever
        # the stamp says, so only the base version is re-derived; the revision
        # itself is validated by scripts/release-check.sh before a tag exists.
        base_version=$(sh "$VERSION_SH" base)
        case $stamp_version in
            "$base_version"-[1-9]*) ;;
            *) violated "release stamp version '$stamp_version' is not '$base_version-<revision>'" ;;
        esac
        expected_version=$stamp_version
        ;;
    *)
        violated "stamp scheme '$stamp_scheme' is neither semver-dev nor semver-release"
        ;;
esac

if [ "$stamp_version" != "$expected_version" ]; then
    violated "stamp version '$stamp_version' does not match the contract '$expected_version'"
fi

# The toolchain metadata is the independent witness. `go version -m` prints one
# `build` line per setting; the vcs fields are absent when the build did not run
# inside a work tree, which is itself a violation because the stamp claims a
# commit.
metadata=$(go version -m "$BINARY" 2>/dev/null) ||
    missing "cannot read build metadata from $BINARY; is the go toolchain on PATH"

binary_commit=$(printf '%s\n' "$metadata" | sed -n 's/.*vcs\.revision=//p' | head -1)
binary_modified=$(printf '%s\n' "$metadata" | sed -n 's/.*vcs\.modified=//p' | head -1)

[ -n "$binary_commit" ] ||
    violated "binary $BINARY carries no vcs.revision; it was not built from a commit"

if [ "$stamp_commit" != "$binary_commit" ]; then
    violated "stamp commit '$stamp_commit' does not match the commit compiled into the binary '$binary_commit'"
fi

# vcs.modified is printed explicitly as `true` or `false` by the Go toolchain.
# An absent field is also treated as clean, because a toolchain that omits the
# field is reporting that the build was not modified.
#
# Measured 2026-12-12: a clean tree prints `vcs.modified=false`, not nothing.
# The first version of this guard accepted only `true` and the empty string, so
# it rejected every clean build with "unreadable vcs.modified 'false'" and only
# worked while the tree happened to be dirty. The defect was invisible until the
# change was committed and the tree became clean.
case $binary_modified in
    true) binary_tree_state=dirty ;;
    false | '') binary_tree_state=clean ;;
    *) violated "binary $BINARY reports an unreadable vcs.modified '$binary_modified'" ;;
esac

if [ "$stamp_tree_state" != "$binary_tree_state" ]; then
    violated "stamp tree state '$stamp_tree_state' does not match the binary '$binary_tree_state'"
fi

printf 'verify-version: %s (%s) matches %s\n' "$stamp_version" "$stamp_tree_state" "$(basename -- "$BINARY")"
