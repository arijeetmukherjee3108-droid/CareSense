# CareSense Prescription Extraction Benchmark Report

- **Generated (UTC):** `2026-12-29T05:22:56.782484+00:00`
- **Mode:** `ocr-only`
- **Samples evaluated:** `15`
- **Tier filter:** `all`

## Overall Summary

| Metric | Value |
| :--- | :---: |
| Raw OCR CER (mean) | 25.2% |
| Raw OCR WER (mean) | 26.3% |
| Drug Precision | 96.7% |
| Drug Recall | 78.4% |
| Drug F1 (fuzzy ≥ 0.80) | 86.6% |
| Strict Exact Match Rate | 60.0% |
| **High-Risk Field Error Rate** | **13.8%** |
| **Hallucination Rate (FP/Rx)** | **0.07** |
| Total Latency (mean / p50 / p95) | 355 / 354 / 421 ms |
| OCR Latency (mean / p50 / p95) | 355 / 353 / 420 ms |
| LLM/Parse Latency (mean / p50 / p95) | 0 / 0 / 1 ms |

## Field-Level Accuracy (Matched Drugs)

| Field | Accuracy |
| :--- | :---: |
| `name` | 86.2% |
| `dosage` | 86.2% |
| `frequency` | 93.1% |
| `timing` | 100.0% |
| `duration` | 100.0% |

## Breakdown by Difficulty Tier

| Tier | Samples | CER | WER | Precision | Recall | F1 | Strict Exact | High-Risk Err | Halluc/Rx | p50 ms |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `clean` | 5 | 0.3% | 2.1% | 100.0% | 100.0% | 100.0% | 100.0% | 0.0% | 0.00 | 350 |
| `degraded` | 5 | 65.2% | 66.6% | 100.0% | 41.7% | 58.8% | 40.0% | 0.0% | 0.00 | 299 |
| `edge_cases` | 5 | 10.1% | 10.2% | 90.9% | 90.9% | 90.9% | 40.0% | 40.0% | 0.20 | 356 |

## Top Failure Modes

- **`missed_drug`**: 8
- **`high_risk`**: 4
- **`hallucinated_drug`**: 1

### Sample Error Details

- `degraded_01` (degraded): missed_drug: Metformin
- `degraded_01` (degraded): missed_drug: Glimepiride
- `degraded_02` (degraded): missed_drug: Omeprazole
- `degraded_02` (degraded): missed_drug: Ondansetron
- `degraded_02` (degraded): missed_drug: Paracetamol
- `degraded_03` (degraded): missed_drug: Amlodipine
- `degraded_03` (degraded): missed_drug: Rosuvastatin
- `edge_01` (edge_cases): high_risk(Cholecalciferol): dosage gt='60,000 IU' pred=None
- `edge_02` (edge_cases): high_risk(Dolo-650): dosage gt='650 mg' pred=None; freq gt=('daily', (('morning', '1'), ('night', '1'))) pred=('needs_review', ())
- `edge_02` (edge_cases): high_risk(Augmentin 625 Duo): dosage gt='625 mg' pred=None
