import ast
import io
import json
import os
import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from PIL import Image

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from src.schemas import MedicationRecord  # noqa: E402
from src.services.extraction import (  # noqa: E402
    ExtractionInputError,
    _backfill_from_ocr,
    extract_medications_from_image,
    flat_to_medication_records,
    infer_dosage_from_brand_name,
    normalize_duration_days,
    prepare_image_for_vision,
)


def _make_jpeg_bytes(width: int = 800, height: int = 600) -> bytes:
    img = Image.new("RGB", (width, height), color=(250, 250, 250))
    buf = io.BytesIO()
    img.save(buf, format="JPEG")
    return buf.getvalue()


def _mock_response(status_code: int, body: dict) -> MagicMock:
    resp = MagicMock()
    resp.status_code = status_code
    resp.json.return_value = body
    resp.text = json.dumps(body)
    return resp


class TestExtractionService(unittest.TestCase):
    def test_no_top_level_tesseract_import(self):
        service_path = Path(BACKEND_DIR) / "src" / "services" / "extraction.py"
        tree = ast.parse(service_path.read_text(encoding="utf-8"))
        top_level_imports = set()
        for node in tree.body:
            if isinstance(node, ast.Import):
                for alias in node.names:
                    top_level_imports.add(alias.name.split(".")[0])
            elif isinstance(node, ast.ImportFrom) and node.module:
                top_level_imports.add(node.module.split(".")[0])
        self.assertNotIn("pytesseract", top_level_imports)

    @patch("src.services.extraction._run_ocr_parse")
    def test_ocr_backfill_rescues_missing_dosage_duration_and_dropped_bd_slot(self, mock_ocr: MagicMock):
        vision_meds = [
            MedicationRecord(
                name="Paracetamol",
                dosage=None,
                frequency_raw="1-0-1",
                schedule_type="daily",
                slot_doses={"morning": "1"},  # Dropped night slot
                meal_timing="after_meal",
                duration_days=None,
                unclear_fields=["dosage", "duration_days"],
            ),
            MedicationRecord(
                name="Azithromycin",
                dosage="500 mg",
                frequency_raw=None,
                schedule_type="needs_review",
                slot_doses={},
                meal_timing="after_meal",
                duration_days=3,
                unclear_fields=["schedule"],
                warning_note="Missing frequency",
            ),
        ]
        mock_ocr.return_value = [
            {
                "name": "Tab. Paracetamol",
                "dosage": "500 mg",
                "frequency_raw": "1-0-1",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1", "night": "1"},
                "duration_days": 5,
            },
            {
                "name": "Azithromycin",
                "dosage": "250 mg",  # Must NOT overwrite Vision's '500 mg'
                "frequency_raw": "OD",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1"},
                "duration_days": 10,  # Must NOT overwrite Vision's 3
            },
            {
                "name": "PhantomExtraDrug",  # Must NOT be added
                "dosage": "10 mg",
                "frequency_raw": "OD",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1"},
                "duration_days": 7,
            },
        ]

        fused = _backfill_from_ocr(b"fake-bytes", vision_meds)
        mock_ocr.assert_called_once()
        # No false-positive drug injected
        self.assertEqual(len(fused), 2)

        para, azith = fused[0], fused[1]
        self.assertEqual(para.dosage, "500 mg")
        self.assertEqual(para.duration_days, 5)
        self.assertEqual(para.slot_doses, {"morning": "1", "night": "1"})
        self.assertEqual(para.unclear_fields, [])

        # Existing non-null Vision values preserved; needs_review schedule rescued
        self.assertEqual(azith.dosage, "500 mg")
        self.assertEqual(azith.duration_days, 3)
        self.assertEqual(azith.schedule_type, "daily")
        self.assertEqual(azith.slot_doses, {"morning": "1"})
        self.assertNotIn("schedule", azith.unclear_fields)
        self.assertIsNone(azith.warning_note)

    @patch("src.services.extraction._run_ocr_parse")
    def test_ocr_backfill_does_not_overwrite_non_superset_schedule(self, mock_ocr: MagicMock):
        vision_meds = [
            MedicationRecord(
                name="Cetirizine",
                dosage="10 mg",
                frequency_raw="HS",
                schedule_type="daily",
                slot_doses={"night": "1"},
                meal_timing="any",
                duration_days=7,
                unclear_fields=[],
            ),
        ]
        # OCR has morning+afternoon (NOT a superset of Vision's night:1)
        mock_ocr.return_value = [
            {
                "name": "Cetirizine",
                "dosage": "5 mg",
                "frequency_raw": "1-1-0",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1", "afternoon": "1"},
                "duration_days": 14,
            }
        ]
        fused = _backfill_from_ocr(b"fake-bytes", vision_meds)
        mock_ocr.assert_called_once()
        self.assertEqual(fused[0].slot_doses, {"night": "1"})
        self.assertEqual(fused[0].dosage, "10 mg")
        self.assertEqual(fused[0].duration_days, 7)

    @patch("src.services.extraction._run_ocr_parse")
    def test_ocr_backfill_skipped_when_all_vision_fields_complete(self, mock_ocr: MagicMock):
        vision_meds = [
            MedicationRecord(
                name="Paracetamol",
                dosage="500 mg",
                frequency_raw="1-0-1",
                schedule_type="daily",
                slot_doses={"morning": "1", "night": "1"},
                meal_timing="after_meal",
                duration_days=5,
                unclear_fields=[],
            ),
            MedicationRecord(
                name="Ibuprofen",
                dosage="400 mg",
                frequency_raw="SOS",
                schedule_type="as_needed",
                slot_doses={},
                meal_timing="after_meal",
                duration_days=None,
                unclear_fields=[],
            ),
        ]
        fused = _backfill_from_ocr(b"fake-bytes", vision_meds)
        mock_ocr.assert_not_called()
        self.assertEqual(fused, vision_meds)

    @patch("src.services.extraction._run_ocr_parse", side_effect=RuntimeError("tesseract missing"))
    def test_ocr_backfill_failure_returns_vision_meds_unchanged(self, mock_ocr: MagicMock):
        vision_meds = [
            MedicationRecord(
                name="Paracetamol",
                dosage=None,
                frequency_raw="OD",
                schedule_type="daily",
                slot_doses={"morning": "1"},
                duration_days=5,
                unclear_fields=["dosage"],
            )
        ]
        fused = _backfill_from_ocr(b"fake-bytes", vision_meds)
        mock_ocr.assert_called_once()
        self.assertEqual(fused, vision_meds)

    def test_brand_embedded_dosage_fallback(self):
        self.assertEqual(infer_dosage_from_brand_name("Dolo-650"), "650 mg")
        self.assertEqual(infer_dosage_from_brand_name("Augmentin 625 Duo"), "625 mg")
        self.assertEqual(infer_dosage_from_brand_name("Ecosprin-75"), "75 mg")
        self.assertEqual(infer_dosage_from_brand_name("Uprise-D3 60K"), "60000 IU")
        self.assertIsNone(infer_dosage_from_brand_name("B-Complex"))

        records = flat_to_medication_records(
            {
                "medicines": [
                    {
                        "name": "Dolo-650",
                        "dosage": None,
                        "frequency_raw": "1-0-1",
                        "schedule_type": "daily",
                        "morning_dose": "1",
                        "night_dose": "1",
                        "meal_timing": "after_meal",
                        "duration_days": 5,
                        "unclear_fields": ["dosage"],
                    },
                    {
                        "name": "Augmentin 625 Duo",
                        "dosage": None,
                        "frequency_raw": "BD",
                        "schedule_type": "daily",
                        "morning_dose": "1",
                        "night_dose": "1",
                        "meal_timing": "after_meal",
                        "duration_days": 5,
                        "unclear_fields": [],
                    },
                    {
                        "name": "Ecosprin-75",
                        "dosage": None,
                        "frequency_raw": "OD",
                        "schedule_type": "daily",
                        "morning_dose": "1",
                        "meal_timing": "after_meal",
                        "duration_days": 30,
                        "unclear_fields": [],
                    },
                ]
            }
        )
        self.assertEqual([r.dosage for r in records], ["650 mg", "625 mg", "75 mg"])
        self.assertNotIn("dosage", records[0].unclear_fields)

    def test_fractional_and_afternoon_schedules_parse_to_daily(self):
        records = flat_to_medication_records(
            {
                "medicines": [
                    {
                        "name": "Clonazepam",
                        "dosage": "0.5 mg",
                        "frequency_raw": "0-0-0.5",
                        "schedule_type": "needs_review",
                        "meal_timing": "any",
                        "duration_days": 10,
                        "unclear_fields": ["schedule"],
                        "warning_note": "Ambiguous fractional dose",
                    },
                    {
                        "name": "Thyronorm",
                        "dosage": "50 mcg",
                        "frequency_raw": "0-1-0",
                        "schedule_type": "needs_review",
                        "meal_timing": "before_meal",
                        "duration_days": 30,
                        "unclear_fields": ["schedule"],
                    },
                    {
                        "name": "Alprax",
                        "dosage": "0.25 mg",
                        "frequency_raw": "1/2 tab HS",
                        "schedule_type": "needs_review",
                        "meal_timing": "any",
                        "duration_days": 7,
                        "unclear_fields": ["schedule"],
                    },
                ]
            }
        )
        self.assertEqual(records[0].schedule_type, "daily")
        self.assertEqual(records[0].slot_doses, {"night": "0.5"})
        self.assertNotIn("schedule", records[0].unclear_fields)
        self.assertIsNone(records[0].warning_note)

        self.assertEqual(records[1].schedule_type, "daily")
        self.assertEqual(records[1].slot_doses, {"afternoon": "1"})
        self.assertNotIn("schedule", records[1].unclear_fields)

        self.assertEqual(records[2].schedule_type, "daily")
        self.assertEqual(records[2].slot_doses, {"night": "0.5"})
        self.assertNotIn("schedule", records[2].unclear_fields)

    def test_duration_week_and_month_normalization(self):
        self.assertEqual(normalize_duration_days("1 week"), 7)
        self.assertEqual(normalize_duration_days("1 wk"), 7)
        self.assertEqual(normalize_duration_days("2 weeks"), 14)
        self.assertEqual(normalize_duration_days("2 wks"), 14)
        self.assertEqual(normalize_duration_days("1 month"), 30)
        self.assertEqual(normalize_duration_days(10), 10)
        self.assertIsNone(normalize_duration_days(None))

        records = flat_to_medication_records(
            {
                "medicines": [
                    {
                        "name": "Amoxicillin",
                        "dosage": "500 mg",
                        "frequency_raw": "TDS",
                        "schedule_type": "daily",
                        "morning_dose": "1",
                        "afternoon_dose": "1",
                        "night_dose": "1",
                        "meal_timing": "after_meal",
                        "duration_days": "1 week",
                        "unclear_fields": [],
                    },
                    {
                        "name": "Pantoprazole",
                        "dosage": "40 mg",
                        "frequency_raw": "OD",
                        "schedule_type": "daily",
                        "morning_dose": "1",
                        "meal_timing": "before_meal",
                        "duration_days": "2 weeks",
                        "unclear_fields": [],
                    },
                ]
            }
        )
        self.assertEqual(records[0].duration_days, 7)
        self.assertEqual(records[1].duration_days, 14)

    def test_prepare_image_enhances_low_contrast_shadowed_photo(self):
        # Create a dim, low-contrast image simulating a shadowed phone photo.
        img = Image.new("RGB", (600, 400), color=(140, 140, 140))
        buf = io.BytesIO()
        img.save(buf, format="JPEG")
        out_bytes, out_mime = prepare_image_for_vision(buf.getvalue(), mime_type="image/jpeg")
        self.assertEqual(out_mime, "image/jpeg")
        with Image.open(io.BytesIO(out_bytes)) as processed:
            self.assertEqual(processed.size, (600, 400))

    def test_prepare_image_downscales_oversized_photo(self):
        big_bytes = _make_jpeg_bytes(4000, 3000)
        out_bytes, out_mime = prepare_image_for_vision(big_bytes, mime_type="image/jpeg", max_dim=1600)
        self.assertEqual(out_mime, "image/jpeg")
        with Image.open(io.BytesIO(out_bytes)) as resized:
            self.assertLessEqual(max(resized.size), 1600)

    def test_prepare_image_rejects_empty_and_invalid_bytes(self):
        with self.assertRaises(ExtractionInputError):
            prepare_image_for_vision(b"")
        with self.assertRaises(ExtractionInputError):
            prepare_image_for_vision(b"not an image")

    @patch.dict(os.environ, {"GEMINI_API_KEY": "test-fake-key"})
    @patch("src.services.extraction.requests.post")
    def test_extract_parses_structured_json_and_enforces_invariants(self, mock_post: MagicMock):
        gemini_payload = {
            "medicines": [
                {
                    "name": "Tab. Paracetamol 500 mg",
                    "dosage": None,
                    "frequency_raw": "1/2-0-1",
                    "schedule_type": "daily",
                    "morning_dose": "1/2",
                    "afternoon_dose": "0",
                    "evening_dose": None,
                    "night_dose": "1",
                    "meal_timing": "after_meal",
                    "duration_days": 5,
                    "unclear_fields": [],
                },
                {
                    "name": "Cetirizine",
                    "dosage": "10 mg",
                    "frequency_raw": "SOS",
                    "schedule_type": "as_needed",
                    "morning_dose": "1",
                    "meal_timing": "any",
                    "duration_days": 3,
                    "unclear_fields": [],
                },
                {
                    "name": "Azithromycin",
                    "dosage": "500 mg",
                    "frequency_raw": None,
                    "schedule_type": "needs_review",
                    "morning_dose": "1",
                    "meal_timing": "any",
                    "duration_days": None,
                    "unclear_fields": [],
                },
            ]
        }
        mock_post.return_value = _mock_response(
            200,
            {"candidates": [{"content": {"parts": [{"text": json.dumps(gemini_payload)}]}}]},
        )

        meds, used_model = extract_medications_from_image(_make_jpeg_bytes())
        self.assertEqual(len(meds), 3)
        self.assertTrue(all(isinstance(m, MedicationRecord) for m in meds))
        self.assertEqual(used_model, "gemini-3.5-flash-lite")

        daily, sos, review = meds[0], meds[1], meds[2]
        self.assertEqual(daily.name, "Paracetamol")
        self.assertEqual(daily.dosage, "500 mg")
        self.assertEqual(daily.slot_doses, {"morning": "0.5", "night": "1"})

        self.assertEqual(sos.schedule_type, "as_needed")
        self.assertEqual(sos.slot_doses, {})
        self.assertIsNone(sos.duration_days)

        self.assertEqual(review.schedule_type, "needs_review")
        self.assertEqual(review.slot_doses, {})
        self.assertIn("schedule", review.unclear_fields)
        self.assertNotIn("duration_days", sos.unclear_fields)

    @patch.dict(os.environ, {"GEMINI_API_KEY": "test-fake-key"})
    @patch("src.services.extraction.time.sleep", return_value=None)
    @patch("src.services.extraction.requests.post")
    def test_extract_falls_back_on_503(self, mock_post: MagicMock, _mock_sleep: MagicMock):
        ok_payload = {
            "medicines": [
                {
                    "name": "Dolo 650",
                    "dosage": "650 mg",
                    "frequency_raw": "OD",
                    "schedule_type": "daily",
                    "morning_dose": "1",
                    "meal_timing": "after_meal",
                    "duration_days": 3,
                    "unclear_fields": [],
                }
            ]
        }
        # First model fails 3 times with 503 (initial + 2 retries); second model succeeds.
        mock_post.side_effect = [
            _mock_response(503, {"error": {"message": "overloaded"}}),
            _mock_response(503, {"error": {"message": "overloaded"}}),
            _mock_response(503, {"error": {"message": "overloaded"}}),
            _mock_response(
                200,
                {"candidates": [{"content": {"parts": [{"text": json.dumps(ok_payload)}]}}]},
            ),
        ]

        meds, used_model = extract_medications_from_image(_make_jpeg_bytes())
        self.assertEqual(len(meds), 1)
        self.assertEqual(meds[0].name, "Dolo 650")
        self.assertEqual(used_model, "gemini-3.8-flash")
        self.assertEqual(mock_post.call_count, 4)


if __name__ == "__main__":
    unittest.main()
