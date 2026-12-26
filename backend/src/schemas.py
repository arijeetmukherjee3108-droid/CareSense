"""Locked Pydantic schemas shared across CareSense API endpoints."""

from typing import Dict, List, Literal, Optional
from uuid import uuid4

from pydantic import BaseModel, Field, model_validator

VALID_SLOTS = ("morning", "afternoon", "evening", "night")

DEFAULT_SLOT_TIMES: Dict[str, str] = {
    "morning": "08:00",
    "afternoon": "13:00",
    "evening": "18:00",
    "night": "21:00",
}

ScheduleType = Literal["daily", "as_needed", "unsupported_cadence", "needs_review"]
MealTiming = Literal["before_meal", "after_meal", "with_meal", "any"]


class MedicationRecord(BaseModel):
    id: str = Field(default_factory=lambda: str(uuid4()))
    name: str
    dosage: Optional[str] = None
    frequency_raw: Optional[str] = None
    schedule_type: ScheduleType = "needs_review"
    slot_doses: Dict[str, str] = Field(default_factory=dict)
    slot_times: Dict[str, str] = Field(default_factory=lambda: dict(DEFAULT_SLOT_TIMES))
    meal_timing: MealTiming = "any"
    duration_days: Optional[int] = None
    start_date: Optional[str] = None
    unclear_fields: List[str] = Field(default_factory=list)
    warning_note: Optional[str] = None

    @model_validator(mode="after")
    def enforce_safety_invariants(self) -> "MedicationRecord":
        if self.schedule_type != "daily":
            self.slot_doses = {}
        else:
            self.slot_doses = {
                k: v for k, v in self.slot_doses.items() if k in VALID_SLOTS and v not in ("", "0", "0.0")
            }
            if not self.slot_doses:
                self.schedule_type = "needs_review"
                if "schedule" not in self.unclear_fields:
                    self.unclear_fields.append("schedule")

        if self.schedule_type == "as_needed":
            self.duration_days = None

        return self


class ExtractMedsResponse(BaseModel):
    medicines: List[MedicationRecord]
    raw_text: str = ""
