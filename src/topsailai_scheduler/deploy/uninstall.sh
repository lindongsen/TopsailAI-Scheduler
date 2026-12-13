#!/bin/sh
# Remove the scheduler systemd unit.
#
# What this script removes, and what it deliberately leaves alone:
#
#   removed: the unit file, the enablement symlink, and the installed binary.
#   kept:    the scheduler's own folder, which holds the task tree, the state
#            folder and the provider. Those are data, not installation, and a
#            removal that deleted them would destroy scheduled work.
#
# Usage:
#   sh deploy/uninstall.sh               # stop, disable and remove the unit
#   sh deploy/uninstall.sh --dry-run     # print every action, change nothing
#   sh deploy/uninstall.sh --prefix /opt/x
#   sh deploy/uninstall.sh --purge       # also remove the scheduler folder
#
# --purge is opt-in and prints what it will delete before deleting it, because
# the task tree under {SCHEDULER_HOME}/tasks is the operator's content.

set -eu

dry_run=0
purge=0
prefix=${TOPSAILAI_HOME:-/topsailai}

usage() {
    cat <<'USAGE'
Usage: sh deploy/uninstall.sh [options]

Options:
  --prefix <dir>   Install root. Default: /topsailai
  --dry-run        Print every action without changing anything
  --purge          Also remove the scheduler folder (tasks, state, provider)
  -h, --help       Show this help
USAGE
}

while [ $# -gt 0 ]; do
    case $1 in
        --prefix)
            if [ $# -lt 2 ]; then
                echo "uninstall: --prefix needs a value" >&2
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
        --purge)
            purge=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "uninstall: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case $prefix in
    /*) ;;
    *)
        echo "uninstall: --prefix must be an absolute path, got: $prefix" >&2
        exit 2
        ;;
esac

bin_dir=${TOPSAILAI_BIN_DIR:-$prefix/bin}
scheduler_home=${SCHEDULER_HOME:-$prefix/scheduler}
unit_name=topsailai_scheduler
unit_path=/etc/systemd/system/$unit_name.service

run() {
    if [ "$dry_run" -eq 1 ]; then
        printf 'would run: %s\n' "$*"
        return 0
    fi
    printf 'run: %s\n' "$*"
    "$@"
}

note() {
    printf '%s\n' "$*"
}

note "uninstall: unit=$unit_path"
note "uninstall: bin_dir=$bin_dir"
note "uninstall: scheduler_home=$scheduler_home"
if [ "$dry_run" -eq 1 ]; then
    note "uninstall: DRY RUN, nothing will be changed"
fi

# disable --now stops the unit and removes the enablement symlink in one step.
# It is skipped when the unit is not installed, because systemctl would fail and
# the rest of the removal would not run.
if [ -f "$unit_path" ]; then
    run systemctl disable --now "$unit_name"
    run rm -f "$unit_path"
    run systemctl daemon-reload
    run systemctl reset-failed "$unit_name"
else
    note "uninstall: no unit at $unit_path, skipping the service steps"
fi

# The installed binary is removed because it is an installation artifact. The
# build output in the project folder is untouched: it belongs to the checkout.
if [ -f "$bin_dir/topsailai_scheduler" ]; then
    run rm -f "$bin_dir/topsailai_scheduler"
else
    note "uninstall: no installed binary at $bin_dir/topsailai_scheduler"
fi

if [ "$purge" -eq 1 ]; then
    note "uninstall: --purge will delete $scheduler_home (tasks, state, provider)"
    if [ -d "$scheduler_home" ]; then
        run rm -rf "$scheduler_home"
    else
        note "uninstall: $scheduler_home does not exist"
    fi
else
    note "uninstall: kept $scheduler_home (tasks, state, provider); use --purge to remove it"
fi

note "uninstall: done"
