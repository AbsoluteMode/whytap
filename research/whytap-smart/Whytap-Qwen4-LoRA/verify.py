"""Verify the contents and numerical effect of both rank-8 PEFT adapters."""
from pathlib import Path
import math, json, hashlib, subprocess, sys, tempfile
import numpy as np
from safetensors.numpy import load_file

def verify(directory,probe):
    cfg=json.loads((directory/'adapter_config.json').read_text())
    path=directory/'adapter_model.safetensors'
    assert cfg['base_model_name_or_path']=='Qwen/Qwen4-35B-A3B'
    assert cfg['peft_type']=='LORA' and cfg['r']==8 and cfg['lora_alpha']==16
    assert cfg['bias']=='none' and not cfg.get('use_dora') and not cfg.get('use_rslora')
    assert set(cfg['target_modules'])=={'q_proj','k_proj','v_proj','o_proj'}
    assert cfg['layers_to_transform']==list(range(3,40,4))
    state=load_file(path)
    assert len(state)==80
    assert all(np.isfinite(a).all() and np.any(a) for a in state.values())
    stats=json.loads((directory.parent/(directory.name+'-train.json')).read_text())
    assert len(stats)=={'edit':32,'smart':31}[directory.name]
    assert all(v['grad_norm']>0 and math.isfinite(v['grad_norm']) and math.isfinite(v['nll']) for v in stats)
    with tempfile.TemporaryDirectory() as folder:
        y=Path(folder)/'probe.bin'
        lines=subprocess.run([str(probe.resolve()),str(directory.resolve()),str(y)],capture_output=True,text=True)
        if lines.returncode:raise ValueError((lines.stdout,lines.stderr))
        rows=lines.stdout.strip().splitlines()
        assert len(rows)==40
        result=np.fromfile(y,dtype=np.float64)
    expected={(layer,kind) for layer in range(3,40,4) for kind in 'qkvo'}
    i=0
    worst=0.
    for line in rows:
        layer,name,rank=line.split()
        kind=name.lower().replace('self_attn.','').replace('_proj','')
        expected.remove((int(layer),kind))
        assert int(rank)==8
        suffix=f'layers.{layer}.self_attn.{kind}_proj.lora_A.weight'
        key,=[k for k in state if k.endswith(suffix)]
        a=state[key].astype(np.float64)
        b=state[key.replace('lora_A','lora_B')].astype(np.float64)
        x=((np.arange(a.shape[1])%13)-6)/7.
        vector=0.125+2*(b@(a@x))
        delta=np.max(np.abs(vector-result[i:i+len(vector)]))
        assert delta<1e-8 and np.max(np.abs(vector-0.125))>0
        worst=max(worst,float(delta))
        i+=len(vector)
    assert not expected and i==len(result)
    return dict(name=directory.name,sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
                bytes=path.stat().st_size,steps=len(stats),parameters=sum(a.size for a in state.values()),projections=len(rows),
                elements=i,max_abs_error=worst)

if __name__=="__main__":
    report=[verify(Path(sys.argv[1])/t,Path(sys.argv[2])) for t in ['edit','smart']]
    assert report[0]['sha256']!=report[1]['sha256']
    print(json.dumps(report,indent=2))
