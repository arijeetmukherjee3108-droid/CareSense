"""Production Gemini Vision prescription extraction service.

Intentionally has ZERO dependency on pytesseract or OpenCV (cv2).
"""

from __future__ import annotations

import base64
import io
import json
import logging
import os
import random
import re
import time
from pathlib import Path
from typing import Any, Dict, List, Literal, Optional, Tuple

import requests
from dotenv import load_dotenv
from PIL import Image, ImageOps
from pydantic import BaseModel, Field

from src.schemas import DEFAULT_SLOT_TIMES, MedicationRecord

_BACKEND_DIR = Path(__file__).resolve().parent.parent.parent
load_dotenv(_BACKEND_DIR / ".env", override=True)

logger = logging.getLogger("caresense.extraction")

_DEFAULT_GEMINI_MODELS = [
    "gemini-3.5-flash-lite",
    "gemini-3.8-flash",
    "gemini-3.1-flash-lite",
]
_TRANSIENT_STATUS_CODES = {429, 503}
_PLACEHOLDER_KEYS = {
    "",
    "YOUR_GEMINI_API_KEY_HERE",
    "your_api_key_here",
    "your_gemini_api_key_here",
}


class ExtractionInputError(ValueError):
    """Raised when uploaded image bytes are empty or unreadable."""


class ExtractionUpstreamError(RuntimeError):
    """Raised when Gemini Vision is unconfigured or fails across all fallback models."""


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


GEMINI_RESPONSE_SCHEMA: Dict[str, Any] = {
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

EXTRACTION_SYSTEM_RULES = (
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


def _get_gemini_api_key() -> str:
    return os.environ.get("GEMINI_API_KEY", "").strip()


def _has_valid_gemini_key() -> bool:
    key = _get_gemini_api_key()
    return bool(key) and key not in _PLACEHOLDER_KEYS


def get_gemini_model_chain() -> List[str]:
    override = os.environ.get("GEMINI_MODEL", "").strip()
    if override:
        return [override] + [m for m in _DEFAULT_GEMINI_MODELS if m != override]
    return list(_DEFAULT_GEMINI_MODELS)


def prepare_image_for_vision(
    image_bytes: bytes,
    mime_type: str = "image/jpeg",
    max_dim: int = 1600,
    jpeg_quality: int = 88,
) -> Tuple[bytes, str]:
    """
    Validates image bytes with Pillow and downscales oversized camera photos
    (e.g., 12MP phone photos) in memory before uploading to Gemini Vision.
    """
    if not image_bytes:
        raise ExtractionInputError("Uploaded image file is empty.")

    try:
        with Image.open(io.BytesIO(image_bytes)) as img:
            img = ImageOps.exif_transpose(img)
            width, height = img.size
            if max(width, height) > max_dim:
                img.thumbnail((max_dim, max_dim), Image.Resampling.LANCZOS)
                rgb = img.convert("RGB")
                buf = io.BytesIO()
                rgb.save(buf, format="JPEG", quality=jpeg_quality, optimize=True)
                return buf.getvalue(), "image/jpeg"

            # Verify valid raster bytes even when no resize is needed
            norm_mime = (mime_type or "").lower().strip()
            if norm_mime in ("image/png", "image/webp", "image/jpeg", "image/jpg"):
                out_mime = "image/jpeg" if norm_mime == "image/jpg" else norm_mime
                return image_bytes, out_mime

            rgb = img.convert("RGB")
            buf = io.BytesIO()
            rgb.save(buf, format="JPEG", quality=jpeg_quality, optimize=True)
            return buf.getvalue(), "image/jpeg"
    except ExtractionInputError:
        raise
    except Exception as exc:
        raise ExtractionInputError(
            "Invalid image file. Please upload a clear prescription photo."
        ) from exc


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

    if _STRENGTH_UNIT_RE.match(s) or (
        dosage and s.lower().replace(" ", "") == dosage.lower().replace(" ", "")
    ):
        if (
            schedule_type == "daily"
            and frequency_raw
            and _STANDARD_SINGLE_UNIT_FREQS.match(frequency_raw.strip())
        ):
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


def flat_to_medication_records(payload: Dict[str, Any]) -> List[MedicationRecord]:
    parsed = FlatPrescriptionOutput.model_validate(payload)
    records: List[MedicationRecord] = []
    for item in parsed.medicines:
        name = _LEADING_FORM_PREFIX_RE.sub("", item.name.strip()).strip()

        dosage = (
            item.dosage.strip()
            if isinstance(item.dosage, str) and item.dosage.strip()
            else None
        )
        trailing_m = _TRAILING_STRENGTH_RE.search(name)
        if trailing_m:
            extracted_strength = trailing_m.group(1).strip()
            name = name[: trailing_m.start()].strip()
            if dosage is None:
                dosage = extracted_strength

        frequency_raw = (
            item.frequency_raw.strip()
            if isinstance(item.frequency_raw, str) and item.frequency_raw.strip()
            else None
        )

        slot_doses: Dict[str, str] = {}
        schedule_flagged = False
        if item.schedule_type == "daily":
            for slot_name, val in (
                ("morning", item.morning_dose),
                ("afternoon", item.afternoon_dose),
                ("evening", item.evening_dose),
                ("night", item.night_dose),
            ):
                norm_val, flag = _normalize_slot_dose_token(
                    val, dosage, item.schedule_type, frequency_raw
                )
                if flag:
                    schedule_flagged = True
                if norm_val is not None:
                    slot_doses[slot_name] = norm_val

        duration_days = None if item.schedule_type == "as_needed" else item.duration_days
        unclear = list(dict.fromkeys(item.unclear_fields or []))
        if dosage is None and "dosage" not in unclear:
            unclear.append("dosage")
        if (
            item.schedule_type in ("needs_review", "unsupported_cadence")
            or schedule_flagged
        ) and "schedule" not in unclear:
            unclear.append("schedule")
        if (
            item.schedule_type == "daily"
            and duration_days is None
            and "duration_days" not in unclear
        ):
            unclear.append("duration_days")

        records.append(
            MedicationRecord(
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
        )
    return records


def call_gemini_structured(
    parts: List[Dict[str, Any]],
    max_retries_per_model: int = 2,
) -> Tuple[Optional[Dict[str, Any]], Optional[str], Optional[str], Optional[str]]:
    """
    Calls Gemini with strict JSON responseSchema and multi-model fallback.
    Returns (parsed_json, used_model, raw_text, error_message).
    """
    if not _has_valid_gemini_key():
        return None, None, None, "GEMINI_API_KEY is not configured in backend/.env."

    api_key = _get_gemini_api_key()
    models = get_gemini_model_chain()
    payload = {
        "contents": [{"parts": parts}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": GEMINI_RESPONSE_SCHEMA,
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

                if (
                    status == 200
                    and "candidates" in body
                    and len(body["candidates"]) > 0
                ):
                    raw_text = body["candidates"][0]["content"]["parts"][0]["text"]
                    parsed = json.loads(raw_text)
                    logger.info(
                        "Prescription extraction served by model='%s' (attempt %d/%d).",
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                    )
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
                        "Transient HTTP %d on %s (attempt %d/%d). Retrying in %.2fs...",
                        status,
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                        delay,
                    )
                    time.sleep(delay)
                    continue

                if model_idx < len(models) - 1:
                    logger.warning(
                        "Falling back from %s to %s (%s)",
                        model_name,
                        models[model_idx + 1],
                        last_error,
                    )
                break
            except (
                requests.RequestException,
                json.JSONDecodeError,
                KeyError,
                IndexError,
            ) as exc:
                last_error = f"{model_name} ({type(exc).__name__}): {exc}"
                if attempt < max_retries_per_model:
                    delay = (2 ** (attempt + 1)) + random.uniform(0.0, 0.75)
                    time.sleep(delay)
                    continue
                if model_idx < len(models) - 1:
                    logger.warning(
                        "Falling back from %s to %s after %s",
                        model_name,
                        models[model_idx + 1],
                        last_error,
                    )
                break

    return None, None, None, last_error


def extract_medications_from_image(
    image_bytes: bytes,
    mime_type: str = "image/jpeg",
) -> Tuple[List[MedicationRecord], str]:
    """
    Production Pipeline C (Gemini Vision direct).
    Returns (list_of_MedicationRecord, model_used).
    """
    prepped_bytes, out_mime = prepare_image_for_vision(image_bytes, mime_type=mime_type)
    image_b64 = base64.b64encode(prepped_bytes).decode("utf-8")
    parts = [
        {"text": EXTRACTION_SYSTEM_RULES},
        {"inline_data": {"mime_type": out_mime, "data": image_b64}},
    ]
    parsed, used_model, _, err = call_gemini_structured(parts)
    if err or parsed is None or not used_model:
        raise ExtractionUpstreamError(
            err or "All Gemini Vision models are temporarily unavailable."
        )

    medications = flat_to_medication_records(parsed)
    return medications, used_model
