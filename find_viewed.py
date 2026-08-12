import os
import glob
import re

out = []
log_paths = glob.glob(r'C:\Users\Dell\.gemini\antigravity\brain\*\.system_generated\logs\overview.txt')

for log_path in log_paths:
    with open(log_path, 'r', encoding='utf-8', errors='ignore') as f:
        content = f.read()
        
    # We look for "File Path: `file:///d:/project_flutter_ml/XXX`"
    # and then "Total Lines:" and then "The following code has been modified"
    matches = re.finditer(r'File Path: `file:///d:/project_flutter_ml/([^`]+)`', content, re.IGNORECASE)
    for m in matches:
        file_path = m.group(1).replace('/', '\\')
        out.append(f"VIEWED: {file_path} in {os.path.basename(os.path.dirname(os.path.dirname(os.path.dirname(log_path))))}")

with open(r'd:\project_flutter_ml\found.txt', 'w') as f:
    f.write('\n'.join(out))
