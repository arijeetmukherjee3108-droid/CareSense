"""Grounded RAG chat router with Gemini multi-model fallback."""

from __future__ import annotations

import json
import logging
import os
import random
import re
import time
from typing import List, Optional

import requests
from dotenv import load_dotenv
from fastapi import APIRouter, HTTPException
from pydantic import BaseModel

from src.rag import detect_red_flags, rag_engine

load_dotenv(override=True)
logger = logging.getLogger("caresense.chat")

router = APIRouter(tags=["chat"])

_DEFAULT_GEMINI_MODELS = [
    "gemini-3.5-flash-lite",
    "gemini-3.8-flash",
    "gemini-3.1-flash-lite",
]
_TRANSIENT_STATUS_CODES = {429, 503}
_PLACEHOLDER_KEYS = {
    "",
    "YOUR_GEMINI_API_KEY_HERE",
    "your_api_key_here",
    "your_gemini_api_key_here",
}


def get_gemini_api_key() -> str:
    return os.environ.get("GEMINI_API_KEY", "").strip()


def has_valid_gemini_key() -> bool:
    key = get_gemini_api_key()
    return bool(key) and key not in _PLACEHOLDER_KEYS


def _get_gemini_model_chain():
    override = os.environ.get("GEMINI_MODEL", "").strip()
    if override:
        return [override] + [m for m in _DEFAULT_GEMINI_MODELS if m != override]
    return list(_DEFAULT_GEMINI_MODELS)


def _generate_with_gemini_fallback(payload_gen: dict, max_retries_per_model: int = 2):
    api_key = get_gemini_api_key()
    models = _get_gemini_model_chain()
    last_error = "No Gemini models configured."

    for model_idx, model_name in enumerate(models):
        url_gen = (
            f"https://generativelanguage.googleapis.com/v1beta/models/"
            f"{model_name}:generateContent?key={api_key}"
        )

        for attempt in range(max_retries_per_model + 1):
            try:
                resp = requests.post(url_gen, json=payload_gen, timeout=30)
                status_code = resp.status_code
                try:
                    res_gen = resp.json()
                except ValueError:
                    res_gen = {}

                if status_code == 200 and "candidates" in res_gen and len(res_gen["candidates"]) > 0:
                    logger.info(
                        "Gemini chat served by model='%s' (attempt %d/%d).",
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                    )
                    return res_gen, model_name, None

                error_msg = (
                    res_gen.get("error", {}).get("message")
                    if isinstance(res_gen, dict) and isinstance(res_gen.get("error"), dict)
                    else resp.text or f"HTTP {status_code}"
                )
                last_error = f"{model_name} (HTTP {status_code}): {error_msg}"

                if status_code in _TRANSIENT_STATUS_CODES and attempt < max_retries_per_model:
                    delay = (2 ** attempt) + random.uniform(0, 0.5)
                    logger.warning(
                        "Transient HTTP %d from model='%s' (attempt %d/%d). Retrying in %.2fs...",
                        status_code,
                        model_name,
                        attempt + 1,
                        max_retries_per_model + 1,
                        delay,
                    )
                    time.sleep(delay)
                    continue

                if model_idx < len(models) - 1:
                    logger.warning(
                        "Model='%s' failed (%s). Falling back to '%s'.",
                        model_name,
                        last_error,
                        models[model_idx + 1],
                    )
                break
            except requests.RequestException as exc:
                last_error = f"{model_name} (network error): {exc}"
                if attempt < max_retries_per_model:
                    delay = (2 ** attempt) + random.uniform(0, 0.5)
                    time.sleep(delay)
                    continue
                break

    return None, None, last_error


class ChatRequest(BaseModel):
    message: str
    category: Optional[str] = None
    screening_context: Optional[dict] = None
    medications_context: Optional[List[dict]] = None
    history: Optional[List[dict]] = None


_SYSTEM_PROMPT = (
    "You are CareSense, a grounded Dermatology and Medication Support Assistant. "
    "Answer strictly using the retrieved knowledge base excerpts and any user context provided below. "
    "Do NOT invent facts, diagnoses, or citations not present in the context. "
    "Never diagnose medical conditions, never prescribe medications, and never advise changing dosages. "
    "Keep responses clear, concise, and easy to understand. "
    "Always remind the user to consult a qualified doctor, dermatologist, or pharmacist for medical advice. "
    "If the user reports urgent red-flag symptoms (such as trouble breathing, facial/throat swelling, "
    "severe allergic reaction, uncontrolled bleeding, or suspected overdose), clearly advise seeking "
    "immediate emergency medical care first.\n\n"
    "Respond ONLY with a valid JSON object matching this schema:\n"
    '{"reply": "Concise, helpful answer in plain text without markdown * or #.", '
    '"follow_ups": ["Short follow-up 1?", "Short follow-up 2?", "Short follow-up 3?"]}\n'
    "Rules for follow_ups:\n"
    "- Provide 2 to 3 short questions (each <= 10 words).\n"
    "- Keep them directly relevant to the conversation, retrieved context, screening_context, or medications_context.\n"
    "- Align them with CareSense topics (dermatology screening, Grad-CAM, prescriptions/medications, or dermatologist prep).\n"
    "- Keep them non-diagnostic and do NOT repeat the user's last question."
)


def _format_history(history: Optional[List[dict]], max_messages: int = 6) -> str:
    if not history:
        return ""
    lines = []
    for item in history[-max_messages:]:
        if not isinstance(item, dict):
            continue
        raw_role = str(item.get("role") or item.get("sender") or "").strip().lower()
        role_label = "User" if raw_role == "user" else "Assistant"
        text = str(item.get("text") or "").strip()
        if text:
            lines.append(f"{role_label}: {text}")
    if not lines:
        return ""
    return "RECENT CONVERSATION HISTORY:\n" + "\n".join(lines)


def _sanitize_follow_ups(raw_follow_ups, last_user_message: str = "") -> List[str]:
    if not isinstance(raw_follow_ups, list):
        return []
    last_norm = re.sub(r"\s+", " ", last_user_message.strip().lower())
    seen = set()
    cleaned: List[str] = []
    for item in raw_follow_ups:
        if not isinstance(item, str):
            continue
        q = item.replace("*", "").replace("#", "").strip()
        q = re.sub(r"\s+", " ", q)
        if not q:
            continue
        norm = q.lower()
        if norm == last_norm or norm in seen:
            continue
        seen.add(norm)
        cleaned.append(q)
        if len(cleaned) >= 3:
            break
    return cleaned


def _parse_gemini_chat_json(raw_text: str, last_user_message: str = ""):
    if not raw_text:
        return "", []
    candidate = raw_text.strip()
    if candidate.startswith("```"):
        candidate = re.sub(r"^```(?:json)?\s*", "", candidate, flags=re.IGNORECASE)
        candidate = re.sub(r"\s*```$", "", candidate).strip()
    try:
        parsed = json.loads(candidate)
        if isinstance(parsed, dict):
            reply = str(parsed.get("reply") or "").replace("*", "").replace("#", "").strip()
            follow_ups = _sanitize_follow_ups(parsed.get("follow_ups"), last_user_message)
            if reply:
                return reply, follow_ups
    except (ValueError, TypeError):
        pass
    return raw_text.replace("*", "").replace("#", "").strip(), []


def _format_user_context(
    screening_context: Optional[dict],
    medications_context: Optional[List[dict]],
) -> str:
    sections = []
    if screening_context:
        details = ", ".join(
            f"{k}: {v}" for k, v in screening_context.items() if v is not None
        )
        if details:
            sections.append(f"USER SCREENING CONTEXT:\n{details}")
    if medications_context:
        med_lines = []
        for med in medications_context:
            if not isinstance(med, dict):
                continue
            parts = []
            for key in ("name", "dosage", "frequency", "slot_doses", "meal_timing", "duration_days", "schedules"):
                val = med.get(key)
                if val not in (None, "", [], {}):
                    parts.append(f"{key}={val}")
            if parts:
                med_lines.append("- " + ", ".join(parts))
        if med_lines:
            sections.append("USER ACTIVE MEDICATIONS CONTEXT:\n" + "\n".join(med_lines))
    return "\n\n".join(sections)


@router.post("/chat")
async def chat_with_ai(request: ChatRequest):
    user_message = request.message.strip()
    if not user_message:
        raise HTTPException(status_code=400, detail="Message cannot be empty.")

    if not has_valid_gemini_key():
        raise HTTPException(
            status_code=503,
            detail="GEMINI_API_KEY is not configured. Please set it in backend/.env and restart the server.",
        )

    is_urgent = detect_red_flags(user_message)
    if not rag_engine.chunks:
        rag_engine.load(api_key=get_gemini_api_key())

    retrieved_chunks = rag_engine.retrieve(
        query=user_message,
        top_k=3,
        category=request.category,
        api_key=get_gemini_api_key(),
    )
    sources = [chunk.to_source_dict() for chunk in retrieved_chunks]

    if retrieved_chunks:
        kb_context = "\n\n---\n\n".join(
            f"[{c.title} | category={c.category} | source={c.source_file}]\n{c.content}"
            for c in retrieved_chunks
        )
    else:
        kb_context = "No matching knowledge base excerpts were found for this query."

    user_context_block = _format_user_context(
        request.screening_context,
        request.medications_context,
    )

    prompt_parts = [f"RETRIEVED KNOWLEDGE BASE:\n{kb_context}"]
    if user_context_block:
        prompt_parts.append(user_context_block)
    history_block = _format_history(request.history, max_messages=6)
    if history_block:
        prompt_parts.append(history_block)
    if is_urgent:
        prompt_parts.append(
            "URGENT FLAG: The user's message contains potential emergency red-flag symptoms. "
            "Prioritize advising immediate emergency medical care."
        )
    prompt_parts.append(f"USER QUESTION:\n{user_message}")

    payload_gen = {
        "system_instruction": {"parts": [{"text": _SYSTEM_PROMPT}]},
        "contents": [{"parts": [{"text": "\n\n".join(prompt_parts)}]}],
        "generationConfig": {
            "responseMimeType": "application/json",
            "responseSchema": {
                "type": "OBJECT",
                "properties": {
                    "reply": {"type": "STRING"},
                    "follow_ups": {
                        "type": "ARRAY",
                        "items": {"type": "STRING"},
                    },
                },
                "required": ["reply", "follow_ups"],
            },
        },
    }
    res_gen, used_model, err_detail = _generate_with_gemini_fallback(payload_gen)

    if res_gen is not None:
        raw_answer = res_gen["candidates"][0]["content"]["parts"][0]["text"]
        answer, follow_ups = _parse_gemini_chat_json(raw_answer, last_user_message=user_message)
        return {
            "reply": answer,
            "follow_ups": follow_ups,
            "sources": sources,
            "is_urgent": is_urgent,
            "model_used": used_model,
        }

    logger.error("All Gemini fallback models failed: %s", err_detail)
    raise HTTPException(
        status_code=503,
        detail=f"All AI models are temporarily unavailable. Please try again shortly. ({err_detail})",
    )
