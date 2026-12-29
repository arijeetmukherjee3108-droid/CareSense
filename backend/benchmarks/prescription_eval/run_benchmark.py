"""CLI runner for CareSense's reproducible Prescription Extraction Benchmark."""

from __future__ import annotations

import argparse
import json
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

EVAL_DIR = Path(__file__).resolve().parent
BACKEND_DIR = EVAL_DIR.parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from benchmarks.prescription_eval.metrics import aggregate_metrics, score_sample  # noqa: E402

DEFAULT_DATA_DIR = EVAL_DIR / "data"
DEFAULT_CUSTOM_DIR = EVAL_DIR / "custom_real"
DEFAULT_RESULTS_DIR = EVAL_DIR / "results"


def _run_tesseract_ocr(image_path: Path) -> Tuple[str, float]:
    import pytesseract
    from PIL import Image

    t0 = time.perf_counter()
    with Image.open(image_path) as img:
        text = pytesseract.image_to_string(img)
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    return text.strip(), elapsed_ms


def _run_rule_parser(ocr_text: str) -> List[Dict[str, Any]]:
    from src.routers.meds import parse_prescription_text

    return parse_prescription_text(ocr_text)


def _run_production_vision(image_path: Path) -> Tuple[List[Dict[str, Any]], float, str]:
    from src.services.extraction import extract_medications_from_image

    raw_bytes = image_path.read_bytes()
    mime = "image/png" if image_path.suffix.lower() == ".png" else "image/jpeg"
    t0 = time.perf_counter()
    records, model_used = extract_medications_from_image(raw_bytes, mime_type=mime)
    elapsed_ms = (time.perf_counter() - t0) * 1000.0
    return [r.model_dump() for r in records], elapsed_ms, model_used


def _pct(val: Optional[float]) -> str:
    if val is None:
        return "N/A"
    return f"{val * 100:.1f}%"


def render_markdown_report(report: Dict[str, Any]) -> str:
    overall = report["overall"]
    by_tier = report["by_tier"]
    lines: List[str] = [
        "# CareSense Prescription Extraction Benchmark Report",
        "",
        f"- **Generated (UTC):** `{report['generated_at']}`",
        f"- **Mode:** `{report['mode']}`",
        f"- **Samples evaluated:** `{overall['samples']}`",
        f"- **Tier filter:** `{report['tier']}`",
        "",
        "## Overall Summary",
        "",
        "| Metric | Value |",
        "| :--- | :---: |",
        f"| Raw OCR CER (mean) | {_pct(overall['cer_mean'])} |",
        f"| Raw OCR WER (mean) | {_pct(overall['wer_mean'])} |",
        f"| Drug Precision | {_pct(overall['precision'])} |",
        f"| Drug Recall | {_pct(overall['recall'])} |",
        f"| Drug F1 (fuzzy ≥ 0.80) | {_pct(overall['f1'])} |",
        f"| Strict Exact Match Rate | {_pct(overall['strict_exact_match_rate'])} |",
        f"| **High-Risk Field Error Rate** | **{_pct(overall['high_risk_field_error_rate'])}** |",
        f"| **Hallucination Rate (FP/Rx)** | **{overall['hallucination_rate']:.2f}** |",
        f"| Total Latency (mean / p50 / p95) | {overall['latency_total']['mean_ms']:.0f} / {overall['latency_total']['p50_ms']:.0f} / {overall['latency_total']['p95_ms']:.0f} ms |",
        f"| OCR Latency (mean / p50 / p95) | {overall['latency_ocr']['mean_ms']:.0f} / {overall['latency_ocr']['p50_ms']:.0f} / {overall['latency_ocr']['p95_ms']:.0f} ms |",
        f"| LLM/Parse Latency (mean / p50 / p95) | {overall['latency_llm']['mean_ms']:.0f} / {overall['latency_llm']['p50_ms']:.0f} / {overall['latency_llm']['p95_ms']:.0f} ms |",
        "",
        "## Field-Level Accuracy (Matched Drugs)",
        "",
        "| Field | Accuracy |",
        "| :--- | :---: |",
    ]
    for field_name in ("name", "dosage", "frequency", "timing", "duration"):
        lines.append(f"| `{field_name}` | {_pct(overall['field_accuracy'][field_name])} |")

    lines.extend(
        [
            "",
            "## Breakdown by Difficulty Tier",
            "",
            "| Tier | Samples | CER | WER | Precision | Recall | F1 | Strict Exact | High-Risk Err | Halluc/Rx | p50 ms |",
            "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
        ]
    )
    for tier_name, m in by_tier.items():
        lines.append(
            f"| `{tier_name}` | {m['samples']} | {_pct(m['cer_mean'])} | {_pct(m['wer_mean'])} "
            f"| {_pct(m['precision'])} | {_pct(m['recall'])} | {_pct(m['f1'])} "
            f"| {_pct(m['strict_exact_match_rate'])} | {_pct(m['high_risk_field_error_rate'])} "
            f"| {m['hallucination_rate']:.2f} | {m['latency_total']['p50_ms']:.0f} |"
        )

    # Top failure modes
    note_counts: Dict[str, int] = {}
    sample_examples: List[str] = []
    for s in report["samples"]:
        for note in s.get("error_notes", []):
            kind = note.split("(", 1)[0].split(":", 1)[0]
            note_counts[kind] = note_counts.get(kind, 0) + 1
            if len(sample_examples) < 10:
                sample_examples.append(f"- `{s['id']}` ({s['tier']}): {note}")

    lines.extend(["", "## Top Failure Modes", ""])
    if not note_counts:
        lines.append("Zero extraction errors recorded on the evaluated samples.")
    else:
        for kind, count in sorted(note_counts.items(), key=lambda kv: kv[1], reverse=True):
            lines.append(f"- **`{kind}`**: {count}")
        lines.extend(["", "### Sample Error Details", ""])
        lines.extend(sample_examples)

    lines.append("")
    return "\n".join(lines)


def _load_manifest_samples(data_dir: Path, tier: str, include_custom: bool) -> List[Dict[str, Any]]:
    samples: List[Dict[str, Any]] = []
    manifest_path = data_dir / "ground_truth.json"
    if not manifest_path.exists():
        raise FileNotFoundError(
            f"Missing {manifest_path}. Run generate_dataset.py first."
        )
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    for item in data.get("samples", []):
        if tier != "all" and item.get("tier") != tier:
            continue
        item_copy = dict(item)
        item_copy["image_path"] = data_dir / item["image"]
        samples.append(item_copy)

    if include_custom:
        custom_manifest = DEFAULT_CUSTOM_DIR / "ground_truth.json"
        if custom_manifest.exists():
            cdata = json.loads(custom_manifest.read_text(encoding="utf-8"))
            for item in cdata.get("samples", []):
                item_copy = dict(item)
                item_copy["tier"] = item.get("tier", "custom_real")
                item_copy["image_path"] = DEFAULT_CUSTOM_DIR / item["image"]
                samples.append(item_copy)
    return samples


def _warm_imports(mode: str) -> None:
    import pytesseract  # noqa: F401
    from PIL import Image  # noqa: F401

    if mode == "ocr-only":
        from src.routers.meds import parse_prescription_text  # noqa: F401
    else:
        from src.services.extraction import extract_medications_from_image  # noqa: F401


def run_benchmark(
    mode: str = "ocr-only",
    tier: str = "all",
    limit: Optional[int] = None,
    delay: float = 1.0,
    data_dir: Path = DEFAULT_DATA_DIR,
    results_dir: Path = DEFAULT_RESULTS_DIR,
    include_custom: bool = False,
) -> Dict[str, Any]:
    samples = _load_manifest_samples(data_dir, tier=tier, include_custom=include_custom)
    if limit is not None and limit > 0:
        samples = samples[:limit]

    _warm_imports(mode)

    results: List[Dict[str, Any]] = []
    for idx, item in enumerate(samples):
        sid = item["id"]
        stier = item["tier"]
        img_path = Path(item["image_path"])
        gt_raw = item.get("raw_text", "")
        gt_meds = item.get("medications", [])

        ocr_text: Optional[str] = None
        ocr_ms = 0.0
        llm_ms = 0.0
        pred_meds: List[Dict[str, Any]] = []
        error: Optional[str] = None
        model_used: Optional[str] = None

        t_total_start = time.perf_counter()
        try:
            ocr_text, ocr_ms = _run_tesseract_ocr(img_path)
            if mode == "ocr-only":
                t_parse = time.perf_counter()
                pred_meds = _run_rule_parser(ocr_text)
                llm_ms = (time.perf_counter() - t_parse) * 1000.0
            else:
                pred_meds, llm_ms, model_used = _run_production_vision(img_path)
        except Exception as exc:
            error = f"{type(exc).__name__}: {exc}"
            print(f"[ERROR] {sid}: {error}", file=sys.stderr)

        total_ms = (time.perf_counter() - t_total_start) * 1000.0
        scored = score_sample(
            sample_id=sid,
            tier=stier,
            gt_raw_text=gt_raw,
            gt_meds=gt_meds,
            pred_meds=pred_meds,
            ocr_text=ocr_text,
            ocr_ms=ocr_ms,
            llm_ms=llm_ms,
            total_ms=total_ms,
            error=error,
        )
        if model_used:
            scored["model_used"] = model_used
        results.append(scored)

        status = "ERR" if error else f"F1={scored['f1']:.2f} CER={scored['cer'] or 0:.2f}"
        print(f"[{idx + 1}/{len(samples)}] {sid} ({stier}): {status} ({total_ms:.0f} ms)")

        if mode == "full" and idx < len(samples) - 1 and delay > 0:
            time.sleep(delay)

    by_tier: Dict[str, Any] = {}
    for s in results:
        by_tier.setdefault(s["tier"], []).append(s)
    by_tier_agg = {t: aggregate_metrics(items) for t, items in by_tier.items()}

    report = {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "mode": mode,
        "tier": tier,
        "overall": aggregate_metrics(results),
        "by_tier": by_tier_agg,
        "samples": results,
    }

    results_dir.mkdir(parents=True, exist_ok=True)
    (results_dir / "latest_results.json").write_text(
        json.dumps(report, indent=2), encoding="utf-8"
    )
    (results_dir / "BENCHMARK_REPORT.md").write_text(
        render_markdown_report(report), encoding="utf-8"
    )
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description="CareSense Prescription Extraction Benchmark")
    parser.add_argument("--mode", choices=("ocr-only", "full"), default="ocr-only")
    parser.add_argument("--tier", choices=("all", "clean", "degraded", "edge_cases"), default="all")
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--delay", type=float, default=1.0)
    parser.add_argument("--include-custom", action="store_true")
    args = parser.parse_args()

    report = run_benchmark(
        mode=args.mode,
        tier=args.tier,
        limit=args.limit,
        delay=args.delay,
        include_custom=args.include_custom,
    )
    print(f"\nReport saved to {DEFAULT_RESULTS_DIR / 'BENCHMARK_REPORT.md'}")
    print(f"Overall F1: {report['overall']['f1']:.3f} | High-Risk Err: {report['overall']['high_risk_field_error_rate']:.3f}")


if __name__ == "__main__":
    main()
