# Native OpenROAD baselines

Run commands from the TaiWei-Pin-3D checkout. The comparison and snapshot commands below do not run synthesis, placement or routing. The variant names are examples. A missing report or reference fails the comparison.

## Compare existing results

Use two independent native OpenROAD evaluations for a third-party experiment. Keep the design, platform, constraints, evaluator, seeds and downstream stages fixed. Vary only the stage under evaluation.

```bash
python3 util/compare_eval_baselines.py --tech nangate45_3D --case swerv_wrapper \
  --ord-flow-variant candidate --reference-variant baseline
```

This reads `reports/<tech>/<case>/<variant>/openroad_eval.json` for each side. The reference variant implies `--openroad-only`, requires a distinct file and cannot initialize CI limits. The comparator checks each reference metric using its declared direction and a default absolute tolerance of `1e-9`. Any regression fails, including trade-offs that improve a different metric. A pass only means that the selected limits were met. It does not prove logical equivalence, signoff or that both runs used identical inputs.

For reviewed CI limits, use the native path alone or the existing licensed contract.

```bash
python3 util/compare_eval_baselines.py --openroad-only --tech nangate45_3D \
  --case gcd --ord-flow-variant candidate
python3 util/run_internal_ci.py --compare-only --flow ord --tech nangate45_3D \
  --case gcd --ord-flow-variant candidate
```

- `--openroad-only` uses only the OpenROAD report. In a new CI run it skips Cadence header tests and passes `--run-only` to the experiment runner.
- `--flow ord` alone also requires the Innovus evaluation of the OpenROAD result. `--flow cds` uses the Cadence origin. The default selects both supported origins. `--research-cds-openroad-eval` adds a non-blocking research path.
- Smoke mode selects GCD unless `--case` is given. Use `full` to include all matched cases. The default variants are `ORD_CI__ord` and `ORD_CI__cds`.
- Omitting `--compare-only` from the CI wrapper checks references before launching experiments. The runner caches successful tasks by flow, technology and case. CI rejects an unchanged report after a run request. Inspect the corresponding `run_logs/status/` entry before scheduling a fresh run.

## Freeze experiment inputs

Use the same environment as the proposed run. Keep the output outside the TaiWei checkout. Each create operation requires a new filename.

```bash
source ./env.sh
python3 util/baseline_snapshot.py create /tmp/swerv-baseline-v1.json \
  --tech nangate45_3D --case swerv_wrapper --variant baseline
python3 util/baseline_snapshot.py verify /tmp/swerv-baseline-v1.json
```

The versioned manifest stores Git revisions, the 2D and 3D output of `ord-show-config`, hashes of case configuration files, and the versions and SHA-256 hashes of the selected OpenROAD and Yosys binaries. It records the parent TaiWei, ORFS and tool checkouts when present. Capture fails on local changes by default. For a development candidate, add `--allow-dirty` to record file status and content digests, including new non-ignored scripts. Keep the matching patch and new files with the candidate. A digest alone cannot restore them.

Use repeatable `--input FILE` arguments for additional scripts, external tool binaries, ignored technology inputs, exchanged DEF/Verilog/SDC files, an exchange manifest and receipt, or a completed evaluation JSON. Relative paths start at the flow root. Absolute external paths must remain available at verification. A clean commit covers Git-tracked files. Ignored files outside the recorded configuration and external dependencies require explicit inclusion.

Verify the manifest again in the run environment. A mismatch returns a nonzero status and identifies the changed sections. Record the printed SHA-256 in a trusted release record. The manifest is unsigned and only describes what was present when captured. It cannot establish the provenance of an older run.

## Promote reviewed results

Ordinary comparisons are read-only. `--no-sync-missing` is accepted for compatibility. Only a deliberate `--seed-missing` writes absent CI limits. Use it after reviewing the native report, input snapshot, DRC, timing and other correctness checks.

```bash
python3 util/compare_eval_baselines.py --openroad-only --tech nangate45_3D \
  --case swerv_wrapper --ord-flow-variant baseline --seed-missing
python3 -m json.tool designs/nangate45_3D/swerv_wrapper/ci/ord/openroad_eval.json
```

Review the new file before committing it. Existing limits are never overwritten. Validation failures on supported paths prevent initialization for the batch. The baseline retains evaluator identity, units, values and comparison directions. Paths and report timestamps are excluded.

Native reports require complete finite metrics with known matching units, including setup and hold counts. New native limits require all hold timing fields and both [timing coverage checks](evaluation.md). Two compatibility cases have reduced coverage.

- Existing eleven-metric GCD limits have no units. They emit a warning and comparisons against them require zero OpenROAD hold violations. Check the historical units before interpreting the result.
- Archived OpenROAD reports may omit the entire hold slack and TNS group or both `check_setup` counts only when re-extracted with a verified `--openroad-time-unit ns` or `ps`. A reference missing either group emits a warning. A reference missing hold timing also requires zero hold violations on both sides. These reports cannot seed new limits or satisfy a reference containing the missing fields.
