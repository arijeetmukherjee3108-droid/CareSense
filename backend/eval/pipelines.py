"""Three prescription extraction pipelines returning locked MedicationRecord dicts.

Pipelines:
  A (tesseract_regex) : Tesseract OCR -> parse_prescription_text() baseline
  B (ocr_gemini_text) : OpenCV preprocess -> Tesseract raw OCR -> Gemini JSON schema
  C (gemini_vision)   : Direct prescription image -> Gemini Vision JSON schema
"""

from __future__ import annotations

import base64
import json
import logging
import os
import random
import re
import sys
import time
from pathlib import Path
from typing import Any, Dict, List, Literal, Optional, Tuple

import cv2
import numpy as np
import pytesseract
import requests
from dotenv import load_dotenv
from PIL import Image
from pydantic import BaseModel, Field

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

os.environ.setdefault("KERAS_HOME", str(BACKEND_DIR / "eval" / "results" / ".keras_tmp"))

load_dotenv(BACKEND_DIR / ".env", override=True)

from src.main import (  # noqa: E402
    _get_gemini_model_chain,
    has_valid_gemini_key,
    parse_prescription_text,
)
from src.schemas import DEFAULT_SLOT_TIMES, MedicationRecord  # noqa: E402

logger = logging.getLogger("caresense.eval.pipelines")

_TRANSIENT_STATUS_CODES = {429, 503}


class FlatMedicationItem(BaseModel):
    """Flat structured-output schema for Gemini (avoids nested free-form maps)."""

    name: str
    dosage: Optional[str] = None
    frequency_raw: Optional[str] = None
    schedule_type: Literal["daily", "as_needed", "unsupported_cadence", "needs_review"]
    morning_dose: Optional[str] = None
    afternoon_dose: Optional[str] = None
    evening_dose: Optional[str] = None
    night_dose: Optional[str] = None
    meal_timing: Literal["before_meal", "after_meal", "with_meal", "any"] = "any"
    duration_days: Optional[int] = None
    unclear_fields: List[str] = Field(default_factory=list)
    warning_note: Optional[str] = None


class FlatPrescriptionOutput(BaseModel):
    medicines: List[FlatMedicationItem] = Field(default_factory=list)


_GEMINI_RESPONSE_SCHEMA: Dict[str, Any] = {
    "type": "OBJECT",
    "properties": {
        "medicines": {
            "type": "ARRAY",
            "description": "Every medication line or table row printed on the prescription.",
            "items": {
                "type": "OBJECT",
                "properties": {
                    "name": {
                        "type": "STRING",
                        "description": (
                            "Drug or brand name ONLY. Exclude dosage-form prefixes "
                            "(Tab., Tablet, Cap., Capsule, Syp., Syrup, Inj.). "
                            "Do NOT append separate strength units like '400 mg' or '500mg' "
                            "unless the bare number is part of the printed brand name itself "
                            "(e.g., 'Dolo 650', 'Telma 40', 'Glycomet 500', 'Augmentin 625 Duo')."
                        ),
                    },
                    "dosage": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Drug strength per unit ONLY (e.g., '500 mg', '40 mg', '625 mg', '60000 IU'), "
                            "or null if no strength is printed. NEVER put daily tablet count "
                            "(like '1', '2.5', '4') in dosage."
                        ),
                    },
                    "frequency_raw": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Exact verbatim frequency shorthand printed on the prescription "
                            "(e.g., '1-0-1', '1-1/2-1', 'QID', 'TDS', 'BD', 'OD', 'HS', 'SOS', 'once weekly'), "
                            "or null if missing/unreadable. Do NOT put meal timing like 'AC'/'PC' here."
                        ),
                    },
                    "schedule_type": {
                        "type": "STRING",
                        "enum": ["daily", "as_needed", "unsupported_cadence", "needs_review"],
                        "description": (
                            "'daily' for standard daily frequencies/shorthands; "
                            "'as_needed' for SOS/PRN/'as needed'; "
                            "'unsupported_cadence' for weekly, alternate-day, or every-48-hour regimens; "
                            "'needs_review' when frequency is missing or unreadable."
                        ),
                    },
                    "morning_dose": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Morning per-slot unit QUANTITY/COUNT only (e.g., '1', '0.5', '2'), "
                            "or null if not taken in the morning. NEVER put mg/ml/IU strength here."
                        ),
                    },
                    "afternoon_dose": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Afternoon per-slot unit QUANTITY/COUNT only (e.g., '1', '0.5', '2'), "
                            "or null if not taken in the afternoon. NEVER put mg/ml/IU strength here."
                        ),
                    },
                    "evening_dose": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Evening per-slot unit QUANTITY/COUNT only, used ONLY for 4-part notation "
                            "(A-B-C-D) or QID. Keep null for 3-part notation (A-B-C). NEVER put mg/ml strength here."
                        ),
                    },
                    "night_dose": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Night/bedtime per-slot unit QUANTITY/COUNT only (e.g., '1', '0.5', '2'), "
                            "or null if not taken at night. NEVER put mg/ml/IU strength here."
                        ),
                    },
                    "meal_timing": {
                        "type": "STRING",
                        "enum": ["before_meal", "after_meal", "with_meal", "any"],
                        "description": (
                            "Meal instruction: 'before_meal' (AC / before food / before breakfast), "
                            "'after_meal' (PC / after meals / after food), 'with_meal' (with food), or 'any'."
                        ),
                    },
                    "duration_days": {
                        "type": "INTEGER",
                        "nullable": True,
                        "description": (
                            "Integer number of days (convert weeks to days * 7), "
                            "or null if omitted or if schedule_type is 'as_needed'. Never invent a default like 5."
                        ),
                    },
                    "unclear_fields": {
                        "type": "ARRAY",
                        "items": {"type": "STRING"},
                        "description": (
                            "List of missing/ambiguous field names among 'dosage', 'schedule', 'duration_days'."
                        ),
                    },
                    "warning_note": {
                        "type": "STRING",
                        "nullable": True,
                        "description": "Brief explanation when schedule_type is 'unsupported_cadence' or 'needs_review'.",
                    },
                },
                "required": ["name", "schedule_type", "meal_timing", "unclear_fields"],
            },
        }
    },
    "required": ["medicines"],
}

_EXTRACTION_SYSTEM_RULES = (
    "Extract EVERY medication line or row on this prescription—both numbered bullet lists and multi-column tables. "
    "Follow these rules strictly:\n"
    "- 3-part Indian notation (A-B-C, e.g., 1-0-1, 1-1/2-1, 0-0-1): always maps to morning=A, afternoon=B, night=C, evening=null. "
    "Use evening ONLY for 4-part notation (A-B-C-D) or QID.\n"
    "- Abbreviations: OD -> morning '1'; BD -> morning '1', night '1'; TDS -> morning '1', afternoon '1', night '1'; "
    "QID -> all 4 slots '1'; HS -> night '1'.\n"
    "- Safety rules: SOS/PRN/'as needed' -> schedule_type='as_needed', all 4 slot doses null, duration_days=null. "
    "Weekly / alternate-day / every 48 hours -> schedule_type='unsupported_cadence', all 4 slot doses null. "
    "Missing/unreadable frequency (including meal-only tokens like AC/PC with no frequency) -> schedule_type='needs_review', "
    "all 4 slot doses null (never default to morning).\n"
    "- Do NOT invent missing dosage, frequency, or duration. Use decimal strings for fractions (e.g., '1/2' -> '0.5')."
)

_LEADING_FORM_PREFIX_RE = re.compile(
    r'^(?:tab\.?|tablet|cap\.?|capsule|syr\.?|syrup|syp\.?|inj\.?|injection)\s+',
    re.IGNORECASE,
)
_STRENGTH_UNIT_RE = re.compile(r'^\s*\d+(?:\.\d+)?\s*(?:mg|mcg|g|ml|iu)\s*$', re.IGNORECASE)
_STANDARD_SINGLE_UNIT_FREQS = re.compile(
    r'^(?:od|qd|bd|bid|tds|tid|qid|hs|qhs|once(?:\s+daily|\s+a\s+day)?|twice(?:\s+a\s+day)?|thrice(?:\s+a\s+day)?)$',
    re.IGNORECASE,
)
_TRAILING_STRENGTH_RE = re.compile(
    r'\s+(\d+(?:\.\d+)?\s*(?:mg|mcg|g|ml|iu))\s*$',
    re.IGNORECASE,
)


def _normalize_slot_dose_token(
    raw_val: Optional[str],
    dosage: Optional[str],
    schedule_type: str,
    frequency_raw: Optional[str],
) -> Tuple[Optional[str], bool]:
    """
    Returns (normalized_dose_or_none, needs_schedule_flag).
    Converts '1/2' -> '0.5', '1.0' -> '1', and catches strength units like '150mg'.
    """
    if raw_val is None:
        return None, False
    s = str(raw_val).strip()
    if s in ("", "0", "0.0"):
        return None, False

    # Catch mistakenly placed strength units (e.g., "150mg" or exact match to dosage)
    if _STRENGTH_UNIT_RE.match(s) or (dosage and s.lower().replace(" ", "") == dosage.lower().replace(" ", "")):
        if schedule_type == "daily" and frequency_raw and _STANDARD_SINGLE_UNIT_FREQS.match(frequency_raw.strip()):
            return "1", False
        return None, True

    if "/" in s:
        parts = s.split("/")
        if len(parts) == 2:
            try:
                num = float(parts[0])
                den = float(parts[1])
                if den == 0:
                    return None, True
                val = num / den
                if val <= 0:
                    return None, False
                return (str(int(val)) if val.is_integer() else f"{val:g}"), False
            except ValueError:
                return s, False

    try:
        val = float(s)
        if val <= 0:
            return None, False
        return (str(int(val)) if val.is_integer() else f"{val:g}"), False
    except ValueError:
        return s, False


def _flat_to_medication_records(payload: Dict[str, Any]) -> List[Dict[str, Any]]:
    parsed = FlatPrescriptionOutput.model_validate(payload)
    records: List[Dict[str, Any]] = []
    for item in parsed.medicines:
        # 1. Strip leading dosage-form prefixes from drug name
        name = _LEADING_FORM_PREFIX_RE.sub("", item.name.strip()).strip()

        # 2. Separate trailing strength unit mistakenly appended to name (e.g., "Montair LC 10 mg")
        dosage = item.dosage.strip() if isinstance(item.dosage, str) and item.dosage.strip() else None
        trailing_m = _TRAILING_STRENGTH_RE.search(name)
        if trailing_m:
            extracted_strength = trailing_m.group(1).strip()
            name = name[: trailing_m.start()].strip()
            if dosage is None:
                dosage = extracted_strength

        # 3. Normalize frequency_raw
        frequency_raw = (
            item.frequency_raw.strip()
            if isinstance(item.frequency_raw, str) and item.frequency_raw.strip()
            else None
        )

        # 4. Normalize slot doses (only for daily)
        slot_doses: Dict[str, str] = {}
        schedule_flagged = False
        if item.schedule_type == "daily":
            for slot_name, val in (
                ("morning", item.morning_dose),
                ("afternoon", item.afternoon_dose),
                ("evening", item.evening_dose),
                ("night", item.night_dose),
            ):
                norm_val, flag = _normalize_slot_dose_token(val, dosage, item.schedule_type, frequency_raw)
                if flag:
                    schedule_flagged = True
                if norm_val is not None:
                    slot_doses[slot_name] = norm_val

        # 5. Enforce safety invariants and consistent unclear_fields
        duration_days = None if item.schedule_type == "as_needed" else item.duration_days
        unclear = list(dict.fromkeys(item.unclear_fields or []))
        if dosage is None and "dosage" not in unclear:
            unclear.append("dosage")
        if (item.schedule_type in ("needs_review", "unsupported_cadence") or schedule_flagged) and "schedule" not in unclear:
            unclear.append("schedule")
        if item.schedule_type == "daily" and duration_days is None and "duration_days" not in unclear:
            unclear.append("duration_days")

        record = MedicationRecord(
            name=name,
            dosage=dosage,
            frequency_raw=frequency_raw,
            schedule_type=item.schedule_type,
            slot_doses=slot_doses,
            slot_times=dict(DEFAULT_SLOT_TIMES),
            meal_timing=item.meal_timing,
            duration_days=duration_days,
            start_date=None,
            unclear_fields=unclear,
            warning_note=item.warning_note,
        )
        records.append(record.model_dump())
    return records


def _preprocess_for_ocr(image_path: Path) -> Image.Image:
    """OpenCV grayscale + light denoise + Otsu thresholding for Pipeline B."""
    img = cv2.imread(str(image_path))
    if img is None:
        return Image.open(image_path)
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    denoised = cv2.fastNlMeansDenoising(gray, h=10, templateWindowSize=7, searchWindowSize=21)
    _, thresh = cv2.threshold(denoised, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
    return Image.fromarray(thresh)


def _call_gemini_structured(
    parts: List[Dict[str, Any]],
    max_retries_per_model: int = 2,
) -> Tuple[Optional[Dict[str, Any]], Optional[str], Optional[str], Optional[str]]:
    """
    Calls Gemini with strict JSON responseSchema and multi-model fallback.
    Returns (parsed_json, used_model, raw_text, error_message).
    """
    if not has_valid_gemini_key():
        return None, None, None, "GEMINI_API_KEY is not configured in backend/.env."

    api_key = os.environ.get("GEMINI_API_KEY", "").strip()
    models = _get_gemini_model_chain()
    payload = {
        "contents": [{"parts": parts}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": _GEMINI_RESPONSE_SCHEMA,
            "temperature": 0.0,
        },
    }

    last_error = "No Gemini models configured."
    for model_idx, model_name in enumerate(models):
        url = (
            f"https://generativelanguage.googleapis.com/v1beta/models/"
            f"{model_name}:generateContent?key={api_key}"
        )
        for attempt in range(max_retries_per_model + 1):
            try:
                resp = requests.post(url, json=payload, timeout=45)
                status = resp.status_code
                try:
                    body = resp.json()
                except ValueError:
                    body = {}

                if status == 200 and "candidates" in body and len(body["candidates"]) > 0:
                    raw_text = body["candidates"][0]["content"]["parts"][0]["text"]
                    parsed = json.loads(raw_text)
                    return parsed, model_name, raw_text, None

                err_msg = (
                    body.get("error", {}).get("message")
                    if isinstance(body, dict) and isinstance(body.get("error"), dict)
                    else resp.text or f"HTTP {status}"
                )
                last_error = f"{model_name} (HTTP {status}): {err_msg}"

                if status in _TRANSIENT_STATUS_CODES and attempt < max_retries_per_model:
                    delay = (2 ** (attempt + 1)) + random.uniform(0.0, 0.75)
                    logger.warning(
                        "Transient HTTP %d on %s (attempt %d/%d). Sleeping %.2fs...",
                        status,
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                        delay,
                    )
                    time.sleep(delay)
                    continue

                if model_idx < len(models) - 1:
                    logger.warning("Falling back from %s to %s (%s)", model_name, models[model_idx + 1], last_error)
                break
            except (requests.RequestException, json.JSONDecodeError, KeyError, IndexError) as exc:
                last_error = f"{model_name} ({type(exc).__name__}): {exc}"
                if attempt < max_retries_per_model:
                    delay = (2 ** (attempt + 1)) + random.uniform(0.0, 0.75)
                    time.sleep(delay)
                    continue
                break

    return None, None, None, last_error


def run_pipeline_a(image_path: Path) -> Dict[str, Any]:
    """Pipeline A: Tesseract OCR -> rule-based parse_prescription_text()."""
    t0 = time.perf_counter()
    try:
        img = Image.open(image_path)
        raw_text = pytesseract.image_to_string(img)
        meds = parse_prescription_text(raw_text)
        latency_ms = (time.perf_counter() - t0) * 1000.0
        return {
            "pipeline": "A",
            "name": "tesseract_regex",
            "medicines": meds,
            "raw_output": raw_text,
            "model": "tesseract",
            "latency_ms": round(latency_ms, 2),
            "error": None,
        }
    except Exception as exc:
        latency_ms = (time.perf_counter() - t0) * 1000.0
        return {
            "pipeline": "A",
            "name": "tesseract_regex",
            "medicines": [],
            "raw_output": None,
            "model": "tesseract",
            "latency_ms": round(latency_ms, 2),
            "error": f"{type(exc).__name__}: {exc}",
        }


def run_pipeline_b(image_path: Path) -> Dict[str, Any]:
    """Pipeline B: OpenCV preprocess -> Tesseract raw OCR -> Gemini structured output."""
    t0 = time.perf_counter()
    try:
        prepped = _preprocess_for_ocr(image_path)
        ocr_text = pytesseract.image_to_string(prepped)
        if not ocr_text or not ocr_text.strip():
            return {
                "pipeline": "B",
                "name": "ocr_gemini_text",
                "medicines": [],
                "raw_output": "",
                "model": None,
                "latency_ms": round((time.perf_counter() - t0) * 1000.0, 2),
                "error": "Empty OCR text after preprocessing.",
            }

        parts = [
            {"text": f"{_EXTRACTION_SYSTEM_RULES}\n\nOCR TEXT:\n{ocr_text}"},
        ]
        parsed, used_model, raw_json, err = _call_gemini_structured(parts)
        latency_ms = (time.perf_counter() - t0) * 1000.0
        if err or parsed is None:
            return {
                "pipeline": "B",
                "name": "ocr_gemini_text",
                "medicines": [],
                "raw_output": raw_json,
                "model": used_model,
                "latency_ms": round(latency_ms, 2),
                "error": err or "Unknown Gemini error",
            }
        meds = _flat_to_medication_records(parsed)
        return {
            "pipeline": "B",
            "name": "ocr_gemini_text",
            "medicines": meds,
            "raw_output": raw_json,
            "model": used_model,
            "latency_ms": round(latency_ms, 2),
            "error": None,
        }
    except Exception as exc:
        return {
            "pipeline": "B",
            "name": "ocr_gemini_text",
            "medicines": [],
            "raw_output": None,
            "model": None,
            "latency_ms": round((time.perf_counter() - t0) * 1000.0, 2),
            "error": f"{type(exc).__name__}: {exc}",
        }


def run_pipeline_c(image_path: Path) -> Dict[str, Any]:
    """Pipeline C: Image bytes directly -> Gemini Vision structured output."""
    t0 = time.perf_counter()
    try:
        suffix = image_path.suffix.lower()
        mime_type = "image/jpeg" if suffix in (".jpg", ".jpeg") else "image/png"
        image_b64 = base64.b64encode(image_path.read_bytes()).decode("utf-8")
        parts = [
            {"text": _EXTRACTION_SYSTEM_RULES},
            {"inline_data": {"mime_type": mime_type, "data": image_b64}},
        ]
        parsed, used_model, raw_json, err = _call_gemini_structured(parts)
        latency_ms = (time.perf_counter() - t0) * 1000.0
        if err or parsed is None:
            return {
                "pipeline": "C",
                "name": "gemini_vision",
                "medicines": [],
                "raw_output": raw_json,
                "model": used_model,
                "latency_ms": round(latency_ms, 2),
                "error": err or "Unknown Gemini error",
            }
        meds = _flat_to_medication_records(parsed)
        return {
            "pipeline": "C",
            "name": "gemini_vision",
            "medicines": meds,
            "raw_output": raw_json,
            "model": used_model,
            "latency_ms": round(latency_ms, 2),
            "error": None,
        }
    except Exception as exc:
        return {
            "pipeline": "C",
            "name": "gemini_vision",
            "medicines": [],
            "raw_output": None,
            "model": None,
            "latency_ms": round((time.perf_counter() - t0) * 1000.0, 2),
            "error": f"{type(exc).__name__}: {exc}",
        }


PIPELINE_REGISTRY = {
    "A": ("tesseract_regex", run_pipeline_a),
    "B": ("ocr_gemini_text", run_pipeline_b),
    "C": ("gemini_vision", run_pipeline_c),
}
