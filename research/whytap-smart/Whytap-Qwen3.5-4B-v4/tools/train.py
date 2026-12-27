import modal
app=modal.App("whytap-4b-v4-train-research")
weights=modal.Volume.from_name("whytap-research-local-volume")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

def prepare(payload):
    import gzip, json, hashlib
    from transformers import AutoTokenizer
    from peft import LoraConfig
    from pathlib import Path
    root=Path('/weights/model')
    files=set(json.loads((root/'model.safetensors.index.json').read_text())['weight_map'].values())
    assert len(files)==2 and sum((root/f).stat().st_size for f in files)==9319828096
    for task,sha in [('smart', 'be900c2140880f1fb9c5825d8e60cc7069ddab92c0bfb81ea41ba7f033c951af'), ('edit', '51a937a06c3a973a0cf933d24342acc85227ccff8ada78d0c54b28803f02cc57')]:
        assert hashlib.sha256((Path('/weights/cycle3')/task/'adapter_model.safetensors').read_bytes()).hexdigest()==sha
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    stop=tok.convert_tokens_to_ids("<|im_end|>")
    assert stop==248046 and tok.pad_token_id==248044

    def prompt(r):
        p=tok.apply_chat_template(r['messages'],tokenize=True,add_generation_prompt=True,enable_thinking=False,return_dict=False)
        if hasattr(p,'tolist'):p=p.tolist()
        assert p[-4:]==[248068,271,248069,271] and len(p)<4040
        return p
    inputs={}
    ids=set()
    for task in ('smart','edit'):
        rows=[]
        for r in json.loads(gzip.decompress(payload[task])):
            assert r['split']=='train' and r['id'].startswith(task+'-') and r['id'] not in ids
            ids.add(r['id'])
            p=prompt(r); a=tok.encode(r['target'],add_special_tokens=False)
            assert tok.decode(a)==r['target'] and len(a)>0 and len(a)<460 and stop not in a
            assert len(a)+len(p)<4300
            rows.append((r['id'],p,a+[stop]))
        assert len(rows)=={'smart':2013,'edit':2665}[task]
        inputs[task]=dict(train=rows)
        print('checked',task,len(rows),'max',max(len(p)+len(a) for _,p,a in rows),max(len(a) for _,p,a in rows),flush=True)
    return inputs,tok,[]
@app.function(image=image,cpu=(3,6),memory=(8192,32768),volumes={"/weights":weights},max_containers=1,retries=0,timeout=900,scaledown_window=2)
def verify(payload):
    import transformers,peft,torch,hashlib
    from transformers import Qwen3_5ForConditionalGeneration
    from safetensors.torch import load_file
    inputs,tok,tests=prepare(payload)
    for task in inputs:
        z=load_file('/weights/cycle3/'+task+'/adapter_model.safetensors')
        assert len(z)==64 and all(torch.isfinite(v).all() for v in z.values())
    print('versions',torch.__version__,transformers.__version__,peft.__version__)
    import gzip,json
    return {k:gzip.compress(json.dumps(inputs[k]['train'],separators=(',',':')).encode(),mtime=0) for k in inputs}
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
    assert only in ('smart','edit')
    dest=Path('/weights')/(experiment+'-'+only)
    dest.mkdir(exist_ok=False)
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__,peft.__version__)
    import gzip
    inputs={k:dict(train=json.loads(gzip.decompress(payload[k]))) for k in ('smart','edit')}
    assert set(payload)=={'smart','edit'}
    for task in inputs:
        assert all(idx.startswith(task+'-') for idx,p,y in inputs[task]['train'])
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
            if i<2 or (i+1)%20==0 or i+1==steps:
                log(task,i+1,'/',steps,'loss',round(tot,4),'grad',round(grad,5),'peak GiB',mem())
            if time.monotonic()-t>2240:raise RuntimeError('training time budget reached')
        opt.zero_grad(set_to_none=True)

        model.peft_config[task].base_model_name_or_path="Qwen/Qwen3.5-4B"
        model.peft_config[task].revision='851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a'
        model.save_pretrained(str(dest),selected_adapters=[task],safe_serialization=True,save_embedding_layers=False)
        state=load_file(str(dest/task/'adapter_model.safetensors'))
        assert len(state)==64
        assert all(torch.isfinite(v).all() and v.abs().max()>0 for v in state.values())
        (dest/(task+'-train.json')).write_text(json.dumps(stats))
        del state
        weights.commit()
        log('saved',task)
    for task in (only,):
        train(task)
        gc.collect()
        torch.cuda.empty_cache()
    log('done',mem())
    return round(time.monotonic()-t,1)

@app.local_entrypoint()
def main(phase:str='check',experiment:str='cycle4'):
    import re,hashlib,json
    from pathlib import Path
    assert phase in ('check','run') and re.fullmatch(r'cycle4[a-z]*',experiment)
    import os
    root=Path(os.environ['EXECROOT'])
    payload={k:(root/(k+'.gz')).read_bytes() for k in ('smart','edit')}
    sig=hashlib.sha256(b''.join(payload.values())+Path(__file__).read_bytes()).hexdigest()
    if phase=='check':
        tokens=verify.remote(payload)
        for k,b in tokens.items():
            (root/(k+'.tok')).write_bytes(b)
        sig+=':'+hashlib.sha256(tokens['smart']+tokens['edit']).hexdigest()
        print('train inputs only',list(tokens))
        (root/'preflight.ok').write_text(sig)
        return
    payload={k:(root/(k+'.tok')).read_bytes() for k in ('smart','edit')}
    sig+=':'+hashlib.sha256(payload['smart']+payload['edit']).hexdigest()
    assert sig==(root/'preflight.ok').read_text()
    jobs={k:run.spawn(payload,experiment,k) for k in ('smart','edit')}
    for k,j in jobs.items():print(k,'elapsed',j.get())
