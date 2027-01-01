# Model conversion framework

Start with the [workflow catalog](generated/README.md). It lists the defaults, exact
variant IDs, source contracts, test suites and links to each recipe. The CLI is a
maintenance tool. The sample app has no Python dependency.

## Find a workflow

Run from the repository root with Python 3.11 or newer. These commands need no
model weights, network access or converter packages. The catalog validation
used by `check.sh` also works with Apple's Python 3.9.

~~~sh
python3 -m Tools.Conversion list
python3 -m Tools.Conversion search --architecture qwen --task speech
python3 -m Tools.Conversion show --model gemma4_31b
python3 -m Tools.Conversion validate
python3 -m Tools.Conversion test --affected --base origin/main --dry-run
~~~

Use `--json` with list or search. The identifier for a workflow is the pair
`model/variant`. A recipe's internal name can recur across export, numeric
comparison and reviewed variants. The private run report records the actual
definition filename and SHA-256. The [coverage table](generated/compatibility.json)
counts declared stages. It makes no claim about device support or numerical fidelity.
Follow the linked model reports for measured results, failures and untested cases.

## Run a workflow

Read the model's README to prepare its immutable source and any reference inputs.
Managed families provide setup. Manual families require their pinned environment
and a local bindings JSON. `show` lists the required variables, default bindings
file, precision, free-space checks and verification stages for each variant.

~~~sh
python3 -m Tools.Conversion setup --model chronos2 --snapshot /path/to/existing/snapshot
python3 -m Tools.Conversion plan --model chronos2
python3 -m Tools.Conversion run --model chronos2
~~~

Plan checks source paths and executables without running a converter. Run holds the
existing machine lock for heavy stages. Use `--variant` for an exact selection or
`--precision` when a precision maps to exactly one workflow. For example, Gemma
4 31B defaults to reference diagnostics. Its 8-bit export requires extra settings.

~~~sh
python3 -m Tools.Conversion plan --model gemma4_31b --variant 8bit \
  --set layers=6 --set functions=main,prefill --set taps=1,2,3,4,5
~~~

The framework accepts local bindings and explicit parameters such as JEV's
`--set verify=/path/to/coreai-verify`. Preserve the separate last-token bindings
and output directory. The last-token variant requires the manual inputs from
[the JEV recipe](recipes/jev27b/README.md) after the default setup. The Qwen Image mobile workflows deliberately share one
working directory so identical predecessor stages can be reused. The Muse
Glimmer [export](models/muse_glimmer/recipes/README.md) uses its own isolated
Python, a temporary offline cache and no stage reuse. Compare its outputs separately.

## Add a model

~~~sh
python3 -m Tools.Conversion init --from qwen3_tts --model example_speech
~~~

The command prepares the draft under a unique hidden directory inside `models/`.
A single exclusive rename publishes the complete draft. An existing name, even
an empty directory or a dangling link, stops the operation. A normal failure
cleans up only that attempt. A killed process can leave a hidden `.init-*`
directory. The catalog ignores it, and retrying does not delete it. If a previous
version left an incomplete visible directory, confirm its origin and move it
outside `models/` for inspection. Missing or invalid registrations remain errors.

The command copies the selected family's
workflow definitions and environment pins. It leaves an empty source identity and
a disabled `model.draft.json`. Follow the generated instructions. Check the source
identity, fixtures, model-specific code, memory limits and all tolerances before
activating the registration. A new architecture requires a compatible adapter.
To activate, rename the draft to `model.json` and run the checks below.

| Location | Responsibility |
|---|---|
| [models](models) | One registration per model, including defaults, guide keys and variant names |
| [schemas](schemas/model.schema.json) | Closed registration schema with a versioned shape |
| [families](families) | Trusted Python plugins implementing the [Family contract](core/registry.py) |
| [components](components) | Shared environment, monitoring and tokenizer helpers |
| [adapters](adapters) | Model-specific conversion kernels, input checks and comparisons |
| [core](core) | Registration, recipe resolution, dependency discovery, test selection and reports |
| [runner.py](runner.py) | Stage execution, process groups, locks, cancellation and artifact publication |
| [generated](generated) | Derived catalogs, never used as the execution source |

New packs live under `models/<id>/recipes/`. Existing packs stay at their original
paths in [recipes](recipes) to preserve documented invocations, fixtures and pinned
environment checks. Each pack owns its upstream contract in its own `model.json`.
The registration one level under `models/` only selects the pack and its variants.
Keep model tests under `models/<id>/tests/test_*.py` or use the family suites.
Track only reviewed definitions and synthetic data. Keep weights, source checkouts,
environments, raw output and logs outside the registry.

A new family supplies `families/<family>/plugin.py` exporting a typed `FAMILY`.
Specify adapter locations and test patterns. Setup and validation hooks are
optional. Use lazy imports for heavyweight dependencies. A nested setup hook
must opt in with `nested_setup=True` and own the correct model's workspace.
A plugin is reviewed, executable repository code. Never load external plugins or
recipes from a model snapshot. Knowledge references are opaque chapter or issue
keys. Check a local guide with `validate --guide /path/to/guide-root`. Its contents
and local paths stay out of the generated catalog.

## Maintain the registry

~~~sh
python3 -m Tools.Conversion catalog
python3 -m Tools.Conversion validate
python3 -m Tools.Conversion test --model qwen3_tts
python3 -m Tools.Conversion test --affected --base origin/main
~~~

Validation checks registered packs, pinned identities, recipe graph structure,
repository inputs, test discovery and generated files without loading weights.
Test selection includes shared tests, both sizes of a shared adapter and the
families that import a changed helper. Unknown or shared changes select the full
suite. The CLI runs shared tests in its own Python and dispatches numerical tests
to family environments under `--workspace` (default `.local/conversion`). JEV uses
separate reference and converter environments. Gemma 4 runs the layer checks
in both and runs export tests in the converter. The two Qwen3-TTS sizes share
one pinned environment.

For Qwen Image, tests prefer `qwen_image21/.venv/bin/python` in the workspace.
When the selection includes `qwen_image21_mobile` and the shared interpreter
is unavailable, the scheduler checks the mobile recipe, source and dependency
pins against the base pack before using `qwen_image21_mobile/.venv/bin/python`.
Selecting both profiles runs their shared tests once. A base-only selection
still requires the base environment. The conversion setup paths are unchanged.
Use `--dry-run` to see the exact interpreters and modules. Missing interpreters
stop the batch before any tests run. Empty or skipped suites return nonzero.
The lower-level unittest discovery command still reports conditional skips.

For Qwen3-TTS, edit the 0.6B stages and the family generator, then use
`python3 -m Tools.Conversion.families.qwen3_tts.plugin --write` to update 1.7B.
For mobile image variants, use the [mobile generator](recipes/qwen_image21_mobile/README.md).
Refresh the catalog after either change. Existing explicit recipe invocations
are still available.

~~~sh
python3 -m Tools.Conversion plan path/to/recipe.json --bindings .local/conversion/local-paths.json
python3 -m Tools.Conversion run path/to/recipe.json --bindings .local/conversion/local-paths.json \
  --work-dir .local/conversion/work/example \
  --lock-dir "$HOME/Library/Caches/coreai-samples/heavy-job"
python3 -m unittest discover -s Tools/Conversion/tests -p test_pipeline.py -v
~~~

Run from the repository root. The plan command validates local inputs and executables
and prints commands without importing the model environment or writing artifacts.
Run adapter tests in the model environment as described by the recipe. Numerical
adapter tests skipped because NumPy is missing are not a complete validation result.
The run command creates a report under work-dir/runs and immutable completed objects
under work-dir/objects. Each execution has a distinct object path; an atomic index
selects the current reusable object without changing past report links. One run owns
a work directory at a time, so refreshed dependencies cannot move underneath a reader.
Reports contain the source run for reused stages. A reused
measurement is never presented as a fresh measurement.

Cache keys identify declared dependency artifacts by their stage identity and verified
contents. Their per-attempt storage paths are normalized only in the fingerprint;
execution still uses the real paths. Stages that consume dependency artifacts must use
their contents rather than deriving results from temporary directory names.

A pipeline containing a heavy stage holds the shared machine lock from host/input
fingerprinting through execution, output checks and cached reuse. Another owner's
lock is never removed. If a child process or its process group cannot be confirmed
stopped, the report keeps the primary failure and cleanup details separately, and
the work, stage and machine locks remain in place. Confirm that recorded process
group and child have stopped before recovering only that failed run's locks.
Zombie-only groups are treated as stopped after observation; permission errors,
failed observations or remaining live members are not silently accepted.


The [Qwen3-TTS CustomVoice recipe](recipes/qwen3_tts/README.md) uses a separate
Transformers 4.57.3 environment to export FP32 neural components and compare them
with the original Japanese speech path. Use generic plan/run with local bindings.

The [Qwen3-TTS 1.7B CustomVoice recipe](recipes/qwen3_tts_17b/README.md) extends the
shared TTS adapter with a separately pinned source and output directory.

## Local workspace

Run from the sample repository root. Use Python 3.11+, Git, uv 0.9+, Xcode 27 with
Metal Toolchain, and macOS 27 on Apple Silicon. Fetch the input snapshot once:

~~~sh
hf download Qwen/Qwen3-0.6B --revision c1899de289a04d12100db370d81485cdf75e47ca
python3 -m Tools.Conversion.local setup
python3 -m Tools.Conversion.local plan
python3 -m Tools.Conversion.local run
~~~

Setup clones Apple's public converter at the recipe's fixed revision, installs its
frozen Python dependencies, and builds its pinned Swift llm-runner. It refuses an
existing checkout at a different revision or with tracked edits. It does not overwrite
or clean such a checkout. Python/build directories and their ancestors must remain in
the chosen workspace. Setup filters inherited environment overrides and pins uv to its
dedicated .venv, and takes the same machine lock as model jobs. An interrupted initial setup can require inspecting that
checkout before retrying. Models are never downloaded by setup. Use --snapshot for
an existing HF snapshots/<revision> directory, and --workspace to select another local
workspace. The default is .local/conversion; keep any alternative outside Git as well.

The local paths JSON is recipe-specific. Repeat run to resume/reuse; --refresh forces
new stages. --recipe selects another maintained directory under recipes. New architectures
need their own adapter and criteria. The Qwen recipe is only an FP16 smoke check.

Model jobs share ~/Library/Caches/coreai-samples/heavy-job across worktrees. If migrating
from a previous lock location, wait for its owners to finish and coordinate all processes
on the new location. Never delete an active lock. COREAI_HEAVY_JOB_LOCK or --lock-dir can
select an agreed alternative; all model processes must use the same location.

Local paths, cloned tools, virtual environments, complete reports and cache generations
stay under the ignored .local directory. Cache generations are retained until deliberately
retired. They are not a public dataset. Reports and logs can contain environment values,
commands, paths and fixture text. For a shareable numeric projection:

~~~sh
python3 -m Tools.Conversion.summary .local/conversion/work/qwen3_06b/runs/<run>/report.json
~~~

Optionally pass --comparison with that run's comparison.json to include aggregate token
metrics. Review the result before sharing. The projection omits arbitrary text, paths,
commands, environment variables and prompts. It preserves failed/incomplete/reused states.
Keep model identity, precision, revisions, criteria and limitations alongside any published
numbers. It does not convert a smoke result into a production qualification.

The tools are this repository's MIT-licensed code. Apple's converter is installed separately
under BSD-3-Clause. Qwen3-0.6B has Apache-2.0 terms. Any redistributed upstream code or model
assets keep their own required notices; inspect each new model's terms independently.

## Recipe version 1

Recipes are trusted local executable configuration, not an untrusted data format.
Commands run without a shell, using an argument array. This is an orchestration tool,
not a sandbox for arbitrary commands.
Executables use absolute paths or names resolved through PATH. A relative path such
as ./convert is rejected; execution uses the same absolute executable that was hashed.

~~~json
{
  "version": 1,
  "name": "example",
  "variables": {
    "python": "/path/to/environment/bin/python",
    "snapshot": "/path/to/pinned/snapshot"
  },
  "python": "$python",
  "environment": {
    "HF_HUB_OFFLINE": "1"
  },
  "steps": [
    {
      "id": "reference",
      "role": "reference",
      "command": ["$python", "$repo/reference.py", "$snapshot", "$out"],
      "inputs": ["$repo/reference.py", "$snapshot"],
      "outputs": ["reference.json"],
      "heavy": true,
      "timeout_s": 3600,
      "min_free_bytes": 10000000000
    },
    {
      "id": "verify",
      "role": "verify",
      "depends": ["reference"],
      "command": ["$python", "$repo/compare.py", "$reference", "$out"],
      "inputs": ["$repo/compare.py"],
      "outputs": ["comparison.json"],
      "checks": [
        {"file": "comparison.json", "key": ["passed"], "equals": true}
      ]
    }
  ]
}
~~~

This is a schema example; reference.py and compare.py represent a model-specific
implementation and are not supplied by the orchestrator.

- Variables use Python string.Template syntax. Literal dollar signs use $$.
  Local JSON bindings or --set NAME=VALUE override defaults. Variables can reference
  earlier-resolvable variables; unresolved references and cycles fail.
- Built-ins: repo, recipe_dir, out (new artifact directory), scratch (temporary
  workspace). A declared dependency's ID resolves to its completed artifact directory.
- Stages are ordered; dependencies must name earlier stages. Independent reference
  and export stages should not depend on each other. A fixture change can then
  invalidate reference/verification while leaving export reusable.
- inputs lists exact source paths or glob patterns. Every pattern must match.
  Include the complete source dependency closure: imported helpers, fixtures,
  tokenizer/config/weights, compression configuration and editable upstream code.
  Directory inputs include all files except Git internals and Python bytecode.
  Regular file symlinks such as HF snapshot entries are hashed by content.
  Directory symlinks are rejected to avoid silently incomplete inventories.
- outputs declares required relative files/directories. The complete artifact directory
  is hashed as well, so files consumed by downstream commands cannot bypass integrity
  checks merely because they were omitted from the required-output list. Empty, missing or escaping
  outputs are rejected. Output symlinks are rejected. A successful exit code by itself
  is insufficient to complete a stage.
- verify stages require explicit checks. A check traverses a JSON key/index array and
  compares exact JSON type/value with equals, or finite numbers with min/max.
  Criteria are part of the stage fingerprint. Missing fields and non-finite values fail.
- benchmark stages always execute. Other stages cache by default; cache:false disables
  reuse. --refresh executes all stages again without deleting their previous versions.
- heavy:true uses the shared machine mkdir lock. A busy lock fails clearly; it is never
  stolen or automatically treated as stale. Inspect the owner and retry after its job
  finishes. This also applies to CPU reference jobs that load model weights.
- timeout_s bounds each process. The runner owns its process group and terminates
  descendants on failure, timeout or cancellation. Logs and incomplete outputs remain
  under that run for diagnosis, without a completed cache manifest.
  Stage commands must stay in that process group: daemonization, setsid,
  start_new_session in descendants, and existing scripts' --detach modes are not
  supported. Invoke the foreground forms. This contract is necessary for portable
  process-group cleanup; the tool is not a machine-wide process supervisor.
- min_free_bytes is a per-stage admission check. A model-specific memory/disk monitor
  can remain inside the stage command; this option is not continuous resource monitoring.

## Reuse contract

An object is reusable only when its completed manifest matches the current fingerprint,
every required output still hashes identically, and the declared checks still pass.
Fingerprints include the stage configuration, source bytes, dependency output
inventories, executable, pipeline code and host environment. A configured Python
environment is probed for its version and installed distributions; installed library
contents are also hashed, including same-version local patches. Editable upstream
source outside site-packages must be declared as an input.

The child environment only inherits PATH, HOME, TMPDIR, LANG, LC_ALL and DEVELOPER_DIR;
PYTHONNOUSERSITE and PYTHONDONTWRITEBYTECODE are set. Other required variables belong
in the recipe's environment mapping. Do not put secrets into a recipe: the environment
is recorded for provenance. This workflow is intended to use already-downloaded inputs.

Input and toolchain identities are checked again after execution. Each new attempt has
its own output directory. The runner writes a completed manifest only after the process,
outputs, checks and identity checks succeed, then moves the object into the cache.
Previous objects are retained at their original paths. A corrupt object gets a
quarantine record pointing to it; refresh and benchmark runs create new generations.
Successful scratch directories are removed before publication.
No source model, previous experiment, global HF reference or published bundle is
intentionally rewritten by the runner.

For Python steps in Tools/Conversion, the runner follows local static imports,
including relative and transitive references. When a recipe runs
`$python $recipe_dir/worker.py`, ordinary imports such as `from helper import VALUE`
are resolved from the script's directory. The same directory remains the search
root inside helpers. Package initializers and referenced submodules are inputs.
A new or changed local module can shadow a library module. Check `resolved_inputs`
and `cache` in the plan to see the files and reuse decision for each stage.

Preflight inspects source syntax and required module paths without executing the
worker, importing its helpers or running Python startup files. It follows static
imports through small, tracked Python libraries back to the script directory.
When an installed dependency is too large, native or dynamic, preflight includes
other Python files and regular packages beside the script as possible inputs.
In that case, editing a nearby file can cause an extra run.
Use the exact interpreter from the pinned environment. The Qwen3 exporter uses
the environment's editable installation and checks its source location. Direct
scripts use a fresh bytecode cache prefix in their stage scratch directory so a
same-size edit with the previous timestamp cannot reuse old Python bytecode.
With Python's `-E` flag, the runner supplies the prefix on the command line.

Keep explicit inputs for data files, external commands, editable checkouts and
sources discovered at runtime. An installed library outside the fingerprinted
environment or declared inputs, detected dynamic imports and changes to the
Python search path can disable reuse. Static inspection does not emulate custom
import hooks or arbitrary launchers. Set `cache` to false for any other step whose
dependencies are not fully known. The first run after an engine change computes fresh keys.
Previously published objects remain in place. External commands
must not read undeclared changing files, clock/random state without fixed seeds,
unrecorded services or hidden working-directory configuration. Declare those inputs
or disable caching for that stage. A recipe's successful checks describe their stated
scope; they do not certify the model against a model's full production checks.

## Failure and maintenance

On failure, inspect the run's report.json, report.md and stage/process.log. Fix the
cause and run the same command; completed predecessors remain eligible for reuse.
Do not create manifests manually or import old experiments as successful cache entries.
Each recipe change is version-controlled and should be reviewed with its checks.

Cache, diagnostic attempts and quarantine have no automatic eviction. Inspect disk
usage and remove only run/cache directories that you deliberately retire. Never use
this cache folder as an input directory: overlapping inputs and work directories fail.

The maintenance contract and relocation checks are tracked in issue #118.

The [Image Research 512 recipe](recipes/qwen_image21/README.md) converts
Qwen-Image-2.1-Turbo into a fixed FP32 macOS image generation and editing profile.
Select `--recipe qwen_image21` for its separate frozen environment and source checks.
Its model assets retain the Qwen Research License's non-commercial research and
evaluation restrictions. Mobile rewriting is investigated separately from Mac validation.

The [pinned Qwen3-0.6B recipe](recipes/qwen3_06b/README.md) connects source-revision
checks, the FP32 reference, an official FP16 export and Swift numerical checks.
Its [relocation record](../../docs/conversion-maintenance.md) records the checks and their limits. It is a bounded
integration example and does not replace a model's production qualification.

The [EmbeddingGemma 2 recipe](recipes/embeddinggemma2/README.md) uses a separate frozen environment for text/vision conversion, source and native-build stamps, and twenty raw-input fidelity checks. Select it with `--recipe embeddinggemma2` on setup/plan/run. Its export stages deliberately depend on the FP32 reference used for wrapper verification.

The [Magpie TTS v2607 recipe](recipes/magpie/README.md) defines an FP32 macOS research
profile with four Core AI components, pinned NeMo references and Japanese audio
checks. It uses the generic plan/run commands with explicit local bindings.

The [VoxCPM2 recipe](recipes/voxcpm2/README.md) checks the pinned model snapshot and
official source checkout before every model stage. It exports six Core AI assets in
FP32 and FP16 and compares each function with the original PyTorch implementation.
It uses a separate frozen environment under `.local/conversion/voxcpm2/.venv` and the
generic plan/run commands with explicit local bindings. A Python host also
generates speech from text with the assets: it compares the FP32 generation with
the original and records FP32 and FP16 configurations with audio for listening. The
last stages remove debug information from the assets, assemble three app bundles
(`fp32`, `fp16` and `fp16_proj32`) with a manifest and fixed inventories, scan them
for absolute paths and compare the FP32 bundle with the original again. See the Mac app's model guide for runtime coverage.

The [TeleOCR recipe](recipes/teleocr/README.md) exports the pinned TeleOCR vision encoder, token
embedding and decoder as macOS Core AI assets with a separate Transformers 4.57.3 environment. Select it
with `--recipe teleocr`. Its Python checks cover the stateless parts; the Swift runtime runs the stateful decoder through `coreai-verify ocr-block` and `coreai-verify ocr`.

The [JEV-27B recipe](recipes/jev27b/README.md) pins the JEV-27B System 1 inputs, a reference
environment with Transformers 5.16.1 and PEFT 0.21, a separate converter checkout, the typed
decision computation and the fixed evaluation sets. It merges the LoRA, converts the backbone,
assembles the bundle and compares the Core AI output with the quantized reference; it does not
evaluate the quality of the model. Set it up with `--recipe jev27b`. Its plan and run pass the
`coreai-verify` executable with `--set verify=...`, which `local plan|run` does not do; use the
commands in its README.

The [Gemma 4 31B recipe](recipes/gemma4_31b/README.md) pins `google/gemma-4-31B-it` and records the
outputs of the original Transformers implementation with BF16 weights, BF16 compute and MPS for twelve
diagnostic inputs: the greedy tokens and the logits of every position of the forced input (the input followed
by the greedy output; the scored positions are part of them). Further steps compute the same forced inputs in
FP32 from the BF16 weights and from float16-cast weights, and in float16, for the Core AI comparison that follows. Its `prepare` step hashes every pinned file again, and its heavy steps stop when swap grows by more than
2,000,000,000 B. Set it up with `--recipe gemma4_31b`; `local plan|run`
use its bindings. Select the separate FP16 or 8-bit export variants for conversion.
