"""Optional/lazy-loaded TensorFlow skin lesion screening router."""

from __future__ import annotations

import importlib.util
import io
import logging
import os

from fastapi import APIRouter, File, Form, HTTPException, UploadFile
from fastapi.responses import JSONResponse

logger = logging.getLogger("caresense.skin")
router = APIRouter(tags=["skin"])

LABEL_CLASSES = ["akiec", "bcc", "bkl", "df", "mel", "nv", "vasc"]
MAX_UPLOAD_BYTES = 10 * 1024 * 1024  # 10 MB
SCREENING_DISABLED_PAYLOAD = {
    "code": "SCREENING_DISABLED",
    "detail": (
        "Skin Spot Check is disabled in cloud preview mode. Run the backend "
        "locally with model_best.keras to use this experimental feature."
    ),
}

_model = None
_model_load_attempted = False


def get_model_path() -> str:
    base_dir = os.path.dirname(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    )
    outputs_path = os.path.join(base_dir, "outputs", "model_best.keras")
    if os.path.exists(outputs_path):
        return outputs_path
    root_path = os.path.join(base_dir, "model_best.keras")
    if os.path.exists(root_path):
        return root_path
    return outputs_path


def is_skin_model_enabled() -> bool:
    raw = os.environ.get("ENABLE_SKIN_SCREENING")
    if raw is None:
        raw = os.environ.get("ENABLE_SKIN_MODEL", "true")
    return raw.strip().lower() not in ("false", "0", "no", "off")


def is_tensorflow_importable() -> bool:
    try:
        return importlib.util.find_spec("tensorflow") is not None
    except Exception:
        return False


def is_skin_screening_available() -> bool:
    return (
        is_skin_model_enabled()
        and is_tensorflow_importable()
        and os.path.exists(get_model_path())
    )


def is_model_loaded() -> bool:
    """Returns True if the EfficientNetB0 model is loaded in memory (or ready when checked)."""
    return _model is not None


def _disabled_response() -> JSONResponse:
    return JSONResponse(status_code=503, content=dict(SCREENING_DISABLED_PAYLOAD))


def _get_model():
    global _model, _model_load_attempted
    if not is_skin_model_enabled():
        return None
    if _model_load_attempted:
        return _model

    _model_load_attempted = True
    try:
        import tensorflow as tf
    except ImportError:
        logger.warning("TensorFlow is not installed; skin screening disabled.")
        return None

    model_path = get_model_path()
    if os.path.exists(model_path):
        _model = tf.keras.models.load_model(model_path)
        logger.info("Skin model loaded from %s.", model_path)
    else:
        logger.warning("Skin model weights not found at %s.", model_path)
    return _model


def _run_prediction(contents: bytes, age: float, sex: str, localization: str):
    if not is_skin_screening_available():
        return _disabled_response()

    try:
        import cv2
        import numpy as np
        import tensorflow as tf
        from PIL import Image
        from src.gradcam import (
            apply_gradcam_array,
            encode_image_to_base64,
            make_gradcam_heatmap,
        )
        from src.services.hair_removal import apply_hair_bandpass_gate
    except ImportError:
        logger.warning("ML dependencies unavailable; skin screening disabled.")
        return _disabled_response()

    loaded_model = _get_model()
    if loaded_model is None:
        return _disabled_response()

    if not contents:
        raise HTTPException(status_code=400, detail="Uploaded image file is empty.")
    if len(contents) > MAX_UPLOAD_BYTES:
        raise HTTPException(
            status_code=413,
            detail="Uploaded image exceeds the 10 MB limit. Please upload a smaller image.",
        )

    try:
        raw_img = Image.open(io.BytesIO(contents)).convert("RGB").resize((224, 224))
    except Exception:
        raise HTTPException(
            status_code=400,
            detail="Invalid or corrupted image file. Please upload a valid JPEG or PNG photo.",
        )

    try:
        raw_rgb = np.array(raw_img)
        hair_gate = apply_hair_bandpass_gate(raw_rgb, color_space="rgb")

        gated_img = Image.fromarray(hair_gate.image)
        img_array = tf.keras.preprocessing.image.img_to_array(gated_img)
        img_array = tf.expand_dims(img_array, 0)
        img_array = tf.keras.applications.efficientnet.preprocess_input(img_array)

        metadata_input = np.zeros((1, 17))
        try:
            metadata_input[0, 0] = (float(age) - 51.86) / 16.96
            if sex.lower() == "female":
                metadata_input[0, 1] = 1.0
            elif sex.lower() == "male":
                metadata_input[0, 2] = 1.0

            locs = [
                "abdomen", "back", "chest", "ear", "face", "foot", "genital",
                "hand", "lower extremity", "neck", "scalp", "trunk", "unknown",
                "upper extremity",
            ]
            loc_val = localization.lower()
            if loc_val in locs:
                idx = locs.index(loc_val)
                if 3 + idx < 17:
                    metadata_input[0, 3 + idx] = 1.0
        except Exception as exc:
            logger.warning("Metadata mapping error: %s", exc)

        metadata_tensor = tf.convert_to_tensor(metadata_input, dtype=tf.float32)
        predictions = loaded_model(
            {"image_input": img_array, "metadata_input": metadata_tensor},
            training=False,
        ).numpy()

        preds_sum = np.sum(predictions[0])
        if preds_sum < 0.9 or preds_sum > 1.1:
            e_x = np.exp(predictions[0] - np.max(predictions[0]))
            predictions[0] = e_x / e_x.sum(axis=0)

        confidence = float(np.max(predictions[0]))
        predicted_class_idx = int(np.argmax(predictions[0]))
        predicted_class = LABEL_CLASSES[predicted_class_idx]

        # Compute Grad-CAM on the band-pass gated image, blend onto the untouched original.
        heatmap = make_gradcam_heatmap(
            img_array,
            metadata_input,
            loaded_model,
            "top_activation",
            pred_index=predicted_class_idx,
        )
        raw_bgr = cv2.cvtColor(raw_rgb, cv2.COLOR_RGB2BGR)
        superimposed_img = apply_gradcam_array(raw_bgr, heatmap)
        heatmap_base64 = encode_image_to_base64(superimposed_img)

        high_risk = ["mel", "bcc", "akiec"]
        risk_tier = "High" if predicted_class in high_risk else "Low/Moderate"

        return {
            "prediction": predicted_class,
            "confidence": round(confidence, 4),
            "risk_tier": risk_tier,
            "message": "Experimental screening support only — consult a dermatologist for evaluation.",
            "heatmap_base64": heatmap_base64,
            "hair_ratio": round(float(hair_gate.hair_ratio), 4),
            "occlusion_zone": hair_gate.occlusion_zone,
            "hair_removal_applied": hair_gate.hair_removal_applied,
            "quality_warning": hair_gate.quality_warning,
        }
    except HTTPException:
        raise
    except Exception as exc:
        raise HTTPException(status_code=500, detail=str(exc))


@router.get("/screening/status")
def screening_status():
    return {
        "skin_screening_available": is_skin_screening_available(),
        "enabled": is_skin_model_enabled(),
        "tensorflow_installed": is_tensorflow_importable(),
        "model_present": os.path.exists(get_model_path()),
    }


@router.post("/screening/predict")
async def predict_lesion_screening(
    file: UploadFile = File(...),
    age: float = Form(...),
    sex: str = Form(...),
    localization: str = Form(...),
):
    contents = await file.read()
    return _run_prediction(contents, age, sex, localization)


@router.post("/predict")
async def predict_lesion_alias(
    file: UploadFile = File(...),
    age: float = Form(...),
    sex: str = Form(...),
    localization: str = Form(...),
):
    contents = await file.read()
    return _run_prediction(contents, age, sex, localization)
