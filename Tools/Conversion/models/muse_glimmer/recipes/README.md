# Muse Glimmer 1.5 text export

Prepare the exact [converter environment and source](../../../../MuseLab/Recipe/README.md).
Set `python` to its Python executable and `snapshot` to the pinned BF16 directory in
`.local/conversion/muse_glimmer.paths.json`. Run from the repository root.

```sh
python3 -m Tools.Conversion plan --model muse_glimmer --variant mixed
python3 -m Tools.Conversion run --model muse_glimmer --variant mixed
```

The default depth is four layers. Compare numerical outputs with the
[reference](../../../../MuseLab/README.md) before passing `--set depth=52`.
Alternatives are `fp16` and `int8`. The framework plan checks paths only.
The original standalone `convert.py --plan` reads the checkpoint under the
shared lock. The runner reserves that lock for a run, puts offline links
in scratch and preserves the bundle and its inventory in the output. The
editable upstream checkout is checked by the converter on every run.
Cached reuse is disabled. No numerical or quality result is implied.
