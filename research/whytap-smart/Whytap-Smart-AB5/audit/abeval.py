import modal
app=modal.App("whytap-4b-ab5-eval-research")
weights=modal.Volume.from_name("whytap-research-local-volume")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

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
    arm,step=experiment.split('-')
    dest=Path('/weights')/('ab5r1'+arm+'-smart')/step
    assert arm in ('A','B') and step in ('126','252','378','504') and only=='smart'
    if not dest.exists():weights.reload()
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
    record=json.loads((dest/'record.json').read_text())
    assert record['step']==int(step) and record['arm']=='ab5r1'+arm
    assert record['sha']==hashlib.sha256((dest/only/'adapter_model.safetensors').read_bytes()).hexdigest()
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
    return dict(record=record,answers=evaluate(only,'new',tests))
@app.local_entrypoint()
def main(step:int,split:str='dev'):
    import hashlib,json,os,gzip
    from pathlib import Path
    p=Path(os.environ['EXECROOT'])
    spec=json.loads(Path('plan.json').read_text())
    for f,h in spec['files'].items():assert hashlib.sha256(Path(f).read_bytes()).hexdigest()==h
    assert step in spec['steps']
    assert split in ('dev','final')
    if split=='final':
        decision=json.loads(Path("choice.json").read_text())
        assert decision['chosen']==step and decision['plan']==hashlib.sha256(Path('plan.json').read_bytes()).hexdigest()
    jobs=[]
    for group in (['dev'] if split=='dev' else ['test','long','archive']):
        f=p/(group+'.tok')
        data=f.read_bytes()
        assert hashlib.sha256(data).hexdigest()==json.loads((p/'eval.json').read_text())[group]
        if group!='archive':assert hashlib.sha256(data).hexdigest()==json.loads(Path('inputs.json').read_text())[group]
        items=json.loads(gzip.decompress(data))
        assert len(items)==dict(test=180,dev=108,long=32,archive=83)[group]
        for arm in ('A','B'):
            key=arm+'-'+str(step)
            out=p/(key+'-'+group+'.json')
            if not out.exists():
                jobs.append((out,items,bench.spawn(data,key,'smart')))
    for out,items,job in jobs:
        r=job.get()
        assert [(d['id'],d['condition']) for d in r['answers']]==[(x[0],x[2]) for x in items]
        tmp=out.with_suffix('.tmp')
        tmp.write_text(json.dumps(r,ensure_ascii=False));tmp.replace(out)
        print('finished',out.stem,len(r['answers']))
