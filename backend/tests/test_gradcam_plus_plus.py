import base64
import os
import sys
import tempfile
import unittest
from pathlib import Path

import cv2
import numpy as np

BACKEND_DIR = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if BACKEND_DIR not in sys.path:
    sys.path.insert(0, BACKEND_DIR)

from src.gradcam import (  # noqa: E402
    apply_gradcam,
    apply_gradcam_array,
    compute_gradcam_from_gradients,
    encode_image_to_base64,
    make_gradcam_heatmap,
)


class TestSmoothGradCam(unittest.TestCase):
    def test_overlay_is_smooth_preserves_dimensions_and_highlights_peak(self):
        # Solid natural skin-like BGR image
        img = np.full((224, 224, 3), fill_value=(140, 175, 210), dtype=np.uint8)
        heatmap = np.zeros((7, 7), dtype=np.float32)
        heatmap[3, 3] = 1.0

        overlay = apply_gradcam_array(img, heatmap)
        self.assertEqual(overlay.shape, img.shape)
        self.assertEqual(overlay.dtype, np.uint8)

        # Low-attention corner gets only subtle continuous tint (not harsh opaque wash)
        corner_diff = float(
            np.mean(
                np.abs(
                    overlay[:12, :12].astype(np.float32)
                    - img[:12, :12].astype(np.float32)
                )
            )
        )
        # Peak center region gets clearly stronger thermal coloration than background
        center_diff = float(
            np.mean(
                np.abs(
                    overlay[100:124, 100:124].astype(np.float32)
                    - img[100:124, 100:124].astype(np.float32)
                )
            )
        )
        self.assertGreater(center_diff, corner_diff)
        self.assertGreater(center_diff, 40.0)
        self.assertLess(corner_diff, 35.0)

        # Verify Gaussian smoothing creates gradual transitions (no blocky 7x7 step edges)
        row_profile = overlay[112, :, :].astype(np.float32)
        max_step = float(np.max(np.abs(np.diff(row_profile, axis=0))))
        self.assertLess(max_step, 25.0)

    def test_overlay_handles_nan_and_out_of_range_values(self):
        img = np.full((64, 64, 3), fill_value=128, dtype=np.uint8)
        heatmap = np.array([[np.nan, -1.0], [np.inf, 2.5]], dtype=np.float32)

        overlay = apply_gradcam_array(img, heatmap)
        self.assertEqual(overlay.shape, img.shape)
        self.assertFalse(np.isnan(overlay).any())

    def test_apply_gradcam_file_and_base64_roundtrip(self):
        img = np.full((224, 224, 3), fill_value=(120, 160, 200), dtype=np.uint8)
        heatmap = np.zeros((7, 7), dtype=np.float32)
        heatmap[2:5, 2:5] = 0.9

        with tempfile.TemporaryDirectory() as tmpdir:
            img_path = Path(tmpdir) / "sample.jpg"
            cv2.imwrite(str(img_path), img)
            overlay = apply_gradcam(str(img_path), heatmap)
            b64 = encode_image_to_base64(overlay)

        decoded = cv2.imdecode(
            np.frombuffer(base64.b64decode(b64), dtype=np.uint8),
            cv2.IMREAD_COLOR,
        )
        self.assertIsNotNone(decoded)
        self.assertEqual(decoded.shape, (224, 224, 3))

    def test_gradcam_zero_gradients_returns_clean_zeros(self):
        import tensorflow as tf

        conv_out = tf.ones((1, 7, 7, 8), dtype=tf.float32)
        zero_grads = tf.zeros_like(conv_out)
        cam = compute_gradcam_from_gradients(conv_out, zero_grads, tf)
        self.assertEqual(cam.shape, (7, 7))
        self.assertFalse(np.isnan(cam).any())
        self.assertEqual(float(np.max(cam)), 0.0)

        cam_none = compute_gradcam_from_gradients(conv_out, None, tf)
        self.assertEqual(cam_none.shape, (7, 7))
        self.assertEqual(float(np.max(cam_none)), 0.0)

    def test_make_gradcam_heatmap_uses_pre_softmax_logits_without_mutating_model(self):
        import tensorflow as tf

        img_in = tf.keras.Input(shape=(32, 32, 3), name="image_input")
        meta_in = tf.keras.Input(shape=(17,), name="metadata_input")
        x = tf.keras.layers.Conv2D(
            8, 3, padding="same", activation="relu", name="top_activation"
        )(img_in)
        pooled = tf.keras.layers.GlobalAveragePooling2D()(x)
        fused = tf.keras.layers.Concatenate()([pooled, meta_in])
        hidden = tf.keras.layers.Dense(16, activation="relu")(fused)
        out = tf.keras.layers.Dense(7, activation="softmax", name="predictions")(hidden)
        model = tf.keras.Model(inputs=[img_in, meta_in], outputs=out)

        rng = np.random.default_rng(42)
        img_arr = rng.normal(size=(1, 32, 32, 3)).astype(np.float32)
        meta_arr = rng.normal(size=(1, 17)).astype(np.float32)

        preds_before = model([img_arr, meta_arr], training=False).numpy()
        heatmap = make_gradcam_heatmap(
            img_arr, meta_arr, model, "top_activation", pred_index=0
        )
        preds_after = model([img_arr, meta_arr], training=False).numpy()

        # Model inference output must remain untouched (still valid softmax probabilities)
        np.testing.assert_allclose(preds_before, preds_after, atol=1e-6)
        self.assertAlmostEqual(float(np.sum(preds_after[0])), 1.0, places=4)
        self.assertEqual(model.layers[-1].activation.__name__, "softmax")

        # Heatmap must be 2D, finite, normalized in [0, 1]
        self.assertEqual(heatmap.shape, (32, 32))
        self.assertFalse(np.isnan(heatmap).any())
        self.assertGreaterEqual(float(np.min(heatmap)), 0.0)
        self.assertLessEqual(float(np.max(heatmap)), 1.0)


if __name__ == "__main__":
    unittest.main()
