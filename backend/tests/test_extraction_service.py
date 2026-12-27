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
    extract_medications_from_image,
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
    def test_no_tesseract_or_cv2_imports(self):
        service_path = Path(BACKEND_DIR) / "src" / "services" / "extraction.py"
        tree = ast.parse(service_path.read_text(encoding="utf-8"))
        imported = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    imported.add(alias.name.split(".")[0])
            elif isinstance(node, ast.ImportFrom) and node.module:
                imported.add(node.module.split(".")[0])
        self.assertNotIn("pytesseract", imported)
        self.assertNotIn("cv2", imported)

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
