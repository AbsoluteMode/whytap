import modal
app=modal.App("whytap-q35-continuation")
weights=modal.Volume.from_name("whytap-q35-repair-research")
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
    for task,sha in [('smart','1d1b2deb3d6a3db0020f5deed246a8decc5a00fff43abf48b493eef4f3d17f83'),('edit','f9d086a15a794d95836a823e7d649fea67a492dba3316f84618132039dbd3920')]:
        assert hashlib.sha256((Path('/weights/initial')/task/'adapter_model.safetensors').read_bytes()).hexdigest()==sha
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
        assert len(rows)==len(set(idx for idx,_,_ in rows))=={'edit':192,'smart':384}[task]
        inputs[task]=dict(train=rows)
        print(task,len(rows),max(len(p)+len(a) for _,p,a in rows),max(len(a) for _,p,a in rows),
              sum(len(p)+len(a) for _,p,a in rows),flush=True)
    return inputs,tok

def config():
    from peft import LoraConfig
    return LoraConfig(task_type="CAUSAL_LM",r=16,lora_alpha=32,lora_dropout=0.0,bias='none',
                   target_modules=['q_proj','k_proj','v_proj','o_proj'],
                   layers_pattern='layers',layers_to_transform=list(range(3,32,4)))
@app.function(image=image,gpu="H100",cpu=(4,8),memory=(24576,65536),volumes={"/weights":weights},
              max_containers=1,retries=0,timeout=2100,startup_timeout=180,scaledown_window=2)
def run(payload:bytes,experiment:str):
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
    dest=Path('/weights')/experiment
    dest.mkdir(exist_ok=False)
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__,peft.__version__)
    inputs,tok=prepare(payload)
    base=Qwen3_5ForConditionalGeneration.from_pretrained(
        str(root),dtype=torch.bfloat16,device_map={'':'cuda:0'},local_files_only=True,
        use_kernels=False,attn_implementation='sdpa')
    base.config._name_or_path="Qwen/Qwen3.5-4B"
    base.name_or_path="Qwen/Qwen3.5-4B"
    base.requires_grad_(False)
    model=PeftModel.from_pretrained(base,'/weights/initial/edit',adapter_name='edit',is_trainable=True)
    model.load_adapter('/weights/initial/smart',adapter_name='smart',is_trainable=True)
    for task in ('edit','smart'):
        original=load_file('/weights/initial/'+task+'/adapter_model.safetensors')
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
            xs.append([tok.pad_token_id]*nl+p+y+[tok.pad_token_id]*nr)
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
        model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant":False})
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
        batches=[samples[i:i+2] for i in range(0,len(samples),2)]
        rng.shuffle(batches)
        steps=len(batches)//2
        assert steps*4==len(samples)
        stats=[]
        for i in range(steps):
            lr=6.0e-5*min(1.0,(i+1)/5)*(0.25+0.75*(1+math.cos(math.pi*i/steps))/2)
            opt.param_groups[0]['lr']=lr
            opt.zero_grad(set_to_none=True)
            tot=0.
            for j in (2*i,2*i+1):
                loss=objective(batches[j])/2
                loss.backward()
                tot+=float(loss.detach())
            grad=float(torch.nn.utils.clip_grad_norm_(trainable,1.,error_if_nonfinite=True))
            assert math.isfinite(tot) and grad>0
            opt.step()
            stats.append(dict(step=i+1,nll=tot,grad_norm=grad,lr=lr))
            if i<2 or (i+1)%20==0 or i+1==steps:
                log(task,i+1,'/',steps,'loss',round(tot,4),'grad',round(grad,5),'peak GiB',mem())
            if time.monotonic()-t>1850:raise RuntimeError('training time budget reached')
        opt.zero_grad(set_to_none=True)
        model.gradient_checkpointing_disable()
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
    for task in ('edit','smart'):
        train(task)
        gc.collect()
        torch.cuda.empty_cache()
    log('done',mem())
    return round(time.monotonic()-t,1)
@app.local_entrypoint()
def main(experiment:str='round6'):
    import re,hashlib
    from pathlib import Path
    assert re.fullmatch(r'round[0-9]+',experiment)
    payload=Path('extra.gz').read_bytes()
    assert hashlib.sha256(payload+Path('job/train_more.py').read_bytes()).hexdigest()==Path('extra.ok').read_text().strip()
    print('elapsed',run.remote(payload,experiment))
