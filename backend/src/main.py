import os
os.environ["PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION"] = "python"

from fastapi import FastAPI, File, UploadFile, Form, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel
from typing import List, Optional
import tensorflow as tf
import numpy as np
from PIL import Image
import io
import json
import pandas as pd
import os
from src.gradcam import make_gradcam_heatmap, apply_gradcam, encode_image_to_base64
from src.rag import detect_red_flags, rag_engine
from src.schemas import DEFAULT_SLOT_TIMES, MedicationRecord
import pytesseract
import re

import requests
import random
import time
import logging
from dotenv import load_dotenv

load_dotenv(override=True)

logger = logging.getLogger("caresense")
logging.basicConfig(level=logging.INFO)

app = FastAPI(title="CareSense ML API")
GEMINI_API_KEY = os.environ.get("GEMINI_API_KEY", "").strip()

_DEFAULT_GEMINI_MODELS = [
    "gemini-3.5-flash-lite",
    "gemini-3.8-flash",
    "gemini-3.1-flash-lite",
]


def _get_gemini_model_chain():
    override = os.environ.get("GEMINI_MODEL", "").strip()
    if override:
        return [override] + [m for m in _DEFAULT_GEMINI_MODELS if m != override]
    return list(_DEFAULT_GEMINI_MODELS)


_TRANSIENT_STATUS_CODES = {429, 503}


def _generate_with_gemini_fallback(payload_gen: dict, max_retries_per_model: int = 2):
    models = _get_gemini_model_chain()
    last_error = "No Gemini models configured."

    for model_idx, model_name in enumerate(models):
        url_gen = (
            f"https://generativelanguage.googleapis.com/v1beta/models/"
            f"{model_name}:generateContent?key={GEMINI_API_KEY}"
        )

        for attempt in range(max_retries_per_model + 1):
            try:
                resp = requests.post(url_gen, json=payload_gen, timeout=30)
                status_code = resp.status_code
                try:
                    res_gen = resp.json()
                except ValueError:
                    res_gen = {}

                if status_code == 200 and "candidates" in res_gen and len(res_gen["candidates"]) > 0:
                    if model_idx > 0 or attempt > 0:
                        logger.info(
                            "Gemini request served by fallback/retry model='%s' (attempt %d/%d).",
                            model_name,
                            attempt + 1,
                            max_retries_per_model + 1,
                        )
                    else:
                        logger.info("Gemini request served by model='%s'.", model_name)
                    return res_gen, model_name, None

                error_msg = (
                    res_gen.get("error", {}).get("message")
                    if isinstance(res_gen, dict) and isinstance(res_gen.get("error"), dict)
                    else resp.text or f"HTTP {status_code}"
                )
                last_error = f"{model_name} (HTTP {status_code}): {error_msg}"

                if status_code in _TRANSIENT_STATUS_CODES and attempt < max_retries_per_model:
                    delay = (2 ** attempt) + random.uniform(0, 0.5)
                    logger.warning(
                        "Transient HTTP %d from model='%s' (attempt %d/%d). Retrying in %.2fs...",
                        status_code,
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                        delay,
                    )
                    time.sleep(delay)
                    continue

                if model_idx < len(models) - 1:
                    logger.warning(
                        "Model='%s' failed (%s). Falling back to next model='%s'.",
                        model_name,
                        last_error,
                        models[model_idx + 1],
                    )
                else:
                    logger.error("Model='%s' failed (%s). No fallback models left.", model_name, last_error)
                break

            except requests.RequestException as exc:
                last_error = f"{model_name} (network error): {exc}"
                if attempt < max_retries_per_model:
                    delay = (2 ** attempt) + random.uniform(0, 0.5)
                    logger.warning(
                        "Network error on model='%s' (attempt %d/%d): %s. Retrying in %.2fs...",
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                        exc,
                        delay,
                    )
                    time.sleep(delay)
                    continue
                if model_idx < len(models) - 1:
                    logger.warning(
                        "Model='%s' exhausted network retries (%s). Falling back to '%s'.",
                        model_name,
                        exc,
                        models[model_idx + 1],
                    )
                else:
                    logger.error("Model='%s' failed with network error: %s", model_name, exc)
                break

    return None, None, last_error

_PLACEHOLDER_KEYS = {
    "",
    "YOUR_GEMINI_API_KEY_HERE",
    "your_api_key_here",
    "your_gemini_api_key_here",
}


def has_valid_gemini_key() -> bool:
    return bool(GEMINI_API_KEY) and GEMINI_API_KEY not in _PLACEHOLDER_KEYS


app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


model = None
metadata_mean = None
metadata_std = None
label_classes = ['akiec', 'bcc', 'bkl', 'df', 'mel', 'nv', 'vasc']


@app.on_event("startup")
async def load_model_and_rag():
    global model
    base_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    model_path = os.path.join(base_dir, "outputs", "model_best.keras")
    if os.path.exists(model_path):
        model = tf.keras.models.load_model(model_path)
        logger.info("Model loaded successfully.")
    else:
        logger.warning("Model not found at %s. Please train the model first.", model_path)

    rag_engine.load(api_key=GEMINI_API_KEY if has_valid_gemini_key() else "")

@app.post("/screening/predict")
async def predict_lesion(
    file: UploadFile = File(...),
    age: float = Form(...),
    sex: str = Form(...),
    localization: str = Form(...)
):
    if model is None:
        raise HTTPException(status_code=503, detail="Model is not loaded.")
        
    try:
        contents = await file.read()
        img = Image.open(io.BytesIO(contents)).convert('RGB')
        img = img.resize((224, 224))
        img_array = tf.keras.preprocessing.image.img_to_array(img)
        img_array = tf.expand_dims(img_array, 0)
        img_array = tf.keras.applications.efficientnet.preprocess_input(img_array)
        
        metadata_input = np.zeros((1, 17))
        
        try:
            metadata_input[0, 0] = (float(age) - 51.86) / 16.96
            
            if sex.lower() == 'female':
                metadata_input[0, 1] = 1.0
            elif sex.lower() == 'male':
                metadata_input[0, 2] = 1.0
                
            locs = ['abdomen', 'back', 'chest', 'ear', 'face', 'foot', 'genital', 'hand', 'lower extremity', 'neck', 'scalp', 'trunk', 'unknown', 'upper extremity']
            loc_val = localization.lower()
            if loc_val in locs:
                idx = locs.index(loc_val)
                if 3 + idx < 17:
                    metadata_input[0, 3 + idx] = 1.0
        except Exception as e:
            print("Metadata mapping error:", e)
        
        metadata_tensor = tf.convert_to_tensor(metadata_input, dtype=tf.float32)
        predictions = model({'image_input': img_array, 'metadata_input': metadata_tensor}, training=False).numpy()
        
        preds_sum = np.sum(predictions[0])
        if preds_sum < 0.9 or preds_sum > 1.1:
            e_x = np.exp(predictions[0] - np.max(predictions[0]))
            predictions[0] = e_x / e_x.sum(axis=0)
            
        confidence = float(np.max(predictions[0]))
        predicted_class_idx = np.argmax(predictions[0])
        predicted_class = label_classes[predicted_class_idx]
        
        temp_img_path = "temp_uploaded.jpg"
        img.save(temp_img_path)
        
        heatmap = make_gradcam_heatmap(img_array, metadata_input, model, "top_activation", pred_index=predicted_class_idx)
        superimposed_img = apply_gradcam(temp_img_path, heatmap, alpha=0.5)
        heatmap_base64 = encode_image_to_base64(superimposed_img)
        
        if os.path.exists(temp_img_path):
            os.remove(temp_img_path)
        
        high_risk = ['mel', 'bcc', 'akiec']
        risk_tier = "High" if predicted_class in high_risk else "Low/Moderate"
        
        return {
            "prediction": predicted_class,
            "confidence": round(confidence, 4),
            "risk_tier": risk_tier,
            "message": "Please consult a dermatologist for high-risk predictions.",
            "heatmap_base64": heatmap_base64
        }
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))

_DOSAGE_PATTERN = re.compile(
    r'^(?:tab\.?|cap\.?|syr\.?|inj\.?)?\s*([A-Za-z][A-Za-z0-9\-]*(?:\s+[A-Za-z0-9]+)?)\s+(\d+(?:\.\d+)?\s*(?:mg|mcg|g|ml|iu|tabs?|caps?))\b',
    re.IGNORECASE,
)
_PREFIX_NO_DOSAGE_PATTERN = re.compile(
    r'^(?:tab\.?|cap\.?|syr\.?|inj\.?)\s+([A-Za-z][A-Za-z0-9\-]*(?:\s+[A-Za-z0-9]+)?)',
    re.IGNORECASE,
)
_DURATION_DAYS_PATTERN = re.compile(
    r'(?:for|x)\s*(\d+)\s*(?:days?|d)\b|\b(\d+)\s*days?\b',
    re.IGNORECASE,
)
_DURATION_WEEKS_PATTERN = re.compile(
    r'(?:for|x)?\s*(\d+)\s*weeks?\b',
    re.IGNORECASE,
)

# Fraction/decimal token such as "1/2", "1/4", "0.5", "1", "2", "0"
_DOSE_TOK = r'(?:\d+/\d+|\d+(?:\.\d+)?)'
_FOUR_SLOT_PATTERN = re.compile(
    rf'(?<![\w/])({_DOSE_TOK})\s*-\s*({_DOSE_TOK})\s*-\s*({_DOSE_TOK})\s*-\s*({_DOSE_TOK})(?![\w/])'
)
_THREE_SLOT_PATTERN = re.compile(
    rf'(?<![\w/])({_DOSE_TOK})\s*-\s*({_DOSE_TOK})\s*-\s*({_DOSE_TOK})(?![\w/])'
)
_UNSUPPORTED_CADENCE_PATTERN = re.compile(
    r'\b(once\s+(?:a\s+)?weekly?|every\s+week|weekly|twice\s+(?:a\s+)?week|'
    r'alternate\s+days?|every\s+other\s+day|every\s+48\s*(?:hours?|hrs?)|q48h)\b',
    re.IGNORECASE,
)
_AS_NEEDED_PATTERN = re.compile(
    r'\b(sos|prn|as\s+needed|when\s+required|if\s+needed|as\s+required)\b',
    re.IGNORECASE,
)


def _normalize_dose_amount(raw: str) -> Optional[str]:
    raw = raw.strip()
    if '/' in raw:
        parts = raw.split('/')
        if len(parts) == 2:
            try:
                num = float(parts[0])
                den = float(parts[1])
                if den == 0:
                    return None
                val = num / den
            except ValueError:
                return None
        else:
            return None
    else:
        try:
            val = float(raw)
        except ValueError:
            return None

    if val <= 0:
        return None
    if val.is_integer():
        return str(int(val))
    return f"{val:g}"


def _parse_meal_timing(text: str) -> str:
    lower = text.lower()
    if re.search(r'\b(before\s+(?:meal|food|breakfast|lunch|dinner)|before|ac)\b', lower):
        return "before_meal"
    if re.search(r'\b(with\s+(?:meal|food))\b', lower):
        return "with_meal"
    if re.search(r'\b(after\s+(?:meal|food|breakfast|lunch|dinner)|after|pc)\b', lower):
        return "after_meal"
    return "any"


def _parse_schedule(freq_text: str):
    """
    Returns (schedule_type, slot_doses, frequency_raw, warning_note).
    NEVER defaults unreadable, SOS/PRN, or unsupported cadences to morning.
    """
    cleaned = freq_text.strip()
    lower = cleaned.lower()

    # 1. Unsupported cadences (weekly, alternate-day, every 48 hours)
    unsup_match = _UNSUPPORTED_CADENCE_PATTERN.search(cleaned)
    if unsup_match:
        return (
            "unsupported_cadence",
            {},
            unsup_match.group(0).strip(),
            f"Unsupported cadence ('{unsup_match.group(0).strip()}'). "
            "Automatic reminders are disabled—please review and configure manually.",
        )

    # 2. As needed (SOS / PRN)
    sos_match = _AS_NEEDED_PATTERN.search(cleaned)
    if sos_match:
        return ("as_needed", {}, sos_match.group(0).strip(), None)

    # 3. 4-slot numeric shorthand (e.g., 1-1-1-1, 0.5-0-0.5-1)
    four_match = _FOUR_SLOT_PATTERN.search(cleaned)
    if four_match:
        slot_names = ("morning", "afternoon", "evening", "night")
        slot_doses = {}
        for slot_name, tok in zip(slot_names, four_match.groups()):
            amt = _normalize_dose_amount(tok)
            if amt is not None:
                slot_doses[slot_name] = amt
        if slot_doses:
            return ("daily", slot_doses, four_match.group(0).strip(), None)

    # 4. 3-slot numeric shorthand (e.g., 1-0-1, 1/2-0-1, 0.5-0-1)
    three_match = _THREE_SLOT_PATTERN.search(cleaned)
    if three_match:
        slot_names = ("morning", "afternoon", "night")
        slot_doses = {}
        for slot_name, tok in zip(slot_names, three_match.groups()):
            amt = _normalize_dose_amount(tok)
            if amt is not None:
                slot_doses[slot_name] = amt
        if slot_doses:
            return ("daily", slot_doses, three_match.group(0).strip(), None)

    # 5. Word abbreviations (strict word boundaries)
    abbrev_patterns = [
        (r'\b(qid|four\s+times(?:\s+a\s+day)?)\b', {"morning": "1", "afternoon": "1", "evening": "1", "night": "1"}),
        (r'\b(tds|tid|three\s+times(?:\s+a\s+day)?|thrice(?:\s+a\s+day)?)\b', {"morning": "1", "afternoon": "1", "night": "1"}),
        (r'\b(bd|bid|twice(?:\s+a\s+day)?|two\s+times(?:\s+a\s+day)?)\b', {"morning": "1", "night": "1"}),
        (r'\b(hs|qhs|bedtime|at\s+night|night)\b', {"night": "1"}),
        (r'\b(evening)\b', {"evening": "1"}),
        (r'\b(afternoon|lunch|noon)\b', {"afternoon": "1"}),
        (r'\b(od|qd|once\s+(?:daily|a\s+day)|morning)\b', {"morning": "1"}),
    ]
    for pattern, doses in abbrev_patterns:
        m = re.search(pattern, lower)
        if m:
            raw_token = cleaned[m.start():m.end()].strip()
            return ("daily", dict(doses), raw_token, None)

    # 6. Unreadable / missing frequency -> needs_review (0 slots, NEVER morning)
    return (
        "needs_review",
        {},
        cleaned if cleaned else None,
        "Frequency could not be confidently recognized. Please select schedule slots or mark as SOS before saving.",
    )


def parse_prescription_text(text: str):
    """Parse OCR text into locked MedicationRecord dicts without fabricating defaults."""
    if not text or not text.strip():
        return []

    medicines = []
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue

        dosage: Optional[str] = None
        match = _DOSAGE_PATTERN.search(line)
        if match:
            name = re.sub(r'\s+', ' ', match.group(1)).strip()
            dosage = re.sub(r'\s+', ' ', match.group(2)).strip()
            rest = line[match.end():]
        else:
            prefix_match = _PREFIX_NO_DOSAGE_PATTERN.search(line)
            if not prefix_match:
                continue
            name = re.sub(r'\s+', ' ', prefix_match.group(1)).strip()
            rest = line[prefix_match.end():]

        duration_days: Optional[int] = None
        duration_span = None
        days_match = _DURATION_DAYS_PATTERN.search(rest)
        if days_match:
            duration_days = int(days_match.group(1) or days_match.group(2))
            duration_span = days_match.group(0)
        else:
            weeks_match = _DURATION_WEEKS_PATTERN.search(rest)
            if weeks_match:
                duration_days = int(weeks_match.group(1)) * 7
                duration_span = weeks_match.group(0)

        freq_text = rest
        if duration_span:
            freq_text = freq_text.replace(duration_span, "")
        freq_text = re.sub(r'^[\s,\-–:]+|[\s,\-–:]+$', '', freq_text).strip()

        meal_timing = _parse_meal_timing(freq_text)
        # Strip meal-timing words before frequency matching so they don't pollute frequency_raw
        freq_clean = re.sub(
            r'\b(before|after|with)\s+(?:meal|food|breakfast|lunch|dinner)\b|\b(ac|pc)\b',
            '',
            freq_text,
            flags=re.IGNORECASE,
        )
        freq_clean = re.sub(r'\s+', ' ', re.sub(r'^[\s,\-–:]+|[\s,\-–:]+$', '', freq_clean)).strip()

        schedule_type, slot_doses, frequency_raw, warning_note = _parse_schedule(freq_clean)

        if schedule_type == "as_needed":
            duration_days = None

        unclear_fields = []
        if dosage is None:
            unclear_fields.append("dosage")
        if schedule_type in ("needs_review", "unsupported_cadence"):
            unclear_fields.append("schedule")
        if schedule_type != "as_needed" and duration_days is None:
            unclear_fields.append("duration_days")

        record = MedicationRecord(
            name=name.title(),
            dosage=dosage,
            frequency_raw=frequency_raw,
            schedule_type=schedule_type,
            slot_doses=slot_doses,
            slot_times=dict(DEFAULT_SLOT_TIMES),
            meal_timing=meal_timing,
            duration_days=duration_days,
            start_date=None,
            unclear_fields=unclear_fields,
            warning_note=warning_note,
        )
        medicines.append(record.model_dump())

    return medicines


@app.post("/meds/extract")
async def extract_meds_from_image(file: UploadFile = File(...)):
    try:
        contents = await file.read()
        img = Image.open(io.BytesIO(contents))
    except Exception:
        raise HTTPException(
            status_code=400,
            detail="Invalid image file. Please upload a clear prescription photo.",
        )

    try:
        text = pytesseract.image_to_string(img)
    except pytesseract.TesseractNotFoundError:
        raise HTTPException(
            status_code=503,
            detail="OCR engine (Tesseract) is not installed or available on the server.",
        )
    except Exception as e:
        raise HTTPException(
            status_code=422,
            detail=f"Failed to read text from the prescription image: {str(e)}",
        )

    if not text or not text.strip():
        raise HTTPException(
            status_code=422,
            detail="No readable text was found in this image. Please upload a clearer, well-lit photo.",
        )

    medicines = parse_prescription_text(text)
    if not medicines:
        raise HTTPException(
            status_code=422,
            detail="No medications with recognizable dosages (e.g., '500 mg') were found. Please upload a clearer photo or add medications manually.",
        )

    return {"medicines": medicines, "raw_text": text.strip()}

@app.get("/health")
def health_check():
    return {"status": "ok", "model_loaded": model is not None}

class ChatRequest(BaseModel):
    message: str
    category: Optional[str] = None
    screening_context: Optional[dict] = None
    medications_context: Optional[List[dict]] = None
    history: Optional[List[dict]] = None


_SYSTEM_PROMPT = (
    "You are CareSense, a grounded Dermatology and Medication Support Assistant. "
    "Answer strictly using the retrieved knowledge base excerpts and any user context provided below. "
    "Do NOT invent facts, diagnoses, or citations not present in the context. "
    "Never diagnose medical conditions, never prescribe medications, and never advise changing dosages. "
    "Keep responses clear, concise, and easy to understand. "
    "Always remind the user to consult a qualified doctor, dermatologist, or pharmacist for medical advice. "
    "If the user reports urgent red-flag symptoms (such as trouble breathing, facial/throat swelling, "
    "severe allergic reaction, uncontrolled bleeding, or suspected overdose), clearly advise seeking "
    "immediate emergency medical care first.\n\n"
    "Respond ONLY with a valid JSON object matching this schema:\n"
    '{"reply": "Concise, helpful answer in plain text without markdown * or #.", '
    '"follow_ups": ["Short follow-up 1?", "Short follow-up 2?", "Short follow-up 3?"]}\n'
    "Rules for follow_ups:\n"
    "- Provide 2 to 3 short questions (each <= 10 words).\n"
    "- Keep them directly relevant to the conversation, retrieved context, screening_context, or medications_context.\n"
    "- Align them with CareSense topics (dermatology screening, Grad-CAM, prescriptions/medications, or dermatologist prep).\n"
    "- Keep them non-diagnostic and do NOT repeat the user's last question."
)


def _format_history(history: Optional[List[dict]], max_messages: int = 6) -> str:
    if not history:
        return ""
    lines = []
    for item in history[-max_messages:]:
        if not isinstance(item, dict):
            continue
        raw_role = str(item.get("role") or item.get("sender") or "").strip().lower()
        role_label = "User" if raw_role == "user" else "Assistant"
        text = str(item.get("text") or "").strip()
        if text:
            lines.append(f"{role_label}: {text}")
    if not lines:
        return ""
    return "RECENT CONVERSATION HISTORY:\n" + "\n".join(lines)


def _sanitize_follow_ups(raw_follow_ups, last_user_message: str = "") -> List[str]:
    if not isinstance(raw_follow_ups, list):
        return []
    last_norm = re.sub(r"\s+", " ", last_user_message.strip().lower())
    seen = set()
    cleaned: List[str] = []
    for item in raw_follow_ups:
        if not isinstance(item, str):
            continue
        q = item.replace("*", "").replace("#", "").strip()
        q = re.sub(r"\s+", " ", q)
        if not q:
            continue
        norm = q.lower()
        if norm == last_norm or norm in seen:
            continue
        seen.add(norm)
        cleaned.append(q)
        if len(cleaned) >= 3:
            break
    return cleaned


def _parse_gemini_chat_json(raw_text: str, last_user_message: str = ""):
    """Parse Gemini JSON output {'reply', 'follow_ups'} with safe plain-text fallback."""
    if not raw_text:
        return "", []

    candidate = raw_text.strip()
    if candidate.startswith("```"):
        candidate = re.sub(r"^```(?:json)?\s*", "", candidate, flags=re.IGNORECASE)
        candidate = re.sub(r"\s*```$", "", candidate).strip()

    try:
        parsed = json.loads(candidate)
        if isinstance(parsed, dict):
            reply = str(parsed.get("reply") or "").replace("*", "").replace("#", "").strip()
            follow_ups = _sanitize_follow_ups(parsed.get("follow_ups"), last_user_message)
            if reply:
                return reply, follow_ups
    except (ValueError, TypeError):
        pass

    # Safe fallback if model returns plain text instead of JSON.
    fallback_reply = raw_text.replace("*", "").replace("#", "").strip()
    return fallback_reply, []


def _format_user_context(
    screening_context: Optional[dict],
    medications_context: Optional[List[dict]],
) -> str:
    sections = []
    if screening_context:
        details = ", ".join(
            f"{k}: {v}" for k, v in screening_context.items() if v is not None
        )
        if details:
            sections.append(f"USER SCREENING CONTEXT:\n{details}")

    if medications_context:
        med_lines = []
        for med in medications_context:
            if not isinstance(med, dict):
                continue
            parts = []
            for key in ("name", "dosage", "frequency", "meal_timing", "duration_days", "schedules"):
                val = med.get(key)
                if val not in (None, "", []):
                    parts.append(f"{key}={val}")
            if parts:
                med_lines.append("- " + ", ".join(parts))
        if med_lines:
            sections.append("USER ACTIVE MEDICATIONS CONTEXT:\n" + "\n".join(med_lines))

    return "\n\n".join(sections)


@app.post("/chat")
async def chat_with_ai(request: ChatRequest):
    user_message = request.message.strip()
    if not user_message:
        raise HTTPException(status_code=400, detail="Message cannot be empty.")

    if not has_valid_gemini_key():
        raise HTTPException(
            status_code=503,
            detail="GEMINI_API_KEY is not configured. Please set it in backend/.env and restart the server.",
        )

    is_urgent = detect_red_flags(user_message)
    if not rag_engine.chunks:
        rag_engine.load(api_key=GEMINI_API_KEY)

    retrieved_chunks = rag_engine.retrieve(
        query=user_message,
        top_k=3,
        category=request.category,
        api_key=GEMINI_API_KEY,
    )
    sources = [chunk.to_source_dict() for chunk in retrieved_chunks]

    if retrieved_chunks:
        kb_context = "\n\n---\n\n".join(
            f"[{c.title} | category={c.category} | source={c.source_file}]\n{c.content}"
            for c in retrieved_chunks
        )
    else:
        kb_context = "No matching knowledge base excerpts were found for this query."

    user_context_block = _format_user_context(
        request.screening_context,
        request.medications_context,
    )

    prompt_parts = [f"RETRIEVED KNOWLEDGE BASE:\n{kb_context}"]
    if user_context_block:
        prompt_parts.append(user_context_block)
    history_block = _format_history(request.history, max_messages=6)
    if history_block:
        prompt_parts.append(history_block)
    if is_urgent:
        prompt_parts.append(
            "URGENT FLAG: The user's message contains potential emergency red-flag symptoms. "
            "Prioritize advising immediate emergency medical care."
        )
    prompt_parts.append(f"USER QUESTION:\n{user_message}")

    payload_gen = {
        "system_instruction": {"parts": [{"text": _SYSTEM_PROMPT}]},
        "contents": [{"parts": [{"text": "\n\n".join(prompt_parts)}]}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": {
                "type": "OBJECT",
                "properties": {
                    "reply": {"type": "STRING"},
                    "follow_ups": {
                        "type": "ARRAY",
                        "items": {"type": "STRING"},
                    },
                },
                "required": ["reply", "follow_ups"],
            },
        },
    }
    res_gen, used_model, err_detail = _generate_with_gemini_fallback(payload_gen)

    if res_gen is not None:
        raw_answer = res_gen["candidates"][0]["content"]["parts"][0]["text"]
        answer, follow_ups = _parse_gemini_chat_json(raw_answer, last_user_message=user_message)
        return {
            "reply": answer,
            "follow_ups": follow_ups,
            "sources": sources,
            "is_urgent": is_urgent,
            "model_used": used_model,
        }

    logger.error("All Gemini fallback models failed: %s", err_detail)
    raise HTTPException(
        status_code=503,
        detail=f"All AI models are temporarily unavailable. Please try again shortly. ({err_detail})",
    )
