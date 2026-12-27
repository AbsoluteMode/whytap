from inputs import *
from metrics import *
from latency import run
from blind import hidden
def fetch(group,arm,ref):
    o=read(P/(arm+'-'+group+'.json'))
    assert o['gpu']=='NVIDIA L4' and o['precision']=='BF16'
    for k,r in o['records'].items():assert r==ref[k]
    return o['answers']
def decode(data,items):
    batch=[dict(data[o['id']],answer=o['answer']) for o in items]
    outputs=swift(batch)
    out={}
    for o,t in zip(items,outputs):
        v=o['arm']
        raw=data[o['id']]['raw']
        ok=not o['truncated'] and t.get('action')!='rejected' and not (v=='B' and PASS in o['answer'])
        txt=t.get('text','') if ok else ''
        out[o['id'],v]=dict(reply=o['answer'],text=txt,valid=ok,action=t['action'],truncated=o['truncated'],tokens=o['outputN'],changed=txt!=raw)
    assert len(out)==len(items)
    return out
def panel(group,rows):
    if not (P/(group+'0.private')).exists():hidden(group,rows)
def public(group,ref):
    pool=load('cases.jsonl')
    fs=fixtures([r for r in pool if r['split']==group])
    models=[fetch(group,v,ref) for v in ARMS]
    assert all([o['id'] for o in a]==[z[0] for z in thaw(P/(group+'.tok'))] for a in models)
    x=decode(fs,models[0]+models[1])
    rows=[dict(case=r,**{v:{k:x[r['id']+'-'+k,v] for k in keys(r)} for v in ARMS}) for r in pool if r['split']==group]
    lines(group+'.jsonl',rows)
    review={}
    if group=='test':
        write('test_metrics.json',dict(stats=summary(rows),comparison=delta(rows)))
        print('short',delta(rows))
        for row in rows:
            r=row['case']
            for k in ['plain','dirty']:
                if all(row[v][k]['valid'] and row[v][k]['text']==r['clean'] for v in ARMS):continue
                review[r['id']+'-'+k]=dict(data=dict(input=r[k],ideal=r['clean'],vocab=r['vocab']),outputs={v:row[v][k]['text'] for v in ARMS})
        panel('quality',review)
    else:
        for row in rows:
            r=row['case']
            for k in ('a','b'):
                desc=dict(input=r[k],vocab=r['vocab'],facts=r['facts'],difference=r['delta'],variant={'a':'А','b':'Б'}[k])
                review[r['id']+'-'+k]=dict(data=desc,outputs={v:row[v][k]['text'] for v in ARMS})
        panel('facts',review)
    for v in ARMS:
        a=[r for (i,u),r in x.items() if u==v]
        print(group,v,'bad',sum(not o['valid'] for o in a),'pass',sum(o['action']=='pass' for o in a))
def timed(ref):
    ready=splitrows('ready')
    fs=fixtures(ready)
    hist=real()
    data={r['idx']:r for r in hist}
    data.update(fs)
    items=[];obs=[]
    for j in range(6):
        group='speed'+str(j)
        arr=fetch(group,'paired',ref)
        q=thaw(P/(group+'.tok'))
        assert {o['id'] for o in arr}=={z[0] for z in q} and len(arr)==len(q)*4
        for i,z in enumerate(q):
            r=data[z[0]]
            cat='ready' if r['split']=='ready' else 'clean' if r['target']==PASS else ('short' if len(r['raw'].split())<20 else 'long')
            obsrow=dict(group=cat,shard=j)
            for v in ARMS:
                pair=[o for o in arr if o['id']==z[0] and o['arm']==v]
                assert [o['rep'] for o in pair]==[0,1] and sorted(o['place'] for o in pair)==[0,1]
                assert all(1<o['ms']<300000 and o['inputN']==len(z[1 if v=='A' else 2]) for o in pair)
                obsrow[v]=dict(ms=[o['ms'] for o in pair],tokens=[o['outputN'] for o in pair],stable=pair[0]['answer']==pair[1]['answer'],
                    marker=pair[0]['answer'].strip()==PASS,order=[o['place'] for o in pair])
                items.append(pair[0])
            assert obsrow['A']['order']!=obsrow['B']['order']
            obs.append(obsrow)
    assert len(obs)==71
    x=decode(data,items)
    assert len(x)==142
    random.Random(919).shuffle(obs)
    lines('speed.jsonl',obs)
    out=run(obs)
    write('timings.json',out)
    for name,d in out.items():print(name,d['n'],*[round(d[v]['p50']) for v in ARMS],round(d['totalPct'],2))
    clean=[dict(case=r,**{v:x[r['id']+'-clean',v] for v in ARMS}) for r in ready]
    lines('long_clean.jsonl',clean)
    print('ready',[(v,sum(z[v]['text']==z['case']['clean'] for z in clean)) for v in ARMS])
    p={}
    for r in hist:
        i=r['idx']
        p[i]=dict(data=dict(input=r['raw'],vocab=r['vocab']),outputs={v:x[i,v]['text'] for v in ARMS})
    freeze(P/'real.gz',[[i,data[i],{v:x[i,v] for v in ARMS}] for i in p])
    for z in clean:
        r=z['case']
        p[r['id']]=dict(data=dict(input=r['clean'],vocab=r['vocab']),outputs={v:z[v]['text'] for v in ARMS})
    panel('real',p)
    for v in ARMS:
        a=[r for (i,u),r in x.items() if u==v]
        print('paired',v,'bad',sum(not o['valid'] for o in a),'pass',sum(o['action']=='pass' for o in a))
if __name__=='__main__':
    for name,h in read('plan.json')['files'].items():assert sha(name)==h
    ref={'A':read('train.json')['a'],'B':read(P/'full.records')['252']}
    if 'speed' in sys.argv:timed(ref)
    if 'long' in sys.argv:public('long',ref)
    if 'test' in sys.argv:public('test',ref)
