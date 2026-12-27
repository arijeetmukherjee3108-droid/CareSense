"""User data privacy & deletion router."""

from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from src.auth import AuthenticatedUser, get_current_user
from src.db import get_db
from src.models import DoseLogDB, MedicationDB

router = APIRouter(tags=["user"])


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
