import os
import sys
import tempfile
import unittest
from pathlib import Path

from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

# Ensure skin screening is disabled during lightweight API tests
os.environ["ENABLE_SKIN_SCREENING"] = "false"
os.environ["ENABLE_SKIN_MODEL"] = "false"

from unittest.mock import patch  # noqa: E402
from src.auth import AuthenticatedUser, get_current_user  # noqa: E402
from src.db import Base, get_db  # noqa: E402
from src.main import app  # noqa: E402
from src.routers import skin  # noqa: E402


class TestPhase4API(unittest.TestCase):
    def setUp(self):
        self._tmpdir = tempfile.TemporaryDirectory()
        db_path = Path(self._tmpdir.name) / "test_caresense.db"
        self.engine = create_engine(
            f"sqlite:///{db_path}",
            connect_args={"check_same_thread": False},
            future=True,
        )
        self.TestingSession = sessionmaker(bind=self.engine, autoflush=False, autocommit=False)
        Base.metadata.create_all(bind=self.engine)

        def override_get_db():
            db = self.TestingSession()
            try:
                yield db
            finally:
                db.close()

        app.dependency_overrides[get_db] = override_get_db
        self.client = TestClient(app)

    def tearDown(self):
        app.dependency_overrides.clear()
        self.engine.dispose()
        self._tmpdir.cleanup()

    def _as_user(self, uid: str, email: str = ""):
        app.dependency_overrides[get_current_user] = lambda: AuthenticatedUser(uid=uid, email=email)

    def test_health_endpoint_returns_expected_keys(self):
        resp = self.client.get("/health")
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertEqual(body["status"], "ok")
        self.assertIn(body["db"], ("connected", "error"))
        self.assertIn("skin_model_enabled", body)
        self.assertIn("skin_screening_available", body)
        self.assertIn("auth_configured", body)
        self.assertFalse(body["skin_model_enabled"])
        self.assertFalse(body["skin_screening_available"])

    def test_protected_endpoints_return_401_without_auth_header(self):
        app.dependency_overrides.pop(get_current_user, None)
        for method, path in (
            ("GET", "/meds"),
            ("POST", "/meds/sync"),
            ("DELETE", "/meds/some-id"),
            ("GET", "/dose-logs"),
            ("POST", "/dose-logs/sync"),
            ("DELETE", "/user/data"),
        ):
            if method == "POST":
                resp = self.client.post(path, json=[])
            else:
                resp = self.client.request(method, path)
            self.assertEqual(resp.status_code, 401, msg=f"{method} {path} should return 401")

    def test_meds_and_dose_logs_sync_is_idempotent(self):
        self._as_user("user_a", "a@example.com")
        med_payload = [
            {
                "id": "med-uuid-1",
                "name": "Paracetamol",
                "dosage": "500 mg",
                "schedule_type": "daily",
                "slot_doses": {"morning": "1", "night": "1"},
                "meal_timing": "after_meal",
                "duration_days": 5,
                "start_date": "2026-12-27",
                "needs_review": False,
            }
        ]
        r1 = self.client.post("/meds/sync", json=med_payload)
        self.assertEqual(r1.status_code, 200)
        self.assertEqual(r1.json()["synced_ids"], ["med-uuid-1"])

        # Sync same UUID again with updated dosage
        med_payload[0]["dosage"] = "650 mg"
        r2 = self.client.post("/meds/sync", json=med_payload)
        self.assertEqual(r2.status_code, 200)
        meds = self.client.get("/meds").json()["medications"]
        self.assertEqual(len(meds), 1)
        self.assertEqual(meds[0]["dosage"], "650 mg")

        # Dose log idempotent upsert
        log_payload = [
            {
                "id": "log-uuid-1",
                "medication_id": "med-uuid-1",
                "scheduled_for": "2026-12-27T08:00:00+05:30",
                "slot": "morning",
                "dose_amount": "1",
                "status": "skipped",
                "logged_at": "2026-12-27T08:05:00+05:30",
            }
        ]
        self.assertEqual(self.client.post("/dose-logs/sync", json=log_payload).status_code, 200)
        log_payload[0]["status"] = "taken"
        self.assertEqual(self.client.post("/dose-logs/sync", json=log_payload).status_code, 200)

        logs = self.client.get("/dose-logs").json()["dose_logs"]
        self.assertEqual(len(logs), 1)
        self.assertEqual(logs[0]["status"], "taken")

    def test_cross_user_isolation(self):
        self._as_user("user_a")
        self.client.post(
            "/meds/sync",
            json=[{"id": "shared-med-id", "name": "MedA", "schedule_type": "daily"}],
        )
        self.client.post(
            "/dose-logs/sync",
            json=[
                {
                    "id": "shared-log-id",
                    "medication_id": "shared-med-id",
                    "slot": "morning",
                    "dose_amount": "1",
                    "status": "taken",
                    "logged_at": "2026-12-27T08:05:00+05:30",
                }
            ],
        )

        # Switch to user_b
        self._as_user("user_b")
        self.assertEqual(self.client.get("/meds").json()["medications"], [])
        self.assertEqual(self.client.get("/dose-logs").json()["dose_logs"], [])

        # Cannot overwrite user_a's UUIDs
        self.assertEqual(
            self.client.post(
                "/meds/sync",
                json=[{"id": "shared-med-id", "name": "EvilOverwrite", "schedule_type": "daily"}],
            ).status_code,
            403,
        )
        self.assertEqual(
            self.client.post(
                "/dose-logs/sync",
                json=[
                    {
                        "id": "shared-log-id",
                        "medication_id": "shared-med-id",
                        "slot": "morning",
                        "dose_amount": "9",
                        "status": "skipped",
                        "logged_at": "2026-12-27T09:00:00+05:30",
                    }
                ],
            ).status_code,
            403,
        )
        # Cannot delete user_a's medication
        self.assertEqual(self.client.delete("/meds/shared-med-id").status_code, 404)

    def test_delete_user_data_only_deletes_current_user(self):
        self._as_user("user_a", "a@example.com")
        self.client.post("/users/sync", json={"full_name": "User A", "auth_provider": "password"})
        self.client.put("/users/profile", json={"biological_sex": "Male", "profile_completed": True})
        self.client.post("/meds/sync", json=[{"id": "ma", "name": "A", "schedule_type": "daily"}])
        self.client.post(
            "/dose-logs/sync",
            json=[
                {
                    "id": "la",
                    "medication_id": "ma",
                    "slot": "morning",
                    "dose_amount": "1",
                    "status": "taken",
                    "logged_at": "2026-12-27T08:00:00+05:30",
                }
            ],
        )

        self._as_user("user_b", "b@example.com")
        self.client.post("/users/sync", json={"full_name": "User B", "auth_provider": "password"})
        self.client.post("/meds/sync", json=[{"id": "mb", "name": "B", "schedule_type": "daily"}])
        self.client.post(
            "/dose-logs/sync",
            json=[
                {
                    "id": "lb",
                    "medication_id": "mb",
                    "slot": "night",
                    "dose_amount": "1",
                    "status": "taken",
                    "logged_at": "2026-12-27T21:00:00+05:30",
                }
            ],
        )

        # Delete user_a's data
        self._as_user("user_a", "a@example.com")
        del_resp = self.client.delete("/user/data")
        self.assertEqual(del_resp.status_code, 200)
        self.assertEqual(del_resp.json()["deleted_medications"], 1)
        self.assertEqual(del_resp.json()["deleted_dose_logs"], 1)
        self.assertEqual(del_resp.json()["deleted_user_profile"], 1)
        self.assertEqual(self.client.get("/meds").json()["medications"], [])
        self.assertEqual(self.client.get("/dose-logs").json()["dose_logs"], [])
        self.assertEqual(self.client.get("/users/me").status_code, 404)

        # Confirm user_b's data is untouched
        self._as_user("user_b", "b@example.com")
        self.assertEqual(len(self.client.get("/meds").json()["medications"]), 1)
        self.assertEqual(len(self.client.get("/dose-logs").json()["dose_logs"]), 1)
        self.assertEqual(self.client.get("/users/me").status_code, 200)

    def test_skin_endpoint_returns_503_when_disabled(self):
        for path in ("/screening/predict", "/predict"):
            resp = self.client.post(
                path,
                files={"file": ("test.jpg", b"fake", "image/jpeg")},
                data={"age": 30, "sex": "male", "localization": "back"},
            )
            self.assertEqual(resp.status_code, 503, msg=f"{path} should return 503")
            body = resp.json()
            self.assertEqual(body["code"], "SCREENING_DISABLED")
            self.assertIn("disabled", body["detail"].lower())

        status_resp = self.client.get("/screening/status")
        self.assertEqual(status_resp.status_code, 200)
        self.assertFalse(status_resp.json()["skin_screening_available"])

    def test_skin_endpoint_returns_503_when_enabled_but_model_missing(self):
        with patch.dict(os.environ, {"ENABLE_SKIN_SCREENING": "true"}, clear=False):
            with patch.object(skin, "get_model_path", return_value="/nonexistent/model_best.keras"):
                health = self.client.get("/health")
                self.assertEqual(health.status_code, 200)
                self.assertFalse(health.json()["skin_screening_available"])

                resp = self.client.post(
                    "/screening/predict",
                    files={"file": ("test.jpg", b"fake", "image/jpeg")},
                    data={"age": 30, "sex": "male", "localization": "back"},
                )
                self.assertEqual(resp.status_code, 503)
                self.assertEqual(resp.json()["code"], "SCREENING_DISABLED")

    def test_screening_predict_includes_bandpass_gate_fields(self):
        import io
        import numpy as np
        from PIL import Image
        from unittest.mock import MagicMock

        buf = io.BytesIO()
        Image.new("RGB", (64, 64), color=(210, 175, 148)).save(buf, format="JPEG")
        img_bytes = buf.getvalue()

        fake_probs = np.array([[0.05, 0.05, 0.10, 0.05, 0.10, 0.60, 0.05]], dtype=np.float32)
        fake_tensor = MagicMock()
        fake_tensor.numpy.return_value = fake_probs
        fake_model = MagicMock(return_value=fake_tensor)
        fake_cam = np.zeros((7, 7), dtype=np.float32)

        with patch.object(skin, "is_skin_screening_available", return_value=True), \
             patch.object(skin, "_get_model", return_value=fake_model), \
             patch("src.gradcam.make_gradcam_heatmap", return_value=fake_cam):
            resp = self.client.post(
                "/screening/predict",
                files={"file": ("spot.jpg", img_bytes, "image/jpeg")},
                data={"age": 32, "sex": "female", "localization": "back"},
            )

        self.assertEqual(resp.status_code, 200, msg=resp.text)
        body = resp.json()
        # Original contract preserved
        for key in ("prediction", "confidence", "risk_tier", "message", "heatmap_base64"):
            self.assertIn(key, body)
        self.assertEqual(body["prediction"], "nv")
        # New optional band-pass gate fields present
        self.assertIn("hair_ratio", body)
        self.assertIn("occlusion_zone", body)
        self.assertIn("hair_removal_applied", body)
        self.assertIn("quality_warning", body)
        self.assertEqual(body["occlusion_zone"], "clean")
        self.assertFalse(body["hair_removal_applied"])
        self.assertIsNone(body["quality_warning"])

    def test_skin_module_does_not_import_tensorflow_at_startup(self):
        import subprocess
        result = subprocess.run(
            [
                sys.executable,
                "-c",
                "import sys; import src.main; assert 'tensorflow' not in sys.modules",
            ],
            cwd=BACKEND_DIR,
            capture_output=True,
            text=True,
        )
        self.assertEqual(
            result.returncode,
            0,
            msg=f"Fresh src.main import pulled in tensorflow: {result.stderr}",
        )
        with patch.dict(os.environ, {"ENABLE_SKIN_SCREENING": "true"}, clear=False):
            with patch.object(skin, "is_tensorflow_importable", return_value=False):
                self.assertFalse(skin.is_skin_screening_available())
                resp = self.client.post(
                    "/screening/predict",
                    files={"file": ("test.jpg", b"fake", "image/jpeg")},
                    data={"age": 30, "sex": "male", "localization": "back"},
                )
                self.assertEqual(resp.status_code, 503)
                self.assertEqual(resp.json()["code"], "SCREENING_DISABLED")

    def test_users_sync_requires_auth(self):
        app.dependency_overrides.pop(get_current_user, None)
        self.assertEqual(self.client.post("/users/sync", json={}).status_code, 401)
        self.assertEqual(self.client.get("/users/me").status_code, 401)

    def test_users_sync_creates_and_updates_idempotently(self):
        self._as_user("uid-sync-1", "ananya@example.com")
        # Not synced yet -> 404
        self.assertEqual(self.client.get("/users/me").status_code, 404)

        r1 = self.client.post(
            "/users/sync",
            json={
                "uid": "spoofed-uid-ignored",
                "full_name": "Ananya",
                "auth_provider": "password",
            },
        )
        self.assertEqual(r1.status_code, 200)
        p1 = r1.json()
        self.assertEqual(p1["uid"], "uid-sync-1")
        self.assertEqual(p1["email"], "ananya@example.com")
        self.assertEqual(p1["full_name"], "Ananya")
        self.assertEqual(p1["auth_provider"], "password")
        created_at_1 = p1["created_at"]

        # Second sync updates full_name & last_login_at, preserves created_at & no duplicates
        r2 = self.client.post(
            "/users/sync",
            json={"full_name": "Ananya Rao", "photo_url": "https://example.com/p.png"},
        )
        self.assertEqual(r2.status_code, 200)
        p2 = r2.json()
        self.assertEqual(p2["uid"], "uid-sync-1")
        self.assertEqual(p2["full_name"], "Ananya Rao")
        self.assertEqual(p2["auth_provider"], "password")
        self.assertEqual(p2["photo_url"], "https://example.com/p.png")
        self.assertEqual(p2["created_at"], created_at_1)

        me = self.client.get("/users/me")
        self.assertEqual(me.status_code, 200)
        self.assertEqual(me.json()["full_name"], "Ananya Rao")

    def test_users_profile_requires_auth(self):
        app.dependency_overrides.pop(get_current_user, None)
        resp = self.client.put("/users/profile", json={"profile_completed": True})
        self.assertEqual(resp.status_code, 401)

    def test_users_profile_save_and_partial_update(self):
        self._as_user("uid-prof-1", "rohan@example.com")

        full_resp = self.client.put(
            "/users/profile",
            json={
                "date_of_birth": "2007-08-31",
                "biological_sex": "Male",
                "blood_group": "O+",
                "phone_number": "9876543210",
                "drug_allergies": ["Penicillin", "Sulfa drugs"],
                "health_conditions": ["Asthma"],
                "morning_dose_time": "07:30",
                "afternoon_dose_time": "13:00",
                "night_dose_time": "22:00",
                "profile_completed": True,
            },
        )
        self.assertEqual(full_resp.status_code, 200)
        full = full_resp.json()
        self.assertEqual(full["uid"], "uid-prof-1")
        self.assertEqual(full["date_of_birth"], "2007-08-31")
        self.assertEqual(full["biological_sex"], "Male")
        self.assertEqual(full["blood_group"], "O+")
        self.assertEqual(full["phone_number"], "9876543210")
        self.assertEqual(full["drug_allergies"], ["Penicillin", "Sulfa drugs"])
        self.assertEqual(full["health_conditions"], ["Asthma"])
        self.assertEqual(full["morning_dose_time"], "07:30")
        self.assertEqual(full["afternoon_dose_time"], "13:00")
        self.assertEqual(full["night_dose_time"], "22:00")
        self.assertTrue(full["profile_completed"])

        # Partial update should preserve all previously saved fields
        part_resp = self.client.put(
            "/users/profile",
            json={"blood_group": "AB+", "night_dose_time": "21:30"},
        )
        self.assertEqual(part_resp.status_code, 200)
        part = part_resp.json()
        self.assertEqual(part["blood_group"], "AB+")
        self.assertEqual(part["night_dose_time"], "21:30")
        self.assertEqual(part["date_of_birth"], "2007-08-31")
        self.assertEqual(part["biological_sex"], "Male")
        self.assertEqual(part["drug_allergies"], ["Penicillin", "Sulfa drugs"])
        self.assertTrue(part["profile_completed"])

        me = self.client.get("/users/me")
        self.assertEqual(me.status_code, 200)
        self.assertEqual(me.json()["blood_group"], "AB+")
        self.assertEqual(me.json()["night_dose_time"], "21:30")
        self.assertTrue(me.json()["profile_completed"])

    def test_evening_dose_time_and_med_slot_times_persist(self):
        self._as_user("uid-times-1", "times@example.com")
        prof = self.client.put(
            "/users/profile",
            json={
                "morning_dose_time": "07:00",
                "afternoon_dose_time": "12:30",
                "evening_dose_time": "17:45",
                "night_dose_time": "21:15",
            },
        )
        self.assertEqual(prof.status_code, 200)
        self.assertEqual(prof.json()["evening_dose_time"], "17:45")
        me = self.client.get("/users/me")
        self.assertEqual(me.json()["evening_dose_time"], "17:45")

        sync_resp = self.client.post(
            "/meds/sync",
            json=[
                {
                    "id": "med-times-1",
                    "name": "Vitamin D",
                    "schedule_type": "daily",
                    "slot_doses": {"evening": "1"},
                    "slot_times": {
                        "morning": "07:00",
                        "afternoon": "12:30",
                        "evening": "17:45",
                        "night": "21:15",
                    },
                }
            ],
        )
        self.assertEqual(sync_resp.status_code, 200)
        meds = self.client.get("/meds").json()["medications"]
        self.assertEqual(len(meds), 1)
        self.assertEqual(meds[0]["slot_times"]["evening"], "17:45")

    def test_delete_dose_log_is_user_scoped(self):
        self._as_user("user_a", "a@example.com")
        self.client.post(
            "/dose-logs/sync",
            json=[
                {
                    "id": "log-del-1",
                    "medication_id": "med-1",
                    "scheduled_for": "2027-01-02T08:00:00+05:30",
                    "slot": "morning",
                    "dose_amount": "1",
                    "status": "taken",
                    "logged_at": "2027-01-02T08:01:00+05:30",
                }
            ],
        )
        # Another user cannot delete user_a's dose log.
        self._as_user("user_b", "b@example.com")
        r_forbidden = self.client.delete("/dose-logs/log-del-1")
        self.assertEqual(r_forbidden.status_code, 404)

        # Owner can delete it cleanly.
        self._as_user("user_a", "a@example.com")
        r_del = self.client.delete("/dose-logs/log-del-1")
        self.assertEqual(r_del.status_code, 200)
        self.assertEqual(r_del.json()["status"], "deleted")
        self.assertEqual(self.client.get("/dose-logs").json()["dose_logs"], [])

    def test_auth_check_email_distinguishes_missing_password_and_google(self):
        # Seed a password user and a Google user in UserDB.
        self._as_user("uid-pw", "pw@example.com")
        self.client.post(
            "/users/sync",
            json={"email": "pw@example.com", "auth_provider": "password"},
        )
        self._as_user("uid-google", "g@example.com")
        self.client.post(
            "/users/sync",
            json={"email": "g@example.com", "auth_provider": "google.com"},
        )

        # Force DB-fallback path so unit tests don't hit live Firebase.
        with patch("src.routers.user.is_auth_configured", return_value=False):
            r_missing = self.client.post(
                "/auth/check-email", json={"email": "nobody@example.com"}
            )
            self.assertEqual(r_missing.status_code, 200)
            self.assertEqual(r_missing.json()["exists"], False)

            r_pw = self.client.post(
                "/auth/check-email", json={"email": "PW@EXAMPLE.COM"}
            )
            self.assertEqual(r_pw.status_code, 200)
            self.assertTrue(r_pw.json()["exists"])
            self.assertTrue(r_pw.json()["has_password"])
            self.assertFalse(r_pw.json()["has_google"])

            r_google = self.client.post(
                "/auth/check-email", json={"email": "g@example.com"}
            )
            self.assertEqual(r_google.status_code, 200)
            self.assertTrue(r_google.json()["exists"])
            self.assertFalse(r_google.json()["has_password"])
            self.assertTrue(r_google.json()["has_google"])

            r_bad = self.client.post(
                "/auth/check-email", json={"email": "not-an-email"}
            )
            self.assertEqual(r_bad.status_code, 400)

    def test_delete_user_account_cascades_and_isolates_other_users(self):
        # Unauthenticated DELETE /user must return 401
        app.dependency_overrides.pop(get_current_user, None)
        self.assertEqual(self.client.delete("/user").status_code, 401)

        # Seed two users with profile, medications, and dose logs
        self._as_user("del_user_a", "del_a@example.com")
        self.client.post("/users/sync", json={"email": "del_a@example.com", "full_name": "User A"})
        self.client.post(
            "/meds/sync",
            json=[{"id": "med-del-a", "name": "Med A", "schedule_type": "daily", "slot_doses": {"morning": "1"}}],
        )
        self.client.post(
            "/dose-logs/sync",
            json=[{
                "id": "log-del-a",
                "medication_id": "med-del-a",
                "scheduled_for": "2027-01-02T08:00:00+05:30",
                "slot": "morning",
                "dose_amount": "1",
                "status": "taken",
                "logged_at": "2027-01-02T08:02:00+05:30",
            }],
        )

        self._as_user("del_user_b", "del_b@example.com")
        self.client.post("/users/sync", json={"email": "del_b@example.com", "full_name": "User B"})
        self.client.post(
            "/meds/sync",
            json=[{"id": "med-del-b", "name": "Med B", "schedule_type": "daily", "slot_doses": {"night": "1"}}],
        )
        self.client.post(
            "/dose-logs/sync",
            json=[{
                "id": "log-del-b",
                "medication_id": "med-del-b",
                "scheduled_for": "2027-01-02T21:00:00+05:30",
                "slot": "night",
                "dose_amount": "1",
                "status": "skipped",
                "logged_at": "2027-01-02T21:05:00+05:30",
            }],
        )

        # Delete User A via DELETE /user
        self._as_user("del_user_a", "del_a@example.com")
        resp = self.client.delete("/user")
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertEqual(body["status"], "deleted")
        self.assertEqual(body["deleted_medications"], 1)
        self.assertEqual(body["deleted_dose_logs"], 1)
        self.assertEqual(body["deleted_user_profile"], 1)

        # User A data is completely erased
        self.assertEqual(self.client.get("/meds").json()["medications"], [])
        self.assertEqual(self.client.get("/dose-logs").json()["dose_logs"], [])
        self.assertEqual(self.client.get("/users/me").status_code, 404)

        # User B data is completely untouched
        self._as_user("del_user_b", "del_b@example.com")
        self.assertEqual(len(self.client.get("/meds").json()["medications"]), 1)
        self.assertEqual(len(self.client.get("/dose-logs").json()["dose_logs"]), 1)
        self.assertEqual(self.client.get("/users/me").status_code, 200)


if __name__ == "__main__":
    unittest.main()
