"""User profile sync, lookup, and privacy deletion router."""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Dict, Optional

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


def _serialize_user(row: UserDB) -> Dict[str, Any]:
    return {
        "uid": row.uid,
        "email": row.email,
        "full_name": row.full_name,
        "auth_provider": row.auth_provider,
        "photo_url": row.photo_url,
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


@router.delete("/user/data")
def delete_user_data(
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Permanently delete all dose logs and medications for the authenticated user."""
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
        db.commit()
    except Exception:
        db.rollback()
        raise

    return {
        "status": "deleted",
        "deleted_medications": deleted_medications,
        "deleted_dose_logs": deleted_dose_logs,
    }
