import modal
app=modal.App("whytap-q35-supplement-data")
weights=modal.Volume.from_name("whytap-q35-repair-research",create_if_missing=True)
model_id="Qwen/Qwen3.5-4B"
revision="851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a"
image=modal.Image.debian_slim(python_version="3.12").uv_pip_install("huggingface_hub>=1.8,<2","hf-xet>=1.2").env({"HF_XET_CHUNK_CACHE_SIZE_BYTES":"0","HF_HUB_DOWNLOAD_TIMEOUT":"120"})
@app.function(image=image,cpu=(2,4),memory=(4096,16384),max_containers=1,timeout=900,retries=0,volumes={"/weights":weights},scaledown_window=2)
def fetch():
    import time,json
    from pathlib import Path
    from huggingface_hub import snapshot_download
    p=Path('/weights/model')
    snapshot_download(model_id,revision=revision,local_dir=p,allow_patterns=['*.safetensors','*.json','*.jinja','merges.txt','LICENSE'],max_workers=4)
    cfg=json.loads((p/'config.json').read_text())
    assert cfg['text_config']['num_hidden_layers']==32
    index=json.loads((p/'model.safetensors.index.json').read_text())['weight_map']
    files=set(index.values())
    size=sum((p/f).stat().st_size for f in files)
    assert len(files)==2 and size>7500000000
    assert len([k for k in index if 'language_model' in k and k.endswith('self_attn.q_proj.weight')])==8
    print('WEIGHTS READY',len(files),size,revision)
    weights.commit()
@app.local_entrypoint()
def main():fetch.remote()
