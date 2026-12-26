# Qwen4 inference lab

This opt-in diagnostic uses a local four-layer Core AI export on macOS 27.3 with Xcode 27.
It does not install models or change any app defaults. Do not commit input files, models or output.
Build with the external row reader in the [pinned public package](https://huggingface.co/okayuji/Qwen4-35B-A3B-coreai-4bit/tree/2fa90c940507a8f2ebb5f50495db93904aee571d).
Supply the package root above SwiftPackage, a fresh build directory, and Python 3.11 with NumPy, PyTorch and safetensors. These three dependencies
are required for the full unit-test discovery command. The CPU tests do not load weights.

```sh
cd Tools/Qwen4Lab
bash build.sh "$PACKAGE" "$BUILD"
python3 -B -m unittest discover -s tests
```

## Function switch

Use a trusted four-layer tr-qwen4-1 export with one KV pair and dynamic input length.
The published 40-layer graph is not a test fixture. Each entry takes input_ids, the full valid
position_ids and ple_rows. Export the same dynamic forward twice with shared weights and names
main and decode, or use the diagnostic mainroutes entry that appends 32 expert IDs after the
248,320 logits. Only logits are compared. Supply a local JSON array containing one object with
a tokens array of exactly 197 valid token IDs. Check all model and table hashes beforehand.

Under the shared heavy-job lock, run the following with a fresh output path and the verified
external rows directory. Use mainroutes instead of decode for the instrumented variant.

```sh
python3 -B tests/check_device.py "$BUILD/probe" "$GRAPH" "$ROWS" "$FIXTURE" "$OUT" decode
```

The graph metadata must explicitly specify tr_format.logits = last, layers = 4 and kv_pairs = 1.
Do not use an all-positions export with a dynamic output shape. The control uses main throughout. The candidate keeps the same model and mutable state and
switches after each prompt. The test records the last prompt position and five known next inputs
for lengths 1, 16, 128, 129 and 197, wrapping at the end. It checks all 30 vocabulary vectors and
rejects an unknown entry by querying the specialized model. Both process orders run (A B B A),
with a control-to-control comparison. The diagnostic medians omit length one and separate prompt, first
step and subsequent steps. Calls include row expansion, exclude file output and are not generation
throughput. Do not compare instrumented outputs as production latency.

## Memory during function loading and inference

Run the device check with `QWEN4_RESIDENCY=1`, then `python3 residency.py "$OUT"`.
Use a new directory and the same verified export and fixture for both modes.
One SharedGraph per process requests one specialization. Both functions use that model.
The exclusive specialized marker is written once per successful load. A second write
fails. Each run must have five samples and the paired tests must pass.

Compare active minus before within each process. RSS is per process, wired memory and
GPU usage are machine-wide. The sample duration includes three consecutive system
queries. These numbers overlap and neither measure nor prove physical aliasing.
Only compare memory runs with memory runs. The probes affect timing and those times
must not be used for speed comparisons.

## First call on the generation function

Run `python3 -B tests/check_priming.py "$BUILD/probe" "$GRAPH" "$ROWS" "$FIXTURE" "$OUT" decode`
under the same lock with memory sampling off. All four processes switch to the same
generation entry. Only the middle two perform a one-token call with fresh, disposable state.
No cache from that call belongs to the first real input. Every vocabulary byte, including
each continuation, must match in both orders and between controls.

The preparation field measures scratch allocation and execution after loading, including
discarding state. First prompt and first decode measure length one. The transition and
steady medians use longer prompts. Include preparation when assessing startup cost.
This is a diagnostic with known tokens, not time to first user-visible output.

## Recovery after idle

Use the same four-layer graph with the decode entry, lock and fresh directory as above.
Run `python3 -B idle.py "$BUILD/probe" "$GRAPH" "$ROWS" "$FIXTURE" "$OUT"`.
The probe warms both modes and checks all vocabulary bytes across six greedy steps against a fresh reference,
including after a deliberately interrupted request on reversed tokens.
The reversed input must yield distinct scores before injecting CancellationError at step two. Its state is discarded.
It does not test cancellation while a GPU command is running.
The fixed-length diagnostic does not stop at EOS.

Every sample follows a new continuous split request, then a measured idle period
with no inference. The following request uses either both functions or main only.
The functions remain loaded. Each call starts with empty state.
The output groups both orders by requested idle duration and records actual delay,
request duration through the sixth prediction, and memory immediately after the
request. The raw schedule is kept alongside the output as `$OUT.idle.txt`, even on failure.
Timings include copying the logits but exclude model load, idle, post-call comparisons and sampling. Two observations per mode
and gap do not establish a percentile or a universal idle threshold.

## Exporter comparison

This experiment targets CPython 3.11 on Apple silicon. Start with a verified, frozen
apple/coreai-models checkout at 6b4677fb and its existing .venv. To create a separate
environment use `bash export-env.sh "$APPLE" "$NEW"` with a fresh path. It installs
two exact wheels by hash and reads other dependencies from the baseline. It deliberately
overrides two upstream pins for this experiment. It is not an officially supported lockfile.
Leave both the checkout and its original environment unchanged. Run your existing
four-layer export with the same verified sources, recipe, seed and row table using
each interpreter in turn, replacing only the converter interpreter with
`$NEW/env/bin/python -IB` for the candidate. Preserve any failure stage and log.

For each successful export provide a folder with a model/ directory containing the
tr-qwen4-gg4-l4 export and source-verified.json containing the original 41 verified
file records under items, with size and sha256. The latter is a record of external
verification, not a substitute for hashing the source shards during conversion.
Use trusted local data only. Under the shared lock run the same probe on both:

```sh
python3 -B compare_exports.py "$BUILD/probe" "$OLD_EXPORT" "$NEW_EXPORT" "$ROWS" "$FIXTURE" "$OUT"
```

The script checks 40 encoded tensor records, quantization, input, row data and export
metadata before and after execution. It compares 30 positions on main and records
both producer and graph identifiers. This is a numerical check. Never infer a speed
improvement or bitwise identity of the original weights from matching predictions.

At this checkout the streaming export requires a packing memo tested only with
coreai-torch 0.4.3. With 0.4.4 the four-layer export stopped at the packing memo
check after quantization. The paired diagnostic omits `--stream-weights` in both
environments, retaining the version guard. Check available memory and disk before
using a buffered loader. This check is limited to four layers.

## Correlating host and device intervals

Export these three xctrace tables from the same serial Metal System Trace run to a
private directory, naming each file after the schema with an .xml suffix.

- metal-application-intervals
- metal-application-command-buffer-submissions
- metal-gpu-intervals

Use `python3 timeline.py "$TABLES" "$PROCESS" "$SCHEDULE"`. The exact process display
name includes its PID. Supply the independently verified call order as a JSON array
of [phase, expected GPU interval count] pairs. Phase is prompt, transition or steady.
One captured sample started during decoding. Its schedule was one transition and
12 steady calls, followed by six groups of one prompt, one transition and 12 steady
calls. In that recording each prompt had 174 intervals and each decode call had 53.
These counts are not model invariants. To align ordinal positions, all calls in
one phase must have the same expected interval count. Analyze different counts in
separate recordings.

The report joins commands by submission end within half-open Encode MPSGraph windows.
It rejects concurrent host calls, ambiguous joins and incomplete coverage. GPU intervals
outside the selected calls are counted separately. An invalid schedule cannot prove the
identity of two equally sized steps. GPU activity is the union per call; do not add the
durations of overlapping commands. Ordinals are positions within each ordered list, not
layer or kernel names. The tail after encoding is a dependency window, not measured CPU
sleep. No claim is made about unobserved applications or speed without tracing.

## Grouping Q4_K expert rows

Compile Metal/Experts.metal with xcrun metal and metallib and build Metal/Trial.swift
with Swift 6, -O and -parse-as-library. Run experts.py with the executable, library,
verified local fixture directory and new empty results directory under the shared lock.
The fixture has eight little-endian UInt32 indices in routes and 256 experts in each
of gate_up_proj.q4 (1024 rows of width 2048) and down_proj.q4 (2048 rows of width
512). Each row has 144 bytes per 256 values. The .x Float32 files have respectively
one and eight input rows, with eight Float32 output rows in each .ref0 file.
manifest.json contains files mapped to their SHA-256 values under files.

Check the full rows and a permuted seven-row tail against independent references
for each variant. Six warmups precede 36 rotated measurements at 16 dispatches per
command buffer. Report the GPU duration per dispatch. This benchmark isolates
packed expert reads, not the Core AI GatherMM implementation or model throughput.

From this directory, compile into a new private build directory:

```sh
xcrun -sdk macosx metal -std=metal4.0 -c Metal/Experts.metal -o "$BUILD/Experts.air"
xcrun -sdk macosx metallib "$BUILD/Experts.air" -o "$BUILD/Experts.metallib"
xcrun swiftc -swift-version 6 -O -parse-as-library Metal/Trial.swift -o "$BUILD/bench"
```

Then, under the lock, run
`python3 -B experts.py "$BUILD/bench" "$BUILD/Experts.metallib" "$INPUTS" "$OUT"`.
The fixed experimental selection uses two rows for a full 512-input down projection
and one otherwise. It is a hypothesis to compare against all measured variants.
Supply distinct expert IDs and a private output directory. The tool saves a slice
of the input weights for the tail check; never include the output in a commit.

## Attention output gate

Compare an explicit copy plus activation against direct indexing into a Q K V gate
buffer. Both read attention output in head-major order and write in token-major order.
This synthetic BF16 microbenchmark also checks a padded row with a non-vector tail.
The copied reference must match an independent CPU calculation within 0.004 absolute,
and every trial of both paths must be bit-identical. Each of 40 timed pairs uses 16
dispatch groups per command buffer, reversing the order between pairs. Times are
microseconds per group. Build the Metal library from Metal/Gate.metal, build Bench/Gate.mm
as C++20 with ARC, Foundation and Metal, and pass the library path to the executable.
This isolates an explicit copy. It does not show that Core AI makes one.

Run `bash build-metal.sh Gate Gate "$BUILD"` using a new directory, then run
`"$BUILD/bench" "$BUILD/kernel.metallib"` under the shared lock.
Each row contains token count, number of heads, head width, input row stride in
elements, output count, then the copy and direct times in microseconds.
The executable returns nonzero for any numerical or execution failure.

## Sensitivity screening

Use separate calibration and held-out token sequences. Never include the evaluation
suite in the selection data. The allowlist covers only combined QKV/gate and output
projections in recurrent layers. Savings are a logical byte count for 32 values with
34-byte and 20-byte representations. Extra alignment and dispatch costs are not included.
When comparing layer outputs, softmax over feature channels is a proxy, not a next-token
distribution. Test selected groups together and on held-out inputs before promotion.

Under the shared lock, use the original arm64 macOS export environment with
PyTorch 2.9, safetensors and the pinned Core AI modules. Run
`python3 -B screen.py "$PACKAGE" "$SOURCE" "$GGML_BASE" "$CASES" "$NEW_REPORT"`.
Use the trusted package root from the function switch instructions, the local
Qwen4-35B-A3B snapshot at c93e56b8, and the trusted libggml-base.dylib build from
llama.cpp b8d32bd4. These are code dependencies. The pinned source file inventory
and the six original Q8 encodings are verified before reporting any conclusions.
CASES is a private JSON file with nonempty calibration and held arrays of short
token ID lists. Use small independent corpora and exclude the final evaluation
suite from both. The screen runs complete histories for recurrence but omits each held token whose
entire causal prefix was seen in calibration or in an earlier held sequence.
Each held sequence must contribute at least one unseen position. Calibration
counts retain repetitions. Held positions represent distinct prefixes; they are
not statistically independent draws.

Each of the first three recurrent layers receives the same RMS-normalized embeddings,
not contextual activations from the preceding layer. Report individual input and
output projection changes, both together, and an output-only 128-row candidate.
The single-tensor shortlist and tile position use only calibration rows. The tile
is an experiment even if its peak KL exceeds the shortlist threshold of 0.001.
Inspect held-out results separately. These CPU diagnostics use dequantized
coefficients and float32 arithmetic. They do not export a model or predict its speed.

## Recurrent update, normalization and gating

Compile the Metal library and the Objective-C++ executable as in the gate diagnostic
with the common Measure.hpp on the include path. Pass the library file as the only argument.
Three time-ordered positions update 32 independent 128 by 128 states from synthetic
projected inputs. The diagnostic compares a separate RMS normalization and gate with
a single dispatch that updates state and gates the readout. The second pair includes
a 4096 to 2048 projection. All intermediate states and outputs must be within 2e-5
of an independent double-precision calculation. Values are microseconds per position
on the GPU, median over 32 pairs, with four repetitions per command buffer.

Build with `bash build-metal.sh Recurrent Recurrent "$BUILD"` and under the lock
run `"$BUILD/bench" "$BUILD/kernel.metallib"`. The trial uses float32 activations,
a half-precision output projection and fixed dimensions. Inputs stand in for
already projected and preprocessed Q, K, V, gate, decay and update scale.
It does not implement an entire recurrent layer or estimate model throughput.
Each group of 128 threads handles one head on a device with 32 lanes per SIMD group.
The recurrent report includes the maximum absolute error, trial, zero-based
position and element index per tensor for both paths against the reference and
against one another. Any value outside tolerance invalidates the comparison.
A nonzero exit rejects all reported times, including those preceding a failure.

## Vocabulary projection and selection

Use the build-metal.sh invocation below. The Vocabulary kernel requires
`-fmetal-math-mode=safe` to preserve NaN and infinity checks. The script
sets that flag for Vocabulary. Do not reuse the default fast mode from Gate. Supply exactly 540,344,320 bytes of
trusted Q8_0 data (248320 by 2048) on stdin. The benchmark uses a sinusoidal
feature vector. It checks all scores against a double-precision reference, the
winning ID of each four-row tile and the global result. It rejects nonfinite
scores. Tests include ties, all scores at the lowest finite half value and the
last row as winner. Compare full and four-row output before a two-pass reduction.
Medians cover 22 pairs after four warmup pairs. No host model or application
throughput is measured.
Build with `bash build-metal.sh Vocabulary Vocabulary "$BUILD"`. Under the shared
lock, pipe the packed row-major lm_head matrix to `"$BUILD/bench" "$BUILD/kernel.metallib"`.
Each group of 32 signed bytes is preceded by one little-endian Float16 scale.
Use a verified local matrix, not a whole GGUF file. The diagnostic requires
finite scores in half precision, maximum absolute error below 0.125 and the
same first maximum as the double reference rounded to half. The two outputs
are GPU times in microseconds per projection including selection.

## Submission grouping

Compile Bench/Submission.mm using Measure.hpp and the same build flags as Gate.
Pass the Recurrent Metal library. This uses projected synthetic inputs at three
positions. Encode nine dispatches in nine, three or one command buffers. Wait for
all committed work before reusing any resources. Timings are host microseconds,
reported separately for submission, remaining wait and total. The diagnostic
limits the number of known steps to simulate EOS. Cancellation stops after the
first commit, including when the full batch is already in flight. It does not
cancel device work. Every subsequent output and state must match a clean run.

Build with `bash build-metal.sh Recurrent Submission "$BUILD"`. Under the shared
lock, run `"$BUILD/bench" "$BUILD/kernel.metallib"`. The three numbers are
independent medians over 36 trials per configuration. Total includes encoding,
submission and waiting for completion. Do not add medians. The input is synthetic;
no runtime is asked to predict an unknown future token.

## Metal 4 submission comparison

The executable compares four serial 2048→512→2048 gated MLP residual sublayers with
synthetic features and distinct half weights. It is a component, not a full decoder.
Build Layers with the same flags and helper as Gate. A legacy reference and three
Metal 4 configurations run in rotated order after eight warm-ups. Every output of
every layer must match the reference exactly. Times include CPU recording and
completion. Compare a single commit with four commits that wait only at the end
(pipelined) as well as four separate waits. If Metal 4 setup is unavailable the
legacy path runs instead; do not label fallback measurements as Metal 4 results.
Metal 4 requires macOS 26 or later to run this diagnostic.

Use `bash build-metal.sh Layers Layers "$BUILD"` and run
`"$BUILD/bench" "$BUILD/kernel.metallib"` under the shared lock with an external
timeout. To exercise the fallback on a Metal 4 device, repeat with
`QWEN4_LEGACY_ONLY=1`. It must return only `supported=0 fallback=legacy`.
The supported path uses explicit residency, immutable argument tables per layer,
intra-encoder barriers for the grouped path and cross-command dependencies for
the pipelined path. The allocator is reset only after completion feedback.

## Residual mixing with projections

Use Connection with Measure.hpp as in the gate experiment. Four normalized streams
of 2048 features feed a 256-dimensional low-rank projection and four injection
weights. Compare four variants of output mixing and residual writes, before and
after fusion into the adjacent projection. Weight storage is half precision;
arithmetic is float. A synthetic 2048-wide transform stands in for a block output
projection. Check the low-dimensional coefficients, mixed input and all updated
residual streams against a double-precision reference for every run.
Report the GPU medians over 32 rotated trials. This does not test whole-model
output, BF16 rounding or actual attention.

Build with `bash build-metal.sh Connection Connection "$BUILD"` and execute
`"$BUILD/bench" "$BUILD/kernel.metallib"` under the lock. Inputs use a separate
RMS normalization per residual stream with unit scale, computed outside timing.
Each variant reports its own maximum error (threshold 1e-4) and time including
all three projections. Four warm-up trials precede 32 measured trials with eight
repetitions per buffer. The order rotates between trials.

## Draft validation

Use the transactional validator with a fork that isolates all mutable state, including
the valid KV length, causal convolution and recurrence. Only adopt the returned state
after success. The final emitted prediction has not yet been consumed. A rejected or
interrupted private branch is discarded. The reference check intentionally keeps the
sequential target on the critical path. It cannot prove a throughput improvement.
Audit requires all vocabulary rows and the state and next-input checks. The replay
helper uses known decisions and must never be reported as model inference.

### Window check on a four-layer export

The on-device experiment requires a trusted four-layer export with the usual
last-position main and an additional dynamic `verify` entry. The latter must
return one 248320-wide Float16 row per input position and accept the same state
and input layout as main. Provide a private MTP trace as JSON with three arrays.
`expected` has 14 successive non-stop target IDs, `first` and `second` each
have 13 proposal IDs, starting immediately after each of the first 13 anchors.
Generate the trace with the original MTP head on the same prompt and model.
Do not feed target predictions into the proposal head in a throughput test.
Rebuild with build.sh. Under the shared lock, with a new output path:

```sh
set -eC
umask 077
"$BUILD/probe" "$GRAPH" "$ROWS" "$FIXTURE" "$OUT" main --windows "$DRAFT" > "$OUT.windows" 2> "$OUT.errors"
python3 -B validation.py < "$OUT.windows"
```

The diagnostic forks the full state (including both KV buffers) before the
batched call. Discard that branch, then consume only the anchor and sequentially
confirmed prefix on the copy. Compare the valid history, fixed states, and the
next input's full vocabulary and fixed states against fresh sequential replay.
The interrupt control discards the entire window after verification. It does
not interrupt an in-flight GPU command. A real cancellation aborts the probe.
Two- and three-position windows use 12 and 11 offsets respectively, reserving a
next token for the comparison. All four conditions must run at each offset.

The raw fields are condition, offset, width, number of accepted draft tokens,
number of inputs consumed, verification time, replay time and snapshot time (ms).
Snapshot time includes allocation, zeroing and copying all five buffers, including
the full 4096-position KV capacity, and saving the prefix. If a proposal is
rejected, the accepted count is the zero-based index of the first rejected
draft. Inspect the raw rows and errors on failure. Only the mtp rows use actual draft proposals. Forced and matched windows are
controls. Failure of a control invalidates this acceptance experiment.
Times exclude producing proposals and building reference trajectories.

## DFlash2 diagnostic

The [draft configuration](https://huggingface.co/RadixArk/Qwen4-35B-A3B-Dflash2/blob/162f0a55c9d0649a91eaf7d4514df15f6c5c95c8/config.json)
names five layers. Follow the [target tap conversion](https://github.com/ggml-org/llama.cpp/blob/b8d32bd4fb5af838843a6616776b9a44dc3ac0b3/conversion/qwen.py#L1004-L1024)
to obtain the inputs to attention in layers 20, 24, 28, 32 and 36. Do not
substitute the mean residual. Build Taps.cpp against the matched llama.cpp checkout
and libraries at b8d32bd4. Use the trusted local directories containing the three
Q4_K_M shards of ggml-org/Qwen4-35B-A3B-GGUF (3491e7cd), original
Qwen/Qwen4-35B-A3B snapshot (c93e56b8), the pinned package root and the draft
at the revision linked above. The script checks file hashes. Use Apple silicon
with PyTorch MPS, safetensors and NumPy and an already verified local executable.
Run the Python command under the lock and a time and memory monitor.

```sh
xcrun clang++ -std=c++17 -O3 -I"$LLAMA/include" -I"$LLAMA/ggml/include" Taps.cpp \
    -L"$LIB" -lllama -Wl,-rpath,"$LIB" -o "$BUILD/taps"
python3 -B check_draft.py "$BUILD/taps" "$GGUF" "$SOURCE" "$PACKAGE" "$DRAFT_DIR" "$FIXTURE" "$REPORT"
```

The helper consumes exactly 197 little-endian token IDs on stdin. It returns
a feature tag and layer IDs, followed by the target prediction and five arrays
of float32 attention inputs at each step. The parent requests continuation
one position at a time. Each call consumes only the target choice and all
predictions are checked against a separate target-only run. Suggestions never
replace target decisions. The protocol stops at EOS or a limit of 14 predictions.

Each window reports its anchor position, proposed count, checked count (including
the first mismatch), matching prefix and reason for closure. A matching draft can
end by exhaustion, EOS or the step limit. A mismatch closes the window immediately.
The outer stop reason is recorded separately. Do not count unchecked suffixes as
misses. The report also includes proposal times and whole loop times. The first step includes process
startup and model loading; the first proposal can include shader compilation.
The diagnostic recomputes keys and values for each window and verifies every
step serially. It cannot establish a speedup for a batched verifier. It uses
a llama.cpp CPU target, not a Core AI target.

## Restricted span prediction

This opt-in experiment learns a four-way route from synthetic labeled examples:
keep, remove one filler at the start, remove one after a particle, or defer.
Use a reviewed local policy with the allowed filler set, script and sentence
grammar, endings, particle, final punctuation, exclusions for sensitive wording,
and uncertain expressions. The learned score cannot override the grammar.
Only an exact source span can be removed. A missing decision requires normal
inference. The caller must still apply its request limits and existing output
protections before displaying a suggestion. Always retain the original.

Fit on independent synthetic examples only. Pass all held-out texts and the evaluation
corpus as exclusions. Report direct edits, unchanged decisions and normal-inference
requests separately. Count the cost of routing, checks and retries. Never derive
generation throughput from the number of edits or skip the semantic check when
two answers use different punctuation.

Run `python3 -B evaluate_edits.py "$PACKAGE" "$INPUTS" "$NEW_REPORT"` under
resource monitoring on the test Mac. Use a trusted checkout of the pinned
package, including its built qwen launcher. That launcher acquires the model
lock for its own serve process; do not double-lock it. This is an offline
comparison on private synthetic data. It does not store or publish the model.

The input JSON contains a trusted policy, training pairs under train, additional
evaluation strings under excluded, and an array of held records. Each training
pair is a string followed by an integer (0 keep, 1 leading removal, 2 internal
removal, 3 defer). A held record contains text and expected. A null expected
value means the model must defer. The held text is never used for training and
expected values are read for scoring only. Use reviewed synthetic examples and
policy, not an untrusted regular expression or text from a production log.

A policy supplies lists of fillers, risk substrings, ambiguous markers and
endings, a particle, a period, and full-match regular expressions alphabet and
grammar. Use a closed grammar for harmless requests. Include negative instructions,
corrections, authorizations, numeric exceptions and quoted/code content in the
defer tests. The policy is language-specific. The example in test_edit_span.py
only demonstrates the schema and must not be used as a general safety filter.

Each held example runs twice with normal processing and twice with classification
(ABBA then BAAB). The direct route times classification and the local output
decision; fallback and control include the normal CLI round trip. Summaries use
the mean per document followed by statistics across documents. Startup, warm-up,
training, scoring and file output are excluded. Identical fallback responses do
not certify correct semantics. No user-facing shortcut is enabled by this tool.

## Host for a local 40-layer experiment

Use a separate working copy of the pinned package and a local full-depth export
verified against the original, with the same dynamic forward exported as both
`main` and `decode`. First run the four-layer vocabulary checks above. The
distributed single-entry model cannot run the alias experiment.

```sh
python3 -B host_variant.py "$PACKAGE" "$NEW_SOURCE_DIRECTORY"
```

The generator checks the pinned input digests, applies the source changes in
reverse line order, verifies each output digest and creates two Swift files
in a fresh directory. It does not create or install a model. In the isolated
copy only, use the files in place of Kernel.swift and Output.swift under
SwiftPackage/Sources/TRQwenKit. Use the inventory and StorePlan+Candidate.swift
generated for that export, never an identity from another model. Build TRQwen
in release mode with the pinned dependencies, run the package tests and keep
the matching resource bundles next to the executable. Use the package launcher
and verify the assets before any measurements. All runs require exclusive
access through the shared heavy-job lock. Do not nest launchers holding it.

- `SIX_ENGINE=single` or unset uses main for the entire request.
- `SIX_ENGINE=alias` loads two functions on one specialized model, checks their
  input, output and state descriptors, and uses decode only after prefill.
- `SIX_ENGINE=idle` keeps both functions loaded and uses only main for the
  first request or if three seconds have passed since generation ended.

For a separate idle sensitivity test, run the generator with `--idle-1750`
and another new destination. That source changes only the idle comparison
to 1,750 ms. It uses a separate output digest. Build it separately, verify
the same graph and compare `SIX_ENGINE=idle` around 1.5 and 2 seconds.
Measure through the next request and include the first request after load.
This setting is not a claim of lower steady-state decode cost.

The probe adds per-token timing to the local diagnostic output. Both arms
must use identical timing code. The experiment neither changes app settings
nor provides a portable threshold for idle behavior.

## Selection for integration

Use `python3 -B selection.py < comparison.json > report.json` with trusted local
records. Keep the input private. The report includes aggregates and reasons
for each decision. It never modifies the package or the application.

- `keys` holds the fixed 83 distinct document keys in forward order.
- `candidates` is an array of 17 entries in issue order. Use null for an
  experiment without a comparable autonomous benchmark. A kernel timing,
  trace, known-token replay or partial run cannot qualify.
- Each measured entry has `abba` and `checks`. The four arrays in `abba` are
  control forward, candidate forward, candidate reverse and control reverse.
  Supply just the 83 measured rows per array, excluding warm-ups. Each row
  includes `key`, `prompt` (input token IDs from the trial), `tokens` (autonomous
  output IDs with EOS), `stop` (eos), `cached` (zero), `thermal` (0 or 1), and
  `first`, `elapsed`, `ready` in seconds from the request start. Mismatched
  inputs, output IDs or orders invalidate the comparison.
- Supply independently verified evidence in `checks`. Required counts are
  `fortyLayers` 40, `qualityCases` 108, `newFailures` 0 (check each document,
  including protected expressions), `cliIdentical` 185 (status and content),
  `longCorrect` 14 and `recoveryChecks` 11. `numericVerified`, `greedy` and
  `gpuBudgetVerified` must be true. Omit any unverified check.
- Deltas are candidate minus control. Supply `rssDeltaGB` and `wiredDeltaGB`
  at the end of the short burst and `peakDeltaGB` for peak process RSS in
  decimal GB. Use worst paired deltas. Include the largest idle median increase
  across pauses as `idleDeltaMS`, the practical CLI median delta as `cliDeltaMS`
  and the largest p95 delta across pauses and the CLI as `p95DeltaMS`.
- When more than one candidate qualifies, include the measured `combined`
  entry in the same format. Its checks must name the exact qualifying
  `members` in increasing order (one-based). Otherwise retain the control.

Rates include EOS and exclude the first token and its latency. A gain in
throughput and a reduction in elapsed time must each hold in both orders
and exceed the larger of the two median absolute deviations and both
within-arm differences between run medians. The minimum rate is 49 tokens/s.
The report also shows the 52, 60, 65 and 70 targets. This experiment allows
at most 2 GB extra RSS and wired memory, no added peak RSS and no increase
in first-token median, ready p95, CLI median or the supplied pause and tail
deltas. An empty `selected` list keeps the baseline. See test_selection.py for
synthetic fixtures. The checks are external measurements, not model outputs.

Missing or invalid external measurements cannot pass selection. Nonfinite
external numbers are reported as null alongside their rejection reasons.
Unknown fields are discarded. Invalid timing or token traces invalidate the
entire comparison and cause a nonzero exit without a partial report.
