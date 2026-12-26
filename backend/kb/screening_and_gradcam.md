---
category: dermatology
---

# AI Screening and Grad-CAM Guide

## How Preliminary AI Skin Screening Works
CareSense uses a multimodal deep learning model (EfficientNet backbone combined with patient metadata: age, sex, and body location) to classify a skin photo into one of seven HAM10000 categories and assign a preliminary risk tier (High vs. Low/Moderate). This output is designed solely for informational and screening support. It cannot replace a dermatologist's physical exam, dermoscopy, or biopsy, and must never be treated as a medical diagnosis.

## Interpreting Confidence Scores
The confidence score reflects how strongly the model favored its top predicted class relative to the other six classes based on the uploaded photo and metadata. A high confidence score does NOT guarantee a correct diagnosis, and a low or moderate confidence score means the model is uncertain—often due to lighting, focus, unusual skin presentation, or lesions outside its training distribution. Treat any High Risk prediction or any uncertain result on a changing spot as a prompt to consult a dermatologist.

## Understanding the Grad-CAM Heatmap
Grad-CAM (Gradient-weighted Class Activation Mapping) produces a colored overlay highlighting which regions of the image contributed most strongly to the model's prediction. Warm colors (red/yellow) indicate stronger model attention, while cool colors (blue) indicate lower attention. Grad-CAM is a visual interpretability aid, not a clinical map of tissue boundaries or malignancy. If the heatmap focuses primarily on background skin, hair, shadows, glare, or clothing rather than the lesion itself, retake the photo clearly or rely on a dermatologist's evaluation.

## Photo Quality Tips for Screening
For clearer preliminary screening results:
- Use bright, even, natural lighting without harsh shadows or flash glare.
- Hold the camera steady and focus sharply on the lesion.
- Center the skin spot so it occupies most of the frame while leaving a small margin of surrounding skin.
- Avoid filters, heavy zoom, blurry motion, or obstructions such as hair or bandages.
- Always provide accurate age, sex, and body location metadata, as these inputs are used alongside the image.
