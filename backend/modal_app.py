"""Modal deployment entrypoint for the CareSense FastAPI backend.

Deploy from the repository root or `backend/`:
    modal deploy backend/modal_app.py

Required secret (`caresense-secrets`):
    - DATABASE_URL
    - GEMINI_API_KEY
    - FIREBASE_CREDENTIALS_JSON (or FIREBASE_CREDENTIALS_B64)
    - ENABLE_SKIN_SCREENING=true (optional, defaults to true)
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

import modal

BACKEND_DIR = Path(__file__).resolve().parent
APP_ROOT = "/app"

# Explicit allowlist patterns keep secrets (.env, serviceAccountKey.json),
# virtualenvs, caches, local SQLite DBs, and eval artifacts out of the image.
_SRC_IGNORE = [
    "**/__pycache__",
    "**/*.pyc",
    "**/.pytest_cache",
]

image = (
    modal.Image.debian_slim(python_version="3.11")
    .apt_install(
        "tesseract-ocr",
        "tesseract-ocr-eng",
        "libgl1",
        "libglib2.0-0",
    )
    .pip_install_from_requirements(str(BACKEND_DIR / "requirements.txt"))
    .pip_install_from_requirements(str(BACKEND_DIR / "requirements-local-ml.txt"))
    .env(
        {
            "PYTHONPATH": APP_ROOT,
            "PYTHONUNBUFFERED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
            "ENABLE_SKIN_SCREENING": "true",
        }
    )
    .add_local_dir(
        str(BACKEND_DIR / "src"),
        remote_path=f"{APP_ROOT}/src",
        ignore=_SRC_IGNORE,
    )
    .add_local_dir(
        str(BACKEND_DIR / "kb"),
        remote_path=f"{APP_ROOT}/kb",
    )
    .add_local_file(
        str(BACKEND_DIR / "outputs" / "model_best.keras"),
        remote_path=f"{APP_ROOT}/outputs/model_best.keras",
    )
)

app = modal.App("caresense-api")


@app.function(
    image=image,
    secrets=[modal.Secret.from_name("caresense-secrets")],
    memory=4096,
    cpu=2.0,
    timeout=300,
    scaledown_window=180,
)
@modal.concurrent(max_inputs=50)
@modal.asgi_app()
def fastapi_app():
    if APP_ROOT not in sys.path:
        sys.path.insert(0, APP_ROOT)
    os.chdir(APP_ROOT)

    from src.main import app as caresense_fastapi_app

    return caresense_fastapi_app
