"""Medications extraction, CRUD, and idempotent UUID sync router."""

from __future__ import annotations

import json
import re
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional
from uuid import uuid4

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from src.auth import AuthenticatedUser, get_current_user
from src.db import get_db
from src.models import DoseLogDB, MedicationDB
from src.schemas import DEFAULT_SLOT_TIMES, MedicationRecord
from src.services.extraction import (
    ExtractionInputError,
    ExtractionUpstreamError,
    extract_medications_from_image,
)

router = APIRouter(tags=["medications"])

# ---------------------------------------------------------------------------
# Rule-based OCR parser retained for eval baseline & schema unit tests
# ---------------------------------------------------------------------------
_LIST_PREFIX_PATTERN = re.compile(
    r'^(?:(?:\d+\.\s+|\d+\)\s*)|(?:[•\-*·▪◦–—]+\s*))+',
)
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
    return str(int(val)) if val.is_integer() else f"{val:g}"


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
    cleaned = freq_text.strip()
    lower = cleaned.lower()

    unsup_match = _UNSUPPORTED_CADENCE_PATTERN.search(cleaned)
    if unsup_match:
        return (
            "unsupported_cadence",
            {},
            unsup_match.group(0).strip(),
            f"Unsupported cadence ('{unsup_match.group(0).strip()}'). "
            "Automatic reminders are disabled—please review and configure manually.",
        )

    sos_match = _AS_NEEDED_PATTERN.search(cleaned)
    if sos_match:
        return ("as_needed", {}, sos_match.group(0).strip(), None)

    four_match = _FOUR_SLOT_PATTERN.search(cleaned)
    if four_match:
        slot_doses = {}
        for slot_name, tok in zip(("morning", "afternoon", "evening", "night"), four_match.groups()):
            amt = _normalize_dose_amount(tok)
            if amt is not None:
                slot_doses[slot_name] = amt
        if slot_doses:
            return ("daily", slot_doses, four_match.group(0).strip(), None)

    three_match = _THREE_SLOT_PATTERN.search(cleaned)
    if three_match:
        slot_doses = {}
        for slot_name, tok in zip(("morning", "afternoon", "night"), three_match.groups()):
            amt = _normalize_dose_amount(tok)
            if amt is not None:
                slot_doses[slot_name] = amt
        if slot_doses:
            return ("daily", slot_doses, three_match.group(0).strip(), None)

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
        line = _LIST_PREFIX_PATTERN.sub('', raw_line.strip()).strip()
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


# ---------------------------------------------------------------------------
# Sync payload schemas & serialization
# ---------------------------------------------------------------------------
class MedicationSyncItem(BaseModel):
    id: str = Field(default_factory=lambda: str(uuid4()))
    name: str
    dosage: Optional[str] = None
    schedule_type: str = "daily"
    slots_json: Optional[str] = None
    slot_doses: Optional[Dict[str, Any]] = None
    slot_times: Optional[Dict[str, Any]] = None
    meal_timing: Optional[str] = None
    duration_days: Optional[int] = None
    start_date: Optional[str] = None
    needs_review: Optional[bool] = None
    unclear_fields: Optional[List[str]] = None
    notes: Optional[str] = None
    warning_note: Optional[str] = None


def _serialize_medication(row: MedicationDB) -> Dict[str, Any]:
    try:
        parsed_slots = json.loads(row.slots_json or "{}")
    except (ValueError, TypeError):
        parsed_slots = {}
    parsed_slot_times: Optional[Dict[str, Any]] = None
    if row.slot_times_json:
        try:
            loaded = json.loads(row.slot_times_json)
            if isinstance(loaded, dict):
                parsed_slot_times = loaded
        except (ValueError, TypeError):
            parsed_slot_times = None
    return {
        "id": row.id,
        "user_id": row.user_id,
        "name": row.name,
        "dosage": row.dosage,
        "schedule_type": row.schedule_type,
        "slots_json": row.slots_json,
        "slot_doses": parsed_slots if isinstance(parsed_slots, dict) else {},
        "slot_times": parsed_slot_times if parsed_slot_times is not None else dict(DEFAULT_SLOT_TIMES),
        "meal_timing": row.meal_timing,
        "duration_days": row.duration_days,
        "start_date": row.start_date,
        "needs_review": row.needs_review,
        "notes": row.notes,
        "created_at": row.created_at.isoformat() if row.created_at else None,
        "updated_at": row.updated_at.isoformat() if row.updated_at else None,
    }


def _resolve_slots_json(item: MedicationSyncItem) -> str:
    if item.slots_json is not None and item.slots_json.strip():
        return item.slots_json
    if isinstance(item.slot_doses, dict):
        return json.dumps(item.slot_doses)
    return "{}"


def _resolve_slot_times_json(item: MedicationSyncItem) -> Optional[str]:
    if isinstance(item.slot_times, dict) and item.slot_times:
        return json.dumps(item.slot_times)
    return None


MAX_UPLOAD_BYTES = 10 * 1024 * 1024  # 10 MB


# ---------------------------------------------------------------------------
# Endpoints
# ---------------------------------------------------------------------------
@router.post("/meds/extract")
async def extract_meds_from_image(file: UploadFile = File(...)):
    contents = await file.read()
    if not contents:
        raise HTTPException(status_code=400, detail="Uploaded image file is empty.")
    if len(contents) > MAX_UPLOAD_BYTES:
        raise HTTPException(
            status_code=413,
            detail="Uploaded image exceeds the 10 MB limit. Please compress or retake the photo.",
        )
    mime_type = file.content_type or "image/jpeg"

    try:
        medicines, model_used = extract_medications_from_image(
            contents, mime_type=mime_type
        )
    except ExtractionInputError as exc:
        raise HTTPException(status_code=400, detail=str(exc))
    except ExtractionUpstreamError as exc:
        raise HTTPException(
            status_code=503,
            detail=f"Prescription extraction service is temporarily unavailable: {exc}",
        )

    if not medicines:
        raise HTTPException(
            status_code=422,
            detail="No medications could be extracted from this image. Please upload a clearer photo or add medications manually.",
        )

    return {
        "medicines": [m.model_dump() for m in medicines],
        "model_used": model_used,
        "pipeline": "gemini_vision",
    }


@router.get("/meds")
def list_medications(
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    rows = (
        db.query(MedicationDB)
        .filter(MedicationDB.user_id == current_user.uid)
        .order_by(MedicationDB.updated_at.desc())
        .all()
    )
    return {"medications": [_serialize_medication(r) for r in rows]}


@router.post("/meds/sync")
def sync_medications(
    items: List[MedicationSyncItem],
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    synced_ids: List[str] = []
    now = datetime.now(timezone.utc)

    for item in items:
        existing = db.query(MedicationDB).filter(MedicationDB.id == item.id).first()
        if existing is not None and existing.user_id != current_user.uid:
            # Never allow one user to read or overwrite another user's UUID
            raise HTTPException(
                status_code=403,
                detail=f"Forbidden: medication ID '{item.id}' belongs to another account.",
            )

        slots_json = _resolve_slots_json(item)
        slot_times_json = _resolve_slot_times_json(item)
        needs_review = (
            bool(item.needs_review)
            if item.needs_review is not None
            else (
                item.schedule_type in ("needs_review", "unsupported_cadence")
                or bool(item.unclear_fields)
            )
        )
        notes = item.notes if item.notes is not None else item.warning_note

        if existing is None:
            row = MedicationDB(
                id=item.id,
                user_id=current_user.uid,
                name=item.name,
                dosage=item.dosage,
                schedule_type=item.schedule_type,
                slots_json=slots_json,
                slot_times_json=slot_times_json,
                meal_timing=item.meal_timing,
                duration_days=item.duration_days,
                start_date=item.start_date,
                needs_review=needs_review,
                notes=notes,
                created_at=now,
                updated_at=now,
            )
            db.add(row)
        else:
            existing.name = item.name
            existing.dosage = item.dosage
            existing.schedule_type = item.schedule_type
            existing.slots_json = slots_json
            if slot_times_json is not None:
                existing.slot_times_json = slot_times_json
            existing.meal_timing = item.meal_timing
            existing.duration_days = item.duration_days
            existing.start_date = item.start_date
            existing.needs_review = needs_review
            existing.notes = notes
            existing.updated_at = now

        synced_ids.append(item.id)

    db.commit()

    rows = (
        db.query(MedicationDB)
        .filter(MedicationDB.user_id == current_user.uid)
        .order_by(MedicationDB.updated_at.desc())
        .all()
    )
    return {
        "synced_ids": synced_ids,
        "medications": [_serialize_medication(r) for r in rows],
    }


@router.delete("/meds/{med_id}")
def delete_medication(
    med_id: str,
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = (
        db.query(MedicationDB)
        .filter(MedicationDB.id == med_id, MedicationDB.user_id == current_user.uid)
        .first()
    )
    if row is None:
        raise HTTPException(status_code=404, detail="Medication not found.")

    deleted_logs = (
        db.query(DoseLogDB)
        .filter(DoseLogDB.medication_id == med_id, DoseLogDB.user_id == current_user.uid)
        .delete(synchronize_session=False)
    )
    db.delete(row)
    db.commit()
    return {"status": "deleted", "id": med_id, "deleted_dose_logs": deleted_logs}
