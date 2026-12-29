# CareSense Prescription Extraction Benchmark Report

- **Generated (UTC):** `2026-12-29T05:24:36.204135+00:00`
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
| **High-Risk Field Error Rate** | **21.6%** |
| **Hallucination Rate (FP/Rx)** | **0.00** |
| Total Latency (mean / p50 / p95) | 5122 / 4149 / 8175 ms |
| OCR Latency (mean / p50 / p95) | 352 / 351 / 435 ms |
| LLM/Parse Latency (mean / p50 / p95) | 4769 / 3820 / 7836 ms |

## Field-Level Accuracy (Matched Drugs)

| Field | Accuracy |
| :--- | :---: |
| `name` | 97.3% |
| `dosage` | 86.5% |
| `frequency` | 91.9% |
| `timing` | 100.0% |
| `duration` | 86.5% |

## Breakdown by Difficulty Tier

| Tier | Samples | CER | WER | Precision | Recall | F1 | Strict Exact | High-Risk Err | Halluc/Rx | p50 ms |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `clean` | 5 | 0.3% | 2.1% | 100.0% | 100.0% | 100.0% | 80.0% | 0.0% | 0.00 | 3529 |
| `degraded` | 5 | 65.2% | 66.6% | 100.0% | 100.0% | 100.0% | 80.0% | 25.0% | 0.00 | 4149 |
| `edge_cases` | 5 | 10.1% | 10.2% | 100.0% | 100.0% | 100.0% | 40.0% | 45.5% | 0.00 | 6360 |

## Top Failure Modes

- **`high_risk`**: 8
- **`field_mismatch`**: 2

### Sample Error Details

- `clean_02` (clean): field_mismatch(Pantoprazole): duration gt=14 pred=None
- `clean_02` (clean): field_mismatch(Domperidone): duration gt=7 pred=None
- `degraded_02` (degraded): high_risk(Omeprazole): dosage gt='20 mg' pred=None
- `degraded_02` (degraded): high_risk(Ondansetron): dosage gt='4 mg' pred=None
- `degraded_02` (degraded): high_risk(Paracetamol): freq gt=('daily', (('morning', '1'), ('afternoon', '1'), ('night', '1'))) pred=('daily', (('morning', '1'),))
- `edge_02` (edge_cases): high_risk(Dolo-650): dosage gt='650 mg' pred=None
- `edge_02` (edge_cases): high_risk(Augmentin 625 Duo): dosage gt='625 mg' pred=None
- `edge_03` (edge_cases): high_risk(Clonazepam): freq gt=('daily', (('night', '0.5'),)) pred=('needs_review', ())
- `edge_05` (edge_cases): high_risk(Ecosprin-75): dosage gt='75 mg' pred=None
- `edge_05` (edge_cases): high_risk(Calcium Carbonate): freq gt=('daily', (('afternoon', '1'),)) pred=('needs_review', ())
