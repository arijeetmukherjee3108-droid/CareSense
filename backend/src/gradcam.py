"""Smooth pre-softmax Grad-CAM explainability utilities."""

from __future__ import annotations

import base64
import logging
from typing import Any, Dict, Tuple

import cv2
import numpy as np

logger = logging.getLogger("caresense.gradcam")

# Keyed by (id(model), last_conv_layer_name) -> (grad_model, mode, dense_layer)
_grad_model_cache: Dict[Tuple[int, str], Tuple[Any, str, Any]] = {}


def _is_softmax_activation(activation: Any) -> bool:
    if activation is None:
        return False
    name = getattr(activation, "__name__", "")
    return str(name).lower() == "softmax"


def _resolve_grad_graph(model: Any, last_conv_layer_name: str, tf: Any):
    """Build or retrieve a non-mutating functional graph exposing conv maps & logits."""
    cache_key = (id(model), last_conv_layer_name)
    if cache_key in _grad_model_cache:
        return _grad_model_cache[cache_key]

    conv_output = model.get_layer(last_conv_layer_name).output
    last_layer = model.layers[-1] if getattr(model, "layers", None) else None

    # Preferred path A: final Dense layer with softmax activation -> compute pre-softmax
    # logits inside GradientTape from penultimate tensor + W, b (non-mutating).
    if (
        last_layer is not None
        and isinstance(last_layer, tf.keras.layers.Dense)
        and _is_softmax_activation(getattr(last_layer, "activation", None))
    ):
        try:
            penultimate = last_layer.input
            if not isinstance(penultimate, (list, tuple)):
                grad_model = tf.keras.models.Model(
                    model.inputs,
                    [conv_output, penultimate, model.output],
                )
                entry = (grad_model, "dense_logits", last_layer)
                _grad_model_cache[cache_key] = entry
                return entry
        except Exception as exc:
            logger.debug("Pre-softmax Dense view unavailable (%s); trying fallback.", exc)

    # Preferred path B: standalone Softmax / Activation('softmax') final layer.
    is_standalone_softmax = last_layer is not None and (
        isinstance(last_layer, tf.keras.layers.Softmax)
        or (
            isinstance(last_layer, tf.keras.layers.Activation)
            and _is_softmax_activation(getattr(last_layer, "activation", None))
        )
    )
    if is_standalone_softmax:
        try:
            pre_softmax = last_layer.input
            if not isinstance(pre_softmax, (list, tuple)):
                grad_model = tf.keras.models.Model(
                    model.inputs,
                    [conv_output, pre_softmax, model.output],
                )
                entry = (grad_model, "pre_softmax_tensor", None)
                _grad_model_cache[cache_key] = entry
                return entry
        except Exception as exc:
            logger.debug("Standalone pre-softmax view unavailable (%s); trying fallback.", exc)

    # Safe fallback: differentiate against model.output directly.
    grad_model = tf.keras.models.Model(
        model.inputs,
        [conv_output, model.output],
    )
    entry = (grad_model, "output", None)
    _grad_model_cache[cache_key] = entry
    return entry


def _call_grad_model(grad_model: Any, img_array: Any, metadata_tensor: Any, tf: Any):
    """Invoke single-input or multi-input (image + metadata) Keras graphs cleanly."""
    inputs = grad_model.inputs
    if isinstance(inputs, (list, tuple)) and len(inputs) == 1:
        return grad_model(img_array, training=False)
    if isinstance(inputs, (list, tuple)) and len(inputs) >= 2:
        return grad_model([img_array, metadata_tensor], training=False)
    return grad_model([img_array, metadata_tensor], training=False)


def _normalize_cam(cam: np.ndarray) -> np.ndarray:
    cam_np = np.nan_to_num(
        np.asarray(cam, dtype=np.float32),
        nan=0.0,
        posinf=0.0,
        neginf=0.0,
    )
    cam_np = np.maximum(cam_np, 0.0)
    cam_max = float(np.max(cam_np))
    if cam_max > 0.0:
        cam_np = cam_np / cam_max
    return cam_np


def compute_gradcam_from_gradients(
    conv_outputs: Any,
    grads: Any,
    tf: Any,
) -> np.ndarray:
    """Smooth global-average-pooled Vanilla Grad-CAM returning a [0, 1] 2D map."""
    if grads is None:
        shape = conv_outputs.shape[1:3]
        return np.zeros((int(shape[0]), int(shape[1])), dtype=np.float32)

    A = tf.cast(conv_outputs, tf.float32)
    g = tf.cast(grads, tf.float32)

    weights = tf.reduce_mean(g, axis=(1, 2))
    cam = tf.nn.relu(tf.reduce_sum(weights[:, None, None, :] * A, axis=-1))

    return _normalize_cam(cam[0].numpy())


def compute_gradcam_pp_from_gradients(
    conv_outputs: Any,
    grads: Any,
    tf: Any,
) -> np.ndarray:
    """Backward-compatible alias delegating to smooth Vanilla Grad-CAM."""
    return compute_gradcam_from_gradients(conv_outputs, grads, tf)


def make_gradcam_heatmap(
    img_array: Any,
    metadata_array: Any,
    model: Any,
    last_conv_layer_name: str,
    pred_index: int | None = None,
) -> np.ndarray:
    """Compute a normalized [0, 1] Grad-CAM heatmap using pre-softmax logits."""
    import tensorflow as tf

    grad_model, mode, dense_layer = _resolve_grad_graph(
        model, last_conv_layer_name, tf
    )
    img_tensor = tf.convert_to_tensor(img_array, dtype=tf.float32)
    metadata_tensor = tf.convert_to_tensor(metadata_array, dtype=tf.float32)

    with tf.GradientTape() as tape:
        outputs = _call_grad_model(grad_model, img_tensor, metadata_tensor, tf)
        if mode == "dense_logits":
            conv_outputs, penultimate, preds = outputs
            target_idx = int(pred_index) if pred_index is not None else int(tf.argmax(preds[0]))
            logits = tf.matmul(penultimate, dense_layer.kernel)
            if getattr(dense_layer, "use_bias", False) and dense_layer.bias is not None:
                logits = logits + dense_layer.bias
            target_score = logits[:, target_idx]
        elif mode == "pre_softmax_tensor":
            conv_outputs, pre_softmax, preds = outputs
            target_idx = int(pred_index) if pred_index is not None else int(tf.argmax(preds[0]))
            target_score = pre_softmax[:, target_idx]
        else:
            conv_outputs, preds = outputs
            target_idx = int(pred_index) if pred_index is not None else int(tf.argmax(preds[0]))
            target_score = preds[:, target_idx]

    grads = tape.gradient(target_score, conv_outputs)
    return compute_gradcam_from_gradients(conv_outputs, grads, tf)


def apply_gradcam_array(
    img_bgr: np.ndarray,
    heatmap: np.ndarray,
    min_alpha: float = 0.12,
    alpha_span: float = 0.48,
    gamma: float = 0.85,
    colormap: int | None = None,
) -> np.ndarray:
    """Upsample, Gaussian-smooth, gamma-shape, and continuously blend a thermal map."""
    if img_bgr is None or img_bgr.size == 0:
        raise ValueError("Input image array is empty.")

    h, w = img_bgr.shape[:2]
    cam = _normalize_cam(heatmap)

    if cam.ndim != 2 or cam.size == 0:
        cam_smooth = np.zeros((h, w), dtype=np.float32)
    else:
        cam_resized = cv2.resize(cam, (w, h), interpolation=cv2.INTER_CUBIC)
        cam_resized = np.clip(cam_resized, 0.0, 1.0)
        # Proportional odd Gaussian kernel (~1/12 of shorter dimension) to remove 7x7 blocks.
        raw_k = max(3, int(round(min(w, h) / 12.0)))
        ksize = raw_k if raw_k % 2 == 1 else raw_k + 1
        cam_blurred = cv2.GaussianBlur(cam_resized, (ksize, ksize), 0)
        cam_smooth = _normalize_cam(cam_blurred)

    cam_vis = np.power(np.clip(cam_smooth, 0.0, 1.0), float(gamma))
    alpha_mask = np.clip(float(min_alpha) + float(alpha_span) * cam_vis, 0.0, 1.0)
    alpha_3c = alpha_mask[..., None].astype(np.float32)

    cmap = (
        colormap
        if colormap is not None
        else getattr(cv2, "COLORMAP_TURBO", cv2.COLORMAP_JET)
    )
    heatmap_uint8 = np.uint8(np.round(cam_vis * 255.0))
    heatmap_bgr = cv2.applyColorMap(heatmap_uint8, cmap).astype(np.float32)

    overlay = img_bgr.astype(np.float32) * (1.0 - alpha_3c) + heatmap_bgr * alpha_3c
    return np.clip(np.round(overlay), 0, 255).astype(np.uint8)


def apply_gradcam(
    img_path: str,
    heatmap: np.ndarray,
    alpha: float | None = None,
) -> np.ndarray:
    """Read an image from disk and return its smooth continuous thermal overlay."""
    img = cv2.imread(img_path)
    if img is None:
        raise FileNotFoundError(f"Could not read image at {img_path}")
    span = 0.48 if alpha is None else max(0.0, float(alpha) - 0.12)
    return apply_gradcam_array(img, heatmap, min_alpha=0.12, alpha_span=span, gamma=0.85)


def encode_image_to_base64(img_array: np.ndarray) -> str:
    ok, buffer = cv2.imencode(".jpg", img_array)
    if not ok:
        raise RuntimeError("Failed to encode heatmap image to JPEG.")
    return base64.b64encode(buffer).decode("utf-8")
