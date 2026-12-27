import modal
app=modal.App("whytap-4b-v4-cues-research")
weights=modal.Volume.from_name("whytap-research-local-volume")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

@app.function(image=image,cpu=(2,4),memory=(6144,16384),volumes={"/weights":weights},max_containers=1,retries=0,timeout=420,scaledown_window=2)
def tokenize(payload:bytes):
    import json,gzip,hashlib
    from pathlib import Path
    root=Path('/weights/model')
    from transformers import AutoTokenizer
    from contextlib import nullcontext
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    def prompt(r):
        p=tok.apply_chat_template(r['messages'],tokenize=True,add_generation_prompt=True,enable_thinking=False,return_dict=False)
        if hasattr(p,'tolist'):p=p.tolist()
        assert p[-4:]==[248068,271,248069,271]
        return p
    tests=[(i,t,c,prompt(dict(messages=m))) for i,t,c,m in json.loads(gzip.decompress(payload))]
    assert len(tests)==len({(r[0],r[2]) for r in tests})==96
    assert max(len(p) for _,_,_,p in tests)<4200
    assert not any(tok.pad_token_id in p for _,_,_,p in tests)
    print('inference inputs',len(tests),'maximum',max(len(p) for _,_,_,p in tests),flush=True)
    return gzip.compress(json.dumps(tests,separators=(',',':')).encode(),mtime=0)
@app.function(image=image,gpu="L4",cpu=(2,4),memory=(12288,32768),volumes={"/weights":weights},
              max_containers=6,retries=0,timeout=1900,startup_timeout=180,scaledown_window=2)
def bench(payload:bytes,experiment:str,only:str):
    import time,json,random,math,gc
    import torch, transformers, peft
    import torch.nn.functional as F
    from transformers import Qwen3_5ForConditionalGeneration
    from peft import get_peft_model,PeftModel
    from safetensors.torch import load_file
    from pathlib import Path
    t=time.monotonic()
    def log(*a):print(f"[{time.monotonic()-t:.1f}s]",*a,flush=True)
    seed=4287
    torch.manual_seed(seed)
    torch.set_num_threads(4)
    dest=Path('/weights')/(experiment if experiment=='cycle3' else experiment+'-'+only)
    versions='new'
    assert dest.is_dir()
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__,peft.__version__)
    import gzip
    from transformers import AutoTokenizer
    from contextlib import nullcontext
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    tests=json.loads(gzip.decompress(payload))
    base=Qwen3_5ForConditionalGeneration.from_pretrained(
        str(root),dtype=torch.bfloat16,device_map={'':'cuda:0'},local_files_only=True,
        use_kernels=False,attn_implementation='sdpa')
    base.config._name_or_path="Qwen/Qwen3.5-4B"
    base.name_or_path="Qwen/Qwen3.5-4B"
    base.requires_grad_(False)

    import hashlib
    digests={'smart': 'be900c2140880f1fb9c5825d8e60cc7069ddab92c0bfb81ea41ba7f033c951af', 'edit': '51a937a06c3a973a0cf933d24342acc85227ccff8ada78d0c54b28803f02cc57'}
    if experiment=='cycle3':
        for name,digest in [(only,digests[only])]:
            assert hashlib.sha256((dest/name/'adapter_model.safetensors').read_bytes()).hexdigest()==digest
    print('adapter',experiment,only,hashlib.sha256((dest/only/'adapter_model.safetensors').read_bytes()).hexdigest(),flush=True)
    model=PeftModel.from_pretrained(base,str(dest/only),adapter_name='new_'+only,is_trainable=False)
    def evaluate(task,version,items):
        if version!='base':model.set_adapter(version+'_'+task)
        model.eval()
        items.sort(key=lambda r:len(r[-1]))
        ans=[]
        with torch.inference_mode(), (model.disable_adapter() if version=='base' else nullcontext()):
            for i in range(0,len(items),12):
                block=items[i:i+12]
                lp=max(len(r[-1]) for r in block)
                x=torch.tensor([[tok.pad_token_id]*(lp-len(r[-1]))+r[-1] for r in block],device='cuda')
                mask=x.ne(tok.pad_token_id).long()
                cap=240 if task=='smart' else 144
                y=model.generate(input_ids=x,attention_mask=mask,max_new_tokens=cap,use_cache=True,
                                 do_sample=False,pad_token_id=tok.pad_token_id,eos_token_id=248046)
                for r,o in zip(block,y[:,lp:].tolist()):
                    stop=o.index(248046) if 248046 in o else len(o)
                    ans.append(dict(id=r[0],condition=r[2],answer=tok.decode(o[:stop],skip_special_tokens=False),truncated=stop==len(o)))
                if not i or (i//12)%5==4:log(task,version,len(ans),'/',len(items),round(torch.cuda.max_memory_allocated()/2**30,2))
                if time.monotonic()-t>1760:raise RuntimeError('evaluation time budget reached')
        log('finished',task,version,len(ans))
        return ans
    assert all(r[1]==only for r in tests)
    return evaluate(only,'new',tests)
@app.local_entrypoint()
def main():
    import os,json,gzip
    from pathlib import Path
    p=Path(os.environ['EXECROOT'])
    z=tokenize.remote((p/'cues.in.gz').read_bytes())
    assert len(json.loads(gzip.decompress(z)))==96
    f={v:bench.spawn(z,v,'smart') for v in ['cycle3','cycle4']}
    for v,job in f.items():
        out=job.get()
        assert len(out)==96
        (p/(v+'-cues.json')).write_text(json.dumps(out,ensure_ascii=False))
        print(v,len(out))
