"""Deterministic generator for 15 synthetic Indian-style clinic prescription PNGs.

All clinic names, doctors, patients, addresses, and phone numbers are 100% fictitious.
Zero real PII/PHI.
"""

from __future__ import annotations

import json
import random
from pathlib import Path
from typing import Any, Dict, List, Tuple

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

SEED = 42
DEFAULT_OUT_DIR = Path(__file__).resolve().parent / "data"


def _load_font(size: int, bold: bool = False) -> ImageFont.ImageFont:
    candidates = (
        [
            "C:/Windows/Fonts/arialbd.ttf",
            "C:/Windows/Fonts/segoeuib.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
        ]
        if bold
        else [
            "C:/Windows/Fonts/arial.ttf",
            "C:/Windows/Fonts/segoeui.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ]
    )
    for path in candidates:
        if Path(path).exists():
            try:
                return ImageFont.truetype(path, size=size)
            except OSError:
                continue
    return ImageFont.load_default()


def _med(
    name: str,
    dosage: str | None,
    frequency_raw: str | None,
    schedule_type: str,
    slot_doses: Dict[str, str],
    meal_timing: str,
    duration_days: int | None,
) -> Dict[str, Any]:
    return {
        "name": name,
        "dosage": dosage,
        "frequency_raw": frequency_raw,
        "schedule_type": schedule_type,
        "slot_doses": slot_doses,
        "meal_timing": meal_timing,
        "duration_days": duration_days,
    }


def _build_specs() -> List[Dict[str, Any]]:
    """Return 15 deterministic synthetic prescriptions (5 per difficulty tier)."""
    return [
        # ---- TIER 1: CLEAN PRINTED (5) ----
        {
            "id": "clean_01",
            "tier": "clean",
            "clinic": "Shanti Care Clinic",
            "doctor": "Dr. Kavita Deshmukh, MBBS, MD",
            "reg": "MCI-48210",
            "patient": "Rohan Kulkarni",
            "age_sex": "34Y / M",
            "date": "12 Dec 2026",
            "lines": [
                "Tab. Paracetamol 500 mg  1-0-1  after food  for 5 days",
                "Tab. Cetirizine 10 mg  HS  for 7 days",
            ],
            "footer": "Follow up after 5 days if symptoms persist.",
            "medications": [
                _med("Paracetamol", "500 mg", "1-0-1", "daily", {"morning": "1", "night": "1"}, "after_meal", 5),
                _med("Cetirizine", "10 mg", "HS", "daily", {"night": "1"}, "any", 7),
            ],
        },
        {
            "id": "clean_02",
            "tier": "clean",
            "clinic": "Sunrise Polyclinic",
            "doctor": "Dr. Arvind Nair, MBBS",
            "reg": "KMC-31904",
            "patient": "Meera Iyer",
            "age_sex": "42Y / F",
            "date": "14 Dec 2026",
            "lines": [
                "Cap. Pantoprazole 40 mg  OD  before breakfast  for 14 days",
                "Tab. Domperidone 10 mg  BD  before food  for 7 days",
                "Tab. Ibuprofen 400 mg  SOS  after food",
            ],
            "footer": "Drink plenty of warm water.",
            "medications": [
                _med("Pantoprazole", "40 mg", "OD", "daily", {"morning": "1"}, "before_meal", 14),
                _med("Domperidone", "10 mg", "BD", "daily", {"morning": "1", "night": "1"}, "before_meal", 7),
                _med("Ibuprofen", "400 mg", "SOS", "as_needed", {}, "after_meal", None),
            ],
        },
        {
            "id": "clean_03",
            "tier": "clean",
            "clinic": "Arogya Family Health Centre",
            "doctor": "Dr. Sameer Joshi, MBBS, DNB",
            "reg": "DMC-77451",
            "patient": "Ananya Verma",
            "age_sex": "29Y / F",
            "date": "15 Dec 2026",
            "lines": [
                "Tab. Amoxicillin 500 mg  TDS  after food  for 5 days",
                "Tab. Montelukast 10 mg  0-0-1  after food  for 10 days",
                "Cap. B-Complex 100 mg  OD  after food  for 14 days",
            ],
            "footer": "Complete full antibiotic course.",
            "medications": [
                _med("Amoxicillin", "500 mg", "TDS", "daily", {"morning": "1", "afternoon": "1", "night": "1"}, "after_meal", 5),
                _med("Montelukast", "10 mg", "0-0-1", "daily", {"night": "1"}, "after_meal", 10),
                _med("B-Complex", "100 mg", "OD", "daily", {"morning": "1"}, "after_meal", 14),
            ],
        },
        {
            "id": "clean_04",
            "tier": "clean",
            "clinic": "Navjeevan Medical Centre",
            "doctor": "Dr. Priya Menon, MBBS, MD",
            "reg": "TMC-60329",
            "patient": "Suresh Patil",
            "age_sex": "55Y / M",
            "date": "18 Dec 2026",
            "lines": [
                "Tab. Telmisartan 40 mg  OD  after breakfast  for 30 days",
                "Tab. Metformin 500 mg  BD  after food  for 30 days",
                "Tab. Atorvastatin 10 mg  0-0-1  for 30 days",
                "Tab. Aspirin 75 mg  1-0-0  after food  for 30 days",
            ],
            "footer": "Monitor blood pressure weekly.",
            "medications": [
                _med("Telmisartan", "40 mg", "OD", "daily", {"morning": "1"}, "after_meal", 30),
                _med("Metformin", "500 mg", "BD", "daily", {"morning": "1", "night": "1"}, "after_meal", 30),
                _med("Atorvastatin", "10 mg", "0-0-1", "daily", {"night": "1"}, "any", 30),
                _med("Aspirin", "75 mg", "1-0-0", "daily", {"morning": "1"}, "after_meal", 30),
            ],
        },
        {
            "id": "clean_05",
            "tier": "clean",
            "clinic": "Greenleaf Clinic",
            "doctor": "Dr. Nikhil Bansal, MBBS",
            "reg": "PMC-90218",
            "patient": "Deepa Chatterjee",
            "age_sex": "38Y / F",
            "date": "20 Dec 2026",
            "lines": [
                "Tab. Azithromycin 500 mg  OD  after food  for 3 days",
                "Tab. Levocetirizine 5 mg  HS  for 5 days",
            ],
            "footer": "Avoid cold beverages for 3 days.",
            "medications": [
                _med("Azithromycin", "500 mg", "OD", "daily", {"morning": "1"}, "after_meal", 3),
                _med("Levocetirizine", "5 mg", "HS", "daily", {"night": "1"}, "any", 5),
            ],
        },
        # ---- TIER 2: MOBILE-CAMERA DEGRADED (5) ----
        {
            "id": "degraded_01",
            "tier": "degraded",
            "clinic": "Seva Polyclinic",
            "doctor": "Dr. Rekha Sharma, MBBS, MD",
            "reg": "RMC-21455",
            "patient": "Vikram Rao",
            "age_sex": "47Y / M",
            "date": "21 Dec 2026",
            "lines": [
                "Tab. Metformin 500 mg  1-0-1  after food  for 30 days",
                "Tab. Glimepiride 1 mg  OD  before breakfast  for 30 days",
            ],
            "footer": "Bring fasting sugar log on next visit.",
            "medications": [
                _med("Metformin", "500 mg", "1-0-1", "daily", {"morning": "1", "night": "1"}, "after_meal", 30),
                _med("Glimepiride", "1 mg", "OD", "daily", {"morning": "1"}, "before_meal", 30),
            ],
        },
        {
            "id": "degraded_02",
            "tier": "degraded",
            "clinic": "Horizon Care Clinic",
            "doctor": "Dr. Farah Khan, MBBS",
            "reg": "GMC-44109",
            "patient": "Neha Kapoor",
            "age_sex": "26Y / F",
            "date": "22 Dec 2026",
            "lines": [
                "Cap. Omeprazole 20 mg  OD  before meal  for 10 days",
                "Tab. Ondansetron 4 mg  SOS  after food",
                "Tab. Paracetamol 650 mg  TDS  after food  for 3 days",
            ],
            "footer": "Maintain oral hydration.",
            "medications": [
                _med("Omeprazole", "20 mg", "OD", "daily", {"morning": "1"}, "before_meal", 10),
                _med("Ondansetron", "4 mg", "SOS", "as_needed", {}, "after_meal", None),
                _med("Paracetamol", "650 mg", "TDS", "daily", {"morning": "1", "afternoon": "1", "night": "1"}, "after_meal", 3),
            ],
        },
        {
            "id": "degraded_03",
            "tier": "degraded",
            "clinic": "Lotus Family Clinic",
            "doctor": "Dr. Vivek Kulkarni, MBBS, MS",
            "reg": "MMC-55823",
            "patient": "Asha Tiwari",
            "age_sex": "61Y / F",
            "date": "23 Dec 2026",
            "lines": [
                "Tab. Amlodipine 5 mg  OD  after food  for 30 days",
                "Tab. Rosuvastatin 10 mg  0-0-1  for 30 days",
            ],
            "footer": "Low salt diet advised.",
            "medications": [
                _med("Amlodipine", "5 mg", "OD", "daily", {"morning": "1"}, "after_meal", 30),
                _med("Rosuvastatin", "10 mg", "0-0-1", "daily", {"night": "1"}, "any", 30),
            ],
        },
        {
            "id": "degraded_04",
            "tier": "degraded",
            "clinic": "Kiran Diagnostics & Clinic",
            "doctor": "Dr. Manoj Sinha, MBBS, MD",
            "reg": "BMC-67912",
            "patient": "Karan Mehta",
            "age_sex": "31Y / M",
            "date": "24 Dec 2026",
            "lines": [
                "Tab. Cefixime 200 mg  BD  after food  for 5 days",
                "Tab. Aceclofenac 100 mg  1-0-1  after food  for 5 days",
                "Cap. Rabeprazole 20 mg  OD  before breakfast  for 5 days",
            ],
            "footer": "Review after 5 days.",
            "medications": [
                _med("Cefixime", "200 mg", "BD", "daily", {"morning": "1", "night": "1"}, "after_meal", 5),
                _med("Aceclofenac", "100 mg", "1-0-1", "daily", {"morning": "1", "night": "1"}, "after_meal", 5),
                _med("Rabeprazole", "20 mg", "OD", "daily", {"morning": "1"}, "before_meal", 5),
            ],
        },
        {
            "id": "degraded_05",
            "tier": "degraded",
            "clinic": "Metro Health Point",
            "doctor": "Dr. Sneha Reddy, MBBS",
            "reg": "APMC-11027",
            "patient": "Harsh Agarwal",
            "age_sex": "40Y / M",
            "date": "25 Dec 2026",
            "lines": [
                "Tab. Fexofenadine 120 mg  OD  for 10 days",
                "Tab. Diclofenac 50 mg  SOS  after food",
            ],
            "footer": "Avoid driving if drowsy.",
            "medications": [
                _med("Fexofenadine", "120 mg", "OD", "daily", {"morning": "1"}, "any", 10),
                _med("Diclofenac", "50 mg", "SOS", "as_needed", {}, "after_meal", None),
            ],
        },
        # ---- TIER 3: CLINICAL EDGE CASES (5) ----
        {
            "id": "edge_01",
            "tier": "edge_cases",
            "clinic": "Apex Endocrine & Care",
            "doctor": "Dr. Siddharth Sen, MBBS, DM",
            "reg": "WMC-88341",
            "patient": "Ritika Sen",
            "age_sex": "52Y / F",
            "date": "26 Dec 2026",
            "lines": [
                "Tab. Thyronorm 0.25 mg  OD  before breakfast",
                "Cap. Cholecalciferol 60,000 IU  once weekly  for 8 weeks",
            ],
            "footer": "REGD. STAMP: APEX CARE - PH: 080-5550-0192 - NOT FOR MEDICO-LEGAL USE",
            "medications": [
                _med("Thyronorm", "0.25 mg", "OD", "daily", {"morning": "1"}, "before_meal", None),
                _med("Cholecalciferol", "60,000 IU", "once weekly", "unsupported_cadence", {}, "any", 56),
            ],
        },
        {
            "id": "edge_02",
            "tier": "edge_cases",
            "clinic": "City Care Multispeciality",
            "doctor": "Dr. Rahul Verma, MBBS, MD",
            "reg": "UPMC-52194",
            "patient": "Pooja Nair",
            "age_sex": "36Y / F",
            "date": "26 Dec 2026",
            "lines": [
                "Tab. Dolo-650  1-0-1  after food  for 5 days",
                "Tab. Augmentin 625 Duo  BD  after food  for 7 days",
            ],
            "footer": "COPY FOR PATIENT | PHARMACY BILLING CODE: RX-9914 | STAMP VERIFIED",
            "medications": [
                _med("Dolo-650", "650 mg", "1-0-1", "daily", {"morning": "1", "night": "1"}, "after_meal", 5),
                _med("Augmentin 625 Duo", "625 mg", "BD", "daily", {"morning": "1", "night": "1"}, "after_meal", 7),
            ],
        },
        {
            "id": "edge_03",
            "tier": "edge_cases",
            "clinic": "WellSpring Clinic",
            "doctor": "Dr. Neha Gokhale, MBBS",
            "reg": "MMC-71024",
            "patient": "Ajay Mishra",
            "age_sex": "49Y / M",
            "date": "27 Dec 2026",
            "lines": [
                "Tab. Clonazepam 0.5 mg  0-0-0.5  for 14 days",
                "Tab. Metoprolol 25 mg  1.5-0-1.5  after food",
            ],
            "footer": "Dispense exact quantity only. Emergency: 022-5550-0111.",
            "medications": [
                _med("Clonazepam", "0.5 mg", "0-0-0.5", "daily", {"night": "0.5"}, "any", 14),
                _med("Metoprolol", "25 mg", "1.5-0-1.5", "daily", {"morning": "1.5", "night": "1.5"}, "after_meal", None),
            ],
        },
        {
            "id": "edge_04",
            "tier": "edge_cases",
            "clinic": "Harmony Health Hub",
            "doctor": "Dr. Tanvi Desai, MBBS, DNB",
            "reg": "GMC-93012",
            "patient": "Devansh Patel",
            "age_sex": "63Y / M",
            "date": "27 Dec 2026",
            "lines": [
                "Tab. Warfarin 2 mg  alternate days",
                "Tab. Prednisolone 10 mg  1/2-0-1/2  with food  for 5 days",
            ],
            "footer": "LAB REF: INR-2026-12 | CLINIC SEAL #14 | PRINTED BY DESK-2",
            "medications": [
                _med("Warfarin", "2 mg", "alternate days", "unsupported_cadence", {}, "any", None),
                _med("Prednisolone", "10 mg", "1/2-0-1/2", "daily", {"morning": "0.5", "night": "0.5"}, "with_meal", 5),
            ],
        },
        {
            "id": "edge_05",
            "tier": "edge_cases",
            "clinic": "CareFirst Polyclinic",
            "doctor": "Dr. Arjun Malhotra, MBBS, MD",
            "reg": "DMC-64810",
            "patient": "Shruti Bose",
            "age_sex": "44Y / F",
            "date": "28 Dec 2026",
            "lines": [
                "Tab. Ecosprin-75  OD  after food",
                "Tab. Calcium Carbonate  0-1-0  for 30 days",
                "Tab. Pantocid-D  before breakfast",
            ],
            "footer": "STAMP: CAREFIRST * VALID 30 DAYS * NO REFILLS WITHOUT REVIEW",
            "medications": [
                _med("Ecosprin-75", "75 mg", "OD", "daily", {"morning": "1"}, "after_meal", None),
                _med("Calcium Carbonate", None, "0-1-0", "daily", {"afternoon": "1"}, "any", 30),
                _med("Pantocid-D", None, None, "needs_review", {}, "before_meal", None),
            ],
        },
    ]


def _render_prescription_image(spec: Dict[str, Any]) -> Tuple[Image.Image, str]:
    width, height = 1000, 1280
    img = Image.new("RGB", (width, height), (252, 252, 250))
    draw = ImageDraw.Draw(img)

    font_clinic = _load_font(38, bold=True)
    font_doc = _load_font(22, bold=True)
    font_meta = _load_font(21, bold=False)
    font_rx = _load_font(42, bold=True)
    font_med = _load_font(26, bold=False)
    font_footer = _load_font(18, bold=False)

    # Header bar
    draw.rectangle([0, 0, width, 150], fill=(238, 243, 236))
    draw.text((55, 28), spec["clinic"], fill=(28, 46, 33), font=font_clinic)
    draw.text((55, 82), spec["doctor"], fill=(62, 82, 66), font=font_doc)
    draw.text((730, 84), f"Reg: {spec['reg']}", fill=(62, 82, 66), font=font_meta)
    draw.line([(0, 150), (width, 150)], fill=(180, 195, 182), width=3)

    # Patient metadata
    draw.text((55, 182), f"Patient: {spec['patient']}", fill=(25, 32, 27), font=font_meta)
    draw.text((560, 182), f"Age/Sex: {spec['age_sex']}", fill=(25, 32, 27), font=font_meta)
    draw.text((55, 222), f"Date: {spec['date']}", fill=(25, 32, 27), font=font_meta)
    draw.line([(55, 268), (width - 55, 268)], fill=(195, 204, 196), width=2)

    # Rx section
    draw.text((55, 295), "Rx", fill=(28, 46, 33), font=font_rx)

    y = 385
    for idx, line in enumerate(spec["lines"], start=1):
        draw.text((68, y), f"{idx}. {line}", fill=(20, 24, 22), font=font_med)
        y += 92
        draw.line([(68, y - 32), (width - 68, y - 32)], fill=(235, 238, 235), width=1)

    # Footer / stamp area
    if spec["tier"] == "edge_cases":
        # Subtle boxed stamp clutter near the bottom
        draw.rectangle([520, 950, width - 55, 1085], outline=(110, 128, 150), width=3)
        draw.text((545, 978), "CLINIC VERIFIED", fill=(110, 128, 150), font=font_doc)
        draw.text((545, 1018), f"ID: {spec['id'].upper()}", fill=(110, 128, 150), font=font_footer)

    draw.line([(55, 1140), (width - 55, 1140)], fill=(195, 204, 196), width=2)
    draw.text((55, 1168), spec["footer"], fill=(85, 94, 87), font=font_footer)

    raw_text_lines = [
        spec["clinic"],
        spec["doctor"],
        f"Reg: {spec['reg']}",
        f"Patient: {spec['patient']} Age/Sex: {spec['age_sex']}",
        f"Date: {spec['date']}",
        "Rx",
    ]
    raw_text_lines.extend(f"{idx}. {line}" for idx, line in enumerate(spec["lines"], start=1))
    raw_text_lines.append(spec["footer"])
    return img, "\n".join(raw_text_lines)


def _apply_camera_degradation(img: Image.Image, rng: random.Random, np_rng: np.random.Generator) -> Image.Image:
    """Apply realistic mobile-camera distortions: rotation, shadow gradient, blur, JPEG & noise."""
    bgr = cv2.cvtColor(np.array(img), cv2.COLOR_RGB2BGR)
    h, w = bgr.shape[:2]

    # 1. Slight rotation (+-3 to 6 degrees)
    angle = rng.choice([-1, 1]) * rng.uniform(3.0, 6.0)
    center = (w / 2.0, h / 2.0)
    rot_mat = cv2.getRotationMatrix2D(center, angle, 1.0)
    bgr = cv2.warpAffine(
        bgr,
        rot_mat,
        (w, h),
        flags=cv2.INTER_LINEAR,
        borderMode=cv2.BORDER_CONSTANT,
        borderValue=(232, 230, 224),
    )

    # 2. Uneven lighting / shadow gradient
    x_grad = np.linspace(rng.uniform(0.76, 0.88), rng.uniform(0.98, 1.05), w, dtype=np.float32)
    y_grad = np.linspace(rng.uniform(0.84, 0.94), rng.uniform(0.96, 1.03), h, dtype=np.float32)
    shadow = np.outer(y_grad, x_grad)[..., None]
    bgr = np.clip(bgr.astype(np.float32) * shadow, 0, 255).astype(np.uint8)

    # 3. Mild Gaussian blur
    ksize = rng.choice([3, 5])
    bgr = cv2.GaussianBlur(bgr, (ksize, ksize), sigmaX=rng.uniform(0.6, 1.0))

    # 4. Subtle background sensor noise
    noise = np_rng.normal(0.0, 4.0, size=bgr.shape).astype(np.float32)
    bgr = np.clip(bgr.astype(np.float32) + noise, 0, 255).astype(np.uint8)

    # 5. JPEG compression artifacts
    quality = rng.randint(48, 65)
    ok, buf = cv2.imencode(".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
    if ok:
        bgr = cv2.imdecode(buf, cv2.IMREAD_COLOR)

    return Image.fromarray(cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB))


def generate_dataset(out_dir: Path | str = DEFAULT_OUT_DIR, seed: int = SEED) -> Dict[str, Any]:
    """Generate all 15 synthetic prescription PNGs and data/ground_truth.json."""
    out_path = Path(out_dir)
    out_path.mkdir(parents=True, exist_ok=True)
    for tier in ("clean", "degraded", "edge_cases"):
        (out_path / tier).mkdir(parents=True, exist_ok=True)

    rng = random.Random(seed)
    np_rng = np.random.default_rng(seed)
    manifest_samples: List[Dict[str, Any]] = []

    for spec in _build_specs():
        img, raw_text = _render_prescription_image(spec)
        if spec["tier"] == "degraded":
            img = _apply_camera_degradation(img, rng, np_rng)

        rel_image = f"{spec['tier']}/{spec['id']}.png"
        img.save(out_path / rel_image, format="PNG")

        manifest_samples.append(
            {
                "id": spec["id"],
                "tier": spec["tier"],
                "image": rel_image,
                "raw_text": raw_text,
                "medications": spec["medications"],
            }
        )

    manifest = {
        "seed": seed,
        "count": len(manifest_samples),
        "samples": manifest_samples,
    }
    manifest_path = out_path / "ground_truth.json"
    manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    return manifest


if __name__ == "__main__":
    result = generate_dataset()
    print(f"Generated {result['count']} synthetic prescriptions in {DEFAULT_OUT_DIR}")
