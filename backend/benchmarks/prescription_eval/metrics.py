"""Pure-Python metrics for OCR (CER/WER), drug detection, field accuracy, safety & latency."""

from __future__ import annotations

import difflib
import math
import re
from typing import Any, Dict, List, Optional, Sequence, Tuple

_LEADING_FORM_RE = re.compile(
    r"^(?:tab\.?|tablet|cap\.?|capsule|syp\.?|syr\.?|syrup|inj\.?|injection|drops?)\s+",
    re.IGNORECASE,
)
_NON_ALNUM_RE = re.compile(r"[^a-z0-9]+")
_WHITESPACE_RE = re.compile(r"\s+")
_DOSAGE_NORM_RE = re.compile(r"[\s,]+")


def levenshtein_distance(seq_a: Sequence[Any], seq_b: Sequence[Any]) -> int:
    """Compute exact Levenshtein edit distance between two sequences."""
    n, m = len(seq_a), len(seq_b)
    if n == 0:
        return m
    if m == 0:
        return n

    prev = list(range(m + 1))
    for i in range(1, n + 1):
        curr = [i] + [0] * m
        ai = seq_a[i - 1]
        for j in range(1, m + 1):
            cost = 0 if ai == seq_b[j - 1] else 1
            curr[j] = min(
                prev[j] + 1,       # deletion
                curr[j - 1] + 1,   # insertion
                prev[j - 1] + cost,  # substitution
            )
        prev = curr
    return prev[m]


def _normalize_text_for_ocr(text: str) -> str:
    return _WHITESPACE_RE.sub(" ", (text or "").strip().lower())


def compute_cer(reference: str, hypothesis: str) -> float:
    """Character Error Rate (edit distance / reference character count)."""
    ref = _normalize_text_for_ocr(reference)
    hyp = _normalize_text_for_ocr(hypothesis)
    if not ref:
        return 0.0 if not hyp else 1.0
    return levenshtein_distance(ref, hyp) / len(ref)


def compute_wer(reference: str, hypothesis: str) -> float:
    """Word Error Rate (edit distance / reference word count)."""
    ref_words = _normalize_text_for_ocr(reference).split()
    hyp_words = _normalize_text_for_ocr(hypothesis).split()
    if not ref_words:
        return 0.0 if not hyp_words else 1.0
    return levenshtein_distance(ref_words, hyp_words) / len(ref_words)


def normalize_drug_name(name: Optional[str]) -> str:
    if not name:
        return ""
    text = _LEADING_FORM_RE.sub("", str(name).strip())
    text = _NON_ALNUM_RE.sub(" ", text.lower())
    return _WHITESPACE_RE.sub(" ", text).strip()


def drug_name_similarity(name_a: Optional[str], name_b: Optional[str]) -> float:
    na = normalize_drug_name(name_a)
    nb = normalize_drug_name(name_b)
    if not na and not nb:
        return 1.0
    if not na or not nb:
        return 0.0
    if na == nb:
        return 1.0
    return difflib.SequenceMatcher(None, na, nb).ratio()


def normalize_dosage(dosage: Optional[str]) -> Optional[str]:
    if dosage is None:
        return None
    text = str(dosage).strip()
    if not text:
        return None
    return _DOSAGE_NORM_RE.sub("", text).lower()


def _normalize_dose_str(val: Any) -> Optional[str]:
    if val is None:
        return None
    s = str(val).strip()
    if s in ("", "0", "0.0"):
        return None
    if "/" in s:
        parts = s.split("/")
        if len(parts) == 2:
            try:
                num, den = float(parts[0]), float(parts[1])
                if den != 0:
                    f = num / den
                    return str(int(f)) if f.is_integer() else f"{f:g}"
            except ValueError:
                pass
    try:
        f = float(s)
        if f <= 0:
            return None
        return str(int(f)) if f.is_integer() else f"{f:g}"
    except ValueError:
        return s.lower()


def normalize_frequency(med: Dict[str, Any]) -> Tuple[str, Tuple[Tuple[str, str], ...]]:
    """Canonical representation for comparing CareSense schedule_type + slot_doses."""
    sched = str(med.get("schedule_type") or "needs_review").strip().lower()
    if sched != "daily":
        return (sched, ())
    raw_slots = med.get("slot_doses") if isinstance(med.get("slot_doses"), dict) else {}
    normalized_slots: List[Tuple[str, str]] = []
    for k in ("morning", "afternoon", "evening", "night"):
        amt = _normalize_dose_str(raw_slots.get(k))
        if amt is not None:
            normalized_slots.append((k, amt))
    return (sched, tuple(normalized_slots))


def normalize_timing(meal_timing: Optional[str]) -> str:
    if not meal_timing:
        return "any"
    return str(meal_timing).strip().lower() or "any"


def normalize_duration(duration_days: Any) -> Optional[int]:
    if duration_days in (None, ""):
        return None
    try:
        val = int(duration_days)
        return val if val > 0 else None
    except (ValueError, TypeError):
        return None


def match_medications(
    gt_meds: List[Dict[str, Any]],
    pred_meds: List[Dict[str, Any]],
    threshold: float = 0.80,
) -> Tuple[List[Tuple[int, int, float]], List[int], List[int]]:
    """Greedy maximum-similarity matching between ground-truth and predicted drugs."""
    candidates: List[Tuple[float, int, int]] = []
    for gi, gt in enumerate(gt_meds):
        for pi, pred in enumerate(pred_meds):
            sim = drug_name_similarity(gt.get("name"), pred.get("name"))
            if sim >= threshold:
                candidates.append((sim, gi, pi))

    candidates.sort(key=lambda item: item[0], reverse=True)
    matched_gt = set()
    matched_pred = set()
    matches: List[Tuple[int, int, float]] = []

    for sim, gi, pi in candidates:
        if gi in matched_gt or pi in matched_pred:
            continue
        matched_gt.add(gi)
        matched_pred.add(pi)
        matches.append((gi, pi, sim))

    unmatched_gt = [i for i in range(len(gt_meds)) if i not in matched_gt]
    unmatched_pred = [i for i in range(len(pred_meds)) if i not in matched_pred]
    return matches, unmatched_gt, unmatched_pred


def score_sample(
    sample_id: str,
    tier: str,
    gt_raw_text: str,
    gt_meds: List[Dict[str, Any]],
    pred_meds: List[Dict[str, Any]],
    ocr_text: Optional[str] = None,
    ocr_ms: float = 0.0,
    llm_ms: float = 0.0,
    total_ms: float = 0.0,
    error: Optional[str] = None,
    match_threshold: float = 0.80,
) -> Dict[str, Any]:
    """Score a single prescription sample across OCR, entity, field, safety & latency."""
    cer = compute_cer(gt_raw_text, ocr_text) if ocr_text is not None else None
    wer = compute_wer(gt_raw_text, ocr_text) if ocr_text is not None else None

    matches, unmatched_gt, unmatched_pred = match_medications(
        gt_meds, pred_meds, threshold=match_threshold
    )

    tp = len(matches)
    fn = len(unmatched_gt)
    fp = len(unmatched_pred)
    precision = tp / (tp + fp) if (tp + fp) > 0 else (1.0 if not gt_meds else 0.0)
    recall = tp / (tp + fn) if (tp + fn) > 0 else 1.0
    f1 = (2 * precision * recall / (precision + recall)) if (precision + recall) > 0 else 0.0

    fields = ("name", "dosage", "frequency", "timing", "duration")
    field_correct = {f: 0 for f in fields}
    high_risk_errors = 0
    error_notes: List[str] = []
    all_fields_exact = True

    if error:
        error_notes.append(f"pipeline_error: {error}")

    for gi, pi, sim in matches:
        gt = gt_meds[gi]
        pred = pred_meds[pi]

        name_ok = normalize_drug_name(gt.get("name")) == normalize_drug_name(pred.get("name"))
        dosage_ok = normalize_dosage(gt.get("dosage")) == normalize_dosage(pred.get("dosage"))
        freq_ok = normalize_frequency(gt) == normalize_frequency(pred)
        timing_ok = normalize_timing(gt.get("meal_timing")) == normalize_timing(pred.get("meal_timing"))
        dur_ok = normalize_duration(gt.get("duration_days")) == normalize_duration(pred.get("duration_days"))

        checks = {
            "name": name_ok,
            "dosage": dosage_ok,
            "frequency": freq_ok,
            "timing": timing_ok,
            "duration": dur_ok,
        }
        for f, ok in checks.items():
            if ok:
                field_correct[f] += 1
            else:
                all_fields_exact = False

        if not dosage_ok or not freq_ok:
            high_risk_errors += 1
            reasons = []
            if not dosage_ok:
                reasons.append(f"dosage gt={gt.get('dosage')!r} pred={pred.get('dosage')!r}")
            if not freq_ok:
                reasons.append(
                    f"freq gt={normalize_frequency(gt)} pred={normalize_frequency(pred)}"
                )
            error_notes.append(
                f"high_risk({gt.get('name')}): {'; '.join(reasons)}"
            )
        elif not timing_ok or not dur_ok or not name_ok:
            diffs = []
            if not name_ok:
                diffs.append(f"name gt={gt.get('name')!r} pred={pred.get('name')!r} (sim={sim:.2f})")
            if not timing_ok:
                diffs.append(f"timing gt={gt.get('meal_timing')!r} pred={pred.get('meal_timing')!r}")
            if not dur_ok:
                diffs.append(f"duration gt={gt.get('duration_days')!r} pred={pred.get('duration_days')!r}")
            error_notes.append(f"field_mismatch({gt.get('name')}): {'; '.join(diffs)}")

    for gi in unmatched_gt:
        error_notes.append(f"missed_drug: {gt_meds[gi].get('name')}")
    for pi in unmatched_pred:
        error_notes.append(f"hallucinated_drug: {pred_meds[pi].get('name')}")

    strict_exact = (fn == 0 and fp == 0 and all_fields_exact)

    return {
        "id": sample_id,
        "tier": tier,
        "error": error,
        "cer": round(cer, 4) if cer is not None else None,
        "wer": round(wer, 4) if wer is not None else None,
        "tp": tp,
        "fp": fp,
        "fn": fn,
        "precision": round(precision, 4),
        "recall": round(recall, 4),
        "f1": round(f1, 4),
        "strict_exact_match": strict_exact,
        "matched_count": tp,
        "field_correct": field_correct,
        "high_risk_errors": high_risk_errors,
        "hallucinations": fp,
        "latency": {
            "ocr_ms": round(ocr_ms, 2),
            "llm_ms": round(llm_ms, 2),
            "total_ms": round(total_ms, 2),
        },
        "ground_truth_meds": gt_meds,
        "predicted_meds": pred_meds,
        "ocr_text": ocr_text,
        "error_notes": error_notes,
    }


def _percentile(values: List[float], pct: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = (len(ordered) - 1) * pct
    low = math.floor(idx)
    high = math.ceil(idx)
    if low == high:
        return ordered[low]
    return ordered[low] + (ordered[high] - ordered[low]) * (idx - low)


def _latency_summary(values: List[float]) -> Dict[str, float]:
    if not values:
        return {"mean_ms": 0.0, "p50_ms": 0.0, "p95_ms": 0.0}
    return {
        "mean_ms": round(sum(values) / len(values), 2),
        "p50_ms": round(_percentile(values, 0.50), 2),
        "p95_ms": round(_percentile(values, 0.95), 2),
    }


def aggregate_metrics(samples: List[Dict[str, Any]]) -> Dict[str, Any]:
    """Aggregate per-sample results into overall metrics."""
    n = len(samples)
    if n == 0:
        return {
            "samples": 0,
            "cer_mean": None,
            "wer_mean": None,
            "precision": 0.0,
            "recall": 0.0,
            "f1": 0.0,
            "strict_exact_match_rate": 0.0,
            "field_accuracy": {f: 0.0 for f in ("name", "dosage", "frequency", "timing", "duration")},
            "high_risk_field_error_rate": 0.0,
            "hallucination_rate": 0.0,
            "latency_total": _latency_summary([]),
            "latency_ocr": _latency_summary([]),
            "latency_llm": _latency_summary([]),
        }

    cers = [s["cer"] for s in samples if s.get("cer") is not None]
    wers = [s["wer"] for s in samples if s.get("wer") is not None]

    total_tp = sum(s["tp"] for s in samples)
    total_fp = sum(s["fp"] for s in samples)
    total_fn = sum(s["fn"] for s in samples)
    precision = total_tp / (total_tp + total_fp) if (total_tp + total_fp) > 0 else 0.0
    recall = total_tp / (total_tp + total_fn) if (total_tp + total_fn) > 0 else 0.0
    f1 = (2 * precision * recall / (precision + recall)) if (precision + recall) > 0 else 0.0

    strict_rate = sum(1 for s in samples if s.get("strict_exact_match")) / n

    fields = ("name", "dosage", "frequency", "timing", "duration")
    field_acc = {
        f: round(sum(s["field_correct"][f] for s in samples) / total_tp, 4) if total_tp > 0 else 0.0
        for f in fields
    }

    total_hr_errors = sum(s["high_risk_errors"] for s in samples)
    hr_error_rate = total_hr_errors / total_tp if total_tp > 0 else 0.0
    hallucination_rate = total_fp / n

    return {
        "samples": n,
        "tp": total_tp,
        "fp": total_fp,
        "fn": total_fn,
        "cer_mean": round(sum(cers) / len(cers), 4) if cers else None,
        "wer_mean": round(sum(wers) / len(wers), 4) if wers else None,
        "precision": round(precision, 4),
        "recall": round(recall, 4),
        "f1": round(f1, 4),
        "strict_exact_match_rate": round(strict_rate, 4),
        "field_accuracy": field_acc,
        "high_risk_field_error_rate": round(hr_error_rate, 4),
        "hallucination_rate": round(hallucination_rate, 4),
        "latency_total": _latency_summary([s["latency"]["total_ms"] for s in samples]),
        "latency_ocr": _latency_summary([s["latency"]["ocr_ms"] for s in samples]),
        "latency_llm": _latency_summary([s["latency"]["llm_ms"] for s in samples]),
    }
