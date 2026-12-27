import modal

app=modal.App("whytap-q4-pilot")
weights=modal.Volume.from_name("whytap-q4-pilot-research",create_if_missing=True)
model_id="Qwen/Qwen4-35B-A3B"
revision="c93e56b88723044caa5fb44d752795e41f7a0cc8"
image=modal.Image.debian_slim(python_version="3.12").uv_pip_install("huggingface_hub>=1.8,<2","hf-xet>=1.2").env({"HF_XET_HIGH_PERFORMANCE":"1","HF_XET_CHUNK_CACHE_SIZE_BYTES":"0","HF_HUB_DOWNLOAD_TIMEOUT":"120"})
@app.function(image=image,cpu=(4,8),memory=(16384,49152),max_containers=1,timeout=1400,retries=0,volumes={"/weights":weights},scaledown_window=2)
def fetch():
    import time,json
    from pathlib import Path
    from huggingface_hub import snapshot_download
    p=Path('/weights/model')
    t=time.monotonic()
    try:
        snapshot_download(model_id,revision=revision,local_dir=p,allow_patterns=['*.safetensors','*.json','*.model','tokenizer-compat/*','encoding_qwen4.py','tokenization_qwen4.py'],max_workers=6)
        files=set(json.loads((p/'model.safetensors.index.json').read_text())['weight_map'].values())
        size=sum((p/f).stat().st_size for f in files)
        assert len(files)==33 and size>=113646523896
        print('WEIGHTS READY',len(files),size,round(time.monotonic()-t),flush=True)
    finally:
        weights.commit()
@app.local_entrypoint()
def main():
    fetch.remote()
