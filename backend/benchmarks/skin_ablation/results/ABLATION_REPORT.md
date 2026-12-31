# CareSense Phase 3 Skin Screening — DullRazor Ablation Report

- **Generated (UTC):** `2026-12-29T07:36:46.283723+00:00`
- **Mode:** `stress-test`
- **Model:** `D:\CareSense\backend\outputs\model_best.keras`
- **Conditional hair threshold:** `0.0150`

## Occlusion Stress-Test Comparison (vs Hairless `raw` Reference)

| Occlusion | Condition | Samples | Top-1 Consistency | Prob L1 Drift | Grad-CAM Cosine Sim | Mean Hair Ratio | Applied % | DullRazor mean / p95 ms |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `none` | `raw` | 12 | 100.0% | 0.0000 | 1.0000 | 0.0000 | 0.0% | 0.0 / 0.0 |
| `none` | `dullrazor_always` | 12 | 100.0% | 0.0000 | 1.0000 | 0.0000 | 100.0% | 0.8 / 3.0 |
| `none` | `dullrazor_conditional` | 12 | 100.0% | 0.0000 | 1.0000 | 0.0000 | 0.0% | 0.2 / 0.4 |
| `none` | `dullrazor_bandpass` | 12 | 100.0% | 0.0000 | 1.0000 | 0.0000 | 0.0% | 0.2 / 0.4 |
| `moderate` | `raw` | 12 | 50.0% | 0.7894 | 0.3011 | 0.0890 | 0.0% | 0.0 / 0.0 |
| `moderate` | `dullrazor_always` | 12 | 66.7% | 0.3004 | 0.9074 | 0.0890 | 100.0% | 13.2 / 17.9 |
| `moderate` | `dullrazor_conditional` | 12 | 66.7% | 0.3004 | 0.9074 | 0.0890 | 100.0% | 13.3 / 20.9 |
| `moderate` | `dullrazor_bandpass` | 12 | 66.7% | 0.3004 | 0.9074 | 0.0890 | 100.0% | 11.2 / 20.4 |
| `heavy` | `raw` | 12 | 58.3% | 0.6176 | 0.3549 | 0.2321 | 0.0% | 0.0 / 0.0 |
| `heavy` | `dullrazor_always` | 12 | 50.0% | 0.7717 | 0.3985 | 0.2321 | 100.0% | 28.8 / 38.4 |
| `heavy` | `dullrazor_conditional` | 12 | 50.0% | 0.7717 | 0.3985 | 0.2321 | 100.0% | 28.3 / 42.6 |
| `heavy` | `dullrazor_bandpass` | 12 | 58.3% | 0.6176 | 0.3549 | 0.2321 | 0.0% | 0.4 / 0.6 |

## Sample Prediction Shifts vs Hairless `raw`

| Image | Occlusion | Hairless Ref | `raw` | `dullrazor_always` | `dullrazor_conditional` | `dullrazor_bandpass` |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `synth_lesion_01` | `heavy` | `bkl` | `nv` (0.91) | `bkl` (0.74) | `bkl` (0.74) | `nv` (0.91) |
| `synth_lesion_02` | `heavy` | `bkl` | `bkl` (0.42) | `nv` (0.59) | `nv` (0.59) | `bkl` (0.42) |
| `synth_lesion_03` | `moderate` | `nv` | `bkl` (0.62) | `bkl` (0.47) | `bkl` (0.47) | `bkl` (0.47) |
| `synth_lesion_03` | `heavy` | `nv` | `bkl` (0.51) | `bkl` (0.95) | `bkl` (0.95) | `bkl` (0.51) |
| `synth_lesion_04` | `moderate` | `bkl` | `nv` (0.57) | `nv` (0.48) | `nv` (0.48) | `nv` (0.48) |
| `synth_lesion_04` | `heavy` | `bkl` | `nv` (0.84) | `nv` (0.58) | `nv` (0.58) | `nv` (0.84) |
| `synth_lesion_05` | `moderate` | `bkl` | `df` (0.88) | `nv` (0.76) | `nv` (0.76) | `nv` (0.76) |
| `synth_lesion_05` | `heavy` | `bkl` | `bkl` (0.68) | `nv` (0.77) | `nv` (0.77) | `bkl` (0.68) |
| `synth_lesion_09` | `moderate` | `bkl` | `nv` (0.82) | `bkl` (0.90) | `bkl` (0.90) | `bkl` (0.90) |
| `synth_lesion_09` | `heavy` | `bkl` | `bkl` (0.93) | `mel` (0.61) | `mel` (0.61) | `bkl` (0.93) |
| `synth_lesion_11` | `moderate` | `bkl` | `nv` (0.66) | `nv` (0.78) | `nv` (0.78) | `nv` (0.78) |
| `synth_lesion_11` | `heavy` | `bkl` | `mel` (0.52) | `bkl` (0.62) | `bkl` (0.62) | `mel` (0.52) |
| `synth_lesion_12` | `moderate` | `bkl` | `nv` (0.69) | `bkl` (0.54) | `bkl` (0.54) | `bkl` (0.54) |
| `synth_lesion_12` | `heavy` | `bkl` | `nv` (0.54) | `nv` (0.90) | `nv` (0.90) | `nv` (0.54) |
