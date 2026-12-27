import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

os.environ.setdefault("KERAS_HOME", os.path.join(os.path.dirname(__file__), ".keras_tmp"))

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from eval.benchmark import (  # noqa: E402
    normalize_dosage,
    normalize_dose_value,
    normalize_slot_doses,
    run_pipeline_with_cache,
    score_pipeline_outputs,
)
from eval.generate_dataset import generate_split  # noqa: E402
from eval.pipelines import _flat_to_medication_records  # noqa: E402
from src.schemas import MedicationRecord  # noqa: E402


class TestEvalHarness(unittest.TestCase):
    def test_generator_creates_valid_images_and_schema_compliant_gt(self):
        with tempfile.TemporaryDirectory() as tmp:
            split_dir = Path(tmp) / "digital_synthetic"
            payload = generate_split(
                split_dir=split_dir,
                count=5,
                seed=123,
                id_prefix="test",
                add_artifacts_to_half=True,
                with_border_and_id=True,
                save_pdf=True,
            )
            self.assertEqual(payload["count"], 5)
            self.assertTrue((split_dir / "ground_truth.json").exists())
            self.assertTrue((split_dir / "print_sheet.pdf").exists())

            for sample in payload["samples"]:
                img_path = split_dir / sample["image_file"]
                self.assertTrue(img_path.exists())
                self.assertGreater(img_path.stat().st_size, 0)
                for med in sample["medications"]:
                    validated = MedicationRecord.model_validate(med)
                    if validated.schedule_type != "daily":
                        self.assertEqual(validated.slot_doses, {})
                    if validated.schedule_type == "as_needed":
                        self.assertIsNone(validated.duration_days)

    def test_scorer_normalization_and_safety_metrics(self):
        self.assertEqual(normalize_dosage("500 mg"), normalize_dosage("500mg"))
        self.assertEqual(normalize_dosage(None), None)
        self.assertEqual(normalize_dose_value("1/2"), "0.5")
        self.assertEqual(
            normalize_slot_doses({"morning": "1/2", "night": "1.0"}),
            {"morning": "0.5", "night": "1"},
        )

        samples = [
            {
                "sample_id": "s1",
                "medications": [
                    {
                        "name": "Paracetamol",
                        "dosage": "500 mg",
                        "schedule_type": "daily",
                        "slot_doses": {"morning": "1/2", "night": "1"},
                        "meal_timing": "after_meal",
                        "duration_days": None,
                        "unclear_fields": ["duration_days"],
                    },
                    {
                        "name": "Cetirizine",
                        "dosage": "10 mg",
                        "schedule_type": "as_needed",
                        "slot_doses": {},
                        "meal_timing": "any",
                        "duration_days": None,
                        "unclear_fields": [],
                    },
                ],
            }
        ]
        cached = {
            "s1": {
                "sample_id": "s1",
                "latency_ms": 120.0,
                "error": None,
                "medicines": [
                    {
                        "name": "Paracetamol",
                        "dosage": "500mg",
                        "schedule_type": "daily",
                        "slot_doses": {"morning": "0.5", "night": "1"},
                        "meal_timing": "after_meal",
                        "duration_days": None,
                        "unclear_fields": ["duration_days"],
                    },
                    {
                        "name": "Cetirizine",
                        "dosage": "10mg",
                        "schedule_type": "as_needed",
                        "slot_doses": {},
                        "meal_timing": "any",
                        "duration_days": None,
                        "unclear_fields": [],
                    },
                ],
            }
        }
        metrics = score_pipeline_outputs(samples, cached)
        self.assertEqual(metrics["med_f1"], 1.0)
        self.assertEqual(metrics["full_exact_match_rate"], 1.0)
        self.assertEqual(metrics["sos_zero_alarm_accuracy"], 1.0)
        self.assertEqual(metrics["unclear_flag_f1"], 1.0)

    def test_cache_resume_skips_completed_samples(self):
        with tempfile.TemporaryDirectory() as tmp:
            split_dir = Path(tmp) / "split"
            (split_dir / "images").mkdir(parents=True)
            img1 = split_dir / "images" / "a.png"
            img2 = split_dir / "images" / "b.png"
            img1.write_bytes(b"fake1")
            img2.write_bytes(b"fake2")

            cache_path = Path(tmp) / "cache.jsonl"
            # Pre-seed sample "a" in cache
            cache_path.write_text(
                json.dumps({
                    "sample_id": "a",
                    "pipeline": "A",
                    "name": "mock",
                    "medicines": [],
                    "latency_ms": 10.0,
                    "error": None,
                }) + "\n",
                encoding="utf-8",
            )

            called_ids = []

            def fake_runner(p: Path):
                called_ids.append(p.stem)
                return {
                    "pipeline": "A",
                    "name": "mock",
                    "medicines": [],
                    "raw_output": "",
                    "latency_ms": 15.0,
                    "error": None,
                }

            samples = [
                {"sample_id": "a", "image_file": "images/a.png"},
                {"sample_id": "b", "image_file": "images/b.png"},
            ]
            result = run_pipeline_with_cache(
                pipeline_key="A",
                pipeline_name="mock",
                runner=fake_runner,
                samples=samples,
                split_dir=split_dir,
                cache_path=cache_path,
                delay_seconds=0.0,
                force=False,
            )
            self.assertEqual(called_ids, ["b"])
            self.assertEqual(set(result.keys()), {"a", "b"})

    def test_post_normalizer_strips_prefix_strength_and_normalizes_fractions(self):
        payload = {
            "medicines": [
                {
                    "name": "Tab. Paracetamol 500 mg",
                    "dosage": None,
                    "frequency_raw": "1/2-0-1",
                    "schedule_type": "daily",
                    "morning_dose": "1/2",
                    "afternoon_dose": "0",
                    "evening_dose": None,
                    "night_dose": "1.0",
                    "meal_timing": "after_meal",
                    "duration_days": None,
                    "unclear_fields": [],
                }
            ]
        }
        recs = _flat_to_medication_records(payload)
        self.assertEqual(len(recs), 1)
        med = recs[0]
        self.assertEqual(med["name"], "Paracetamol")
        self.assertEqual(med["dosage"], "500 mg")
        self.assertEqual(med["slot_doses"], {"morning": "0.5", "night": "1"})
        self.assertIn("duration_days", med["unclear_fields"])
        self.assertNotIn("dosage", med["unclear_fields"])

    def test_post_normalizer_handles_strength_in_slot_dose(self):
        payload = {
            "medicines": [
                {
                    "name": "Cap. Rantac",
                    "dosage": "150 mg",
                    "frequency_raw": "BD",
                    "schedule_type": "daily",
                    "morning_dose": "150mg",
                    "afternoon_dose": None,
                    "evening_dose": None,
                    "night_dose": "150mg",
                    "meal_timing": "before_meal",
                    "duration_days": 5,
                    "unclear_fields": [],
                }
            ]
        }
        recs = _flat_to_medication_records(payload)
        med = recs[0]
        self.assertEqual(med["name"], "Rantac")
        self.assertEqual(med["slot_doses"], {"morning": "1", "night": "1"})

    def test_post_normalizer_clears_non_daily_slots_and_flags_unclear(self):
        payload = {
            "medicines": [
                {
                    "name": "Cetirizine",
                    "dosage": "10 mg",
                    "frequency_raw": "SOS",
                    "schedule_type": "as_needed",
                    "morning_dose": "1",
                    "night_dose": "1",
                    "meal_timing": "any",
                    "duration_days": 5,
                    "unclear_fields": [],
                },
                {
                    "name": "Capsule Mystery",
                    "dosage": None,
                    "frequency_raw": "once weekly",
                    "schedule_type": "unsupported_cadence",
                    "morning_dose": "1",
                    "meal_timing": "any",
                    "duration_days": None,
                    "unclear_fields": [],
                },
            ]
        }
        recs = _flat_to_medication_records(payload)
        sos, unsup = recs[0], recs[1]
        self.assertEqual(sos["slot_doses"], {})
        self.assertIsNone(sos["duration_days"])
        self.assertNotIn("duration_days", sos["unclear_fields"])
        self.assertEqual(unsup["name"], "Mystery")
        self.assertEqual(unsup["slot_doses"], {})
        self.assertIn("dosage", unsup["unclear_fields"])
        self.assertIn("schedule", unsup["unclear_fields"])


if __name__ == "__main__":
    unittest.main()
