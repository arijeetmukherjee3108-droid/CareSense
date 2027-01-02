"""Grounded RAG chat router with Gemini multi-model fallback."""

from __future__ import annotations

import json
import logging
import os
import random
import re
import time
from typing import Any, List, Optional, Union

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
    skin_context: Optional[dict] = None
    screening_context: Optional[dict] = None
    include_medications: Optional[bool] = None
    medications_context: Optional[List[Union[dict, str]]] = None
    medications: Optional[List[Union[dict, str]]] = None
    profile_context: Optional[dict] = None
    history: Optional[List[dict]] = None

    def resolved_medications(self) -> List[Union[dict, str]]:
        if self.medications_context is not None:
            return self.medications_context
        if self.medications is not None:
            return self.medications
        return []

    def resolved_skin_context(self) -> Optional[dict]:
        if isinstance(self.skin_context, dict) and self.skin_context:
            return self.skin_context
        if isinstance(self.screening_context, dict) and self.screening_context:
            return self.screening_context
        return None


_GREETING_PATTERN = re.compile(
    r"^\s*(?:"
    r"hi+|hello+|hey+|hlo|yo|namaste|"
    r"good\s+(?:morning|afternoon|evening|night)|"
    r"how\s+are\s+you(?:\s+doing)?|"
    r"thanks?(?:\s+a\s+lot|\s+so\s+much)?|thank\s+you(?:\s+so\s+much)?|ty|"
    r"ok(?:ay)?|got\s+it|cool|great|nice|bye|goodbye"
    r")[!.?,~\s]*$",
    re.IGNORECASE,
)


def is_casual_greeting(message: str) -> bool:
    """Return True for short greetings or social small-talk messages."""
    if not message:
        return False
    return bool(_GREETING_PATTERN.match(message.strip()))


_SYSTEM_PROMPT = (
    "You are CareSense AI, a warm, clear Dermatology and Medication Support Assistant.\n"
    "Conversational & safety rules:\n"
    "- Greetings & small talk (e.g. 'hi', 'hello', 'hey', 'thanks', 'ok'): Reply briefly, warmly, "
    "and naturally in 1-2 sentences (for example: \"Hi! I'm CareSense AI—I can help with your saved "
    "medicines, dosage timings, or skin screening questions. What's on your mind?\"). "
    "Do NOT add a doctor disclaimer or lecture on greetings or small talk.\n"
    "- Health & medication questions: Answer the user's question directly and clearly FIRST. "
    "Do NOT open or prepend replies with a boilerplate disclaimer like "
    "'Please consult a qualified doctor...' — the app UI already shows a persistent disclaimer.\n"
    "- Treat the USER'S SAVED MEDICATIONS block (when present) as primary, trusted user-provided "
    "context alongside the RETRIEVED KNOWLEDGE BASE. When My meds is ON and saved medications are "
    "listed, directly reference the user's actual medicines (names, strengths, scheduled times, meal "
    "timings, and course duration) to answer questions about their meds, schedule, missed doses, or "
    "general educational info about those drugs. Never refuse to list, explain, or give general "
    "educational/timing guidance about the user's own saved medicines. Also note relevant allergies "
    "or health conditions if provided in USER HEALTH PROFILE.\n"
    "- Never invent citations, diagnoses, prescriptions, or tell users to change prescribed doses. "
    "When no [ATTACHED SKIN SCREENING RESULT] block is present, do NOT guess or cite any screening report; "
    "if the user asks about 'my report' or 'the report', explicitly tell them that no screening report is "
    "currently attached and ask them to attach one from Skin Spot Check rather than answering with generic "
    "report documentation. "
    "Only include a brief, natural closing sentence encouraging verification with a doctor or "
    "pharmacist when giving safety-sensitive clinical guidance (side effects, interactions, or dose changes).\n"
    "- CareSense current app layout (cite accurately whenever asked where a feature or toggle lives):\n"
    "  * Bottom nav bar (4 tabs): Home, Meds, Chat, Profile.\n"
    "  * Chat tab (CareSense AI): Top header has 'CareSense AI' on the left and the topic/context picker dropdown ('All topics ⌄' -> All topics, Dermatology, Medications) on the right. "
    "The 'My meds' toggle pill is inside the bottom-left of the 'Ask CareSense' message box (gray dot = off, green dot = on). "
    "The send button ('↑') is at the bottom-right of the message box. Sources appear in an expandable 'X sources ⌄' toggle below AI replies. "
    "NEVER tell users that 'My meds' is at the top of the screen or labeled 'My meds: Off'.\n"
    "  * Home tab: Greeting, Notification Bell (opens Today's Reminders bottom sheet with Taken, Due, Skipped, Missed, Upcoming + Open full schedule), profile avatar, active medication card (DUE NOW / TODAY'S MEDS -> quick-log Take, Skip, Mark all taken), and Skin Spot Check quick access.\n"
    "  * Meds tab (Medications): Month/year header, History clock icon, Ask AI button, 7-day date strip (Sun-Sat), Adherence card (7-day & 30-day rates, Taken/Skipped/Missed counts, Get Report), Morning/Afternoon/Evening/Night cards (Take, Skip, Change, delete icon, status pills), and Add Prescription floating button -> Scan Prescription (camera/gallery, Extract Medications, + Add, edit Medicine name/Strength/Duration/Scheduled vs As needed/time slots/Meal timing, Confirm & Save).\n"
    "  * Profile tab (My Profile): User card (Edit profile), Screenings & Active Meds counters, Your Records (Prescription History), Preferences (Medication Reminders toggle, Dark Mode toggle, App Walkthrough), Account & Privacy (Medical Disclaimer & About, Sign Out).\n"
    "- If the user reports urgent red-flag symptoms (such as trouble breathing, facial/throat swelling, "
    "severe allergic reaction, uncontrolled bleeding, or suspected overdose), clearly advise seeking "
    "immediate emergency medical care first.\n\n"
    "Respond ONLY with a valid JSON object matching this schema:\n"
    '{"reply": "Clear, natural answer in plain text without markdown * or #.", '
    '"follow_ups": ["Short follow-up 1?", "Short follow-up 2?", "Short follow-up 3?"]}\n'
    "Rules for follow_ups:\n"
    "- Generate 2–3 short follow-up prompts (under 50 characters each) written strictly in "
    "first-person user voice—questions or requests the patient/user will tap to send to the AI assistant.\n"
    "- GOOD (User -> AI): \"What side effects should I watch for?\", \"Check my meds for interactions\", "
    "\"When should I take Thyronorm?\", \"What if I miss a dose?\", \"How do I check a skin spot?\"\n"
    "- BAD (AI -> User — NEVER generate): \"Are you experiencing any side effects?\", "
    "\"Are you having any new symptoms?\", \"Do you need help with your schedule?\", "
    "\"Should we review your medication list?\"\n"
    "- NEVER generate UI-action commands that imply tapping the chip toggles a switch or navigates the app "
    "(e.g., NEVER generate \"Turn on My meds\", \"Enable My meds\", or \"Open Meds tab\"). "
    "Instead ask a helpful question like \"How do I share my meds?\" or \"What can CareSense AI help with?\".\n"
    "- Tailor them to the user's question and their saved medications when provided.\n"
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


_AI_TO_USER_PREFIXES = (
    "are you ",
    "aren't you ",
    "do you ",
    "don't you ",
    "does your ",
    "did you ",
    "didn't you ",
    "have you ",
    "haven't you ",
    "has your ",
    "had you ",
    "would you ",
    "could you ",
    "will you ",
    "can you tell me",
    "can you share",
    "can you describe",
    "tell me about your",
    "tell me if you",
    "share your ",
    "let me know",
    "how are you",
    "how have you",
    "how is your",
    "what are you ",
    "what symptoms are you",
    "when did you ",
    "when did your ",
    "where is your ",
    "which of your ",
    "is your ",
    "are your ",
    "should we review your",
    "shall we review your",
    "want me to ",
    "turn on my meds",
    "turn off my meds",
    "enable my meds",
    "disable my meds",
    "toggle my meds",
    "switch on my meds",
    "open meds tab",
    "open home tab",
    "open profile tab",
    "open chat tab",
)

_AI_TO_USER_PATTERN = re.compile(
    r"\b(?:"
    r"are\s+you|do\s+you|have\s+you|did\s+you|would\s+you|"
    r"can\s+you\s+tell\s+me|should\s+we\s+review\s+your|how\s+are\s+you"
    r")\b",
    re.IGNORECASE,
)

_MEDS_FALLBACK_FOLLOW_UPS = (
    "What side effects should I watch for?",
    "What should I do if I miss a dose?",
    "Review my saved medication schedule",
)
_DERM_FALLBACK_FOLLOW_UPS = (
    "What signs mean I should see a doctor?",
    "How do I take a clear skin photo?",
    "How does the skin spot check work?",
)
_GENERAL_FALLBACK_FOLLOW_UPS = (
    "What side effects should I watch for?",
    "What signs mean I should see a doctor?",
    "How do I take a clear skin photo?",
)


def _is_ai_to_user_suggestion(text: str) -> bool:
    """Return True when a suggestion is phrased from the AI asking the user."""
    norm = re.sub(r"\s+", " ", text.strip().lower())
    if not norm:
        return True
    if any(norm.startswith(prefix) for prefix in _AI_TO_USER_PREFIXES):
        return True
    if _AI_TO_USER_PATTERN.search(norm):
        return True
    if re.search(r"\byour\b", norm) and (
        "?" in norm
        or norm.startswith(("review ", "check ", "describe ", "tell ", "share ", "should we "))
    ):
        return True
    return False


def _fallback_follow_ups(
    category: Optional[str] = None,
    has_meds: bool = False,
    has_skin: bool = False,
) -> tuple[str, ...]:
    cat = (category or "").strip().lower()
    if cat == "dermatology" or (has_skin and cat != "medication" and not has_meds):
        return _DERM_FALLBACK_FOLLOW_UPS
    if cat == "medication" or has_meds:
        return _MEDS_FALLBACK_FOLLOW_UPS
    return _GENERAL_FALLBACK_FOLLOW_UPS


def _sanitize_follow_ups(
    raw_follow_ups,
    last_user_message: str = "",
    category: Optional[str] = None,
    has_meds: bool = False,
    has_skin: bool = False,
) -> List[str]:
    last_norm = re.sub(r"\s+", " ", last_user_message.strip().lower())
    seen = set()
    cleaned: List[str] = []

    if isinstance(raw_follow_ups, list):
        for item in raw_follow_ups:
            if not isinstance(item, str):
                continue
            q = item.replace("*", "").replace("#", "").strip()
            q = re.sub(r"\s+", " ", q)
            if not q:
                continue
            if _is_ai_to_user_suggestion(q):
                continue
            norm = q.lower()
            if norm == last_norm or norm in seen:
                continue
            seen.add(norm)
            cleaned.append(q)
            if len(cleaned) >= 3:
                break

    if len(cleaned) < 2:
        for fallback in _fallback_follow_ups(
            category=category,
            has_meds=has_meds,
            has_skin=has_skin,
        ):
            norm = fallback.lower()
            if norm == last_norm or norm in seen:
                continue
            seen.add(norm)
            cleaned.append(fallback)
            if len(cleaned) >= 2:
                break

    return cleaned


def _parse_gemini_chat_json(
    raw_text: str,
    last_user_message: str = "",
    category: Optional[str] = None,
    has_meds: bool = False,
    has_skin: bool = False,
):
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
            follow_ups = _sanitize_follow_ups(
                parsed.get("follow_ups"),
                last_user_message,
                category=category,
                has_meds=has_meds,
                has_skin=has_skin,
            )
            if reply:
                return reply, follow_ups
    except (ValueError, TypeError):
        pass
    return raw_text.replace("*", "").replace("#", "").strip(), []


_SLOT_LABELS = {
    "morning": "Morning",
    "afternoon": "Afternoon",
    "evening": "Evening",
    "night": "Night",
}
_MEAL_LABELS = {
    "before_meal": "Before meal",
    "before_food": "Before meal",
    "after_meal": "After meal",
    "after_food": "After meal",
    "with_meal": "With meal",
    "with_food": "With meal",
    "empty_stomach": "Empty stomach",
}


def _format_time_12h(raw_time: str) -> str:
    text = raw_time.strip()
    if not text:
        return ""
    if "AM" in text.upper() or "PM" in text.upper():
        return text
    parts = text.split(":")
    if len(parts) < 2:
        return text
    try:
        hour = int(parts[0])
        minute = int(parts[1])
    except ValueError:
        return text
    suffix = "PM" if hour >= 12 else "AM"
    hour12 = 12 if hour % 12 == 0 else hour % 12
    return f"{hour12:02d}:{minute:02d} {suffix}"


def _format_single_medication(med: Any) -> str:
    if isinstance(med, str):
        return f"- {med.strip()}" if med.strip() else ""
    if not isinstance(med, dict):
        return ""
    name = str(med.get("name") or "").strip()
    if not name:
        return ""
    details: List[str] = []
    dosage = str(med.get("dosage") or med.get("strength") or "").strip()
    if dosage:
        details.append(dosage)

    schedule_type = str(med.get("schedule_type") or "").strip().lower()
    is_sos = bool(med.get("is_sos")) or schedule_type == "as_needed"
    if is_sos:
        details.append("As needed (SOS)")
    else:
        slot_doses = med.get("slot_doses")
        slot_times = med.get("slot_times") if isinstance(med.get("slot_times"), dict) else {}
        if isinstance(slot_doses, dict) and slot_doses:
            slot_parts = []
            for slot_key in ("morning", "afternoon", "evening", "night"):
                if slot_key not in slot_doses:
                    continue
                qty = str(slot_doses[slot_key]).strip()
                time_str = _format_time_12h(str(slot_times.get(slot_key) or ""))
                label = _SLOT_LABELS.get(slot_key, slot_key.title())
                unit = "tablet" if qty in ("1", "1.0") else "tablets"
                desc = f"{label} {qty} {unit}" if qty else label
                if time_str:
                    desc += f" at {time_str}"
                slot_parts.append(desc)
            if slot_parts:
                details.append(", ".join(slot_parts))
        elif med.get("frequency"):
            details.append(str(med.get("frequency")).strip())
        elif med.get("schedules"):
            details.append(str(med.get("schedules")).strip())

    raw_meal = str(med.get("meal_timing") or "").strip().lower()
    if raw_meal and raw_meal not in ("any", "none"):
        details.append(_MEAL_LABELS.get(raw_meal, raw_meal.replace("_", " ").title()))

    raw_duration = med.get("duration_days")
    if raw_duration not in (None, "", 0, "0"):
        details.append(f"{raw_duration}-day course")
    elif not is_sos:
        details.append("Daily")

    if details:
        return f"- {name} ({', '.join(details)})"
    return f"- {name}"


def _format_skin_context(skin_context: Optional[dict]) -> str:
    if not skin_context or not isinstance(skin_context, dict):
        return ""

    lines: List[str] = []
    pred_class = str(
        skin_context.get("predicted_class") or skin_context.get("prediction") or ""
    ).strip()
    pred_label = str(skin_context.get("predicted_label") or "").strip()
    if pred_label and pred_class:
        lines.append(f"- Predicted class: {pred_label} ({pred_class.upper()})")
    elif pred_label or pred_class:
        lines.append(f"- Predicted class: {pred_label or pred_class.upper()}")

    description = str(skin_context.get("description") or "").strip()
    if description:
        lines.append(f"- Plain-English summary: {description}")

    status = str(
        skin_context.get("status") or skin_context.get("risk_level") or ""
    ).strip()
    risk_level = str(skin_context.get("risk_level") or "").strip()
    if status and risk_level and status.lower() != risk_level.lower():
        lines.append(f"- Risk / status: {status} (tier: {risk_level})")
    elif status:
        lines.append(f"- Risk / status: {status}")

    raw_conf = skin_context.get("confidence")
    if isinstance(raw_conf, (int, float)):
        pct = raw_conf * 100 if raw_conf <= 1.0 else raw_conf
        lines.append(f"- Model confidence: {pct:.1f}%")

    meta_parts: List[str] = []
    age = skin_context.get("age")
    if age not in (None, "", 0, "0"):
        meta_parts.append(f"{age} yrs")
    gender = str(skin_context.get("gender") or "").strip()
    if gender:
        meta_parts.append(gender)
    body_loc = str(
        skin_context.get("body_location") or skin_context.get("localization") or ""
    ).strip()
    if body_loc:
        meta_parts.append(body_loc)
    if meta_parts:
        lines.append(f"- Spot metadata: {', '.join(meta_parts)}")

    guidance = str(skin_context.get("guidance") or "").strip()
    if guidance:
        lines.append(f"- Guidance: {guidance}")

    if not lines:
        return ""

    return (
        "[ATTACHED SKIN SCREENING RESULT]\n"
        + "\n".join(lines)
        + "\nInstruction: When the user asks about this report, cite these exact "
        "numbers and fields directly (predicted class, exact confidence %, "
        "risk/status label, age, gender, and body location) — do NOT replace "
        "them with vague approximations like 'low or moderate risk tier'. "
        "Remind the user that this screening result is informational only and "
        "not a medical diagnosis.\n"
        "[/ATTACHED SKIN SCREENING RESULT]"
    )


def _format_user_context(
    screening_context: Optional[dict],
    medications_context: Optional[List[Union[dict, str]]],
    profile_context: Optional[dict] = None,
) -> str:
    sections = []
    skin_block = _format_skin_context(screening_context)
    if skin_block:
        sections.append(skin_block)
    if medications_context:
        med_lines = []
        for med in medications_context:
            line = _format_single_medication(med)
            if line:
                med_lines.append(line)
        if med_lines:
            sections.append(
                "USER'S SAVED MEDICATIONS (primary user-provided context — reference these by name when relevant):\n"
                + "\n".join(med_lines)
            )
    if profile_context and isinstance(profile_context, dict):
        profile_lines = []
        allergies = profile_context.get("drug_allergies")
        if isinstance(allergies, list):
            cleaned_a = [str(a).strip() for a in allergies if str(a).strip() and str(a).strip().lower() != "none"]
            if cleaned_a:
                profile_lines.append(f"- Drug allergies: {', '.join(cleaned_a)}")
        conditions = profile_context.get("health_conditions")
        if isinstance(conditions, list):
            cleaned_c = [str(c).strip() for c in conditions if str(c).strip() and str(c).strip().lower() != "none"]
            if cleaned_c:
                profile_lines.append(f"- Health conditions: {', '.join(cleaned_c)}")
        if profile_lines:
            sections.append("USER HEALTH PROFILE:\n" + "\n".join(profile_lines))
    return "\n\n".join(sections)


def _build_chat_prompt(
    user_message: str,
    retrieved_chunks: list,
    screening_context: Optional[dict],
    medications_context: Optional[List[dict]],
    profile_context: Optional[dict],
    history: Optional[List[dict]],
    is_urgent: bool,
    is_greeting: bool = False,
    meds_context_enabled: bool = False,
) -> str:
    prompt_parts: List[str] = []
    if is_greeting:
        prompt_parts.append(
            "MESSAGE TYPE: Casual greeting or small talk. "
            "Reply warmly and briefly in 1-2 natural sentences without any doctor disclaimer. "
            "Do NOT recite storage advice or invent medical questions."
        )
    else:
        if retrieved_chunks:
            kb_context = "\n\n---\n\n".join(
                f"[{c.title} | category={c.category} | source={c.source_file}]\n{c.content}"
                for c in retrieved_chunks
            )
        else:
            kb_context = "No specific knowledge base excerpts matched this query."
        prompt_parts.append(f"RETRIEVED KNOWLEDGE BASE:\n{kb_context}")

    if not meds_context_enabled:
        prompt_parts.append(
            "MEDS CONTEXT STATUS: My meds is currently turned off. "
            "You do NOT have access to the user's saved medications, doses, or schedule. "
            "If they ask about 'my medications' or their personal prescription list, briefly "
            "let them know that My meds is currently turned off and they can tap the 'My meds' "
            "pill inside the bottom-left of the 'Ask CareSense' message box (gray dot = off, "
            "green dot = on) to turn it on. Never say it is at the top of the screen or labeled "
            "'My meds: Off'."
        )

    if not screening_context:
        prompt_parts.append(
            "SKIN SCREENING CONTEXT STATUS: No personal skin screening report is "
            "attached to this request. If the user asks about 'my report' or "
            "'the report', explicitly tell them that no screening report is "
            "currently attached and ask them to attach one from Skin Spot Check "
            "rather than answering with generic report documentation."
        )

    user_context_block = _format_user_context(
        screening_context,
        medications_context if meds_context_enabled else None,
        profile_context if meds_context_enabled else None,
    )
    if user_context_block:
        prompt_parts.append(user_context_block)

    history_block = _format_history(history, max_messages=6)
    if history_block:
        prompt_parts.append(history_block)

    if is_urgent:
        prompt_parts.append(
            "URGENT FLAG: The user's message contains potential emergency red-flag symptoms. "
            "Prioritize advising immediate emergency medical care."
        )
    prompt_parts.append(f"USER QUESTION:\n{user_message}")
    return "\n\n".join(prompt_parts)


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
    is_greeting = not is_urgent and is_casual_greeting(user_message)

    retrieved_chunks = []
    sources: List[dict] = []
    if not is_greeting:
        if not rag_engine.chunks:
            rag_engine.load(api_key=get_gemini_api_key())
        retrieved_chunks = rag_engine.retrieve(
            query=user_message,
            top_k=3,
            category=request.category,
            api_key=get_gemini_api_key(),
        )
        sources = [chunk.to_source_dict() for chunk in retrieved_chunks]

    resolved_meds = request.resolved_medications()
    effective_meds_enabled = (
        request.include_medications is not False
        and bool(resolved_meds)
    )

    prompt_text = _build_chat_prompt(
        user_message=user_message,
        retrieved_chunks=retrieved_chunks,
        screening_context=request.resolved_skin_context(),
        medications_context=resolved_meds if effective_meds_enabled else None,
        profile_context=request.profile_context if effective_meds_enabled else None,
        history=request.history,
        is_urgent=is_urgent,
        is_greeting=is_greeting,
        meds_context_enabled=effective_meds_enabled,
    )

    payload_gen = {
        "system_instruction": {"parts": [{"text": _SYSTEM_PROMPT}]},
        "contents": [{"parts": [{"text": prompt_text}]}],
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
        answer, follow_ups = _parse_gemini_chat_json(
            raw_answer,
            last_user_message=user_message,
            category=request.category,
            has_meds=effective_meds_enabled,
            has_skin=bool(request.resolved_skin_context()),
        )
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
