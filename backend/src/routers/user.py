"""User profile sync, lookup, and privacy deletion router."""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel
from sqlalchemy.orm import Session

from src.auth import AuthenticatedUser, get_current_user
from src.db import get_db
from src.models import DoseLogDB, MedicationDB, UserDB

router = APIRouter(tags=["user"])


class UserSyncRequest(BaseModel):
    email: Optional[str] = None
    full_name: Optional[str] = None
    auth_provider: Optional[str] = None
    photo_url: Optional[str] = None


class UserProfileUpdateRequest(BaseModel):
    date_of_birth: Optional[str] = None
    biological_sex: Optional[str] = None
    blood_group: Optional[str] = None
    phone_number: Optional[str] = None
    drug_allergies: Optional[List[str]] = None
    health_conditions: Optional[List[str]] = None
    morning_dose_time: Optional[str] = None
    afternoon_dose_time: Optional[str] = None
    night_dose_time: Optional[str] = None
    profile_completed: Optional[bool] = None


def _clean_string_list(values: Optional[List[str]]) -> List[str]:
    if not values:
        return []
    seen = set()
    cleaned: List[str] = []
    for item in values:
        text_val = (item or "").strip()
        if text_val and text_val.lower() not in seen:
            seen.add(text_val.lower())
            cleaned.append(text_val)
    return cleaned


def _serialize_user(row: UserDB) -> Dict[str, Any]:
    return {
        "uid": row.uid,
        "email": row.email,
        "full_name": row.full_name,
        "auth_provider": row.auth_provider,
        "photo_url": row.photo_url,
        "date_of_birth": row.date_of_birth,
        "biological_sex": row.biological_sex,
        "blood_group": row.blood_group,
        "phone_number": row.phone_number,
        "drug_allergies": list(row.drug_allergies or []),
        "health_conditions": list(row.health_conditions or []),
        "morning_dose_time": row.morning_dose_time or "08:00",
        "afternoon_dose_time": row.afternoon_dose_time or "13:30",
        "night_dose_time": row.night_dose_time or "21:00",
        "profile_completed": bool(row.profile_completed),
        "created_at": row.created_at.isoformat() if row.created_at else None,
        "last_login_at": row.last_login_at.isoformat() if row.last_login_at else None,
    }


@router.post("/users/sync")
def sync_user_profile(
    payload: Optional[UserSyncRequest] = None,
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Idempotently upsert the authenticated user's profile row in `users`.
    Always derives `uid` strictly from the verified Firebase token.
    """
    req = payload or UserSyncRequest()
    now = datetime.now(timezone.utc)

    email = (req.email or current_user.email or "").strip() or None
    full_name = (req.full_name or "").strip() or None
    auth_provider = (req.auth_provider or "").strip() or None
    photo_url = (req.photo_url or "").strip() or None

    existing = db.query(UserDB).filter(UserDB.uid == current_user.uid).first()
    if existing is None:
        row = UserDB(
            uid=current_user.uid,
            email=email,
            full_name=full_name,
            auth_provider=auth_provider,
            photo_url=photo_url,
            created_at=now,
            last_login_at=now,
        )
        db.add(row)
        db.commit()
        db.refresh(row)
        return _serialize_user(row)

    existing.last_login_at = now
    if email is not None:
        existing.email = email
    if full_name is not None:
        existing.full_name = full_name
    if auth_provider is not None:
        existing.auth_provider = auth_provider
    if photo_url is not None:
        existing.photo_url = photo_url

    db.commit()
    db.refresh(existing)
    return _serialize_user(existing)


@router.get("/users/me")
def get_my_profile(
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = db.query(UserDB).filter(UserDB.uid == current_user.uid).first()
    if row is None:
        raise HTTPException(status_code=404, detail="User profile not synced yet.")
    return _serialize_user(row)


@router.put("/users/profile")
def update_my_profile(
    payload: UserProfileUpdateRequest,
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """
    Partially or fully update the authenticated user's profile fields.
    Creates the `users` row if it does not exist yet.
    """
    now = datetime.now(timezone.utc)
    row = db.query(UserDB).filter(UserDB.uid == current_user.uid).first()
    if row is None:
        row = UserDB(
            uid=current_user.uid,
            email=(current_user.email or "").strip() or None,
            created_at=now,
            last_login_at=now,
        )
        db.add(row)

    data = payload.model_dump(exclude_unset=True)
    for str_field in (
        "date_of_birth",
        "biological_sex",
        "blood_group",
        "phone_number",
    ):
        if str_field in data:
            val = data[str_field]
            setattr(row, str_field, val.strip() if isinstance(val, str) and val.strip() else None)

    for time_field in (
        "morning_dose_time",
        "afternoon_dose_time",
        "night_dose_time",
    ):
        if time_field in data and data[time_field]:
            cleaned_time = data[time_field].strip()
            if cleaned_time:
                setattr(row, time_field, cleaned_time)

    if "drug_allergies" in data:
        row.drug_allergies = _clean_string_list(data["drug_allergies"])
    if "health_conditions" in data:
        row.health_conditions = _clean_string_list(data["health_conditions"])
    if "profile_completed" in data and data["profile_completed"] is not None:
        row.profile_completed = bool(data["profile_completed"])

    row.last_login_at = now
    db.commit()
    db.refresh(row)
    return _serialize_user(row)


@router.delete("/user/data")
def delete_user_data(
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Permanently delete all dose logs, medications, and profile data for the authenticated user."""
    try:
        deleted_dose_logs = (
            db.query(DoseLogDB)
            .filter(DoseLogDB.user_id == current_user.uid)
            .delete(synchronize_session=False)
        )
        deleted_medications = (
            db.query(MedicationDB)
            .filter(MedicationDB.user_id == current_user.uid)
            .delete(synchronize_session=False)
        )
        deleted_users = (
            db.query(UserDB)
            .filter(UserDB.uid == current_user.uid)
            .delete(synchronize_session=False)
        )
        db.commit()
    except Exception:
        db.rollback()
        raise

    return {
        "status": "deleted",
        "deleted_medications": deleted_medications,
        "deleted_dose_logs": deleted_dose_logs,
        "deleted_user_profile": deleted_users,
    }
