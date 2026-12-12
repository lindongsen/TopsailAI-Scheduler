#!/usr/bin/env bash
# Negative verification: a wrong-shaped guard must make the suite fail.
#
# A test suite that passes against a broken guard proves nothing. This script
# builds deliberately wrong guards, runs the real suite against each one, and
# requires the suite to fail. If the suite still passes, the suite is the defect.
#
# The real guard is never modified. Each mutation is a copy under .tmp, and the
# suite is pointed at it through its GUARD variable.
#
# The mutations are the mistakes that actually matter:
#
#   self-proving  The guard derives the expected version from the stamp instead
#                 of from VERSION and the commit. This is the anti-pattern the
#                 contract names: the guard compares the artifact against the
#                 caller's own claim, so it can never detect a wrong version.
#
#   always-pass   The guard exits 0 unconditionally. This is the shape a guard
#                 takes when someone "fixes" a failing check by disabling it.
#
#   no-commit     The guard checks the version but not the commit, so a stale
#                 stamp beside a fresh binary passes. This is the exact defect
#                 measured on 2026-12-12, where the live service ran a binary
#                 built from a different commit than HEAD.
#
# Usage:
#   tests/version/negative.sh
#
# Exit 0 when every mutation makes the suite fail, which is the desired result.
# Exit 1 when any mutation still passes, which means the suite cannot detect it.

set -u

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${PROJECT_ROOT}/../.." && pwd)"

REAL_GUARD="${PROJECT_ROOT}/scripts/verify-version.sh"
SUITE="${TEST_DIR}/run.sh"

WORK="${REPO_ROOT}/.tmp/version-negative"
rm -rf "${WORK}"
mkdir -p "${WORK}"
trap 'rm -rf "${WORK}"' EXIT

PASSED=0
FAILED=0

pass() {
	printf '  ok   %s\n' "$1"
	PASSED=$((PASSED + 1))
}

fail() {
	printf '  FAIL %s\n' "$1" >&2
	if [ $# -gt 1 ]; then
		printf '       %s\n' "$2" >&2
	fi
	FAILED=$((FAILED + 1))
}

# run_suite_against runs the real suite with GUARD pointed at a mutated guard,
# and prints the suite's exit code.
#
# The suite is run in full rather than a single check, because the requirement is
# that the suite as a whole detects the defect. A suite that only fails when one
# specific check is invoked by hand is not a suite that protects anything.
run_suite_against() {
	guard=$1
	output=$2
	GUARD="${guard}" bash "${SUITE}" >"${output}" 2>&1
	printf '%s' "$?"
}

# expect_suite_fails asserts that a mutation made the suite fail, and that the
# failure is the guard check rather than an unrelated crash.
expect_suite_fails() {
	name=$1
	guard=$2
	output="${WORK}/${name}.out"

	exit_code="$(run_suite_against "${guard}" "${output}")"

	if [ "${exit_code}" -eq 0 ]; then
		fail "the suite fails against the '${name}' guard" "the suite exited 0, so it cannot detect this defect"
		return
	fi
	pass "the suite fails against the '${name}' guard (exit ${exit_code})"

	# The failure must be a guard assertion, not a crash before the guard checks
	# ran. A suite that dies early also exits non-zero, and that would be a false
	# pass for this test.
	if grep -Fq "FAIL" "${output}"; then
		pass "the '${name}' run reports at least one failed assertion"
	else
		fail "the '${name}' run reports a failed assertion" "the suite exited ${exit_code} without a FAIL line"
	fi

	# The guard section must have been reached, so the failure is about the guard
	# rather than about something earlier in the suite.
	if grep -Fq "[guard accepts a matching build]" "${output}"; then
		pass "the '${name}' run reached the guard checks"
	else
		fail "the '${name}' run reached the guard checks" "the guard section never ran"
	fi
}

# mutate_self_proving replaces the derived expectation with the stamp's own
# value, which is the self-proving shape the contract forbids.
mutate_self_proving() {
	target="${WORK}/guard-self-proving.sh"
	sed 's|expected_version=$(sh "$VERSION_SH" dev)|expected_version=$stamp_version|' \
		"${REAL_GUARD}" >"${target}"
	# A mutation that did not apply would test the real guard and pass, so the
	# substitution is verified rather than assumed.
	if grep -Fq 'expected_version=$(sh "$VERSION_SH" dev)' "${target}"; then
		printf 'negative: the self-proving mutation did not apply\n' >&2
		exit 1
	fi
	printf '%s' "${target}"
}

# mutate_always_pass makes the guard exit 0 before checking anything.
mutate_always_pass() {
	target="${WORK}/guard-always-pass.sh"
	{
		printf '#!/bin/sh\n'
		printf '# Mutated guard: exits 0 without checking anything.\n'
		printf 'exit 0\n'
	} >"${target}"
	printf '%s' "${target}"
}

# mutate_no_commit removes the commit comparison, so a stale stamp beside a fresh
# binary passes.
mutate_no_commit() {
	target="${WORK}/guard-no-commit.sh"
	sed 's|if \[ "$stamp_commit" != "$binary_commit" \]; then|if false; then|' \
		"${REAL_GUARD}" >"${target}"
	if ! grep -Fq 'if false; then' "${target}"; then
		printf 'negative: the no-commit mutation did not apply\n' >&2
		exit 1
	fi
	printf '%s' "${target}"
}

# check_real_guard_passes first establishes the baseline: the unmutated guard
# must make the suite pass. Without this, a suite that fails for an unrelated
# reason would look like a successful negative test.
check_real_guard_passes() {
	printf '\n[baseline: the real guard passes]\n'

	output="${WORK}/baseline.out"
	exit_code="$(run_suite_against "${REAL_GUARD}" "${output}")"
	if [ "${exit_code}" -eq 0 ]; then
		pass "the suite passes against the real guard"
	else
		fail "the suite passes against the real guard" "the suite exited ${exit_code}; see ${output}"
		tail -20 "${output}" >&2
	fi
}

main() {
	printf 'negative verification: a wrong-shaped guard must fail the suite\n'
	printf 'real guard: %s\n' "${REAL_GUARD}"

	check_real_guard_passes

	printf '\n[mutations]\n'
	expect_suite_fails "self-proving" "$(mutate_self_proving)"
	expect_suite_fails "always-pass" "$(mutate_always_pass)"
	expect_suite_fails "no-commit" "$(mutate_no_commit)"

	printf '\nnegative verification: %d passed, %d failed\n' "${PASSED}" "${FAILED}"
	[ "${FAILED}" -eq 0 ]
}

main "$@"
