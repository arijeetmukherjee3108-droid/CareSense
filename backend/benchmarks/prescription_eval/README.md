# CareSense Prescription Extraction Benchmark

Reproducible end-to-end benchmark evaluating CareSense's OCR (`pytesseract`) and production structured extraction pipeline (`src.services.extraction.extract_medications_from_image`) across 15 deterministic synthetic Indian-style prescriptions.

## Quick Start (from `backend/`)

```powershell
# 1. Generate the 15 synthetic PNGs + ground_truth.json (fixed seed=42)
.\.venv\Scripts\python.exe benchmarks/prescription_eval/generate_dataset.py

# 2. Fast offline smoke test (Tesseract OCR + rule-based parser baseline)
.\.venv\Scripts\python.exe benchmarks/prescription_eval/run_benchmark.py --mode ocr-only --limit 3

# 3. Full offline baseline across all 15 sheets
.\.venv\Scripts\python.exe benchmarks/prescription_eval/run_benchmark.py --mode ocr-only --tier all

# 4. Full production pipeline (Tesseract CER/WER + Gemini Vision structured extraction)
.\.venv\Scripts\python.exe benchmarks/prescription_eval/run_benchmark.py --mode full --tier all --delay 1.0
```

Outputs are saved to:
- `results/latest_results.json` — per-sample predictions, ground truth, latencies, and error details.
- `results/BENCHMARK_REPORT.md` — overall and per-tier summary tables + top failure modes.

## Evaluating Real Anonymized Prescriptions (`custom_real/`)

Place anonymized images in `benchmarks/prescription_eval/custom_real/` alongside a `ground_truth.json` matching:

```json
{
  "samples": [
    {
      "id": "real_01",
      "tier": "custom_real",
      "image": "real_01.jpg",
      "raw_text": "1. Tab. Paracetamol 500 mg 1-0-1 after food for 5 days",
      "medications": [
        {
          "name": "Paracetamol",
          "dosage": "500 mg",
          "frequency_raw": "1-0-1",
          "schedule_type": "daily",
          "slot_doses": {"morning": "1", "night": "1"},
          "meal_timing": "after_meal",
          "duration_days": 5
        }
      ]
    }
  ]
}
```

Then pass `--include-custom` to `run_benchmark.py`.
