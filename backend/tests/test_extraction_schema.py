import os
import sys
import unittest
from uuid import UUID

# Ensure KERAS_HOME is writable in sandboxed/CI environments before importing src.main
os.environ.setdefault("KERAS_HOME", os.path.join(os.path.dirname(__file__), ".keras_tmp"))

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from src.main import parse_prescription_text  # noqa: E402
from src.schemas import DEFAULT_SLOT_TIMES, MedicationRecord  # noqa: E402


class TestExtractionSchema(unittest.TestCase):
    def test_qid_and_four_slot_shorthand(self):
        for text in (
            "Amoxicillin 500 mg QID for 7 days",
            "Amoxicillin 500 mg 1-1-1-1 for 7 days",
        ):
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            med = meds[0]
            self.assertEqual(med["schedule_type"], "daily")
            self.assertEqual(
                med["slot_doses"],
                {"morning": "1", "afternoon": "1", "evening": "1", "night": "1"},
            )
            self.assertEqual(med["slot_times"], DEFAULT_SLOT_TIMES)
            self.assertEqual(med["duration_days"], 7)
            self.assertEqual(med["unclear_fields"], [])
            # Valid UUID4
            self.assertEqual(UUID(med["id"]).version, 4)

    def test_fractional_dose_half_morning_one_night(self):
        for text in (
            "Paracetamol 500 mg 1/2-0-1 for 5 days",
            "Paracetamol 500 mg 0.5-0-1 for 5 days",
        ):
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            med = meds[0]
            self.assertEqual(med["schedule_type"], "daily")
            self.assertEqual(med["slot_doses"], {"morning": "0.5", "night": "1"})
            self.assertEqual(med["duration_days"], 5)

    def test_standard_abbreviations(self):
        cases = [
            ("DrugA 10 mg TDS for 3 days", {"morning": "1", "afternoon": "1", "night": "1"}),
            ("DrugB 250 mg BD for 5 days", {"morning": "1", "night": "1"}),
            ("DrugC 5 mg HS for 10 days", {"night": "1"}),
            ("DrugD 40 mg OD for 14 days", {"morning": "1"}),
        ]
        for text, expected_slots in cases:
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            self.assertEqual(meds[0]["schedule_type"], "daily")
            self.assertEqual(meds[0]["slot_doses"], expected_slots)

    def test_sos_and_prn_are_as_needed_with_zero_slots(self):
        for text in (
            "Paracetamol 650 mg SOS",
            "Cetirizine 10 mg PRN for 3 days",
            "Ibuprofen 400 mg when required",
        ):
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            med = meds[0]
            self.assertEqual(med["schedule_type"], "as_needed")
            self.assertEqual(med["slot_doses"], {})
            self.assertIsNone(med["duration_days"])
            self.assertNotIn("duration_days", med["unclear_fields"])

    def test_unsupported_cadence_weekly_and_alternate_day(self):
        for text in (
            "Vitamin D3 60000 IU once weekly for 8 weeks",
            "Alendronate 70 mg alternate day",
            "MedX 10 mg every 48 hours",
        ):
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            med = meds[0]
            self.assertEqual(med["schedule_type"], "unsupported_cadence")
            self.assertEqual(med["slot_doses"], {})
            self.assertIn("schedule", med["unclear_fields"])
            self.assertIsNotNone(med["warning_note"])

    def test_unreadable_frequency_never_defaults_to_morning(self):
        for text in (
            "Azithromycin 500 mg xyzzy for 3 days",
            "Metformin 500 mg",
        ):
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            med = meds[0]
            self.assertEqual(med["schedule_type"], "needs_review")
            self.assertEqual(med["slot_doses"], {})
            self.assertNotIn("morning", med["slot_doses"])
            self.assertIn("schedule", med["unclear_fields"])
            self.assertIsNotNone(med["warning_note"])

    def test_missing_duration_is_none_and_flagged(self):
        meds = parse_prescription_text("Pantoprazole 40 mg OD before meal")
        self.assertEqual(len(meds), 1)
        med = meds[0]
        self.assertEqual(med["schedule_type"], "daily")
        self.assertIsNone(med["duration_days"])
        self.assertIn("duration_days", med["unclear_fields"])
        self.assertEqual(med["meal_timing"], "before_meal")

    def test_missing_dosage_with_tab_prefix_is_flagged(self):
        meds = parse_prescription_text("Tab. MysteryMed OD for 5 days")
        self.assertEqual(len(meds), 1)
        med = meds[0]
        self.assertIsNone(med["dosage"])
        self.assertIn("dosage", med["unclear_fields"])

    def test_numbered_and_bulleted_list_prefixes_are_stripped(self):
        cases = [
            ("1. Tab. Paracetamol 500mg BD", "Paracetamol", "500mg", {"morning": "1", "night": "1"}),
            ("2) Cap. Pantoprazole 40 mg OD", "Pantoprazole", "40 mg", {"morning": "1"}),
            ("• Tab. Cetirizine 10 mg HS", "Cetirizine", "10 mg", {"night": "1"}),
            ("- Tab. Aspirin 75 mg OD", "Aspirin", "75 mg", {"morning": "1"}),
            ("* Metformin 500 mg BD", "Metformin", "500 mg", {"morning": "1", "night": "1"}),
            ("   3.   Tab. Ibuprofen 400 mg SOS", "Ibuprofen", "400 mg", {}),
        ]
        for text, expected_name, expected_dosage, expected_slots in cases:
            meds = parse_prescription_text(text)
            self.assertEqual(len(meds), 1, msg=text)
            self.assertEqual(meds[0]["name"], expected_name, msg=text)
            self.assertEqual(meds[0]["dosage"], expected_dosage, msg=text)
            self.assertEqual(meds[0]["slot_doses"], expected_slots, msg=text)

        # Standalone list marker should be safely ignored
        self.assertEqual(parse_prescription_text("1. \n• \n-"), [])

    def test_schema_invariant_clears_slots_for_non_daily(self):
        rec = MedicationRecord(
            name="TestMed",
            schedule_type="as_needed",
            slot_doses={"morning": "1"},
            duration_days=5,
        )
        self.assertEqual(rec.slot_doses, {})
        self.assertIsNone(rec.duration_days)


if __name__ == "__main__":
    unittest.main()
