"""SQLAlchemy ORM models matching CareSense's locked Phase 3/4 UUID schema."""

from __future__ import annotations

from datetime import datetime, timezone
from typing import Optional

from sqlalchemy import JSON, Boolean, DateTime, Integer, String, Text
from sqlalchemy.orm import Mapped, mapped_column

from src.db import Base


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


class UserDB(Base):
    __tablename__ = "users"

    uid: Mapped[str] = mapped_column(String(128), primary_key=True)
    email: Mapped[Optional[str]] = mapped_column(String(255), index=True, nullable=True)
    full_name: Mapped[Optional[str]] = mapped_column(String(255), nullable=True)
    auth_provider: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)
    photo_url: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    date_of_birth: Mapped[Optional[str]] = mapped_column(String(32), nullable=True)
    biological_sex: Mapped[Optional[str]] = mapped_column(String(32), nullable=True)
    blood_group: Mapped[Optional[str]] = mapped_column(String(16), nullable=True)
    phone_number: Mapped[Optional[str]] = mapped_column(String(32), nullable=True)
    drug_allergies: Mapped[Optional[list]] = mapped_column(JSON, nullable=True, default=list)
    health_conditions: Mapped[Optional[list]] = mapped_column(JSON, nullable=True, default=list)
    morning_dose_time: Mapped[str] = mapped_column(String(16), nullable=False, default="08:00")
    afternoon_dose_time: Mapped[str] = mapped_column(String(16), nullable=False, default="13:30")
    evening_dose_time: Mapped[str] = mapped_column(String(16), nullable=False, default="18:00")
    night_dose_time: Mapped[str] = mapped_column(String(16), nullable=False, default="21:00")
    profile_completed: Mapped[bool] = mapped_column(Boolean, nullable=False, default=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, default=_utcnow)
    last_login_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, default=_utcnow)


class MedicationDB(Base):
    __tablename__ = "medications"

    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[str] = mapped_column(String(128), index=True, nullable=False)
    name: Mapped[str] = mapped_column(String(255), nullable=False)
    dosage: Mapped[Optional[str]] = mapped_column(String(128), nullable=True)
    schedule_type: Mapped[str] = mapped_column(String(64), nullable=False, default="daily")
    slots_json: Mapped[str] = mapped_column(Text, nullable=False, default="{}")
    slot_times_json: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    meal_timing: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)
    duration_days: Mapped[Optional[int]] = mapped_column(Integer, nullable=True)
    start_date: Mapped[Optional[str]] = mapped_column(String(32), nullable=True)
    needs_review: Mapped[bool] = mapped_column(Boolean, nullable=False, default=False)
    notes: Mapped[Optional[str]] = mapped_column(Text, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, default=_utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, default=_utcnow, onupdate=_utcnow)


class DoseLogDB(Base):
    __tablename__ = "dose_logs"

    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[str] = mapped_column(String(128), index=True, nullable=False)
    medication_id: Mapped[str] = mapped_column(String(64), index=True, nullable=False)
    scheduled_for: Mapped[Optional[str]] = mapped_column(String(64), nullable=True)
    slot: Mapped[str] = mapped_column(String(32), nullable=False)
    dose_amount: Mapped[str] = mapped_column(String(32), nullable=False)
    status: Mapped[str] = mapped_column(String(32), nullable=False)
    logged_at: Mapped[str] = mapped_column(String(64), nullable=False)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), nullable=False, default=_utcnow)
