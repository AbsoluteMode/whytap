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
from marker import marker_stats
from reports import paired_report,fact_metrics
def check():
    for item,digest in read(root/'manifest.json').items():
        assert sha(root/item)==digest,item
    plan=read('plan.json')
    for item,digest in plan['files'].items():assert sha(item)==digest,item
    for item,digest in read('design.json')['digests'].items():assert sha(item)==digest,item
    assert Path('resume.py').read_text().split('@app.local_entrypoint()')[0]==Path('bench.py').read_text().split('@app.local_entrypoint()')[0]
    pairs=load(root/'next/pairs.jsonl')
    supplement=load(root/'next/next.jsonl')
    assert len(supplement)==2*len(pairs)==read(root/'next/next_stats.json')['n']
    assert all(r['a']['target']!=r['b']['target'] and r['a']['raw']!=r['b']['raw'] for r in pairs)
    assert supplement==[dict(id=r['id']+'-'+k,task='smart',lang='ru',vocab=r['vocab'],**r[k]) for r in pairs for k in ('a','b')]
    ct=[load('train-'+v+'.jsonl') for v in 'CT']
    assert len(ct[0])==len(ct[1])==256
    assert sum(c==t for c,t in zip(*ct))==96 and all((c['target']=='<WHYTAP_PASS>')==(t['target']=='<WHYTAP_PASS>') for c,t in zip(*ct))
    assert not {simple(r['raw']) for a in ct for r in a}&{simple(r['raw']) for r in load('heldout.jsonl')}
    test=load('test.jsonl')
    assert [r['case'] for r in test]==splitrows('test')
    assert read('test_metrics.json')==dict(stats=summary(test),comparison={p:delta(test,p) for p in ['RC','RT','CT']})
    assert marker_stats(test)==read('marker.json')
    longs=load('long.jsonl')
    assert [r['case'] for r in longs]==splitrows('long')
    assert fact_metrics({r['id']:r for r in load('long_grades.jsonl')})==read('long_metrics.json')
    held=load('held.jsonl')
    assert len(held)==72
    assert [{k:r['case'][k] for k in original} for original,r in zip(load('heldout.jsonl'),held)]==load('heldout.jsonl')
    assert paired_report([[r['case']['id'],r['case'],r] for r in held],read('held_grades.json'))==read('held_aggregates.json')
    todo=test+longs
    task=[];expected=[]
    for row in todo:
        r=row['case']
        for arm in ARMS:
            for k,y in row[arm].items():
                task.append(dict(task='smart',lang='ru',raw=r[k],answer=y['reply']))
                expected.append((y,arm))
    for row in held:
        for arm in ARMS:
            y=row[arm]
            task.append(dict(task='smart',lang='ru',raw=row['case']['raw'],answer=y['reply']))
            expected.append((y,arm))
    with tempfile.TemporaryDirectory() as temp:
        exe=Path(temp)/'replay'
        subprocess.run(['swiftc','-parse-as-library',*sorted((root/'audit/protocol').glob('*.swift')),'-o',exe],check=True)
        sim=subprocess.run([exe,'score'],input=pack([dict(r,answer=r['target']) for r in supplement]).encode(),stdout=subprocess.PIPE,check=True)
        ans=list(map(json.loads,sim.stdout.splitlines()))
        assert len(ans)==len(supplement) and all(t['action']=='clean' and t['text']==r['target'] for t,r in zip(ans,supplement))
        print('Additional targets',len(ans))
        probe=load('heldout.jsonl')[-1]
        generated=subprocess.run([exe],input=pack([probe]).encode(),stdout=subprocess.PIPE,check=True)
        assert json.loads(generated.stdout)['messages']==read('prompt_example.json')
        result=subprocess.run([exe,'score'],input=pack(task).encode(),stdout=subprocess.PIPE,check=True)
        got=list(map(json.loads,result.stdout.splitlines()))
        assert len(got)==len(expected)==852
        for o,(y,v) in zip(got,expected):
            valid=(o['action']!='rejected' and not y['truncated'])
            assert valid==y['valid'] and y['text']==(o['text'] if valid else '') and y['action']==o['action']
    print('Swift replay',len(got))
    obs=load('speed.jsonl')
    assert len(obs)==59
    for r in obs:
        assert len({r[v]['order'][0] for v in ARMS})==3
        for arm in ARMS:
            assert sum(r[arm]['order'])==2 and len(r[arm]['ms'])==2
            assert all(t>0 and math.isfinite(t) for t in r[arm]['ms'])
    assert run(obs)==read('timings.json')
    print('Timing measurements',len(obs)*6)
    for arm in ARMS:
        d=root/arm
        record=read('training.json')['results'][arm]
        selected=record['selected']
        assert selected['steps']==(252 if arm=='R' else 64)
        assert selected['peftSHA256']==sha(d/'peft/adapter_model.safetensors')==record['checkpoint']['sha']
        assert record['checkpoint']['order']==(read('train.json')['order'] if arm!='R' else read('train.json')['base']['order'])
        assert selected['sha256']==sha(d/'mlx/adapters.safetensors')
        assert len(read(d/'steps.json'))==selected['steps']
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
    assert [x['lr'] for x in read(root/'C/steps.json')]==[x['lr'] for x in read(root/'T/steps.json')]
if __name__=='__main__':check()
