#!/usr/bin/env bash
# Shared assertions for the version-contract tests.
#
# The helpers record every outcome instead of exiting on the first failure, so
# one run reports every broken field rather than only the first one. A suite that
# stops early hides the second defect behind the first.

set -u

# PASSED and FAILED count the assertions for the summary.
PASSED=0
FAILED=0

# pass records a satisfied assertion.
pass() {
	printf '  ok   %s\n' "$1"
	PASSED=$((PASSED + 1))
}

# fail records a violated assertion and names the observed value.
fail() {
	printf '  FAIL %s\n' "$1" >&2
	if [ $# -gt 1 ]; then
		printf '       %s\n' "$2" >&2
	fi
	FAILED=$((FAILED + 1))
}

# assert_equals compares two values.
assert_equals() {
	expected=$1
	actual=$2
	description=$3
	if [ "$expected" = "$actual" ]; then
		pass "$description"
	else
		fail "$description" "expected [$expected], got [$actual]"
	fi
}

# assert_matches checks a value against an extended regular expression.
#
# The pattern is passed with `-e` so a pattern beginning with `-` is read as a
# pattern rather than as an option. Without it, `grep -Eq '-[0-9]+$'` fails with
# "invalid option" and the assertion reports a pass it never earned.
assert_matches() {
	pattern=$1
	actual=$2
	description=$3
	if printf '%s' "$actual" | grep -Eq -e "$pattern"; then
		pass "$description"
	else
		fail "$description" "value [$actual] does not match /$pattern/"
	fi
}

# assert_not_matches checks that a value does not match a pattern.
assert_not_matches() {
	pattern=$1
	actual=$2
	description=$3
	if printf '%s' "$actual" | grep -Eq -e "$pattern"; then
		fail "$description" "value [$actual] unexpectedly matches /$pattern/"
	else
		pass "$description"
	fi
}

# assert_contains checks that a file or string contains a literal.
assert_contains() {
	haystack=$1
	needle=$2
	description=$3
	if printf '%s' "$haystack" | grep -Fq -- "$needle"; then
		pass "$description"
	else
		fail "$description" "missing [$needle]"
	fi
}

# assert_exit checks an exit code.
#
# The exit code is asserted rather than the message, because a guard that prints
# the right complaint and exits 0 has not refused anything.
assert_exit() {
	expected=$1
	actual=$2
	description=$3
	if [ "$expected" = "$actual" ]; then
		pass "$description"
	else
		fail "$description" "expected exit $expected, got $actual"
	fi
}

# summary prints the totals and returns non-zero when anything failed.
summary() {
	printf '\n%s: %d passed, %d failed\n' "$SUITE_NAME" "$PASSED" "$FAILED"
	[ "$FAILED" -eq 0 ]
}
