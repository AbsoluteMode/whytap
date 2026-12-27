"""Convert attention LoRA from PEFT to mlx-lm adapter format, preserving alpha/r."""
import json,re,hashlib,sys,math,gc
from pathlib import Path
import numpy as np
from safetensors.numpy import load_file,save_file
from mlx_lm import load
import mlx.core as mx
from mlx.utils import tree_flatten

def convert(src,dest,model_dir):
    cfg=json.loads((src/'adapter_config.json').read_text())
    assert cfg['base_model_name_or_path']=='Qwen/Qwen3.5-4B' and cfg['peft_type']=='LORA'
    assert cfg['revision']=='851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a'
    assert not cfg.get('use_dora') and not cfg.get('use_rslora') and cfg['bias']=='none'
    assert cfg['r']==16 and cfg['lora_alpha']==32
    assert set(cfg['target_modules'])=={'q_proj','k_proj','v_proj','o_proj'}
    stats=json.loads((src.parent/(src.name+'-train.json')).read_text())
    assert len(stats)=={'edit':48,'smart':96}[src.name] and all(math.isfinite(x['nll']) and x['grad_norm']>0 and math.isfinite(x['grad_norm']) for x in stats)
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
    model,tok=load(str(model_dir),adapter_path=str(dest))
    flat=dict(tree_flatten(model.parameters()))
    assert set(result)=={k for k in flat if k.endswith(('.lora_a','.lora_b'))}
    for k,v in result.items():np.testing.assert_array_equal(v,np.array(flat[k]))
    # Verify a real MLX low-rank residual against independent PEFT matrix products.
    worst=0.
    for i in range(3,32,4):
        for v in 'qkvo':
            linear=getattr(model.layers[i].self_attn,v+'_proj')
            assert linear.scale==scale
            key,=[k for k in state if k.endswith(f'.layers.{i}.self_attn.{v}_proj.lora_A.weight')]
            a=state[key]
            b=state[key.replace('lora_A','lora_B')]
            x=np.sin(np.arange(a.shape[1],dtype=np.float32)*.011)[None,:]
            ref=((x@a.T)@b.T)*scale
            got=np.array((mx.array(x)@linear.lora_a@linear.lora_b)*linear.scale)
            err=np.max(abs(got-ref))
            assert err<1.e-4
            worst=max(worst,float(err))
    del model,tok
    gc.collect()
    mx.clear_cache()
    return dict(tool=src.name,parameters=3145728,layers=8,projections=32,steps=len(stats),
        loss_first20=sum(x['nll'] for x in stats[:20])/20,loss_last20=sum(x['nll'] for x in stats[-20:])/20,
        sha256=hashlib.sha256(path.read_bytes()).hexdigest(),bytes=path.stat().st_size,max_abs_error=worst)
if __name__=='__main__':
    src,dest,model_dir=map(Path,sys.argv[1:4])
    result=[convert(src/task,dest/task,model_dir) for task in sys.argv[4:] or ('edit','smart')]
    print(json.dumps(result,indent=2))
