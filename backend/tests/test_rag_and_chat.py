import os
import sys
import unittest

BACKEND_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from src.rag import KnowledgeBaseRAG, detect_red_flags


class TestCareSenseRAG(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rag = KnowledgeBaseRAG()
        # Use lexical TF-IDF indexing only so tests are deterministic and offline.
        cls.count = cls.rag.load(api_key="", compute_embeddings=False)

    def test_all_four_kb_files_loaded_with_valid_categories(self):
        expected_files = {
            "dermatology_lesions.md",
            "screening_and_gradcam.md",
            "medications_and_prescriptions.md",
            "triage_red_flags.md",
        }
        valid_categories = {"dermatology", "medication", "triage"}

        self.assertGreater(self.count, 0)
        loaded_files = {c.source_file for c in self.rag.chunks}
        self.assertEqual(loaded_files, expected_files)

        for chunk in self.rag.chunks:
            self.assertTrue(chunk.title.strip())
            self.assertTrue(chunk.content.strip())
            self.assertIn(chunk.category, valid_categories)

    def test_melanoma_query_retrieves_dermatology_lesions(self):
        results = self.rag.retrieve("What is Melanoma MEL?", top_k=3)
        self.assertGreater(len(results), 0)
        self.assertEqual(results[0].source_file, "dermatology_lesions.md")
        self.assertIn("melanoma", results[0].title.lower())

    def test_prescription_shorthand_retrieves_medications_guide(self):
        results = self.rag.retrieve("What does 1-0-1 PC mean?", top_k=3)
        self.assertGreater(len(results), 0)
        sources = {r.source_file for r in results}
        self.assertIn("medications_and_prescriptions.md", sources)

    def test_category_filtering_restricts_sources(self):
        results = self.rag.retrieve(
            "When should I consult a doctor?",
            top_k=5,
            category="medication",
        )
        self.assertGreater(len(results), 0)
        for r in results:
            self.assertEqual(r.category, "medication")

    def test_red_flag_detection_urgent_and_non_urgent(self):
        self.assertTrue(
            detect_red_flags(
                "my face is swelling and I can't breathe after taking medicine"
            )
        )
        self.assertTrue(detect_red_flags("I think I took an overdose of tablets"))
        self.assertTrue(detect_red_flags("This mole has uncontrolled bleeding"))
        self.assertFalse(detect_red_flags("What does 1-0-1 PC mean?"))
        self.assertFalse(detect_red_flags("What is Melanoma MEL?"))


class TestChatResponseParsing(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from src.main import _format_history, _parse_gemini_chat_json
        cls._format_history = staticmethod(_format_history)
        cls._parse_gemini_chat_json = staticmethod(_parse_gemini_chat_json)

    def test_valid_json_with_follow_ups_sanitized(self):
        raw = (
            '{"reply": "Melanoma is a serious skin cancer.", '
            '"follow_ups": ["  What are ABCDE signs?  ", "", '
            '"What are ABCDE signs?", "What is Melanoma?", '
            '"How does Grad-CAM work?", "What should I ask my doctor?"]}'
        )
        reply, follow_ups = self._parse_gemini_chat_json(
            raw, last_user_message="What is Melanoma?"
        )
        self.assertEqual(reply, "Melanoma is a serious skin cancer.")
        self.assertEqual(
            follow_ups,
            [
                "What are ABCDE signs?",
                "How does Grad-CAM work?",
                "What should I ask my doctor?",
            ],
        )

    def test_markdown_fenced_json_parsed(self):
        raw = '```json\n{"reply": "1-0-1 means morning and night.", "follow_ups": ["Can I take it before meals?"]}\n```'
        reply, follow_ups = self._parse_gemini_chat_json(raw)
        self.assertEqual(reply, "1-0-1 means morning and night.")
        self.assertEqual(follow_ups, ["Can I take it before meals?"])

    def test_plain_text_fallback_returns_empty_follow_ups(self):
        raw = "Please consult a **dermatologist** for confirmation."
        reply, follow_ups = self._parse_gemini_chat_json(raw)
        self.assertEqual(reply, "Please consult a dermatologist for confirmation.")
        self.assertEqual(follow_ups, [])

    def test_format_history_caps_to_last_six_messages(self):
        history = [{"role": "user", "text": f"msg {i}"} for i in range(10)]
        formatted = self._format_history(history, max_messages=6)
        self.assertNotIn("msg 3", formatted)
        self.assertIn("msg 4", formatted)
        self.assertIn("msg 9", formatted)


if __name__ == "__main__":
    unittest.main()
