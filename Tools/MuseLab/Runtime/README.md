# MuseRun

Standalone macOS 27 diagnostic for local Muse Glimmer text assets. Use Xcode 27 and a private copy of the Apple FP16 export with a context of 8192. The supported layout has four layers for diagnosis or 52 for generation. The input is trusted, pre-tokenized JSON. The process has no tool executor, network client or app integration.

```sh
swift test
swift build -c release
```

For inference, reserve the repository's shared heavy-job lock and monitor disk, memory pressure and swap. Use only trusted assets, with matching descriptors and the exact checkpoint and tokenizer you validated. Set ASSET to the directory with the .aimodel extension, not its parent.

```sh
.build/release/MuseRun "$ASSET" < requests.jsonl > events.jsonl
.build/release/MuseRun "$ASSET" probes.json new-directory 128 split
```

Each input line is a request such as `{"ids":[1,2,3],"limit":10,"stream":true,"chunk":128}`. This example uses raw IDs for a smoke test. For conversation use the Meta 1.5 template at revision 4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa with the matching tokenizer, beginning with ID 200000, and explicitly choose reasoning effort (low, medium, high or xhigh). Never concatenate untrusted strings into the template. The CLI does not add special tokens. Image and video placeholders (200092 and 200091) are rejected. Use input length plus limit at most 8192. This is an allocation bound. Validate the lengths required by your application.

The process emits one ready event. Each request runs with fresh state. Generation is greedy and feeds back each selected ID until 200001 or 200008 or the output limit. Token events are optional. The done event contains the complete body IDs, the separate terminator if present, and elapsed milliseconds through each prediction including the stop. Timing begins after request validation. The prefill value includes state preparation. The terminal record omits its own serialization. Treat raw events as private diagnostics. Use the tokenizer's response template to separate private reasoning, messages, and tool calls. Only a complete user message should be displayed as a final answer.

For fault injection set either cancelAfter or failAfter to a prediction number. This cancels the request task or throws after that step and before its token event. A cancelled or error event invalidates any previous fragments of that request. No request is executed in parallel. These tests do not simulate driver failure. After a process failure start a new instance and supply the complete history again.

The second command accepts a probes file such as `{"ids":[1,2,3],"lengths":[1,2,3]}`. The output directory must be new. Each selected length produces five private headerless little-endian FP16 files. The logits file stores the final row of 202048 values. The k and v files hold the full cache at capacity 8192. The rk and rv files hold the ring at capacity 2048. Axes are layer within kind, batch 1, heads 2, position, head width 128. Compare only valid positions. A logical local position p uses physical position p modulo 2048.

For the four-layer probe use split with 128, batch with 2048, step with 1 and restore with 128. Batch starts fresh per length and uses the full main call up to the first window. Longer histories use prefill at ring boundaries and a final main call. Restore takes a deep copy between successive selected lengths, consumes two alternate IDs, checks that the state changed and verifies the restored bytes before further input. Keep these diagnostics separate from autoregressive throughput.
