"""Verify the standalone adapter bundle. Requires Python 3.10+, numpy and safetensors. No model or network."""
from pathlib import Path
import hashlib,json,re
from collections import Counter,defaultdict
import numpy as np
from safetensors.numpy import load_file
root=Path(__file__).parent
def read(p):return json.loads((root/p).read_text())
def sha(f):return hashlib.sha256(f.read_bytes()).hexdigest()
def verify():
    hashes=read('manifest.json')
    for f,h in hashes.items():assert sha(root/f)==h,f
    conv=read('results/conversion.json')
    for job in read('results/training.json'):
        t=job['task']
        a=root/t/'peft'/'adapter_model.safetensors'
        b=root/t/'mlx'/'adapters.safetensors'
        assert sha(a)==job['newAdapter']==conv[t]['peftSHA256'] and sha(b)==conv[t]['sha256']
        assert job['newAdapter']!=job['oldAdapter']
        assert job['steps']==len(read(t+'/steps.json'))==conv[t]['steps']
        pc=read(t+'/peft/adapter_config.json');mc=read(t+'/mlx/adapter_config.json')['lora_parameters']
        assert pc['r']==mc['rank']==16 and pc['lora_alpha']/pc['r']==mc['scale']==2
        assert pc['revision']==job['revision']
        p=load_file(a);m=load_file(b)
        matrix=set()
        assert len(p)==len(m)==64 and sum(x.size for x in p.values())==3145728
        for k,x in p.items():
            i,j,d=re.search(r'layers\.(\d+)\.self_attn\.([qkvo])_proj\.lora_([AB])\.weight$',k).groups()
            n=f'language_model.model.layers.{i}.self_attn.{j}_proj.lora_{d.lower()}'
            assert np.isfinite(x).all() and np.array_equal(x.T,m[n]) and np.any(x)
            matrix.add((int(i),j,d))
        assert matrix=={(i,j,d) for i in range(3,32,4) for j in 'qkvo' for d in 'AB'}
        print(t,'verified',len(matrix),'matrices and',job['steps'],'training steps')
    rows=[json.loads(s) for s in (root/'results/synthetic.jsonl').read_text().splitlines()]
    assert len(rows)==len({(r['example']['idx'],r['condition']) for r in rows})==781
    assert {r['example']['group'] for r in rows}=={'corpus','structure','vocab','pilot','live','transfer'}
    for t,count in [('edit',246),('smart',221)]:
        group=[r for r in rows if r['example']['group']=='corpus' and r['example']['task']==t]
        assert len(group)==count
        for v in ['v3','v4']:
            if t=='edit':
                n=sum(r[v]['valid'] and r[v]['text']==r['example']['expected'] and r[v]['action']==r['example']['target'][0] for r in group)
                assert n==read('results/edits.json')['corpus']['exact'][v]
            else:
                n=sum(min(r[v]['scores'])==4 for r in group)
                assert n==read('results/quality.json')['corpus']['ready'][v]
    print('synthetic results verified',len(rows))
if __name__=='__main__':verify()
