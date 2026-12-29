import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

from PIL import Image

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from benchmarks.prescription_eval.generate_dataset import generate_dataset  # noqa: E402
from benchmarks.prescription_eval.metrics import (  # noqa: E402
    aggregate_metrics,
    compute_cer,
    compute_wer,
    drug_name_similarity,
    score_sample,
)
from benchmarks.prescription_eval.run_benchmark import render_markdown_report  # noqa: E402


class TestPrescriptionBenchmark(unittest.TestCase):
    def test_cer_and_wer_math(self):
        self.assertEqual(compute_cer("Paracetamol 500 mg", "paracetamol 500 mg"), 0.0)
        self.assertEqual(compute_wer("Tab Paracetamol 500 mg", "Tab  Paracetamol 500 mg"), 0.0)
        # 1 substitution in 4 chars = 0.25
        self.assertAlmostEqual(compute_cer("abcd", "abxd"), 0.25, places=4)
        # 1 substitution in 4 words = 0.25
        self.assertAlmostEqual(compute_wer("one two three four", "one two X four"), 0.25, places=4)
        # Empty reference edge case
        self.assertEqual(compute_cer("", ""), 0.0)
        self.assertEqual(compute_cer("", "abc"), 1.0)

    def test_fuzzy_drug_matching_and_precision_recall_f1(self):
        self.assertGreaterEqual(drug_name_similarity("Dolo-650", "Dolo 650"), 0.80)
        self.assertGreaterEqual(drug_name_similarity("Tab. Cetirizine", "Cetirizine"), 0.99)

        gt = [
            {
                "name": "Dolo-650",
                "dosage": "650 mg",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1", "night": "1"},
                "meal_timing": "after_meal",
                "duration_days": 5,
            },
            {
                "name": "Cetirizine",
                "dosage": "10 mg",
                "schedule_type": "daily",
                "slot_doses": {"night": "1"},
                "meal_timing": "any",
                "duration_days": 7,
            },
        ]
        pred = [
            # Matched with punctuation difference, exact dosage & freq
            {
                "name": "Dolo 650",
                "dosage": "650mg",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1", "night": "1"},
                "meal_timing": "after_meal",
                "duration_days": 5,
            },
            # Matched but HIGH-RISK dosage error (5 mg vs 10 mg)
            {
                "name": "Cetirizine",
                "dosage": "5 mg",
                "schedule_type": "daily",
                "slot_doses": {"night": "1"},
                "meal_timing": "any",
                "duration_days": 7,
            },
            # Hallucinated extra drug (FP)
            {
                "name": "Aspirin",
                "dosage": "75 mg",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1"},
                "meal_timing": "after_meal",
                "duration_days": 30,
            },
        ]

        scored = score_sample(
            sample_id="s1",
            tier="clean",
            gt_raw_text="Dolo-650 Cetirizine",
            gt_meds=gt,
            pred_meds=pred,
            ocr_text="Dolo-650 Cetirizine",
            ocr_ms=50.0,
            llm_ms=100.0,
            total_ms=150.0,
        )
        self.assertEqual(scored["tp"], 2)
        self.assertEqual(scored["fp"], 1)
        self.assertEqual(scored["fn"], 0)
        self.assertAlmostEqual(scored["precision"], 2 / 3, places=3)
        self.assertAlmostEqual(scored["recall"], 1.0, places=3)
        self.assertAlmostEqual(scored["f1"], 0.8, places=3)
        self.assertEqual(scored["high_risk_errors"], 1)
        self.assertEqual(scored["hallucinations"], 1)
        self.assertFalse(scored["strict_exact_match"])

        agg = aggregate_metrics([scored])
        self.assertAlmostEqual(agg["high_risk_field_error_rate"], 0.5, places=3)
        self.assertAlmostEqual(agg["hallucination_rate"], 1.0, places=3)
        self.assertAlmostEqual(agg["field_accuracy"]["dosage"], 0.5, places=3)
        self.assertAlmostEqual(agg["field_accuracy"]["frequency"], 1.0, places=3)

        md = render_markdown_report(
            {
                "generated_at": "2026-12-29T00:00:00+00:00",
                "mode": "ocr-only",
                "tier": "all",
                "overall": agg,
                "by_tier": {"clean": agg},
                "samples": [scored],
            }
        )
        self.assertIn("High-Risk Field Error Rate", md)
        self.assertIn("Hallucination Rate", md)
        self.assertIn("Top Failure Modes", md)

    def test_generate_dataset_creates_15_valid_images_and_manifest(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            out_dir = Path(tmpdir)
            manifest = generate_dataset(out_dir=out_dir, seed=42)
            self.assertEqual(manifest["count"], 15)
            self.assertTrue((out_dir / "ground_truth.json").exists())

            loaded = json.loads((out_dir / "ground_truth.json").read_text(encoding="utf-8"))
            tier_counts = {"clean": 0, "degraded": 0, "edge_cases": 0}
            for sample in loaded["samples"]:
                tier_counts[sample["tier"]] += 1
                img_path = out_dir / sample["image"]
                self.assertTrue(img_path.exists(), msg=f"Missing {img_path}")
                with Image.open(img_path) as img:
                    self.assertGreater(img.width, 200)
                    self.assertGreater(img.height, 200)
                self.assertTrue(sample["raw_text"].strip())
                self.assertGreaterEqual(len(sample["medications"]), 2)
                for med in sample["medications"]:
                    self.assertIn("name", med)
                    self.assertIn("schedule_type", med)
                    self.assertIn("slot_doses", med)
                    self.assertIn("meal_timing", med)
                    self.assertIn("duration_days", med)

            self.assertEqual(tier_counts, {"clean": 5, "degraded": 5, "edge_cases": 5})


if __name__ == "__main__":
    unittest.main()
