---
maintainer: AI
workspace: "."
ProjectFolder: "."
ProjectRootFolder: "../.."
ProjectCode: COMMAND
programming_language: python
---

# Command provider

A provider for the scheduler that runs the executable a task names and reports
whether that process is still alive. It is the production counterpart of
`providers/mock`: the same protocol and the same execution model, without the
mock's test-only shortcuts.

This is an independent project. It does not import scheduler code and the
scheduler does not import it. The only thing shared is the protocol.

## What it is for

- Running a scheduled task that is a plain command rather than an agent: a
  reminder script, a cleanup job, a report generator.
- Giving a task `launcher: command` a provider that actually runs `command` and
  `args`. The default provider launches an agent and ignores `command`.

## What it is not

- It is not a task runner with retries, queues or scheduling. The scheduler
  owns scheduling.
- It does not judge success. It reports whether the process is alive and, once
  it has ended, the exit status it produced. Whether that status means the work
  was good is the task's Markdown content's business.

## Layout

```text
scheduler-provider-command/
├── bin/scheduler-provider-command  the executable the scheduler runs
├── tests/test_command.py
└── README.md
```

The scheduler addresses a provider by its executable path, so this file can be
named and placed however you like; the path is what a task or
`SCHEDULER_DEFAULT_PROVIDER_PATH` must give.

## Protocol

Three operations, each a short exchange. One JSON document on stdin, one JSON
document on stdout, diagnostics on stderr.

### start

Request:

```json
{
  "protocol_version": 1,
  "task_id": "reminders/sessions",
  "task_path": "/tasks/reminders/sessions.md",
  "task_dir": "/tasks/reminders",
  "workspace": "/work/workspace",
  "command": "/usr/bin/python3",
  "args": ["/work/workspace/cli/topsailai-reminder.py", "sessions"],
  "env": {"EXTRA": "value"},
  "timeout_ms": 1800000
}
```

Reply:

```json
{
  "protocol_version": 1,
  "run_id": "69972c64f0664d3487b00753643dd86d",
  "pid": 1044355,
  "detail": "started /usr/bin/python3"
}
```

`run_id` is required. Without it a later `poll` cannot be answered.

`command` is required here. The `command` launcher always supplies one, so an
empty value is a task that selected this provider without naming what to run;
that is refused rather than turned into a no-op.

### poll

Request:

```json
{"protocol_version": 1, "run_id": "69972c64f0664d3487b00753643dd86d"}
```

Reply:

```json
{"state": "running", "exit_code": 0, "detail": "pid 1044355 alive"}
```

`state` is one of `running`, `finished` or `unknown`. There is deliberately no
`succeeded`: the provider reports whether the process is alive, not whether the
work was good.

`unknown` is an honest answer, not a failure. This provider returns it with
`"reason": "no_record"` when it has no record of the run, for example after its
state folder was cleared. The reason lets the scheduler clear a stale lock
record instead of treating the task as busy forever.

### stop

Request:

```json
{"protocol_version": 1, "run_id": "69972c64f0664d3487b00753643dd86d"}
```

No output is required. Stopping a run the provider has lost succeeds, because
the desired state is already reached and failing would make a stop impossible to
complete.

## How a run is executed

`start` writes a small shell script and launches it with `start_new_session`, so
the run gets its own process group. That matters twice: the run survives this
provider exiting, and `stop` can signal the whole group so a task's own children
end with it.

The script records the exit status to a file. `poll` reads that file when it
exists, and otherwise checks whether the pid is alive.

`stop` sends SIGTERM to the group and waits up to five seconds; a run that
ignores SIGTERM is then killed with SIGKILL. Without the escalation a run that
traps SIGTERM would survive the stop call and keep working after the scheduler
believed it had ended.

## State folder

Run records live in `COMMAND_PROVIDER_STATE_DIR`, defaulting to
`{TOPSAILAI_HOME}/scheduler-provider-command`. Each run gets a `<run_id>.json`
record, a `<run_id>.sh` script, a `<run_id>.exit` status file, a `<run_id>.out`
output file and a `<run_id>.request.json` wire document.

Records older than `COMMAND_PROVIDER_STATE_RETENTION_DAYS` (default 7) are
removed on the next start, together with their script, status, output and
request files. A record whose process group is still alive is kept however old
it looks, because deleting it would make a running task unobservable.

The scheduler does not manage this folder. Clearing it is safe: runs already
started keep running, and `poll` then reports `unknown` with `no_record`.

## Environment

| Variable | Default | Meaning |
|---|---|---|
| `COMMAND_PROVIDER_STATE_DIR` | `{TOPSAILAI_HOME}/scheduler-provider-command` | Where run records are kept. |
| `COMMAND_PROVIDER_STATE_RETENTION_DAYS` | `7` | How long a finished run's record is kept. |
| `TOPSAILAI_HOME` | `~/.topsailai` | Where the default state folder is resolved. |

## Running the tests

```bash
python3 tests/test_command.py
```

The tests use a temporary state folder per test and clean up any process they
started.
