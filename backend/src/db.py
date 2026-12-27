"""SQLAlchemy 2.x database layer (Neon PostgreSQL in prod, SQLite locally)."""

from __future__ import annotations

import logging
import os
from typing import Generator

from dotenv import load_dotenv
from sqlalchemy import create_engine, text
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


def init_db() -> None:
    # Import ORM models so metadata registers every table before create_all.
    from src import models  # noqa: F401

    Base.metadata.create_all(bind=engine)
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
