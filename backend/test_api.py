import requests
import io
from PIL import Image

# Create a dummy JPEG image
img = Image.new('RGB', (224, 224), color = 'red')
img_byte_arr = io.BytesIO()
img.save(img_byte_arr, format='JPEG')
img_byte_arr = img_byte_arr.getvalue()

url = "http://127.0.0.1:8000/screening/predict"
files = {'file': ('dummy.jpg', img_byte_arr, 'image/jpeg')}
data = {'age': 45, 'sex': 'male', 'localization': 'back'}

response = requests.post(url, files=files, data=data)
print(response.status_code)
print(response.text)
