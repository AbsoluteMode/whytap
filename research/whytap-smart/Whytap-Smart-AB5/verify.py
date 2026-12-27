"""Verify the extracted bundle locally. Requires Python 3.10+, NumPy, safetensors and Swift. No inference."""
from pathlib import Path
import hashlib,json,os,sys,subprocess,re,tempfile
import numpy as np
from safetensors.numpy import load_file
root=Path(__file__).resolve().parent
os.chdir(root/'audit')
for var in ('OLD','EXECROOT','DATA'): os.environ[var]=str(root)
sys.path.insert(0,str(root/'audit'))
from assess_ab import load,read,sha,pack,choose,delta,summary,grade,fixtures,splitrows

def check():
    for item,digest in read(root/'manifest.json').items():
        assert sha(root/item)==digest,item
    plan=read('plan.json')
    for item,digest in plan['files'].items():assert sha(item)==digest,item
    sample=load('train_delta.jsonl')
    assert len(sample)==read('train.json')['changed']==len(set(x['id'] for x in sample))
    words=lambda s:re.findall(r'\w+',s.casefold())
    for r in sample:
        assert words(r['before'])==words(r['after']) and r['before']!=r['after'] and r['after']!=r['target']
    print('Changed inputs',len(sample))
    actual={}
    todo=[]
    for step in plan['steps']:
        batch=load('dev-'+str(step)+'.jsonl')
        assert [r['case'] for r in batch]==splitrows('dev')
        actual[str(step)]=summary(batch)
        todo.extend(batch)
    decision=read('choice.json')
    assert decision['plan']==sha('plan.json')
    assert decision['dev']==actual and decision['chosen']==choose(actual)
    print('Paired step',choose(actual))
    test=load('test.jsonl')
    assert [r['case'] for r in test]==splitrows('test')
    assert read('test_metrics.json')==dict(stats=summary(test),comparison=delta(test),step=choose(actual))
    print('Complete triples',delta(test)['complete'])
    longs=load('long.jsonl')
    assert [r['case'] for r in longs]==splitrows('long')
    todo.extend(test+longs)
    task=[];expected=[]
    for row in todo:
        r=row['case']
        for arm in ['A','B']:
            for k,y in row[arm].items():
                task.append(dict(task='smart',lang='ru',raw=r[k],answer=y['reply']))
                expected.append((y['text'],y['action']))
    for row in load('vocab.jsonl'):
        for arm in ['A','B','prior']:
            y=row[arm]
            task.append(dict(task='smart',lang=row['case']['lang'],raw=row['case']['raw'],answer=y['reply']))
            expected.append((y['text'],y['action']))
    with tempfile.TemporaryDirectory() as temp:
        exe=Path(temp)/'replay'
        subprocess.run(['swiftc','-parse-as-library',*sorted((root/'audit/protocol').glob('*.swift')),'-o',exe],check=True)
        result=subprocess.run([exe,'score'],input=pack(task).encode(),stdout=subprocess.PIPE,check=True)
        got=[(o.get('text',''),o['action']) for o in map(json.loads,result.stdout.splitlines())]
        assert got==expected
    print('Swift replay',len(got))
    for arm in ['A','B']:
        d=root/arm
        record=read('training.json')['results'][arm]
        selected=record['selected']
        assert selected['steps']==choose(actual)
        assert selected['peftSHA256']==sha(d/'peft/adapter_model.safetensors')==record['checkpoints'][str(choose(actual))]['sha']
        assert selected['sha256']==sha(d/'mlx/adapters.safetensors')
        assert len(read(d/'steps.json'))==504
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
if __name__=='__main__':check()
