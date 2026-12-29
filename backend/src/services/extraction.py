"""Production Gemini Vision prescription extraction service.

Uses Gemini Vision directly as the primary extractor, with:
- A lightweight, conditional OpenCV pass for shadowed or blurred mobile photos.
- A lazy, strictly additive pytesseract OCR gap-filler that runs ONLY when a
  Vision-extracted medication has missing/ambiguous fields or a single daily slot.
"""

from __future__ import annotations

import base64
import difflib
import io
import json
import logging
import os
import random
import re
import time
from pathlib import Path
from typing import Any, Dict, List, Literal, Optional, Tuple, Union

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
    duration_days: Optional[Union[int, str]] = None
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
                            "Drug strength per unit ONLY (e.g., '500 mg', '40 mg', '625 mg', '60000 IU'). "
                            "When an Indian brand name embeds the strength (e.g., 'Brand-650', 'Brand 625 Duo', "
                            "'Brand-75') and no separate strength is written, still populate dosage with the "
                            "inferred strength and unit (e.g., '650 mg', '625 mg', '75 mg'; '60k' -> '60000 IU'). "
                            "Return null only if no strength is written or embedded. NEVER put daily tablet count "
                            "(like '1', '2.5', '4') in dosage."
                        ),
                    },
                    "frequency_raw": {
                        "type": "STRING",
                        "nullable": True,
                        "description": (
                            "Exact verbatim frequency shorthand printed on the prescription "
                            "(e.g., '1-0-1', '0-0-0.5', '0-1-0', '1-1/2-1', '1/2 tab HS', 'QID', 'TDS', 'BD', 'OD', "
                            "'HS', 'SOS', 'once weekly'), or null if missing/unreadable. "
                            "Do NOT put meal timing like 'AC'/'PC' here."
                        ),
                    },
                    "schedule_type": {
                        "type": "STRING",
                        "enum": ["daily", "as_needed", "unsupported_cadence", "needs_review"],
                        "description": (
                            "'daily' for standard daily frequencies/shorthands—including fractional doses "
                            "('0.5', '1.5', '1/2', '0-0-0.5', '0.5 tab HS') and single-slot afternoon dosing "
                            "('0-1-0', '1 tab afternoon'); "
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
                            "Integer number of days (convert weeks: 1 week/1 wk -> 7, 2 weeks/2 wks -> 14; "
                            "convert months: 1 month -> 30, N months -> N * 30), "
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
    "- Brand-embedded strengths: when an Indian brand name embeds its strength (e.g., 'Brand-650', 'Brand 625 Duo', "
    "'Brand-75') and no separate strength is written, still populate dosage with the inferred strength and unit "
    "(e.g., '650 mg', '625 mg', '75 mg'; '60k' -> '60000 IU').\n"
    "- 3-part Indian notation (A-B-C, e.g., 1-0-1, 1-1/2-1, 0-0-0.5, 0-1-0, 0-0-1): always maps to morning=A, "
    "afternoon=B, night=C, evening=null. Single-slot afternoon dosing (0-1-0, 1 tab afternoon) is a valid 'daily' "
    "schedule (afternoon='1')—do NOT mark it 'needs_review'. Use evening ONLY for 4-part notation (A-B-C-D) or QID.\n"
    "- Fractional doses (0.5, 1.5, 1/2, 0-0-0.5, 0.5 tab HS/night, 1/2 tab) are valid 'daily' schedules—use decimal "
    "strings ('0.5', '1.5') and do NOT mark them 'needs_review'.\n"
    "- Abbreviations: OD -> morning '1'; BD -> morning '1', night '1'; TDS -> morning '1', afternoon '1', night '1'; "
    "QID -> all 4 slots '1'; HS -> night '1'.\n"
    "- Durations: always output duration_days as an integer number of days (1 week/1 wk -> 7, 2 weeks/2 wks -> 14, "
    "1 month -> 30, N months -> N * 30). Return null if omitted or if schedule_type is 'as_needed'.\n"
    "- Safety rules: SOS/PRN/'as needed' -> schedule_type='as_needed', all 4 slot doses null, duration_days=null. "
    "Weekly / alternate-day / every 48 hours -> schedule_type='unsupported_cadence', all 4 slot doses null. "
    "Missing/unreadable frequency (including meal-only tokens like AC/PC with no frequency) -> schedule_type='needs_review', "
    "all 4 slot doses null (never default to morning).\n"
    "- Do NOT invent missing dosage, frequency, or duration."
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
_VIT_D_60K_RE = re.compile(
    r'(?:[-\s]|^)(?:60\s*k|60,?000)(?:\s*iu)?(?:\b|$)',
    re.IGNORECASE,
)
_EMBEDDED_STRENGTH_RE = re.compile(r'(?:[-\s])(\d+(?:\.\d+)?)\b')
_UNIT_WORD_SUFFIX_RE = re.compile(r'\s*(?:tabs?|tablets?|caps?|capsules?)\s*$', re.IGNORECASE)
_DOSE_TOKEN_EXPR = r'(?:\d+/\d+|\d+(?:\.\d+)?)'
_FOUR_SLOT_FREQ_RE = re.compile(
    rf'(?<![\w/])({_DOSE_TOKEN_EXPR})\s*-\s*({_DOSE_TOKEN_EXPR})\s*-\s*({_DOSE_TOKEN_EXPR})\s*-\s*({_DOSE_TOKEN_EXPR})(?![\w/])'
)
_THREE_SLOT_FREQ_RE = re.compile(
    rf'(?<![\w/])({_DOSE_TOKEN_EXPR})\s*-\s*({_DOSE_TOKEN_EXPR})\s*-\s*({_DOSE_TOKEN_EXPR})(?![\w/])'
)
_SINGLE_SLOT_PHRASE_RE = re.compile(
    rf'^\s*({_DOSE_TOKEN_EXPR})?\s*(?:tabs?|tablets?|caps?|capsules?)?\s*'
    r'(morning|am|breakfast|afternoon|noon|lunch|evening|night|hs|qhs|bedtime)\s*$',
    re.IGNORECASE,
)
_DURATION_WEEKS_RE = re.compile(r'\b(\d+)\s*(?:weeks?|wks?|w)\b', re.IGNORECASE)
_DURATION_MONTHS_RE = re.compile(r'\b(\d+)\s*(?:months?|mos?|m)\b', re.IGNORECASE)
_DURATION_DAYS_RE = re.compile(r'\b(\d+)\s*(?:days?|d)\b', re.IGNORECASE)
_DURATION_ONE_WEEK_RE = re.compile(r'\b(?:a|one)\s*(?:week|wk)\b', re.IGNORECASE)
_DURATION_ONE_MONTH_RE = re.compile(r'\b(?:a|one)\s*(?:month|mo)\b', re.IGNORECASE)
_UNSUPPORTED_CADENCE_RE = re.compile(
    r'\b(once\s+(?:a\s+)?weekly?|every\s+week|weekly|twice\s+(?:a\s+)?week|'
    r'alternate\s+days?|every\s+other\s+day|every\s+48\s*(?:hours?|hrs?)|q48h)\b',
    re.IGNORECASE,
)
_AS_NEEDED_RE = re.compile(
    r'\b(sos|prn|as\s+needed|when\s+required|if\s+needed|as\s+required)\b',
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


def _enhance_image_for_vision(img: Image.Image) -> Tuple[Image.Image, bool]:
    """
    Apply a mild OpenCV enhancement pass (LAB CLAHE + light unsharp mask) when
    contrast/lighting or sharpness is low, leaving crisp clean scans untouched.
    Returns (image, was_enhanced).
    """
    import cv2
    import numpy as np

    rgb = np.array(img.convert("RGB"))
    bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)

    mean_luma = float(gray.mean())
    laplacian_var = float(cv2.Laplacian(gray, cv2.CV_64F).var())

    # Skip enhancement on bright, razor-sharp clean scans to avoid halo artifacts.
    if mean_luma >= 210.0 and laplacian_var >= 200.0:
        return img, False

    lab = cv2.cvtColor(bgr, cv2.COLOR_BGR2LAB)
    l_ch, a_ch, b_ch = cv2.split(lab)
    clahe = cv2.createCLAHE(clipLimit=1.8, tileGridSize=(8, 8))
    l_enh = clahe.apply(l_ch)

    # Light unsharp mask to keep small digits (20 mg, 4 mg, 1-1-1) legible.
    blurred = cv2.GaussianBlur(l_enh, (0, 0), sigmaX=1.0)
    l_sharp = cv2.addWeighted(l_enh, 1.3, blurred, -0.3, 0)

    enhanced_bgr = cv2.cvtColor(cv2.merge((l_sharp, a_ch, b_ch)), cv2.COLOR_LAB2BGR)
    enhanced_rgb = cv2.cvtColor(enhanced_bgr, cv2.COLOR_BGR2RGB)
    return Image.fromarray(enhanced_rgb), True


def prepare_image_for_vision(
    image_bytes: bytes,
    mime_type: str = "image/jpeg",
    max_dim: int = 1600,
    jpeg_quality: int = 88,
) -> Tuple[bytes, str]:
    """
    Validates image bytes with Pillow, downscales oversized camera photos,
    and applies a mild conditional OpenCV pass for shadowed/blurred photos
    in memory before uploading to Gemini Vision.
    """
    if not image_bytes:
        raise ExtractionInputError("Uploaded image file is empty.")

    try:
        with Image.open(io.BytesIO(image_bytes)) as img:
            img = ImageOps.exif_transpose(img)
            width, height = img.size
            resized = False
            if max(width, height) > max_dim:
                img.thumbnail((max_dim, max_dim), Image.Resampling.LANCZOS)
                resized = True

            img, enhanced = _enhance_image_for_vision(img)
            if resized or enhanced:
                rgb = img.convert("RGB")
                buf = io.BytesIO()
                rgb.save(buf, format="JPEG", quality=jpeg_quality, optimize=True)
                return buf.getvalue(), "image/jpeg"

            # Verify valid raster bytes even when no resize/enhancement is needed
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


def infer_dosage_from_brand_name(name: str) -> Optional[str]:
    """
    Deterministic fallback when dosage is empty: extracts embedded strength from
    Indian brand names (e.g., 'Dolo-650' -> '650 mg', 'Augmentin 625 Duo' -> '625 mg',
    'Ecosprin-75' -> '75 mg', 'Uprise-D3 60K' -> '60000 IU').
    """
    if not name or not name.strip():
        return None
    if _VIT_D_60K_RE.search(name):
        return "60000 IU"
    for match in _EMBEDDED_STRENGTH_RE.finditer(name):
        raw_num = match.group(1)
        try:
            val = float(raw_num)
        except ValueError:
            continue
        if 1.0 <= val <= 2000.0:
            formatted = str(int(val)) if val.is_integer() else f"{val:g}"
            return f"{formatted} mg"
    return None


def normalize_duration_days(raw_duration: Any) -> Optional[int]:
    """
    Normalize duration values to integer days.
    Converts weeks (e.g., '1 week'/'1 wk' -> 7, '2 weeks' -> 14) and months
    ('1 month' -> 30). Never invents a default when missing or unparseable.
    """
    if raw_duration is None or isinstance(raw_duration, bool):
        return None
    if isinstance(raw_duration, int):
        return raw_duration if raw_duration > 0 else None
    if isinstance(raw_duration, float):
        return int(raw_duration) if raw_duration > 0 and raw_duration.is_integer() else None
    text = str(raw_duration).strip()
    if not text:
        return None
    if text.isdigit():
        val = int(text)
        return val if val > 0 else None
    wk_match = _DURATION_WEEKS_RE.search(text)
    if wk_match:
        return int(wk_match.group(1)) * 7
    if _DURATION_ONE_WEEK_RE.search(text):
        return 7
    mo_match = _DURATION_MONTHS_RE.search(text)
    if mo_match:
        return int(mo_match.group(1)) * 30
    if _DURATION_ONE_MONTH_RE.search(text):
        return 30
    day_match = _DURATION_DAYS_RE.search(text)
    if day_match:
        val = int(day_match.group(1))
        return val if val > 0 else None
    return None


def _parse_numeric_dose_str(token: str) -> Optional[str]:
    s = _UNIT_WORD_SUFFIX_RE.sub("", str(token).strip()).strip()
    if s in ("", "0", "0.0"):
        return None
    if "/" in s:
        parts = s.split("/")
        if len(parts) == 2:
            try:
                num = float(parts[0])
                den = float(parts[1])
                if den == 0:
                    return None
                val = num / den
                if val <= 0:
                    return None
                return str(int(val)) if val.is_integer() else f"{val:g}"
            except ValueError:
                return None
        return None
    try:
        val = float(s)
        if val <= 0:
            return None
        return str(int(val)) if val.is_integer() else f"{val:g}"
    except ValueError:
        return None


def _parse_fallback_daily_schedule(frequency_raw: Optional[str]) -> Optional[Dict[str, str]]:
    """
    Recover valid fractional or single-slot daily schedules (e.g., '0-0-0.5',
    '0-1-0', '1/2 tab HS', '1 tab afternoon') if the LLM mistakenly returned
    'needs_review' or empty slot doses. Never overrides SOS or weekly cadences.
    """
    if not frequency_raw or not frequency_raw.strip():
        return None
    cleaned = frequency_raw.strip()
    if _UNSUPPORTED_CADENCE_RE.search(cleaned) or _AS_NEEDED_RE.search(cleaned):
        return None

    four_m = _FOUR_SLOT_FREQ_RE.search(cleaned)
    if four_m:
        slots: Dict[str, str] = {}
        for slot_name, tok in zip(("morning", "afternoon", "evening", "night"), four_m.groups()):
            amt = _parse_numeric_dose_str(tok)
            if amt is not None:
                slots[slot_name] = amt
        return slots or None

    three_m = _THREE_SLOT_FREQ_RE.search(cleaned)
    if three_m:
        slots = {}
        for slot_name, tok in zip(("morning", "afternoon", "night"), three_m.groups()):
            amt = _parse_numeric_dose_str(tok)
            if amt is not None:
                slots[slot_name] = amt
        return slots or None

    phrase_m = _SINGLE_SLOT_PHRASE_RE.match(cleaned)
    if phrase_m:
        raw_qty = phrase_m.group(1) or "1"
        amt = _parse_numeric_dose_str(raw_qty)
        if amt is None:
            return None
        slot_word = phrase_m.group(2).lower()
        if slot_word in ("morning", "am", "breakfast"):
            return {"morning": amt}
        if slot_word in ("afternoon", "noon", "lunch"):
            return {"afternoon": amt}
        if slot_word == "evening":
            return {"evening": amt}
        if slot_word in ("night", "hs", "qhs", "bedtime"):
            return {"night": amt}

    return None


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
    s = _UNIT_WORD_SUFFIX_RE.sub("", str(raw_val).strip()).strip()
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

        recovered_dosage = False
        if dosage is None:
            inferred = infer_dosage_from_brand_name(name)
            if inferred is not None:
                dosage = inferred
                recovered_dosage = True

        frequency_raw = (
            item.frequency_raw.strip()
            if isinstance(item.frequency_raw, str) and item.frequency_raw.strip()
            else None
        )

        schedule_type = item.schedule_type
        warning_note = item.warning_note
        slot_doses: Dict[str, str] = {}
        schedule_flagged = False
        if schedule_type == "daily":
            for slot_name, val in (
                ("morning", item.morning_dose),
                ("afternoon", item.afternoon_dose),
                ("evening", item.evening_dose),
                ("night", item.night_dose),
            ):
                norm_val, flag = _normalize_slot_dose_token(
                    val, dosage, schedule_type, frequency_raw
                )
                if flag:
                    schedule_flagged = True
                if norm_val is not None:
                    slot_doses[slot_name] = norm_val

        # Recover valid fractional/single-slot daily schedules misclassified as needs_review
        recovered_schedule = False
        if (
            (schedule_type == "needs_review")
            or (schedule_type == "daily" and not slot_doses)
        ) and frequency_raw:
            fallback_slots = _parse_fallback_daily_schedule(frequency_raw)
            if fallback_slots:
                schedule_type = "daily"
                slot_doses = fallback_slots
                schedule_flagged = False
                recovered_schedule = True
                warning_note = None

        duration_days = (
            None
            if schedule_type == "as_needed"
            else normalize_duration_days(item.duration_days)
        )
        unclear = list(dict.fromkeys(item.unclear_fields or []))
        if recovered_dosage and "dosage" in unclear:
            unclear.remove("dosage")
        if recovered_schedule and "schedule" in unclear:
            unclear.remove("schedule")
        if dosage is None and "dosage" not in unclear:
            unclear.append("dosage")
        if (
            schedule_type in ("needs_review", "unsupported_cadence")
            or schedule_flagged
        ) and "schedule" not in unclear:
            unclear.append("schedule")
        if (
            schedule_type == "daily"
            and duration_days is None
            and "duration_days" not in unclear
        ):
            unclear.append("duration_days")

        records.append(
            MedicationRecord(
                name=name,
                dosage=dosage,
                frequency_raw=frequency_raw,
                schedule_type=schedule_type,
                slot_doses=slot_doses,
                slot_times=dict(DEFAULT_SLOT_TIMES),
                meal_timing=item.meal_timing,
                duration_days=duration_days,
                start_date=None,
                unclear_fields=unclear,
                warning_note=warning_note,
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


_NON_ALNUM_RE = re.compile(r'[^a-z0-9]+')
_MULTISPACE_RE = re.compile(r'\s+')
_OCR_MATCH_THRESHOLD = 0.80


def _normalize_med_name_for_match(name: Optional[str]) -> str:
    if not name:
        return ""
    cleaned = _LEADING_FORM_PREFIX_RE.sub("", str(name).strip())
    cleaned = _NON_ALNUM_RE.sub(" ", cleaned.lower())
    return _MULTISPACE_RE.sub(" ", cleaned).strip()


def _med_needs_ocr_backfill(med: MedicationRecord) -> bool:
    """Return True if a Vision-extracted medication has a gap worth checking via OCR."""
    if not (med.dosage or "").strip():
        return True
    if med.schedule_type != "as_needed" and med.duration_days is None:
        return True
    if med.schedule_type == "needs_review":
        return True
    if med.schedule_type == "daily" and len(med.slot_doses) <= 1:
        return True
    return False


def _run_ocr_parse(image_bytes: bytes) -> List[Dict[str, Any]]:
    """Run lazy local pytesseract OCR + rule-based parser on image bytes."""
    import pytesseract

    from src.routers.meds import parse_prescription_text

    with Image.open(io.BytesIO(image_bytes)) as img:
        ocr_text = pytesseract.image_to_string(img)
    return parse_prescription_text(ocr_text or "")


def _backfill_from_ocr(
    image_bytes: bytes,
    vision_meds: List[MedicationRecord],
) -> List[MedicationRecord]:
    """
    Lazy, strictly additive field-level verifier/gap-filler.
    Runs pytesseract + parse_prescription_text ONLY when at least one Vision med
    has a missing dosage/duration, needs_review schedule, or a single daily slot.
    Never overwrites complete valid Vision values and never adds new drugs.
    """
    if not vision_meds or not any(_med_needs_ocr_backfill(m) for m in vision_meds):
        return vision_meds

    try:
        ocr_meds = _run_ocr_parse(image_bytes)
    except Exception as exc:
        logger.warning("OCR backfill skipped after error: %s", exc)
        return vision_meds

    if not ocr_meds:
        return vision_meds

    # Greedy best-match by normalized drug name (SequenceMatcher >= 0.80)
    used_ocr_indices = set()
    result: List[MedicationRecord] = []

    for v_med in vision_meds:
        v_norm = _normalize_med_name_for_match(v_med.name)
        best_idx: Optional[int] = None
        best_sim = 0.0
        for oi, o_med in enumerate(ocr_meds):
            if oi in used_ocr_indices:
                continue
            o_norm = _normalize_med_name_for_match(o_med.get("name"))
            if not v_norm or not o_norm:
                continue
            sim = difflib.SequenceMatcher(None, v_norm, o_norm).ratio()
            if sim >= _OCR_MATCH_THRESHOLD and sim > best_sim:
                best_sim = sim
                best_idx = oi

        if best_idx is None:
            result.append(v_med)
            continue

        used_ocr_indices.add(best_idx)
        o_med = ocr_meds[best_idx]

        dosage = v_med.dosage
        duration_days = v_med.duration_days
        schedule_type = v_med.schedule_type
        slot_doses = dict(v_med.slot_doses)
        frequency_raw = v_med.frequency_raw
        warning_note = v_med.warning_note
        unclear = list(v_med.unclear_fields)

        # 1. Dosage backfill (only if Vision dosage is missing/empty)
        o_dosage = o_med.get("dosage")
        if (not (dosage or "").strip()) and isinstance(o_dosage, str) and o_dosage.strip():
            dosage = o_dosage.strip()
            unclear = [f for f in unclear if f != "dosage"]

        # 2. Duration backfill (only if Vision duration is missing/empty and not SOS)
        o_dur = normalize_duration_days(o_med.get("duration_days"))
        if schedule_type != "as_needed" and duration_days is None and o_dur is not None:
            duration_days = o_dur
            unclear = [f for f in unclear if f != "duration_days"]

        o_sched = str(o_med.get("schedule_type") or "").strip().lower()
        o_slots_raw = o_med.get("slot_doses")
        o_slots = (
            {
                str(k): str(v)
                for k, v in o_slots_raw.items()
                if str(v).strip() not in ("", "0", "0.0")
            }
            if isinstance(o_slots_raw, dict)
            else {}
        )
        o_freq_raw = (
            o_med.get("frequency_raw").strip()
            if isinstance(o_med.get("frequency_raw"), str) and o_med.get("frequency_raw").strip()
            else None
        )

        # 3. Schedule backfill when Vision is needs_review or empty daily schedule
        if schedule_type == "needs_review" or (schedule_type == "daily" and not slot_doses):
            if o_sched == "daily" and o_slots:
                schedule_type = "daily"
                slot_doses = o_slots
                frequency_raw = o_freq_raw or frequency_raw
                warning_note = None
                unclear = [f for f in unclear if f != "schedule"]
            elif o_sched == "unsupported_cadence":
                schedule_type = "unsupported_cadence"
                slot_doses = {}
                frequency_raw = o_freq_raw or frequency_raw
                warning_note = o_med.get("warning_note") or warning_note
                if "schedule" not in unclear:
                    unclear.append("schedule")

        # 4. Dropped schedule slots: strict superset rule (e.g., morning:1 -> morning:1, night:1)
        elif (
            schedule_type == "daily"
            and len(slot_doses) == 1
            and o_sched == "daily"
            and len(o_slots) >= 2
            and all(o_slots.get(k) == v for k, v in slot_doses.items())
        ):
            slot_doses = o_slots
            if o_freq_raw:
                frequency_raw = o_freq_raw
            unclear = [f for f in unclear if f != "schedule"]

        # Re-check duration unclear flag if schedule just changed to daily
        if schedule_type == "daily" and duration_days is None and "duration_days" not in unclear:
            unclear.append("duration_days")

        result.append(
            MedicationRecord(
                id=v_med.id,
                name=v_med.name,
                dosage=dosage,
                frequency_raw=frequency_raw,
                schedule_type=schedule_type,
                slot_doses=slot_doses,
                slot_times=dict(v_med.slot_times),
                meal_timing=v_med.meal_timing,
                duration_days=duration_days,
                start_date=v_med.start_date,
                unclear_fields=unclear,
                warning_note=warning_note,
            )
        )

    return result


def extract_medications_from_image(
    image_bytes: bytes,
    mime_type: str = "image/jpeg",
) -> Tuple[List[MedicationRecord], str]:
    """
    Production Pipeline C (Gemini Vision direct + lazy OCR gap-filler).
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
    medications = _backfill_from_ocr(prepped_bytes, medications)
    return medications, used_model
