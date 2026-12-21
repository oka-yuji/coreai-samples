# Muse Glimmer 1.5 text reference

This diagnostic reads the [Meta BF16 checkpoint](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B/tree/4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa).
Use a private, immutable source directory outside version control. Only the files used by the selected depth are checked and opened. The program checks the configuration, index and shard digests before using them. It skips vision weights. Keep inputs, outputs and intermediate data private.

From this directory use Python 3.11 with torch 2.9.0, NumPy and safetensors in a dedicated environment. Smoke tests use synthetic tensors.

```sh
python -B -m unittest -v test_reference
```

Acquire the shared heavy-job lock described in the repository instructions before reading any model. Keep the lock for both runs and monitor resource pressure. Use two fresh output paths. Set SOURCE to the local snapshot, INPUT to a JSON file and OUT to a private parent directory.

```sh
python -B reference.py "$SOURCE" "$INPUT" "$OUT/first" --depth 4
python -B reference.py "$SOURCE" "$INPUT" "$OUT/second" --depth 4
python -B repeat.py "$OUT/first" "$OUT/second"
```

The input contains a single sequence of raw token IDs and strictly increasing prefix lengths. For example, `{"ids":[1,2,3,4],"lengths":[1,3,4]}` selects rows 0, 2 and 3. Supply the original template and tokenization externally. Reject image and video placeholders (200092, 200091) on this text-only path. Use at most 8192 tokens and a small number of probe positions. Run four layers first. Reserve depth 52 for the full comparison after the four-layer gate.

The CPU reference computes each layer in FP32 from the uncompressed BF16 tensors. It follows the [Transformers equations](https://github.com/huggingface/transformers/blob/0012fdd57534259b2415c32ae0b7430bdf6bc4ea/src/transformers/models/muse_glimmer/modeling_muse_glimmer.py). Each position sees at most the current token and 2047 predecessors in the local layers. Global layers include the entire causal prefix without rotation. Each attention block reads the original sequence in chronological order. There is no ring or mutable decoder cache in this calculation.

The last step applies the final norm, the vocabulary projection, the multiplier and the soft cap, including for the truncated model. The resulting four-layer predictions are numerical probes only. Each successful run ends with a report containing hashes, the input, version, selected positions and leading predictions. Each NPY file is a contiguous float32 array.

| File | Axes |
| --- | --- |
| logits | selected position, vocabulary |
| h followed by layer number | selected position, hidden channel after the block |
| k or v followed by layer number | KV head, absolute position, channel |

For a prefix of length n, compare local state at logical positions max(0, n − 2048) through n − 1 with the corresponding physical slots modulo 2048. Compare global state at positions 0 through n − 1. Ignore unwritten slots. The comparison command validates both reports and prints maximum absolute differences. Freeze tolerances separately before inspecting any candidate.
