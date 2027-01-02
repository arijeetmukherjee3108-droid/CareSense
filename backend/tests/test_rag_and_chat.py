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
            "app_guide.md",
            "dermatology_lesions.md",
            "screening_and_gradcam.md",
            "medications_and_prescriptions.md",
            "triage_red_flags.md",
        }
        valid_categories = {"app_guide", "dermatology", "medication", "triage"}

        self.assertGreater(self.count, 0)
        loaded_files = {c.source_file for c in self.rag.chunks}
        self.assertEqual(loaded_files, expected_files)

        for chunk in self.rag.chunks:
            self.assertTrue(chunk.title.strip())
            self.assertTrue(chunk.content.strip())
            self.assertIn(chunk.category, valid_categories)

    def test_app_guide_retrieves_current_ui_layout(self):
        results = self.rag.retrieve("Where is the My meds toggle in Chat?", top_k=2)
        self.assertGreater(len(results), 0)
        self.assertEqual(results[0].source_file, "app_guide.md")
        content = results[0].content
        self.assertIn("bottom-left of the `Ask CareSense` message box", content)
        self.assertIn("gray dot = off, green dot = on", content)
        self.assertIn("All topics ⌄", content)

        scan_results = self.rag.retrieve("How do I add a prescription and use Extract Medications?", top_k=2)
        self.assertGreater(len(scan_results), 0)
        self.assertEqual(scan_results[0].source_file, "app_guide.md")
        self.assertIn("Confirm & Save", scan_results[0].content)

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
        self.assertEqual(follow_ups[0], "Can I take it before meals?")
        self.assertGreaterEqual(len(follow_ups), 2)

    def test_follow_up_sanitizer_blocks_ai_to_user_and_backfills_user_voice(self):
        from src.routers.chat import _sanitize_follow_ups

        blocked = _sanitize_follow_ups(
            [
                "Are you experiencing any side effects?",
                "Do you need help with your schedule?",
                "Should we review your medication list?",
                "Turn on My meds",
                "Open Meds tab",
                "Have you noticed any new symptoms?",
                "Did you miss a dose today?",
                "Would you like me to explain interactions?",
                "Can you tell me how long this lasted?",
                "How are you feeling today?",
                "What if I miss a dose?",
            ],
            category="medication",
            has_meds=True,
        )
        self.assertIn("What if I miss a dose?", blocked)
        self.assertGreaterEqual(len(blocked), 2)
        for q in blocked:
            low = q.lower()
            self.assertNotIn("are you", low)
            self.assertNotIn("do you", low)
            self.assertNotIn("should we review your", low)
            self.assertNotIn("have you", low)
            self.assertNotIn("did you", low)
            self.assertNotIn("would you", low)
            self.assertNotIn("can you tell me", low)
            self.assertNotIn("how are you", low)
            self.assertNotIn("turn on my meds", low)
            self.assertNotIn("open meds tab", low)

        derm_fallback = _sanitize_follow_ups(
            ["Are you having any itching?"],
            category="dermatology",
            has_skin=True,
        )
        self.assertEqual(
            derm_fallback,
            [
                "What signs mean I should see a doctor?",
                "How do I take a clear skin photo?",
            ],
        )

        # Prompt explicitly states first-person user voice with Good/Bad examples
        from src.routers.chat import _SYSTEM_PROMPT
        self.assertIn("first-person user voice", _SYSTEM_PROMPT)
        self.assertIn("GOOD (User -> AI)", _SYSTEM_PROMPT)
        self.assertIn("BAD (AI -> User", _SYSTEM_PROMPT)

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

    def test_greeting_skips_rag_and_omits_doctor_disclaimer(self):
        from unittest.mock import patch
        import asyncio
        from src.routers import chat as chat_router

        self.assertTrue(chat_router.is_casual_greeting("hi"))
        self.assertTrue(chat_router.is_casual_greeting("Hello!"))
        self.assertTrue(chat_router.is_casual_greeting("thanks"))
        self.assertFalse(chat_router.is_casual_greeting("Can I take Thyronorm after tea?"))

        captured_payload = {}

        def fake_gemini(payload_gen, max_retries_per_model=2):
            captured_payload.update(payload_gen)
            return (
                {
                    "candidates": [
                        {
                            "content": {
                                "parts": [
                                    {
                                        "text": '{"reply": "Hi! I am CareSense AI. What can I help you with?", "follow_ups": ["Check my saved meds?"]}'
                                    }
                                ]
                            }
                        }
                    ]
                },
                "gemini-test",
                None,
            )

        with patch.object(chat_router, "has_valid_gemini_key", return_value=True), \
             patch.object(chat_router, "_generate_with_gemini_fallback", side_effect=fake_gemini):
            result = asyncio.run(chat_router.chat_with_ai(chat_router.ChatRequest(message="hi")))

        self.assertEqual(result["sources"], [])
        self.assertFalse(
            result["reply"].startswith(
                "Please consult a qualified doctor, dermatologist, or pharmacist for medical advice."
            )
        )
        self.assertIn("Casual greeting", captured_payload["contents"][0]["parts"][0]["text"])
        self.assertNotIn(
            "Always remind the user to consult a qualified doctor",
            captured_payload["system_instruction"]["parts"][0]["text"],
        )

    def test_medications_and_profile_context_formatted_into_prompt(self):
        from src.routers.chat import _format_user_context

        formatted = _format_user_context(
            screening_context=None,
            medications_context=[
                {
                    "name": "Thyronorm",
                    "dosage": "50 mcg",
                    "schedule_type": "daily",
                    "slot_doses": {"morning": "1"},
                    "slot_times": {"morning": "08:00"},
                    "meal_timing": "before_meal",
                    "duration_days": 3,
                }
            ],
            profile_context={
                "drug_allergies": ["Penicillin"],
                "health_conditions": ["Thyroid"],
            },
        )
        self.assertIn("Thyronorm", formatted)
        self.assertIn("50 mcg", formatted)
        self.assertIn("Morning 1 tablet at 08:00 AM", formatted)
        self.assertIn("Before meal", formatted)
        self.assertIn("3-day course", formatted)
        self.assertIn("Penicillin", formatted)
        self.assertIn("Thyroid", formatted)

    def test_chat_endpoint_on_and_off_via_test_client(self):
        from unittest.mock import patch
        from fastapi.testclient import TestClient
        from src.main import app
        from src.routers import chat as chat_router

        captured_prompts = []

        def fake_gemini(payload_gen, max_retries_per_model=2):
            captured_prompts.append(payload_gen["contents"][0]["parts"][0]["text"])
            return (
                {
                    "candidates": [
                        {
                            "content": {
                                "parts": [
                                    {
                                        "text": '{"reply": "You are taking Thyronorm 50 mcg before meals.", "follow_ups": ["Missed dose tips?"]}'
                                    }
                                ]
                            }
                        }
                    ]
                },
                "gemini-test",
                None,
            )

        client = TestClient(app)
        with patch.object(chat_router, "has_valid_gemini_key", return_value=True), \
             patch.object(chat_router, "_generate_with_gemini_fallback", side_effect=fake_gemini):
            # Case 1: My meds ON with structured medication dict
            resp_on = client.post(
                "/chat",
                json={
                    "message": "What medicines am I taking?",
                    "include_medications": True,
                    "medications_context": [
                        {
                            "name": "Thyronorm",
                            "dosage": "50 mcg",
                            "schedule_type": "daily",
                            "is_sos": False,
                            "slot_doses": {"morning": "1"},
                            "slot_times": {"morning": "08:20"},
                            "meal_timing": "before_meal",
                            "duration_days": 30,
                        }
                    ],
                },
            )
            self.assertEqual(resp_on.status_code, 200)
            prompt_on = captured_prompts[-1]
            self.assertIn("Thyronorm", prompt_on)
            self.assertIn("50 mcg", prompt_on)
            self.assertIn("08:20 AM", prompt_on)
            self.assertIn("Before meal", prompt_on)
            self.assertIn("USER'S SAVED MEDICATIONS", prompt_on)

            # Case 2: My meds ON via plain string list (legacy/simple payload)
            resp_str = client.post(
                "/chat",
                json={
                    "message": "Tell me about my meds",
                    "include_medications": True,
                    "medications": ["Dolo 650 mg"],
                },
            )
            self.assertEqual(resp_str.status_code, 200)
            self.assertIn("Dolo 650 mg", captured_prompts[-1])

            # Case 3: My meds OFF -> zero medication names & explicit OFF instruction
            resp_off = client.post(
                "/chat",
                json={
                    "message": "What medicines am I taking?",
                    "include_medications": False,
                    "medications_context": [{"name": "Thyronorm", "dosage": "50 mcg"}],
                },
            )
            self.assertEqual(resp_off.status_code, 200)
            prompt_off = captured_prompts[-1]
            self.assertNotIn("Thyronorm", prompt_off)
            self.assertIn("My meds is currently turned off", prompt_off)
            self.assertIn("bottom-left of the 'Ask CareSense' message box", prompt_off)
            self.assertIn("Never say it is at the top of the screen or labeled 'My meds: Off'", prompt_off)

    def test_meds_context_off_excludes_meds_and_states_context_disabled(self):
        from unittest.mock import patch
        import asyncio
        from src.routers import chat as chat_router

        captured_prompt = {}

        def fake_gemini(payload_gen, max_retries_per_model=2):
            captured_prompt["text"] = payload_gen["contents"][0]["parts"][0]["text"]
            return (
                {
                    "candidates": [
                        {
                            "content": {
                                "parts": [
                                    {
                                        "text": '{"reply": "Meds context is currently turned off.", "follow_ups": []}'
                                    }
                                ]
                            }
                        }
                    ]
                },
                "gemini-test",
                None,
            )

        with patch.object(chat_router, "has_valid_gemini_key", return_value=True), \
             patch.object(chat_router, "_generate_with_gemini_fallback", side_effect=fake_gemini):
            asyncio.run(
                chat_router.chat_with_ai(
                    chat_router.ChatRequest(
                        message="What are my medications?",
                        include_medications=False,
                        medications_context=[{"name": "Thyronorm", "dosage": "50 mcg"}],
                        profile_context={"drug_allergies": ["Penicillin"]},
                    )
                )
            )

        prompt_text = captured_prompt["text"]
        self.assertNotIn("Thyronorm", prompt_text)
        self.assertNotIn("Penicillin", prompt_text)
        self.assertIn("My meds is currently turned off", prompt_text)
        self.assertIn("bottom-left of the 'Ask CareSense' message box", prompt_text)
        self.assertIn("Never say it is at the top of the screen or labeled 'My meds: Off'", prompt_text)

    def test_skin_context_included_when_attached_and_omitted_when_cleared(self):
        from unittest.mock import patch
        from fastapi.testclient import TestClient
        from src.main import app
        from src.routers import chat as chat_router

        captured_prompts = []

        def fake_gemini(payload_gen, max_retries_per_model=2):
            captured_prompts.append(payload_gen["contents"][0]["parts"][0]["text"])
            return (
                {
                    "candidates": [
                        {
                            "content": {
                                "parts": [
                                    {
                                        "text": '{"reply": "Informational guidance.", "follow_ups": []}'
                                    }
                                ]
                            }
                        }
                    ]
                },
                "gemini-test",
                None,
            )

        client = TestClient(app)
        with patch.object(chat_router, "has_valid_gemini_key", return_value=True), \
             patch.object(chat_router, "_generate_with_gemini_fallback", side_effect=fake_gemini):
            # Attached chip -> skin_context injected in delimited block
            r_on = client.post(
                "/chat",
                json={
                    "message": "What does this mean?",
                    "category": "dermatology",
                    "skin_context": {
                        "predicted_class": "nv",
                        "predicted_label": "Melanocytic Nevus",
                        "status": "UNCERTAIN",
                        "risk_level": "Low/Moderate",
                        "confidence": 0.475,
                        "age": 25,
                        "gender": "Female",
                        "body_location": "Lower extremity",
                        "guidance": "Confidence is low — consider a dermatologist check.",
                    },
                },
            )
            self.assertEqual(r_on.status_code, 200)
            prompt_on = captured_prompts[-1]
            self.assertIn("[ATTACHED SKIN SCREENING RESULT]", prompt_on)
            self.assertIn("Melanocytic Nevus (NV)", prompt_on)
            self.assertIn("UNCERTAIN", prompt_on)
            self.assertIn("47.5%", prompt_on)
            self.assertIn("25 yrs, Female, Lower extremity", prompt_on)
            self.assertIn("cite these exact numbers and fields directly", prompt_on.lower())
            self.assertIn("informational only", prompt_on.lower())

            # Detached chip (skin_context omitted) -> zero skin screening text & explicit missing-report rule
            r_off = client.post(
                "/chat",
                json={
                    "message": "What does my report say?",
                    "category": "dermatology",
                },
            )
            self.assertEqual(r_off.status_code, 200)
            prompt_off = captured_prompts[-1]
            self.assertNotIn("[ATTACHED SKIN SCREENING RESULT]", prompt_off)
            self.assertNotIn("Melanocytic Nevus", prompt_off)
            self.assertNotIn("47.5%", prompt_off)
            self.assertIn("No personal skin screening report is attached", prompt_off)
            self.assertIn("Skin Spot Check", prompt_off)


if __name__ == "__main__":
    unittest.main()
