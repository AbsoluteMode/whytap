"""Convert attention LoRA from PEFT to mlx-lm adapter format, preserving alpha/r."""
import os,json,re,hashlib,sys,math,gc
from pathlib import Path
import numpy as np
from safetensors.numpy import load_file,save_file

def convert(src,dest):
    cfg=json.loads((src/'adapter_config.json').read_text())
    assert cfg['base_model_name_or_path']=='Qwen/Qwen3.5-4B' and cfg['peft_type']=='LORA'
    assert cfg['revision']=='851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a'
    assert not cfg.get('use_dora') and not cfg.get('use_rslora') and cfg['bias']=='none'
    assert cfg['r']==16 and cfg['lora_alpha']==32
    assert set(cfg['target_modules'])=={'q_proj','k_proj','v_proj','o_proj'}
    stats=json.loads((src.parent/(src.name+'-train.json')).read_text())
    assert len(stats)=={'edit':667,'smart':504}[src.name] and all(math.isfinite(x['nll']) and x['grad_norm']>0 and math.isfinite(x['grad_norm']) for x in stats)
    scale=cfg['lora_alpha']/cfg['r']
    result={}
    state=load_file(src/'adapter_model.safetensors')
    want={(i,v,ab) for i in range(3,32,4) for v in 'qkvo' for ab in 'AB'}
    for k,v in state.items():
        m=re.fullmatch(r'(?:base_model\.)?(?:model\.)*language_model(?:\.model)?\.layers\.(\d+)\.self_attn\.([qkvo])_proj\.lora_([AB])\.weight',k)
        if not m:raise ValueError(k)
        i,name,ab=m.groups()
        want.remove((int(i),name,ab))
        assert np.isfinite(v).all() and np.any(v) and v.dtype==np.float32
        result[f'language_model.model.layers.{i}.self_attn.{name}_proj.lora_{ab.lower()}']=np.ascontiguousarray(v.T)
    assert not want and sum(x.size for x in result.values())==3145728
    dest.mkdir(parents=True,exist_ok=True)
    spec={'fine_tune_type':'lora','num_layers':32,'model':'mlx-community/Qwen3.5-4B-4bit',
          'lora_parameters':dict(rank=16,scale=scale,dropout=0.0,keys=['self_attn.'+v+'_proj' for v in 'qkvo'])}
    (dest/'adapter_config.json').write_text(json.dumps(spec,indent=2)+'\n')
    path=dest/'adapters.safetensors'
    save_file(result,str(path))

    # Check every tensor only. No base model or local inference.
    back=load_file(path)
    assert set(back)==set(result)
    assert all(np.array_equal(back[k],a) for k,a in result.items())
    assert len(back)==64 and all(t.ndim==2 and 16 in t.shape for t in back.values())
    original=load_file(Path(os.environ['PRIOR'])/src.name/'peft'/'adapter_model.safetensors')
    # Check that MLX and PEFT represent the same increments on small probe vectors.
    rng=np.random.default_rng(442)
    maximum=0.
    for k,v in state.items():
        if '.lora_A.' not in k:continue
        w=state[k.replace('.lora_A.','.lora_B.')]
        i,name,_=re.fullmatch(r'(?:base_model\.)?(?:model\.)*language_model(?:\.model)?\.layers\.(\d+)\.self_attn\.([qkvo])_proj\.lora_([AB])\.weight',k).groups()
        stem=f'language_model.model.layers.{i}.self_attn.{name}_proj.lora_'
        x=rng.normal(size=(2,v.shape[1])).astype(np.float64)
        peft=(w.astype(np.float64)@(v.astype(np.float64)@x.T)).T*scale
        mlx=x@back[stem+'a'].astype(np.float64)@back[stem+'b'].astype(np.float64)*spec['lora_parameters']['scale']
        maximum=max(maximum,float(np.max(np.abs(peft-mlx))))
        assert np.allclose(peft,mlx,atol=1e-10,rtol=1e-9)
    changed=sum(not np.array_equal(v,original[k]) for k,v in state.items())
    assert changed==len(original)==64
    last=len(stats)//5
    info=dict(tool=src.name,deltaCheckMaxError=maximum,peftSHA256=hashlib.sha256((src/'adapter_model.safetensors').read_bytes()).hexdigest(),steps=len(stats),changed=changed,peakGradient=max(i['grad_norm'] for i in stats),earlyLoss=float(np.mean([i['nll'] for i in stats[:last]])),lateLoss=float(np.mean([i['nll'] for i in stats[-last:]])),rank=16,scale=scale,trainable=3145728,bytes=path.stat().st_size,sha256=hashlib.sha256(path.read_bytes()).hexdigest())
    print(src.name,info)
    return info
if __name__=='__main__':
    base=Path(sys.argv[1])
    out={}
    for task in ('smart','edit'):
        out[task]=convert(base/task,Path(os.environ['OUTPUT'])/task/'mlx')
    (Path(os.environ['OUTPUT'])/'results/conversion.json').write_text(json.dumps(out,indent=2))
