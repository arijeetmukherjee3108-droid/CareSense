# CareSense Skin Screening — DullRazor Hair-Removal Ablation Harness

Reproducible Phase 3 evaluation comparing three conditions against CareSense's real EfficientNetB0 (`model_best.keras`) and pre-softmax Grad-CAM pipeline without modifying production `/screening` behavior:

- `raw` — baseline untouched image
- `dullrazor_always` — morphological Black-Hat mask + Telea inpainting on every image
- `dullrazor_conditional` — skips inpainting when `hair_ratio < --hair-threshold` (default `0.015`)

## Commands

### 1. Offline Synthetic Hair Occlusion Stress-Test
Runs immediately using deterministic synthetic lesions (or pass `--image-dir` with clean sample photos):

```powershell
Set-Location d:\CareSense\backend
.\.venv\Scripts\python.exe benchmarks/skin_ablation/run_ablation.py --mode stress-test --limit 6 --save-visuals
```

### 2. Labeled HAM10000 Dataset Ablation
Evaluates stratified samples and splits results into **Low-Hair** vs **High-Hair** buckets:

```powershell
Set-Location d:\CareSense\backend
.\.venv\Scripts\python.exe benchmarks/skin_ablation/run_ablation.py `
  --mode dataset `
  --data-dir <path-to-HAM10000-images> `
  --metadata-csv <path-to-HAM10000_metadata.csv> `
  --limit 200 `
  --hair-threshold 0.015 `
  --save-visuals
```

Outputs are written to:
- `results/latest_ablation.json`
- `results/ABLATION_REPORT.md`
- `results/visuals/` (when `--save-visuals` is passed)
