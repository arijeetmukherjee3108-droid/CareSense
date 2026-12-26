# CareSense

CareSense is an AI-powered health companion app designed to democratize access to basic medical screening and first-aid information. It utilizes a custom-trained Deep Learning model for skin lesion classification, an OCR pipeline for automated medication scheduling, and a Retrieval-Augmented Generation (RAG) system for localized first-aid assistance.

> **Medical Disclaimer:** CareSense is for informational and screening support only—not a medical diagnosis. Always consult a qualified doctor or dermatologist for medical advice, diagnosis, or treatment.

## Architecture & Code Flow

The project is split into two distinct parts: a Python-based Machine Learning backend and a Flutter mobile frontend.

### 1. Machine Learning Backend (Python / FastAPI)
The backend acts as the core engine of the application. It exposes three primary endpoints:
- **Skin Screening (`/screening/predict`)**: Receives an image and patient metadata (age, sex, body location). The image goes through an EfficientNetB0 backbone (fine-tuned on the HAM10000 dataset), while the metadata is passed through a dense network. The outputs are concatenated to produce a risk tier (High vs Low/Moderate). Finally, a Grad-CAM algorithm calculates a visual heatmap of the lesion, encoding it into Base64 to send back to the user.
- **Medication Extraction (`/meds/extract`)**: Takes an image of a physical medical prescription. It runs the image through Tesseract OCR to extract raw text, which is then parsed by a custom heuristic regex engine to identify medication names, dosages (e.g., "500mg"), and durations (e.g., "for 5 days"). It returns a structured JSON schedule.
- **First-Aid Assistant (`/chat`)**: A custom RAG pipeline. It uses Google's Gemini API to embed the user's query and compares it against a local vector space of verified first-aid knowledge chunks (using Cosine Similarity). It injects the relevant context into a final prompt for Gemini to generate a safe, factual medical response.

### 2. Mobile Frontend (Flutter / Dart)
The frontend is a cross-platform mobile application designed for ease of use.
- **State & Data Management**: Utilizes `shared_preferences` to maintain local, private records of the user's past skin screenings and uploaded prescriptions.
- **Dynamic Networking**: Uses standard `http` requests to communicate with the FastAPI backend. It features a hidden developer menu (accessed via long-pressing the profile avatar) that allows developers to dynamically inject an active tunneling URL without needing to rebuild the APK.
- **Background Processes**: Integrates `flutter_local_notifications` to automatically schedule daily alarms based on the extracted medication JSON from the backend.

## How to Run Locally

### Prerequisites
- Python 3.10+
- Flutter SDK (3.x)
- Tesseract OCR installed on your system (for prescription extraction)

### Step 1: Start the Backend
1. Navigate into the backend directory:
   ```bash
   cd backend
   ```
2. Install the required dependencies:
   ```bash
   pip install -r requirements.txt
   ```
3. Set your Gemini API Key in your environment variables (or paste it directly into `src/main.py`):
   ```bash
   export GEMINI_API_KEY="your_api_key_here"
   ```
4. Start the FastAPI server on all network interfaces:
   ```bash
   uvicorn src.main:app --host 0.0.0.0 --port 8000
   ```

### Step 2: Set up the Tunnel
To allow the physical Android device to talk to your laptop over Wi-Fi, use Pinggy to expose your local port 8000 to the internet. Open a new terminal and run:
```bash
ssh -p 443 -R0:127.0.0.1:8000 a.pinggy.io
```
*Copy the secure `https://...` URL it provides.*

### Step 3: Run the Flutter App
1. Navigate into the frontend directory:
   ```bash
   cd frontend
   ```
2. Fetch the Flutter packages:
   ```bash
   flutter pub get
   ```
3. Run the app on your connected device or emulator:
   ```bash
   flutter run
   ```
*(Alternatively, just install the provided `app-release.apk` directly onto your Android phone)*

### Step 4: Connect the App to the Backend
1. Open the CareSense app on your device.
2. Navigate to the **Profile** tab at the bottom right.
3. **Long-press** on your Profile Picture to open the hidden Developer Settings.
4. Paste the Pinggy URL you copied in Step 2 and hit Save.
5. You are fully connected and ready to test all AI features!

---
*Developed for App & ML Wing*

## AI Assistance Disclosure

Large Language Models (LLMs) were utilized during the development of CareSense to accelerate prototyping and research. Specifically, AI tools provided assistance in understanding Flutter/Dart UI patterns, debugging Python and FastAPI backend integrations, and exploring approaches for the Machine Learning pipeline (including EfficientNetB0 fine-tuning, OCR parsing logic, and the RAG implementation). AI assistance was also used to refine code snippets and optimize data flow between the cross-platform frontend and the backend. All generated suggestions were thoroughly reviewed, adapted to fit the project architecture, integrated, and tested by the developer to ensure reliability and safety.
