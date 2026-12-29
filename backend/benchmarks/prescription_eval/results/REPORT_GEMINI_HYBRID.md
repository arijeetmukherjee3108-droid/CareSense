# CareSense Prescription Extraction Benchmark Report

- **Generated (UTC):** `2026-12-29T05:38:39.114716+00:00`
- **Mode:** `full`
- **Samples evaluated:** `15`
- **Tier filter:** `all`

## Overall Summary

| Metric | Value |
| :--- | :---: |
| Raw OCR CER (mean) | 25.2% |
| Raw OCR WER (mean) | 26.3% |
| Drug Precision | 100.0% |
| Drug Recall | 100.0% |
| Drug F1 (fuzzy ≥ 0.80) | 100.0% |
| Strict Exact Match Rate | 86.7% |
| **High-Risk Field Error Rate** | **5.4%** |
| **Hallucination Rate (FP/Rx)** | **0.00** |
| Total Latency (mean / p50 / p95) | 4719 / 3952 / 8493 ms |
| OCR Latency (mean / p50 / p95) | 320 / 311 / 402 ms |
| LLM/Parse Latency (mean / p50 / p95) | 4399 / 3669 / 8131 ms |

## Field-Level Accuracy (Matched Drugs)

| Field | Accuracy |
| :--- | :---: |
| `name` | 97.3% |
| `dosage` | 94.6% |
| `frequency` | 100.0% |
| `timing` | 100.0% |
| `duration` | 97.3% |

## Breakdown by Difficulty Tier

| Tier | Samples | CER | WER | Precision | Recall | F1 | Strict Exact | High-Risk Err | Halluc/Rx | p50 ms |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `clean` | 5 | 0.3% | 2.1% | 100.0% | 100.0% | 100.0% | 100.0% | 0.0% | 0.00 | 3952 |
| `degraded` | 5 | 65.2% | 66.6% | 100.0% | 100.0% | 100.0% | 80.0% | 16.7% | 0.00 | 5286 |
| `edge_cases` | 5 | 10.1% | 10.2% | 100.0% | 100.0% | 100.0% | 80.0% | 0.0% | 0.00 | 2754 |

## Top Failure Modes

- **`high_risk`**: 2
- **`field_mismatch`**: 1

### Sample Error Details

- `degraded_05` (degraded): high_risk(Fexofenadine): dosage gt='120 mg' pred=None
- `degraded_05` (degraded): high_risk(Diclofenac): dosage gt='50 mg' pred=None
- `edge_05` (edge_cases): field_mismatch(Ecosprin-75): name gt='Ecosprin-75' pred='Ecosprin' (sim=0.84)
