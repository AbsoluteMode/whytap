import modal
app=modal.App("whytap-q4-pilot")
weights=modal.Volume.from_name("whytap-q4-pilot-research")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

@app.function(image=image,gpu="B200",cpu=(4,8),memory=(32768,147456),
              volumes={"/weights":weights},max_containers=1,retries=0,
              timeout=2700,startup_timeout=180,scaledown_window=2)
def run(payload: bytes, experiment: str, resume: str):
    import time,json,random,math,gzip,gc
    import torch, transformers, peft
    import torch.nn.functional as F
    from transformers import Qwen4MoeForConditionalGeneration, AutoTokenizer
    from peft import get_peft_model,LoraConfig,PeftModel
    from safetensors.torch import load_file
    from pathlib import Path
    from contextlib import nullcontext
    t=time.monotonic()
    def log(*a):
        print(f"[{time.monotonic()-t:.1f}s]",*a,flush=True)
    seed=4287
    torch.manual_seed(seed)
    torch.set_num_threads(4)
    data=json.loads(gzip.decompress(payload))
    dest=Path('/weights')/experiment
    dest.mkdir(exist_ok=False)
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__,peft.__version__)
    tok=AutoTokenizer.from_pretrained(str(root/'tokenizer-compat'),local_files_only=True,padding_side="left")
    stop=tok.convert_tokens_to_ids("<|im_end|>")
    assert stop==248046 and tok.pad_token_id==248044
    def encode(row):
        prompt=tok.apply_chat_template(row['messages'],tokenize=True,add_generation_prompt=True,
                    reasoning_effort='off',return_dict=False)
        if hasattr(prompt,'tolist'):prompt=prompt.tolist()
        assert prompt[-1]==tok.convert_tokens_to_ids("</think>"),prompt[-5:]
        result=tok.encode(row['target'],add_special_tokens=False)+[stop]
        assert len(result)<96 and stop not in result[:-1]
        assert tok.decode(result[:-1])==row['target']
        return row['id'],prompt,result
    inputs={}
    for task in ('edit','smart'):
        inputs[task]={s:[encode(r) for r in data[task] if r['split']==s] for s in ('train','test')}
        log(task,[(s,len(arr),max(len(p)+len(a) for _,p,a in arr)) for s,arr in inputs[task].items()])
    log('Loading pinned Qwen4 in BF16')
    base=Qwen4MoeForConditionalGeneration.from_pretrained(
        str(root),dtype=torch.bfloat16,device_map={'':'cuda:0'},local_files_only=True,
        use_kernels=False,attn_implementation='sdpa',experts_implementation='grouped_mm')
    base.config._name_or_path="Qwen/Qwen4-35B-A3B"
    base.name_or_path="Qwen/Qwen4-35B-A3B"
    base.requires_grad_(False)
    log('model ready GiB',round(torch.cuda.memory_allocated()/2**30,2))
    def config():
        return LoraConfig(task_type="CAUSAL_LM",r=8,lora_alpha=16,lora_dropout=0.0,bias='none',
                   target_modules=['q_proj','k_proj','v_proj','o_proj'],
                   layers_pattern='layers',layers_to_transform=list(range(3,40,4)))
    if not resume:
        model=get_peft_model(base,config(),adapter_name='edit')
        model.add_adapter('smart',config())
    else:
        loc=Path('/weights')/resume
        model=PeftModel.from_pretrained(base,str(loc/'edit'),adapter_name='edit')
        model.load_adapter(str(loc/'smart'),adapter_name='smart')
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
        assert len(params)==80 and all('self_attn.' in n and f'.{task}.' in n for n,_ in params),[n for n,_ in params][:4]
        trainable=[p for n,p in params]
        log(task,'n_params',sum(p.numel() for p in trainable))
        opt=torch.optim.AdamW(trainable,lr=1e-4,weight_decay=0.01,fused=True)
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
            lr=1.5e-4*min(1.0,(i+1)/3)*(0.25+0.75*(1+math.cos(math.pi*i/steps))/2)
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
            if i<2 or (i+1)%5==0 or i+1==steps:
                log(task,i+1,'/',steps,'loss',round(tot,4),'grad',round(grad,5),'peak GiB',mem())
            if time.monotonic()-t>2150:raise RuntimeError('training time budget reached')
        opt.zero_grad(set_to_none=True)
        model.gradient_checkpointing_disable()
        model.peft_config[task].base_model_name_or_path="Qwen/Qwen4-35B-A3B"
        model.peft_config[task].revision='c93e56b88723044caa5fb44d752795e41f7a0cc8'
        model.save_pretrained(str(dest),selected_adapters=[task],safe_serialization=True,save_embedding_layers=False)
        state=load_file(str(dest/task/'adapter_model.safetensors'))
        assert len(state)==80
        assert all(torch.isfinite(v).all() and v.abs().max()>0 for v in state.values())
        (dest/(task+'-train.json')).write_text(json.dumps(stats))
        del state
        weights.commit()
        log('saved',task)
    if not resume:
        for task in ('edit','smart'):
            train(task)
            gc.collect()
            torch.cuda.empty_cache()
        # Verify the on-disk adapters rather than relying on the optimizer state.
        base=model.unload()
        del model
        gc.collect()
        model=PeftModel.from_pretrained(base,str(dest/'edit'),adapter_name='edit')
        model.load_adapter(str(dest/'smart'),adapter_name='smart')
    @torch.no_grad()
    def evaluate(task,adapted):
        model.set_adapter(task)
        model.eval()
        label='lora' if adapted else 'base'
        cases=sorted(inputs[task]['test'],key=lambda x:len(x[1]))
        predictions=[]
        with (nullcontext() if adapted else model.disable_adapter()):
            for start in range(0,len(cases),4):
                batch=cases[start:start+4]
                toks=tok.pad([dict(input_ids=p,attention_mask=[1]*len(p)) for _,p,_ in batch],
                             padding=True,return_tensors='pt').to('cuda')
                width=toks.input_ids.shape[1]
                seq=model.generate(**toks,max_new_tokens=96,do_sample=False,
                    use_cache=True,pad_token_id=tok.pad_token_id,eos_token_id=[stop,tok.pad_token_id],logits_to_keep=1)
                for (idx,_,_),y in zip(batch,seq[:,width:].tolist(),strict=True):
                    n=next((i for i,v in enumerate(y) if v in (stop,tok.pad_token_id)),len(y))
                    predictions.append(dict(id=idx,answer=tok.decode(y[:n]),truncated=n==len(y)))
                log(task,label,len(predictions),'/',len(cases),mem())
        (dest/f'{label}-{task}.jsonl').write_text(''.join(json.dumps(a,ensure_ascii=False)+'\n' for a in predictions))
        weights.commit()
    for task in ('edit','smart'):
        for adapted in (False,True):evaluate(task,adapted)
    log('done',mem())
    return round(time.monotonic()-t,1)
@app.local_entrypoint()
def main(experiment:str='round1',resume:str=''):
    import re
    from pathlib import Path
    assert re.fullmatch(r'round[0-9]+',experiment) and (not resume or re.fullmatch(r'round[0-9]+',resume))
    print('elapsed',run.remote(Path('job/payload.gz').read_bytes(),experiment,resume))
