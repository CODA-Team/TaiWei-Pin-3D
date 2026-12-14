# Running and monitoring experiments

Use the [single-design launcher](gcd.md) for experiments that need a particular variant or checkpoint. Use [run_experiments.py](../run_experiments.py) to select case wrappers, dispatch jobs and track their status. Run commands from the flow repository root.

## Select a case

Check the task list before launching. Omitting selectors expands the run to the preset flows, technologies or cases. This selection should list one task.

```bash
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --run-only --list
```

| Mode | What runs |
| --- | --- |
| `--run-only` | The case's `run.sh` including native final reporting. Use this for the open-source GCD run. |
| `--eval-only` | The case's `eval.sh` on existing results. This requires Innovus for both flow origins. |
| Neither flag | Run and then evaluate. An OpenROAD result goes to `cds-final`. A Cadence result goes to `cds-restore`. |

The batch runner tracks a single status record per **flow, technology and case**. Variants and evaluation modes share that record. A successful task can be skipped even if you change the variant or switch to evaluation. For an independent rerun or evaluation, use the [case and stage wrappers](../test/README.md#common-wrappers) directly.

## Run locally or on an SSH host

Choose one of these commands. `--jobs` limits concurrent tasks and defaults to 9. `NUM_CORES` sets the tool thread budget for one run. Use resources allowed by the host or scheduler.

```bash
NUM_CORES=4 python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --run-only --jobs 1
```

For remote dispatch, replace `node-a` with an authorized SSH host that can see the same checkout, tools and run directories. Additional host names follow `--host-list` separated by spaces. `--max-jobs-per-host` defaults to one.

```bash
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --run-only \
  --jobs 1 --host-list node-a --max-jobs-per-host 1
```

The scheduler launches detached workers and continues polling. Interrupting the scheduler leaves launched workers running. Repeat the same launch command to submit outstanding work. It skips successful tasks and active dispatches and retries failed tasks. A monitor only checks existing submissions.

## Check progress

```bash
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --show-status --all-status
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd --monitor --status-interval 10 --all-status
```

`--show-status` prints one snapshot. `--monitor` waits for all selected tasks to reach a terminal state. Both default to active task details unless `--all-status` is set. The scheduler can finish with failed tasks. Check for `ok` on each task and inspect the final report for timing and routing violations.

| File relative to the repository | What to inspect |
| --- | --- |
| `run_logs/status/ord__nangate45_3D__gcd.json` | Current status, phase, host and `dispatch_job_id` |
| `run_logs/dispatch/ord/nangate45_3D/gcd/` | Wrapper script, state, phase, exit code and PID for that exact dispatch |
| `run_logs/nangate45_3D/ord/run/gcd_run.log` | Implementation output |
| `run_logs/nangate45_3D/ord/eval/gcd_eval.log` | Additional evaluation output when requested |

A worker marked `running` whose recorded process has disappeared can be marked `failed` on synchronization. Use the bound dispatch ID to distinguish it from earlier attempts. The management commands use the stored host and dispatch record and ignore `--host-list`.

## Stop a submission

Check the status first. To stop one specific submission, set `job_id` to the exact active `job=` value from the status output. This is the runner's dispatch ID. A cluster scheduler may also assign its own allocation ID.

```bash
python3 run_experiments.py --flow ord --tech nangate45_3D --case gcd \
  --kill-job "${job_id:?Set job_id from the current status first}"
```

`--kill-running` targets **every active job matching the filters**. A stopped job is marked failed. Check the status and the last stage log before retrying.
