"""CareSense FastAPI application entrypoint (modular routers, lazy TensorFlow)."""

from __future__ import annotations

import logging
import os
from contextlib import asynccontextmanager

from dotenv import load_dotenv
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

load_dotenv(override=True)

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger("caresense")

from src.auth import is_auth_configured  # noqa: E402
from src.db import check_db_connection, init_db  # noqa: E402
from src.rag import rag_engine  # noqa: E402
from src.routers import chat, dose_logs, meds, skin, user  # noqa: E402

# Re-exported helpers for backward compatibility with existing tests & eval scripts
from src.routers.chat import (  # noqa: E402, F401
    _format_history,
    _get_gemini_model_chain,
    _parse_gemini_chat_json,
    get_gemini_api_key,
    has_valid_gemini_key,
)
from src.routers.meds import parse_prescription_text  # noqa: E402, F401


@asynccontextmanager
async def lifespan(_app: FastAPI):
    init_db()
    rag_engine.load(api_key=get_gemini_api_key() if has_valid_gemini_key() else "")
    yield


app = FastAPI(title="CareSense API", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(meds.router)
app.include_router(dose_logs.router)
app.include_router(user.router)
app.include_router(chat.router)
app.include_router(skin.router)


@app.get("/")
def root():
    return {"service": "CareSense API", "status": "ok"}


@app.get("/health")
def health_check():
    db_ok = check_db_connection()
    screening_available = skin.is_skin_screening_available()
    return {
        "status": "ok",
        "db": "connected" if db_ok else "error",
        "skin_model_enabled": skin.is_skin_model_enabled(),
        "skin_screening_available": screening_available,
        "auth_configured": is_auth_configured(),
    }
