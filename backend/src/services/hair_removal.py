"""Production DullRazor hair-removal service with a 3-zone band-pass quality gate."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Literal, Optional, Tuple

import cv2
import numpy as np

OcclusionZone = Literal["clean", "moderate", "heavy_occlusion"]

DEFAULT_KERNEL_SIZE = 11
DEFAULT_BLACKHAT_THRESHOLD = 28
DEFAULT_DILATE_SIZE = 3
DEFAULT_INPAINT_RADIUS = 3
DEFAULT_MIN_HAIR_RATIO = 0.015
DEFAULT_MAX_HAIR_RATIO = 0.15

HEAVY_OCCLUSION_WARNING = (
    "Heavy hair occlusion detected — consider retaking or cropping closer "
    "to the skin spot for clearer analysis."
)


@dataclass(frozen=True)
class HairGateResult:
    """Output of the 3-zone band-pass DullRazor quality gate."""

    image: np.ndarray
    hair_ratio: float
    occlusion_zone: OcclusionZone
    hair_removal_applied: bool
    quality_warning: Optional[str]
    mask: np.ndarray


def _ensure_odd(value: int, minimum: int = 3) -> int:
    v = max(minimum, int(value))
    return v if v % 2 == 1 else v + 1


def detect_hair_mask(
    image: np.ndarray,
    kernel_size: int = DEFAULT_KERNEL_SIZE,
    blackhat_threshold: int = DEFAULT_BLACKHAT_THRESHOLD,
    dilate_size: int = DEFAULT_DILATE_SIZE,
    color_space: str = "bgr",
) -> Tuple[np.ndarray, float]:
    """Isolate dark thin hair structures using morphological Black-Hat + dilation."""
    if image is None or image.size == 0:
        raise ValueError("Input image is empty.")
    if image.ndim != 3 or image.shape[2] != 3:
        raise ValueError(f"Expected 3-channel HxWx3 image, got shape {image.shape}.")

    cs = color_space.lower().strip()
    if cs == "rgb":
        gray = cv2.cvtColor(image, cv2.COLOR_RGB2GRAY)
    elif cs == "bgr":
        gray = cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)
    else:
        raise ValueError(f"Unsupported color_space={color_space!r}; use 'bgr' or 'rgb'.")

    k = _ensure_odd(kernel_size, minimum=3)
    kernel = cv2.getStructuringElement(cv2.MORPH_CROSS, (k, k))
    blackhat = cv2.morphologyEx(gray, cv2.MORPH_BLACKHAT, kernel)

    _, mask = cv2.threshold(blackhat, int(blackhat_threshold), 255, cv2.THRESH_BINARY)

    if dilate_size and dilate_size > 1:
        dk = _ensure_odd(dilate_size, minimum=3)
        dilate_kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (dk, dk))
        mask = cv2.dilate(mask, dilate_kernel, iterations=1)

    hair_ratio = float(np.count_nonzero(mask)) / float(mask.size)
    return mask, hair_ratio


def remove_hair(
    image: np.ndarray,
    kernel_size: int = DEFAULT_KERNEL_SIZE,
    blackhat_threshold: int = DEFAULT_BLACKHAT_THRESHOLD,
    dilate_size: int = DEFAULT_DILATE_SIZE,
    inpaint_radius: int = DEFAULT_INPAINT_RADIUS,
    color_space: str = "bgr",
) -> Tuple[np.ndarray, float, np.ndarray]:
    """
    Always-on DullRazor hair removal using Cross Black-Hat masking + Telea inpainting.

    Returns (cleaned_image, hair_ratio, binary_mask).
    """
    mask, hair_ratio = detect_hair_mask(
        image,
        kernel_size=kernel_size,
        blackhat_threshold=blackhat_threshold,
        dilate_size=dilate_size,
        color_space=color_space,
    )
    if np.count_nonzero(mask) == 0:
        return image.copy(), 0.0, mask

    cleaned = cv2.inpaint(
        image,
        mask,
        inpaintRadius=int(inpaint_radius),
        flags=cv2.INPAINT_TELEA,
    )
    return cleaned.astype(image.dtype, copy=False), hair_ratio, mask


def remove_hair_conditional(
    image: np.ndarray,
    threshold: float = DEFAULT_MIN_HAIR_RATIO,
    kernel_size: int = DEFAULT_KERNEL_SIZE,
    blackhat_threshold: int = DEFAULT_BLACKHAT_THRESHOLD,
    dilate_size: int = DEFAULT_DILATE_SIZE,
    inpaint_radius: int = DEFAULT_INPAINT_RADIUS,
    color_space: str = "bgr",
) -> Tuple[np.ndarray, float, np.ndarray, bool]:
    """
    Lower-gated DullRazor: skips Telea inpainting when hair_ratio < threshold.

    Returns (output_image, hair_ratio, binary_mask, applied).
    """
    mask, hair_ratio = detect_hair_mask(
        image,
        kernel_size=kernel_size,
        blackhat_threshold=blackhat_threshold,
        dilate_size=dilate_size,
        color_space=color_space,
    )
    if hair_ratio < float(threshold):
        return image.copy(), hair_ratio, mask, False

    cleaned = cv2.inpaint(
        image,
        mask,
        inpaintRadius=int(inpaint_radius),
        flags=cv2.INPAINT_TELEA,
    )
    return cleaned.astype(image.dtype, copy=False), hair_ratio, mask, True


def apply_hair_bandpass_gate(
    image: np.ndarray,
    min_ratio: float = DEFAULT_MIN_HAIR_RATIO,
    max_ratio: float = DEFAULT_MAX_HAIR_RATIO,
    kernel_size: int = DEFAULT_KERNEL_SIZE,
    blackhat_threshold: int = DEFAULT_BLACKHAT_THRESHOLD,
    dilate_size: int = DEFAULT_DILATE_SIZE,
    inpaint_radius: int = DEFAULT_INPAINT_RADIUS,
    color_space: str = "bgr",
) -> HairGateResult:
    """
    Apply the empirically calibrated 3-zone band-pass hair quality gate:
    - clean (< min_ratio): untouched copy, applied=False, quality_warning=None
    - moderate (min_ratio <= ratio <= max_ratio): Telea inpainted, applied=True
    - heavy_occlusion (> max_ratio): untouched copy, applied=False, warning populated
    """
    if float(min_ratio) > float(max_ratio):
        raise ValueError(f"min_ratio ({min_ratio}) must be <= max_ratio ({max_ratio}).")

    mask, hair_ratio = detect_hair_mask(
        image,
        kernel_size=kernel_size,
        blackhat_threshold=blackhat_threshold,
        dilate_size=dilate_size,
        color_space=color_space,
    )

    if hair_ratio < float(min_ratio):
        return HairGateResult(
            image=image.copy(),
            hair_ratio=hair_ratio,
            occlusion_zone="clean",
            hair_removal_applied=False,
            quality_warning=None,
            mask=mask,
        )

    if hair_ratio > float(max_ratio):
        return HairGateResult(
            image=image.copy(),
            hair_ratio=hair_ratio,
            occlusion_zone="heavy_occlusion",
            hair_removal_applied=False,
            quality_warning=HEAVY_OCCLUSION_WARNING,
            mask=mask,
        )

    cleaned = cv2.inpaint(
        image,
        mask,
        inpaintRadius=int(inpaint_radius),
        flags=cv2.INPAINT_TELEA,
    )
    return HairGateResult(
        image=cleaned.astype(image.dtype, copy=False),
        hair_ratio=hair_ratio,
        occlusion_zone="moderate",
        hair_removal_applied=True,
        quality_warning=None,
        mask=mask,
    )
