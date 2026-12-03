# FP16 export of all 60 layers of Gemma 4 31B stopped by the swap limit (#766)

The one attempt of #766 stopped in its first stage, the export of the FP16 asset of all 60 layers (`main` only, tap layers 1, 17, 29, 47, 59, context 16,896). At 17:57:53 the system swap in use had risen by 2,639,003,648 B since the export began, above the limit of 2,000,000,000 B fixed before the run, and the run script stopped the export. **No asset was written**: there is no `export.json` and no `main.hash`. The asset inspection, the loads, the short item and layer 1 did not run, so none of them is measured.

This is a stop by a resource limit of the run. It is not a layer 1 failure, and it does not show that the asset cannot be exported or run on the GPU. The attempt ran once and was not run again. This record does not adopt or reject any configuration; the parent issue #658 decides what follows.

[`fp16-all-layers-20261203.json`](fp16-all-layers-20261203.json) holds the same facts with the SHA-256 of the records they come from. It has no token IDs, text, local paths or environment variables. The records, the run scripts and the scripts that made and checked this page stay in the local work directory.

## What ran

- Before the attempt, a check on the existing FP16 asset of the first 6 layers (`main` only, main hash `aca31adaf9bd963754624734df916b93a7883b15d5915790d98b64d12ab3d31e`) ran each path once: the layer 1 candidate side read `free-ja-0001` with 1 prefix call, and `coreai-verify evaluate` finished `ja-choice-0001` at its limit of 8 output tokens. Both passed their checks; they are not counted in layer 1 or in task quality.
- The attempt started at 17:49:19 and wrote its one-time marker at 17:49:24, when the runner held the shared lock. It ended at 17:57:57 with exit 1 of the run script.
- The runner's `report.json` has status `cancelled` and verification `not_run`: its prepare stage is `executed` (26.196 s) and its export stage `cancelled`, with no time recorded for it.
- The work folder keeps a `bundle.incomplete` folder from the stopped export. It has no `main.hash`; it was not checked and is not used.
- Not run: `inspect`, `cold`, `warm`, `item`, `anchor`, `candidate`, `compare`.

## Conditions

- Mac16,6 with 128 GiB of memory, macOS 27.0 (26A428); source tree `af2f954937aa48aa99f27a04a8640f0f025121b2`; upstream converter checkout `c8e00c01800ba6ad324707007f7af358efc980a4`.
- Export arguments: 60 layers, functions `main`, tap layers 1, 17, 29, 47, 59, precision `float16`, context 16,896 (the recipe default).
- SHA-256: `coreai-verify` `1e88dc0eed54ace50f6f8574e1090921abbe519ebf0692aaeabf225d474db927`, forced input `cea990b3126f6ca995196c4a0ad6d381eec4d726c1be6b0238c8c9f2b765dd22`.
- Power: on AC with the adapter at 68 W and the battery at 100 % in the 3 readings of the final log (AC in all: True); in the 103 samples of the export stage, 0 samples had a power problem, the adapter read 68 W and the lowest battery was 100 %.
- Stop rules fixed before the run: system swap increase above 2,000,000,000 B, free disk below 100 GiB, adapter below 68 W or not on AC, battery below 25 %, non-finite values, and a stage limit of 10,800 s for the export.
- Free disk at the start 329,457,868,800 B; the run script required 187,213,890,800 B (174.36 GiB = 4 B × 30,697,345,340 elements + 60 GiB, the formula of the export tool for FP16), a computed figure.

## Resources of the export stage

| Measure | Value | Source and scope |
|---|---:|---|
| Wall time | 517.505 s | run script; from the launch of the runner to its end, prepare stage included |
| `time -l` real | 516.88 s | kernel resource accounting of the launched command |
| `time -l` maximum resident set size | 98,872,983,552 B | kernel resource accounting of the launched command |
| Runner elapsed | 516.835 s | `report.json` of the runner |
| Largest resident, sum over the process tree | 98,850,816,000 B | 103 samples every 5 s; observed, not a kernel maximum |
| Largest footprint, sum over the process tree | 65,284,303,736 B | same samples |
| Largest lifetime peak footprint of one process | 65,226,745,688 B | same samples |
| System swap in use at the start | 11,272,915,517 B | `vm.swapusage`, whole system |
| System swap in use at 17:57:53 | 13,911,919,165 B | same; increase 2,639,003,648 B |
| Lowest free disk | 143,340,154,880 B | work volume, same samples |
| Lowest memory status level | 38 % | `kern.memorystatus_level`, same samples |

No logits were written, so no file was checked for non-finite values (0 files).

## Predictions fixed before the run

| Item | Predicted | Observed | Result |
|---|---|---|---|
| Export of all 60 layers | completes | stopped by the swap limit before `export.json` | differs |
| Bundle size | about 65 GB | none: no bundle was written | not measured |
| Free disk the export needs at its start | about 260 GiB (8-bit formula) | 187,213,890,800 B by the FP16 formula, computed | differs |
| Specialization cache | 1 to 2 times the bundle (about 65 to 130 GB) | none: no load ran | not measured |
| Loads within 128 GiB | unknown | none: no load ran | not measured |
| Non-finite values | 0 | none: no logits | not measured |
| Layer 1 | fails only on the maximum probability error | none: layer 1 did not run | not measured |

No tolerance was attached to the approximate predictions, and no result is derived from the partial outputs.

## Not measured

- The time of the export stage alone: the runner records no time for a cancelled stage, and the wall time includes the prepare stage.
- The asset: its size, files, main hash and export checks; no export.json was written.
- The asset inspection (load_export).
- The first load with specialization: its time, cache size, RSS and footprint.
- The second load in another process.
- The finiteness of the short item.
- Layer 1: the FP32 anchor, the candidate and the comparison.
- Whether the loads of this asset fit in the memory of this Mac.
- The task quality and the time per token of FP16, which belong to later child issues.

## Options for the parent issue (not decided)

- Take this stop under the conditions fixed before the run as the result for the FP16 asset of all 60 layers, and carry it into the adoption report.
- Prepare the environment or the storage for a separate attempt, fixed and recorded before it starts, as a new one-time attempt.

A script made the JSON and this page from the records of the run script and the runner, and another script recomputed the values from those records and checked the numbers and times of both against them.
