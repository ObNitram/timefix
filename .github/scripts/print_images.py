"""Temporary: writes the images of a folder in the log of the job."""
import base64
import io
import sys
from pathlib import Path

from PIL import Image

for file in sorted(Path(sys.argv[1]).rglob('*.png')):
    image = Image.open(file).convert('RGB')
    image.thumbnail((1400, 1600))
    data = io.BytesIO()
    image.save(data, 'WEBP', quality=70)
    text = base64.b64encode(data.getvalue()).decode()
    print('SHOT-BEGIN', '-'.join(file.relative_to(sys.argv[1]).parts))
    for i in range(0, len(text), 4000):
        print('SHOT', text[i:i + 4000])
    print('SHOT-END')
