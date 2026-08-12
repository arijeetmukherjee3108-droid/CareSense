import numpy as np
import tensorflow as tf
import cv2
import base64

_grad_model_cache = None

def make_gradcam_heatmap(img_array, metadata_array, model, last_conv_layer_name, pred_index=None):
    global _grad_model_cache
    if _grad_model_cache is None:
        _grad_model_cache = tf.keras.models.Model(
            model.inputs, 
            [model.get_layer(last_conv_layer_name).output, model.output]
        )
    grad_model = _grad_model_cache

    metadata_tensor = tf.convert_to_tensor(metadata_array, dtype=tf.float32)
    with tf.GradientTape() as tape:
        last_conv_layer_output, preds = grad_model([img_array, metadata_tensor])
        if pred_index is None:
            pred_index = tf.argmax(preds[0])
        class_channel = preds[:, pred_index]

    grads = tape.gradient(class_channel, last_conv_layer_output)
    pooled_grads = tf.reduce_mean(grads, axis=(0, 1, 2))

    last_conv_layer_output = last_conv_layer_output[0]
    heatmap = last_conv_layer_output @ pooled_grads[..., tf.newaxis]
    heatmap = tf.squeeze(heatmap)

    heatmap = tf.maximum(heatmap, 0) / tf.math.reduce_max(heatmap)
    return heatmap.numpy()

def apply_gradcam(img_path, heatmap, alpha=0.4):
    img = cv2.imread(img_path)
    img = cv2.resize(img, (224, 224))
    
    heatmap = cv2.resize(heatmap, (img.shape[1], img.shape[0]))
    heatmap = np.uint8(255 * heatmap)

    jet = cv2.applyColorMap(heatmap, cv2.COLORMAP_JET)

    superimposed_img = cv2.addWeighted(img, 0.6, jet, 0.4, 0)
    return superimposed_img

def encode_image_to_base64(img_array):
    _, buffer = cv2.imencode('.jpg', img_array)
    base64_str = base64.b64encode(buffer).decode('utf-8')
    return base64_str
