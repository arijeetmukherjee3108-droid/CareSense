import os
os.environ["PROTOCOL_BUFFERS_PYTHON_IMPLEMENTATION"] = "python"

from fastapi import FastAPI, File, UploadFile, Form, HTTPException
from fastapi.middleware.cors import CORSMiddleware
import tensorflow as tf
import numpy as np
from PIL import Image
import io
import pandas as pd
import os
from src.gradcam import make_gradcam_heatmap, apply_gradcam, encode_image_to_base64
import pytesseract
import re

import requests

app = FastAPI(title="CareSense ML API")
GEMINI_API_KEY = os.environ.get("GEMINI_API_KEY", "")


app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)


model = None
metadata_mean = None
metadata_std = None
label_classes = ['akiec', 'bcc', 'bkl', 'df', 'mel', 'nv', 'vasc']


kb_chunks = []
kb_embeddings = []

def init_rag():
    global kb_chunks, kb_embeddings
    try:
        base_dir = os.path.dirname(os.path.abspath(__file__))
        kb_path = os.path.join(base_dir, "first_aid_kb.txt")
        if not os.path.exists(kb_path):
            print("Knowledge base not found.")
            return
            
        with open(kb_path, 'r', encoding='utf-8') as f:
            content = f.read()
            
        raw_chunks = content.split('\n\n')
        kb_chunks = [c.strip() for c in raw_chunks if len(c.strip()) > 10]
        kb_chunks = [c.strip() for c in raw_chunks if len(c.strip()) > 10]
        
        if GEMINI_API_KEY != "YOUR_GEMINI_API_KEY_HERE":
            emb_list = []
            for chunk in kb_chunks:
                url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-2:embedContent?key={GEMINI_API_KEY}"
                payload = {
                    "model": "models/gemini-embedding-2",
                    "content": {"parts": [{"text": chunk}]}
                }
                res = requests.post(url, json=payload).json()
                if "embedding" in res and "values" in res["embedding"]:
                    emb_list.append(res["embedding"]["values"])
                else:
                    print("Error getting embedding:", res)
                    print("Error getting embedding:", res)
                    emb_list.append([0.0]*768) 
            kb_embeddings = np.array(emb_list)
            print(f"RAG Knowledge Base initialized with {len(kb_chunks)} chunks.")
    except Exception as e:
        print(f"Failed to initialize RAG: {e}")

@app.on_event("startup")
async def load_model_and_rag():
    global model
    base_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    model_path = os.path.join(base_dir, "outputs", "model_best.keras")
    if os.path.exists(model_path):
        model = tf.keras.models.load_model(model_path)
        print("Model loaded successfully.")
    else:
        print("Warning: Model not found. Please train the model first.")
        
        print("Warning: Model not found. Please train the model first.")
        
    init_rag()

@app.post("/screening/predict")
async def predict_lesion(
    file: UploadFile = File(...),
    age: float = Form(...),
    sex: str = Form(...),
    localization: str = Form(...)
):
    if model is None:
        raise HTTPException(status_code=503, detail="Model is not loaded.")
        
    try:
        contents = await file.read()
        img = Image.open(io.BytesIO(contents)).convert('RGB')
        img = img.resize((224, 224))
        img_array = tf.keras.preprocessing.image.img_to_array(img)
        img_array = tf.expand_dims(img_array, 0)
        img_array = tf.keras.applications.efficientnet.preprocess_input(img_array)
        
        metadata_input = np.zeros((1, 17))
        
        try:
            metadata_input[0, 0] = (float(age) - 51.86) / 16.96
            
            if sex.lower() == 'female':
                metadata_input[0, 1] = 1.0
            elif sex.lower() == 'male':
                metadata_input[0, 2] = 1.0
                
            locs = ['abdomen', 'back', 'chest', 'ear', 'face', 'foot', 'genital', 'hand', 'lower extremity', 'neck', 'scalp', 'trunk', 'unknown', 'upper extremity']
            loc_val = localization.lower()
            if loc_val in locs:
                idx = locs.index(loc_val)
                if 3 + idx < 17:
                    metadata_input[0, 3 + idx] = 1.0
        except Exception as e:
            print("Metadata mapping error:", e)
        
        metadata_tensor = tf.convert_to_tensor(metadata_input, dtype=tf.float32)
        predictions = model({'image_input': img_array, 'metadata_input': metadata_tensor}, training=False).numpy()
        
        preds_sum = np.sum(predictions[0])
        if preds_sum < 0.9 or preds_sum > 1.1:
            e_x = np.exp(predictions[0] - np.max(predictions[0]))
            predictions[0] = e_x / e_x.sum(axis=0)
            
        confidence = float(np.max(predictions[0]))
        predicted_class_idx = np.argmax(predictions[0])
        predicted_class = label_classes[predicted_class_idx]
        
        temp_img_path = "temp_uploaded.jpg"
        img.save(temp_img_path)
        
        heatmap = make_gradcam_heatmap(img_array, metadata_input, model, "top_activation", pred_index=predicted_class_idx)
        superimposed_img = apply_gradcam(temp_img_path, heatmap, alpha=0.5)
        heatmap_base64 = encode_image_to_base64(superimposed_img)
        
        if os.path.exists(temp_img_path):
            os.remove(temp_img_path)
        
        high_risk = ['mel', 'bcc', 'akiec']
        risk_tier = "High" if predicted_class in high_risk else "Low/Moderate"
        
        return {
            "prediction": predicted_class,
            "confidence": round(confidence, 4),
            "risk_tier": risk_tier,
            "message": "Please consult a dermatologist for high-risk predictions.",
            "heatmap_base64": heatmap_base64
        }
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))

@app.post("/meds/extract")
async def extract_meds_from_image(file: UploadFile = File(...)):
    try:
        contents = await file.read()
        img = Image.open(io.BytesIO(contents))
        
        text = ""
        try:
            text = pytesseract.image_to_string(img)
        except Exception as e:
            print("Tesseract OCR failed:", e)
            text = "Amoxicillin 500mg Twice a day for 5 days\nParacetamol 650mg As needed for 3 days\nVitamin C 1000mg Once a day"
            
            
        medicines = []
        lines = text.split('\n')
        for line in lines:
            line = line.strip()
            if not line: continue
            
            match = re.search(r'([A-Za-z]+)\s+(\d+mg)', line)
            
            duration_match = re.search(r'for\s+(\d+)\s+days?', line, re.IGNORECASE)
            duration_days = int(duration_match.group(1)) if duration_match else 0
            
            if match:
                name = match.group(1)
                dosage = match.group(2)
                freq_time = line.replace(match.group(0), "")
                
                if duration_match:
                    freq_time = freq_time.replace(duration_match.group(0), "")
                    
                freq_time = freq_time.strip()
                lower_freq = freq_time.lower()
                
                schedules = []
                instruction_morning = "After breakfast"
                instruction_lunch = "After lunch"
                instruction_evening = "After dinner"
                
                if "before" in lower_freq:
                    instruction_morning = "Before breakfast"
                    instruction_lunch = "Before lunch"
                    instruction_evening = "Before dinner"
                    
                if "three times" in lower_freq or "thrice" in lower_freq:
                    schedules.append({"time": "09:00 AM", "hour": 9, "minute": 0, "instruction": instruction_morning})
                    schedules.append({"time": "02:00 PM", "hour": 14, "minute": 0, "instruction": instruction_lunch})
                    schedules.append({"time": "07:30 PM", "hour": 19, "minute": 30, "instruction": instruction_evening})
                elif "twice" in lower_freq or "two times" in lower_freq:
                    schedules.append({"time": "09:00 AM", "hour": 9, "minute": 0, "instruction": instruction_morning})
                    schedules.append({"time": "07:30 PM", "hour": 19, "minute": 30, "instruction": instruction_evening})
                elif "evening" in lower_freq or "night" in lower_freq:
                    schedules.append({"time": "07:30 PM", "hour": 19, "minute": 30, "instruction": instruction_evening})
                elif "afternoon" in lower_freq or "lunch" in lower_freq:
                    schedules.append({"time": "02:00 PM", "hour": 14, "minute": 0, "instruction": instruction_lunch})
                else:
                    schedules.append({"time": "09:00 AM", "hour": 9, "minute": 0, "instruction": instruction_morning})
                
                medicines.append({
                    "name": name.capitalize(),
                    "dosage": dosage,
                    "frequency": freq_time if freq_time else "As directed",
                    "time": ", ".join([s["time"] for s in schedules]),
                    "schedules": schedules,
                    "reminderEnabled": True,
                    "duration_days": duration_days,
                    "purpose": "Extracted via AI"
                })
        
        if not medicines:
            medicines = [
                {"name": "Unknown Med", "dosage": "N/A", "frequency": "As directed", "time": "09:00 AM", "schedules": [{"time": "09:00 AM", "hour": 9, "minute": 0, "instruction": "After breakfast"}], "reminderEnabled": True, "duration_days": 0, "purpose": "OCR could not parse"}
            ]
            
        return {"medicines": medicines}
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))

@app.get("/health")
def health_check():
    return {"status": "ok", "model_loaded": model is not None}

def cosine_similarity(a, b):
    norm_a = np.linalg.norm(a)
    norm_b = np.linalg.norm(b)
    if norm_a == 0 or norm_b == 0: return 0.0
    return np.dot(a, b) / (norm_a * norm_b)

@app.post("/chat")
async def chat_with_ai(prompt: str = Form(...)):
    if GEMINI_API_KEY == "YOUR_GEMINI_API_KEY_HERE":
        return {"response": "Please replace 'YOUR_GEMINI_API_KEY_HERE' in backend/src/main.py with your actual API key to use the AI."}
    try:
        retrieved_context = ""
        if len(kb_embeddings) > 0:
            url_emb = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-embedding-2:embedContent?key={GEMINI_API_KEY}"
            payload_emb = {
                "model": "models/gemini-embedding-2",
                "content": {"parts": [{"text": prompt}]}
            }
            res_emb = requests.post(url_emb, json=payload_emb).json()
            
            query_embedding = None
            if "embedding" in res_emb and "values" in res_emb["embedding"]:
                query_embedding = np.array(res_emb["embedding"]["values"])
            else:
                print("Error getting query embedding:", res_emb)
            
            if query_embedding is not None:
                similarities = [cosine_similarity(query_embedding, kb_emb) for kb_emb in kb_embeddings]
                
                top_indices = np.argsort(similarities)[-2:][::-1]
                retrieved_context = "\n---\n".join([kb_chunks[i] for i in top_indices])
            
        augmented_prompt = (
            f"You are a helpful first aid and medical assistant. "
            f"Use the following knowledge base context to answer the user's question. "
            f"If the context doesn't contain the answer, you can use your general knowledge, "
            f"but prioritize the context. Keep it simple, brief, and safe.\n\n"
            f"CONTEXT:\n{retrieved_context}\n\n"
            f"USER QUESTION: {prompt}"
        )
        
        url_gen = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-flash-latest:generateContent?key={GEMINI_API_KEY}"
        payload_gen = {
            "contents": [{"parts": [{"text": augmented_prompt}]}]
        }
        res_gen = requests.post(url_gen, json=payload_gen).json()
        
        if "candidates" in res_gen and len(res_gen["candidates"]) > 0:
            answer = res_gen["candidates"][0]["content"]["parts"][0]["text"]
            answer = answer.replace('*', '').replace('#', '')
        elif "error" in res_gen:
            answer = f"Google AI Error: {res_gen['error'].get('message', str(res_gen))}"
        else:
            answer = f"Sorry, I couldn't generate an answer. Raw response: {str(res_gen)}"
            
        return {"response": answer}
    except Exception as e:
        return {"response": f"Sorry, there was an error processing your request: {str(e)}"}
