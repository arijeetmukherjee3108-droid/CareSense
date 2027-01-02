"""SQLAlchemy 2.x database layer (Neon PostgreSQL in prod, SQLite locally)."""

from __future__ import annotations

import logging
import os
from typing import Generator

from dotenv import load_dotenv
from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import DeclarativeBase, Session, sessionmaker

load_dotenv(override=True)
logger = logging.getLogger("caresense.db")


class Base(DeclarativeBase):
    pass


def normalize_database_url(raw_url: str) -> str:
    url = (raw_url or "").strip()
    if not url:
        return "sqlite:///./caresense_local.db"
    if url.startswith("postgres://"):
        url = "postgresql://" + url[len("postgres://"):]
    return url


def _build_engine(database_url: str):
    if database_url.startswith("sqlite"):
        return create_engine(
            database_url,
            connect_args={"check_same_thread": False},
            future=True,
        )
    # Render/Neon serverless-friendly pool settings
    return create_engine(
        database_url,
        pool_pre_ping=True,
        pool_size=3,
        max_overflow=5,
        pool_recycle=300,
        future=True,
    )


DATABASE_URL = normalize_database_url(os.environ.get("DATABASE_URL", ""))
engine = _build_engine(DATABASE_URL)
SessionLocal = sessionmaker(bind=engine, autoflush=False, autocommit=False, expire_on_commit=False)


def _migrate_users_table(target_engine) -> None:
    """Safely add new profile columns to an existing `users` table (Postgres & SQLite)."""
    inspector = inspect(target_engine)
    if "users" not in inspector.get_table_names():
        return

    existing_cols = {col["name"] for col in inspector.get_columns("users")}
    is_sqlite = target_engine.dialect.name == "sqlite"

    json_ddl = "TEXT DEFAULT '[]'" if is_sqlite else "JSON DEFAULT '[]'::json"
    bool_ddl = "BOOLEAN NOT NULL DEFAULT 0" if is_sqlite else "BOOLEAN NOT NULL DEFAULT FALSE"

    desired_columns = {
        "date_of_birth": "VARCHAR(32)",
        "biological_sex": "VARCHAR(32)",
        "blood_group": "VARCHAR(16)",
        "phone_number": "VARCHAR(32)",
        "drug_allergies": json_ddl,
        "health_conditions": json_ddl,
        "morning_dose_time": "VARCHAR(16) NOT NULL DEFAULT '08:00'",
        "afternoon_dose_time": "VARCHAR(16) NOT NULL DEFAULT '13:30'",
        "evening_dose_time": "VARCHAR(16) NOT NULL DEFAULT '18:00'",
        "night_dose_time": "VARCHAR(16) NOT NULL DEFAULT '21:00'",
        "profile_completed": bool_ddl,
    }

    with target_engine.begin() as conn:
        for col_name, col_ddl in desired_columns.items():
            if col_name not in existing_cols:
                conn.execute(text(f"ALTER TABLE users ADD COLUMN {col_name} {col_ddl}"))
                logger.info("Added missing column users.%s", col_name)

        if "medications" in inspector.get_table_names():
            med_cols = {col["name"] for col in inspector.get_columns("medications")}
            if "slot_times_json" not in med_cols:
                conn.execute(text("ALTER TABLE medications ADD COLUMN slot_times_json TEXT"))
                logger.info("Added missing column medications.slot_times_json")


def init_db() -> None:
    # Import ORM models so metadata registers every table before create_all.
    from src import models  # noqa: F401

    Base.metadata.create_all(bind=engine)
    _migrate_users_table(engine)
    logger.info("Database initialized (%s).", "sqlite" if DATABASE_URL.startswith("sqlite") else "postgresql")


def check_db_connection() -> bool:
    try:
        with engine.connect() as conn:
            conn.execute(text("SELECT 1"))
        return True
    except Exception as exc:
        logger.warning("Database health check failed: %s", exc)
        return False


def get_db() -> Generator[Session, None, None]:
    db = SessionLocal()
    try:
        yield db
    finally:
        db.close()
