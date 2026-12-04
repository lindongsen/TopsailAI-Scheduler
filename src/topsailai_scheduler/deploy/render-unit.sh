#!/bin/sh
# Render the systemd unit from its template.
#
# The unit cannot carry machine-specific paths, because the repository is
# published and a path that is correct on one host is wrong everywhere else.
# The template therefore holds @PLACEHOLDER@ tokens and this script substitutes
# them from the environment.
#
# Every placeholder is required. A missing value is a hard error rather than a
# silent default, because a unit that starts with the wrong tasks folder or the
# wrong provider path runs the wrong work and reports nothing unusual.
#
# Usage:
#   SCHEDULER_HOME=/srv/scheduler \
#   SCHEDULER_TASKS_ROOT=/srv/scheduler/tasks \
#   SCHEDULER_STATE_DIR=/var/lib/scheduler \
#   SCHEDULER_WORK_REPO=/srv/work \
#   SCHEDULER_REFLECTION_DIR=/srv/skills/ai-reflection \
#   TOPSAILAI_CLI_DIR=/srv/bin \
#   sh deploy/render-unit.sh > /tmp/topsailai_scheduler.service
#
# Then review the output and install it:
#   sudo cp /tmp/topsailai_scheduler.service /etc/systemd/system/
#   sudo systemctl daemon-reload
#   sudo systemctl enable --now topsailai_scheduler

set -eu

template_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
template="$template_dir/topsailai_scheduler.service.in"

if [ ! -f "$template" ]; then
    echo "render-unit: template not found: $template" >&2
    exit 1
fi

# require fails loudly when a placeholder has no value.
require() {
    name=$1
    eval "value=\${$name:-}"
    if [ -z "$value" ]; then
        echo "render-unit: $name is not set" >&2
        echo "render-unit: the unit cannot be rendered without it, because a" >&2
        echo "render-unit: wrong value would run the wrong work silently" >&2
        exit 1
    fi
    case $value in
        /*) ;;
        *)
            echo "render-unit: $name must be an absolute path, got: $value" >&2
            exit 1
            ;;
    esac
    printf '%s' "$value"
}

scheduler_home=$(require SCHEDULER_HOME)
tasks_root=$(require SCHEDULER_TASKS_ROOT)
state_dir=$(require SCHEDULER_STATE_DIR)
work_repo=$(require SCHEDULER_WORK_REPO)
reflection_dir=$(require SCHEDULER_REFLECTION_DIR)
cli_dir=$(require TOPSAILAI_CLI_DIR)

rendered=$(sed \
    -e "s|@SCHEDULER_HOME@|$scheduler_home|g" \
    -e "s|@SCHEDULER_TASKS_ROOT@|$tasks_root|g" \
    -e "s|@SCHEDULER_STATE_DIR@|$state_dir|g" \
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
