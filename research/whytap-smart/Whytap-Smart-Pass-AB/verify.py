"""Verify extracted experiment with NumPy, safetensors, Python 3.10+ and Swift. Offline."""
from pathlib import Path
import hashlib,json,os,sys,subprocess,re,tempfile
import numpy as np
from safetensors.numpy import load_file
root=Path(__file__).resolve().parent
os.chdir(root/'audit')
for var in ('OLD','EXECROOT','DATA','AB','FIVE'): os.environ[var]=str(root)
sys.path.insert(0,str(root/'audit'))
from metrics import *
from latency import run
from policy import full
def check():
    for item,digest in read(root/'manifest.json').items():
        assert sha(root/item)==digest,item
    plan=read('plan.json')
    for item,digest in plan['files'].items():assert sha(item)==digest,item
    pr=read('prompt_example.json')
    assert full([dict(role='system',content=pr['withMarker']),dict(role='user',content='probe')])[0]['content']==pr['full']
    assert '<WHYTAP_PASS>' not in pr['full']
    test=load('test.jsonl')
    assert [r['case'] for r in test]==splitrows('test')
    assert read('test_metrics.json')==dict(stats=summary(test),comparison=delta(test))
    print('Complete triples',delta(test)['complete'])
    longs=load('long.jsonl')
    assert [r['case'] for r in longs]==splitrows('long')
    ready=load('long_clean.jsonl')
    assert [r['case'] for r in ready]==splitrows('ready')
    todo=test+longs
    task=[];expected=[]
    for row in todo:
        r=row['case']
        for arm in ['A','B']:
            for k,y in row[arm].items():
                task.append(dict(task='smart',lang='ru',raw=r[k],answer=y['reply']))
                expected.append((y,arm))
    for row in ready:
        for arm in ['A','B']:
            y=row[arm]
            task.append(dict(task='smart',lang='ru',raw=row['case']['clean'],answer=y['reply']))
            expected.append((y,arm))
    with tempfile.TemporaryDirectory() as temp:
        exe=Path(temp)/'replay'
        subprocess.run(['swiftc','-parse-as-library',*sorted((root/'audit/protocol').glob('*.swift')),'-o',exe],check=True)
        result=subprocess.run([exe,'score'],input=pack(task).encode(),stdout=subprocess.PIPE,check=True)
        got=list(map(json.loads,result.stdout.splitlines()))
        assert len(got)==len(expected)==448
        for o,(y,v) in zip(got,expected):
            valid=(o['action']!='rejected' and not y['truncated'] and not (v=='B' and '<WHYTAP_PASS>' in y['reply']))
            assert valid==y['valid'] and y['text']==(o['text'] if valid else '') and y['action']==o['action']
    print('Swift replay',len(got))
    obs=load('speed.jsonl')
    assert len(obs)==71
    for r in obs:
        assert r['A']['order']!=r['B']['order']
        for arm in ARMS:
            assert sorted(r[arm]['order'])==[0,1] and len(r[arm]['ms'])==2
            assert all(t>0 and math.isfinite(t) for t in r[arm]['ms'])
    assert run(obs)==read('timings.json')
    print('Timing measurements',len(obs)*4)
    for arm in ARMS:
        d=root/arm
        record=read('training.json')['results'][arm]
        selected=record['selected']
        assert selected['steps']==252
        assert selected['peftSHA256']==sha(d/'peft/adapter_model.safetensors')==record['checkpoint']['sha']
        assert record['checkpoint']['order']==read('train.json')['order']
        assert selected['sha256']==sha(d/'mlx/adapters.safetensors')
        assert len(read(d/'steps.json'))==252
        assert read(d/'peft/adapter_config.json')['revision']==read('training.json')['revision']
        assert read(d/'mlx/adapter_config.json')['lora_parameters']['scale']==2
        p=load_file(d/'peft/adapter_model.safetensors')
        m=load_file(d/'mlx/adapters.safetensors')
        assert len(p)==len(m)==64 and sum(x.size for x in p.values())==3145728
        for k,x in p.items():
            i,j,which=re.search(r'layers\.(\d+)\.self_attn\.([qkvo])_proj\.lora_([AB])\.weight$',k).groups()
            n=f'language_model.model.layers.{i}.self_attn.{j}_proj.lora_{which.lower()}'
            assert np.isfinite(x).all() and np.array_equal(x.T,m[n])
        print(arm,'verified weight tensors',len(m))
    assert [x['lr'] for x in read(root/'A/steps.json')]==[x['lr'] for x in read(root/'B/steps.json')]
if __name__=='__main__':check()
