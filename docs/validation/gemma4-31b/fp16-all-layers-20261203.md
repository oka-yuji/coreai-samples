# FP16 export of all 60 layers of Gemma 4 31B stopped by the swap limit (#766)

The one attempt of #766 to export the FP16 asset of all 60 layers (`main` only, tap layers 1, 17, 29, 47, 59, context 16,896) stopped at 17:57:53 JST, when the system swap in use had risen by 2,639,003,648 B since the conversion pipeline started with its prepare step, above the limit of 2,000,000,000 B fixed before the run. **It made no complete, usable bundle** and left an unfinished `bundle.incomplete` folder with `main.mlirb` and `metadata.json` but no `main.hash` or `export.json`, so the asset inspection, the loads, the short item and layer 1 did not run and are not measured.

The stop came from a resource limit of the run, so it is neither a layer 1 failure nor evidence that the asset cannot be exported or run on the GPU. The attempt ran once, and the parent issue #658 decides what follows.

[`fp16-all-layers-20261203.json`](fp16-all-layers-20261203.json) holds the same facts with the SHA-256 of the records they come from. It has no token IDs, text, local paths or environment variables. The records, the run scripts and the scripts that made and checked this page stay in the local work directory. All times are JST.

## What ran

- Before the attempt, the existing FP16 asset of the first 6 layers (`main` only, main hash `aca31adaf9bd963754624734df916b93a7883b15d5915790d98b64d12ab3d31e`) ran each path once. The layer 1 candidate side read `free-ja-0001` with 1 prefix call, and `coreai-verify evaluate` finished `ja-choice-0001` at its limit of 8 output tokens. Both passed their checks and count toward neither layer 1 nor task quality.
- The attempt started at 17:49:19 JST and wrote its one-time marker at 17:49:24 JST, when the runner held the shared lock. It ended at 17:57:57 JST with exit 1 of the run script.
- The runner's `report.json` has status `cancelled` and verification `not_run`. Its prepare stage is `executed`. The command of that stage ran for 26.196 s (`execute_s`), and the whole stage took 73.929 s (`total_s`, from its input checks through the command and its output checks). The export stage is `cancelled` after 21.377 s of input checks before its command (`prepare_s`), with no command time or total. All of these fall within the 517.505 s wall time of the pipeline.
- The unfinished files stay in the work folder and gave no value to this page.
- The later stages `inspect`, `cold`, `warm`, `item`, `anchor`, `candidate`, `compare` did not run.

## Conditions

- Mac16,6 with 128 GiB of memory, macOS 27.0 (26A428), source tree `af2f954937aa48aa99f27a04a8640f0f025121b2` and upstream converter checkout `c8e00c01800ba6ad324707007f7af358efc980a4`.
- The export used 60 layers, the function `main`, tap layers 1, 17, 29, 47, 59, precision `float16` and the recipe's default context of 16,896.
- `coreai-verify` had SHA-256 `1e88dc0eed54ace50f6f8574e1090921abbe519ebf0692aaeabf225d474db927` and the forced input `cea990b3126f6ca995196c4a0ad6d381eec4d726c1be6b0238c8c9f2b765dd22`.
- Before the launch, the run script required AC, an adapter of at least 68 W and a battery of at least 80 %. At the start of the observed export, the run script checked AC power, an adapter of at least 68 W and a battery of at least 40 %. During a stage it stopped after 3 samples in a row, taken every 5 s, off AC, below 68 W or with an unreadable adapter or battery, and on any sample with the battery below 25 %.
- The other stop rules during a stage were a system swap increase above 2,000,000,000 B, free disk below 100 GiB, non-finite values and a limit of 10,800 s for this stage.
- During the attempt the Mac was on AC with the adapter at 68 W and the battery at 100 % in the 3 readings of the final log. In the 103 samples of the pipeline, 0 had a power problem, the adapter read 68 W and the lowest battery was 100 %.
- Free disk was 329,457,868,800 B at the start. The run script required 187,213,890,800 B (174.36 GiB), computed as 4 B × 30,697,345,340 elements + 60 GiB by the FP16 formula of the export tool.

## Resources of the conversion pipeline

| Measure | Value | Source and scope |
|---|---:|---|
| Wall time | 517.505 s | run script, from the start of the pipeline (prepare included) to its end |
| `time -l` real | 516.88 s | kernel accounting of the launched pipeline |
| `time -l` maximum resident set size | 98,872,983,552 B | kernel accounting of the launched pipeline |
| Runner elapsed | 516.835 s | `report.json` of the runner |
| Largest resident, sum over the process tree | 98,850,816,000 B | 103 samples every 5 s (observed values) |
| Largest footprint, sum over the process tree | 65,284,303,736 B | same samples |
| Largest lifetime peak footprint of one process | 65,226,745,688 B | same samples |
| System swap in use at 17:49:19 JST | 11,272,915,517 B | `vm.swapusage`, whole system |
| System swap in use at 17:57:53 JST | 13,911,919,165 B | same, an increase of 2,639,003,648 B |
| Lowest free disk | 143,340,154,880 B | work volume, same samples |
| Lowest memory status level | 38 % | `kern.memorystatus_level`, same samples |

No logits were written, so no file was checked for non-finite values.

## Predictions fixed before the run

| Item | Predicted | Observed | Result |
|---|---|---|---|
| Export of all 60 layers | completes | stopped before a complete bundle or `export.json` | differs |
| Bundle size | about 65 GB | none (no complete bundle) | not measured |
| Free disk the export needs at its start | about 260 GiB (8-bit formula) | 187,213,890,800 B by the FP16 formula, computed | differs |
| Specialization cache | 1 to 2 times the bundle (about 65 to 130 GB) | none (no load) | not measured |
| Loads within 128 GiB | unknown | none (no load) | not measured |
| Non-finite values | 0 | none (no logits) | not measured |
| Layer 1 | fails only on the maximum probability error | none (not run) | not measured |
| Task quality, `reference → fp16` | 0 to a few items change correctness | none (needs a complete asset) | not measured |
| Time per token | about 1.5 times the 8-bit 94.7 ms, about 145 ms by the extrapolation of #691 | none (needs a complete asset) | not measured |

The approximate predictions carry no added tolerance.

## Not measured besides the predictions

- The time of the export command, because the runner keeps no command time or total for a cancelled stage.
- The asset inspection (load_export).
- The first load with specialization (time, RSS and footprint).
- The second load in another process.
- The finiteness of the short item.

## Options for the parent issue (not decided)

- Take this stop under the conditions fixed before the run as the result for the FP16 asset of all 60 layers, and carry it into the adoption report.
- Prepare the environment or the storage for a separate attempt, fixed and recorded before it starts, as a new one-time attempt.

A script made the JSON and this page from the records of the run script and the runner, and another script recomputed the values from those records and checked the numbers and times of both against them.
