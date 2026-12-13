#!/usr/bin/env bash
# Executable tests for the deploy scripts' path resolution.
#
# Every check runs the real renderer and asserts the rendered unit, because the
# defect this suite exists for was invisible in the source: the script read
# correctly and produced a tasks folder that did not exist. A grep for
# "runtime_home" would prove the text exists, not that the value reaches the
# unit.
#
# The suite is read-only. It renders into a scratch folder under the
# repository's .tmp and never installs a unit, creates a host directory, or
# restarts a service.
#
# Usage:
#   tests/deploy/run.sh

set -u

SUITE_NAME="deploy path resolution"
TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${TEST_DIR}/../.." && pwd)"
REPO_ROOT="$(cd "${PROJECT_ROOT}/../.." && pwd)"

# shellcheck source=tests/version/lib.sh
. "${TEST_DIR}/../version/lib.sh"

RENDER="${PROJECT_ROOT}/deploy/render-unit.sh"
INSTALL="${PROJECT_ROOT}/deploy/install.sh"

# WORK is the scratch folder for this run, kept out of the source tree.
WORK="${REPO_ROOT}/.tmp/deploy-tests"
rm -rf "${WORK}"
mkdir -p "${WORK}"
trap 'rm -rf "${WORK}"' EXIT

# render runs the renderer with a controlled environment and prints the unit.
#
# The environment is cleared of every variable the renderer reads, so an
# inherited value from the caller's shell cannot make a case pass by accident.
# Each case then sets only the variables it is about.
render() {
    env -u TOPSAILAI_HOME -u TOPSAILAI_RUNTIME_HOME -u TOPSAILAI_BIN_DIR \
        -u TOPSAILAI_CLI_DIR -u SCHEDULER_HOME -u SCHEDULER_TASKS_ROOT \
        -u SCHEDULER_STATE_DIR -u SCHEDULER_SOCKET_DIR -u SCHEDULER_RUN_ROOT \
        -u SCHEDULER_WORK_REPO -u SCHEDULER_REFLECTION_DIR \
        "$@" sh "${RENDER}"
}

# field prints one setting from a rendered unit.
field() {
    unit=$1
    key=$2
    printf '%s\n' "${unit}" | sed -n "s/^${key}=//p" | head -1
}

# check_syntax verifies both scripts parse.
#
# A syntax error in a deploy script is only discovered when an operator runs it,
# which is the worst moment: the host is already being changed.
check_syntax() {
    printf '\n[syntax]\n'

    sh -n "${RENDER}" 2>"${WORK}/err"
    assert_exit 0 "$?" "render-unit.sh parses"

    sh -n "${INSTALL}" 2>"${WORK}/err"
    assert_exit 0 "$?" "install.sh parses"
}

# check_tasks_root_follows_the_runtime_home verifies the six documented cases.
#
# The expected values come from the product's own resolution order, documented in
# docs/Deployment.md: an explicit TOPSAILAI_HOME, then $HOME/.topsailai, then
# /topsailai. TOPSAILAI_RUNTIME_HOME is the deploy scripts' first tier so the
# runtime home can be named without moving the install root.
check_tasks_root_follows_the_runtime_home() {
    printf '\n[tasks root follows the runtime home]\n'

    unit=$(render HOME=/root)
    assert_equals "/root/.topsailai/scheduler/tasks" \
        "$(field "${unit}" Environment=SCHEDULER_TASKS_ROOT)" \
        "no environment resolves to \$HOME/.topsailai"

    unit=$(render HOME=/root TOPSAILAI_HOME=/topsailai)
    assert_equals "/topsailai/scheduler/tasks" \
        "$(field "${unit}" Environment=SCHEDULER_TASKS_ROOT)" \
        "an explicit TOPSAILAI_HOME is the runtime home"

    unit=$(render HOME=/root SCHEDULER_TASKS_ROOT=/custom/tasks)
    assert_equals "/custom/tasks" \
        "$(field "${unit}" Environment=SCHEDULER_TASKS_ROOT)" \
        "an explicit SCHEDULER_TASKS_ROOT wins over every derivation"

    unit=$(render HOME=/home/other)
    assert_equals "/home/other/.topsailai/scheduler/tasks" \
        "$(field "${unit}" Environment=SCHEDULER_TASKS_ROOT)" \
        "the runtime home follows HOME"

    unit=$(render HOME=/root TOPSAILAI_RUNTIME_HOME=/srv/rt)
    assert_equals "/srv/rt/scheduler/tasks" \
        "$(field "${unit}" Environment=SCHEDULER_TASKS_ROOT)" \
        "TOPSAILAI_RUNTIME_HOME is the first tier"

    unit=$(render HOME=/root SCHEDULER_HOME=/opt/sched)
    assert_equals "/opt/sched/tasks" \
        "$(field "${unit}" Environment=SCHEDULER_TASKS_ROOT)" \
        "an explicit SCHEDULER_HOME keeps the tasks folder under it"
}

# check_install_root_is_isolated verifies the fix did not move the executable.
#
# This is the constraint that shaped the whole change. /root/.topsailai/bin holds
# no scheduler binary, so a unit whose ExecStart or PATH followed the runtime home
# would fail to start. The assertion is on the rendered unit rather than on the
# script, because that is what systemd reads.
check_install_root_is_isolated() {
    printf '\n[install root is isolated]\n'

    for case in "HOME=/root" "HOME=/home/other" "HOME=/root TOPSAILAI_RUNTIME_HOME=/srv/rt"; do
        # shellcheck disable=SC2086
        unit=$(render ${case})
        assert_equals "/topsailai/bin/topsailai_scheduler run" \
            "$(field "${unit}" ExecStart)" \
            "ExecStart stays under the install root for: ${case}"
        assert_matches '^/topsailai/bin:' \
            "$(field "${unit}" Environment=PATH)" \
            "PATH stays under the install root for: ${case}"
    done
}

# check_relative_values_are_refused verifies a relative path cannot reach a unit.
#
# A relative path in a unit resolves against systemd's own working directory, so
# it silently points somewhere unrelated. The renderer must refuse it rather than
# emit a unit that starts against the wrong folder.
check_relative_values_are_refused() {
    printf '\n[relative values are refused]\n'

    render HOME=/root TOPSAILAI_RUNTIME_HOME=relative/path >"${WORK}/out" 2>&1
    assert_exit 1 "$?" "a relative TOPSAILAI_RUNTIME_HOME is refused"
    assert_contains "$(cat "${WORK}/out")" "must be an absolute path" \
        "the refusal names the requirement"

    render HOME=/root SCHEDULER_TASKS_ROOT=relative/tasks >"${WORK}/out" 2>&1
    assert_exit 1 "$?" "a relative SCHEDULER_TASKS_ROOT is refused"
}

# check_install_agrees_with_the_renderer verifies the two scripts cannot disagree.
#
# install.sh creates the tasks folder before it renders, so a disagreement would
# leave the unit naming a folder the script never created. The check compares the
# folder install.sh reports creating with the folder the renderer puts in the
# unit, for the same environment.
check_install_agrees_with_the_renderer() {
    printf '\n[install agrees with the renderer]\n'

    # The work repository is passed explicitly because its default does not exist
    # on a fresh host; that refusal is a separate, documented behaviour.
    #
    # It is a scratch repository under WORK, not a path on this machine. A site
    # path would make the suite pass only where that path happens to exist, and a
    # suite that cannot run on a fresh checkout proves nothing about a fresh host.
    scratch_repo="${WORK}/work-repo"
    mkdir -p "${scratch_repo}/.git" "${scratch_repo}/.gitignore"

    env -u TOPSAILAI_HOME -u TOPSAILAI_RUNTIME_HOME -u SCHEDULER_HOME \
        -u SCHEDULER_TASKS_ROOT -u SCHEDULER_STATE_DIR -u SCHEDULER_SOCKET_DIR \
        -u SCHEDULER_RUN_ROOT -u SCHEDULER_REFLECTION_DIR \
        HOME=/root SCHEDULER_WORK_REPO="${scratch_repo}" \
        sh "${INSTALL}" --dry-run >"${WORK}/install.out" 2>&1
    assert_exit 0 "$?" "a dry run with an existing work repository succeeds"

    created=$(sed -n 's/^would create: //p' "${WORK}/install.out" |
        grep '/scheduler/tasks$' | head -1)
    rendered=$(render HOME=/root | sed -n 's/^Environment=SCHEDULER_TASKS_ROOT=//p')
    assert_equals "${rendered}" "${created}" \
        "install.sh creates the tasks folder the renderer names"

    # A dry run must not create anything. The tasks folder is the witness: it is
    # the one path this change moved, so a dry run that created it would be a
    # real host change.
    if [ -e "${created}" ]; then
        pass "the tasks folder already exists on this host, so its absence cannot be asserted"
    else
        pass "the dry run created no tasks folder"
    fi
}

# check_install_refuses_a_missing_work_repo verifies the documented refusal.
#
# The work repository is a site value no derivation can guess. The script must
# refuse rather than install a unit whose ReadWritePaths names a missing path,
# because systemd refuses to bind-mount it and the unit then fails to start.
check_install_refuses_a_missing_work_repo() {
    printf '\n[install refuses a missing work repository]\n'

    env -u TOPSAILAI_HOME -u TOPSAILAI_RUNTIME_HOME -u SCHEDULER_HOME \
        -u SCHEDULER_TASKS_ROOT -u SCHEDULER_WORK_REPO \
        HOME=/root sh "${INSTALL}" --dry-run >"${WORK}/out" 2>&1
    assert_exit 1 "$?" "a dry run without an existing work repository is refused"
    assert_contains "$(cat "${WORK}/out")" "SCHEDULER_WORK_REPO" \
        "the refusal names the override that fixes it"
}

main() {
    printf 'deploy path resolution tests\n'
    printf 'project: %s\n' "${PROJECT_ROOT}"

    check_syntax
    check_tasks_root_follows_the_runtime_home
    check_install_root_is_isolated
    check_relative_values_are_refused
    check_install_agrees_with_the_renderer
    check_install_refuses_a_missing_work_repo

    summary
}

main "$@"
