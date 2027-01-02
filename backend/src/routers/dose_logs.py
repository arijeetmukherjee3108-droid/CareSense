"""Authenticated dose logs CRUD and idempotent UUID sync router."""

from __future__ import annotations

from datetime import datetime, timedelta, timezone
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query
from pydantic import BaseModel
from sqlalchemy.orm import Session

from src.auth import AuthenticatedUser, get_current_user
from src.db import get_db
from src.models import DoseLogDB

router = APIRouter(tags=["dose_logs"])


class DoseLogSyncItem(BaseModel):
    id: str
    medication_id: str
    scheduled_for: Optional[str] = None
    slot: str
    dose_amount: str
    status: str
    logged_at: str


def _serialize_dose_log(row: DoseLogDB) -> Dict[str, Any]:
    return {
        "id": row.id,
        "user_id": row.user_id,
        "medication_id": row.medication_id,
        "scheduled_for": row.scheduled_for,
        "slot": row.slot,
        "dose_amount": row.dose_amount,
        "status": row.status,
        "logged_at": row.logged_at,
        "created_at": row.created_at.isoformat() if row.created_at else None,
    }


def _parse_iso_to_utc(raw: str) -> Optional[datetime]:
    try:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(timezone.utc)
    except (ValueError, TypeError):
        return None


@router.get("/dose-logs")
def list_dose_logs(
    days: Optional[int] = Query(default=None, ge=1),
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    rows = (
        db.query(DoseLogDB)
        .filter(DoseLogDB.user_id == current_user.uid)
        .order_by(DoseLogDB.logged_at.desc())
        .all()
    )

    if days is not None:
        cutoff = datetime.now(timezone.utc) - timedelta(days=days)
        filtered = []
        for r in rows:
            dt = _parse_iso_to_utc(r.scheduled_for or r.logged_at)
            if dt is not None and dt >= cutoff:
                filtered.append(r)
        rows = filtered

    return {"dose_logs": [_serialize_dose_log(r) for r in rows]}


@router.post("/dose-logs/sync")
def sync_dose_logs(
    items: List[DoseLogSyncItem],
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    synced_ids: List[str] = []
    now = datetime.now(timezone.utc)

    for item in items:
        existing = db.query(DoseLogDB).filter(DoseLogDB.id == item.id).first()
        if existing is not None and existing.user_id != current_user.uid:
            raise HTTPException(
                status_code=403,
                detail=f"Forbidden: dose log ID '{item.id}' belongs to another account.",
            )

        if existing is None:
            row = DoseLogDB(
                id=item.id,
                user_id=current_user.uid,
                medication_id=item.medication_id,
                scheduled_for=item.scheduled_for,
                slot=item.slot,
                dose_amount=item.dose_amount,
                status=item.status,
                logged_at=item.logged_at,
                created_at=now,
            )
            db.add(row)
        else:
            existing.medication_id = item.medication_id
            existing.scheduled_for = item.scheduled_for
            existing.slot = item.slot
            existing.dose_amount = item.dose_amount
            existing.status = item.status
            existing.logged_at = item.logged_at

        synced_ids.append(item.id)

    db.commit()
    return {"synced_ids": synced_ids}


@router.delete("/dose-logs/{log_id}")
def delete_dose_log(
    log_id: str,
    current_user: AuthenticatedUser = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    row = (
        db.query(DoseLogDB)
        .filter(DoseLogDB.id == log_id, DoseLogDB.user_id == current_user.uid)
        .first()
    )
    if row is None:
        raise HTTPException(status_code=404, detail="Dose log not found.")
    db.delete(row)
    db.commit()
    return {"status": "deleted", "id": log_id}
