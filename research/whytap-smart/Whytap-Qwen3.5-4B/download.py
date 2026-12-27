from huggingface_hub import snapshot_download
from pathlib import Path
snapshot_download("mlx-community/Qwen3.5-4B-4bit",revision="0e7ffd5c629ef7719d4cbc04069232580bfa9d9c",local_dir="mac4",max_workers=4,allow_patterns=["*.json","*.jinja","model.safetensors"])
assert Path("mac4/model.safetensors").stat().st_size==3034300695
