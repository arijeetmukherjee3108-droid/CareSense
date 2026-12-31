"""CLI runner for CareSense's Phase 3 Skin Screening DullRazor Ablation Harness."""

from __future__ import annotations

import argparse
import csv
import json
import sys
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import cv2
import numpy as np
from PIL import Image

ABLATION_DIR = Path(__file__).resolve().parent
BACKEND_DIR = ABLATION_DIR.parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from benchmarks.skin_ablation.dullrazor import (  # noqa: E402
    DEFAULT_MAX_HAIR_RATIO,
    apply_hair_bandpass_gate,
    overlay_synthetic_hairs,
    remove_hair,
    remove_hair_conditional,
)
from benchmarks.skin_ablation.metrics import (  # noqa: E402
    LABEL_CLASSES,
    compute_classification_metrics,
    cosine_similarity_map,
    latency_summary,
    probability_l1_drift,
    render_ablation_markdown,
)

DEFAULT_RESULTS_DIR = ABLATION_DIR / "results"
DEFAULT_VISUALS_DIR = DEFAULT_RESULTS_DIR / "visuals"
LOCALIZATIONS = [
    "abdomen", "back", "chest", "ear", "face", "foot", "genital",
    "hand", "lower extremity", "neck", "scalp", "trunk", "unknown",
    "upper extremity",
]


def _build_metadata_vector(age: float = 51.86, sex: str = "unknown", localization: str = "unknown") -> np.ndarray:
    """Exact replica of src/routers/skin.py 17-dim metadata encoding."""
    meta = np.zeros((1, 17), dtype=np.float32)
    try:
        meta[0, 0] = (float(age) - 51.86) / 16.96
    except (ValueError, TypeError):
        meta[0, 0] = 0.0
    sex_l = (sex or "").strip().lower()
    if sex_l == "female":
        meta[0, 1] = 1.0
    elif sex_l == "male":
        meta[0, 2] = 1.0
    loc_l = (localization or "unknown").strip().lower()
    if loc_l in LOCALIZATIONS:
        idx = LOCALIZATIONS.index(loc_l)
        if 3 + idx < 17:
            meta[0, 3 + idx] = 1.0
    return meta


def _load_production_model(model_path: Optional[Path] = None) -> Tuple[Any, str]:
    import tensorflow as tf
    from src.routers.skin import get_model_path

    resolved = str(model_path) if model_path is not None else get_model_path()
    if not Path(resolved).exists():
        raise FileNotFoundError(
            f"Model weights not found at {resolved}. Pass --model-path to specify model_best.keras."
        )
    model = tf.keras.models.load_model(resolved)
    return model, resolved


def _predict_single(
    img_rgb: np.ndarray,
    metadata: np.ndarray,
    model: Any,
    with_gradcam: bool = False,
    cam_target_idx: Optional[int] = None,
) -> Tuple[np.ndarray, int, str, float, Optional[np.ndarray]]:
    """Run exact production preprocessing, inference, and optional pre-softmax Grad-CAM."""
    import tensorflow as tf
    from src.gradcam import make_gradcam_heatmap

    pil_img = Image.fromarray(img_rgb).resize((224, 224))
    arr = tf.keras.preprocessing.image.img_to_array(pil_img)
    arr = tf.expand_dims(arr, 0)
    arr = tf.keras.applications.efficientnet.preprocess_input(arr)
    meta_tensor = tf.convert_to_tensor(metadata, dtype=tf.float32)

    preds = model({"image_input": arr, "metadata_input": meta_tensor}, training=False).numpy()[0]
    preds_sum = float(np.sum(preds))
    if preds_sum < 0.9 or preds_sum > 1.1:
        ex = np.exp(preds - np.max(preds))
        preds = ex / np.sum(ex)

    pred_idx = int(np.argmax(preds))
    pred_label = LABEL_CLASSES[pred_idx]
    confidence = float(preds[pred_idx])

    heatmap: Optional[np.ndarray] = None
    if with_gradcam:
        target = int(cam_target_idx) if cam_target_idx is not None else pred_idx
        heatmap = make_gradcam_heatmap(arr, metadata, model, "top_activation", pred_index=target)

    return preds.astype(np.float32), pred_idx, pred_label, confidence, heatmap


def _save_visual_strip(
    out_path: Path,
    raw_rgb: np.ndarray,
    mask: np.ndarray,
    cleaned_rgb: np.ndarray,
    raw_cam: Optional[np.ndarray] = None,
    clean_cam: Optional[np.ndarray] = None,
) -> None:
    from src.gradcam import apply_gradcam_array

    size = (224, 224)
    raw_bgr = cv2.cvtColor(cv2.resize(raw_rgb, size), cv2.COLOR_RGB2BGR)
    clean_bgr = cv2.cvtColor(cv2.resize(cleaned_rgb, size), cv2.COLOR_RGB2BGR)
    mask_bgr = cv2.cvtColor(cv2.resize(mask, size, interpolation=cv2.INTER_NEAREST), cv2.COLOR_GRAY2BGR)

    panels: List[Tuple[str, np.ndarray]] = [
        ("Raw", raw_bgr),
        ("Hair Mask", mask_bgr),
        ("DullRazor", clean_bgr),
    ]
    if raw_cam is not None:
        panels.append(("Raw CAM", apply_gradcam_array(raw_bgr, raw_cam)))
    if clean_cam is not None:
        panels.append(("Clean CAM", apply_gradcam_array(clean_bgr, clean_cam)))

    labeled: List[np.ndarray] = []
    for title, panel in panels:
        canvas = panel.copy()
        cv2.rectangle(canvas, (0, 0), (size[0], 26), (28, 36, 30), thickness=-1)
        cv2.putText(canvas, title, (8, 18), cv2.FONT_HERSHEY_SIMPLEX, 0.55, (245, 248, 240), 1, cv2.LINE_AA)
        labeled.append(canvas)

    strip = np.hstack(labeled)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cv2.imwrite(str(out_path), strip)


def _generate_synthetic_lesions(count: int = 6, size: int = 224, seed: int = 42) -> List[Tuple[str, np.ndarray]]:
    """Generate deterministic skin-lesion-like RGB samples for offline stress testing."""
    rng = np.random.default_rng(seed)
    samples: List[Tuple[str, np.ndarray]] = []
    for idx in range(count):
        base_r = int(rng.integers(196, 228))
        base_g = int(rng.integers(156, 186))
        base_b = int(rng.integers(130, 158))
        img = np.full((size, size, 3), (base_r, base_g, base_b), dtype=np.uint8)

        # Gentle skin texture noise
        noise = rng.normal(0.0, 4.5, size=img.shape)
        img = np.clip(img.astype(np.float32) + noise, 0, 255).astype(np.uint8)

        # Soft pigmented lesion oval near center
        yy, xx = np.ogrid[:size, :size]
        cx = size * rng.uniform(0.42, 0.58)
        cy = size * rng.uniform(0.42, 0.58)
        rx = size * rng.uniform(0.14, 0.24)
        ry = size * rng.uniform(0.13, 0.23)
        dist = ((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2
        blob = np.exp(-np.clip(dist, 0.0, 6.0) * 1.15).astype(np.float32)

        lesion_color = np.array(
            [rng.integers(68, 128), rng.integers(42, 86), rng.integers(32, 68)],
            dtype=np.float32,
        )
        img_f = img.astype(np.float32) * (1.0 - 0.85 * blob[..., None]) + lesion_color * (0.85 * blob[..., None])
        img_out = np.clip(img_f, 0, 255).astype(np.uint8)
        samples.append((f"synth_lesion_{idx + 1:02d}", img_out))
    return samples


def _load_images_from_dir(image_dir: Path, limit: Optional[int]) -> List[Tuple[str, np.ndarray]]:
    paths = sorted(
        p for p in image_dir.iterdir() if p.is_file() and p.suffix.lower() in (".jpg", ".jpeg", ".png", ".webp")
    )
    if limit is not None and limit > 0:
        paths = paths[:limit]
    loaded: List[Tuple[str, np.ndarray]] = []
    for p in paths:
        with Image.open(p) as im:
            loaded.append((p.stem, np.array(im.convert("RGB"))))
    return loaded


def _find_ham_image(data_dir: Path, image_id: str) -> Optional[Path]:
    for ext in (".jpg", ".png", ".jpeg"):
        direct = data_dir / f"{image_id}{ext}"
        if direct.exists():
            return direct
    for sub in sorted(data_dir.iterdir()):
        if not sub.is_dir():
            continue
        for ext in (".jpg", ".png", ".jpeg"):
            cand = sub / f"{image_id}{ext}"
            if cand.exists():
                return cand
    return None


def _stratified_sample_rows(rows: List[Dict[str, str]], limit: Optional[int], seed: int) -> List[Dict[str, str]]:
    if limit is None or limit <= 0 or limit >= len(rows):
        return rows
    rng = np.random.default_rng(seed)
    by_class: Dict[str, List[Dict[str, str]]] = {}
    for row in rows:
        dx = row.get("dx", "unknown").strip().lower()
        by_class.setdefault(dx, []).append(row)
    for items in by_class.values():
        rng.shuffle(items)

    selected: List[Dict[str, str]] = []
    classes = sorted(by_class.keys())
    cursor = 0
    while len(selected) < limit:
        added_any = False
        for cls in classes:
            bucket = by_class[cls]
            if cursor < len(bucket) and len(selected) < limit:
                selected.append(bucket[cursor])
                added_any = True
        if not added_any:
            break
        cursor += 1
    return selected


def run_stress_test(
    image_dir: Optional[Path] = None,
    limit: Optional[int] = None,
    hair_threshold: float = 0.015,
    max_hair_ratio: float = DEFAULT_MAX_HAIR_RATIO,
    kernel_size: int = 11,
    blackhat_threshold: int = 28,
    model_path: Optional[Path] = None,
    save_visuals: bool = False,
    results_dir: Path = DEFAULT_RESULTS_DIR,
) -> Dict[str, Any]:
    model, resolved_model = _load_production_model(model_path)
    meta = _build_metadata_vector()

    if image_dir is not None:
        base_samples = _load_images_from_dir(image_dir, limit=limit)
    else:
        n = limit if (limit is not None and limit > 0) else 6
        base_samples = _generate_synthetic_lesions(count=n, size=224, seed=42)

    by_level: Dict[str, Dict[str, List[Dict[str, Any]]]] = {
        lvl: {
            "raw": [],
            "dullrazor_always": [],
            "dullrazor_conditional": [],
            "dullrazor_bandpass": [],
        }
        for lvl in ("none", "moderate", "heavy")
    }
    flip_examples: List[Dict[str, Any]] = []
    visuals_saved = 0

    for idx, (sample_id, clean_rgb) in enumerate(base_samples):
        ref_probs, ref_idx, ref_label, _, ref_cam = _predict_single(
            clean_rgb, meta, model, with_gradcam=True
        )
        assert ref_cam is not None

        for level in ("none", "moderate", "heavy"):
            seed = 1000 + idx * 17 + ("none", "moderate", "heavy").index(level)
            occluded_rgb = overlay_synthetic_hairs(clean_rgb, level=level, seed=seed)

            t0 = time.perf_counter()
            always_rgb, hair_ratio, mask = remove_hair(
                occluded_rgb,
                kernel_size=kernel_size,
                blackhat_threshold=blackhat_threshold,
                color_space="rgb",
            )
            always_ms = (time.perf_counter() - t0) * 1000.0

            t1 = time.perf_counter()
            cond_rgb, _, _, cond_applied = remove_hair_conditional(
                occluded_rgb,
                threshold=hair_threshold,
                kernel_size=kernel_size,
                blackhat_threshold=blackhat_threshold,
                color_space="rgb",
            )
            cond_ms = (time.perf_counter() - t1) * 1000.0

            t2 = time.perf_counter()
            bp_gate = apply_hair_bandpass_gate(
                occluded_rgb,
                min_ratio=hair_threshold,
                max_ratio=max_hair_ratio,
                kernel_size=kernel_size,
                blackhat_threshold=blackhat_threshold,
                color_space="rgb",
            )
            bp_ms = (time.perf_counter() - t2) * 1000.0

            variant_inputs = {
                "raw": (occluded_rgb, 0.0, False),
                "dullrazor_always": (always_rgb, always_ms, True),
                "dullrazor_conditional": (cond_rgb, cond_ms, cond_applied),
                "dullrazor_bandpass": (bp_gate.image, bp_ms, bp_gate.hair_removal_applied),
            }
            variant_preds: Dict[str, Tuple[str, float]] = {}
            variant_cams: Dict[str, np.ndarray] = {}

            for cond_name, (v_rgb, v_lat, applied) in variant_inputs.items():
                probs, p_idx, p_label, conf, cam = _predict_single(
                    v_rgb, meta, model, with_gradcam=True, cam_target_idx=ref_idx
                )
                assert cam is not None
                variant_preds[cond_name] = (p_label, conf)
                variant_cams[cond_name] = cam
                by_level[level][cond_name].append(
                    {
                        "top1_match": 1.0 if p_idx == ref_idx else 0.0,
                        "prob_l1_drift": probability_l1_drift(ref_probs, probs),
                        "gradcam_cosine": cosine_similarity_map(ref_cam, cam),
                        "hair_ratio": hair_ratio,
                        "applied": 1.0 if applied else 0.0,
                        "latency_ms": v_lat,
                    }
                )

            if any(variant_preds[c][0] != ref_label for c in variant_preds):
                flip_examples.append(
                    {
                        "image_id": sample_id,
                        "level": level,
                        "ref": ref_label,
                        "raw": variant_preds["raw"][0],
                        "raw_conf": round(variant_preds["raw"][1], 4),
                        "dullrazor_always": variant_preds["dullrazor_always"][0],
                        "always_conf": round(variant_preds["dullrazor_always"][1], 4),
                        "dullrazor_conditional": variant_preds["dullrazor_conditional"][0],
                        "cond_conf": round(variant_preds["dullrazor_conditional"][1], 4),
                        "dullrazor_bandpass": variant_preds["dullrazor_bandpass"][0],
                        "bp_conf": round(variant_preds["dullrazor_bandpass"][1], 4),
                    }
                )

            if save_visuals and level in ("moderate", "heavy") and visuals_saved < 6:
                _save_visual_strip(
                    DEFAULT_VISUALS_DIR / f"{sample_id}_{level}.png",
                    occluded_rgb,
                    mask,
                    always_rgb,
                    raw_cam=variant_cams["raw"],
                    clean_cam=variant_cams["dullrazor_always"],
                )
                visuals_saved += 1

        print(f"[{idx + 1}/{len(base_samples)}] {sample_id} (ref={ref_label})")

    summary_by_level: Dict[str, Dict[str, Any]] = {}
    for level, cond_map in by_level.items():
        summary_by_level[level] = {}
        for cond_name, items in cond_map.items():
            n = len(items)
            summary_by_level[level][cond_name] = {
                "samples": n,
                "top1_consistency": round(sum(x["top1_match"] for x in items) / n, 4) if n else 0.0,
                "prob_l1_drift_mean": round(sum(x["prob_l1_drift"] for x in items) / n, 4) if n else 0.0,
                "gradcam_cosine_mean": round(sum(x["gradcam_cosine"] for x in items) / n, 4) if n else 0.0,
                "hair_ratio_mean": round(sum(x["hair_ratio"] for x in items) / n, 4) if n else 0.0,
                "applied_rate": round(sum(x["applied"] for x in items) / n, 4) if n else 0.0,
                "dullrazor_latency": latency_summary([x["latency_ms"] for x in items]),
            }

    report = {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "mode": "stress-test",
        "model_path": resolved_model,
        "hair_threshold": hair_threshold,
        "max_hair_ratio": max_hair_ratio,
        "kernel_size": kernel_size,
        "blackhat_threshold": blackhat_threshold,
        "samples_per_level": len(base_samples),
        "by_level": summary_by_level,
        "flip_examples": flip_examples,
    }
    results_dir.mkdir(parents=True, exist_ok=True)
    (results_dir / "latest_ablation.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    (results_dir / "ABLATION_REPORT.md").write_text(render_ablation_markdown(report), encoding="utf-8")
    return report


def run_dataset_ablation(
    data_dir: Path,
    metadata_csv: Path,
    limit: Optional[int] = None,
    seed: int = 42,
    hair_threshold: float = 0.015,
    max_hair_ratio: float = DEFAULT_MAX_HAIR_RATIO,
    bucket_threshold: float = 0.015,
    kernel_size: int = 11,
    blackhat_threshold: int = 28,
    model_path: Optional[Path] = None,
    save_visuals: bool = False,
    results_dir: Path = DEFAULT_RESULTS_DIR,
) -> Dict[str, Any]:
    if not metadata_csv.exists():
        raise FileNotFoundError(f"Metadata CSV not found: {metadata_csv}")
    if not data_dir.exists():
        raise FileNotFoundError(f"Image directory not found: {data_dir}")

    with metadata_csv.open("r", encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    rows = [r for r in rows if r.get("image_id") and r.get("dx", "").strip().lower() in LABEL_CLASSES]
    rows = _stratified_sample_rows(rows, limit=limit, seed=seed)

    model, resolved_model = _load_production_model(model_path)

    records: List[Dict[str, Any]] = []
    visuals_saved = 0
    for idx, row in enumerate(rows):
        image_id = row["image_id"].strip()
        label = row["dx"].strip().lower()
        img_path = _find_ham_image(data_dir, image_id)
        if img_path is None:
            continue

        with Image.open(img_path) as im:
            rgb = np.array(im.convert("RGB"))
        age_raw = row.get("age") or "51.86"
        meta = _build_metadata_vector(
            age=float(age_raw) if str(age_raw).strip() else 51.86,
            sex=row.get("sex", "unknown"),
            localization=row.get("localization", "unknown"),
        )

        t0 = time.perf_counter()
        always_rgb, hair_ratio, mask = remove_hair(
            rgb,
            kernel_size=kernel_size,
            blackhat_threshold=blackhat_threshold,
            color_space="rgb",
        )
        always_ms = (time.perf_counter() - t0) * 1000.0

        t1 = time.perf_counter()
        cond_rgb, _, _, _ = remove_hair_conditional(
            rgb,
            threshold=hair_threshold,
            kernel_size=kernel_size,
            blackhat_threshold=blackhat_threshold,
            color_space="rgb",
        )
        cond_ms = (time.perf_counter() - t1) * 1000.0

        t2 = time.perf_counter()
        bp_gate = apply_hair_bandpass_gate(
            rgb,
            min_ratio=hair_threshold,
            max_ratio=max_hair_ratio,
            kernel_size=kernel_size,
            blackhat_threshold=blackhat_threshold,
            color_space="rgb",
        )
        bp_ms = (time.perf_counter() - t2) * 1000.0

        _, _, raw_label, raw_conf, raw_cam = _predict_single(rgb, meta, model, with_gradcam=save_visuals and visuals_saved < 6)
        _, _, alw_label, alw_conf, alw_cam = _predict_single(always_rgb, meta, model, with_gradcam=save_visuals and visuals_saved < 6)
        _, _, cnd_label, cnd_conf, _ = _predict_single(cond_rgb, meta, model, with_gradcam=False)
        _, _, bp_label, bp_conf, _ = _predict_single(bp_gate.image, meta, model, with_gradcam=False)

        records.append(
            {
                "image_id": image_id,
                "label": label,
                "hair_ratio": hair_ratio,
                "raw": raw_label,
                "raw_conf": raw_conf,
                "dullrazor_always": alw_label,
                "always_conf": alw_conf,
                "always_ms": always_ms,
                "dullrazor_conditional": cnd_label,
                "cond_conf": cnd_conf,
                "cond_ms": cond_ms,
                "dullrazor_bandpass": bp_label,
                "bp_conf": bp_conf,
                "bp_ms": bp_ms,
            }
        )

        if save_visuals and visuals_saved < 6 and (raw_label != alw_label or hair_ratio >= bucket_threshold):
            _save_visual_strip(
                DEFAULT_VISUALS_DIR / f"{image_id}_{label}.png",
                rgb,
                mask,
                always_rgb,
                raw_cam=raw_cam,
                clean_cam=alw_cam,
            )
            visuals_saved += 1

        if (idx + 1) % 25 == 0 or idx == len(rows) - 1:
            print(f"[{idx + 1}/{len(rows)}] processed {image_id} (hair={hair_ratio:.4f})")

    def _summarize(subset: List[Dict[str, Any]]) -> Dict[str, Any]:
        y_true = [r["label"] for r in subset]
        raw_preds = [r["raw"] for r in subset]
        return {
            "raw": compute_classification_metrics(
                y_true, raw_preds, [r["raw_conf"] for r in subset], raw_preds=raw_preds
            ),
            "dullrazor_always": compute_classification_metrics(
                y_true,
                [r["dullrazor_always"] for r in subset],
                [r["always_conf"] for r in subset],
                raw_preds=raw_preds,
                dullrazor_latencies_ms=[r["always_ms"] for r in subset],
            ),
            "dullrazor_conditional": compute_classification_metrics(
                y_true,
                [r["dullrazor_conditional"] for r in subset],
                [r["cond_conf"] for r in subset],
                raw_preds=raw_preds,
                dullrazor_latencies_ms=[r["cond_ms"] for r in subset],
            ),
            "dullrazor_bandpass": compute_classification_metrics(
                y_true,
                [r["dullrazor_bandpass"] for r in subset],
                [r["bp_conf"] for r in subset],
                raw_preds=raw_preds,
                dullrazor_latencies_ms=[r["bp_ms"] for r in subset],
            ),
        }

    low_hair = [r for r in records if r["hair_ratio"] < bucket_threshold]
    high_hair = [r for r in records if r["hair_ratio"] >= bucket_threshold]
    flip_examples = [
        {
            "image_id": r["image_id"],
            "label": r["label"],
            "hair_ratio": round(r["hair_ratio"], 4),
            "raw": r["raw"],
            "raw_conf": round(r["raw_conf"], 4),
            "dullrazor_always": r["dullrazor_always"],
            "always_conf": round(r["always_conf"], 4),
            "dullrazor_conditional": r["dullrazor_conditional"],
            "cond_conf": round(r["cond_conf"], 4),
            "dullrazor_bandpass": r["dullrazor_bandpass"],
            "bp_conf": round(r["bp_conf"], 4),
        }
        for r in records
        if r["raw"] != r["dullrazor_always"]
        or r["raw"] != r["dullrazor_conditional"]
        or r["raw"] != r["dullrazor_bandpass"]
    ]

    report = {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "mode": "dataset",
        "model_path": resolved_model,
        "hair_threshold": hair_threshold,
        "max_hair_ratio": max_hair_ratio,
        "bucket_threshold": bucket_threshold,
        "kernel_size": kernel_size,
        "blackhat_threshold": blackhat_threshold,
        "overall": _summarize(records),
        "buckets": {
            "low_hair": _summarize(low_hair),
            "high_hair": _summarize(high_hair),
        },
        "flip_examples": flip_examples,
    }
    results_dir.mkdir(parents=True, exist_ok=True)
    (results_dir / "latest_ablation.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    (results_dir / "ABLATION_REPORT.md").write_text(render_ablation_markdown(report), encoding="utf-8")
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description="CareSense DullRazor Hair-Removal Ablation Harness")
    parser.add_argument("--mode", choices=("stress-test", "dataset"), default="stress-test")
    parser.add_argument("--image-dir", type=Path, default=None, help="Optional base images dir for stress-test")
    parser.add_argument("--data-dir", type=Path, default=None, help="HAM10000 image directory for dataset mode")
    parser.add_argument("--metadata-csv", type=Path, default=None, help="HAM10000_metadata.csv path")
    parser.add_argument("--model-path", type=Path, default=None, help="Optional path to model_best.keras")
    parser.add_argument("--limit", type=int, default=None)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--hair-threshold", type=float, default=0.015)
    parser.add_argument("--max-hair-ratio", type=float, default=DEFAULT_MAX_HAIR_RATIO)
    parser.add_argument("--bucket-threshold", type=float, default=0.015)
    parser.add_argument("--kernel-size", type=int, default=11)
    parser.add_argument("--blackhat-threshold", type=int, default=28)
    parser.add_argument("--save-visuals", action="store_true")
    args = parser.parse_args()

    if args.mode == "dataset":
        if args.data_dir is None or args.metadata_csv is None:
            parser.error("--mode dataset requires both --data-dir and --metadata-csv.")
        run_dataset_ablation(
            data_dir=args.data_dir,
            metadata_csv=args.metadata_csv,
            limit=args.limit,
            seed=args.seed,
            hair_threshold=args.hair_threshold,
            max_hair_ratio=args.max_hair_ratio,
            bucket_threshold=args.bucket_threshold,
            kernel_size=args.kernel_size,
            blackhat_threshold=args.blackhat_threshold,
            model_path=args.model_path,
            save_visuals=args.save_visuals,
        )
    else:
        run_stress_test(
            image_dir=args.image_dir,
            limit=args.limit,
            hair_threshold=args.hair_threshold,
            max_hair_ratio=args.max_hair_ratio,
            kernel_size=args.kernel_size,
            blackhat_threshold=args.blackhat_threshold,
            model_path=args.model_path,
            save_visuals=args.save_visuals,
        )

    print(f"\nReport saved to {DEFAULT_RESULTS_DIR / 'ABLATION_REPORT.md'}")


if __name__ == "__main__":
    main()
