"""Resumable 3-way extraction benchmark harness and scorer for CareSense Phase 2A.

Usage:
    python backend/eval/benchmark.py --split digital_synthetic --pipelines A
    python backend/eval/benchmark.py --split digital_synthetic --pipelines A,B,C --delay 5.0
    python backend/eval/benchmark.py --split camera_holdout_photos --pipelines A,B,C --limit 5
"""

from __future__ import annotations

import argparse
import difflib
import json
import re
import sys
import time
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

import numpy as np

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from eval.pipelines import PIPELINE_REGISTRY  # noqa: E402

EVAL_DIR = BACKEND_DIR / "eval"
DEFAULT_DATA_DIR = EVAL_DIR / "data"
DEFAULT_RESULTS_DIR = EVAL_DIR / "results"
DEFAULT_CACHE_DIR = DEFAULT_RESULTS_DIR / "cache"


def normalize_name(name: Optional[str]) -> str:
    if not name:
        return ""
    s = name.lower().strip()
    s = re.sub(r'^(?:tab\.?|cap\.?|syr\.?|inj\.?)\s+', '', s)
    s = re.sub(r'[^a-z0-9]+', ' ', s)
    return re.sub(r'\s+', ' ', s).strip()


def normalize_dosage(dosage: Optional[str]) -> Optional[str]:
    if dosage is None:
        return None
    s = str(dosage).lower().strip()
    if not s:
        return None
    # Remove spaces between number and unit ("500 mg" == "500mg")
    s = re.sub(r'\s+', '', s)
    m = re.match(r'^(\d+(?:\.\d+)?)([a-z]+)$', s)
    if m:
        num = float(m.group(1))
        unit = m.group(2)
        num_str = str(int(num)) if num.is_integer() else f"{num:g}"
        return f"{num_str}{unit}"
    return s


def normalize_dose_value(val: Any) -> str:
    s = str(val).strip()
    if "/" in s:
        parts = s.split("/")
        if len(parts) == 2:
            try:
                f = float(parts[0]) / float(parts[1])
                return str(int(f)) if f.is_integer() else f"{f:g}"
            except (ValueError, ZeroDivisionError):
                return s
    try:
        f = float(s)
        return str(int(f)) if f.is_integer() else f"{f:g}"
    except ValueError:
        return s.lower()


def normalize_slot_doses(slot_doses: Optional[Dict[str, Any]]) -> Dict[str, str]:
    if not slot_doses or not isinstance(slot_doses, dict):
        return {}
    out: Dict[str, str] = {}
    for k, v in slot_doses.items():
        if v is None:
            continue
        nv = normalize_dose_value(v)
        if nv not in ("", "0"):
            out[str(k).lower().strip()] = nv
    return out


def name_similarity(a: str, b: str) -> float:
    na = normalize_name(a)
    nb = normalize_name(b)
    if not na or not nb:
        return 0.0
    return difflib.SequenceMatcher(None, na, nb).ratio()


def match_medications(
    gt_meds: List[Dict[str, Any]],
    pred_meds: List[Dict[str, Any]],
    threshold: float = 0.80,
) -> Tuple[List[Tuple[Dict[str, Any], Dict[str, Any]]], List[Dict[str, Any]], List[Dict[str, Any]]]:
    """Greedy maximum-similarity 1:1 matching between ground-truth and predicted medications."""
    candidates: List[Tuple[float, int, int]] = []
    for gi, g in enumerate(gt_meds):
        for pi, p in enumerate(pred_meds):
            sim = name_similarity(str(g.get("name", "")), str(p.get("name", "")))
            if sim >= threshold:
                candidates.append((sim, gi, pi))

    candidates.sort(key=lambda x: x[0], reverse=True)
    used_gt: set = set()
    used_pred: set = set()
    matched: List[Tuple[Dict[str, Any], Dict[str, Any]]] = []

    for _, gi, pi in candidates:
        if gi in used_gt or pi in used_pred:
            continue
        used_gt.add(gi)
        used_pred.add(pi)
        matched.append((gt_meds[gi], pred_meds[pi]))

    unmatched_gt = [g for gi, g in enumerate(gt_meds) if gi not in used_gt]
    unmatched_pred = [p for pi, p in enumerate(pred_meds) if pi not in used_pred]
    return matched, unmatched_gt, unmatched_pred


def score_pipeline_outputs(
    samples: List[Dict[str, Any]],
    cached_records: Dict[str, Dict[str, Any]],
) -> Dict[str, Any]:
    """Compute all benchmark metrics dynamically from ground truth and cached pipeline outputs."""
    total_gt_meds = 0
    total_pred_meds = 0
    total_matched = 0

    field_correct = {
        "name": 0,
        "dosage": 0,
        "schedule_type": 0,
        "slot_doses": 0,
        "meal_timing": 0,
        "duration_days": 0,
    }
    full_exact_match = 0

    sos_total = 0
    sos_correct = 0

    unclear_tp = 0
    unclear_fp = 0
    unclear_fn = 0

    latencies: List[float] = []
    errors = 0
    failures: List[Dict[str, Any]] = []

    for sample in samples:
        sid = sample["sample_id"]
        rec = cached_records.get(sid)
        if rec is None:
            continue

        latencies.append(float(rec.get("latency_ms", 0.0)))
        if rec.get("error"):
            errors += 1

        gt_meds = sample.get("medications", [])
        pred_meds = rec.get("medicines", []) if not rec.get("error") else []
        total_gt_meds += len(gt_meds)
        total_pred_meds += len(pred_meds)

        matched, unmatched_gt, _ = match_medications(gt_meds, pred_meds, threshold=0.80)
        total_matched += len(matched)

        # Count SOS meds across ALL GT meds (missed SOS meds count as inaccurate)
        for g in unmatched_gt:
            if g.get("schedule_type") == "as_needed":
                sos_total += 1
            gt_unclear = set(g.get("unclear_fields") or [])
            unclear_fn += len(gt_unclear)
            if len(failures) < 10:
                failures.append({
                    "sample_id": sid,
                    "reason": "missed_medication",
                    "gt_name": g.get("name"),
                    "gt_dosage": g.get("dosage"),
                    "gt_schedule": g.get("schedule_type"),
                })

        for g, p in matched:
            c_name = name_similarity(str(g.get("name", "")), str(p.get("name", ""))) >= 0.90
            c_dosage = normalize_dosage(g.get("dosage")) == normalize_dosage(p.get("dosage"))
            c_sched = g.get("schedule_type") == p.get("schedule_type")
            c_slots = normalize_slot_doses(g.get("slot_doses")) == normalize_slot_doses(p.get("slot_doses"))
            c_meal = g.get("meal_timing") == p.get("meal_timing")
            c_dur = g.get("duration_days") == p.get("duration_days")

            if c_name:
                field_correct["name"] += 1
            if c_dosage:
                field_correct["dosage"] += 1
            if c_sched:
                field_correct["schedule_type"] += 1
            if c_slots:
                field_correct["slot_doses"] += 1
            if c_meal:
                field_correct["meal_timing"] += 1
            if c_dur:
                field_correct["duration_days"] += 1

            is_exact = c_name and c_dosage and c_sched and c_slots and c_meal and c_dur
            if is_exact:
                full_exact_match += 1
            elif len(failures) < 10:
                wrong = []
                if not c_name:
                    wrong.append(f"name({g.get('name')}!={p.get('name')})")
                if not c_dosage:
                    wrong.append(f"dosage({g.get('dosage')}!={p.get('dosage')})")
                if not c_sched:
                    wrong.append(f"schedule_type({g.get('schedule_type')}!={p.get('schedule_type')})")
                if not c_slots:
                    wrong.append(f"slot_doses({g.get('slot_doses')}!={p.get('slot_doses')})")
                if not c_meal:
                    wrong.append(f"meal_timing({g.get('meal_timing')}!={p.get('meal_timing')})")
                if not c_dur:
                    wrong.append(f"duration_days({g.get('duration_days')}!={p.get('duration_days')})")
                failures.append({
                    "sample_id": sid,
                    "reason": ", ".join(wrong),
                    "gt_name": g.get("name"),
                })

            if g.get("schedule_type") == "as_needed":
                sos_total += 1
                if p.get("schedule_type") == "as_needed" and normalize_slot_doses(p.get("slot_doses")) == {}:
                    sos_correct += 1

            gt_u = set(g.get("unclear_fields") or [])
            pr_u = set(p.get("unclear_fields") or [])
            unclear_tp += len(gt_u & pr_u)
            unclear_fp += len(pr_u - gt_u)
            unclear_fn += len(gt_u - pr_u)

    def _safe_div(num: float, den: float) -> float:
        return num / den if den > 0 else 0.0

    precision = _safe_div(total_matched, total_pred_meds)
    recall = _safe_div(total_matched, total_gt_meds)
    f1 = _safe_div(2 * precision * recall, precision + recall)

    u_prec = _safe_div(unclear_tp, unclear_tp + unclear_fp)
    u_rec = _safe_div(unclear_tp, unclear_tp + unclear_fn)
    unclear_f1 = _safe_div(2 * u_prec * u_rec, u_prec + u_rec)

    n_eval = len(latencies)
    p50 = float(np.percentile(latencies, 50)) if latencies else 0.0
    p95 = float(np.percentile(latencies, 95)) if latencies else 0.0

    return {
        "samples_evaluated": n_eval,
        "gt_meds": total_gt_meds,
        "pred_meds": total_pred_meds,
        "matched_meds": total_matched,
        "med_precision": round(precision, 4),
        "med_recall": round(recall, 4),
        "med_f1": round(f1, 4),
        "field_accuracy": {k: round(_safe_div(v, total_matched), 4) for k, v in field_correct.items()},
        "full_exact_match_rate": round(_safe_div(full_exact_match, total_matched), 4),
        "sos_zero_alarm_accuracy": round(_safe_div(sos_correct, sos_total), 4),
        "unclear_flag_f1": round(unclear_f1, 4),
        "p50_latency_ms": round(p50, 1),
        "p95_latency_ms": round(p95, 1),
        "error_or_503_rate": round(_safe_div(errors, n_eval), 4),
        "failures": failures,
    }


def load_jsonl_cache(cache_path: Path) -> Dict[str, Dict[str, Any]]:
    records: Dict[str, Dict[str, Any]] = {}
    if not cache_path.exists():
        return records
    with cache_path.open("r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
                sid = obj.get("sample_id")
                if sid:
                    records[sid] = obj
            except json.JSONDecodeError:
                continue
    return records


def append_jsonl_cache(cache_path: Path, record: Dict[str, Any]) -> None:
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    with cache_path.open("a", encoding="utf-8") as f:
        f.write(json.dumps(record) + "\n")


def run_pipeline_with_cache(
    pipeline_key: str,
    pipeline_name: str,
    runner: Callable[[Path], Dict[str, Any]],
    samples: List[Dict[str, Any]],
    split_dir: Path,
    cache_path: Path,
    delay_seconds: float = 0.0,
    force: bool = False,
) -> Dict[str, Dict[str, Any]]:
    cached = {} if force else load_jsonl_cache(cache_path)
    if force and cache_path.exists():
        cache_path.unlink()

    for idx, sample in enumerate(samples):
        sid = sample["sample_id"]
        if sid in cached:
            continue

        img_path = split_dir / sample["image_file"]
        if not img_path.exists():
            record = {
                "sample_id": sid,
                "pipeline": pipeline_key,
                "name": pipeline_name,
                "medicines": [],
                "raw_output": None,
                "latency_ms": 0.0,
                "error": f"Image not found: {img_path}",
            }
        else:
            result = runner(img_path)
            record = {"sample_id": sid, **result}

        append_jsonl_cache(cache_path, record)
        cached[sid] = record

        if delay_seconds > 0 and idx < len(samples) - 1:
            time.sleep(delay_seconds)

    return cached


def render_markdown_summary(split: str, summaries: Dict[str, Dict[str, Any]]) -> str:
    lines = [
        f"# CareSense 3-Way Extraction Benchmark — `{split}`",
        "",
        "| Pipeline | Samples | Med P | Med R | Med F1 | Name | Dosage | Sched Type | Slot Doses | Meal | Duration | Exact Match | SOS 0-Alarm | Unclear F1 | p50 (ms) | p95 (ms) | Error/503 |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for label, s in summaries.items():
        fa = s["field_accuracy"]
        lines.append(
            f"| {label} | {s['samples_evaluated']} | "
            f"{s['med_precision']*100:.1f}% | {s['med_recall']*100:.1f}% | {s['med_f1']*100:.1f}% | "
            f"{fa['name']*100:.1f}% | {fa['dosage']*100:.1f}% | {fa['schedule_type']*100:.1f}% | "
            f"{fa['slot_doses']*100:.1f}% | {fa['meal_timing']*100:.1f}% | {fa['duration_days']*100:.1f}% | "
            f"{s['full_exact_match_rate']*100:.1f}% | {s['sos_zero_alarm_accuracy']*100:.1f}% | "
            f"{s['unclear_flag_f1']*100:.1f}% | {s['p50_latency_ms']:.0f} | {s['p95_latency_ms']:.0f} | "
            f"{s['error_or_503_rate']*100:.1f}% |"
        )

    lines.extend(["", "## Sample Failure Examples", ""])
    for label, s in summaries.items():
        lines.append(f"### {label}")
        if not s["failures"]:
            lines.append("- None recorded.")
        else:
            for f in s["failures"][:10]:
                lines.append(f"- `{f['sample_id']}` ({f.get('gt_name')}): {f['reason']}")
        lines.append("")

    return "\n".join(lines)


def main() -> None:
    parser = argparse.ArgumentParser(description="Run CareSense 3-way extraction benchmark.")
    parser.add_argument(
        "--split",
        choices=["digital_synthetic", "camera_holdout_photos"],
        default="digital_synthetic",
    )
    parser.add_argument(
        "--pipelines",
        type=str,
        default="A",
        help="Comma-separated pipeline keys (e.g., A or A,B,C).",
    )
    parser.add_argument("--limit", type=int, default=0, help="Limit number of samples (0 = all).")
    parser.add_argument("--delay", type=float, default=5.0, help="Delay (seconds) between LLM calls.")
    parser.add_argument("--force", action="store_true", help="Ignore existing cache and re-run.")
    args = parser.parse_args()

    split_dir = DEFAULT_DATA_DIR / args.split
    gt_path = split_dir / "ground_truth.json"
    if not gt_path.exists():
        # For camera_holdout_photos, fall back to ground_truth.json in camera_holdout_source
        fallback_gt = DEFAULT_DATA_DIR / "camera_holdout_source" / "ground_truth.json"
        if args.split == "camera_holdout_photos" and fallback_gt.exists():
            gt_path = fallback_gt
        else:
            print(f"Error: ground truth not found at {gt_path}. Run generate_dataset.py first.", file=sys.stderr)
            sys.exit(1)

    with gt_path.open("r", encoding="utf-8") as f:
        gt_data = json.load(f)

    samples = gt_data.get("samples", [])
    if args.limit and args.limit > 0:
        samples = samples[: args.limit]

    selected_keys = [k.strip().upper() for k in args.pipelines.split(",") if k.strip()]
    summaries: Dict[str, Dict[str, Any]] = {}

    for key in selected_keys:
        if key not in PIPELINE_REGISTRY:
            print(f"Unknown pipeline key: {key}", file=sys.stderr)
            sys.exit(1)
        pname, runner = PIPELINE_REGISTRY[key]
        cache_path = DEFAULT_CACHE_DIR / f"{args.split}_{key}_{pname}.jsonl"
        delay = 0.0 if key == "A" else args.delay
        print(f"Running Pipeline {key} ({pname}) on {len(samples)} samples (delay={delay}s)...")
        cached = run_pipeline_with_cache(
            pipeline_key=key,
            pipeline_name=pname,
            runner=runner,
            samples=samples,
            split_dir=split_dir,
            cache_path=cache_path,
            delay_seconds=delay,
            force=args.force,
        )
        metrics = score_pipeline_outputs(samples, cached)
        label = f"{key}: {pname}"
        summaries[label] = metrics

    DEFAULT_RESULTS_DIR.mkdir(parents=True, exist_ok=True)
    md_path = DEFAULT_RESULTS_DIR / f"benchmark_summary_{args.split}.md"
    md_content = render_markdown_summary(args.split, summaries)
    md_path.write_text(md_content, encoding="utf-8")

    print("\n" + md_content)
    print(f"\nSaved summary to {md_path}")


if __name__ == "__main__":
    main()
