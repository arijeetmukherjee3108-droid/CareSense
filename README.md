# CareSense

CareSense is a cross-platform AI health companion built with **Flutter**, **FastAPI**, **Neon Postgres**, **Firebase Auth**, and **Google Gemini**. It combines experimental skin-lesion visual screening, structured prescription extraction with smart medication reminders, and a context-aware RAG health assistant.

> **Medical Disclaimer:** CareSense is an informational research preview only — not a medical device and not a substitute for professional medical advice, diagnosis, or treatment.

---

## Architecture Highlights

### Phase 1 — Skin Screening, Grad-CAM & RAG First-Aid Chat
- **Skin Spot Check (`backend/src/routers/skin.py`):** Lazy-loaded **EfficientNetB0** backbone fine-tuned on the **HAM10000** dermoscopic dataset fused with a 17-dim patient metadata vector (age, biological sex, body localization). Returns predicted class (`akiec`, `bcc`, `bkl`, `df`, `mel`, `nv`, `vasc`), confidence, and risk tier (`High` vs `Low/Moderate`).
- **Explainability (`backend/src/gradcam.py`):** Non-mutating **pre-softmax Vanilla Grad-CAM** with `INTER_CUBIC` upsampling, proportional odd Gaussian smoothing, gamma shaping (`0.85`), and continuous `TURBO` thermal blending onto the untouched original image.
- **Deployment Split:** Controlled by `ENABLE_SKIN_SCREENING` (default `true` locally; `false` on memory-constrained cloud hosts so FastAPI boots cleanly without TensorFlow and returns HTTP `503` `SCREENING_DISABLED`).
- **Context-Aware AI Chat (`backend/src/routers/chat.py`):** Gemini + local RAG knowledge base (`backend/kb/`) supporting optional `My meds: On/Off` and attached skin screening result context chips.

### Phase 2 — Hybrid Vision + Deterministic OCR Prescription Pipeline
- **Primary Extractor (`backend/src/services/extraction.py`):** Gemini Vision direct structured output (`temperature=0.0`, strict `responseSchema`) with conditional OpenCV preprocessing (mild LAB CLAHE + light unsharp mask applied only to shadowed/blurred mobile photos).
- **Domain Hardening:**
  - **Brand-embedded strength fallback:** Infers strength from Indian brand names when omitted (e.g., `Dolo-650` → `650 mg`, `Augmentin 625 Duo` → `625 mg`, `Ecosprin-75` → `75 mg`, `Uprise-D3 60K` → `60000 IU`).
  - **Fractional & afternoon-only schedules:** Parses `0-0-0.5`, `0-1-0`, `1/2 tab HS`, and similar notations as valid `daily` schedules (never falsely flagged `needs_review`).
  - **Duration normalization:** Converts weeks (`1 wk` → `7`, `2 weeks` → `14`) and months (`1 month` → `30`) to integer `duration_days`.
  - **Lazy OCR Gap-Filler (`_backfill_from_ocr`):** Runs local `pytesseract` + `parse_prescription_text` **only** when a Vision-extracted medication has a missing dosage/duration, `needs_review` schedule, or single daily slot. Uses fuzzy matching (`SequenceMatcher ≥ 0.80`) with strictly additive rules (including the strict-superset rule for dropped `BD`/`TDS` slots) and never injects new drugs.

### Phase 3 — Calibrated 3-Zone DullRazor Band-Pass Hair-Removal Gate
- **Production Service (`backend/src/services/hair_removal.py`):**
  - Morphological Black-Hat with an **`11×11` `cv2.MORPH_CROSS`** kernel, **`blackhat_threshold=28`**, `3×3` dilation, and **`cv2.INPAINT_TELEA` (`inpaintRadius=3`)**.
  - **3-zone band-pass gate** (`apply_hair_bandpass_gate`):
    - **`clean`** (`hair_ratio < 0.015`): Skips inpainting (`0.0%` applied, untouched copy, `quality_warning = null`).
    - **`moderate`** (`0.015 ≤ hair_ratio ≤ 0.15`): Applies Telea inpainting for inference & Grad-CAM (`hair_removal_applied = true`); thermal overlay is blended onto the untouched original photo.
    - **`heavy_occlusion`** (`hair_ratio > 0.15`): Skips inpainting to avoid over-smoothing artifacts (`hair_removal_applied = false`) and returns a retake `quality_warning` surfaced in `ResultScreen`.
- **Reproducible 12-Sample Stress-Test Ablation** (`backend/benchmarks/skin_ablation/results/ABLATION_REPORT.md`, vs. hairless `raw` reference):

| Occlusion | Condition | Top-1 Consistency | Prob L1 Drift | Grad-CAM Cosine Sim | Applied % | Mean / p95 ms |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: |
| `none` | `raw` | 100.0% | 0.0000 | 1.0000 | 0.0% | 0.0 / 0.0 |
| `none` | **`dullrazor_bandpass`** | **100.0%** | **0.0000** | **1.0000** | **0.0%** | **0.2 / 0.4** |
| `moderate` | `raw` | 50.0% | 0.7894 | 0.3011 | 0.0% | 0.0 / 0.0 |
| `moderate` | **`dullrazor_bandpass`** | **66.7%** | **0.3004** | **0.9074** | **100.0%** | **11.2 / 20.4** |
| `heavy` | `raw` | 58.3% | 0.6176 | 0.3549 | 0.0% | 0.0 / 0.0 |
| `heavy` | `dullrazor_always` | 50.0% | 0.7717 | 0.3985 | 100.0% | 28.8 / 38.4 |
| `heavy` | **`dullrazor_bandpass`** | **58.3%** | **0.6176** | **0.3549** | **0.0%** | **0.4 / 0.6** |

### Frontend (Flutter / Sage & Cream)
- **4-tab swipeable shell:** `Home`, `Meds`, `AI Chat`, and `Profile` with persistent `PageView` tab caching and GPU-accelerated sliding dock.
- **Offline-first sync:** Firebase Auth + Neon Postgres sync with local UUID tombstones (`pending_deleted_med_ids`) preventing deleted medications from resurrecting across syncs.
- **Full data erasure:** Two-step `DELETE` confirmation dialog clears cloud `DoseLogDB`, `MedicationDB`, and `UserDB` rows plus all local screenings, prescriptions, schedules, alarms, and cached profile fields.
- **Centralized API config:** `frontend/lib/core/api_constants.dart` defaults to `http://127.0.0.1:8000` and supports compile-time override via `--dart-define=API_BASE_URL=https://...` (plus long-pressing the Profile avatar for runtime overrides).

---

## Active FastAPI Endpoints (16)

| Category | Method & Path | Purpose |
| :--- | :--- | :--- |
| Core | `GET /` | Service info |
| Core | `GET /health` | DB connectivity, auth & skin screening availability |
| Auth & Profile | `POST /users/sync` | Idempotent Firebase user sync |
| Auth & Profile | `GET /users/me` | Fetch authenticated user's profile |
| Auth & Profile | `PUT /users/profile` | Create/update health profile fields |
| Auth & Profile | `DELETE /user/data` | Permanently delete user's dose logs, medications & profile row |
| Medications | `POST /meds/extract` | Hybrid Gemini Vision + OCR prescription extraction |
| Medications | `GET /meds` | List authenticated user's medications |
| Medications | `POST /meds/sync` | Idempotent UUID upsert sync for medications |
| Medications | `DELETE /meds/{med_id}` | Delete a medication and its dose logs |
| Dose Logs | `GET /dose-logs` | List authenticated user's dose logs |
| Dose Logs | `POST /dose-logs/sync` | Idempotent UUID upsert sync for dose logs |
| AI Chat | `POST /chat` | Gemini + RAG health assistant with optional meds/skin context |
| Skin Screening | `GET /screening/status` | Report whether local TensorFlow screening is enabled |
| Skin Screening | `POST /screening/predict` | Band-pass DullRazor + EfficientNetB0 + Grad-CAM prediction |
| Skin Screening | `POST /predict` | Backward-compatible alias for `/screening/predict` |

---

## How to Run Locally

### Prerequisites
- Python 3.10+
- Flutter SDK (3.x)
- Tesseract OCR installed (for the lazy OCR gap-filler & offline benchmark baseline)

### 1. Start the Backend
```bash
cd backend
pip install -r requirements.txt
# Optional for local skin screening:
pip install -r requirements-local-ml.txt

# Copy .env.example to .env and configure your keys (never commit .env!)
cp .env.example .env
# Required: GEMINI_API_KEY=...
# Optional: DATABASE_URL=..., ENABLE_SKIN_SCREENING=true

uvicorn src.main:app --host 0.0.0.0 --port 8000
```

### 2. Connect an Android Device via USB
```bash
adb reverse tcp:8000 tcp:8000
```
`ApiConstants` defaults to `http://127.0.0.1:8000`, so the app talks directly to your local FastAPI server over USB.

For production/cloud builds, override at compile time:
```bash
flutter build apk --dart-define=API_BASE_URL=https://your-backend.example.com
```
*(You can also long-press your avatar on the **Profile** tab to update the API base URL at runtime.)*

### 3. Run the Flutter App
```bash
cd frontend
flutter pub get
flutter run
```

### 4. Run Tests & Benchmarks
```bash
# Backend unit/API tests
cd backend && pytest -q

# Prescription extraction benchmark (offline baseline / full Gemini Vision)
python benchmarks/prescription_eval/run_benchmark.py --mode ocr-only --tier all
python benchmarks/prescription_eval/run_benchmark.py --mode full --tier all --delay 1.0

# Skin screening DullRazor ablation
python benchmarks/skin_ablation/run_ablation.py --mode stress-test --limit 12 --save-visuals

# Frontend analyzer & tests
cd frontend && flutter analyze && flutter test
```

---

## AI Assistance Disclosure

Large Language Models (LLMs) were used during development to assist with Flutter/Dart UI patterns, FastAPI integrations, ML pipeline prototyping, and automated test authoring. All generated code, safety rules, and evaluation outputs were reviewed, integrated, and verified by the developer.
