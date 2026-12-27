import modal
app=modal.App("whytap-4b-ab5-train-research")
weights=modal.Volume.from_name("whytap-research-local-volume")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

@app.function(image=image,gpu="H100",cpu=(4,8),memory=(24576,65536),volumes={"/weights":weights},
              max_containers=2,retries=0,timeout=2400,startup_timeout=180,scaledown_window=2)
def run(payload:dict,experiment:str,only:str):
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
    assert only=='smart'
    dest=Path('/weights')/(experiment+'-'+only)
    dest.mkdir(exist_ok=False)
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__,peft.__version__)
    import gzip
    inputs={k:dict(train=json.loads(gzip.decompress(payload[k]))) for k in ('smart',)}
    assert set(payload)=={'smart'}
    for task in inputs:
        assert all(idx.startswith(task+'-') for idx,p,y in inputs[task]['train'])
    import hashlib
    assert hashlib.sha256(Path('/weights/cycle3/smart/adapter_model.safetensors').read_bytes()).hexdigest()=='be900c2140880f1fb9c5825d8e60cc7069ddab92c0bfb81ea41ba7f033c951af'
    base=Qwen3_5ForConditionalGeneration.from_pretrained(
        str(root),dtype=torch.bfloat16,device_map={'':'cuda:0'},local_files_only=True,
        use_kernels=False,attn_implementation='sdpa')
    base.config._name_or_path="Qwen/Qwen3.5-4B"
    base.name_or_path="Qwen/Qwen3.5-4B"
    base.requires_grad_(False)
    model=PeftModel.from_pretrained(base,'/weights/cycle3/edit',adapter_name='edit',is_trainable=True)
    model.load_adapter('/weights/cycle3/smart',adapter_name='smart',is_trainable=True)
    for task in ('edit','smart'):
        original=load_file('/weights/cycle3/'+task+'/adapter_model.safetensors')
        params=dict(model.named_parameters())
        assert len(original)==64
        for k,w in original.items():
            n=k.removesuffix('.weight')+'.'+task+'.weight'
            assert torch.equal(params[n].detach().cpu(),w)
        log('loaded',task,len(original))
    def mem():
        return round(torch.cuda.max_memory_allocated()/2**30,2)
    def objective(batch):
        # Left pad prompts and right pad answers. No prompt or pad token contributes to loss.
        lp=max(len(p) for _,p,_ in batch)
        la=max(len(y) for _,_,y in batch)
        xs=[];ms=[];ys=[]
        for _,p,y in batch:
            nl=lp-len(p); nr=la-len(y)
            xs.append([248044]*nl+p+y+[248044]*nr)
            ms.append([0]*nl+[1]*(len(p)+len(y))+[0]*nr)
            ys.append(y+[-100]*nr)
        def T(arr): return torch.tensor(arr,dtype=torch.long,device='cuda')
        scores=model(input_ids=T(xs),attention_mask=T(ms),use_cache=False,
                     logits_to_keep=la+1,return_dict=True).logits[:,:-1].float()
        assert scores.shape[:2]==(len(batch),la)
        return F.cross_entropy(scores.flatten(0,1),T(ys).flatten())
    records={}
    def train(task):
        rng=random.Random(seed)
        model.set_adapter(task)
        model.train()

        if hasattr(base,'disable_input_require_grads') and getattr(base,'_require_grads_hook',None) is not None:
            base.disable_input_require_grads()
        params=[(n,p) for n,p in model.named_parameters() if p.requires_grad]
        assert len(params)==64 and all('self_attn.' in n and f'.{task}.' in n for n,_ in params),[n for n,_ in params][:4]
        trainable=[p for n,p in params]
        log(task,'n_params',sum(p.numel() for p in trainable))
        opt=torch.optim.AdamW(trainable,lr=5e-5,weight_decay=0.01,fused=True)
        samples=inputs[task]['train'].copy()
        rng.shuffle(samples)
        # Bucket by length, shuffle batches. Both tasks start from the same frozen weights.
        samples.sort(key=lambda c:len(c[1])//128)
        batches=[samples[i:i+4] for i in range(0,len(samples),4)]
        rng.shuffle(batches)
        steps=len(batches)
        assert steps==504
        order=hashlib.sha256(json.dumps([[r[0] for r in b] for b in batches]).encode()).hexdigest()
        stats=[]
        for i in range(steps):
            lr=(2e-5 if task=="edit" else 3e-5)*min(1.0,(i+1)/10)*(0.25+0.75*(1+math.cos(math.pi*i/steps))/2)
            opt.param_groups[0]['lr']=lr
            opt.zero_grad(set_to_none=True)
            tot=0.
            block=batches[i]
            mb=2 if max(len(p)+len(y) for _,p,y in block)>1750 else 4
            for j in range(0,len(block),mb):
                sub=block[j:j+mb]
                loss=objective(sub)*sum(len(y) for _,p,y in sub)/sum(len(y) for _,p,y in block)
                loss.backward()
                tot+=float(loss.detach())
            grad=float(torch.nn.utils.clip_grad_norm_(trainable,1.,error_if_nonfinite=True))
            assert math.isfinite(tot) and grad>0
            opt.step()
            stats.append(dict(step=i+1,nll=tot,grad_norm=grad,lr=lr))
            if i+1 in (126,252,378,504):
                path=dest/str(i+1)
                model.peft_config[task].base_model_name_or_path="Qwen/Qwen3.5-4B"
                model.peft_config[task].revision='851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a'
                model.save_pretrained(str(path),selected_adapters=[task],safe_serialization=True,save_embedding_layers=False)
                f=path/task/'adapter_model.safetensors'
                tensors=load_file(str(f))
                assert len(tensors)==64 and all(torch.isfinite(v).all() and v.abs().max()>0 for v in tensors.values())
                del tensors
                digest=hashlib.sha256(f.read_bytes()).hexdigest()
                (path/'smart-train.json').write_text(json.dumps(stats))
                records[str(i+1)]=dict(arm=experiment,step=i+1,order=order,sha=digest,elapsed=time.monotonic()-t)
                (path/'record.json').write_text(json.dumps(records[str(i+1)]))
                weights.commit()
                log(experiment,'checkpoint',i+1,digest)
            if i<2 or (i+1)%20==0 or i+1==steps:
                log(task,i+1,'/',steps,'loss',round(tot,4),'grad',round(grad,5),'peak GiB',mem())
            if time.monotonic()-t>2240:raise RuntimeError('training time budget reached')
    train(only)
    log('done',experiment,mem())
    return records

@app.local_entrypoint()
def main():
    import os,hashlib,json,gzip
    from pathlib import Path
    p=Path(os.environ['EXECROOT'])
    spec=json.loads(Path('train.json').read_text())
    lock=json.loads(Path('plan.json').read_text())
    for f,sha in lock['files'].items(): assert hashlib.sha256(Path(f).read_bytes()).hexdigest()==sha,f
    jobs={}
    data={a:(p/(a+'.tok')).read_bytes() for a in ('A','B')}
    for a,z in data.items(): assert hashlib.sha256(z).hexdigest()==spec[a]
    x,y=[json.loads(gzip.decompress(z)) for z in data.values()]
    assert len(x)==len(y)==2013
    assert all(t[0]==u[0] and t[2]==u[2] and len(t[1])//128==len(u[1])//128 for t,u in zip(x,y))
    assert sum(t!=u for t,u in zip(x,y))==spec['changed']
    for a in data:
        jobs[a]=run.spawn({'smart':data[a]},'ab5r1'+a,'smart')
    for a,j in jobs.items():
        rec=j.get()
        (p/(a+'.records')).write_text(json.dumps(rec))
        print(a,'trained',len(rec))
