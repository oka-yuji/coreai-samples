# Conversion catalog

Generated from model registrations. Run `python3 -m Tools.Conversion catalog` to refresh.
Each link opens the environment and verification instructions. A listed workflow is not a validation result.
See [machine-readable commands](catalog.json) and [workflow coverage](compatibility.json).

| Model | Family | Task | Default | Variants | Setup | Guide keys |
|---|---|---|---|---:|---|---|
| [chronos2](../../../Tools/Conversion/recipes/chronos2/README.md) | chronos2 | forecast | `fp32` | 1 | managed | 17, 11 |
| [embeddinggemma2](../../../Tools/Conversion/recipes/embeddinggemma2/README.md) | embeddinggemma2 | retrieval | `fp16` | 2 | managed | 23, 17, 22 |
| [gemma4_31b](../../../Tools/Conversion/recipes/gemma4_31b/README.md) | gemma4 | language | `reference` | 3 | managed | 02, 03, 11 |
| [jev27b](../../../Tools/Conversion/recipes/jev27b/README.md) | jev27b | decision | `int4` | 2 | managed | 12, 17, 22 |
| [magpie](../../../Tools/Conversion/recipes/magpie/README.md) | magpie | speech | `fp32` | 1 | manual | 28, 17 |
| [muse_glimmer](../../../Tools/Conversion/models/muse_glimmer/recipes/README.md) | muse_glimmer | language | `mixed` | 3 | manual | 02, 03, 22 |
| [qwen3_06b](../../../Tools/Conversion/recipes/qwen3_06b/README.md) | qwen3 | language | `fp16` | 1 | managed | 02, 03, 11 |
| [qwen3_tts](../../../Tools/Conversion/recipes/qwen3_tts/README.md) | qwen3_tts | speech | `fp32` | 1 | manual | 28, 17 |
| [qwen3_tts_17b](../../../Tools/Conversion/recipes/qwen3_tts_17b/README.md) | qwen3_tts | speech | `fp32` | 1 | manual | 28, 17 |
| [qwen_image21](../../../Tools/Conversion/recipes/qwen_image21/README.md) | qwen_image21 | image | `fp32` | 1 | managed | 29, 17 |
| [qwen_image21_mobile](../../../Tools/Conversion/recipes/qwen_image21_mobile/README.md) | qwen_image21 | image | `w4` | 35 | managed | 29, 22, P11-29 |
| [teleocr](../../../Tools/Conversion/recipes/teleocr/README.md) | teleocr | ocr | `fp16` | 3 | managed | 29, 19, P11-14 |
| [voxcpm2](../../../Tools/Conversion/recipes/voxcpm2/README.md) | voxcpm2 | speech | `components` | 1 | manual | 28, 17 |

## Workflows

Use the exact variant ID. Counts describe declared stages. A reference check can run without an export.

| Model | Variant | Precision | Exports | Verification stages |
|---|---|---|---:|---:|
| chronos2 | [fp32](../../../Tools/Conversion/recipes/chronos2/recipe.json) | fp32 | 2 | 1 |
| embeddinggemma2 | [fp16](../../../Tools/Conversion/recipes/embeddinggemma2/recipe.json) | fp16_safe | 2 | 1 |
| embeddinggemma2 | [int4_int8](../../../Tools/Conversion/recipes/embeddinggemma2/recipe-int4-int8.json) | int4_int8 | 2 | 1 |
| gemma4_31b | [reference](../../../Tools/Conversion/recipes/gemma4_31b/recipe.json) | bf16+fp32+fp16 | 0 | 1 |
| gemma4_31b | [fp16](../../../Tools/Conversion/recipes/gemma4_31b/recipe-fp16.json) | fp16 | 1 | 0 |
| gemma4_31b | [8bit](../../../Tools/Conversion/recipes/gemma4_31b/recipe-8bit.json) | 8bit | 1 | 0 |
| jev27b | [int4](../../../Tools/Conversion/recipes/jev27b/recipe.json) | int4 | 3 | 9 |
| jev27b | [last-token](../../../Tools/Conversion/recipes/jev27b/last-token.json) | int4 | 1 | 0 |
| magpie | [fp32](../../../Tools/Conversion/recipes/magpie/recipe.json) | fp32 | 4 | 2 |
| muse_glimmer | [mixed](../../../Tools/Conversion/models/muse_glimmer/recipes/recipe.json) | mixed | 1 | 0 |
| muse_glimmer | [int8](../../../Tools/Conversion/models/muse_glimmer/recipes/recipe-int8.json) | int8 | 1 | 0 |
| muse_glimmer | [fp16](../../../Tools/Conversion/models/muse_glimmer/recipes/recipe-fp16.json) | fp16 | 1 | 0 |
| qwen3_06b | [fp16](../../../Tools/Conversion/recipes/qwen3_06b/recipe.json) | fp16 | 1 | 1 |
| qwen3_tts | [fp32](../../../Tools/Conversion/recipes/qwen3_tts/recipe.json) | fp32 | 4 | 2 |
| qwen3_tts_17b | [fp32](../../../Tools/Conversion/recipes/qwen3_tts_17b/recipe.json) | fp32 | 4 | 2 |
| qwen_image21 | [fp32](../../../Tools/Conversion/recipes/qwen_image21/recipe.json) | fp32 | 6 | 1 |
| qwen_image21_mobile | [w4](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe.json) | w4 | 6 | 1 |
| qwen_image21_mobile | [export-w4](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export.json) | w4 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w4](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed.json) | w4 | 6 | 1 |
| qwen_image21_mobile | [fp16](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-fp16.json) | fp16 | 6 | 1 |
| qwen_image21_mobile | [export-fp16](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-fp16.json) | fp16 | 5 | 0 |
| qwen_image21_mobile | [reviewed-fp16](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-fp16.json) | fp16 | 6 | 1 |
| qwen_image21_mobile | [bf16](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-bf16.json) | bf16 | 6 | 1 |
| qwen_image21_mobile | [export-bf16](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-bf16.json) | bf16 | 5 | 0 |
| qwen_image21_mobile | [reviewed-bf16](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-bf16.json) | bf16 | 6 | 1 |
| qwen_image21_mobile | [mixed](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-mixed.json) | mixed | 6 | 1 |
| qwen_image21_mobile | [export-mixed](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-mixed.json) | mixed | 5 | 0 |
| qwen_image21_mobile | [reviewed-mixed](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-mixed.json) | mixed | 6 | 1 |
| qwen_image21_mobile | [w8](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-w8.json) | w8 | 6 | 1 |
| qwen_image21_mobile | [export-w8](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-w8.json) | w8 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w8](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-w8.json) | w8 | 6 | 1 |
| qwen_image21_mobile | [mixed-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-mixed-f32.json) | mixed-f32 | 6 | 1 |
| qwen_image21_mobile | [export-mixed-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-mixed-f32.json) | mixed-f32 | 5 | 0 |
| qwen_image21_mobile | [reviewed-mixed-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-mixed-f32.json) | mixed-f32 | 6 | 1 |
| qwen_image21_mobile | [w4-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-w4-f32.json) | w4-f32 | 6 | 1 |
| qwen_image21_mobile | [export-w4-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-w4-f32.json) | w4-f32 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w4-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-w4-f32.json) | w4-f32 | 6 | 1 |
| qwen_image21_mobile | [w4-blocks20-21-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-w4-blocks20-21-f32.json) | w4-blocks20-21-f32 | 6 | 1 |
| qwen_image21_mobile | [export-w4-blocks20-21-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-w4-blocks20-21-f32.json) | w4-blocks20-21-f32 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w4-blocks20-21-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-w4-blocks20-21-f32.json) | w4-blocks20-21-f32 | 6 | 1 |
| qwen_image21_mobile | [w4-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-w4-blocks16-23-f32.json) | w4-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [export-w4-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-w4-blocks16-23-f32.json) | w4-blocks16-23-f32 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w4-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-w4-blocks16-23-f32.json) | w4-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [w4-dit-g16-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-w4-dit-g16-blocks16-23-f32.json) | w4-dit-g16-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [export-w4-dit-g16-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-w4-dit-g16-blocks16-23-f32.json) | w4-dit-g16-blocks16-23-f32 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w4-dit-g16-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-w4-dit-g16-blocks16-23-f32.json) | w4-dit-g16-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [owner-reviewed-w4-dit-g16-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-owner-reviewed-w4-dit-g16-blocks16-23-f32.json) | w4-dit-g16-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [w4-dit-g16-native-complex-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-w4-dit-g16-native-complex-blocks16-23-f32.json) | w4-dit-g16-native-complex-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [export-w4-dit-g16-native-complex-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-export-w4-dit-g16-native-complex-blocks16-23-f32.json) | w4-dit-g16-native-complex-blocks16-23-f32 | 5 | 0 |
| qwen_image21_mobile | [reviewed-w4-dit-g16-native-complex-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-reviewed-w4-dit-g16-native-complex-blocks16-23-f32.json) | w4-dit-g16-native-complex-blocks16-23-f32 | 6 | 1 |
| qwen_image21_mobile | [owner-reviewed-w4-dit-g16-native-complex-blocks16-23-f32](../../../Tools/Conversion/recipes/qwen_image21_mobile/recipe-owner-reviewed-w4-dit-g16-native-complex-blocks16-23-f32.json) | w4-dit-g16-native-complex-blocks16-23-f32 | 6 | 1 |
| teleocr | [fp16](../../../Tools/Conversion/recipes/teleocr/recipe.json) | fp16 | 4 | 1 |
| teleocr | [int4_int8](../../../Tools/Conversion/recipes/teleocr/recipe-quantized.json) | int4_int8 | 9 | 3 |
| teleocr | [ios](../../../Tools/Conversion/recipes/teleocr/recipe-ios.json) | fp16+pal4 | 10 | 3 |
| voxcpm2 | [components](../../../Tools/Conversion/recipes/voxcpm2/recipe.json) | fp32+fp16 | 10 | 7 |
