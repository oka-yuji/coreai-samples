# Gemma 4 31B engine checks

`ModelIntegrationTests` in `CoreAISamplesKit/Tests/CoreAIBackendTests` has three checks that load a Gemma 4 31B asset into `Engine`: the call shapes (`gemma4CallShapes`), the extra outputs (`outputRowsFollowTheLastCall`) and the provisional reads (`provisionalReadsOnTheAsset`). The default `swift test` skips them; each runs only when its variables are set.

- Take the shared heavy-job lock described in `AGENTS.md` before a run, and run one check at a time.
- `check.sh` clears the `COREAI_*` variables, so run `swift test` directly.
- Do not call a multi-token `main` after the `prefill` function on the same engine. On an asset with a `prefill` function this can abort the process in MPSGraph ([Call shapes](verification.md#call-shapes)).
- A check that writes a report refuses an existing file.

## Call shapes

[Call shapes](verification.md#call-shapes) in the verification guide describes the rule, the variables, what `gemma4CallShapes` checks and its report. Run it with `--force-resolved-versions`, like the other package tests:

```bash
COREAI_GEMMA4_SHAPE_BUNDLES=/path/to/bundle-a:/path/to/bundle-b COREAI_GEMMA4_SHAPE_REPORT=/new/report.json swift test --package-path CoreAISamplesKit --force-resolved-versions --filter ModelIntegrationTests.gemma4CallShapes
```

## Extra outputs

`COREAI_OUTPUT_ROWS_BUNDLE` names a bundle of the first layers of Gemma 4 31B whose `main` function returns `hidden_states` and `tap_hidden_states` and whose `prefill` function returns `tap_hidden_states`. The test fails on an asset without a `prefill` function.

```bash
COREAI_OUTPUT_ROWS_BUNDLE=/path/to/gemma4-31b-first-layers-main-prefill-bundle swift test --package-path CoreAISamplesKit --force-resolved-versions --filter ModelIntegrationTests.outputRowsFollowTheLastCall
```

`outputRowsFollowTheLastCall` checks that:

- the rows of the outputs that a call reads can be read, and only the rows of that call;
- after the next read, `reset`, `restore` and `unload`, and for an output that the call did not read, reading a row fails with `notRead`;
- a name that the function does not have, and `logits` of `main`, are refused with `unreadableOutput` before the call, and the engine does not change.

It does not call a multi-token `main` after the `prefill` function.

## Provisional reads

### The engine

`readProvisionally(_:outputs:)` reads tokens with `main` and keeps the logits row of every token, and the rows of the outputs that it names, until `keep(_:)` confirms the first of them or `discard()` drops them all.

- The read state (`EngineReadState`) and the rows (the token count, the logits and the `OutputRows` from before the read, and the logits and output rows copied after each call) are stored properties of `Engine`. Only the owner of the `EngineBox` row in `AGENTS.md`, one sequence of operations inside the lock of `Runtime`, uses them. No view or `NDArray` leaves the provisional read.
- During a provisional read the engine accepts only the row lookups (`provisionalLogits(row:)`, `provisionalToken(row:)` and `provisionalOutput(_:row:)`), `keep`, `discard`, `reset` and `unload`. `prefill`, `step`, `readInOneCall`, `restore` and another provisional read throw `inProgress`.
- When a call throws, including a cancellation error thrown by the call, the engine cannot continue until `reset` or `unload`: the reads, `restore`, the row lookups, `keep` and `discard` throw `needsReset`. When the task is cancelled after a call has succeeded, or the rows cannot be copied, the engine returns to its state before the provisional read and throws (`CancellationError` for the cancellation).
- `checkpoint()` stops on a precondition during a provisional read and after a failed call.
- After `keep` and after `discard`, `logits(row:)` throws `noLogits`.
- An asset with fixed states is refused (`fixedState`).
- The asset contract, which is not checked at run time: later calls do not rewrite the key-value entries of the kept prefix, the next write overwrites the entries at the discarded positions, and nothing outside the length of the position list is read.
- The implementation adds no `unsafe`, `@unchecked Sendable` or `nonisolated(unsafe)`.

`EngineProvisionalTests` checks the engine with a fake run: the rows, `keep`, the discarded tail and its sentinel, `discard`, split calls, capacity growth, the refused operations, a failed call, cancellation after a successful call, refusal before the start, the range of `keep`, and `reset` and `unload`. Mutation runs confirmed that it detects the changes. The model check below supports the asset contract empirically.

### The model check

`COREAI_PROVISIONAL_BUNDLE` names a bundle of the first layers of Gemma 4 31B in FP16, and `COREAI_PROVISIONAL_REPORT` a new JSON file:

```bash
COREAI_PROVISIONAL_BUNDLE=/path/to/gemma4-31b-first-layers-fp16-bundle COREAI_PROVISIONAL_REPORT=/new/report.json swift test --package-path CoreAISamplesKit --force-resolved-versions --filter ModelIntegrationTests.provisionalReadsOnTheAsset
```

`provisionalReadsOnTheAsset` accepts only an asset whose `source.hf_model_id` is `google/gemma-4-31B-it`. It encodes a fixed English text with the bundle's tokenizer, keeps `<bos>` and the next 299 tokens, and reads them with `main` only. Each scene uses a new engine:

1. A prefix of 24 tokens, a provisional read of 8 tokens, `keep(4)` and 3 more tokens, run twice (A/A).
2. The same with a provisional read that differs only from its fifth token on (A/A′).
3. A prefix of 40 tokens, a provisional read of 8 tokens, `discard()` and 4 tokens, against the same 4 tokens without the provisional read.
4. A prefix of 252 tokens, a provisional read of 8 tokens that crosses the key-value capacity of 256, `keep(4)` and 3 more tokens. The capacity must grow from 256 to 512.
5. A prefix of 100 tokens, a provisional read of 8 tokens that the call-shape rule splits into 7 + 1, its rows, `keep(8)` and 3 more tokens.

A/A, A/A′ and the same-call runs of scenes 4 and 5 compare the logits right after `keep` and those of the 3 following tokens (4 rows). The discard compares the logits of the 4 tokens read after `discard()` (4 rows), not those right after it. The one-token runs are compared on the logits of the 3 following tokens in scene 4 (3 rows), and on the 8 rows of the provisional read and the logits of the 3 following tokens in scene 5 (8 and 3 rows). A/A, A/A′ and the same-call runs of scenes 4 and 5 also compare the `hidden_states` row of the last kept token.

- **Same call shapes:** A/A itself, A/A′, the discard, and scenes 4 and 5 against a run that reads the same tokens with the same call shapes (`readInOneCall`) and copies the `keep` with `restore`. When the logits and the `hidden_states` of A/A are equal byte for byte, these comparisons use the byte rule. Otherwise they use the rule of contract §4, with the `hidden_states` at a cosine of 0.999 or more and no non-finite values.
- **Different call shapes:** scenes 4 and 5 against a run without the provisional read that reads one token at a time, including the rows of scene 5. These always use the rule of [contract §4](specs/gemma4-31b-quality-contract.md#4-layer-1-numerical-checks) for the same assets called differently: on each row the top-1 tokens are the same, or only the top-2 tokens are swapped and on each side the logit distance between its top-2 tokens is within 8 float16 ticks; the maximum probability error is 0.03 or less; and there are no non-finite values.
- Scenes 4 and 5 pass only when both of their comparisons pass. Byte equality compares bit patterns, and every comparison requires that both runs have no non-finite values.

The report has the bundle name, `main_hash`, the token count, the rule of the same-call comparisons (`same_call_rule`), the key-value capacity before and after scene 4 and, for each comparison, its rule, its verdict and its values: the rows equal byte for byte, the top-1 or near-tie result of each row, the largest logit difference, the maximum probability error, the non-finite count and, where compared, the bit equality, largest difference, cosine and non-finite count of the `hidden_states`. It does not record token IDs. The test fails when a comparison does not pass or the capacity does not grow from 256 to 512.

## Speculation loop

`generateSpeculatively(_:maxTokens:stopTokens:hiddenOutput:maxDrafts:drafter:onToken:)` is the greedy generation of `generate` with drafts. Each round adds the top token of the current logits (the anchor) to the output and notifies it. When the output reaches `maxTokens` or the anchor is a stop token, the loop ends there without reading the anchor, as `generate` does not read its last returned token. Otherwise the drafter proposes up to k′ = min(`maxDrafts`, the room left in the context - 1, the tokens left in the output) drafts, `main` reads the anchor and the drafts in one provisional read, and the loop accepts the drafts that equal the top tokens of the rows before them, from the first draft on. The acceptance compares token IDs only, without the near-tie rule of contract §4. The loop keeps the anchor and the accepted drafts, and the next anchor is the top token of the last kept row. When an accepted draft reaches `maxTokens` or is a stop token, it is the last token of the output: the provisional read has read it, but the loop keeps only the tokens before it, so the kept state does not contain it, as in `generate`. With k′ below 1, or when the drafter returns no usable draft, the round reads the anchor alone through the same provisional read.

- The loop starts from an empty `Engine` and refuses an engine that has read tokens (`SpeculationError.engineNotEmpty`) without changing it. It reads the input with `main` only: all but the last token with `prefill(_:usePrefillFunction: false)`, and the last one with a provisional read of the hidden states and `keep(1)`, so that the first drafter request has the hidden states of the last input position. It never calls a multi-token `main` after the `prefill` function. An input longer than the context gives the error of `generate` before any call.
- The drafter is one `async throws` function from a `DraftRequest` to token IDs. The request holds owned values only: the anchor, its position (the number of kept tokens), the hidden states of the last kept position and k′. The loop passes neither the `Engine` nor its buffers or views, and does not keep the drafter. It uses the first k′ tokens that the drafter returns, up to the first one outside the vocabulary (negative, or `vocabSize` and above).
- The loop runs inside one sequence of operations of the `Engine` and stays in it across the awaits of the drafter: the caller holds the exclusion of the `EngineBox` row in `AGENTS.md` for the whole call. It adds no `unsafe`, `@unchecked Sendable` or `nonisolated(unsafe)`.
- It checks cancellation after the drafter (a `CancellationError` before any read of the round) and just before keeping (the read is discarded first). Drafts are notified only after the keep of their round, so rejected drafts and the drafts of a round that ended before keeping are never notified. A notified token is never taken back: the notified tokens are always a prefix of the output. Where the logits do not depend on the shape of the calls, as on the fake run of the tests, the output is that of `generate`. On an asset, the logits of a multi-token call and of one-token calls agree only within the rule that Provisional reads describes for runs with different call shapes, so a near tie can give another token than `generate`; the comparison on assets belongs to a later unit.
- When the drafter throws, the loop throws its error and the engine stays as it was at the start of the round, ready to read on. When the call of `main` in a provisional read throws (a cancellation thrown by the call included), the engine needs `reset`. In the other failures of a provisional read (a refusal before it starts, rows that cannot be copied, a cancellation after a successful call), the engine stays in, or returns to, its state before the read and reads on, as described in Provisional reads. The loop never falls back to `generate`.
- The result has the output tokens and a record: the rounds (the provisional reads after the input), the drafts read, the accepted drafts, and the time spent in the drafter and in the provisional reads. The `Engine.Stats` type is unchanged, and provisional reads add nothing to its token counts or to its prefill and decode seconds: a run of the loop adds only the input except its last token to the prefill count and seconds of `stats`, and nothing to its decode count and seconds. When `measuresPreparation` is on, every model call, a provisional read included, still adds to `prepareSeconds`.

`EngineSpeculationTests` checks the loop with the fake run of the engine and fake drafters, without a model. `acceptedDraftsCountTheLeadingMatches` covers every pair of draft and top token lists of up to three tokens out of three. `matchesTheSequentialGeneration` runs seventeen drafters (always right, always wrong, wrong from each position, random, short, long, empty, and with a negative token or a token at the vocabulary size) under twenty-three conditions (one, three and seven drafts, output limits reached inside a round, stop tokens as anchors and as drafts, every room from 0 to 8 tokens, capacity growth, a one-token input and split calls); the output, the notifications, the final tokens, the logits and the error equal those of `generate` on another fake, and the output equals the tokens that the history gives without buffers. `fixedScenarioCallsRequestsAndRecord` checks the calls, the drafter requests, the order of the notifications and the record of a scripted run. `stopTokensEndTheLoop`, `drafterFailureLeavesTheRoundStart`, `cancellationInTheDrafterReadsNothing`, `verificationFailureNeedsAReset`, `cancellationAfterAVerificationReadDiscardsIt` and `refusedBeforeTheStart` check the stops, the failures, the cancellations and the refusals. A test in one task cannot reach the cancellation check just before keeping: the provisional read makes the same check after its last call and discards the read, and the loop neither suspends nor calls back between the end of the read and the check, so only a cancellation from another thread in that window reaches it. This unit has no model check.
