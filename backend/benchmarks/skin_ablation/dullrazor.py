"""Ablation wrapper re-exporting production DullRazor helpers + synthetic hair overlay."""

from __future__ import annotations

import math

import cv2
import numpy as np

from src.services.hair_removal import (  # noqa: F401
    DEFAULT_BLACKHAT_THRESHOLD,
    DEFAULT_DILATE_SIZE,
    DEFAULT_INPAINT_RADIUS,
    DEFAULT_KERNEL_SIZE,
    DEFAULT_MAX_HAIR_RATIO,
    DEFAULT_MIN_HAIR_RATIO,
    HEAVY_OCCLUSION_WARNING,
    HairGateResult,
    apply_hair_bandpass_gate,
    detect_hair_mask,
    remove_hair,
    remove_hair_conditional,
)


def overlay_synthetic_hairs(
    image: np.ndarray,
    level: str = "moderate",
    seed: int = 42,
) -> np.ndarray:
    """
    Overlay deterministic curved dark hair strands onto an image (RGB or BGR).

    level: 'none' | 'moderate' | 'heavy'
    """
    lvl = level.lower().strip()
    if lvl == "none":
        return image.copy()
    if lvl == "moderate":
        n_strands = 10
        thickness_choices = (1, 2)
    elif lvl == "heavy":
        n_strands = 28
        thickness_choices = (1, 2, 3)
    else:
        raise ValueError(f"Unknown occlusion level={level!r}; use none/moderate/heavy.")

    rng = np.random.default_rng(seed)
    out = image.copy()
    h, w = out.shape[:2]
    ts = np.linspace(0.0, 1.0, 48)

    for _ in range(n_strands):
        # Random quadratic Bezier spanning across the lesion region
        p0 = np.array([rng.uniform(-0.1 * w, 1.1 * w), rng.uniform(-0.1 * h, 1.1 * h)])
        angle = rng.uniform(0.0, 2.0 * math.pi)
        length = rng.uniform(0.45 * min(h, w), 1.15 * max(h, w))
        p2 = p0 + length * np.array([math.cos(angle), math.sin(angle)])
        mid = (p0 + p2) * 0.5
        perp = np.array([-math.sin(angle), math.cos(angle)])
        bend = rng.uniform(-0.28, 0.28) * length
        p1 = mid + bend * perp

        pts = (
            ((1.0 - ts) ** 2)[:, None] * p0
            + (2.0 * (1.0 - ts) * ts)[:, None] * p1
            + (ts ** 2)[:, None] * p2
        )
        pts_i32 = np.round(pts).astype(np.int32).reshape((-1, 1, 2))
        shade = int(rng.integers(14, 42))
        color = (shade, shade + 2, shade + 4)
        thickness = int(rng.choice(thickness_choices))
        cv2.polylines(out, [pts_i32], isClosed=False, color=color, thickness=thickness, lineType=cv2.LINE_AA)

    return out
