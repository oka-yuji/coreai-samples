# Gemma 4 31B quality evaluation

The rules are in the [quality contract](../../docs/specs/gemma4-31b-quality-contract.md) `G31-QC-v1` (issue #666, parent #658). This folder fixes them in machine-readable form before any candidate is measured, scores output records with the rules of §6.7 (issue #668, and issue #670 for code), and compares the scored baseline and candidate of a pair to give the verdict of §7 and its report (issue #671). It also writes the forced input of layer 1 (§4, issue #697), builds the inputs of the [performance comparison plan](../../docs/specs/gemma4-31b-performance-plan.md) `G31-PP-v1` (issue #754) and summarizes the records measured under that plan (issue #759). Running models belongs to other child issues.

| File | Contents |
|---|---|
| `contract.json` | Roles, pairs, layer 1 limits, generation conditions and the template frame, verdicts, critical failures, scorer kinds, pinned sources and categories |
| `sets/primary.json`, `sets/reserve.json` | Item ids, source keys or generator arguments, `item_sha256` and token counts only |
| `prompts.json` | All prompt wording, the synthetic templates and the `free-ja` instructions |
| `synthetic/` | Synthetic task generators, the independent solvers that read only the rendered text, and the self-authored vocabulary |
| `scoring.py` | The scoring rules of §6.7, the record checks and `score` |
| `execution.py` | Code scoring: the code read from an output and its program run in an isolated child process |
| `comparison.py` | The paired comparison and the verdicts of §7, the report and `compare` |
| `layer1.py` | The layer 1 items, bands and forced input of §4 and `forced` |
| `performance-plan.json` | The constants and the separator sentences of the performance comparison plan |
| `sets/performance.json` | The fixed values of the 24 performance inputs: ids, source keys, unit keys, cut positions, token counts and hashes only |
| `performance.py` | The assembly of the performance inputs and `performance-inputs` |
| `performance_summary.py` | The checks, primary metric, selection and secondary records of the performance plan, and `performance-summary` |
| `tests/` | Unit tests, the scoring specification examples (`examples.json`), the expected scoring results derived by hand from §6.7 (`scoring_cases.json`) and the expected comparison results derived by hand from §7 (`comparison_cases.json`) |

## Commands

Run from the repository root.

```sh
python3 -m Tools.LLMEvaluation validate
python3 -m unittest discover -s Tools/LLMEvaluation/tests -v
```

`validate` uses only the standard library and needs neither data nor a tokenizer. It checks:

- the contract, including pins, thresholds, limits and categories;
- both sets, including counts, ids, overlap rules and token ranges;
- every synthetic and `free-ja` item hash;
- the SHA-256 table and version in the contract document.

In isolated mode Python does not put the repository on `sys.path`, so `python3 -I -m Tools.LLMEvaluation` cannot import the package. Run the entry point by path instead: `python3 -I Tools/LLMEvaluation/__main__.py validate`. It appends the repository root to the end of `sys.path`, after the standard library.

Rebuild the evaluation items from the pinned public data into a new folder. This uses only the standard library:

```sh
python3 -m Tools.LLMEvaluation build \
  --datasets .local/conversion/datasets \
  --output .local/conversion/gemma4_31b/evaluation/new-build
```

`build` verifies each source file's size and SHA-256, recomputes every item and refuses to write when any `item_sha256` differs. It writes `primary.jsonl`, `reserve.jsonl` and `manifest.json`, and an existing output folder is rejected. The built items contain public data text. Keep them under `.local/`, which Git ignores.

`select` fixes the sets once and can recheck them. It needs both `tokenizers` and `jinja2`; `score` needs only `tokenizers`, and `validate` and `build` need neither. It renders every item with the distributed `chat_template.jinja` and counts tokens with `tokenizer.json`; both files are pinned by SHA-256 in the contract.

```sh
python3 -m Tools.LLMEvaluation select --check \
  --datasets .local/conversion/datasets \
  --tokenizer .local/conversion/models/google--gemma-4-31B-it/tokenizer.json
```

Without `--check` it rewrites both set files. Any change to them requires a new contract version.

## Scoring

`score` scores the output records of one or more runs with the rules of §6.7. The runs of one call share the items, the tokenizer and the scorer, so the baseline and the candidate of a pair belong in the same call.

```sh
python3 -m Tools.LLMEvaluation score \
  --items .local/conversion/gemma4_31b/evaluation/new-build/primary.jsonl \
  --run path/to/baseline-run path/to/candidate-run \
  --tokenizer .local/conversion/models/google--gemma-4-31B-it/tokenizer.json \
  --output .local/conversion/gemma4_31b/evaluation/new-scores \
  --commit "$(git rev-parse HEAD)"
```

`--items` is a file written by `build`. `--commit` is recorded as the scorer commit; `score` does not call git, and without it the commit is `null`. Each run folder holds:

| File | Contents |
|---|---|
| `outputs.jsonl` | The output records of contract §5.1, one JSON object per line |
| `run.json` | The run record of contract §5.1, one JSON object; `score` copies it into the summary, where a `NaN`, `Infinity` or `-Infinity` in it becomes a string because the summary is standard JSON |

`score` first runs the checks of `validate`. It stops before it writes anything when:

- `tokenizer.json` differs in size or SHA-256 from its pin in `contract.json`;
- the ids of `--items` are not exactly those of one frozen set, `sets/primary.json` or `sets/reserve.json`; the message gives the numbers of missing and extra ids;
- the output folder exists;
- two run folder names are equal after NFC normalization and case folding, or a run folder has no name, as the root does;
- `/usr/bin/sandbox-exec` is missing or does not start Python with the isolation profile; no output code is run then.

A malformed record does not stop it; the record is reported and not scored. It makes every run folder before it writes any result, and when the output cannot be completed it removes the output folder that it made. It needs `tokenizers` but not `jinja2`; the rules use only the standard library, and the unit tests replace the tokenizer. The scored text is `output_ids` decoded with the pinned tokenizer, skipping special tokens; text in a record is never used. Code items need macOS; see [Code](#code).

The output folder gets one folder per run, named after the run folder once its path is made absolute, so `--run .` takes the name of the current folder. Its `scores.jsonl` has one line per item of `--items`, in that order, as standard ASCII JSON:

| Field | Value |
|---|---|
| `id`, `category` | From the item |
| `kind` | The scorer kind |
| `correct` | `true` or `false`; `null` for `unscored`, `item_hash_differs`, `missing` and `malformed` |
| `state` | `scored`, `unscored`, `item_hash_differs` (a code item whose content differs from the frozen set, whatever its records; its program is not run), `missing` (no record), `malformed` (only malformed records carry its id), or the reason nothing could be read, which makes the item incorrect: `no_digit`, `no_marker`, `no_integer`, `no_json` or `duplicate_key` |
| `parsed` | The value read: the digit, the integer, the normalized text, the first JSON object or the stripped non-empty lines; `null` when nothing was read, and for code |
| `f1` | `reading_exact` only: the character F1 |
| `tp`, `fp`, `fn` | `entity_sets` only: the (key, string) pairs of the item |
| `failure` | `python_tests` only: `null` for a correct item; `timeout` when the rerun also exceeded the limit; `not_finished` when the units did not run to the end, through an exception or an early end of the process; `exit_status` when they ran to the end and the process then exited with a status other than 0 |
| `rerun` | `python_tests` only: `true` when the first run exceeded the limit, so the result is that of the rerun |

The character F1 is 2 × overlap ÷ (output length + answer length), where the overlap is that of the character multisets after normalization; it is the maximum over the answers, and 0 when either side is empty. The `entity_sets` predictions are the (key, string) pairs of those of the 8 keys whose values are arrays of strings, each pair counted once. An output without a JSON object, or whose first object has a duplicate key, predicts nothing.

The first JSON object starts at the first `{` from which a standard JSON object decodes. `NaN`, `Infinity` and `-Infinity` are not JSON values, so an object containing one is skipped. A number too large for a float, such as `1e400`, is valid JSON and decodes as infinite; it is compared as a number, and only when `scores.jsonl` is written is it replaced in `parsed` by the string `"Infinity"` or `"-Infinity"`.

Its `summary.json`, also standard ASCII JSON, holds:

- `contract` (the version and the SHA-256 of `contract.json`), `items` (the file name and SHA-256 of `--items`, and `set`, the name of the frozen set it holds), `tokenizer` (its SHA-256 and `vocabulary`, its size with the added tokens), `scorer` (`commit`, the `--commit` value or `null`, and `python`, the version of the Python that ran `score` and the programs), `run` (the copy of `run.json`) and `outputs` (`sha256`, the SHA-256 of the `outputs.jsonl` bytes that were scored). `score` reads `--items` and each `outputs.jsonl` once and takes both the content and the SHA-256 from the same bytes.
- `checks`: facts about the records. The checks give no verdict, and every item with a well-formed record is scored, except a code item listed in `item_hash_differs`, whose program is not run.
  - `malformed`: every record that does not have the form of contract §5.1, in file order: a line that is not a standard JSON object (a line with `NaN`, `Infinity` or `-Infinity` is not), or a missing field or a value of another type. `id` and `input_sha256` are strings, `input_tokens` an integer of at least 1, `non_finite` an integer of at least 0, `output_ids` a list of token ids, `stop` either `stop_token` or `limit`, `stop_token` a token id when `stop` is `stop_token`, `top2` a list of `[token id, probability, token id, probability]` with two different token ids and probabilities that are numbers from 0 to 1, the first at least the second (`true` and `false` are not numbers, and a number such as `1e400`, which reads as infinite, is out of range), and `error`, when present, a string. A token id is an integer from 0 to below `vocabulary`. A record is listed by its id when the id is a string, and otherwise by its line number.
  - The other checks are sorted lists of ids. `missing`, `not_in_set` and `duplicate` count every record with a string id, well-formed or malformed; a record without one counts for none. `missing`: an item that no record names. `not_in_set`: a record whose id is not an item. `duplicate`: an id with more than one record; only the first well-formed record of an id can be scored. `item_hash_differs`: an item whose `item_sha256` differs from `sets/*.json`.
  - `top2_differs` uses only the well-formed records: a record whose `top2` first ids differ from the generated tokens in a value or in number; the generated tokens are `output_ids` followed by `stop_token` when the run stopped on one.
- `categories`: per category, `kind`, `items`, `correct`, `unscored` (items whose `correct` is `null`) and `states` (the count of each state). `entity_sets` adds the sums `tp`, `fp` and `fn` and `micro_f1` = 2·tp ÷ (2·tp + fp + fn); `reading_exact` adds `mean_f1`, the mean character F1. Either is `null` when its denominator is 0.
- `code`: `timeouts`, the number of code items of the run whose program exceeded the limit on its first run, and `rerun_passed`, the number of those that passed on the rerun.

`score` prints, for each run, the counts per category and the number of ids in each check.

### Code

Code scoring needs macOS. The rules are those of contract §6.7, fixed by the tests in `tests/test_execution.py` and by `CodeScoringTests` in `tests/test_scoring.py`. This section gives what using it needs and what the tests check.

- `score` itself never imports or runs output code. Each program runs in a child process under `/usr/bin/sandbox-exec`, with the Python that runs `score` started as `-I -S -B` (isolated mode, no `site`, no bytecode files). The profile denies everything except executing a program in place of the running one, which is how that Python starts, reading files and writing inside the program's new, empty temporary folder, which is its working folder; the program cannot create processes. Standard input is empty, and standard output and standard error are discarded. The tests check that a network connection, a write outside that folder, reading standard input and creating a process through `os.fork`, `subprocess`, `os.posix_spawn`, `os.system` or `multiprocessing` fail, and that a write inside it succeeds.
- A program has 10 seconds of wall-clock time. A program over the limit is ended and runs once more, only once, and the item takes the result of that run. The tests check that no process and no temporary folder remain after a program ends, within or over the limit, also when the program has replaced itself with another program.
- Within one call, runs whose scored record of an item has the same `output_ids` share one scoring of it and get the same row: its program runs once, and once more only after a timeout.
- Two points of reading the code are not settled by the contract. A fence line starts with three backticks at the start of a line, so an indented fence is not one. A ```python block opens at a fence line whose first word after the backticks is `python`; `Python`, `python3` or `py` opens another block.

## Comparison

`compare` compares the scored baseline and candidate of one pair and writes the verdict of contract §7 with the report items of §7.4, except the correct-to-incorrect and incorrect-to-correct counts for a rerun of the same assets with another call shape, which it does not give. It needs no tokenizer and uses only the standard library. The exact rules are those of contract §7 and the expected results in `tests/comparison_cases.json`.

```sh
python3 -m Tools.LLMEvaluation compare \
  --baseline path/to/baseline-run --candidate path/to/candidate-run \
  --scores .local/conversion/gemma4_31b/evaluation/new-scores \
  --items .local/conversion/gemma4_31b/evaluation/new-build/primary.jsonl \
  --output .local/conversion/gemma4_31b/evaluation/new-verdict
```

| Option | Value |
|---|---|
| `--baseline`, `--candidate` | Required. The run folders, each with `run.json` and `outputs.jsonl` |
| `--scores` | Required. The output folder of the `score` call that scored both runs |
| `--items` | Required. The `build` file that was scored |
| `--output` | Required. A new folder |
| `--layer1` | Optional. The layer 1 result file, referenced in the record by its name and SHA-256 |
| `--substitute-reason` | Optional. Why `fp16` could not be run; required to use `reference` as the baseline of `w8` or `w4` and refused for the other pairs; a blank text counts as none |

The roles in the two `run.json` files must be a pair of `contract.json`. `compare` stops with an error, without writing anything and without a verdict, when the checks of `validate` fail; an input file is missing or cannot be read; the items file does not list exactly the items of one frozen set, with their categories and long-context token counts; a scoring is not one row per item with the item's category and scorer kind; the SHA-256 that a scoring recorded for the items file or for `outputs.jsonl` is absent or differs from the file given, or its copy of `run.json` differs from the one given; the output folder exists; or the roles are not a pair. What the scoring recorded about the records and the items, such as an item hash that differs from the set, does not stop `compare`; it gives a reason of `incomplete`.

The output folder gets `verdict.json`, the verdict record, and `summary.md`, an English summary of it. Neither holds output text or public data text.

The verdict is the first of `incomplete`, `critical_failure`, `regression_found` and `no_regression_found` whose condition holds. Improvements never offset a regression, and a regression at a near tie counts as any other.

The reasons of `incomplete`, in the order in which the record lists them:

| Reason | Meaning |
|---|---|
| `hash_mismatch` | A run or a scoring was made under another contract or for another set, the two scorings differ in their items file, tokenizer or scorer, or an item hash differs from the set |
| `run_unfinished` | A run record that has item counts shows that the run did not finish |
| `missing_output` | An item has no record in a run |
| `malformed_record` | A record does not have the form of contract §5.1 |
| `not_in_set` | A record has an id that is not an item of the set |
| `duplicate_id` | An id has more than one record in a run |
| `input_differs` | The baseline and candidate records of an item have different input token ids |
| `token_count_differs` | The input token count of a long-context item differs from the set |
| `baseline_error` | A baseline record ended with a runtime error |
| `top2_differs` | The first ids of the `top2` of a record differ from its generated tokens |
| `unscored_item` | An item of a scored category was not scored |
| `score_inconsistent` | The correctness of an item differs although its baseline and candidate `output_ids` are equal |

The critical failures are `runtime_error` and `non_finite_logits` of a candidate record, and `empty_output`, `control_token` and `repetition` when the candidate output has the property and the baseline output of the same item does not.

`verdict.json` holds:

| Field | Value |
|---|---|
| `verdict` | The label |
| `incomplete` | The reasons that hold, each with its ids |
| `critical_failures` | Each critical failure, as an item id and a kind |
| `regressions`, `improvements` | The ids of the items of scored categories that went from correct to incorrect, or from incorrect to correct |
| `changed` | For each of those items, the first output position where the two runs differ and the baseline top-2 probability gap there |
| `categories` | Per category, the item count, the correct counts of both runs and the regression and improvement counts |
| `not_evaluable` | The scored categories whose baseline has fewer than `min_baseline_correct` correct items |
| `upper_bounds` | The one-sided 95% upper bound of the regression rate for each `upper_bound` category with no regression |
| `baseline_quality` | The baseline outputs that are empty, hold a control token or hold a repetition |
| `code` | The code scoring counts of both summaries and the scorer |
| `layer1` | The `--layer1` reference, or `null` |
| `claim` | For `no_regression_found` only, the claim of contract §7.5, naming the categories that could not be evaluated; otherwise `null` |
| `contract` | The contract version and the SHA-256 of `contract.json` |
| `runs` | The two run records |
| `substitute_reason` | The text of `--substitute-reason`, or `null` |

## Layer 1 forced input

`forced` writes the forced input of contract §4 from the input records and the finished run of the `reference` role on the primary set. It uses only the standard library and loads no model.

```sh
python3 -m Tools.LLMEvaluation forced \
  --inputs .local/conversion/gemma4_31b/evaluation/G31-QC-v1-primary-inputs \
  --run .local/conversion/gemma4_31b/evaluation/runs/G31-QC-v1-primary-reference \
  --output .local/conversion/gemma4_31b/evaluation/new-forced
```

| Option | Value |
|---|---|
| `--inputs` | The folder with `inputs.jsonl` and `inputs.json` of `Tools.Conversion.adapters.gemma4_31b.inputs` |
| `--run` | The finished run folder of `Tools.Conversion.adapters.gemma4_31b.baseline`, with `run.json`, `progress.json` and `outputs.jsonl` |
| `--output` | A new folder |

The items follow `layer1.items` of `contract.json`: per category of `sets/primary.json`, the first items in ascending id order, as many as `per_category` or, for a member of `families`, its count. For an item with P input tokens and the generated tokens G (`output_ids`, followed by `stop_token` when the run stopped on one), R = min(`layer1.positions.max_per_item`, len(G)) rows are scored, and row i is the output at position P − 1 + i, which predicts G[i].

`forced.jsonl` holds one record per item, in the order of the choice:

| Field | Value |
|---|---|
| `id` | The item id |
| `input_sha256` | The `input_sha256` of the input record |
| `tokens` | The token ids to read: the input followed by the first R − 1 tokens of G |
| `tokens_sha256` | SHA-256 of `tokens` written in decimal and joined by commas, as UTF-8 (the `tokens_sha256` of `coreai-verify`) |
| `start` | P − 1, the first scored position |
| `rows` | R |
| `input_tokens` | P, which gives the band of the item |
| `targets` | The first R tokens of G; row i predicts `targets[i]` |

`forced.json` holds `contract` (the version and SHA-256 of `contract.json`), `set`, `inputs` (the count and SHA-256 of `inputs.jsonl`), `run` (the `id` of `run.json` and the SHA-256 of `outputs.jsonl`), `forced` (the count and SHA-256 of `forced.jsonl`), `bands` (the items per band of `layer1.bands`, by `input_tokens`) and `categories` (the items per category).

`inconsistencies` in `layer1.py` checks that the fields of a forced record agree with each other (`ForcedRecordTests` in `tests/test_layer1.py`); `forced` applies it to every record it writes. `make` builds the records and both files in memory with every check, and `forced` writes them; the comparison calls `make` on the same input records and run and requires the forced input to be equal to it byte for byte. `forced` first runs the checks of `validate`. It refuses an existing output, also a link, before it reads the input records or the run, and it reads each of their files through `file_bytes`, which opens it without waiting and reads it only when it is a regular file. It writes nothing when the contract, the input records and the run do not belong together, or when a chosen item cannot be forced; `RefusalTests` in `tests/test_layer1.py` fixes these cases, and `ForcedInputTests` the records. The forced records hold the token ids of public data text, so keep them under `.local/`. The comparison of the logits of two implementations on this input is in the [Gemma 4 31B recipe](../Conversion/recipes/gemma4_31b/README.md#layer-1-comparison).

## Performance inputs

`performance-inputs` builds the 24 inputs of the performance comparison plan (§3 of the plan) from the pinned public data, tokenizer and template. Like `select`, it needs `tokenizers` and `jinja2`; it loads no model.

```sh
python3 -m Tools.LLMEvaluation performance-inputs --check \
  --datasets .local/conversion/datasets \
  --tokenizer .local/conversion/models/google--gemma-4-31B-it/tokenizer.json \
  --output .local/conversion/gemma4_31b/new-performance-inputs
```

It first runs the checks of `validate` and refuses an existing output folder. It writes `inputs.jsonl` into the new folder: one line per input with `id`, `input_ids`, `input_sha256` and `max_new_tokens`, the input of `coreai-verify evaluate`. The file holds the token ids of public data text, so keep it under `.local/`. With `--check` it requires the rebuilt fixed values to equal `sets/performance.json` apart from the recorded Python, tokenizers and jinja2 versions, as `select --check` does, and writes nothing when they differ. Without `--check` it rewrites `sets/performance.json`, which requires a new plan version. `--template` defaults to `chat_template.jinja` beside the tokenizer.

`tests/test_performance.py` replaces the public data with synthetic paragraphs and the pinned tokenizer with one token per character, so it needs neither. Its `PlanDocumentTests` compares the header and the input table of the plan with `performance-plan.json` and `sets/performance.json`.

## Performance summary

`performance-summary` reads the records of a measurement under the performance comparison plan, applies the conditions of §10, the primary metric and selection of §8 and the secondary records of §9, and writes the summary as JSON and, optionally, as Markdown. It uses only the standard library and loads no model.

```sh
python3 -m Tools.LLMEvaluation performance-summary \
  --records path/to/records/*.jsonl \
  --configurations path/to/configurations.json \
  --output path/to/new-summary.json \
  --markdown path/to/new-summary.md
```

| Option | Value |
|---|---|
| `--records` | Required. Record files with one JSON object per line. Rows are told apart by their content, so they may be split over the files in any way; the files in the given order and their lines give the order of the rows. File names must differ, because the summary names a row `<file name>:<line>` |
| `--configurations` | Required. The configuration list |
| `--output` | Required. A new JSON file, not a symbolic link |
| `--markdown` | Optional. A new Markdown file, not a symbolic link |

The configuration list is a JSON array with one object per configuration of the comparison, in the listed order of §6: `name` (printable, without `` ` `` or `|`), `main_hash` and `drafter_hash` (the asset hashes in the rows; `drafter_hash` is `null` without speculation), `draft_count` (0 exactly when `drafter_hash` is `null`), `role` (`fp16`, `w8` or `w4`, contract §2) and `eligibility` (`eligible` or `preliminary`). Names and the `main_hash`, `drafter_hash` and `draft_count` of the configurations are unique.

It stops with an error and writes nothing when an output exists or is a symbolic link, also one without a target, a file cannot be read or is not UTF-8, two record files have the same name, the configuration list does not have this form, or `performance-plan.json` or `sets/performance.json` differs from its SHA-256 in the plan document. It also stops before writing when `--output` and `--markdown` name the same file, however written: in the same folder, with names equal after NFC normalization and case folding. Each output is created exclusively, so a file or symbolic link that appears there meanwhile is neither overwritten nor followed. Problems of the rows are reported in the summary instead, with exit status 0, also when the comparison is incomplete.

### Rows

A line is a conversation row (`"record": "conversation"`) or a process row (`"record": "process"`). Keys that are not listed are ignored and not copied. Integers and times are at least 0 and below 2^63.

| Key | Conversation row |
|---|---|
| `plan_version`, `plan_sha256` | The plan version and the SHA-256 of the plan document |
| `configuration` | `{main_hash, drafter_hash, draft_count}` |
| `mode`, `seed` | `greedy` or `sampling`; an integer or `null` |
| `round`, `position`, `discarded` | The round: 1 to 3 greedy, 1 sampling, 0 for the cold conversation. The position in the round's order of its length: 0 for the discarded conversation, 1 to 8 for the measured ones, 1 for the cold one. Whether it was discarded |
| `input_id`, `input_sha256`, `input_tokens` | The input of `sets/performance.json`, the SHA-256 of its token ids and their count |
| `output_tokens`, `output_sha256` | The confirmed output tokens and the SHA-256 of their ids |
| `kv_capacity_start`, `kv_capacity_end` | The KV capacity at the start and the end |
| `prefill_seconds`, `ttft_seconds`, `decode_seconds_per_token`, `total_seconds` | The times of §7, above 0, or `null` when not reached |
| `first_stop` | `null` or `{position, seconds, tokens_after, rounds_after, drafted_after, accepted_after}`; the last three are integers with speculation and `null` without |
| `speculation`, `steps` | `{rounds, drafted_tokens, accepted_tokens, drafter_seconds, verification_seconds, copy_seconds}` and `{count, seconds}`, or `null` |
| `error` | A string or `null` |

When a conversation confirmed 256 tokens without an error, its four times are numbers, and with speculation `speculation` is set with `rounds` at least 1 and `steps` is `null`; without speculation the reverse, with `count` at least 1.

A process row has `plan_version`, `plan_sha256`, `configuration`, `mode`, `seed` and `round` like its conversations, `cold` (true exactly in round 0), `commit`, `build`, `os_build`, `machine` and `model_revision` (strings), `sampler` (a string or `null`), `loads` (`{main, drafter}`, each `{cached, specialize_seconds, total_seconds}`, with `drafter` `null` exactly without speculation) and `memory` (`{resident_size, phys_footprint, max_resident_size, lifetime_peak_footprint}`, each a number of bytes, or `null` when it could not be read).

The rows of one process are those with the same configuration, mode and round. For each configuration the plan gives these records:

| Record | Processes | Conversations of each process |
|---|---|---|
| `greedy-512`, `greedy-4096`, `greedy-16384` | Greedy, rounds 1 to 3, shared by the three records | For each length in ascending order: the discarded conversation of the first input of the round's order at position 0, then the 8 inputs at positions 1 to 8. Round r starts at position 3 × (r − 1) of the base order, the order of `sets/performance.json`, and wraps around |
| `sampling` | Sampling, round 1 | The same at 4,096 tokens in the order of round 1 |
| `cold` | Greedy, round 0 | The first input of the 4,096 base order at position 1, not discarded |

`greedy-4096` is the comparison of §8; the others are secondary records of §9.

### Checks

A record is incomplete when any of these holds. Each reason gives the configuration (`null` for the comparison as a whole), the check and the rows as `<file name>:<line>`, or the missing conversation or process.

| Check | Holds when |
|---|---|
| `malformed` | A line is not a JSON object (a line with `NaN` or `Infinity` is not one), or a row lacks a key or has a value of another type. When a row cannot be placed in a record, because its `record`, `mode`, `round` or `input_id` is missing or unknown, every record is incomplete |
| `unknown_configuration` | A well-formed row has a `configuration` that is not in the list |
| `plan_differs` | `plan_version` is not the plan version, or `plan_sha256` not the SHA-256 of the plan document |
| `input_differs` | `input_sha256` or `input_tokens` differs from the input in `sets/performance.json` |
| `output_tokens`, `error` | A conversation, also a discarded one, did not confirm exactly 256 tokens, or has an error |
| `missing`, `duplicate` | A conversation of the records table has no row, or more than one |
| `order` | A conversation is not at its position in the round's order, `discarded` is not true exactly at position 0, or the rows of a process do not ascend by length and then by position |
| `process` | A process of the records table has no process row or more than one, a process row is not one of the table, `cold` is not true exactly in round 0, or `cached` is false in a warm process or true in the cold one |
| `kv_capacity` | The measured conversations of the record do not all start with the same `kv_capacity_start`, in every configuration and round |
| `kv_capacity_reached` | In a process, a measured conversation does not start with the `kv_capacity_end` of the discarded conversation of its length (§5); the cold record has no discarded conversation and is not checked |

As §10 says, an incomplete comparison selects nothing, also when its reason concerns a preliminary configuration. A reason of a secondary record makes only that record incomplete. The values of a configuration in a record are computed only when the record has no reason for that configuration, from exactly its measured conversations.

The rows carry no times of day, so neither the order of the configurations within a round nor that the cold process came before the warm ones is checked. The sampling seed and sampler and the process environment are copied per process and not compared.

### Selection

The primary metric is the median `total_seconds` of the 24 measured conversations of `greedy-4096` (the mean of the middle two), and its range is their raw minimum to maximum. Only a complete comparison selects, and its targets are the `eligible` configurations. The leader is the target with the smallest primary metric. The leading candidates are the leader and every other target whose range overlaps the leader's range as closed intervals: each minimum is at most the other maximum, so ranges that only touch overlap. Among them the higher precision is chosen (`fp16`, `w8`, then `w4`), then no speculation (`draft_count` 0), then the smaller primary metric; equal values fall to the order of the list. A single target is chosen; without targets nothing is. The contract and the plan do not define the leading candidates further for three or more targets: this tool takes the direct overlaps with the leader only, not overlaps among the other targets, and the summary states this reading with the overlapping targets. `if_all_eligible` applies the same rule with every configuration as a target; it is a reference, not a selection.

### Summary

| Key | Value |
|---|---|
| `plan` | The version, the document and its SHA-256 |
| `files` | The name, SHA-256 and row count of each record file, and the name and SHA-256 of the configuration list |
| `configurations` | The configuration list |
| `records` | Per record `complete`, `reasons` and per configuration `null` or its values: `conversations`; for each of the four times the `median`, `min`, `max`, the per-round medians `rounds`, `rounds_min` and `rounds_max`; `prefill_rate_median`, of input tokens ÷ prefill seconds; `first_stop`, the number of conversations with a stop token, the medians of its `seconds` and `tokens_after` and, with speculation, the acceptance (accepted ÷ drafted) before and after it; with speculation `speculation`, the medians of confirmed tokens ÷ rounds and of the drafter, verification and copy seconds ÷ rounds; without it `steps`, the median seconds per step. `sampling` adds `ratio_to_greedy`, its median of each time ÷ that of `greedy-4096`; `cold` adds the `loads` of its process |
| `primary` | `complete`, `length` and per configuration its role, eligibility, `median`, `min` and `max` |
| `selection` | `complete`, `targets`, `leader`, `overlapping`, `chosen`, `rule` (`smallest_primary_metric`, `higher_precision` or `no_speculation`: the step that decided) and `reading` |
| `if_all_eligible` | The same with every configuration as a target, and `note` |
| `differences` | For each configuration with speculation: `baseline`, the configuration without speculation on the same main asset; per 4,096 input the `total_seconds` with speculation minus without in rounds 1 to 3 and their `median`; and `positive`, the number of inputs whose median is above 0 |
| `processes` | Per process row its configuration, mode, round, `cold`, `seed`, environment, `loads` and `memory` |

The Markdown file shows these values rounded: seconds to 3 decimals, decode in milliseconds per token to 2, rates to 1, ratios to 3 and memory in GiB to 2. Neither file holds token ids or any path but file names. `tests/test_performance_summary.py` builds synthetic records and checks the values derived by hand, one test per condition of §10.

## Data

Retrieve each source anonymously at the revision pinned in `contract.json` into `.local/conversion/datasets/<folder>/`, with `<folder>.integrity.json` beside it. The JCommonsenseQA file comes from the existing `yahoojapan--JGLUE` folder and is only read. The data table in the contract document lists the distributors, licenses and credits. Only ids, keys, hashes, counts and token counts are committed.
