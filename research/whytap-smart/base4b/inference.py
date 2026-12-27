import modal
app=modal.App("whytap-4b-editor-research")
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
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    def prompt(r):
        p=tok.apply_chat_template(r['messages'],tokenize=True,add_generation_prompt=True,enable_thinking=False,return_dict=False)
        if hasattr(p,'tolist'):p=p.tolist()
        assert p[-4:]==[248068,271,248069,271]
        return p
    weightfiles=set(json.loads((root/"model.safetensors.index.json").read_text())["weight_map"].values())
    assert len(weightfiles)==2 and sum((root/f).stat().st_size for f in weightfiles)==9319828096
    tests=[(r['id'],r['task'],r['cap'],prompt(r)) for r in json.loads(gzip.decompress(payload))]
    assert len(tests)==len({(r[0],r[2]) for r in tests})<=3600
    assert max(len(p) for _,_,_,p in tests)<5500
    assert not any(tok.pad_token_id in p for _,_,_,p in tests)
    print('inference inputs',len(tests),'maximum',max(len(p) for _,_,_,p in tests),flush=True)
    return gzip.compress(json.dumps(tests,separators=(',',':')).encode(),mtime=0)
@app.function(image=image,gpu="L4",cpu=(2,4),memory=(12288,32768),volumes={"/weights":weights},
              max_containers=1,retries=0,timeout=1800,startup_timeout=180,scaledown_window=2)
def bench(payload:bytes,batch:int):
    import time,json,random,math,gc
    import torch, transformers
    from transformers import Qwen3_5ForConditionalGeneration


    from pathlib import Path
    t=time.monotonic()
    def log(*a):print(f"[{time.monotonic()-t:.1f}s]",*a,flush=True)
    seed=4287
    torch.manual_seed(seed)
    torch.set_num_threads(4)
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__)
    import gzip
    from transformers import AutoTokenizer
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    tests=json.loads(gzip.decompress(payload))
    base=Qwen3_5ForConditionalGeneration.from_pretrained(
        str(root),dtype=torch.bfloat16,device_map={'':'cuda:0'},local_files_only=True,
        use_kernels=False,attn_implementation='sdpa')
    base.config._name_or_path="Qwen/Qwen3.5-4B"
    base.name_or_path="Qwen/Qwen3.5-4B"
    base.requires_grad_(False)


    assert not getattr(base,"peft_config",None)
    base.eval()
    tests.sort(key=lambda r:(r[1],r[2],len(r[-1])))
    ans=[]
    with torch.inference_mode():
        for i in range(0,len(tests),batch):
            block=tests[i:i+batch]
            length=max(len(p) for _,_,_,p in block)
            x=torch.tensor([[tok.pad_token_id]*(length-len(p))+p for _,_,_,p in block],device="cuda")
            cap=max(r[2] for r in block)
            mask=x.ne(tok.pad_token_id).long()
            ids=base.generate(input_ids=x,attention_mask=mask,max_new_tokens=cap,use_cache=True,do_sample=False,pad_token_id=tok.pad_token_id,eos_token_id=248046)
            for (k,_,_,p),o in zip(block,ids[:,length:].tolist()):
                end=o.index(248046) if 248046 in o else len(o)
                ans.append([k,tok.decode(o[:end],skip_special_tokens=False),len(p),end,end==len(o)])
            if (i//batch)%5==0 or len(ans)==len(tests):
                log(len(ans),'/',len(tests),round(torch.cuda.max_memory_allocated()/2**30,2),'GiB')
            if time.monotonic()-t>1630:raise RuntimeError('time limit')
    return gzip.compress(json.dumps(ans,ensure_ascii=False).encode(),mtime=0)

@app.local_entrypoint()
def main(job:str,phase:str="check",batch:int=16):
    import os,hashlib,gzip,json
    from pathlib import Path
    folder=Path(os.environ['BENCH_DIR'])
    data=(folder/(job+'.in.gz')).read_bytes()
    sig=hashlib.sha256(data+Path(__file__).read_bytes()).hexdigest()
    dest=folder/(job+'.out.gz')
    assert not dest.exists()
    tok=folder/(job+'.tokens.gz')
    seal=folder/(job+'.seal')
    if phase=='check':
        t=tokenize.remote(data)
        tok.write_bytes(t)
        seal.write_text(sig+hashlib.sha256(t).hexdigest())
    else:
        assert phase=='run' and 1<=batch<=24
        t=tok.read_bytes()
        assert sig+hashlib.sha256(t).hexdigest()==seal.read_text()
        result=bench.remote(t,batch)
        assert len(json.loads(gzip.decompress(result)))==len(json.loads(gzip.decompress(data)))
        dest.write_bytes(result)
        print("saved",job)
