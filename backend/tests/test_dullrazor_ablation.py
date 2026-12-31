import os
import sys
import unittest

import cv2
import numpy as np

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from benchmarks.skin_ablation.dullrazor import (  # noqa: E402
    HEAVY_OCCLUSION_WARNING,
    apply_hair_bandpass_gate,
    overlay_synthetic_hairs,
    remove_hair,
    remove_hair_conditional,
)
from src.services import hair_removal as prod_hair_removal  # noqa: E402
from benchmarks.skin_ablation.metrics import (  # noqa: E402
    compute_classification_metrics,
    cosine_similarity_map,
    probability_l1_drift,
    render_ablation_markdown,
)


def _make_clean_skin_image(size: int = 224) -> np.ndarray:
    img = np.full((size, size, 3), (210, 175, 148), dtype=np.uint8)
    cv2.ellipse(img, (size // 2, size // 2), (42, 36), 0, 0, 360, (105, 68, 52), -1)
    return img


class TestDullRazorAblation(unittest.TestCase):
    def test_remove_hair_detects_dark_hair_and_reduces_contrast(self):
        base = _make_clean_skin_image()
        hairy = base.copy()
        cv2.line(hairy, (20, 40), (200, 190), (15, 15, 15), thickness=2, lineType=cv2.LINE_AA)
        cv2.line(hairy, (190, 30), (40, 205), (18, 18, 18), thickness=2, lineType=cv2.LINE_AA)

        cleaned, hair_ratio, mask = remove_hair(hairy, color_space="rgb")
        self.assertEqual(cleaned.shape, hairy.shape)
        self.assertEqual(cleaned.dtype, hairy.dtype)
        self.assertGreater(hair_ratio, 0.0)
        self.assertGreater(np.count_nonzero(mask), 0)

        # Inpainting should brighten dark hair pixels back toward surrounding skin
        hairy_gray = cv2.cvtColor(hairy, cv2.COLOR_RGB2GRAY)
        clean_gray = cv2.cvtColor(cleaned, cv2.COLOR_RGB2GRAY)
        mask_bool = mask > 0
        self.assertGreater(float(clean_gray[mask_bool].mean()), float(hairy_gray[mask_bool].mean()) + 10.0)

    def test_remove_hair_conditional_skips_when_below_threshold(self):
        clean = _make_clean_skin_image()
        out, hair_ratio, _, applied = remove_hair_conditional(
            clean, threshold=0.015, color_space="rgb"
        )
        self.assertFalse(applied)
        self.assertLess(hair_ratio, 0.015)
        self.assertTrue(np.array_equal(out, clean))

    def test_calibrated_defaults_skip_hairless_textured_lesion(self):
        from benchmarks.skin_ablation.run_ablation import _generate_synthetic_lesions

        for sample_id, lesion in _generate_synthetic_lesions(count=6, size=224, seed=42):
            out, hair_ratio, _, applied = remove_hair_conditional(
                lesion, threshold=0.015, color_space="rgb"
            )
            self.assertLess(hair_ratio, 0.015, msg=f"{sample_id} false hair_ratio={hair_ratio:.4f}")
            self.assertFalse(applied, msg=f"{sample_id} should skip inpainting")
            self.assertTrue(np.array_equal(out, lesion), msg=f"{sample_id} modified when skipped")

    def test_bandpass_gate_all_three_zones_and_single_source_of_truth(self):
        # Single source of truth check
        self.assertIs(apply_hair_bandpass_gate, prod_hair_removal.apply_hair_bandpass_gate)
        self.assertIs(remove_hair, prod_hair_removal.remove_hair)

        clean = _make_clean_skin_image()
        moderate = overlay_synthetic_hairs(clean, level="moderate", seed=12)
        heavy = overlay_synthetic_hairs(clean, level="heavy", seed=12)

        # Zone 1: clean (< 0.015) -> skipped, untouched, no warning
        r_clean = apply_hair_bandpass_gate(clean, color_space="rgb")
        self.assertEqual(r_clean.occlusion_zone, "clean")
        self.assertFalse(r_clean.hair_removal_applied)
        self.assertIsNone(r_clean.quality_warning)
        self.assertLess(r_clean.hair_ratio, 0.015)
        self.assertTrue(np.array_equal(r_clean.image, clean))

        # Zone 2: moderate (0.015..0.15) -> applied, no warning
        r_mod = apply_hair_bandpass_gate(moderate, color_space="rgb")
        self.assertEqual(r_mod.occlusion_zone, "moderate")
        self.assertTrue(r_mod.hair_removal_applied)
        self.assertIsNone(r_mod.quality_warning)
        self.assertGreaterEqual(r_mod.hair_ratio, 0.015)
        self.assertLessEqual(r_mod.hair_ratio, 0.15)
        self.assertFalse(np.array_equal(r_mod.image, moderate))

        # Zone 3: heavy_occlusion (> 0.15) -> skipped, untouched, warning populated
        r_heavy = apply_hair_bandpass_gate(heavy, color_space="rgb")
        self.assertEqual(r_heavy.occlusion_zone, "heavy_occlusion")
        self.assertFalse(r_heavy.hair_removal_applied)
        self.assertEqual(r_heavy.quality_warning, HEAVY_OCCLUSION_WARNING)
        self.assertGreater(r_heavy.hair_ratio, 0.15)
        self.assertTrue(np.array_equal(r_heavy.image, heavy))

    def test_overlay_synthetic_hairs_scales_with_occlusion_level(self):
        clean = _make_clean_skin_image()
        none_img = overlay_synthetic_hairs(clean, level="none", seed=7)
        mod_img = overlay_synthetic_hairs(clean, level="moderate", seed=7)
        heavy_img = overlay_synthetic_hairs(clean, level="heavy", seed=7)

        self.assertTrue(np.array_equal(none_img, clean))
        _, r_mod, _ = remove_hair(mod_img, color_space="rgb")
        _, r_heavy, _ = remove_hair(heavy_img, color_space="rgb")
        self.assertGreater(r_mod, 0.0)
        self.assertGreater(r_heavy, r_mod)

    def test_metrics_aggregation_and_markdown_rendering(self):
        y_true = ["mel", "mel", "nv", "bcc", "nv"]
        raw_pred = ["mel", "nv", "nv", "bcc", "nv"]
        alw_pred = ["mel", "mel", "bkl", "bcc", "nv"]
        confs = [0.9, 0.7, 0.6, 0.8, 0.95]

        m_raw = compute_classification_metrics(y_true, raw_pred, confs, raw_preds=raw_pred)
        m_alw = compute_classification_metrics(
            y_true, alw_pred, confs, raw_preds=raw_pred, dullrazor_latencies_ms=[4.0, 5.0, 6.0, 4.5, 5.5]
        )

        self.assertAlmostEqual(m_raw["accuracy"], 0.8, places=4)
        self.assertAlmostEqual(m_raw["high_risk_recall"], 2 / 3, places=4)
        self.assertAlmostEqual(m_alw["high_risk_recall"], 1.0, places=4)
        self.assertAlmostEqual(m_alw["flip_rate_vs_raw"], 0.4, places=4)

        self.assertAlmostEqual(cosine_similarity_map(np.array([1.0, 2.0]), np.array([2.0, 4.0])), 1.0, places=4)
        self.assertAlmostEqual(cosine_similarity_map(np.zeros(4), np.zeros(4)), 1.0, places=4)
        self.assertAlmostEqual(cosine_similarity_map(np.zeros(4), np.ones(4)), 0.0, places=4)
        self.assertAlmostEqual(probability_l1_drift([0.8, 0.2], [0.5, 0.5]), 0.6, places=4)

        md_dataset = render_ablation_markdown(
            {
                "generated_at": "2026-12-29T00:00:00+00:00",
                "mode": "dataset",
                "model_path": "model_best.keras",
                "hair_threshold": 0.015,
                "overall": {"raw": m_raw, "dullrazor_always": m_alw, "dullrazor_conditional": m_alw},
                "buckets": {"low_hair": {"raw": m_raw}, "high_hair": {"raw": m_alw}},
                "flip_examples": [],
            }
        )
        self.assertIn("Malignant Recall", md_dataset)
        self.assertIn("High-Hair Bucket", md_dataset)

        md_stress = render_ablation_markdown(
            {
                "generated_at": "2026-12-29T00:00:00+00:00",
                "mode": "stress-test",
                "model_path": "model_best.keras",
                "hair_threshold": 0.015,
                "by_level": {
                    "none": {
                        "raw": {
                            "samples": 2,
                            "top1_consistency": 1.0,
                            "prob_l1_drift_mean": 0.0,
                            "gradcam_cosine_mean": 1.0,
                            "hair_ratio_mean": 0.0,
                            "applied_rate": 0.0,
                            "dullrazor_latency": {"mean_ms": 0.0, "p50_ms": 0.0, "p95_ms": 0.0},
                        }
                    }
                },
                "flip_examples": [],
            }
        )
        self.assertIn("Grad-CAM Cosine Sim", md_stress)


if __name__ == "__main__":
    unittest.main()
