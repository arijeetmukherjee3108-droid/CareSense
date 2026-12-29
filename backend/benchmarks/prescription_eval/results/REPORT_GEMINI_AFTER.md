# CareSense Prescription Extraction Benchmark Report

- **Generated (UTC):** `2026-12-29T05:31:49.937862+00:00`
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
| Strict Exact Match Rate | 66.7% |
| **High-Risk Field Error Rate** | **13.5%** |
| **Hallucination Rate (FP/Rx)** | **0.00** |
| Total Latency (mean / p50 / p95) | 4117 / 3900 / 6908 ms |
| OCR Latency (mean / p50 / p95) | 310 / 316 / 356 ms |
| LLM/Parse Latency (mean / p50 / p95) | 3807 / 3590 / 6600 ms |

## Field-Level Accuracy (Matched Drugs)

| Field | Accuracy |
| :--- | :---: |
| `name` | 97.3% |
| `dosage` | 89.2% |
| `frequency` | 94.6% |
| `timing` | 100.0% |
| `duration` | 81.1% |

## Breakdown by Difficulty Tier

| Tier | Samples | CER | WER | Precision | Recall | F1 | Strict Exact | High-Risk Err | Halluc/Rx | p50 ms |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `clean` | 5 | 0.3% | 2.1% | 100.0% | 100.0% | 100.0% | 80.0% | 7.1% | 0.00 | 2388 |
| `degraded` | 5 | 65.2% | 66.6% | 100.0% | 100.0% | 100.0% | 80.0% | 25.0% | 0.00 | 5091 |
| `edge_cases` | 5 | 10.1% | 10.2% | 100.0% | 100.0% | 100.0% | 40.0% | 9.1% | 0.00 | 3320 |

## Top Failure Modes

- **`high_risk`**: 5
- **`field_mismatch`**: 4

### Sample Error Details

- `clean_01` (clean): high_risk(Paracetamol): freq gt=('daily', (('morning', '1'), ('night', '1'))) pred=('daily', (('morning', '1'),))
- `clean_01` (clean): field_mismatch(Cetirizine): duration gt=7 pred=None
- `degraded_04` (degraded): high_risk(Cefixime): dosage gt='200 mg' pred=None; freq gt=('daily', (('morning', '1'), ('night', '1'))) pred=('daily', (('morning', '1'),))
- `degraded_04` (degraded): high_risk(Aceclofenac): dosage gt='100 mg' pred=None
- `degraded_04` (degraded): high_risk(Rabeprazole): dosage gt='20 mg' pred=None
- `edge_03` (edge_cases): field_mismatch(Clonazepam): duration gt=14 pred=None
- `edge_04` (edge_cases): high_risk(Warfarin): dosage gt='2 mg' pred=None
- `edge_04` (edge_cases): field_mismatch(Prednisolone): duration gt=5 pred=None
- `edge_05` (edge_cases): field_mismatch(Ecosprin-75): name gt='Ecosprin-75' pred='Ecosprin' (sim=0.84)
