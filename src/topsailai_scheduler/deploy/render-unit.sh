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
# Every value has a default, so a bare run produces a complete unit. An explicit
# value in the environment always wins, so an existing caller that passes all six
# variables keeps working unchanged.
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

# The install root is the one value everything else derives from. The default is
# the product's documented install prefix, not the ambient value: the product's
# own resolution would fall back to $HOME/.topsailai, and an inherited value
# would silently install to the wrong tree.
topsailai_home=$(require_absolute TOPSAILAI_HOME "$(default_value TOPSAILAI_HOME /topsailai)")

# The executable directory is a sibling of the scheduler folder, not a child of
# it, because the product keeps one bin directory for every component.
topsailai_bin_dir=$(require_absolute TOPSAILAI_BIN_DIR \
    "$(default_value TOPSAILAI_BIN_DIR "$topsailai_home/bin")")

# The scheduler's own folder, which is the value the human named as
# "TOPSAILAI_HOME/scheduler".
scheduler_home=$(require_absolute SCHEDULER_HOME \
    "$(default_value SCHEDULER_HOME "$topsailai_home/scheduler")")

# Tasks live outside the code tree. Keeping them under the scheduler folder means
# one directory holds everything the scheduler owns, so a backup or a removal
# touches one path.
tasks_root=$(require_absolute SCHEDULER_TASKS_ROOT \
    "$(default_value SCHEDULER_TASKS_ROOT "$scheduler_home/tasks")")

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

# The skill folder the daily task maintains. Granted as a directory rather than a
# single file because its rule list may not exist yet.
reflection_dir=$(require_absolute SCHEDULER_REFLECTION_DIR \
    "$(default_value SCHEDULER_REFLECTION_DIR "$scheduler_home/skills/ai-reflection")")

# The folder holding the topsailai CLI the provider invokes by name. It is the
# same executable directory the scheduler binary is installed into, because the
# product keeps every executable in one place.
cli_dir=$(require_absolute TOPSAILAI_CLI_DIR \
    "$(default_value TOPSAILAI_CLI_DIR "$topsailai_bin_dir")")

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
