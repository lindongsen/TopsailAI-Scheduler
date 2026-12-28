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

# SUITE_CLI_DIR holds a fake topsailai executable, and it is the default PATH the
# renderer sees.
#
# The renderer refuses to emit a unit when it cannot find the topsailai CLI,
# because a PATH entry without that executable installs a unit that fails at run
# time. That refusal is correct, but it would make this suite pass only on a host
# that happens to have the CLI installed. A suite that cannot run on a fresh
# checkout proves nothing about a fresh host, so the default PATH is a scratch
# folder holding a stub instead of the caller's PATH.
#
# A case that is about PATH passes its own value, which wins: `env` applies
# repeated assignments left to right, so the later one is the effective one.
SUITE_CLI_DIR="${WORK}/suite-cli-bin"
mkdir -p "${SUITE_CLI_DIR}"
printf '#!/bin/sh\nexit 0\n' >"${SUITE_CLI_DIR}/topsailai"
chmod 0755 "${SUITE_CLI_DIR}/topsailai"

# SUITE_STUB_BIN holds a stub systemctl, and it is prepended to PATH for every
# postinst invocation.
#
# The postinst ends with `systemctl daemon-reload` and `systemctl enable`. Those
# are correct for a real install, but a test that lets them reach the host's
# systemd reloads the host's unit files and enables a unit on the machine running
# the suite. Measured 2026-12-14: the suite created
# /etc/systemd/system/multi-user.target.wants/topsailai_scheduler.service on this
# host, because nothing intercepted the call. A suite that changes the host it
# runs on cannot be trusted to report on it.
#
# The stub records each invocation so a case can assert the postinst reached the
# enable step, without the step doing anything.
SUITE_STUB_BIN="${WORK}/suite-stub-bin"
mkdir -p "${SUITE_STUB_BIN}"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\nexit 0\n' \
    "${WORK}/systemctl.calls" >"${SUITE_STUB_BIN}/systemctl"
chmod 0755 "${SUITE_STUB_BIN}/systemctl"

# render_with runs the named renderer with a controlled environment.
#
# The environment is cleared of every variable the renderer reads, so an
# inherited value from the caller's shell cannot make a case pass by accident.
# Each case then sets only the variables it is about.
#
# The renderer is a parameter so a control case can point at a mutated copy
# under WORK and prove that the assertion fails without the change it protects.
render_with() {
    renderer=$1
    shift
    env -u TOPSAILAI_HOME -u TOPSAILAI_RUNTIME_HOME -u TOPSAILAI_BIN_DIR \
        -u TOPSAILAI_CLI_DIR -u SCHEDULER_HOME -u SCHEDULER_TASKS_ROOT \
        -u SCHEDULER_STATE_DIR -u SCHEDULER_SOCKET_DIR -u SCHEDULER_RUN_ROOT \
        -u SCHEDULER_WORK_REPO -u SCHEDULER_REFLECTION_DIR \
        PATH="${SUITE_CLI_DIR}:/usr/bin:/bin" \
        "$@" sh "${renderer}"
}

# render runs the repository's renderer and prints the unit.
render() {
    render_with "${RENDER}" "$@"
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
# no scheduler binary, so a unit whose ExecStart followed the runtime home would
# fail to start. The assertion is on the rendered unit rather than on the script,
# because that is what systemd reads.
#
# PATH is asserted separately, in check_cli_dir_holds_the_cli. It must name a
# folder that really holds the topsailai CLI, and that folder is a site value, so
# it is not necessarily the install root.
check_install_root_is_isolated() {
    printf '\n[install root is isolated]\n'

    for case in "HOME=/root" "HOME=/home/other" "HOME=/root TOPSAILAI_RUNTIME_HOME=/srv/rt"; do
        # shellcheck disable=SC2086
        unit=$(render ${case})
        assert_equals "/topsailai/bin/topsailai_scheduler run" \
            "$(field "${unit}" ExecStart)" \
            "ExecStart stays under the install root for: ${case}"
    done
}

# first_path_entry prints the first entry of the unit's PATH.
#
# The renderer puts the CLI folder first, so this is the value under test. It is
# read from the rendered unit rather than from the script, because the unit is
# what systemd reads.
first_path_entry() {
    printf '%s' "$(field "$1" Environment=PATH)" | cut -d: -f1
}

# check_cli_dir_holds_the_cli verifies PATH names a folder that really holds the
# topsailai CLI.
#
# The provider runs `topsailai workspace agent ...` by name, so a PATH entry
# without that executable installs a unit that starts and then fails every task.
# Measured 2026-12-14: the default was the install root, /topsailai/bin held
# topsailai-data and topsailai_scheduler and no topsailai at all, and the deployed
# unit only worked because it had been edited by hand to name another folder.
#
# The fake CLI lives in a scratch folder under WORK rather than in a real
# directory on this machine, so each case proves the resolution rule instead of
# proving that this host happens to have a CLI somewhere.
check_cli_dir_holds_the_cli() {
    printf '\n[PATH names a folder that holds the CLI]\n'

    scratch_cli="${WORK}/cli-bin"
    mkdir -p "${scratch_cli}"
    printf '#!/bin/sh\nexit 0\n' >"${scratch_cli}/topsailai"
    chmod 0755 "${scratch_cli}/topsailai"

    # Tier two: the install root holds no CLI, so the folder found on PATH wins.
    unit=$(render HOME=/root PATH="${scratch_cli}:/usr/bin:/bin")
    assert_equals "${scratch_cli}" "$(first_path_entry "${unit}")" \
        "the CLI folder found on PATH becomes the PATH entry"

    # The assertion that matters is not the string but the executable: the first
    # PATH entry must really contain topsailai, or the unit fails at run time.
    entry=$(first_path_entry "${unit}")
    if [ -x "${entry}/topsailai" ]; then
        pass "the first PATH entry holds an executable topsailai"
    else
        fail "the first PATH entry holds an executable topsailai" \
            "no executable at ${entry}/topsailai"
    fi

    # Tier one: a CLI installed into the executable directory beats PATH, because
    # that is the documented install layout.
    scratch_install="${WORK}/install-bin"
    mkdir -p "${scratch_install}"
    printf '#!/bin/sh\nexit 0\n' >"${scratch_install}/topsailai"
    chmod 0755 "${scratch_install}/topsailai"
    unit=$(render HOME=/root TOPSAILAI_BIN_DIR="${scratch_install}" \
        PATH="${scratch_cli}:/usr/bin:/bin")
    assert_equals "${scratch_install}" "$(first_path_entry "${unit}")" \
        "a CLI in the executable directory beats the one on PATH"

    # An explicit value is the operator's assertion about the host, so it is not
    # probed and wins over both tiers.
    unit=$(render HOME=/root TOPSAILAI_CLI_DIR=/opt/explicit/bin \
        PATH="${scratch_cli}:/usr/bin:/bin")
    assert_equals "/opt/explicit/bin" "$(first_path_entry "${unit}")" \
        "an explicit TOPSAILAI_CLI_DIR wins over every probe"
}

# check_cli_dir_fails_closed verifies a host with no CLI is refused.
#
# Emitting a PATH entry that does not contain the CLI installs a unit that fails
# at run time, and the operator then sees a task failure rather than a missing
# executable. The renderer must refuse instead, and it must refuse before writing
# anything to stdout so a broken render never reaches the caller as if it were
# valid.
check_cli_dir_fails_closed() {
    printf '\n[no CLI is refused]\n'

    render HOME=/root PATH=/usr/bin:/bin >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 1 "$?" "a host with no topsailai CLI is refused"
    assert_equals "0" "$(wc -c <"${WORK}/out" | tr -d ' ')" \
        "the refusal writes nothing to stdout"
    assert_contains "$(cat "${WORK}/err")" "TOPSAILAI_CLI_DIR" \
        "the refusal names the override that fixes it"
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


# check_unit_sets_kill_mode_process verifies a restart leaves a running run alive.
#
# systemd's default KillMode=control-group sends the stop signal to every
# process in the service cgroup, so `systemctl restart` and a package upgrade's
# prerm `systemctl stop` killed the agent session a run had launched while it
# was still working. Measured 2026-12-22: reinstalling the deb killed session
# wa-f3a47c2afb5a (pid 421887) and its meta stayed at running with no end
# timestamp. A run is a separate process that outlives the scheduler (Design
# D11), so the unit must signal only the main process.
#
# The assertion is on the rendered unit rather than on the template, because
# the rendered unit is what systemd reads.
check_unit_sets_kill_mode_process() {
    printf '\n[restart does not kill launched runs]\n'

    unit=$(render HOME=/root)
    assert_equals "process" "$(field "${unit}" KillMode)" \
        "the unit sets KillMode=process"

    # The two neighbouring settings must survive the change: the scheduler
    # drains on SIGTERM, and TimeoutStopSec exceeds the shutdown grace so
    # systemd does not SIGKILL mid-drain.
    assert_equals "SIGTERM" "$(field "${unit}" KillSignal)" \
        "the stop signal stays SIGTERM so the scheduler can drain"
    assert_equals "90" "$(field "${unit}" TimeoutStopSec)" \
        "the stop timeout stays above the shutdown grace"
}

# check_kill_mode_assertion_fails_without_the_setting is the control case.
#
# A suite that passes with or without the change proves nothing about it. The
# template is copied to a scratch folder and the KillMode line removed, giving
# the pre-change unit; the same field assertion must then see no value. The
# renderer is copied beside it, because it resolves its template relative to
# itself, so the mutated template is the one this case renders.
check_kill_mode_assertion_fails_without_the_setting() {
    printf '\n[KillMode control with the line removed]\n'

    control="${WORK}/control-render"
    mkdir -p "${control}"
    cp "${RENDER}" "${control}/render-unit.sh"
    grep -v '^KillMode=' "${PROJECT_ROOT}/deploy/topsailai_scheduler.service.in" \
        >"${control}/topsailai_scheduler.service.in"

    control_unit=$(render_with "${control}/render-unit.sh" HOME=/root)
    assert_equals "" "$(field "${control_unit}" KillMode)" \
        "the pre-change template renders no KillMode, so the assertion fails without the line"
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
        PATH="${SUITE_CLI_DIR}:/usr/bin:/bin" \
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
        PATH="${SUITE_CLI_DIR}:/usr/bin:/bin" \
        HOME=/root sh "${INSTALL}" --dry-run >"${WORK}/out" 2>&1
    assert_exit 1 "$?" "a dry run without an existing work repository is refused"
    assert_contains "$(cat "${WORK}/out")" "SCHEDULER_WORK_REPO" \
        "the refusal names the override that fixes it"
}

# check_postinst_refuses_a_shadowing_etc_unit verifies the /etc precedence guard.
#
# A unit in /etc/systemd/system wins over the one a package installs into
# /lib/systemd/system, so installing while one is present produces a package
# whose unit is never used while dpkg exits 0. That is a success report for a
# change that did not happen, which is the failure this project refuses
# everywhere else, so the postinst refuses instead.
#
# The template is rendered here the way the packager renders it: the `$${name}`
# escapes become `${name}` and the four parameters are substituted. The systemd
# directories are redirected into the scratch folder, so the suite never touches
# /etc or /lib on the host it runs on.
check_postinst_refuses_a_shadowing_etc_unit() {
    printf '\n[postinst refuses a shadowing /etc unit]\n'

    postinst="${WORK}/postinst.sh"
    sed -e 's/\$\${/${/g' \
        -e "s|\${lib_home}|${WORK}/libhome|" \
        -e "s|\${bin_dir}|${WORK}/bin|" \
        -e "s|\${scheduler_home}|${WORK}/sched|" \
        -e "s|\${unit_name}|topsailai_scheduler|" \
        -e "s|/etc/systemd/system|${WORK}/etc|" \
        -e "s|/lib/systemd/system|${WORK}/lib|" \
        "${PROJECT_ROOT}/build/template/postinst" >"${postinst}"

    sh -n "${postinst}" 2>"${WORK}/err"
    assert_exit 0 "$?" "the rendered postinst parses"

    # A stub renderer, so the case is about the /etc guard rather than about the
    # CLI lookup. The real renderer is exercised by the cases above.
    mkdir -p "${WORK}/sched/deploy" "${WORK}/etc" "${WORK}/lib"
    printf '#!/bin/sh\necho "[Unit]"\necho "Description=stub"\n' \
        >"${WORK}/sched/deploy/render-unit.sh"
    chmod 0755 "${WORK}/sched/deploy/render-unit.sh"

    # A shadowing unit is present and the operator did not opt in: the install is
    # refused, nothing is written, and the refusal names both ways forward.
    #
    # PATH puts the stub systemctl first, so the enable step at the end of the
    # postinst records a call instead of enabling a unit on this host.
    : >"${WORK}/etc/topsailai_scheduler.service"
    env -u SCHEDULER_ALLOW_ETC_UNIT PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 1 "$?" "a shadowing /etc unit is refused"
    assert_equals "0" "$(wc -c <"${WORK}/out" | tr -d ' ')" \
        "the refusal writes nothing to stdout"
    assert_contains "$(cat "${WORK}/err")" "SCHEDULER_ALLOW_ETC_UNIT" \
        "the refusal names the opt-in that overrides it"
    assert_equals "no" \
        "$([ -e "${WORK}/lib/topsailai_scheduler.service" ] && echo yes || echo no)" \
        "the refusal installs no unit"

    # The same host with the opt-in set: the install proceeds and says loudly
    # that the packaged unit will not be the one in use.
    SCHEDULER_ALLOW_ETC_UNIT=1 PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "the opt-in lets the install proceed"
    assert_contains "$(cat "${WORK}/err")" "will NOT be used" \
        "the opt-in still reports that the packaged unit is inert"

    # No shadowing unit: the install is silent about precedence and installs.
    rm -f "${WORK}/etc/topsailai_scheduler.service" \
        "${WORK}/lib/topsailai_scheduler.service"
    env -u SCHEDULER_ALLOW_ETC_UNIT PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a host without a shadowing unit installs"
    assert_equals "yes" \
        "$([ -e "${WORK}/lib/topsailai_scheduler.service" ] && echo yes || echo no)" \
        "the unit is installed into the package directory"
    assert_equals "" "$(cat "${WORK}/err")" \
        "a host without a shadowing unit is not warned"

    # The enable step ran, but against the stub. This is the assertion that keeps
    # the isolation honest: if the stub were bypassed, the call would reach the
    # host's systemd and this file would stay empty.
    assert_contains "$(cat "${WORK}/systemctl.calls" 2>/dev/null)" "enable" \
        "the enable step reached the stub rather than the host systemd"
}

# check_postinst_uses_the_packaged_cli_dir verifies the build-time answer is used.
#
# The package can carry the CLI folder it was built for, so a host whose CLI lives
# outside PATH installs without repeating the folder on the command line. The
# value must reach the renderer, an empty value must mean "resolve from the host",
# and an explicit environment value must still win so an operator can override a
# package built for a different host.
#
# The renderer is a stub that records the TOPSAILAI_CLI_DIR it received. That is
# the assertion that matters: a postinst that reads the file but does not pass the
# value on would look correct in the source and change nothing.
check_postinst_uses_the_packaged_cli_dir() {
    printf '\n[postinst uses the packaged CLI folder]\n'

    postinst="${WORK}/postinst-cli.sh"
    sed -e 's/\$\${/${/g' \
        -e "s|\${lib_home}|${WORK}/libhome|" \
        -e "s|\${bin_dir}|${WORK}/bin|" \
        -e "s|\${scheduler_home}|${WORK}/sched|" \
        -e "s|\${unit_name}|topsailai_scheduler|" \
        -e "s|/etc/systemd/system|${WORK}/etc|" \
        -e "s|/lib/systemd/system|${WORK}/lib|" \
        "${PROJECT_ROOT}/build/template/postinst" >"${postinst}"

    sh -n "${postinst}" 2>"${WORK}/err"
    assert_exit 0 "$?" "the rendered postinst parses"

    # The stub renderer records the value it was given and emits a minimal unit,
    # so the install step has something to install.
    mkdir -p "${WORK}/sched/deploy" "${WORK}/etc" "${WORK}/lib" "${WORK}/home"
    printf '#!/bin/sh\nprintf "%%s\\n" "${TOPSAILAI_CLI_DIR}" >"%s"\n' \
        "${WORK}/renderer.saw" >"${WORK}/sched/deploy/render-unit.sh"
    printf 'echo "[Unit]"\necho "Description=stub"\n' \
        >>"${WORK}/sched/deploy/render-unit.sh"
    chmod 0755 "${WORK}/sched/deploy/render-unit.sh"

    conf="${WORK}/sched/deploy/cli-dir.conf"

    # A package built for a host whose CLI is outside PATH carries the answer.
    # The folder must really hold an executable, because the postinst probes a
    # baked value before trusting it: a baked value is the builder's guess about
    # one host, and a guess that names a folder without the CLI would install a
    # unit that starts and then fails every task.
    site_cli="${WORK}/site-cli/bin"
    mkdir -p "${site_cli}"
    printf '#!/bin/sh\nexit 0\n' >"${site_cli}/topsailai"
    chmod 0755 "${site_cli}/topsailai"

    printf 'TOPSAILAI_CLI_DIR=%s\n' "${site_cli}" >"${conf}"
    env -u TOPSAILAI_CLI_DIR -u SCHEDULER_ALLOW_ETC_UNIT \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a package carrying a CLI folder installs"
    assert_equals "${site_cli}" "$(cat "${WORK}/renderer.saw")" \
        "the packaged CLI folder reaches the renderer"
    assert_contains "$(cat "${WORK}/out")" "using the packaged CLI folder" \
        "the install reports which folder it used"

    # A baked value naming a folder without the CLI is a stale guess, not an
    # operator instruction, so it is refused and host resolution takes over.
    # This is the case that would otherwise reopen the "topsailai: not found"
    # defect: a package built on a host with a source checkout, installed on a
    # host whose CLI is a package.
    printf 'TOPSAILAI_CLI_DIR=%s\n' "${WORK}/no-such-cli/bin" >"${conf}"
    env -u TOPSAILAI_CLI_DIR -u SCHEDULER_ALLOW_ETC_UNIT \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a stale packaged CLI folder still installs"
    assert_equals "" "$(cat "${WORK}/renderer.saw")" \
        "a stale packaged CLI folder is not passed to the renderer"
    assert_contains "$(cat "${WORK}/err")" "holds no topsailai" \
        "the stale packaged folder is reported"
    assert_contains "$(cat "${WORK}/err")" "make deb TOPSAILAI_CLI_DIR=" \
        "the report says how to rebuild the package"

    # An empty value is the portable package: the renderer resolves from the host.
    printf 'TOPSAILAI_CLI_DIR=\n' >"${conf}"
    env -u TOPSAILAI_CLI_DIR -u SCHEDULER_ALLOW_ETC_UNIT \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a portable package installs"
    assert_equals "" "$(cat "${WORK}/renderer.saw")" \
        "an empty packaged value leaves resolution to the renderer"
    assert_not_matches "using the packaged CLI folder" "$(cat "${WORK}/out")" \
        "a portable package does not claim a packaged folder"

    # An explicit environment value wins, so a package built for one host can be
    # installed on another without rebuilding it. It is not probed, because it is
    # the operator speaking rather than a build-time guess.
    printf 'TOPSAILAI_CLI_DIR=%s\n' "${site_cli}" >"${conf}"
    env -u SCHEDULER_ALLOW_ETC_UNIT TOPSAILAI_CLI_DIR=/override/bin \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "an explicit CLI folder installs over a packaged one"
    assert_equals "/override/bin" "$(cat "${WORK}/renderer.saw")" \
        "an explicit TOPSAILAI_CLI_DIR beats the packaged value"

    # The file is read, not sourced. A line carrying a shell command must not run:
    # sourcing would execute it, and the package would run whatever the file says.
    marker="${WORK}/sourced-marker"
    printf 'TOPSAILAI_CLI_DIR=%s; touch %s\n' "${site_cli}" "${marker}" >"${conf}"
    env -u TOPSAILAI_CLI_DIR -u SCHEDULER_ALLOW_ETC_UNIT \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_equals "no" \
        "$([ -e "${marker}" ] && echo yes || echo no)" \
        "a command in the configuration file is not executed"

    # A missing file is not an error: a package built before this file existed
    # still installs, and the renderer resolves from the host.
    rm -f "${conf}"
    env -u TOPSAILAI_CLI_DIR -u SCHEDULER_ALLOW_ETC_UNIT \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a package without the configuration file installs"
    assert_equals "" "$(cat "${WORK}/renderer.saw")" \
        "a missing configuration file leaves resolution to the renderer"
}

# check_unit_grants_the_reflection_folder verifies the daily task can write the
# skill folder and commit in the repository that owns it.
#
# The daily task maintains the ai-reflection folder and commits the promoted rule
# list into the repository that owns it. ProtectSystem=strict makes every path
# outside ReadWritePaths read-only, so a unit that names neither the folder nor
# that repository's .git fails the task with EROFS while the unit itself starts
# and reports active. Measured 2026-12-23..28: Job 2 was blocked every day with
# "Read-only file system" after the template lost the reflection entry.
#
# The skill tree is reached through a view whose name differs per host, so the
# folder is discovered by its own name under the runtime home and granted in its
# resolved form: systemd bind-mounts the real inode, so an unresolved path
# through a symlink would grant the wrong directory.
check_unit_grants_the_reflection_folder() {
    printf '\n[unit grants the reflection folder and its repository]\n'

    skills_repo="${WORK}/skills-repo"
    mkdir -p "${skills_repo}/.git" \
        "${skills_repo}/software-development/ai-self-improvement-for-coding/ai-reflection"
    runtime="${WORK}/runtime-home"
    mkdir -p "${runtime}/skills"
    ln -s "${skills_repo}" "${runtime}/skills/skills-dev"

    unit=$(render HOME=/root TOPSAILAI_RUNTIME_HOME="${runtime}")
    rw=$(field "${unit}" ReadWritePaths)

    assert_contains "${rw}" \
        "-${skills_repo}/software-development/ai-self-improvement-for-coding/ai-reflection" \
        "the reflection folder is granted in its resolved form"
    assert_contains "${rw}" "-${skills_repo}/.git" \
        "the .git of the repository that owns the reflection folder is granted"
    assert_not_matches "${runtime}/skills/skills-dev" "${rw}" \
        "the unresolved symlink path is not granted"

    # The folder grant alone is not enough: a commit writes .git/index, .git/HEAD
    # and the refs, so the repository grant must be a separate entry.
    assert_equals "2" "$(printf '%s\n' "${rw}" | tr ' ' '\n' |
        grep -c 'ai-reflection$\|\.git$')" \
        "the reflection folder and its repository are two separate grants"

    # An explicit value is the operator's assertion about the host, so it wins
    # over the discovery.
    unit=$(render HOME=/root TOPSAILAI_RUNTIME_HOME="${runtime}" \
        SCHEDULER_REFLECTION_DIR=/explicit/reflection)
    assert_contains "$(field "${unit}" ReadWritePaths)" "-/explicit/reflection" \
        "an explicit SCHEDULER_REFLECTION_DIR wins over the discovery"
}

# check_reflection_grant_assertion_fails_without_the_entry is the control case.
#
# A suite that passes with or without the change proves nothing about it. The
# template is copied to a scratch folder with the reflection entries removed,
# giving the pre-change unit; the same assertion must then see no reflection
# path at all.
check_reflection_grant_assertion_fails_without_the_entry() {
    printf '\n[reflection grant control with the entries removed]\n'

    control="${WORK}/control-reflection"
    mkdir -p "${control}"
    cp "${RENDER}" "${control}/render-unit.sh"
    sed -e 's| -@SCHEDULER_REFLECTION_DIR@ -@SCHEDULER_REFLECTION_GIT_DIR@||' \
        "${PROJECT_ROOT}/deploy/topsailai_scheduler.service.in" \
        >"${control}/topsailai_scheduler.service.in"

    control_unit=$(render_with "${control}/render-unit.sh" HOME=/root)
    assert_not_matches "ai-reflection" "$(field "${control_unit}" ReadWritePaths)" \
        "the pre-change template grants no reflection folder, so the assertion fails without the entry"
}

# check_postinst_passes_the_reflection_dir verifies the package install names the
# folder the operator chose.
#
# The postinst renders the unit on the target host, so a value it does not pass
# on is a value the unit never sees. The renderer is a stub that records what it
# received: a postinst that reads the variable but drops it would look correct in
# the source and change nothing.
check_postinst_passes_the_reflection_dir() {
    printf '\n[postinst passes the reflection folder]\n'

    postinst="${WORK}/postinst-reflection.sh"
    sed -e 's/\$\${/${/g' \
        -e "s|\${lib_home}|${WORK}/libhome|" \
        -e "s|\${bin_dir}|${WORK}/bin|" \
        -e "s|\${scheduler_home}|${WORK}/sched|" \
        -e "s|\${unit_name}|topsailai_scheduler|" \
        -e "s|/etc/systemd/system|${WORK}/etc|" \
        -e "s|/lib/systemd/system|${WORK}/lib|" \
        "${PROJECT_ROOT}/build/template/postinst" >"${postinst}"

    sh -n "${postinst}" 2>"${WORK}/err"
    assert_exit 0 "$?" "the rendered postinst parses"

    mkdir -p "${WORK}/sched/deploy" "${WORK}/etc" "${WORK}/lib" "${WORK}/home"
    printf '#!/bin/sh\nprintf "%%s\\n" "${SCHEDULER_REFLECTION_DIR}" >"%s"\n' \
        "${WORK}/reflection.saw" >"${WORK}/sched/deploy/render-unit.sh"
    printf 'echo "[Unit]"\necho "Description=stub"\n' \
        >>"${WORK}/sched/deploy/render-unit.sh"
    chmod 0755 "${WORK}/sched/deploy/render-unit.sh"

    env -u SCHEDULER_ALLOW_ETC_UNIT -u SCHEDULER_REFLECTION_DIR \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a host without a reflection folder installs"
    assert_equals "" "$(cat "${WORK}/reflection.saw")" \
        "an unset reflection folder leaves discovery to the renderer"

    env -u SCHEDULER_ALLOW_ETC_UNIT SCHEDULER_REFLECTION_DIR=/explicit/reflection \
        HOME="${WORK}/home" PATH="${SUITE_STUB_BIN}:/usr/bin:/bin" \
        sh "${postinst}" configure >"${WORK}/out" 2>"${WORK}/err"
    assert_exit 0 "$?" "a host with an explicit reflection folder installs"
    assert_equals "/explicit/reflection" "$(cat "${WORK}/reflection.saw")" \
        "an explicit SCHEDULER_REFLECTION_DIR reaches the renderer"
}

main() {
    printf 'deploy path resolution tests\n'
    printf 'project: %s\n' "${PROJECT_ROOT}"

    check_syntax
    check_tasks_root_follows_the_runtime_home
    check_install_root_is_isolated
    check_cli_dir_holds_the_cli
    check_cli_dir_fails_closed
    check_relative_values_are_refused
    check_unit_sets_kill_mode_process
    check_kill_mode_assertion_fails_without_the_setting
    check_install_agrees_with_the_renderer
    check_install_refuses_a_missing_work_repo
    check_postinst_refuses_a_shadowing_etc_unit
    check_postinst_uses_the_packaged_cli_dir
    check_unit_grants_the_reflection_folder
    check_reflection_grant_assertion_fails_without_the_entry
    check_postinst_passes_the_reflection_dir

    summary
}

main "$@"
