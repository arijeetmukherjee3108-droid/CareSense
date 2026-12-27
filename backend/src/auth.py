"""Firebase ID token verification dependency for CareSense protected routes."""

from __future__ import annotations

import json
import logging
import os
from dataclasses import dataclass
from typing import Optional

from dotenv import load_dotenv
from fastapi import Header, HTTPException

load_dotenv(override=True)
logger = logging.getLogger("caresense.auth")

_firebase_initialized = False
_firebase_app = None


@dataclass(frozen=True)
class AuthenticatedUser:
    uid: str
    email: Optional[str] = None


def _ensure_firebase_initialized() -> bool:
    """Initializes firebase-admin once from env JSON or credentials file path."""
    global _firebase_initialized, _firebase_app
    if _firebase_initialized:
        return _firebase_app is not None

    try:
        import firebase_admin
        from firebase_admin import credentials
    except ImportError:
        logger.warning("firebase-admin is not installed.")
        _firebase_initialized = True
        return False

    if firebase_admin._apps:
        _firebase_app = firebase_admin.get_app()
        _firebase_initialized = True
        return True

    raw_json = os.environ.get("FIREBASE_SERVICE_ACCOUNT_JSON", "").strip()
    cred_path = (
        os.environ.get("FIREBASE_SERVICE_ACCOUNT_PATH", "").strip()
        or os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "").strip()
    )

    try:
        if raw_json:
            cert_dict = json.loads(raw_json)
            cred = credentials.Certificate(cert_dict)
            _firebase_app = firebase_admin.initialize_app(cred)
            logger.info("Firebase Admin initialized from FIREBASE_SERVICE_ACCOUNT_JSON.")
        elif cred_path and os.path.exists(cred_path):
            cred = credentials.Certificate(cred_path)
            _firebase_app = firebase_admin.initialize_app(cred)
            logger.info("Firebase Admin initialized from credentials file.")
        else:
            logger.warning("Firebase Admin credentials not configured.")
            _firebase_app = None
    except Exception as exc:
        logger.error("Failed to initialize Firebase Admin: %s", exc)
        _firebase_app = None

    _firebase_initialized = True
    return _firebase_app is not None


def is_auth_configured() -> bool:
    return _ensure_firebase_initialized()


def get_current_user(authorization: Optional[str] = Header(None)) -> AuthenticatedUser:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(
            status_code=401,
            detail="Missing or malformed Authorization header. Expected 'Bearer <firebase_id_token>'.",
        )

    token = authorization[len("Bearer "):].strip()
    if not token:
        raise HTTPException(
            status_code=401,
            detail="Authorization Bearer token is empty.",
        )

    if not _ensure_firebase_initialized():
        raise HTTPException(
            status_code=503,
            detail="Firebase authentication is not configured on the server.",
        )

    try:
        from firebase_admin import auth as firebase_auth

        decoded = firebase_auth.verify_id_token(token)
        uid = str(decoded.get("uid") or "").strip()
        if not uid:
            raise HTTPException(status_code=401, detail="Invalid Firebase token: missing uid.")
        return AuthenticatedUser(uid=uid, email=decoded.get("email"))
    except HTTPException:
        raise
    except Exception as exc:
        logger.warning("Firebase token verification failed: %s", exc)
        raise HTTPException(
            status_code=401,
            detail="Invalid or expired Firebase ID token.",
        )
