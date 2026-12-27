import modal
app=modal.App("whytap-4b-ru7-eval-research")
weights=modal.Volume.from_name("whytap-research-local-volume")
image=(modal.Image.debian_slim(python_version="3.12")
    .uv_pip_install("torch==2.12.1","transformers==5.27.1","peft==0.22.0","accelerate>=1.12","tiktoken","flash-linear-attention==0.6.2")
    .env({"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1","TOKENIZERS_PARALLELISM":"false","PYTORCH_ALLOC_CONF":"expandable_segments:True","HF_HUB_DISABLE_PROGRESS_BARS":"1","OMP_NUM_THREADS":"4"}))

@app.function(image=image,gpu="L4",cpu=(2,4),memory=(12288,32768),volumes={"/weights":weights},
              max_containers=10,retries=0,timeout=1000,startup_timeout=180,scaledown_window=2)
def bench(payload:bytes,experiment:str,group:str,warmup:bytes):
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
    assert experiment in ('R','C','T','paired')
    arms=list('RCT') if experiment=='paired' else [experiment]
    info={}
    root=Path('/weights/model')
    log(torch.cuda.get_device_name(),torch.__version__,transformers.__version__,peft.__version__)
    import gzip,hashlib
    from transformers import AutoTokenizer
    tok=AutoTokenizer.from_pretrained(str(root),local_files_only=True,padding_side="left")
    tests=json.loads(gzip.decompress(payload))
    base=Qwen3_5ForConditionalGeneration.from_pretrained(
        str(root),dtype=torch.bfloat16,device_map={'':'cuda:0'},local_files_only=True,
        use_kernels=False,attn_implementation='sdpa')
    base.config._name_or_path="Qwen/Qwen3.5-4B"
    base.name_or_path="Qwen/Qwen3.5-4B"
    base.requires_grad_(False)
    model=None
    for v in arms:
        folder='ab5r1A' if v=='R' else 'ru7r1'+v
        dest=Path('/weights')/(folder+'-smart')/('252' if v=='R' else '64')
        if not dest.exists():weights.reload()
        record=json.loads((dest/'record.json').read_text())
        assert record['step']==(252 if v=='R' else 64) and record['arm']==folder
        assert record['sha']==hashlib.sha256((dest/'smart/adapter_model.safetensors').read_bytes()).hexdigest()
        assert record['order']==('141a8147691b818dd8d5934934a7bd773409d73a02abea5eb96f50089968dd23' if v=='R' else '95fec49733cc26d9f3a872439b04947e204405f721ad92fe2ebfef34f06ccab7')
        if v=='R':assert record['sha']=='bceee6101d973c641296f659f325b7c5bbabeccd10e7e9ce8f3d209e778ac9b6'
        info[v]=record
        if model is None:model=PeftModel.from_pretrained(base,str(dest/'smart'),adapter_name='arm'+v,is_trainable=False)
        else:model.load_adapter(str(dest/'smart'),adapter_name='arm'+v,is_trainable=False)
    def forward(rows,v,timed=False):
        model.set_adapter('arm'+v)
        model.eval()
        prompts=[r[1] for r in rows]
        lp=max(map(len,prompts))
        x=torch.tensor([[tok.pad_token_id]*(lp-len(p))+p for p in prompts],device='cuda')
        mask=x.ne(tok.pad_token_id).long()
        if timed:torch.cuda.synchronize()
        started=time.perf_counter_ns()
        y=model.generate(input_ids=x,attention_mask=mask,max_new_tokens=240,use_cache=True,
                         do_sample=False,pad_token_id=tok.pad_token_id,eos_token_id=248046)
        if timed:torch.cuda.synchronize()
        elapsed=(time.perf_counter_ns()-started)/1e6
        results=[]
        for r,o,p in zip(rows,y[:,lp:].tolist(),prompts):
            end=o.index(248046) if 248046 in o else len(o)
            results.append(dict(id=r[0],arm=v,answer=tok.decode(o[:end],skip_special_tokens=False),truncated=end==len(o),inputN=len(p),outputN=end,ms=elapsed if timed else None))
        return results
    result=[]
    with torch.inference_mode():
        if experiment=='paired':
            warm=json.loads(gzip.decompress(warmup))
            for v in 'RCTTCR':forward([warm],v,True)
            log('warm',group,len(tests))
            for j,r in enumerate(tests):
                # Same GPU for three modes on each prompt. Reverse order on second repetition.
                for rep in [0,1]:
                    order=('RCT','CTR','TRC')[(j+int(group[-1]))%3][::(-1 if rep else 1)]
                    for k,v in enumerate(order):
                        ans=forward([r],v,True)[0]
                        result.append(dict(ans,rep=rep,place=k))
                log(group,j+1,'/',len(tests))
        else:
            for j in range(0,len(tests),12):
                result.extend(forward(tests[j:j+12],experiment))
                if not j or j%60==48:log(group,experiment,len(result),'/',len(tests))
    log('done',group,experiment,len(result))
    return json.loads(json.dumps(dict(records=info,answers=result,gpu=torch.cuda.get_device_name(),precision='BF16',torch=torch.__version__,transformers=transformers.__version__,peft=peft.__version__)))
@app.local_entrypoint()
def main():
    from pathlib import Path
    import os,json,gzip,hashlib
    root=Path(os.environ['EXECROOT'])
    spec=json.loads(Path('plan.json').read_text())
    for f,h in spec['files'].items():assert hashlib.sha256(Path(f).read_bytes()).hexdigest()==h,f
    locked=json.loads((root/'eval.json').read_text())
    def data(group):
        f=(root/(group+'.tok')).read_bytes()
        assert hashlib.sha256(f).hexdigest()==locked[group]
        return f
    jobs=[]
    for group,phase in [('mixed',v) for v in 'RCT']+[('speed'+str(t),'paired') for t in range(4)]+[('short',v) for v in 'RCT']:
        path=root/(phase+'-'+group+'.json')
        if path.exists():continue
        items=data(group)
        jobs.append((path,items,phase,bench.spawn(items,phase,group,data('warm') if phase=='paired' else b'')))
    for path,items,phase,job in jobs:
        r=job.get()
        want={row[0] for row in json.loads(gzip.decompress(items))}
        assert {o['id'] for o in r['answers']}==want
        assert len(r['answers'])==len(want)*(6 if phase=='paired' else 1)
        tmp=path.with_suffix('.tmp')
        tmp.write_text(json.dumps(r,ensure_ascii=False));tmp.replace(path)
        print('received',path.stem,len(r['answers']))
