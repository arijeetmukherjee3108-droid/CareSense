"""Pure-NumPy metrics and Markdown reporting for the DullRazor ablation harness."""

from __future__ import annotations

import math
from typing import Any, Dict, List, Optional, Sequence

import numpy as np

LABEL_CLASSES = ["akiec", "bcc", "bkl", "df", "mel", "nv", "vasc"]
HIGH_RISK_CLASSES = {"mel", "bcc", "akiec"}


def _percentile(values: Sequence[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(float(v) for v in values)
    idx = (len(ordered) - 1) * pct
    low = math.floor(idx)
    high = math.ceil(idx)
    if low == high:
        return ordered[low]
    return ordered[low] + (ordered[high] - ordered[low]) * (idx - low)


def latency_summary(values_ms: Sequence[float]) -> Dict[str, float]:
    if not values_ms:
        return {"mean_ms": 0.0, "p50_ms": 0.0, "p95_ms": 0.0}
    return {
        "mean_ms": round(float(sum(values_ms) / len(values_ms)), 2),
        "p50_ms": round(_percentile(values_ms, 0.50), 2),
        "p95_ms": round(_percentile(values_ms, 0.95), 2),
    }


def cosine_similarity_map(map_a: np.ndarray, map_b: np.ndarray) -> float:
    """Cosine similarity between two flattened non-negative Grad-CAM heatmaps."""
    a = np.nan_to_num(np.asarray(map_a, dtype=np.float64).ravel(), nan=0.0, posinf=0.0, neginf=0.0)
    b = np.nan_to_num(np.asarray(map_b, dtype=np.float64).ravel(), nan=0.0, posinf=0.0, neginf=0.0)
    if a.shape != b.shape:
        raise ValueError(f"Heatmap shape mismatch: {a.shape} vs {b.shape}")
    norm_a = float(np.linalg.norm(a))
    norm_b = float(np.linalg.norm(b))
    if norm_a == 0.0 and norm_b == 0.0:
        return 1.0
    if norm_a == 0.0 or norm_b == 0.0:
        return 0.0
    return float(np.clip(np.dot(a, b) / (norm_a * norm_b), 0.0, 1.0))


def probability_l1_drift(ref_probs: Sequence[float], cond_probs: Sequence[float]) -> float:
    """Total L1 shift sum(|p_ref - p_cond|) between probability vectors."""
    a = np.asarray(ref_probs, dtype=np.float64)
    b = np.asarray(cond_probs, dtype=np.float64)
    return float(np.sum(np.abs(a - b)))


def compute_classification_metrics(
    y_true: Sequence[str],
    y_pred: Sequence[str],
    confidences: Sequence[float],
    raw_preds: Optional[Sequence[str]] = None,
    dullrazor_latencies_ms: Optional[Sequence[float]] = None,
) -> Dict[str, Any]:
    """Compute Accuracy, Macro F1, High-Risk Recall, Mean Confidence & Flip Rate."""
    n = len(y_true)
    if n == 0:
        return {
            "samples": 0,
            "accuracy": 0.0,
            "macro_f1": 0.0,
            "high_risk_recall": None,
            "mean_confidence": 0.0,
            "flip_rate_vs_raw": 0.0,
            "per_class_recall": {},
            "dullrazor_latency": latency_summary([]),
        }

    correct = sum(1 for t, p in zip(y_true, y_pred) if t == p)
    accuracy = correct / n

    present_classes = sorted(set(y_true))
    f1s: List[float] = []
    per_class_recall: Dict[str, float] = {}
    for cls in present_classes:
        tp = sum(1 for t, p in zip(y_true, y_pred) if t == cls and p == cls)
        fp = sum(1 for t, p in zip(y_true, y_pred) if t != cls and p == cls)
        fn = sum(1 for t, p in zip(y_true, y_pred) if t == cls and p != cls)
        prec = tp / (tp + fp) if (tp + fp) > 0 else 0.0
        rec = tp / (tp + fn) if (tp + fn) > 0 else 0.0
        f1 = (2 * prec * rec / (prec + rec)) if (prec + rec) > 0 else 0.0
        f1s.append(f1)
        if cls in HIGH_RISK_CLASSES:
            per_class_recall[cls] = round(rec, 4)

    macro_f1 = sum(f1s) / len(f1s) if f1s else 0.0

    # Binary high-risk / malignant recall: true in {mel, bcc, akiec}, pred in {mel, bcc, akiec}
    hr_true = sum(1 for t in y_true if t in HIGH_RISK_CLASSES)
    hr_tp = sum(1 for t, p in zip(y_true, y_pred) if t in HIGH_RISK_CLASSES and p in HIGH_RISK_CLASSES)
    high_risk_recall = (hr_tp / hr_true) if hr_true > 0 else None

    mean_conf = sum(float(c) for c in confidences) / n

    if raw_preds is not None and len(raw_preds) == n:
        flips = sum(1 for p, r in zip(y_pred, raw_preds) if p != r)
        flip_rate = flips / n
    else:
        flip_rate = 0.0

    return {
        "samples": n,
        "accuracy": round(accuracy, 4),
        "macro_f1": round(macro_f1, 4),
        "high_risk_recall": round(high_risk_recall, 4) if high_risk_recall is not None else None,
        "mean_confidence": round(mean_conf, 4),
        "flip_rate_vs_raw": round(flip_rate, 4),
        "per_class_recall": per_class_recall,
        "dullrazor_latency": latency_summary(dullrazor_latencies_ms or []),
    }


def _pct(val: Optional[float]) -> str:
    if val is None:
        return "N/A"
    return f"{val * 100:.1f}%"


def render_ablation_markdown(report: Dict[str, Any]) -> str:
    mode = report["mode"]
    lines: List[str] = [
        "# CareSense Phase 3 Skin Screening — DullRazor Ablation Report",
        "",
        f"- **Generated (UTC):** `{report['generated_at']}`",
        f"- **Mode:** `{mode}`",
        f"- **Model:** `{report.get('model_path', 'N/A')}`",
        f"- **Conditional hair threshold:** `{report.get('hair_threshold', 0.015):.4f}`",
        "",
    ]

    if mode == "dataset":
        lines.extend(
            [
                "## Overall Condition Comparison",
                "",
                "| Condition | Samples | Accuracy | Macro F1 | Malignant Recall | Mean Conf | Flip vs Raw | DullRazor mean / p95 ms |",
                "| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
            ]
        )
        for cond, m in report["overall"].items():
            lat = m["dullrazor_latency"]
            lines.append(
                f"| `{cond}` | {m['samples']} | {_pct(m['accuracy'])} | {_pct(m['macro_f1'])} "
                f"| {_pct(m['high_risk_recall'])} | {_pct(m['mean_confidence'])} "
                f"| {_pct(m['flip_rate_vs_raw'])} | {lat['mean_ms']:.1f} / {lat['p95_ms']:.1f} |"
            )

        for bucket_name in ("low_hair", "high_hair"):
            bucket = report.get("buckets", {}).get(bucket_name)
            if not bucket:
                continue
            label = "Low-Hair Bucket" if bucket_name == "low_hair" else "High-Hair Bucket"
            lines.extend(
                [
                    "",
                    f"## {label}",
                    "",
                    "| Condition | Samples | Accuracy | Macro F1 | Malignant Recall | Mean Conf | Flip vs Raw |",
                    "| :--- | :---: | :---: | :---: | :---: | :---: | :---: |",
                ]
            )
            for cond, m in bucket.items():
                lines.append(
                    f"| `{cond}` | {m['samples']} | {_pct(m['accuracy'])} | {_pct(m['macro_f1'])} "
                    f"| {_pct(m['high_risk_recall'])} | {_pct(m['mean_confidence'])} | {_pct(m['flip_rate_vs_raw'])} |"
                )

        flips = report.get("flip_examples", [])
        lines.extend(["", "## Side-by-Side Prediction Flips vs `raw`", ""])
        if not flips:
            lines.append("No prediction flips recorded across conditions.")
        else:
            lines.append("| Image | True | Hair Ratio | `raw` | `dullrazor_always` | `dullrazor_conditional` | `dullrazor_bandpass` |")
            lines.append("| :--- | :---: | :---: | :---: | :---: | :---: | :---: |")
            for ex in flips[:20]:
                bp_label = ex.get("dullrazor_bandpass", ex["dullrazor_conditional"])
                bp_conf = ex.get("bp_conf", ex["cond_conf"])
                lines.append(
                    f"| `{ex['image_id']}` | `{ex['label']}` | {ex['hair_ratio']:.4f} "
                    f"| `{ex['raw']}` ({ex['raw_conf']:.2f}) "
                    f"| `{ex['dullrazor_always']}` ({ex['always_conf']:.2f}) "
                    f"| `{ex['dullrazor_conditional']}` ({ex['cond_conf']:.2f}) "
                    f"| `{bp_label}` ({bp_conf:.2f}) |"
                )
    else:
        lines.extend(
            [
                "## Occlusion Stress-Test Comparison (vs Hairless `raw` Reference)",
                "",
                "| Occlusion | Condition | Samples | Top-1 Consistency | Prob L1 Drift | Grad-CAM Cosine Sim | Mean Hair Ratio | Applied % | DullRazor mean / p95 ms |",
                "| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |",
            ]
        )
        for level in ("none", "moderate", "heavy"):
            level_data = report.get("by_level", {}).get(level, {})
            for cond in ("raw", "dullrazor_always", "dullrazor_conditional", "dullrazor_bandpass"):
                m = level_data.get(cond)
                if not m:
                    continue
                lat = m["dullrazor_latency"]
                lines.append(
                    f"| `{level}` | `{cond}` | {m['samples']} | {_pct(m['top1_consistency'])} "
                    f"| {m['prob_l1_drift_mean']:.4f} | {m['gradcam_cosine_mean']:.4f} "
                    f"| {m['hair_ratio_mean']:.4f} | {_pct(m['applied_rate'])} "
                    f"| {lat['mean_ms']:.1f} / {lat['p95_ms']:.1f} |"
                )

        flips = report.get("flip_examples", [])
        lines.extend(["", "## Sample Prediction Shifts vs Hairless `raw`", ""])
        if not flips:
            lines.append("Zero top-1 prediction flips recorded across synthetic occlusion levels.")
        else:
            lines.append("| Image | Occlusion | Hairless Ref | `raw` | `dullrazor_always` | `dullrazor_conditional` | `dullrazor_bandpass` |")
            lines.append("| :--- | :---: | :---: | :---: | :---: | :---: | :---: |")
            for ex in flips[:20]:
                bp_label = ex.get("dullrazor_bandpass", ex["dullrazor_conditional"])
                bp_conf = ex.get("bp_conf", ex["cond_conf"])
                lines.append(
                    f"| `{ex['image_id']}` | `{ex['level']}` | `{ex['ref']}` "
                    f"| `{ex['raw']}` ({ex['raw_conf']:.2f}) "
                    f"| `{ex['dullrazor_always']}` ({ex['always_conf']:.2f}) "
                    f"| `{ex['dullrazor_conditional']}` ({ex['cond_conf']:.2f}) "
                    f"| `{bp_label}` ({bp_conf:.2f}) |"
                )

    lines.append("")
    return "\n".join(lines)
