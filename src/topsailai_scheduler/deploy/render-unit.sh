#!/bin/sh
# Render the systemd unit from its template.
#
# The unit cannot carry machine-specific paths, because the repository is
# published and a path that is correct on one host is wrong everywhere else.
# The template therefore holds @PLACEHOLDER@ tokens and this script substitutes
# them from the environment.
#
# Usage:
#   sh deploy/render-unit.sh > /tmp/topsailai_scheduler.service
#
# Every value has a default, so a bare run produces a complete unit, with one
# documented exception: the folder holding the topsailai CLI is a site value that
# is resolved from the host being installed and refused when it cannot be found,
# because a PATH entry naming a folder without the CLI in it produces a unit that
# starts and then fails every task. See cli_dir below.
#
# An explicit value in the environment always wins, so an existing caller that
# passes all six variables keeps working unchanged.
#
# The defaults derive from TOPSAILAI_HOME, the product's install root, which is
# the name the product's own install layout uses: the executable directory is
# {TOPSAILAI_HOME}/bin and a project's own folder is {TOPSAILAI_HOME}/<project>/.
# See references/13_build_and_packaging.md, "Where An Installed Product Puts Its
# Files".
#
# TOPSAILAI_HOME is an INSTALL-TIME input here. The rendered unit deliberately
# does NOT export it, and that is load-bearing rather than an oversight:
#
#   The scheduler provider resolves its own runtime home from TOPSAILAI_HOME at
#   run time, with the order an explicit value, then $HOME/.topsailai, then
#   /topsailai. It looks for per-session artifacts under
#   {that home}/workspace/task, and it uses them to resolve the agent pid and to
#   report whether a run is still alive. On this host TOPSAILAI_HOME is unset and
#   HOME is /root, so it resolves to /root/.topsailai (a symlink to
#   /work/hosts/.topsailai), where thousands of session artifacts live, while
#   /topsailai/workspace/task holds 0.
#
#   Exporting TOPSAILAI_HOME=/topsailai into the unit would therefore move the
#   provider's artifact lookup to an empty folder and break run supervision,
#   while changing nothing about where the scheduler's own files live. So the
#   install layout uses the name at install time and the unit leaves the runtime
#   resolution alone. Do not "fix" this by adding Environment=TOPSAILAI_HOME to
#   the unit.
#
# A value that is present but not an absolute path is a hard error, because a
# relative path in a unit resolves against systemd's own working directory and
# silently points somewhere unrelated.

set -eu

template_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
template="$template_dir/topsailai_scheduler.service.in"

if [ ! -f "$template" ]; then
    echo "render-unit: template not found: $template" >&2
    exit 1
fi

# default_value prints the value of the named variable, falling back to the
# second argument when the variable is unset or empty.
default_value() {
    name=$1
    fallback=$2
    eval "value=\${$name:-}"
    if [ -z "$value" ]; then
        printf '%s' "$fallback"
    else
        printf '%s' "$value"
    fi
}

# require_absolute fails loudly when a value is not an absolute path.
require_absolute() {
    name=$1
    value=$2
    case $value in
        /*) printf '%s' "$value" ;;
        *)
            echo "render-unit: $name must be an absolute path, got: $value" >&2
            exit 1
            ;;
    esac
}

# runtime_home_default prints the runtime home the product would resolve, in the
# product's own order: an explicit TOPSAILAI_RUNTIME_HOME, then TOPSAILAI_HOME,
# then $HOME/.topsailai, then /topsailai.
#
# It is a function rather than a nested command substitution because the order is
# the whole point of the value, and a reader must be able to check it against
# docs/Deployment.md line by line. A nested `default_value` call expresses the
# same thing in a form where one missing parenthesis silently changes the order.
#
# TOPSAILAI_RUNTIME_HOME is checked here rather than by the caller so the caller
# reads as one assignment. The caller still passes the result through
# require_absolute, so a relative value is refused whichever tier supplied it.
runtime_home_default() {
    for candidate in "${TOPSAILAI_RUNTIME_HOME:-}" "${TOPSAILAI_HOME:-}" \
        "${HOME:+$HOME/.topsailai}" /topsailai; do
        if [ -n "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    # Unreachable: /topsailai is a literal and is never empty. The fallback keeps
    # the function total rather than returning an empty string that the caller
    # would then refuse with a confusing message.
    printf '%s' /topsailai
}

# The install root is where the executable and the scheduler's own folder live.
# Its default is the product's documented install prefix, not the ambient value:
# the product's own resolution would fall back to $HOME/.topsailai, and an
# inherited value would silently install to the wrong tree.
#
# It is deliberately NOT the runtime home. The tasks folder follows the runtime
# home instead, because the two are different facts; see runtime_home below.
topsailai_home=$(require_absolute TOPSAILAI_HOME "$(default_value TOPSAILAI_HOME /topsailai)")

# The executable directory is a sibling of the scheduler folder, not a child of
# it, because the product keeps one bin directory for every component.
topsailai_bin_dir=$(require_absolute TOPSAILAI_BIN_DIR \
    "$(default_value TOPSAILAI_BIN_DIR "$topsailai_home/bin")")

# The scheduler's own folder, which is the value the human named as
# "TOPSAILAI_HOME/scheduler".
scheduler_home=$(require_absolute SCHEDULER_HOME \
    "$(default_value SCHEDULER_HOME "$topsailai_home/scheduler")")

# The runtime home is where the product keeps operator content, and it is NOT the
# install root. The product resolves it at run time in this order: an explicit
# TOPSAILAI_HOME, then $HOME/.topsailai, then /topsailai (docs/Deployment.md,
# "Why the unit does not export TOPSAILAI_HOME"). The deploy scripts implemented
# only the last tier, so a bare render named /topsailai/scheduler/tasks while the
# daemon and the deployed unit used /root/.topsailai/scheduler/tasks.
#
# TOPSAILAI_RUNTIME_HOME is the first tier here so an operator can name the
# runtime home without also moving the install root. Without it, the only way to
# move the tasks folder would be to move ExecStart, PATH and the provider path
# with it, and /root/.topsailai/bin holds no scheduler binary, so the unit would
# stop starting.
#
# This value deliberately does NOT feed topsailai_home. The install root stays
# /topsailai by default, because that is where the executable is installed; only
# the operator-content defaults follow the runtime home.
runtime_home=$(require_absolute TOPSAILAI_RUNTIME_HOME "$(runtime_home_default)")

# Tasks live outside the code tree. The default follows the runtime home rather
# than the install root, because the two are different facts: the install root is
# where the executable lives, while the runtime home is where the product keeps
# operator content, and on this host they are /topsailai and /root/.topsailai.
# Deriving the tasks folder from the install root put it at
# /topsailai/scheduler/tasks, which does not exist, while the daemon's own
# resolution and the deployed unit both use /root/.topsailai/scheduler/tasks.
#
# An explicit SCHEDULER_HOME still controls the tasks folder, so a caller that
# names the scheduler folder keeps the layout it asked for instead of silently
# getting a folder under a different root.
if [ -n "${SCHEDULER_HOME:-}" ]; then
    tasks_root_default="$scheduler_home/tasks"
else
    tasks_root_default="$runtime_home/scheduler/tasks"
fi
tasks_root=$(require_absolute SCHEDULER_TASKS_ROOT \
    "$(default_value SCHEDULER_TASKS_ROOT "$tasks_root_default")")

# The state folder holds the control socket, so it must be writable under
# ProtectSystem=strict.
state_dir=$(require_absolute SCHEDULER_STATE_DIR \
    "$(default_value SCHEDULER_STATE_DIR "$scheduler_home/state")")

# The repository the daily task commits into. Its .git and .gitignore are granted
# write access, so both must exist before the unit starts: systemd refuses to
# bind-mount a missing path. The default is the product workspace, which is a
# reasonable guess rather than a site value; a host whose work repository lives
# elsewhere passes SCHEDULER_WORK_REPO explicitly, and install.sh refuses to
# install when the derived default does not exist.
work_repo=$(require_absolute SCHEDULER_WORK_REPO \
    "$(default_value SCHEDULER_WORK_REPO "$topsailai_home/workspace")")

# reflection_dir_default prints the skill folder the daily task maintains,
# discovered from the host when the operator did not name one.
#
# The folder is operator content under the runtime home, reached through a skill
# view whose name differs per host: on this host skills-dev is a symlink to the
# topsailai-skills checkout, on another host the view is named differently or
# absent. Naming one host's view in the default would put a site value in a
# published repository, so the folder is found by its own name instead: the
# ai-reflection directory of the ai-self-improvement-for-coding skill, at either
# the view/category/skill or the category/skill depth.
#
# A host with no skill tree falls back to the install-root default, which does
# not exist; the template's `-` prefix makes systemd ignore it and install.sh
# refuses it, so a host without a skill tree still starts the scheduler.
reflection_dir_default() {
    for candidate in \
        "$runtime_home"/skills/*/*/ai-self-improvement-for-coding/ai-reflection \
        "$runtime_home"/skills/*/ai-self-improvement-for-coding/ai-reflection; do
        if [ -d "$candidate" ]; then
            printf '%s' "$candidate"
            return 0
        fi
    done
    printf '%s' "$scheduler_home/skills/ai-reflection"
}

# The skill folder the daily task maintains. Granted as a directory rather than a
# single file because its rule list may not exist yet.
reflection_dir=$(require_absolute SCHEDULER_REFLECTION_DIR \
    "$(default_value SCHEDULER_REFLECTION_DIR "$(reflection_dir_default)")")

# reflection_git_dir_default prints the .git directory of the repository that
# owns the reflection folder, found by walking up from it.
#
# The daily task commits the promoted rule list into that repository, and a
# commit writes .git/index, .git/HEAD and the refs, so the folder grant alone
# leaves the commit failing with EROFS. The repository is derived from the
# folder rather than named by a second variable, because the two must agree: a
# .git grant for a different repository would leave the unit looking correct
# while the commit still failed.
#
# The walk must run on the resolved path. An unresolved path through a symlink
# would find the .git of the directory the link lives in (on this host /work)
# instead of the repository the skill tree belongs to.
#
# A folder that is not inside a repository falls back to "$1/.git", which does
# not exist; the template's `-` prefix makes systemd ignore a missing path, so a
# host without a skill repository still starts.
reflection_git_dir_default() {
    dir=$1
    while [ -n "$dir" ] && [ "$dir" != "/" ]; do
        if [ -e "$dir/.git" ]; then
            printf '%s' "$dir/.git"
            return 0
        fi
        dir=$(dirname -- "$dir")
    done
    printf '%s' "$1/.git"
}

# systemd resolves ReadWritePaths entries, so the reflection folder is granted in
# its resolved form: on this host the skill tree is reached through a symlink
# (skills-dev -> the topsailai-skills checkout), and granting the unresolved path
# would bind-mount the wrong inode. A path that does not exist yet is left as
# written, because the template's `-` prefix makes systemd ignore it.
if [ -d "$reflection_dir" ]; then
    reflection_dir=$(CDPATH= cd -- "$reflection_dir" && pwd -P)
fi
reflection_git_dir=$(reflection_git_dir_default "$reflection_dir")

# cli_dir_default prints the folder holding the topsailai CLI the provider
# invokes by name.
#
# The provider runs `topsailai workspace agent ...` by name, so the unit's PATH
# must contain a folder that really holds that executable. The previous default
# was $topsailai_bin_dir, on the reasoning that the product keeps every
# executable in one directory. That reasoning only holds on a host where the CLI
# is installed into the install root: measured 2026-12-14, /topsailai/bin held
# topsailai-data and topsailai_scheduler and no topsailai at all, so a unit
# rendered from the default started and then failed every task with
# "topsailai: not found". The deployed unit on this host only worked because it
# had been edited by hand to name a different folder.
#
# So the default is resolved from the host instead of assumed:
#
#   1. $topsailai_bin_dir/topsailai, when it is executable. This is the
#      documented install layout, so it wins when the CLI really is installed
#      there.
#   2. the directory of the topsailai found on PATH, which is where a host that
#      runs the CLI from a source checkout keeps it.
#   3. otherwise a hard error naming TOPSAILAI_CLI_DIR, because emitting a PATH
#      entry that does not contain the CLI installs a unit that fails at run
#      time, and a failure at install time is the only one an operator can act
#      on.
#
# An explicit TOPSAILAI_CLI_DIR is not probed: it is the operator's assertion
# about the host, and the renderer checks only its shape, like every other
# value. The default is the script's own guess, so the script must prove it.
cli_dir_default() {
    if [ -x "$topsailai_bin_dir/topsailai" ]; then
        printf '%s' "$topsailai_bin_dir"
        return 0
    fi
    found=$(command -v topsailai 2>/dev/null || true)
    if [ -n "$found" ]; then
        dirname -- "$found"
        return 0
    fi
    echo "render-unit: cannot find the topsailai CLI the provider invokes by name" >&2
    echo "render-unit: looked for an executable at $topsailai_bin_dir/topsailai and on PATH" >&2
    echo "render-unit: pass TOPSAILAI_CLI_DIR=<folder holding topsailai> to name it" >&2
    exit 1
}

# The CLI folder is resolved in two steps rather than as one nested substitution.
# A fallible call inlined inside another substitution does not stop the caller:
# the inner subshell exits, the outer function still runs, and the script goes on
# with an empty value. Assigning first makes the failure the assignment's own
# exit status, which `set -e` acts on.
if [ -n "${TOPSAILAI_CLI_DIR:-}" ]; then
    cli_dir=$(require_absolute TOPSAILAI_CLI_DIR "$TOPSAILAI_CLI_DIR")
else
    cli_dir_resolved=$(cli_dir_default)
    cli_dir=$(require_absolute TOPSAILAI_CLI_DIR "$cli_dir_resolved")
fi

# --print-cli-dir prints the resolved folder and exits, so a caller that needs
# the same answer reuses this resolution instead of copying it. The package build
# is that caller: it bakes the answer into the package so an install on this host
# needs no variable. A second copy of the resolution order in the Makefile would
# drift from this one, and the two would disagree exactly when a host changes.
#
# It exits before the remaining values are resolved, because those are unit
# content rather than the CLI folder, and a caller asking only for the folder
# must not fail on an unrelated value.
if [ "${1:-}" = "--print-cli-dir" ]; then
    printf '%s\n' "$cli_dir"
    exit 0
fi

# The folder the control socket lives in. The product anchors the socket to the
# home directory ($HOME/.topsailai/scheduler.sock), not to the install root, so
# this default must follow the same rule or the unit would grant write access to
# a folder the daemon never writes. The value is resolved through symlinks
# because systemd resolves ReadWritePaths entries: on this host /root/.topsailai
# is a symlink to /work/hosts/.topsailai, and granting the unresolved path would
# bind-mount the wrong inode.
#
# An explicit SCHEDULER_SOCKET_DIR wins, so a host that overrides
# SCHEDULER_CONTROL_SOCKET can point this at the folder it actually uses.
socket_dir=$(require_absolute SCHEDULER_SOCKET_DIR \
    "$(default_value SCHEDULER_SOCKET_DIR "$(default_value HOME /root)/.topsailai")")

# The run root holds the task files and the run workspaces a task's YAML names.
# It is the parent of the tasks folder, so one grant covers both. A task may name
# a workspace anywhere, so this is a folder grant rather than a single path.
run_root=$(require_absolute SCHEDULER_RUN_ROOT \
    "$(default_value SCHEDULER_RUN_ROOT "$(dirname -- "$tasks_root")")")

# systemd resolves ReadWritePaths entries, so a path reached through a symlink
# must be granted in its resolved form or the bind mount lands on the wrong
# inode. The socket folder is the one that is a symlink on this host, so it is
# resolved here; a path that does not exist yet is left as written, because
# install.sh creates it and systemd only needs the final path to exist at start.
if [ -d "$socket_dir" ]; then
    socket_dir=$(CDPATH= cd -- "$socket_dir" && pwd -P)
fi

rendered=$(sed \
    -e "s|@TOPSAILAI_BIN_DIR@|$topsailai_bin_dir|g" \
    -e "s|@SCHEDULER_HOME@|$scheduler_home|g" \
    -e "s|@SCHEDULER_TASKS_ROOT@|$tasks_root|g" \
    -e "s|@SCHEDULER_STATE_DIR@|$state_dir|g" \
    -e "s|@SCHEDULER_SOCKET_DIR@|$socket_dir|g" \
    -e "s|@SCHEDULER_RUN_ROOT@|$run_root|g" \
    -e "s|@SCHEDULER_WORK_REPO@|$work_repo|g" \
    -e "s|@SCHEDULER_REFLECTION_DIR@|$reflection_dir|g" \
    -e "s|@SCHEDULER_REFLECTION_GIT_DIR@|$reflection_git_dir|g" \
    -e "s|@TOPSAILAI_CLI_DIR@|$cli_dir|g" \
    "$template")

# A placeholder that survived substitution means the template grew a token this
# script does not know about. Emitting it would install a unit with a literal
# @NAME@ path, which systemd accepts and then fails to start. The check runs
# before anything is written to stdout, so a broken render never reaches the
# caller as if it were valid.
if printf '%s\n' "$rendered" | grep -q '@[A-Z_]*@'; then
    echo "render-unit: unsubstituted placeholder remains in the rendered unit" >&2
    printf '%s\n' "$rendered" | grep -n '@[A-Z_]*@' >&2
    exit 1
fi

printf '%s\n' "$rendered"
