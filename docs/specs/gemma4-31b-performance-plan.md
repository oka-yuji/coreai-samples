# Gemma 4 31B performance comparison plan

| Field | Value |
|---|---|
| Version | `G31-PP-v1` |
| Frozen | 2026-11-30 |
| Issue | #754 (parent #658) |
| Quality contract | `G31-QC-v1` |

| File | SHA-256 |
|---|---|
| `docs/specs/gemma4-31b-quality-contract.md` | `fe72eab27c856ce842d0c6f35c3f78c2fdc8005c1e054f8cec80b2849d42f720` |
| `Tools/LLMEvaluation/contract.json` | `2ea7959c7fb532d8f108d23a72ad12d600df889793bfc7423c2e5583cc09efad` |
| `Tools/LLMEvaluation/performance-plan.json` | `37e94b64faafe42fdb454bd75571ebd82e443a264d763af46226cdb6a2cb06bd` |
| `Tools/LLMEvaluation/sets/performance.json` | `7c44f51748fa202955c4d0f9886f29e0435d7a4d1bf628cd6eca52b6f7f93e5a` |

This plan is fixed before any configuration is measured. It fixes the measurement details that §9 of the [quality contract](gemma4-31b-quality-contract.md) leaves to the performance comparison plan. It changes nothing in the contract: eligibility and the selection rule are those of contract §9. `Tools/LLMEvaluation/performance-plan.json` holds the constants of this plan and the separator sentences, and `Tools/LLMEvaluation/sets/performance.json` holds the fixed values of the inputs. `PlanDocumentTests` in `Tools/LLMEvaluation/tests/test_performance.py` compares the tables above and the input table of §3.5 with those files. The measuring tool and the measurements belong to later child issues.

## 1. Binding conditions

Contract §9, quoted in the original:

> Eligible candidates are those labeled `no_regression_found` and those the owner explicitly approved. Among them, the candidate with the smallest primary metric is chosen. The primary metric is the median total completion time for a single conversation, warm, with 4,096 input tokens, 256 output tokens and greedy decoding. When the min–max ranges of the leading candidates overlap, the higher precision is preferred (FP16 over 8-bit over 4-bit), then no speculation. The measurement details (512 and 16,384 input tokens, sampling with the distributed defaults, first specialization and memory) are fixed by the performance comparison plan.

The parent issue #658 states these conditions in §4 and §5, quoted in the original:

> | 項目 | 開始時点の値・状態 | 出典 |
> |---|---|---|
> | 最初の性能比較案 | 入力512/4096/16384 tokens、出力256 tokens、batch 1 | 調査からの計画候補。未実行で、事前固定の段階で確定する |
>
> モデルを読む変換・参照計算・推論はAGENTS.mdの共有heavy-jobロック下で一つずつ行う。残存プロセス、空き容量、ロード時のメモリ余裕を確認し、既存ロックを奪わない。
>
> 特殊化・ロード・prefill・decode・総完了時間を分け、同じ時間帯に候補を交互実行する。greedyと実運用sampling、coldとwarmも分ける。性能の分子は確定出力token数とする。
>
> モデルrevision・量子化設定・asset hash・実行コード・OS/SDK・評価データと生の結果を残す。スキップ、CPU fakeの合格、流暢な出力を実モデルの品質/速度合格へ読み替えない。

In English: the first comparison uses 512, 4,096 and 16,384 input tokens, 256 output tokens and batch 1, fixed at this stage; jobs that load a model run one at a time under the shared heavy-job lock; specialization, loading, prefill, decode and total completion time are separated, and the candidates run alternately in the same period; greedy decoding and the sampling used in practice are separated, and so are cold and warm; the performance numerator is the number of confirmed output tokens; the model revision, quantization, asset hashes, code, OS and SDK, evaluation data and raw results are kept; a skip, a CPU fake pass or fluent output is never read as a quality or speed pass of the real model. The conditions of contract §1 also apply: slow candidates and failures are kept, and criteria are not relaxed after results are seen.

## 2. Configurations and eligibility

- A configuration is a main asset (its contract role `fp16`, `w8` or `w4`, and its asset hash) with a speculation setting: none, or a drafter asset with its draft count. At this version the configurations that can be run are `w8` without speculation and `w8` with the MTP drafter asset of 7 drafts (#748). Configurations added later, for example FP16 with all 60 layers or DFlash2, are measured under this plan with the same inputs.
- Eligibility is that of contract §9: `no_regression_found`, or the owner's explicit approval. Until the eligibility of a configuration is decided, its values are preliminary: they are recorded and reported, and are not used for the selection.
- The configurations of a comparison run alternately in the same rounds (§6), as the parent requires. Values measured in separate rounds, for example those of a configuration added later, are not compared with each other.

## 3. Inputs

### 3.1 Lengths and kinds

Every input is exactly 512, 4,096 or 16,384 tokens long: the whole rendered input with the frame of contract §5, rendered and tokenized as `select` does. There are four kinds, two inputs of each kind at each length: 24 inputs with equal weight. The id is `perf-<kind>-<length>-<number>`.

| Kind | Auxiliary material: first, only its end may be cut | Task part: last, never cut | Separator |
|---|---|---|---|
| `free-ja`, Japanese free writing | JSQuAD context paragraphs | One self-authored `free-ja` instruction of `prompts.json` | Japanese |
| `reading-ja`, long reading | JSQuAD context paragraphs of articles other than the evidence article | One JSQuAD question with its evidence paragraph, in the wording of `long-ja` (`ja-reading` of `prompts.json`) | Japanese |
| `code` | HumanEval prompts and MBPP prompts, except the task problem | One HumanEval problem, its whole prompt (signature and docstring), in the wording of `code-gen-he` | English |
| `extract`, extraction | JSQuAD context paragraphs | A complete record list of the `synth-long` generator of contract §6.8, in its wording | Japanese |

The reading kind gives short answers and is kept among the inputs, including those of the primary metric: in #748, 81 of the 88 items stopped on their own, so a set of only long-answer tasks would measure another use. The sources are the pinned files of contract §10; no data is added.

### 3.2 Layout

The user content is the auxiliary material, a blank line, the separator sentence, a blank line and the task part. Auxiliary units are joined by a blank line and used with their leading and trailing whitespace removed (every HumanEval prompt starts and ends with a newline). The separator sentence, self-authored and kept in `performance-plan.json`, says that the text above is reference material and that only the task below is to be answered.

### 3.3 Choosing the tasks and the units

- **Tasks.** For each kind, the candidates are sorted by source key and permuted with `random.Random("20261130:performance:<kind>")` (`sample` over all of them, as in contract §6.2). The items of the kind take the candidates in this order, lengths ascending and then by number, so the six tasks of a kind differ. `reading-ja` permutes the articles this way and takes the question of an article with the next `choice` of the same generator. It uses only the questions without leading or trailing whitespace, and only the articles that have one: 179 of the 62,859 questions have such whitespace, and the template would trim it at the end of the content.
- **Extraction tasks** use the generator of `synth-long-4k` and `synth-long-16k` in `contract.json` with the category id `performance:extract` and the index 0 to 5 in item order, so the generator's seed string is `20261130:performance:extract:<index>` and the two inputs of a length use the two templates, `shipping` and then `stock`. Record counts are tried from 2 upward, and the count used is the last one that the generator accepts (it needs enough records to separate the relevant ones) before the input without auxiliary material exceeds half of the target tokens. The issue asks for about half, and at 512 for the largest count not above half; one rule serves all three lengths.
- **Re-selection.** A candidate whose input without auxiliary material (the frame, the separator and the task part) already exceeds the target is passed over for the next candidate, and the count is recorded. In `G31-PP-v1` it is 0 for every input.
- **Auxiliary units.** All 15,652 JSQuAD paragraphs for `free-ja`, `reading-ja` and `extract`, sorted by paragraph key; the 164 HumanEval prompts by problem number followed by the 427 MBPP sanitized prompts by task id for `code`. They are permuted with `random.Random("20261130:performance:<kind>:<length>:<number>")`, the `seed` of the input; `reading-ja` skips the paragraphs of its evidence article and `code` its task problem.
- **Overlap with the quality sets** is allowed, because these inputs judge no quality, and it is recorded. An input overlaps a quality item when its task comes from the same unit: the same `free-ja` instruction, the same JSQuAD article as the question article of a `ja-reading` or `long-ja-*` item, or the same HumanEval problem number as a `code-gen-he` or `code-fix` item (primary or reserve). The extraction tasks come from another seed string and are never quality items. 17 of the 24 inputs overlap: all 6 `free-ja` (all 50 instructions are primary items), 5 `reading-ja` and all 6 `code` (the two code categories together use every HumanEval problem).

### 3.4 Exact length

1. The separator sentence and the task part are fixed first.
2. Auxiliary units are added whole, in their order, while the input with its frame stays below the target. The unit with which it reaches the target is the last unit. If the input is then exactly the target, nothing is cut. If it exceeds the target, the last unit is shortened from its end, character by character; at each position the whole input with its frame is tokenized again, and the first position from the end that gives exactly the target is taken.
3. When no position of the last unit gives the target, the last unit is replaced by the next unit in the order and step 2 continues. After 20 such units the tool stops with an error; a near length is never used instead. When the whole units before the last one leave less room than any unit needs, every replacement fails and the tool stops; this did not occur in `G31-PP-v1`, where no unit was replaced.
4. The final token ids are checked: their count is the target; they start with [2, 105] and their control tokens are exactly those of the frame, so no text produced a control token (the check of `select`); the template renders the content exactly as the frame around it; and the content ends with the separator sentence and the task part unchanged.
5. Each input records its unit keys in order, `cut` (the characters kept of the last unit, all of them when no cut was needed), `task_tokens` (the tokens of the input without auxiliary material), the token count and `input_sha256` (SHA-256 of the token ids written in decimal and joined by commas, as UTF-8, the `input_sha256` of `coreai-verify evaluate`).

### 3.5 Fixed values

`python3 -m Tools.LLMEvaluation performance-inputs` builds the inputs from the pinned data, tokenizer and template and writes `inputs.jsonl`: one line per input with `id`, `input_ids`, `input_sha256` and `max_new_tokens` 256, the input of `coreai-verify evaluate`. The file holds token ids of public data text and stays under `.local/`. `sets/performance.json` fixes the plan and contract versions, the tokenizer and template SHA-256, the SHA-256 of the three source files under their keys of contract §10, the SHA-256 of the separators and of the wording used (of canonical JSON, as `item_sha256`), the count and SHA-256 of `inputs.jsonl`, and for each input the values of §3.4 with its kind, length, seed string, task source, re-selections and overlapping quality items. With `--check` the command rebuilds and requires `sets/performance.json` to be byte-identical, apart from the recorded Python, tokenizers and jinja2 versions. The inputs were built twice with the same result: `inputs.jsonl` has SHA-256 `03bb405a99e00cf06824c97078785021a9194eabfc5271494a7bbd69a6524c34`.

| Input | Task source | Units | Kept characters of the last unit | Task tokens | Passed over | Quality items |
|---|---|---:|---:|---:|---:|---|
| `perf-free-ja-512-01` | instruction: ideas-2 | 5 | 9 | 48 | 0 | free-ja-0047 |
| `perf-free-ja-512-02` | instruction: summary-1 | 3 | 87 | 123 | 0 | free-ja-0011 |
| `perf-free-ja-4096-01` | instruction: compare-5 | 35 | 49 | 56 | 0 | free-ja-0004 |
| `perf-free-ja-4096-02` | instruction: steps-5 | 35 | 254 | 53 | 0 | free-ja-0033 |
| `perf-free-ja-16384-01` | instruction: summary-4 | 141 | 33 | 132 | 0 | free-ja-0027 |
| `perf-free-ja-16384-02` | instruction: translate-5 | 149 | 66 | 64 | 0 | free-ja-0046 |
| `perf-reading-ja-512-01` | article: a68804, question: a68804p26q0 | 4 | 124 | 199 | 0 | ja-reading-0036 |
| `perf-reading-ja-512-02` | article: a49809, question: a49809p0q2 | 2 | 216 | 134 | 0 | ja-reading-0179 |
| `perf-reading-ja-4096-01` | article: a276446, question: a276446p1q2 | 30 | 136 | 157 | 0 | long-ja-4k-0035 |
| `perf-reading-ja-4096-02` | article: a24209, question: a24209p17q0 | 35 | 37 | 131 | 0 | ja-reading-0186 |
| `perf-reading-ja-16384-01` | article: a119496, question: a119496p4q2 | 135 | 24 | 214 | 0 | – |
| `perf-reading-ja-16384-02` | article: a17388, question: a17388p2q4 | 138 | 74 | 201 | 0 | ja-reading-0080 |
| `perf-code-512-01` | task: 51 | 6 | 478 | 200 | 0 | code-fix-0001 |
| `perf-code-512-02` | task: 161 | 9 | 130 | 183 | 0 | code-fix-0064 |
| `perf-code-4096-01` | task: 125 | 66 | 150 | 213 | 0 | code-fix-0051 |
| `perf-code-4096-02` | task: 108 | 73 | 123 | 200 | 0 | code-gen-he-0039 |
| `perf-code-16384-01` | task: 99 | 284 | 164 | 232 | 0 | code-fix-0035 |
| `perf-code-16384-02` | task: 151 | 275 | 259 | 218 | 0 | code-fix-0021 |
| `perf-extract-512-01` | index: 0, records: 8, template: shipping | 3 | 11 | 251 | 0 | – |
| `perf-extract-512-02` | index: 1, records: 9, template: stock | 3 | 215 | 251 | 0 | – |
| `perf-extract-4096-01` | index: 2, records: 110, template: shipping | 18 | 97 | 2032 | 0 | – |
| `perf-extract-4096-02` | index: 3, records: 143, template: stock | 15 | 200 | 2045 | 0 | – |
| `perf-extract-16384-01` | index: 4, records: 466, template: shipping | 71 | 105 | 8188 | 0 | – |
| `perf-extract-16384-02` | index: 5, records: 598, template: stock | 63 | 94 | 8190 | 0 | – |

Every configuration reads the same token ids. A measuring run checks the `input_sha256` of each input against `sets/performance.json`.

## 4. Output

- Every conversation confirms exactly 256 output tokens. Stop tokens ([1, 106, 50], contract §5) do not end it: a stop token is confirmed and read like any other token until 256 tokens are confirmed. The numerator is these 256 confirmed tokens.
- Greedy decoding breaks ties by the lowest token id (contract §5).
- The same run records the position of the first stop token (the generated token index, from 0), the time from the start of input reading to its confirmation, the number of tokens confirmed after it, and, with speculation, the rounds, drafted tokens and accepted drafts after it.
- A conversation that confirms fewer than 256 tokens makes its comparison incomplete (§10).

## 5. Process and warm-up

- One process holds one configuration; two main assets are never loaded at the same time. Runs follow the common procedure of `docs/benchmarking.ja.md` (Release build, one model process, the shared heavy-job lock, power, thermal state and cache state recorded).
- The token ids of §3 are passed as they are; rendering and tokenization are not timed.
- Warm processes load assets that are already specialized; the cold record of §9 comes first. After loading, the process runs one conversation of the same shape for each length and each selection mode (greedy or sampling) that it runs, and discards it. The discarded conversation uses the first input of that length in the round's order (§6). This choice needs no extra input.
- Every conversation starts with the state cleared (`reset`) and with the same KV capacity in every configuration. `reset` keeps the capacity that the process has reached; since each process runs the lengths in ascending order and starts each length with its discarded conversation, the measured conversations of a length start with the capacity that the discarded one reached. The capacity at the start and the end of every conversation is recorded.
- With speculation the input is read with the `main` function only; without speculation it is read with the `prefill` function. These are the paths that each configuration uses.

## 6. Repetitions and order

- Greedy decoding: each input runs once in each of three independent rounds, at all three lengths. Sampling: one round (§9).
- In each round, each configuration runs in its own process. Rounds 1 and 3 run the configurations in their listed order and round 2 in the reverse order; for two configurations, N without speculation and M with MTP, the rounds are N M, M N and N M.
- A process runs the lengths in ascending order: 512, 4,096, 16,384. This is the same in every process, and §5 relies on it for the KV capacity.
- Within a round, the eight inputs of a length run in the same order in every configuration. The base order is that of the table in §3.5; round r starts at position 3 × (r − 1) of the base order and wraps around. Every input thus takes an early, a middle and a late position across the three rounds; the first input of the base order takes positions 1, 6 and 3.
- **Why fewer repetitions than the common default** of one warm-up and 20 measured runs per condition: one conversation takes about 15 to 145 seconds, estimated from the speeds measured in #748 (input read at 103 to 149 tokens per second; 38.6 to 57.9 ms per output token with speculation and 84.3 to 109.0 ms without). With two configurations, the three rounds already take about 3.3 hours of the one machine under the shared lock, which other jobs also need, and that is the most this plan takes; 20 measured runs per input would take about 20 hours. Three rounds show the variation between rounds; they do not estimate variation over longer periods.

## 7. Time definitions

Of the five times that the parent separates (§1), prefill, decode and the total completion time are defined in this section, and specialization and loading are recorded in the cold record of §9 and the process record of §11.

- The start is the call that begins reading the input, after `reset`.
- **Prefill**: from the start to the point where every input token has been read, the logits of the first output position are available and the choice of the first output token begins. It is taken on the path of each configuration (§5). Without speculation, it ends when the calls that read the input have returned: those of the `prefill` function and the `main` call for the last input token. With speculation, where the input is read with the `main` function only, it ends when the loop first calls its token choice for the first output token, after the provisional read of the last input token has returned. The choice and the confirmation of the first output token are not part of prefill; they are part of TTFT, and TTFT minus prefill is their time.
- **Prefill rate**: the number of input tokens divided by the prefill time, in tokens per second. It is reported with the prefill time.
- **TTFT**: from the start to the confirmation of the first output token.
- **Decode**: the time from the confirmation of the first output token to that of the 256th, divided by 255, in seconds per token.
- **Total**: from the start to the confirmation of the 256th output token.
- A token is confirmed when the generation loop fixes it as the next output token: without speculation when it is chosen from the logits, with speculation when its round's verification accepts it or chooses it. The tokens of one round are confirmed together at the end of that round.
- These are wall-clock times of the whole path, including drafter calls, verification, restoration and synchronization. The total is measured as such; the sum of the part times of §9 is not used in its place.

## 8. Primary metric, range and selection

- The primary metric of a configuration is the median total time of all its greedy conversations with 4,096 input tokens: 8 inputs × 3 rounds = 24 conversations. The median of an even count is the mean of the two middle values.
- Its range is the raw minimum to maximum of those 24 totals.
- Selection is that of contract §9: among the eligible configurations, the one with the smallest primary metric; when the ranges of the leading candidates overlap, the higher precision is preferred (FP16 over 8-bit over 4-bit), then no speculation.
- The minimum to maximum of the three per-round medians (each over the 8 conversations of a round) is a secondary metric of the variation between rounds and is not used for the selection. A range of per-round medians could reverse the choice without any measurement error: if no speculation takes 50 seconds on every input and MTP takes 40 seconds on six inputs and 60 on two, in every round, the raw ranges overlap and no speculation is chosen at equal precision, while the per-round medians do not overlap.
- Also reported, not used for the selection: for each input and round, the total time of a configuration with speculation minus that of the configuration without speculation that uses the same main asset; and the number of inputs whose median of the three differences is positive, that is, slower with speculation.

## 9. Secondary records

These are recorded and reported, and are not used for the selection.

- **Greedy at 512 and 16,384 input tokens**: the three rounds of §6, with the median, the raw range and the per-round medians of each configuration.
- **Prefill** (§7) of the greedy conversations of §6: for each configuration and each length, the median prefill time of its 24 conversations, their raw minimum to maximum and the three per-round medians.
- **Sampling with the distributed defaults** (temperature 1.0, top_k 64, top_p 0.95): the 8 inputs of 4,096 tokens in one round of its own, with the configurations in their listed order, each in its own process with its own discarded conversation, and 256 output tokens as in §4. Every sampled conversation starts its sampler from the seed 20261130, the same for every input and configuration, so that each input meets the same random stream in every configuration. The sampler and its version are recorded.
- **Cold**: once per configuration, before its warm rounds. The specialization cache of each asset of the configuration, the main asset and the drafter, is confirmed to miss. The record separates, for the main asset and for the drafter, the specialization and the loading, and then the first conversation: the first input of the 4,096 base order, greedy, 256 tokens. Warm processes record that the cache was hit.
- **Memory** of each process: the RSS and the footprint after its last conversation, and the process maxima (the maximum RSS of `getrusage` and the kernel's lifetime footprint peak).
- **Speculation and steps** of each conversation: the rounds, drafted and accepted tokens, and the times of the drafter calls, the verifications and the copies; without speculation, the step times.

## 10. Incomplete comparisons

A comparison is incomplete, and selects nothing, when any of the following holds. The first is the condition of the issue; the others follow from §3 to §8.

- A conversation confirms fewer than 256 output tokens.
- A conversation of §6 is missing or ended with an error, so that a configuration has fewer than its 24 conversations with 4,096 tokens.
- An input's token ids differ from its `input_sha256` in `sets/performance.json`, or a run uses another plan version or assets other than those recorded for the configuration.
- The measured conversations of a length do not start with the same KV capacity in every configuration, or the processes, discarded conversations and order differ from §5 and §6.

The same conditions make a secondary record of §9 incomplete. An incomplete comparison or record is reported as such, and its records are kept with the reason.

## 11. Records to keep

- Each conversation gives one JSON line: the plan version and the SHA-256 of this document (the `plan_sha256` of `docs/benchmarking.ja.md`); the input id and `input_sha256`; the configuration (the main asset hash, the drafter asset hash and the draft count); the round, the position in the order, the selection mode and the seed; whether it was discarded; the KV capacity at its start and end; prefill, TTFT, decode and total; the first stop token record of §4; the values of §9; and the error when there is one.
- Each process records the commit, the build configuration, the asset hashes, the model revision, the OS build, the machine, the cache state, the specialization and loading times, and the memory of §9.
- The raw records stay under `.local/` with `inputs.jsonl`; the public summary follows `docs/benchmarking.ja.md`. Slow configurations, failures and incomplete comparisons are kept.

## 12. Changes and versions

Any change to a rule, a value, an input, a wording or the procedure that builds the inputs makes a new version (`G31-PP-v2`, …). The new version updates the tables at the top and adds its own section; the sections of the old version and the results measured under it are kept with their version, as in contract §11. Adding a configuration under §2 does not change the plan. Criteria are not relaxed after results are seen.
