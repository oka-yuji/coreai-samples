# Reproduce a Muse Glimmer 1.5 text export

Use the [original Meta BF16 snapshot](https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B/tree/4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa), including all 24 files in pinned.json. Keep the source immutable. Do not commit the source, derived models, caches, prompts or logs. This is an offline experiment, with no publishing step or change to an app.

Use Python 3.11 on Apple silicon, Xcode 27 and a dedicated clean checkout of [coreai-models](https://github.com/apple/coreai-models/tree/492209850e7031aff65ab5e98b4a5694552a4ea4) at that commit. From the checkout run the following to install the pinned workspace with its default editable package in a fresh virtual environment.

```sh
uv sync --no-dev --frozen --python 3.11
```

The converter runs in isolated Python mode. It checks the loaded source location, checkout revision and installed conversion dependencies. From the recipe directory, set PYTHON to that environment's Python executable, SOURCE to the full local snapshot and OUTPUT to a private directory for new jobs. The tests use synthetic data only.

```sh
"$PYTHON" -B -m unittest -v test_convert
```

Before every command that reads a checkpoint, including a plan, reserve the shared heavy-job lock in the repository instructions. Monitor disk space, memory pressure and swap. Allow for separate temporary copies, saved assets and specialization caches. On the test Mac the uncompressed 52-layer asset alone was about 56 GB, while the first specialization and load reduced available disk by over 300 GB. A successful plan only checks files and resolves the export configuration.

```sh
"$PYTHON" -I -B convert.py "$SOURCE" "$OUTPUT/plan" mixed --plan
"$PYTHON" -I -B convert.py "$SOURCE" "$OUTPUT/small" mixed --depth 4
```

After numerical verification of the four-layer path, including the sliding window boundaries, use a fresh output directory for the full run.

```sh
"$PYTHON" -I -B convert.py "$SOURCE" "$OUTPUT/full" mixed --depth 52
```

The three recipes have the same 8192-position allocation bound and FP16 compute. This bound does not certify all possible context lengths. Replace mixed with fp16 for uncompressed weights or int8 for eight-bit matrices. The int8 and mixed recipes use signed, symmetric, clipped blocks of 32 input channels with activation quantization disabled. The latter uses four bits for the FFN gate projection of layers 1 through 17, 31 and 38 through 44 (zero-based). It keeps all other matrices at eight bits. These choices came from an isolated sensitivity test on a separate calibration prompt. This is post-training compression of the BF16 snapshot.

The job directory is reserved before validation. Partial or failed jobs can leave files. Use a new directory when retrying. The offline directory links to the source files and can contain local paths. Keep it private. Only a successful export and tokenizer check produces files.json. Assets rebuilt with the same settings may have different hashes. Compare numerical outputs against the same input IDs and a high-precision reference. The model requires its original template, explicit reasoning effort and both generation terminators. Check the metadata and license before any separate distribution.
