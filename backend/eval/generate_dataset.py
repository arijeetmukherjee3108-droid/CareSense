"""Deterministic synthetic Indian prescription dataset generator for CareSense Phase 2A.

Generates 100% synthetic (no real PII/PHI) printed prescriptions across two splits:
  1. digital_synthetic/    - 60 prescriptions (half clean, half mild scan artifacts) + ground_truth.json
  2. camera_holdout_source/ - 15 disjoint held-out prescriptions + ground_truth.json + print_sheet.pdf
"""

from __future__ import annotations

import argparse
import json
import os
import random
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import numpy as np
from PIL import Image, ImageDraw, ImageFont

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from src.schemas import DEFAULT_SLOT_TIMES, MedicationRecord  # noqa: E402

# 100% fictional Indian clinics, doctors, and patients
SYNTHETIC_CLINICS = [
    ("Sunrise Family Clinic", "14 Lakeview Road, Sector 7, Pune", "Ph: +91-98000-11001"),
    ("Greenwood Care Polyclinic", "22 Park Street, Indiranagar, Bengaluru", "Ph: +91-98000-22002"),
    ("Shanti Wellness Centre", "88 Hilltop Avenue, Salt Lake, Kolkata", "Ph: +91-98000-33003"),
    ("Harmony Health Hub", "9 Lotus Enclave, Banjara Hills, Hyderabad", "Ph: +91-98000-44004"),
    ("Banyan Tree Clinic", "31 Coral Lane, Adyar, Chennai", "Ph: +91-98000-55005"),
    ("Maple Leaf Medical Centre", "5 Cedar Marg, Civil Lines, Jaipur", "Ph: +91-98000-66006"),
]

SYNTHETIC_DOCTORS = [
    ("Dr. Ananya Rao", "MBBS, MD (General Medicine)", "Reg: SYN-10421"),
    ("Dr. Vikram Deshmukh", "MBBS, DNB (Internal Medicine)", "Reg: SYN-20814"),
    ("Dr. Priya Menon", "MBBS, MD (Family Medicine)", "Reg: SYN-31902"),
    ("Dr. Rohan Kulkarni", "MBBS, MD", "Reg: SYN-44210"),
    ("Dr. Sneha Chatterjee", "MBBS, MS", "Reg: SYN-55109"),
    ("Dr. Aarav Nair", "MBBS, MD (Pediatrics)", "Reg: SYN-66387"),
]

SYNTHETIC_PATIENTS = [
    ("Ritu Verma", 32, "F"),
    ("Karan Mehta", 45, "M"),
    ("Meera Iyer", 28, "F"),
    ("Siddharth Bose", 54, "M"),
    ("Kavita Joshi", 61, "F"),
    ("Nikhil Gupta", 37, "M"),
    ("Pooja Sharma", 24, "F"),
    ("Arjun Kapoor", 49, "M"),
    ("Divya Reddy", 41, "F"),
    ("Manish Patel", 58, "M"),
]

# Catalog of realistic Indian medications: (brand_name, form_prefix, default_dosage)
MED_CATALOG: List[Tuple[str, str, str]] = [
    ("Dolo 650", "Tab.", "650 mg"),
    ("Augmentin 625 Duo", "Tab.", "625 mg"),
    ("Pan-D", "Cap.", "40 mg"),
    ("Azithral 500", "Tab.", "500 mg"),
    ("Montair LC", "Tab.", "10 mg"),
    ("Ondem 4", "Tab.", "4 mg"),
    ("Telma 40", "Tab.", "40 mg"),
    ("Shelcal 500", "Tab.", "500 mg"),
    ("Glycomet 500", "Tab.", "500 mg"),
    ("Allegra 120", "Tab.", "120 mg"),
    ("Pantocid 40", "Tab.", "40 mg"),
    ("Combiflam", "Tab.", "400 mg"),
    ("Paracetamol", "Tab.", "500 mg"),
    ("Amoxyclav", "Tab.", "625 mg"),
    ("Rantac 150", "Tab.", "150 mg"),
    ("Metrogyl 400", "Tab.", "400 mg"),
    ("Cetirizine", "Tab.", "10 mg"),
    ("Ibuprofen", "Tab.", "400 mg"),
    ("Ecosprin 75", "Tab.", "75 mg"),
    ("Vitamin D3", "Cap.", "60000 IU"),
    ("Alendronate", "Tab.", "70 mg"),
    ("Calpol", "Syr.", "250 mg"),
]

# (display_token, schedule_type, slot_doses, warning_note)
SCHEDULE_SPECS = [
    # Standard daily
    ("1-0-1", "daily", {"morning": "1", "night": "1"}, None),
    ("1-1-1", "daily", {"morning": "1", "afternoon": "1", "night": "1"}, None),
    ("0-0-1", "daily", {"night": "1"}, None),
    ("1-0-0", "daily", {"morning": "1"}, None),
    ("OD", "daily", {"morning": "1"}, None),
    ("BD", "daily", {"morning": "1", "night": "1"}, None),
    ("TDS", "daily", {"morning": "1", "afternoon": "1", "night": "1"}, None),
    ("HS", "daily", {"night": "1"}, None),
    # 4-slot QID
    ("QID", "daily", {"morning": "1", "afternoon": "1", "evening": "1", "night": "1"}, None),
    ("1-1-1-1", "daily", {"morning": "1", "afternoon": "1", "evening": "1", "night": "1"}, None),
    # Fractional / multi-tablet
    ("1/2-0-1", "daily", {"morning": "0.5", "night": "1"}, None),
    ("0.5-0-0.5", "daily", {"morning": "0.5", "night": "0.5"}, None),
    ("2-0-2", "daily", {"morning": "2", "night": "2"}, None),
    ("1-1/2-1", "daily", {"morning": "1", "afternoon": "0.5", "night": "1"}, None),
]

AS_NEEDED_SPECS = [
    ("SOS", "as_needed", {}, None),
    ("PRN", "as_needed", {}, None),
    ("As needed", "as_needed", {}, None),
]

UNSUPPORTED_SPECS = [
    (
        "Once weekly",
        "unsupported_cadence",
        {},
        "Unsupported cadence ('Once weekly'). Automatic reminders are disabled—please review and configure manually.",
    ),
    (
        "Every alternate day",
        "unsupported_cadence",
        {},
        "Unsupported cadence ('Every alternate day'). Automatic reminders are disabled—please review and configure manually.",
    ),
    (
        "Every 48 hours",
        "unsupported_cadence",
        {},
        "Unsupported cadence ('Every 48 hours'). Automatic reminders are disabled—please review and configure manually.",
    ),
]

# (display_token, meal_timing)
MEAL_SPECS = [
    ("AC", "before_meal"),
    ("PC", "after_meal"),
    ("Before food", "before_meal"),
    ("After meals", "after_meal"),
    ("With food", "with_meal"),
    ("Before breakfast", "before_meal"),
    ("", "any"),
]

DURATION_CHOICES = [3, 5, 7, 10, 14, 30]


def _load_font(candidates: List[str], size: int) -> ImageFont.FreeTypeFont | ImageFont.ImageFont:
    font_dirs = [
        Path("C:/Windows/Fonts"),
        Path("/usr/share/fonts/truetype/dejavu"),
        Path("/usr/share/fonts/truetype/liberation"),
    ]
    for name in candidates:
        for d in font_dirs:
            p = d / name
            if p.exists():
                try:
                    return ImageFont.truetype(str(p), size=size)
                except OSError:
                    continue
    return ImageFont.load_default()


def _sample_medication(rng: random.Random, used_names: set, force_edge: Optional[str] = None) -> Dict:
    available = [m for m in MED_CATALOG if m[0] not in used_names]
    brand, prefix, base_dosage = rng.choice(available or MED_CATALOG)
    used_names.add(brand)

    dosage: Optional[str] = base_dosage
    # Vary spacing ("500 mg" vs "500mg") to reflect real prescriptions
    if rng.random() < 0.35:
        dosage = base_dosage.replace(" ", "")

    meal_raw, meal_timing = rng.choice(MEAL_SPECS)
    duration_days: Optional[int] = rng.choice(DURATION_CHOICES)
    duration_text = f"for {duration_days} days" if rng.random() < 0.7 else f"x {duration_days} days"

    # Choose schedule case
    roll = rng.random()
    if force_edge == "as_needed" or (force_edge is None and roll < 0.12):
        freq_raw, schedule_type, slot_doses, warning_note = rng.choice(AS_NEEDED_SPECS)
        duration_days = None
        duration_text = ""
    elif force_edge == "unsupported" or (force_edge is None and roll < 0.22):
        freq_raw, schedule_type, slot_doses, warning_note = rng.choice(UNSUPPORTED_SPECS)
    elif force_edge == "missing_freq" or (force_edge is None and roll < 0.30):
        freq_raw = None
        schedule_type = "needs_review"
        slot_doses = {}
        warning_note = (
            "Frequency could not be confidently recognized. "
            "Please select schedule slots or mark as SOS before saving."
        )
    else:
        freq_raw, schedule_type, slot_doses, warning_note = rng.choice(SCHEDULE_SPECS)

    # Intentionally omit dosage or duration on ~15-20% of meds
    if force_edge == "missing_dosage" or (force_edge is None and rng.random() < 0.12):
        dosage = None
    if schedule_type != "as_needed" and (
        force_edge == "missing_duration" or (force_edge is None and rng.random() < 0.18)
    ):
        duration_days = None
        duration_text = ""

    unclear_fields: List[str] = []
    if dosage is None:
        unclear_fields.append("dosage")
    if schedule_type in ("needs_review", "unsupported_cadence"):
        unclear_fields.append("schedule")
    if schedule_type != "as_needed" and duration_days is None:
        unclear_fields.append("duration_days")

    record = MedicationRecord(
        name=brand,
        dosage=dosage,
        frequency_raw=freq_raw,
        schedule_type=schedule_type,
        slot_doses=dict(slot_doses),
        slot_times=dict(DEFAULT_SLOT_TIMES),
        meal_timing=meal_timing,
        duration_days=duration_days,
        start_date=None,
        unclear_fields=unclear_fields,
        warning_note=warning_note,
    )

    display_parts = [f"{prefix} {brand}"]
    if dosage:
        display_parts.append(dosage)
    line_display = {
        "name_col": f"{prefix} {brand}" + (f" {dosage}" if dosage else ""),
        "freq_col": freq_raw if freq_raw is not None else "—",
        "meal_col": meal_raw,
        "duration_col": duration_text,
        "flat_line": "  ".join(
            p
            for p in [
                " ".join(display_parts),
                freq_raw if freq_raw is not None else "",
                meal_raw,
                duration_text,
            ]
            if p
        ),
    }

    return {"ground_truth": record.model_dump(), "display": line_display}


def _apply_scan_artifacts(img: Image.Image, rng: random.Random) -> Image.Image:
    """Apply subtle rotation, lighting gradient, and Gaussian noise."""
    angle = rng.uniform(-3.0, 3.0)
    rotated = img.rotate(angle, resample=Image.Resampling.BICUBIC, fillcolor=(244, 242, 236))

    arr = np.asarray(rotated, dtype=np.float32)
    h, w, _ = arr.shape

    # Subtle diagonal lighting gradient (no heavy occlusion)
    x = np.linspace(0, 1, w, dtype=np.float32)[None, :]
    y = np.linspace(0, 1, h, dtype=np.float32)[:, None]
    grad = 1.0 - rng.uniform(0.03, 0.08) * (0.6 * x + 0.4 * y)
    arr = arr * grad[:, :, None]

    # Mild sensor noise
    noise = np.random.default_rng(rng.randint(0, 1_000_000)).normal(0, rng.uniform(1.5, 4.0), arr.shape)
    arr = np.clip(arr + noise, 0, 255).astype(np.uint8)
    return Image.fromarray(arr)


def _render_prescription(
    sample_id: str,
    clinic: Tuple[str, str, str],
    doctor: Tuple[str, str, str],
    patient: Tuple[str, int, str],
    date_str: str,
    items: List[Dict],
    layout: str,
    with_border_and_id: bool,
    rng: random.Random,
) -> Image.Image:
    width, height = 1240, 1754  # ~A4 @ 150 DPI
    bg = (255, 255, 255)
    img = Image.new("RGB", (width, height), bg)
    draw = ImageDraw.Draw(img)

    font_family = rng.choice([
        (["arial.ttf", "DejaVuSans.ttf"], ["arialbd.ttf", "DejaVuSans-Bold.ttf"]),
        (["calibri.ttf", "LiberationSans-Regular.ttf"], ["calibrib.ttf", "LiberationSans-Bold.ttf"]),
    ])
    reg_fonts, bold_fonts = font_family

    f_clinic = _load_font(bold_fonts, 38)
    f_sub = _load_font(reg_fonts, 22)
    f_doc = _load_font(bold_fonts, 26)
    f_body = _load_font(reg_fonts, 24)
    f_body_bold = _load_font(bold_fonts, 24)
    f_rx = _load_font(bold_fonts, 46)
    f_small = _load_font(reg_fonts, 19)

    accent = rng.choice([(18, 110, 104), (30, 64, 124), (40, 50, 60)])
    margin = 72

    if with_border_and_id:
        draw.rectangle([32, 32, width - 32, height - 32], outline=(90, 90, 90), width=3)

    # Header band
    draw.rectangle([margin, 70, width - margin, 82], fill=accent)
    draw.text((margin, 102), clinic[0], fill=accent, font=f_clinic)
    draw.text((margin, 152), clinic[1], fill=(70, 70, 70), font=f_sub)
    draw.text((margin, 182), clinic[2], fill=(70, 70, 70), font=f_sub)

    draw.text((width - margin - 400, 106), doctor[0], fill=(20, 20, 20), font=f_doc)
    draw.text((width - margin - 400, 142), doctor[1], fill=(70, 70, 70), font=f_sub)
    draw.text((width - margin - 400, 174), doctor[2], fill=(90, 90, 90), font=f_small)

    draw.line([(margin, 228), (width - margin, 228)], fill=(180, 180, 180), width=2)

    # Patient info bar
    p_name, p_age, p_sex = patient
    draw.text((margin, 250), f"Patient: {p_name}", fill=(15, 15, 15), font=f_body_bold)
    draw.text((margin + 520, 250), f"Age/Sex: {p_age}Y / {p_sex}", fill=(15, 15, 15), font=f_body)
    draw.text((width - margin - 260, 250), f"Date: {date_str}", fill=(15, 15, 15), font=f_body)
    draw.line([(margin, 298), (width - margin, 298)], fill=(180, 180, 180), width=2)

    # Rx symbol
    draw.text((margin, 326), "Rx", fill=accent, font=f_rx)
    y = 400

    if layout == "table":
        cols = [margin, margin + 450, margin + 680, margin + 880]
        draw.rectangle([margin, y, width - margin, y + 48], fill=(235, 242, 242))
        draw.text((cols[0] + 10, y + 10), "Medication & Strength", fill=(20, 20, 20), font=f_body_bold)
        draw.text((cols[1] + 10, y + 10), "Frequency", fill=(20, 20, 20), font=f_body_bold)
        draw.text((cols[2] + 10, y + 10), "Timing", fill=(20, 20, 20), font=f_body_bold)
        draw.text((cols[3] + 10, y + 10), "Duration", fill=(20, 20, 20), font=f_body_bold)
        y += 56

        for item in items:
            d = item["display"]
            draw.rectangle([margin, y, width - margin, y + 76], outline=(210, 210, 210), width=1)
            draw.text((cols[0] + 10, y + 22), d["name_col"], fill=(15, 15, 15), font=f_body)
            draw.text((cols[1] + 10, y + 22), d["freq_col"], fill=(15, 15, 15), font=f_body)
            draw.text((cols[2] + 10, y + 22), d["meal_col"] or "—", fill=(40, 40, 40), font=f_body)
            draw.text((cols[3] + 10, y + 22), d["duration_col"] or "—", fill=(40, 40, 40), font=f_body)
            y += 84
    else:
        for idx, item in enumerate(items, start=1):
            d = item["display"]
            draw.text((margin, y), f"{idx}.  {d['flat_line']}", fill=(15, 15, 15), font=f_body)
            y += 72
            draw.line([(margin + 20, y - 24), (width - margin, y - 24)], fill=(230, 230, 230), width=1)

    # Signature & footer
    sig_y = height - 240
    draw.line([(width - margin - 320, sig_y), (width - margin, sig_y)], fill=(120, 120, 120), width=2)
    draw.text((width - margin - 320, sig_y + 12), doctor[0], fill=(30, 30, 30), font=f_body_bold)
    draw.text((width - margin - 320, sig_y + 44), "Authorized Signature (SYNTHETIC)", fill=(110, 110, 110), font=f_small)

    draw.text(
        (margin, height - 110),
        "SYNTHETIC DEMO PRESCRIPTION — NOT FOR REAL MEDICAL USE",
        fill=(130, 130, 130),
        font=f_small,
    )
    if with_border_and_id:
        draw.text(
            (width - margin - 260, height - 110),
            f"Sample ID: {sample_id}",
            fill=(40, 40, 40),
            font=f_body_bold,
        )

    return img


def generate_split(
    split_dir: Path,
    count: int,
    seed: int,
    id_prefix: str,
    add_artifacts_to_half: bool,
    with_border_and_id: bool,
    save_pdf: bool = False,
) -> Dict:
    rng = random.Random(seed)
    split_dir.mkdir(parents=True, exist_ok=True)
    images_dir = split_dir / "images"
    images_dir.mkdir(parents=True, exist_ok=True)

    samples = []
    pdf_pages: List[Image.Image] = []

    for i in range(1, count + 1):
        sample_id = f"{id_prefix}_{i:03d}"
        clinic = rng.choice(SYNTHETIC_CLINICS)
        doctor = rng.choice(SYNTHETIC_DOCTORS)
        patient = rng.choice(SYNTHETIC_PATIENTS)
        date_str = f"{rng.randint(1, 28):02d}/{rng.randint(1, 12):02d}/2026"
        layout = "table" if (i % 2 == 0) else "bulleted"

        num_meds = rng.randint(1, 5)
        used_names: set = set()
        items: List[Dict] = []

        # Guarantee edge-case coverage early in each split
        forced_edges: List[Optional[str]] = [None] * num_meds
        if i % 5 == 1:
            forced_edges[0] = "as_needed"
        elif i % 5 == 2:
            forced_edges[0] = "unsupported"
        elif i % 5 == 3:
            forced_edges[0] = "missing_freq"
        elif i % 5 == 4:
            forced_edges[0] = "missing_duration"

        for k in range(num_meds):
            items.append(_sample_medication(rng, used_names, force_edge=forced_edges[k]))

        img = _render_prescription(
            sample_id=sample_id,
            clinic=clinic,
            doctor=doctor,
            patient=patient,
            date_str=date_str,
            items=items,
            layout=layout,
            with_border_and_id=with_border_and_id,
            rng=rng,
        )

        is_noisy = False
        if add_artifacts_to_half and i > (count // 2):
            img = _apply_scan_artifacts(img, rng)
            is_noisy = True

        img_filename = f"{sample_id}.png"
        img_path = images_dir / img_filename
        img.save(img_path, format="PNG")

        if save_pdf:
            pdf_pages.append(img.convert("RGB"))

        samples.append({
            "sample_id": sample_id,
            "image_file": f"images/{img_filename}",
            "layout": layout,
            "scan_artifacts": is_noisy,
            "medications": [it["ground_truth"] for it in items],
        })

    gt_payload = {
        "split": split_dir.name,
        "seed": seed,
        "count": len(samples),
        "samples": samples,
    }
    gt_path = split_dir / "ground_truth.json"
    with gt_path.open("w", encoding="utf-8") as f:
        json.dump(gt_payload, f, indent=2)

    if save_pdf and pdf_pages:
        pdf_path = split_dir / "print_sheet.pdf"
        pdf_pages[0].save(
            pdf_path,
            format="PDF",
            save_all=True,
            append_images=pdf_pages[1:],
            resolution=150.0,
        )

    return gt_payload


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate synthetic Indian prescription datasets.")
    parser.add_argument("--seed", type=int, default=42, help="Random seed for deterministic output.")
    parser.add_argument("--digital-count", type=int, default=60, help="Number of digital synthetic prescriptions.")
    parser.add_argument("--holdout-count", type=int, default=15, help="Number of holdout printable prescriptions.")
    parser.add_argument(
        "--output-dir",
        type=str,
        default=str(BACKEND_DIR / "eval" / "data"),
        help="Base output directory for generated splits.",
    )
    args = parser.parse_args()

    out_dir = Path(args.output_dir)
    digital_meta = generate_split(
        split_dir=out_dir / "digital_synthetic",
        count=args.digital_count,
        seed=args.seed,
        id_prefix="syn",
        add_artifacts_to_half=True,
        with_border_and_id=False,
        save_pdf=False,
    )
    holdout_meta = generate_split(
        split_dir=out_dir / "camera_holdout_source",
        count=args.holdout_count,
        seed=args.seed + 10000,
        id_prefix="holdout",
        add_artifacts_to_half=False,
        with_border_and_id=True,
        save_pdf=True,
    )

    print(
        f"Generated digital_synthetic: {digital_meta['count']} prescriptions "
        f"in {out_dir / 'digital_synthetic'}"
    )
    print(
        f"Generated camera_holdout_source: {holdout_meta['count']} prescriptions + print_sheet.pdf "
        f"in {out_dir / 'camera_holdout_source'}"
    )


if __name__ == "__main__":
    main()
