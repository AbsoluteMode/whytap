import modal
app=modal.App("whytap-q35-4b")
weights=modal.Volume.from_name("whytap-q35-4b-research")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

def prepare(payload):
    import gzip, json, hashlib
    from transformers import AutoTokenizer
    from peft import LoraConfig
    from pathlib import Path
    root=Path('/weights/model')
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    stop=tok.convert_tokens_to_ids("<|im_end|>")
    assert stop==248046 and tok.pad_token_id==248044
    data=json.loads(gzip.decompress(payload))
    def encode(row):
        assert row['split']=='train' and row['id'].startswith('v2-')
        prompt=tok.apply_chat_template(row['messages'],tokenize=True,add_generation_prompt=True,
                    enable_thinking=False,return_dict=False)
        if hasattr(prompt,'tolist'):prompt=prompt.tolist()
        assert prompt[-4:]==[248068,271,248069,271]
        result=tok.encode(row['target'],add_special_tokens=False)+[stop]
        assert len(result)<=256 and stop not in result[:-1] and len(prompt)+len(result)<4200
        assert tok.decode(result[:-1])==row['target']
        return row['id'],prompt,result
    inputs={}
    for task in ('edit','smart'):
        rows=[encode(row) for row in data[task]]
        assert len(rows)==len(set(idx for idx,_,_ in rows))==1920
        inputs[task]=dict(train=rows)
        print(task,len(rows),max(len(p)+len(a) for _,p,a in rows),max(len(a) for _,p,a in rows),
              sum(len(p)+len(a) for _,p,a in rows),flush=True)
    return inputs,tok

def config():
    from peft import LoraConfig
    return LoraConfig(task_type="CAUSAL_LM",r=16,lora_alpha=32,lora_dropout=0.0,bias='none',
                   target_modules=['q_proj','k_proj','v_proj','o_proj'],
                   layers_pattern='layers',layers_to_transform=list(range(3,32,4)))
@app.function(image=image,cpu=(4,8),memory=(16384,32768),timeout=1200,retries=0,
              volumes={"/weights":weights},max_containers=1,scaledown_window=2)
def check(payload:bytes):
    from pathlib import Path
    import torch,hashlib, json
    from transformers import Qwen3_5ForConditionalGeneration, AutoConfig
    from accelerate import init_empty_weights
    from peft import get_peft_model
    inputs,tok=prepare(payload)
    root=Path('/weights/model')
    cfg=AutoConfig.from_pretrained(str(root),local_files_only=True)
    with init_empty_weights():
        base=Qwen3_5ForConditionalGeneration(cfg)
        base.requires_grad_(False)
        model=get_peft_model(base,config(),adapter_name='edit')
        model.add_adapter('smart',config())
        for t in ('edit','smart'):
            model.set_adapter(t)
            params=[(n,p) for n,p in model.named_parameters() if p.requires_grad]
            assert len(params)==64 and all('self_attn.' in n and f'.{t}.' in n and '.language_model.' in n for n,_ in params)
            print(t,len(params),'tensors',sum(p.numel() for _,p in params),'trainable')
    return hashlib.sha256(payload).hexdigest()
@app.local_entrypoint()
def main():
    from pathlib import Path
    import hashlib
    payload=Path('payload.gz').read_bytes()
    code=Path('job/train4.py').read_bytes()
    sha=check.remote(payload)
    assert sha==hashlib.sha256(payload).hexdigest()
    Path('preflight.ok').write_text(hashlib.sha256(payload+code).hexdigest())
    print('CPU READY',sha)
