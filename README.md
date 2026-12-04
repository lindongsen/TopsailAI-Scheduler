[繁體中文](README.zh-TW.md)

# TopsailAI Scheduler

Keep your recurring work running on the schedule you set, without writing code
and without restarting anything.

## Who it is for

| You are | You want | Scheduler gives you |
|---|---|---|
| A person with a report that must be ready every morning | It to be produced whether or not you remembered | A job that starts on its own at the time you chose |
| Someone who tidies up files every week | The tidy-up to happen without a reminder | A weekly job that runs and leaves a record that it started |
| A small team sharing a handful of routine jobs | Everyone to see what runs and when | One place listing every job, its time, and whether it is paused |
| An operator who inherited a pile of scripts | To stop hand-starting them | Each script described once and then left to run |

## The problem

Recurring work is usually handled in one of two unsatisfying ways. Either a
person remembers to start it, which fails the week they are away, or it is
buried in a scheduling entry that nobody can read, so when something goes wrong
no one can tell whether the job even began.

Both approaches share a worse problem: when a job overruns, the work it started
keeps going. A second copy starts on the next round, and now two of the same job
are running against the same files.

## What Scheduler does

You describe each recurring job as a small set of plain files in a folder: when
it should run, and what it should do. That is the whole setup. Scheduler then
starts each job at its time, keeps a second copy from starting while the first is
still working, stops a job that runs past its limit, and tells you whether it
started and whether it is still going.

Adding a job means adding files. Removing a job means deleting files. Nothing is
rebuilt and nothing is restarted.

## Three ways people use it

**A report that is waiting when you arrive.** You describe a job that runs at
seven each morning. You stop thinking about it. On the morning it fails, you can
see that it started and how long it ran, so you know where to look.

**A weekly tidy-up that never gets forgotten.** Files that pile up during the
week are archived on Sunday night. Because a job already running is skipped
rather than queued, a slow week does not leave three tidy-ups fighting over the
same folder.

**Routine work handed to an assistant.** A job can ask an assistant to carry out
the work rather than running a fixed command. Scheduler does not judge the
result; it makes sure the work starts on time and that nothing is left running
afterwards.

## The journey

```mermaid
flowchart LR
    A["You describe a recurring job"] --> B["It starts at the time you set"]
    B --> C["You see that it started"]
    C --> D["The work is done"]
    B --> E["It runs past its limit"]
    E --> F["It is stopped with everything it started"]
```

## What makes it different

**It never claims your work succeeded.** Scheduler answers two questions: did the
job start, and is it still running. Whether the work was any good is defined by
the job itself, in the instructions you wrote. A tool that reports success on
your behalf is a tool that can be wrong about your work.

**A job that overruns is stopped completely.** The stop reaches everything the
job started, so a long run cannot leave helpers behind that keep working after
the job was supposedly ended.

**A job already running is skipped, not queued.** Queuing looks helpful and
behaves badly: a job that takes longer than its interval accumulates a backlog
that runs all at once.

**Missed runs are not replayed.** If the machine was off at the scheduled time,
that round is gone, the same way a calendar reminder does not fire late.

**Changing your jobs needs no restart.** Edits take effect on the next look at
the folder, so you can add a job while everything else keeps running.

## What you can do today

- Describe a job with a time and an instruction, and have it run unattended.
- Group jobs into folders that mean something to you; the grouping is yours and
  does not affect when anything runs.
- Pause a job without deleting it, so it stays visible and simply stops running.
- Start a job by hand when you want it now, and watch it finish.
- Ask for a check of every job before trusting a change, and be told exactly
  which one is wrong and why.
- See, for every job, whether it is running, when it last started, and whether it
  is paused.
- Stop a job that is running, and have everything it started stop with it.
- Read a record of what happened, kept to a bounded size so it cannot fill a disk.

## Supported platforms

Linux and macOS. Windows is not supported by this build: stopping a job that
overruns depends on ending the whole group of processes the job started, and that
step is not implemented for Windows. Everything else would work there, but a
scheduler that cannot reliably stop an overrunning job is not one to trust with
recurring work.

## Status

Available. The behaviour described above is implemented and covered by tests,
including the cases where a job is invalid, paused, already running, or stopped
mid-run.

## License

MIT. See LICENSE. Questions and reports are welcome through the repository's
issue tracker.

Developers: see src/topsailai_scheduler/README.md.
