#!/bin/sh
# Build, verify, tag and push one authorised release, as one command.
#
# This is a script rather than a recipe body for one measured reason: make
# executes a recipe line that contains `$(MAKE)` even under `-n`, so a dry run
# of a release target written that way creates and pushes the tag it was only
# meant to preview. TopsailAI-Agent-Cluster hit that accident for real. Keeping
# the chain in a script means `make -n release` prints one line and executes
# nothing, and the rehearsal is an explicit flag instead of an accident.
#
# Running this script is the human approval. It cannot verify who ran it, so it
# makes that one act sufficient instead of demanding a second confirmation. A
# release that needs the operator to remember a follow-up command is a release
# that will be half-done, so the tag is created here rather than printed as a
# next step.
#
# The revision is a Debian packaging revision, not a build number: 0.x.y-1 is
# the first packaging of upstream 0.x.y, and -2 means the same upstream version
# was repackaged because the packaging itself was wrong. It resets to 1 whenever
# the upstream version changes, and it is recorded in the release stamp only,
# never in VERSION and never in the tag name.
#
# Usage:
#   scripts/release.sh [--dry-run] [revision]
#
# --dry-run performs every read-only check, prints the exact commands that would
# run, and stops before the first irreversible step. It proves the conditions
# hold and the version is right; it proves nothing about whether the build
# succeeds or the push is accepted.

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PROJECT_ROOT=$(CDPATH= cd -- "$script_dir/.." && pwd)
VERSION_SH="$script_dir/version.sh"
RELEASE_CHECK="$script_dir/release-check.sh"
VERIFY_VERSION="$script_dir/verify-version.sh"

DRY_RUN=0
REVISION=1

while [ $# -gt 0 ]; do
    case $1 in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h | --help)
            sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            REVISION=$1
            shift
            ;;
    esac
done

fail() {
    printf 'release: %s\n' "$*" >&2
    exit 1
}

# run executes a command, or prints it when rehearsing.
#
# The rehearsal prints the command with its arguments quoted, so the operator
# can copy it and see exactly what the real run would do.
run() {
    if [ "$DRY_RUN" = "1" ]; then
        printf 'release: would run: %s\n' "$*"
        return 0
    fi
    "$@"
}

# The gate runs first, in both modes. It is read-only, so a rehearsal proves the
# same conditions the real run would.
sh "$RELEASE_CHECK" "$REVISION" || exit 1

base_version=$(sh "$VERSION_SH" base)
release_version=$(sh "$VERSION_SH" release "$REVISION")
commit=$(sh "$VERSION_SH" commit)

printf 'release: releasing %s from commit %s\n' "$release_version" "$commit"
printf 'release: tag will be v%s\n' "$base_version"

if [ "$DRY_RUN" = "1" ]; then
    printf 'release: rehearsal only; nothing below this line is executed\n'
    printf 'release: would run: make clean\n'
    printf 'release: would run: make build _RELEASE_SCHEME=semver-release _RELEASE_EXPECTED=%s\n' "$release_version"
    printf 'release: would run: %s\n' "$VERIFY_VERSION"
    printf 'release: would run: make deb _RELEASE_SCHEME=semver-release _RELEASE_EXPECTED=%s REVISION=%s TOPSAILAI_CLI_DIR=\n' "$release_version" "$REVISION"
    printf 'release: would run: dpkg-deb -f <package> Version  (expect %s)\n' "$release_version"
    printf 'release: would run: git tag -a v%s -m release %s\n' "$base_version" "$base_version"
    printf 'release: would run: git push origin v%s\n' "$base_version"
    printf 'release: would run: git ls-remote --tags origin refs/tags/v%s^{}\n' "$base_version"
    printf 'release: rehearsal complete; no tag was created and nothing was pushed\n'
    exit 0
fi

# The build is cleaned first. A stale binary beside a fresh stamp is what the
# guard exists to catch, but leaving one there means the guard has to catch it
# instead of the build never producing it.
make -C "$PROJECT_ROOT" clean
# The release scheme and the release expectation are supplied here, and only
# here. The public VERSION_SCHEME and EXPECTED_VERSION are locked to the
# development values with `override`, so a development build cannot be turned
# into a release by a command-line argument.
make -C "$PROJECT_ROOT" build _RELEASE_SCHEME=semver-release _RELEASE_EXPECTED="$release_version"

# The artifact is verified before the tag is created, because a tag names a
# release and a release whose artifact disagrees with its own stamp cannot be
# rolled back to a single pair.
sh "$VERIFY_VERSION"

# The package is built and verified before the tag, for the same reason the
# binary is: a tag that names a release with no package, or with a package whose
# version disagrees with the stamp, is a release nobody can deploy. The scheme
# and the expectation are supplied here so the package is 0.x.y-<REVISION>
# rather than the development form.
#
# TOPSAILAI_CLI_DIR is passed EMPTY on purpose. A plain `make deb` bakes the
# build host's CLI folder, which is right for a package built for the host that
# runs it, but a release package is distributed to hosts this build has never
# seen. Baking one host's folder would ship a site value to every other host; the
# postinst would then probe it, find no CLI, and fall back with a warning. The
# empty value is the portable package: every install resolves the folder from the
# host it lands on. Passing the empty value explicitly is what distinguishes this
# from an absent one, which would bake the build host.
make -C "$PROJECT_ROOT" deb _RELEASE_SCHEME=semver-release _RELEASE_EXPECTED="$release_version" REVISION="$REVISION" TOPSAILAI_CLI_DIR=

# The package's own Version field is read back rather than trusted. The packager
# derives it from VERSION and REVISION, and a mismatch here means the release
# would publish a package that `dpkg -l` reports as something else.
package=$(ls "$PROJECT_ROOT"/build/output/*.deb 2>/dev/null | head -1)
[ -n "$package" ] || fail "no package was produced in build/output"
package_version=$(dpkg-deb -f "$package" Version 2>/dev/null)
[ -n "$package_version" ] || fail "cannot read Version from $package"
if [ "$package_version" != "$release_version" ]; then
    fail "package $package reports Version $package_version, not $release_version"
fi
printf 'release: package %s reports Version %s\n' "$(basename "$package")" "$package_version"

# Annotated, not lightweight: the release record then survives independently of
# the commit.
git -C "$PROJECT_ROOT" tag -a "v$base_version" -m "release $base_version"

# A local-only tag is invisible to CI and to every other checkout, so a command
# named release that leaves the tag local has not released anything.
git -C "$PROJECT_ROOT" push origin "v$base_version"

# Verify on the remote, not locally: a local tag proves nothing. The peeled ref
# is compared against HEAD, because a ref that merely exists may point at a
# different commit, for example a tag left by an earlier attempt.
remote_commit=$(git -C "$PROJECT_ROOT" ls-remote --tags origin "refs/tags/v$base_version^{}" 2>/dev/null | awk '{print $1}')
[ -n "$remote_commit" ] ||
    fail "tag v$base_version was created locally but is not visible on origin"

if [ "$remote_commit" != "$commit" ]; then
    fail "tag v$base_version on origin points at $remote_commit, not at HEAD $commit"
fi

printf 'release: verified on origin: tag v%s points at %s\n' "$base_version" "$remote_commit"
printf 'release: released %s\n' "$release_version"
printf 'release: note: this proves someone ran the command, not who approved it\n'
