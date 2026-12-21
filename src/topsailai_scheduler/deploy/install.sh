#!/bin/sh
# Install the scheduler as a systemd unit.
#
# What this script owns, and why each part is here rather than left to the
# operator:
#
#   1. the binary lands in the product's executable directory, outside every git
#      checkout, so `make clean` cannot delete the unit's ExecStart target;
#   2. the provider lands beside the scheduler's own files, because the unit
#      names it by absolute path and `run` exits without it;
#   3. the unit is rendered from the template and installed, so the deployed
#      configuration is reviewable in the repository instead of existing only on
#      the host;
#   4. the ReadWritePaths targets are checked before the unit is installed,
#      because systemd refuses to bind-mount a missing path and the failure
#      appears only at start time.
#
# Usage:
#   sh deploy/install.sh                 # install with the defaults
#   sh deploy/install.sh --dry-run       # print every action, change nothing
#   sh deploy/install.sh --prefix /opt/x # install under a different root
#   sh deploy/install.sh --no-start      # install and enable, do not start
#
# Defaults, all overridable through the environment as well as the flags:
#
#   TOPSAILAI_HOME=/topsailai            install root
#   TOPSAILAI_BIN_DIR=$TOPSAILAI_HOME/bin        executable directory
#   SCHEDULER_HOME=$TOPSAILAI_HOME/scheduler     the scheduler's own folder
#   TOPSAILAI_RUNTIME_HOME               runtime home, resolved as an explicit
#                                        value, then TOPSAILAI_HOME, then
#                                        $HOME/.topsailai, then /topsailai
#
# The tasks folder follows the runtime home, not the install root, because the
# two are different facts: the executable is installed under /topsailai while the
# product keeps operator content under $HOME/.topsailai. Deriving the tasks
# folder from the install root named /topsailai/scheduler/tasks, which does not
# exist, while the daemon and the deployed unit used
# /root/.topsailai/scheduler/tasks. An explicit SCHEDULER_HOME still decides the
# tasks folder, so a caller that names the scheduler folder keeps that layout.
#
# The remaining unit values (state dir, work repo, reflection dir) are derived by
# render-unit.sh from the install root. Pass any of them in the environment to
# override one.
#
# The CLI folder is the exception: it is resolved from the host, because the
# provider invokes `topsailai` by name and the install root does not necessarily
# hold it. render-unit.sh looks for an executable at $TOPSAILAI_BIN_DIR/topsailai,
# then for the topsailai on PATH, and refuses when neither exists. Pass
# TOPSAILAI_CLI_DIR to name it explicitly.
#
# TOPSAILAI_HOME is an install-time input only. The rendered unit deliberately
# does NOT export it, because the scheduler provider resolves its own runtime
# home from that variable and looks for per-session artifacts under
# {home}/workspace/task. On this host it resolves to /root/.topsailai (a symlink
# to /work/hosts/.topsailai) where 3887 session artifacts live, while
# /topsailai/workspace/task holds 0. Exporting it into the unit would move the
# provider's artifact lookup to an empty folder and break run supervision. The
# install layout and the runtime home are two different facts; see render-unit.sh.

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_home=$(CDPATH= cd -- "$script_dir/.." && pwd)

dry_run=0
do_start=1
prefix=${TOPSAILAI_HOME:-/topsailai}

usage() {
    cat <<'USAGE'
Usage: sh deploy/install.sh [options]

Options:
  --prefix <dir>   Install root. Default: /topsailai
  --dry-run        Print every action without changing anything
  --no-start       Install and enable the unit, but do not start it
  -h, --help       Show this help

Environment overrides: TOPSAILAI_HOME, TOPSAILAI_RUNTIME_HOME, TOPSAILAI_BIN_DIR,
SCHEDULER_HOME, SCHEDULER_TASKS_ROOT, SCHEDULER_STATE_DIR, SCHEDULER_SOCKET_DIR,
SCHEDULER_RUN_ROOT, SCHEDULER_WORK_REPO, SCHEDULER_REFLECTION_DIR,
TOPSAILAI_CLI_DIR.
USAGE
}

while [ $# -gt 0 ]; do
    case $1 in
        --prefix)
            if [ $# -lt 2 ]; then
                echo "install: --prefix needs a value" >&2
                exit 2
            fi
            prefix=$2
            shift 2
            ;;
        --prefix=*)
            prefix=${1#--prefix=}
            shift
            ;;
        --dry-run)
            dry_run=1
            shift
            ;;
        --no-start)
            do_start=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "install: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case $prefix in
    /*) ;;
    *)
        echo "install: --prefix must be an absolute path, got: $prefix" >&2
        exit 2
        ;;
esac

bin_dir=${TOPSAILAI_BIN_DIR:-$prefix/bin}
scheduler_home=${SCHEDULER_HOME:-$prefix/scheduler}
# The runtime home is where the product keeps operator content, and it is not the
# install root. The product resolves it in this order: an explicit
# TOPSAILAI_RUNTIME_HOME, then TOPSAILAI_HOME, then $HOME/.topsailai, then
# /topsailai. render-unit.sh implements the same order; this script resolves it
# too because it creates the tasks folder before the renderer runs, and the two
# must agree or the unit would name a folder this script never created.
#
# It is passed to the renderer explicitly. Without that, the renderer would see
# the TOPSAILAI_HOME=$prefix this script exports and take tier two, which is the
# install root, and the tasks folder would silently return to
# /topsailai/scheduler/tasks.
runtime_home=${TOPSAILAI_RUNTIME_HOME:-${TOPSAILAI_HOME:-${HOME:-/root}/.topsailai}}
case $runtime_home in
    /*) ;;
    *)
        echo "install: the runtime home must be an absolute path, got: $runtime_home" >&2
        exit 2
        ;;
esac
# The state and tasks folders are derived here as well as in render-unit.sh,
# because this script creates them before the ReadWritePaths check. Both are
# passed to the renderer explicitly, so the unit and the directories this script
# creates cannot disagree: one value, one source.
#
# The tasks folder follows the runtime home unless SCHEDULER_HOME was named
# explicitly, in which case the caller asked for that layout and keeps it.
state_dir=${SCHEDULER_STATE_DIR:-$scheduler_home/state}
if [ -n "${SCHEDULER_HOME:-}" ]; then
    tasks_root_default=$scheduler_home/tasks
else
    tasks_root_default=$runtime_home/scheduler/tasks
fi
tasks_root=${SCHEDULER_TASKS_ROOT:-$tasks_root_default}
# The socket folder follows the product's own rule: the control socket is
# anchored to the home directory, not to the install root, so this default must
# match or the unit would grant a folder the daemon never writes.
socket_dir=${SCHEDULER_SOCKET_DIR:-${HOME:-/root}/.topsailai}
# The run root is the parent of the tasks folder, so one grant covers both the
# task files and the run workspaces a task's YAML names.
run_root=${SCHEDULER_RUN_ROOT:-$(dirname -- "$tasks_root")}
unit_name=topsailai_scheduler
unit_path=/etc/systemd/system/$unit_name.service
built_binary=$project_home/bin/topsailai_scheduler
provider_src=$project_home/providers/scheduler-provider-topsailai
provider_dst=$scheduler_home/providers/scheduler-provider-topsailai
# The command provider runs the executable a task names, so a task with
# `launcher: command` works without pointing at the test-only mock. It is
# installed beside the default provider because a task selects it by absolute
# path, and a path that exists only in a checkout would break after a clean.
command_provider_src=$project_home/providers/scheduler-provider-command
command_provider_dst=$scheduler_home/providers/scheduler-provider-command

# run prints a command and, unless this is a dry run, executes it. Every mutation
# goes through here so --dry-run is a complete description of the real run rather
# than a partial one.
run() {
    if [ "$dry_run" -eq 1 ]; then
        printf 'would run: %s\n' "$*"
        return 0
    fi
    printf 'run: %s\n' "$*"
    "$@"
}

# note prints a message that is not a command.
note() {
    printf '%s\n' "$*"
}

note "install: prefix=$prefix"
note "install: bin_dir=$bin_dir"
note "install: scheduler_home=$scheduler_home"
note "install: unit=$unit_path"
if [ "$dry_run" -eq 1 ]; then
    note "install: DRY RUN, nothing will be changed"
fi

# The binary must exist before anything is installed. A unit whose ExecStart does
# not exist starts and immediately fails, and the operator sees a restart loop
# rather than a missing build.
if [ ! -f "$built_binary" ]; then
    echo "install: build output not found: $built_binary" >&2
    echo "install: run 'make build' first; this script installs, it does not build" >&2
    exit 1
fi
if [ ! -x "$built_binary" ]; then
    echo "install: build output is not executable: $built_binary" >&2
    exit 1
fi

# The provider is named by absolute path in the unit and `run` exits without it.
if [ ! -f "$provider_src/bin/scheduler-provider-topsailai" ]; then
    echo "install: provider not found: $provider_src/bin/scheduler-provider-topsailai" >&2
    exit 1
fi

# The command provider is selected by absolute path from a task, so a task that
# names it would fail at its first due time if the install omitted it.
if [ ! -f "$command_provider_src/bin/scheduler-provider-command" ]; then
    echo "install: provider not found: $command_provider_src/bin/scheduler-provider-command" >&2
    exit 1
fi

# Render first, into a temporary file. Rendering is the step that can fail on a
# bad value, and failing before any directory is created leaves the host exactly
# as it was.
tmp_unit=$(mktemp "${TMPDIR:-/tmp}/topsailai_scheduler.service.XXXXXX")
trap 'rm -f "$tmp_unit"' EXIT INT TERM

TOPSAILAI_HOME=$prefix \
TOPSAILAI_RUNTIME_HOME=$runtime_home \
TOPSAILAI_BIN_DIR=$bin_dir \
SCHEDULER_HOME=$scheduler_home \
SCHEDULER_STATE_DIR=$state_dir \
SCHEDULER_TASKS_ROOT=$tasks_root \
SCHEDULER_SOCKET_DIR=$socket_dir \
SCHEDULER_RUN_ROOT=$run_root \
    sh "$script_dir/render-unit.sh" > "$tmp_unit"
# Directories this script owns are created before the ReadWritePaths check,
# because the check exists to catch paths the script does NOT own: the work
# repository's .git and .gitignore, and the reflection folder. A state or tasks
# folder under the scheduler home is the script's own to create, so requiring the
# operator to pre-create it would make a default install fail on a fresh host.
#
# ensure_dir prints the action in a dry run and performs it otherwise, so the
# rehearsal still describes the real run.
ensure_dir() {
    if [ "$dry_run" -eq 1 ]; then
        printf 'would create: %s\n' "$1"
        return 0
    fi
    printf 'create: %s\n' "$1"
    mkdir -p "$1"
}

ensure_dir "$bin_dir"
ensure_dir "$scheduler_home"
ensure_dir "$state_dir"
ensure_dir "$tasks_root"
# The socket folder is created here too: it is the daemon's own write target, so
# a fresh host must not fail the ReadWritePaths check because the home directory
# has no .topsailai yet.
ensure_dir "$socket_dir"

# The ReadWritePaths targets must exist before the unit is installed. systemd
# refuses to bind-mount a missing path and the unit then fails to start, which
# looks like a scheduler defect rather than a missing directory. The values are
# read back from the rendered unit so this check tests what will actually be
# installed, not what this script believes it passed.
#
# A path this script just created is skipped: it exists by construction, and in a
# dry run it is reported as "would create" rather than treated as missing.
#
# A leading `-` is systemd's own marker for "grant this path when it exists,
# ignore it when it does not", so it is stripped before the existence test. The
# template uses it for the paths the daily task needs rather than the scheduler
# binary, which a host may legitimately not have yet. Stripping it here keeps
# this check testing the path systemd will actually bind-mount instead of
# testing a literal string starting with a dash, which never exists.
#
# The work repository is still refused when it is missing, and that is
# deliberate: the prefix covers a host where the daily task has no repository
# yet, not an operator who named a path that should be there. The refusal below
# is what makes a typo in SCHEDULER_WORK_REPO visible at install time.
rw_paths=$(sed -n 's/^ReadWritePaths=//p' "$tmp_unit")
missing=0
for path in $rw_paths; do
    case $path in
        -*) path=${path#-} ;;
    esac
    case $path in
        "$bin_dir"|"$scheduler_home"|"$state_dir"|"$tasks_root"|"$socket_dir"|"$run_root") continue ;;
        "$bin_dir"/*|"$scheduler_home"/*|"$state_dir"/*|"$tasks_root"/*|"$socket_dir"/*|"$run_root"/*) continue ;;
    esac
    if [ ! -e "$path" ]; then
        echo "install: ReadWritePaths target does not exist: $path" >&2
        missing=1
    fi
done
if [ "$missing" -ne 0 ]; then
    echo "install: create the missing paths, or pass SCHEDULER_WORK_REPO /" >&2
    echo "install: SCHEDULER_REFLECTION_DIR explicitly" >&2
    exit 1
fi

# The binary is copied, not symlinked. A symlink into the build output would put
# the real file back inside a git checkout, where `make clean` deletes it and
# `git status` reports it as a foreign file. The copy is what makes the unit's
# ExecStart survive a clean.
run install -m 0755 "$built_binary" "$bin_dir/topsailai_scheduler"

# The provider is a self-contained Python script that imports only the standard
# library, so copying the folder is enough; there is no sibling module to carry.
run mkdir -p "$provider_dst/bin"
run install -m 0755 "$provider_src/bin/scheduler-provider-topsailai" \
    "$provider_dst/bin/scheduler-provider-topsailai"

# The command provider is installed the same way: one self-contained script and
# its README, so a task can name it by absolute path after an install.
run mkdir -p "$command_provider_dst/bin"
run install -m 0755 "$command_provider_src/bin/scheduler-provider-command" \
    "$command_provider_dst/bin/scheduler-provider-command"
if [ -f "$command_provider_src/README.md" ]; then
    run install -m 0644 "$command_provider_src/README.md" \
        "$command_provider_dst/README.md"
fi

# The unit's Documentation= line points at {SCHEDULER_HOME}/README.md, so the
# document has to be there or the reference is dead.
if [ -f "$project_home/README.md" ]; then
    run install -m 0644 "$project_home/README.md" "$scheduler_home/README.md"
fi

# The unit is installed last, after every path it names exists. Installing it
# first would leave a unit that fails to start until the rest of the script ran.
if [ "$dry_run" -eq 1 ]; then
    note "would install rendered unit to $unit_path"
else
    install -m 0644 "$tmp_unit" "$unit_path"
    note "installed $unit_path"
fi

run systemctl daemon-reload
run systemctl enable "$unit_name"

if [ "$do_start" -eq 1 ]; then
    run systemctl restart "$unit_name"
else
    note "install: --no-start given, the unit is enabled but not started"
fi

note "install: done"
note "install: verify with: systemctl status $unit_name --no-pager"
