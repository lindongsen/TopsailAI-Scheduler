#!/usr/bin/env bash
# Executable tests for the scheduler version contract.
#
# Every check runs a real command and asserts its exit code and output. Nothing
# here greps the Makefile for a string: a grep proves the text exists, not that
# the behaviour does, and the two diverge exactly when a recipe is broken.
#
# The suite is safe to run at any time. It never creates a tag, never pushes,
# never runs `make release`, and never restarts a service. The release path is
# exercised through its rehearsal mode and through `make -n`, which is the only
# way to prove a dry run is safe without performing the irreversible step.
#
# Usage:
#   tests/version/run.sh
#
# Environment:
#   GUARD  path to the guard under test. Defaults to scripts/verify-version.sh.
#          The negative test points this at a deliberately wrong-shaped guard to
#          prove the suite fails when the guard is broken.

set -u

SUITE_NAME="version contract"
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${PROJECT_ROOT}/../.." && pwd)"

# shellcheck source=tests/version/lib.sh
. "${TEST_DIR}/lib.sh"

VERSION_SH="${PROJECT_ROOT}/scripts/version.sh"
GUARD="${GUARD:-${PROJECT_ROOT}/scripts/verify-version.sh}"
RELEASE_CHECK="${PROJECT_ROOT}/scripts/release-check.sh"
RELEASE_SH="${PROJECT_ROOT}/scripts/release.sh"
STAMP="${PROJECT_ROOT}/bin/topsailai_scheduler.version"
BINARY="${PROJECT_ROOT}/bin/topsailai_scheduler"

# WORK is the scratch folder for this run. It lives under the repository's .tmp
# so nothing is written into the source tree, and it is removed on exit.
WORK="${REPO_ROOT}/.tmp/version-tests"
rm -rf "${WORK}"
mkdir -p "${WORK}"
trap 'rm -rf "${WORK}"' EXIT

# tag_count reports how many tags the repository has. It is used to prove a dry
# run created none.
tag_count() {
	git -C "${REPO_ROOT}" tag -l | wc -l | tr -d ' '
}

# remote_tag_count prints how many v* tags the remote holds.
#
# The rehearsal's push-safety check compares this before and after, so it must
# count the same thing both times. A repository with no remote, or an unreachable
# one, prints 0 for both calls, which is the same answer a repository with no
# matching tag gives.
remote_tag_count() {
	git -C "${REPO_ROOT}" ls-remote --tags origin 'refs/tags/v*' 2>/dev/null |
		wc -l | tr -d ' '
}

# check_derivation verifies the version arithmetic against the repository.
check_derivation() {
	printf '\n[derivation]\n'

	base="$(sh "${VERSION_SH}" base)"
	assert_equals "$(tr -d "[:space:]" < "${REPO_ROOT}/VERSION")" "${base}" "VERSION holds the bare upstream version"

	commit="$(sh "${VERSION_SH}" commit)"
	head="$(git -C "${REPO_ROOT}" rev-parse HEAD)"
	assert_equals "${head}" "${commit}" "commit is the repository HEAD"

	short="$(sh "${VERSION_SH}" commit-short)"
	assert_equals "$(git -C "${REPO_ROOT}" rev-parse --short HEAD)" "${short}" "short commit is the abbreviated HEAD"

	commit_time="$(sh "${VERSION_SH}" commit-time)"
	assert_matches '^[0-9]{14}$' "${commit_time}" "commit time is YYYYMMDDHHMMSS"

	dev="$(sh "${VERSION_SH}" dev)"
	assert_equals "${base}-0.dev${commit_time}.${short}" "${dev}" "development version is <VERSION>-0.dev<time>.<commit>"
	# The development version must never look like a release. A release string
	# carries a bare revision, and a development build claiming one would be
	# indistinguishable from a published version.
	assert_not_matches '^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$' "${dev}" "development version is not a release string"

	release="$(sh "${VERSION_SH}" release)"
	assert_equals "${base}-1" "${release}" "release version defaults to revision 1"

	release2="$(sh "${VERSION_SH}" release 2)"
	assert_equals "${base}-2" "${release2}" "release version honours an explicit revision"

	# The revision must never appear in the development version, because a
	# development build that carries a revision claims a release that was never
	# made.
	assert_not_matches '-[0-9]+$' "${dev}" "development version carries no trailing revision"
}

# check_derivation_refuses_bad_input verifies the arithmetic rejects values that
# would produce an unusable version.
check_derivation_refuses_bad_input() {
	printf '\n[derivation refuses bad input]\n'

	sh "${VERSION_SH}" release 0 >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "revision 0 is refused"

	sh "${VERSION_SH}" release abc >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a non-numeric revision is refused"

	sh "${VERSION_SH}" release -1 >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a negative revision is refused"

	sh "${VERSION_SH}" nonsense >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "an unknown subcommand is refused"

	# A malformed VERSION must be rejected rather than becoming a tag. The check
	# runs against a copy so the real file is never touched.
	bad_root="${WORK}/bad-version"
	mkdir -p "${bad_root}/scripts"
	cp "${VERSION_SH}" "${bad_root}/scripts/version.sh"
	printf '1.2.3\n' >"${bad_root}/VERSION"
	sh "${bad_root}/scripts/version.sh" base >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a non-zero major version is refused"

	printf '0.1\n' >"${bad_root}/VERSION"
	sh "${bad_root}/scripts/version.sh" base >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a two-component version is refused"

	printf '0.1.0.4\n' >"${bad_root}/VERSION"
	sh "${bad_root}/scripts/version.sh" base >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a four-component version is refused"

	: >"${bad_root}/VERSION"
	sh "${bad_root}/scripts/version.sh" base >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "an empty VERSION is refused"
}

# check_stamp verifies the stamp describes the build beside it.
check_stamp() {
	printf '\n[build stamp]\n'

	if [ ! -f "${STAMP}" ]; then
		fail "the build stamp exists" "run make build first"
		return
	fi
	pass "the build stamp exists"

	stamp_version="$(sed -n 's/^version=//p' "${STAMP}")"
	expected="$(sh "${VERSION_SH}" dev)"
	assert_equals "${expected}" "${stamp_version}" "the stamp carries the development version"

	assert_equals "semver-dev" "$(sed -n 's/^scheme=//p' "${STAMP}")" "a plain build stamps the development scheme"

	# The stamp must have exactly one of each field. Two `version=` lines mean
	# the file was appended to instead of rewritten, and either value could be
	# the stale one.
	for field in version base_version scheme commit commit_short commit_time tree_state built_at; do
		count="$(grep -c "^${field}=" "${STAMP}")"
		assert_equals "1" "${count}" "the stamp has exactly one '${field}' field"
	done

	# The stamp's commit must be the commit the binary was built from, read from
	# the toolchain metadata rather than from the stamp.
	binary_commit="$(go version -m "${BINARY}" 2>/dev/null | sed -n 's/.*vcs\.revision=//p' | head -1)"
	assert_equals "$(sed -n 's/^commit=//p' "${STAMP}")" "${binary_commit}" "the stamp commit matches the commit compiled into the binary"
}

# check_guard_accepts_a_good_build verifies the guard passes on the real build.
check_guard_accepts_a_good_build() {
	printf '\n[guard accepts a matching build]\n'

	sh "${GUARD}" >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "the guard accepts the build it just verified"
	assert_contains "$(cat "${WORK}/out")" "matches" "the guard reports what it matched"
}

# check_guard_refuses_a_wrong_version verifies a stamp claiming another version
# is refused. The stamp is copied and edited, so the real build is untouched.
check_guard_refuses_a_wrong_version() {
	printf '\n[guard refuses a wrong version]\n'

	wrong="${WORK}/wrong-version.version"
	sed 's/^version=.*/version=0.1.0-0.dev19700101000000.deadbee/' "${STAMP}" >"${wrong}"
	sh "${GUARD}" --stamp "${wrong}" >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a stamp with a wrong version is refused"
	assert_contains "$(cat "${WORK}/out")" "does not match the contract" "the refusal names the version contract"
}

# check_guard_refuses_a_wrong_commit verifies a stamp describing another commit
# is refused. This is the check that catches a stale stamp beside a fresh binary.
check_guard_refuses_a_wrong_commit() {
	printf '\n[guard refuses a wrong commit]\n'

	wrong="${WORK}/wrong-commit.version"
	sed 's/^commit=.*/commit=0000000000000000000000000000000000000000/' "${STAMP}" >"${wrong}"
	sh "${GUARD}" --stamp "${wrong}" >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a stamp with a wrong commit is refused"
	assert_contains "$(cat "${WORK}/out")" "does not match the commit compiled into the binary" "the refusal names the compiled commit"
}

# check_guard_refuses_a_wrong_tree_state verifies a stamp claiming a clean tree
# for a dirty build is refused. A dirty binary contains code that is not in HEAD,
# and reporting the bare commit would point an investigation at the wrong source.
check_guard_refuses_a_wrong_tree_state() {
	printf '\n[guard refuses a wrong tree state]\n'

	actual="$(sed -n 's/^tree_state=//p' "${STAMP}")"
	if [ "${actual}" = "dirty" ]; then
		other="clean"
	else
		other="dirty"
	fi
	wrong="${WORK}/wrong-tree.version"
	sed "s/^tree_state=.*/tree_state=${other}/" "${STAMP}" >"${wrong}"
	sh "${GUARD}" --stamp "${wrong}" >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a stamp with a wrong tree state is refused"
	assert_contains "$(cat "${WORK}/out")" "does not match the binary" "the refusal names the tree state"
}

# check_guard_refuses_a_duplicate_field verifies a stamp with two version lines
# is refused rather than silently resolved.
check_guard_refuses_a_duplicate_field() {
	printf '\n[guard refuses a duplicate field]\n'

	wrong="${WORK}/duplicate.version"
	cp "${STAMP}" "${wrong}"
	printf 'version=0.1.0-0.dev19700101000000.deadbee\n' >>"${wrong}"
	sh "${GUARD}" --stamp "${wrong}" >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "a stamp with two version fields is refused"
	assert_contains "$(cat "${WORK}/out")" "must have exactly one" "the refusal names the duplicate field"
}

# check_guard_refuses_a_missing_stamp verifies a missing input is reported as
# "could not check" rather than "checked and fine".
check_guard_refuses_a_missing_stamp() {
	printf '\n[guard refuses a missing stamp]\n'

	sh "${GUARD}" --stamp "${WORK}/does-not-exist.version" >"${WORK}/out" 2>&1
	assert_exit 2 "$?" "a missing stamp exits 2, not 0"
	assert_contains "$(cat "${WORK}/out")" "run make build first" "the refusal says how to fix it"
}

# check_guard_refuses_a_missing_binary verifies the same for a missing binary.
check_guard_refuses_a_missing_binary() {
	printf '\n[guard refuses a missing binary]\n'

	sh "${GUARD}" --binary "${WORK}/does-not-exist" >"${WORK}/out" 2>&1
	assert_exit 2 "$?" "a missing binary exits 2, not 0"
}

# check_release_dry_run_is_safe verifies the rehearsal creates no tag and pushes
# nothing, and that `make -n release` executes nothing.
#
# Two different proofs are needed, because the real tree is dirty while this
# change is uncommitted and the gate correctly refuses before printing a plan:
#
#   1. In the real repository, `make -n release` must print one line and execute
#      nothing, and the rehearsal must refuse without creating a tag.
#
#   2. In a clean throwaway repository, the rehearsal must reach its plan and
#      print the exact commands, still without creating a tag. Without this the
#      plan-printing path would never be executed by any test.
check_release_dry_run_is_safe() {
	printf '\n[release rehearsal is safe]\n'

	before="$(tag_count)"

	# `make -n` must print one line and execute nothing. A recipe containing
	# `$(MAKE)` would execute even under -n, which is the accident this design
	# avoids.
	#
	# MAKELEVEL and MAKEFLAGS are cleared for the nested make. When this suite is
	# started by `make test-version`, the outer make exports MAKELEVEL=1, and a
	# make at level 1 or deeper prints "Entering directory" and "Leaving
	# directory" around the recipe by default. Those lines come from the outer
	# invocation, not from the recipe, so counting them would measure the
	# caller's make level instead of the release target. Measured 2026-12-12:
	# the assertion passed standalone and failed under `make test-version` with
	# "expected [1], got [3]" for exactly this reason. Clearing MAKEFLAGS alone
	# was not enough, because the directory lines are triggered by MAKELEVEL.
	(cd "${PROJECT_ROOT}" && env -u MAKELEVEL -u MAKEFLAGS make -n release) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "make -n release exits 0"
	assert_equals "1" "$(grep -c . "${WORK}/out")" "make -n release prints exactly one line"
	assert_contains "$(cat "${WORK}/out")" "scripts/release.sh" "make -n release prints the script it would run"

	after="$(tag_count)"
	assert_equals "${before}" "${after}" "make -n release creates no tag"

	# The rehearsal in the real tree. It must never create a tag, whatever else
	# it decides.
	#
	# The remote tag count is captured before the rehearsal and compared after it,
	# rather than requiring the remote to hold no tag at all.
	#
	# Measured 2026-12-14: this assertion required the remote tag count to be 0,
	# which passed only while the project had never released. After v0.1.0 was
	# published the count became 2 (the annotated tag object and its peeled
	# commit), so the suite failed on a repository that was behaving correctly.
	# A test that forbids a released project from having a release is testing the
	# wrong fact.
	remote_before="$(remote_tag_count)"
	(cd "${PROJECT_ROOT}" && env -u MAKELEVEL -u MAKEFLAGS make release-dry-run) >"${WORK}/out" 2>&1
	dry_exit=$?
	after_dry="$(tag_count)"
	assert_equals "${before}" "${after_dry}" "make release-dry-run creates no tag"

	# The rehearsal must not have pushed. A push would leave a NEW remote tag.
	remote_after="$(remote_tag_count)"
	assert_equals "${remote_before}" "${remote_after}" \
		"the rehearsal pushed no tag to origin"

	# While this change is uncommitted the gate must refuse, and the refusal must
	# name the reason. A rehearsal that silently proceeded on a dirty tree would
	# be rehearsing a release that cannot happen.
	if [ "${dry_exit}" -ne 0 ]; then
		assert_contains "$(cat "${WORK}/out")" "dirty" "a refused rehearsal names the dirty tree"
	else
		pass "the tree is clean, so the rehearsal reached its plan"
	fi

	check_rehearsal_plan_in_clean_repository
}

# check_rehearsal_plan_in_clean_repository proves the plan-printing path in a
# clean repository, where the gate passes.
#
# The throwaway repository holds only VERSION and scripts/, because that is all
# the rehearsal reads. It has no remote, so the remote-tag check finds nothing
# and passes, which is the same answer a repository with no matching tag gives.
check_rehearsal_plan_in_clean_repository() {
	printf '\n[rehearsal plan in a clean repository]\n'

	clean="${WORK}/clean-repo"
	mkdir -p "${clean}/scripts"
	cp "${PROJECT_ROOT}/VERSION" "${clean}/VERSION"
	cp "${PROJECT_ROOT}"/scripts/*.sh "${clean}/scripts/"

	git -C "${clean}" init -q
	git -C "${clean}" config user.email "test@example.invalid"
	git -C "${clean}" config user.name "version contract test"
	git -C "${clean}" add VERSION scripts
	git -C "${clean}" commit -q -m "test fixture"

	clean_tags_before="$(git -C "${clean}" tag -l | wc -l | tr -d ' ')"

	sh "${clean}/scripts/release.sh" --dry-run >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "the rehearsal succeeds in a clean repository"

	output="$(cat "${WORK}/out")"
	assert_contains "${output}" "rehearsal complete" "the rehearsal reports that it stopped"
	assert_contains "${output}" "no tag was created" "the rehearsal states that no tag was created"
	assert_contains "${output}" "would run: git tag -a v$(sh "${VERSION_SH}" base)" "the rehearsal prints the tag it would create"
	assert_contains "${output}" "would run: git push origin v$(sh "${VERSION_SH}" base)" "the rehearsal prints the push it would make"
	assert_contains "${output}" "_RELEASE_SCHEME=semver-release" "the rehearsal prints the private release channel"

	clean_tags_after="$(git -C "${clean}" tag -l | wc -l | tr -d ' ')"
	assert_equals "${clean_tags_before}" "${clean_tags_after}" "the rehearsal created no tag in the clean repository"

	# The rehearsal must not have built anything either: a build would leave a
	# binary and a stamp behind, which is the first irreversible-ish step.
	if [ -e "${clean}/bin" ]; then
		fail "the rehearsal builds nothing" "a bin/ folder appeared"
	else
		pass "the rehearsal builds nothing"
	fi
}

# check_guard_accepts_a_clean_tree proves the guard accepts a build made from a
# committed, unmodified tree.
#
# This case is separate from every other guard check because it is the one that
# a dirty working tree hides. Measured 2026-12-12: the guard accepted only
# `vcs.modified=true` and an absent field, so it rejected every clean build with
# "unreadable vcs.modified 'false'". The whole suite passed while the change was
# uncommitted, because the tree was dirty and the binary therefore reported
# `true`; the defect appeared only after the commit, when the tree became clean.
# A suite that never builds from a clean tree cannot see that class of bug.
#
# The fixture is a throwaway repository holding VERSION, scripts/ and a minimal
# Go module, so the build needs no dependency and no network.
check_guard_accepts_a_clean_tree() {
	printf '\n[guard accepts a clean tree]\n'

	clean="${WORK}/clean-build"
	mkdir -p "${clean}/scripts" "${clean}/src/main"
	cp "${PROJECT_ROOT}/VERSION" "${clean}/VERSION"
	cp "${PROJECT_ROOT}"/scripts/*.sh "${clean}/scripts/"
	# bin/ must be ignored exactly as the real project ignores it. Without this
	# the fixture's own build output makes the tree dirty, the stamp records
	# `dirty`, the binary reports `clean`, and the guard fails for a reason that
	# has nothing to do with the code under test. Measured 2026-12-12: the first
	# version of this fixture omitted the ignore file and failed with "stamp tree
	# state 'dirty' does not match the binary 'clean'".
	printf '/bin/\n' >"${clean}/.gitignore"
	printf 'module cleanbuild\n\ngo 1.21\n' >"${clean}/go.mod"
	# The entry point is a `main` package directory, matching the real project,
	# where the build runs `go build ./main`. A bare main.go in src/ fails with
	# "stat .../src/main: directory not found".
	printf 'package main\n\nfunc main() {}\n' >"${clean}/src/main/main.go"

	git -C "${clean}" init -q
	git -C "${clean}" config user.email "test@example.invalid"
	git -C "${clean}" config user.name "version contract test"
	git -C "${clean}" add VERSION scripts go.mod src .gitignore
	git -C "${clean}" commit -q -m "test fixture"

	# The tree must be clean for this check to mean anything. If the fixture
	# itself were dirty the binary would report `true` and the clean path would
	# go untested again.
	if [ -n "$(git -C "${clean}" status --porcelain)" ]; then
		fail "the clean fixture is clean" "the fixture repository is dirty"
		return
	fi
	pass "the clean fixture is clean"

	mkdir -p "${clean}/bin"
	(cd "${clean}/src" && go build -o ../bin/topsailai_scheduler ./main) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "the clean fixture builds"

	# The stamp is written by the same script the Makefile uses, so the test
	# exercises the real writer rather than a hand-made file.
	sh "${clean}/scripts/version.sh" stamp "${clean}/bin/topsailai_scheduler.version" \
		semver-dev "$(sh "${clean}/scripts/version.sh" dev)" >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "the clean fixture writes a stamp"

	sh "${clean}/scripts/verify-version.sh" >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "the guard accepts a build from a clean tree"

	output="$(cat "${WORK}/out")"
	assert_contains "${output}" "(clean)" "the guard reports the tree as clean"
	assert_contains "${output}" "matches topsailai_scheduler" "the guard names the binary it checked"
}

# check_release_check_refuses_a_dirty_tree verifies the gate refuses to release
# uncommitted work, because the tag would point at a commit without it.
check_release_check_refuses_a_dirty_tree() {
	printf '\n[release gate refuses a dirty tree]\n'

	if [ -z "$(git -C "${REPO_ROOT}" status --porcelain)" ]; then
		pass "the tree is clean, so the dirty-tree refusal is not exercised here"
		return
	fi

	sh "${RELEASE_CHECK}" >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "the gate refuses a dirty tree"
	assert_contains "$(cat "${WORK}/out")" "working tree is dirty" "the refusal names the dirty tree"
}

# check_release_check_refuses_a_bad_revision verifies the gate validates the
# revision before reading anything else.
check_release_check_refuses_a_bad_revision() {
	printf '\n[release gate refuses a bad revision]\n'

	sh "${RELEASE_CHECK}" 0 >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "the gate refuses revision 0"

	sh "${RELEASE_CHECK}" abc >"${WORK}/out" 2>&1
	assert_exit 1 "$?" "the gate refuses a non-numeric revision"
}

# check_override_lock verifies a caller cannot turn a development build into a
# release by passing the public variables.
check_override_lock() {
	printf '\n[override lock]\n'

	# The public names are locked with `override`, so a command-line assignment
	# is ignored. The build must still produce the development version.
	(cd "${PROJECT_ROOT}" && make build VERSION_SCHEME=semver-release EXPECTED_VERSION=0.1.0-1) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "a build with a release argument still succeeds"

	scheme="$(sed -n 's/^scheme=//p' "${STAMP}")"
	assert_equals "semver-dev" "${scheme}" "the stamp still records the development scheme"

	version="$(sed -n 's/^version=//p' "${STAMP}")"
	assert_equals "$(sh "${VERSION_SH}" dev)" "${version}" "the stamp still records the development version"
	assert_not_matches '^[0-9]+\.[0-9]+\.[0-9]+-[0-9]+$' "${version}" "the stamp is not a release string"
}

# check_clean_removes_the_stamp verifies a stale stamp cannot outlive its binary.
#
# The recipe is executed against a scratch tree, never against the project. The
# first version ran `make clean` in PROJECT_ROOT, which deleted the real binary,
# the real stamp and build/output/ — including a release package that had already
# been archived. A suite that destroys the artifact it is testing cannot be run
# twice: the second run reported 15 failures that described the suite's own
# damage rather than a defect in the product.
#
# The recipe is still the real one. `make -f <project Makefile>` reads the same
# clean target, and BIN, STAMP and DEB_OUTPUT_DIR are redirected into the scratch
# folder. COVERPROFILE is relative, so it lands in the scratch folder because
# that is the working directory. Nothing in the project is touched, which the
# final assertion proves rather than assumes.
check_clean_removes_the_stamp() {
	printf '\n[clean removes the stamp]\n'

	# The dry run names the files the recipe would delete. It proves the target
	# points at the project's own binary and stamp without deleting them.
	(cd "${PROJECT_ROOT}" && make -n clean) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "make -n clean exits 0"
	assert_contains "$(cat "${WORK}/out")" "bin/topsailai_scheduler" "the clean recipe names the binary"
	assert_contains "$(cat "${WORK}/out")" "bin/topsailai_scheduler.version" "the clean recipe names the stamp"

	# The scratch tree holds one file at each path the recipe deletes, so a
	# recipe that silently stopped deleting something is caught.
	scratch="${WORK}/clean-scratch"
	rm -rf "${scratch}"
	mkdir -p "${scratch}/bin" "${scratch}/.tmp" "${scratch}/output"
	: >"${scratch}/bin/topsailai_scheduler"
	: >"${scratch}/bin/topsailai_scheduler.version"
	: >"${scratch}/.tmp/coverage.out"
	: >"${scratch}/output/topsailai-scheduler.deb"

	(cd "${scratch}" && make -f "${PROJECT_ROOT}/Makefile" clean \
		BIN="${scratch}/bin/topsailai_scheduler" \
		STAMP="${scratch}/bin/topsailai_scheduler.version" \
		DEB_OUTPUT_DIR="${scratch}/output") >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "make clean succeeds"

	if [ -e "${scratch}/bin/topsailai_scheduler.version" ]; then
		fail "make clean removes the stamp" "the stamp survived"
	else
		pass "make clean removes the stamp"
	fi
	if [ -e "${scratch}/bin/topsailai_scheduler" ]; then
		fail "make clean removes the binary" "the binary survived"
	else
		pass "make clean removes the binary"
	fi
	if [ -e "${scratch}/.tmp/coverage.out" ]; then
		fail "make clean removes the coverage profile" "the profile survived"
	else
		pass "make clean removes the coverage profile"
	fi
	if [ -e "${scratch}/output/topsailai-scheduler.deb" ]; then
		fail "make clean removes the package output" "the package survived"
	else
		pass "make clean removes the package output"
	fi

	# A guard run against the cleaned tree must report "could not check" rather
	# than passing, because there is nothing to check.
	sh "${GUARD}" \
		--binary "${scratch}/bin/topsailai_scheduler" \
		--stamp "${scratch}/bin/topsailai_scheduler.version" >"${WORK}/out" 2>&1
	assert_exit 2 "$?" "the guard exits 2 after clean, not 0"

	# The project's own build must be exactly as it was found. This is the
	# assertion that would have caught the original defect: the suite deleted the
	# binary it had just verified, and nothing noticed.
	if [ -e "${BINARY}" ] && [ -e "${STAMP}" ]; then
		pass "the clean check left the project's build in place"
	else
		fail "the clean check left the project's build in place" "the suite deleted the build it was testing"
	fi
}
# check_version_layout verifies the repository is the release unit.
#
# The real VERSION lives at the repository root, and the project folder's VERSION
# is a relative symlink to it. A copy would be a second source of truth that
# diverges silently, and an absolute symlink would break in every other checkout.
check_version_layout() {
	printf '\n[version layout]\n'

	repo_version="${REPO_ROOT}/VERSION"
	project_version="${PROJECT_ROOT}/VERSION"

	if [ -f "${repo_version}" ] && [ ! -L "${repo_version}" ]; then
		pass "the real VERSION is a regular file at the repository root"
	else
		fail "the real VERSION is a regular file at the repository root" "missing or not a regular file: ${repo_version}"
	fi

	if [ -L "${project_version}" ]; then
		pass "the project folder's VERSION is a symlink"
	else
		fail "the project folder's VERSION is a symlink" "it is not a symlink: ${project_version}"
	fi

	# The link target must be relative. An absolute target names one checkout on
	# one machine and breaks everywhere else, which is the same defect as a
	# hardcoded path.
	target="$(readlink "${project_version}" 2>/dev/null || true)"
	assert_equals "../../VERSION" "${target}" "the symlink target is relative"

	# Both paths must resolve to the same bytes, so there is one fact in one file.
	assert_equals "$(cat "${repo_version}")" "$(cat "${project_version}")" "the symlink resolves to the root VERSION content"

	# The derivation must read through the symlink, which is what makes the move
	# safe for every caller that still names the project folder.
	assert_equals "$(tr -d "[:space:]" < "${repo_version}")" "$(sh "${VERSION_SH}" base)" "version.sh reads the version through the symlink"

	# The release gate reads VERSION from HEAD. `HEAD:VERSION` is repository-root
	# relative and returns the real blob; `HEAD:./VERSION` returns the symlink's
	# target text. Measured 2026-12-13: the latter printed `../../VERSION`, which
	# would have made the gate compare the link text against `0.1.0` and refuse
	# every release with a misleading message.
	#
	# The invariant asserted here holds in both states of the tree. Before the
	# root VERSION is committed, `HEAD:VERSION` is legitimately empty and the gate
	# must refuse; after the commit it must be `0.1.0`. What must never happen is
	# the link text, so that is the assertion that carries the meaning.
	committed="$(git -C "${REPO_ROOT}" show HEAD:VERSION 2>/dev/null | tr -d '[:space:]')"
	assert_not_matches '^\.\./' "${committed}" "HEAD:VERSION never returns the symlink target text"

	if git -C "${REPO_ROOT}" cat-file -e "HEAD:VERSION" 2>/dev/null; then
		assert_equals "$(sh "${VERSION_SH}" base)" "${committed}" "HEAD:VERSION returns the committed version"
	else
		# Not committed yet: the gate must refuse rather than compare against an
		# empty string and pass. This is the fail-closed behaviour, not a skip.
		sh "${RELEASE_CHECK}" >"${WORK}/out" 2>&1
		assert_exit 1 "$?" "the release gate refuses while the root VERSION is uncommitted"

		# The gate checks the dirty tree before it reads VERSION, so the message
		# naming the missing VERSION is only reachable on a clean tree. Asserting
		# it unconditionally would fail for a reason unrelated to the layout.
		if [ -z "$(git -C "${REPO_ROOT}" status --porcelain)" ]; then
			assert_contains "$(cat "${WORK}/out")" "HEAD does not contain VERSION" "the refusal names the missing committed VERSION"
		else
			pass "the tree is dirty, so the gate refuses before reading VERSION"
		fi
	fi
}

# check_root_makefile_forwards verifies the repository-root Makefile forwards to
# the project Makefile without becoming a second build system.
#
# The forwarding is proven by behaviour, not by grepping for a string: a grep
# proves the text exists, not that the goal reaches the project.
check_root_makefile_forwards() {
	printf '\n[root Makefile forwards]\n'

	root_makefile="${REPO_ROOT}/Makefile"
	if [ -f "${root_makefile}" ]; then
		pass "the repository root has a Makefile"
	else
		fail "the repository root has a Makefile" "missing: ${root_makefile}"
		return
	fi

	# `make -n` must reach the project's recipe and print it. The sub-make
	# inherits -n through MAKEFLAGS, so the recipe is printed and not run.
	(cd "${REPO_ROOT}" && env -u MAKELEVEL -u MAKEFLAGS make -n build) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "make -n build at the root exits 0"
	assert_contains "$(cat "${WORK}/out")" "go build -ldflags" "the root forwards the build recipe"
	assert_contains "$(cat "${WORK}/out")" "-o ../bin/topsailai_scheduler ./main" "the forwarded recipe names the output and the entry point"
	# The injection must survive the forward. A root Makefile that forwarded the
	# build without the -ldflags list would produce a binary reporting
	# 0.0.0-unpackaged, and the version output would silently regress while every
	# other check still passed.
	assert_contains "$(cat "${WORK}/out")" "-X main.version=$(sh "${VERSION_SH}" base)" "the forwarded recipe injects the base version"

	# A dry run must not build. The stamp's mtime is the witness: a real build
	# rewrites it, a dry run leaves it alone.
	if [ -f "${STAMP}" ]; then
		before="$(stat -c %Y "${STAMP}" 2>/dev/null || stat -f %m "${STAMP}")"
		(cd "${REPO_ROOT}" && env -u MAKELEVEL -u MAKEFLAGS make -n build) >"${WORK}/out" 2>&1
		after="$(stat -c %Y "${STAMP}" 2>/dev/null || stat -f %m "${STAMP}")"
		assert_equals "${before}" "${after}" "make -n build at the root rewrites no stamp"
	else
		fail "the stamp exists for the dry-run check" "run make build first"
	fi

	# A command-line variable must reach the project Makefile, because the
	# release chain passes REVISION that way.
	(cd "${REPO_ROOT}" && env -u MAKELEVEL -u MAKEFLAGS make -n release-check REVISION=2) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "make -n release-check at the root exits 0"
	assert_contains "$(cat "${WORK}/out")" "scripts/release-check.sh 2" "a command-line variable reaches the project recipe"

	# The release goal must stay a dry run at the root as well. A recipe line
	# containing $(MAKE) executes even under -n, so this is the check that proves
	# the forwarder did not turn a rehearsal into a release.
	before_tags="$(tag_count)"
	(cd "${REPO_ROOT}" && env -u MAKELEVEL -u MAKEFLAGS make -n release) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "make -n release at the root exits 0"
	assert_equals "${before_tags}" "$(tag_count)" "make -n release at the root creates no tag"
}

# check_version_output verifies the binary answers -v and --version with the
# shape the contract requires.
#
# Every assertion runs the real binary. A grep of version.go would prove the
# text exists, not that the dispatch reaches it, and the two diverge exactly when
# the dispatch is placed after the subcommand switch.
check_version_output() {
	printf '\n[version output]\n'

	if [ ! -x "${BINARY}" ]; then
		fail "the binary exists for the version-output checks" "run make build first"
		return
	fi

	# The first line carries the component name and the version, because the two
	# most common machine uses are head -1 and awk 'NR==1{print $2}'.
	first_line="$("${BINARY}" --version | head -1)"
	assert_equals "topsailai_scheduler $(sh "${VERSION_SH}" base)" "${first_line}" "the first line is the component and the base version"
	assert_equals "$(sh "${VERSION_SH}" base)" "$("${BINARY}" --version | awk 'NR==1{print $2}')" "the second field of the first line is the version"

	# -v and --version must answer identically, so one inspection script parses
	# every spelling.
	assert_equals "$("${BINARY}" --version)" "$("${BINARY}" -v)" "-v and --version answer identically"

	# The version is the BASE product version, never the development or release
	# string. A binary claiming 0.1.0-0.dev... would be claiming a version that
	# was never released.
	version_field="$("${BINARY}" --version --json | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')"
	assert_equals "$(sh "${VERSION_SH}" base)" "${version_field}" "the reported version is the base version, not a development string"
	assert_not_matches '^[0-9]+\.[0-9]+\.[0-9]+-' "${version_field}" "the reported version carries no revision or dev suffix"

	# Every key the contract names must be present and the object must parse.
	json="$("${BINARY}" --version --json)"
	for key in component version commit treeState buildDate toolchain compiler os arch; do
		assert_contains "${json}" "\"${key}\":" "the JSON answer carries the ${key} key"
	done
	assert_equals "1" "$(printf '%s\n' "${json}" | wc -l | tr -d ' ')" "the JSON answer is one line"

	# The commit must be the full 40-character hash, so `git cat-file -t` accepts
	# it without string surgery.
	commit_field="$("${BINARY}" --version --json | sed -n 's/.*"commit":"\([^"]*\)".*/\1/p')"
	assert_matches '^[0-9a-f]{40}$' "${commit_field}" "the reported commit is a full 40-character hash"

	# The toolchain never repeats the platform in JSON; os and arch are separate
	# keys, so the platform belongs only in the human-readable line.
	toolchain_field="$("${BINARY}" --version --json | sed -n 's/.*"toolchain":"\([^"]*\)".*/\1/p')"
	assert_not_matches ' ' "${toolchain_field}" "the JSON toolchain carries no platform"
	assert_contains "$("${BINARY}" --version)" "linux/amd64" "the human-readable toolchain line carries the platform"

	# Output discipline: stdout only, exit 0, not one byte on stderr, no colour.
	assert_equals "0" "$("${BINARY}" --version 2>&1 >/dev/null | wc -c | tr -d ' ')" "nothing reaches stderr"
	"${BINARY}" --version >/dev/null 2>&1
	assert_exit 0 "$?" "the version query exits 0"
	assert_not_matches $'\033' "$("${BINARY}" --version)" "the answer carries no escape sequence"

	# Rule 2: the request survives a positional argument. Go's flag package stops
	# parsing at the first positional argument, so a flag-set-based dispatch would
	# answer a status query here instead.
	assert_equals "${first_line}" "$("${BINARY}" status -v | head -1)" "the request survives a positional argument"
	assert_equals "${first_line}" "$("${BINARY}" check some/task -v | head -1)" "the request survives a positional argument after check"

	# Rule 3: a -v used as another option's value is not a version request.
	# --tasks-root -v names a folder, so the answer must be a check report.
	value_output="$("${BINARY}" check --tasks-root -v 2>&1)"
	assert_not_matches '^topsailai_scheduler ' "${value_output}" "a -v used as an option value is not a version request"
	assert_contains "${value_output}" "tasks root:" "the option value is read as the tasks folder"

	# Rule 4: the -- terminator and an explicit --json=false.
	assert_not_matches '^topsailai_scheduler ' "$("${BINARY}" check -- -v 2>&1)" "a -v after -- is positional, not a version request"
	assert_equals "${first_line}" "$("${BINARY}" --version --json=false | head -1)" "--json=false keeps the human-readable layout"

	# An uninjected build must not claim a release. This is the check that proves
	# the absent values are deliberate rather than empty strings.
	uninjected="${WORK}/uninjected"
	(cd "${PROJECT_ROOT}/src" && go build -o "${uninjected}" ./main) >"${WORK}/out" 2>&1
	assert_exit 0 "$?" "an uninjected build compiles"
	assert_equals "topsailai_scheduler 0.0.0-unpackaged" "$("${uninjected}" --version | head -1)" "an uninjected build reports the absent version"
	assert_equals "unknown" "$("${uninjected}" --version | sed -n 's/^  commit: *//p')" "an uninjected build reports an unknown commit"
}

main() {
	printf 'version contract tests\n'
	printf 'project: %s\n' "${PROJECT_ROOT}"
	printf 'guard:   %s\n' "${GUARD}"

	check_derivation
	check_derivation_refuses_bad_input
	check_stamp
	check_guard_accepts_a_good_build
	check_guard_refuses_a_wrong_version
	check_guard_refuses_a_wrong_commit
	check_guard_refuses_a_wrong_tree_state
	check_guard_refuses_a_duplicate_field
	check_guard_refuses_a_missing_stamp
	check_guard_refuses_a_missing_binary
	check_guard_accepts_a_clean_tree
	check_release_dry_run_is_safe
	check_release_check_refuses_a_dirty_tree
	check_release_check_refuses_a_bad_revision
	check_override_lock
	check_clean_removes_the_stamp
	check_version_layout
	check_version_output
	check_root_makefile_forwards

	summary
}

main "$@"
