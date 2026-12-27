from smart_metrics import *
from edit_checks import kind,adjudicated
import shutil
OUT=Path(os.environ['OUTPUT'])
results=OUT/'results'
def record():
    x=scored('smart');ed=scored('edit');s=grades();equiv,labels=adjudicated(ed)
    records=[]
    for (i,c),z in {**x,**ed}.items():
        r=key[i]
        if personal(r):continue
        row=dict(example=r,condition=c)
        for v in versions:
            y=z[v].copy()
            if r['task']=='smart':
                if c=='on':y['scores']=s[i][v]
            else:
                y['failureType']=kind(r,y)
                if (i,v) in labels:y['equivalence']=labels[i,v]
            row[v]=y
        records.append(row)
    assert len(records)==781
    lines(results/'synthetic.jsonl',records)
    for n in ['smart_auto','quality','edits','edit-equivalence','edit-errors']:
        shutil.copyfile(P/(n+'.json'),results/(n+'.json'))
    print('synthetic requests',len(records))
def length_stats():
    from tokenizers import Tokenizer
    tok=Tokenizer.from_file(os.environ['TOK']+'/tokenizer.json')
    x={**scored('smart'),**scored('edit')}
    d={}
    for name,pool in dict(**groups(),edit_test=[i for i in key if key[i]['task']=='edit' and key[i]['group']=='corpus']).items():
        g=d[name]={}
        for v in versions:
            a=[len(tok.encode(x[i,'on'][v]['reply'],add_special_tokens=False).ids) for i in pool]
            g[v]=dict(mean=round(statistics.mean(a),2),median=statistics.median(a),p90=sorted(a)[math.ceil(.90*len(a))-1],maximum=max(a))
        g['identical']=sum(x[i,'on']['v3']['text']==x[i,'on']['v4']['text'] for i in pool)
    write(results/'generation.json',d)
    print('same real',d['real'])
def training():
    rows=[]
    for t in ('smart','edit'):
        f=P/'download'/t
        for n in ['adapter_model.safetensors','adapter_config.json']:shutil.copyfile(f/n,OUT/t/'peft'/n)
        log=P/'download'/(t+'-train.json')
        shutil.copyfile(log,OUT/t/'steps.json')
        digest=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
        date=read(f/'adapter_config.json')
        assert date['r']==16 and date['lora_alpha']==32 and date['revision']=='851bf6e806efd8d0a36b00ddf55e13ccb7b8cd0a'
        count=sum(1 for _ in load(D/'data'/t/'train.messages.jsonl'))
        stat=read(log)
        assert len(stat)==math.ceil(count/4)
        sha=digest(f/'adapter_model.safetensors')
        baseline=digest(Path(os.environ['PRIOR'])/t/'peft/adapter_model.safetensors')
        for fixture,version,a in [(P/(t+'4.log'),'cycle4',sha),(P/'hold3.log','cycle3',baseline)]:
            logged=re.findall('adapter '+version+' '+t+' ([0-9a-f]{64})',fixture.read_text())
            assert logged==([a]*2 if version=='cycle4' else [a]),(t,version,logged)
        rows.append(dict(task=t,training=count,steps=len(stat),seed=4287,epochs=1,peakLR=max(s['lr'] for s in stat),precision='BF16',backend='torch+peft',trainingGpu='H100',testGpu='L4',oldAdapter=baseline,newAdapter=sha,revision=date['revision'],trainingDataSHA256=digest(D/'data'/t/'train.messages.jsonl'),heldOutDataSHA256=digest(D/'data'/t/'test.messages.jsonl')))
    write(results/'training.json',rows)
if __name__=='__main__':
    import sys
    if 'models' in sys.argv:training()
    else:record();length_stats()
