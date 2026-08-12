import os
os.environ["PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION"] = "python"
import tensorflow as tf
import numpy as np
from src.gradcam import make_gradcam_heatmap

# Load model
model_path = "outputs/model_best.keras"
model = tf.keras.models.load_model(model_path)

# Dummy inputs
img_array = np.zeros((1, 224, 224, 3))
metadata_input = np.zeros((1, 17))

try:
    heatmap = make_gradcam_heatmap(img_array, metadata_input, model, "top_activation", pred_index=0)
    print("Success! Heatmap shape:", heatmap.shape)
except Exception as e:
    import traceback
    traceback.print_exc()
